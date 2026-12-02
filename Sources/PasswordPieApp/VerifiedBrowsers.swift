import Foundation
import PasswordPieBridge

/// What the app makes of a process that may be a browser, before the person's answer about that browser is looked at.
enum BrowserProcessRuling: Equatable {
    /// It is this browser: by the full check now, or by the kernel naming a program the full check vouched for before.
    case browser(ChromiumBrowserIdentity)
    /// Refused, and nothing but restarting the browser will change that: it runs team-signed code intact, but the code
    /// on disk is no longer its own and this run of PasswordPie never saw it pass the full check.
    case mustRestart
    case refused
}

/// The browsers that passed the full check during this run of PasswordPie, by code directory hash, and the browser
/// processes that have to restart before they can connect. See docs/BROWSER_EXTENSION.md, "A browser updated on disk".
///
/// A browser that updates itself on disk keeps running the old program, and from then on fails the full check, which
/// reads the signature from disk. A hash recorded here says: the program with this hash was read from disk as a
/// Chromium browser signed by a certificate Apple issued to this team (`VerifiedBrowser`, which only the full check
/// makes). When the kernel later says a process is still exactly the program with that hash, valid and never debugged,
/// it is that browser. Nothing new is let in by this: a genuine old browser binary passes the full check from wherever
/// it sits on disk.
///
/// In memory only, never in the keychain, the preferences or a file: another program of the same user can rewrite all
/// three, and a forged record would name any program a browser. So the records end when PasswordPie quits, and a
/// browser updated on disk before it connected to this run cannot be recognised: it is told apart (`mustRestart`) so
/// the panel can say to restart it.
final class VerifiedBrowsers: @unchecked Sendable {
    /// How many programs are remembered per browser (bundle ID and team): the one running and a few updates back.
    static let hashesPerBrowser = 4
    /// How many browsers are remembered at all.
    static let browserLimit = 32
    /// How many browser processes can be waiting for a restart at once.
    static let restartLimit = 16

    private struct Record {
        let cdhash: Data
        let identity: ChromiumBrowserIdentity
    }

    private let lock = NSLock()
    /// By `bundleID|teamID`, oldest first.
    private var records: [String: [Record]] = [:]
    /// The browsers, the one recorded longest ago first.
    private var order: [String] = []
    /// The browser processes that must restart, oldest first.
    private var restart: [(pid: pid_t, start: ProcessStart)] = []
    private let started: @Sendable (pid_t) -> ProcessStart?
    /// A process began or stopped having to restart: the panel's line may change. Called on any thread.
    var restartChanged: (@Sendable () -> Void)?

    /// `started` is when a process started, to tell a browser process from a later one with its pid. Replaced in tests.
    init(started: @escaping @Sendable (pid_t) -> ProcessStart? = { ProcessStart.of($0) }) {
        self.started = started
    }

    /// Remembers a browser that passed the full check. The only way a hash gets in.
    func record(_ browser: VerifiedBrowser) {
        let key = browser.identity.bundleID + "|" + browser.identity.teamID
        lock.lock()
        defer { lock.unlock() }
        var kept = records[key] ?? []
        kept.removeAll { $0.cdhash == browser.cdhash }
        kept.append(Record(cdhash: browser.cdhash, identity: browser.identity))
        records[key] = Array(kept.suffix(Self.hashesPerBrowser))
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.browserLimit { records[order.removeFirst()] = nil }
    }

    /// The browser recorded with this hash, if any.
    func identity(forCDHash cdhash: Data) -> ChromiumBrowserIdentity? {
        lock.lock()
        defer { lock.unlock() }
        for kept in records.values {
            if let record = kept.last(where: { $0.cdhash == cdhash }) { return record.identity }
        }
        return nil
    }

    /// Which browser a process is. `check` is the full check of it; `kernel` the kernel's view of the same process,
    /// asked only when the full check did not pass.
    ///
    /// - The full check passed: recorded, and that browser.
    /// - It passed as something that is no browser: refused. The disk says what it is.
    /// - It did not pass: the recorded browser, when the kernel says the process runs team-signed code intact and its
    ///   hash is a recorded one of the same team. Whatever made the disk-bound check fail (the code on disk changed, or
    ///   is half written, or is gone) does not matter to this: the proof is the earlier check of that program and the
    ///   kernel's word that the process is still it. Without a record it must restart; without the kernel's word it
    ///   is refused.
    func rule(_ check: BrowserProcessCheck, kernel: () -> KernelCodeStatus?) -> BrowserProcessRuling {
        switch check {
        case .browser(let browser):
            record(browser)
            return .browser(browser.identity)
        case .notBrowser:
            return .refused
        case .unverified:
            guard let status = kernel(), status.runsTeamSignedCodeIntact else { return .refused }
            guard let identity = identity(forCDHash: status.cdhash), identity.teamID == status.teamID else { return .mustRestart }
            return .browser(identity)
        }
    }

    /// `rule`, for the browser process `pid` whose extension is connecting: one that must restart is remembered, so the
    /// panel can say so while that browser is in front, and forgotten once it is let in after all.
    func ruleConnection(from pid: pid_t, _ check: BrowserProcessCheck, kernel: () -> KernelCodeStatus?) -> BrowserProcessRuling {
        var status: KernelCodeStatus?
        let ruling = rule(check) {
            status = kernel()
            return status
        }
        switch ruling {
        case .mustRestart: if let status { setMustRestart(true, pid: pid, start: status.start) }
        case .browser: setMustRestart(false, pid: pid, start: nil)
        case .refused: break
        }
        return ruling
    }

    /// True while the process `pid` is one whose extension tried to connect and that must restart first.
    func mustRestart(_ pid: pid_t) -> Bool {
        lock.lock()
        let start = restart.first { $0.pid == pid }?.start
        lock.unlock()
        guard let start else { return false }
        return started(pid) == start
    }

    private func setMustRestart(_ must: Bool, pid: pid_t, start: ProcessStart?) {
        lock.lock()
        let before = restart.map(\.pid)
        restart.removeAll { $0.pid == pid }
        if must, let start {
            // Processes that ended are dropped first, then the oldest.
            if restart.count >= Self.restartLimit { restart.removeAll { started($0.pid) != $0.start } }
            restart.append((pid, start))
            restart = Array(restart.suffix(Self.restartLimit))
        }
        let changed = restart.map(\.pid) != before
        let notify = restartChanged
        lock.unlock()
        if changed { notify?() }
    }
}
