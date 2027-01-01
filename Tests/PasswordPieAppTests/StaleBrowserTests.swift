import AppKit
@testable import PasswordPieBridge
import PasswordPieCore
import XCTest
@testable import PasswordPie

// A browser that updated itself on disk and was not restarted: docs/BROWSER_EXTENSION.md, "A browser updated on disk",
// and docs/UX.md, "A browser that updated itself". The decision is tested with the facts put in by hand; the kernel
// and the disk-bound check themselves are tested with real processes in PasswordPieBridgeTests (`StaleSignatureSystemTests`).

private let chromeHash = Data(repeating: 0x11, count: 20)
private let updatedHash = Data(repeating: 0x22, count: 20)
private let egoHash = Data(repeating: 0x33, count: 20)

private let chrome = ChromiumBrowserIdentity(
    bundleID: "com.google.Chrome", teamID: ChromiumBrowserIdentity.googleTeamID,
    bundleURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"), name: "Google Chrome", signer: "Google LLC"
)
private let ego = ChromiumBrowserIdentity(
    bundleID: "com.example.passwordpie-tests.ego", teamID: "JGQLC6YQYJ",
    bundleURL: URL(fileURLWithPath: "/tmp/ego lite.app"), name: "ego lite", signer: "CITRO LABS PTE. LIMITED"
)
private let start = ProcessStart(seconds: 100, microseconds: 7)

private func passed(_ identity: ChromiumBrowserIdentity, _ cdhash: Data) -> BrowserProcessCheck {
    .browser(VerifiedBrowser(identity: identity, cdhash: cdhash))
}

/// What the kernel says of a process: valid and never debugged unless `flags` says otherwise.
private func kernel(_ cdhash: Data, team: String? = ChromiumBrowserIdentity.googleTeamID, flags: UInt32 = KernelCodeStatus.valid) -> KernelCodeStatus {
    KernelCodeStatus(flags: flags, cdhash: cdhash, teamID: team, start: start)
}

/// The decision: which browser a process is.
final class VerifiedBrowsersTests: XCTestCase {
    private func browsers() -> VerifiedBrowsers { VerifiedBrowsers(started: { _ in start }) }

    func testABrowserThatPassesTheFullCheckIsRecordedAndTheKernelIsNotAsked() {
        let browsers = browsers()
        XCTAssertNil(browsers.identity(forCDHash: chromeHash))
        let ruling = browsers.rule(passed(chrome, chromeHash)) {
            XCTFail("the full check passed")
            return nil
        }
        XCTAssertEqual(ruling, .browser(chrome))
        XCTAssertEqual(browsers.identity(forCDHash: chromeHash), chrome)
    }

    func testARecordedBrowserIsKnownByTheKernelWhenTheDiskNoLongerMatches() {
        let browsers = browsers()
        _ = browsers.rule(passed(chrome, chromeHash)) { nil }
        // The browser updated itself on disk: the full check fails, the kernel still names the program.
        XCTAssertEqual(browsers.rule(.unverified) { kernel(chromeHash) }, .browser(chrome))
        // Whatever made the disk-bound check fail, the ruling is the same: it has no part in the proof.
        XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }, .browser(chrome))
        XCTAssertFalse(browsers.mustRestart(500))
    }

    func testOnlyTheFullCheckAddsARecord() {
        let browsers = browsers()
        // A process the kernel calls valid, with any hash, any number of times: never a record.
        for _ in 0..<3 {
            XCTAssertEqual(browsers.rule(.unverified) { kernel(chromeHash) }, .mustRestart)
            XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }, .mustRestart)
        }
        XCTAssertNil(browsers.identity(forCDHash: chromeHash))
        XCTAssertEqual(browsers.rule(.notBrowser) { kernel(chromeHash) }, .refused)
        XCTAssertNil(browsers.identity(forCDHash: chromeHash))
    }

    func testABrowserNeverSeenInThisRunMustRestartAndIsRemembered() {
        let browsers = browsers()
        let changes = Counter()
        browsers.restartChanged = { changes.increment() }
        XCTAssertFalse(browsers.mustRestart(500))
        XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }, .mustRestart)
        XCTAssertTrue(browsers.mustRestart(500))
        XCTAssertFalse(browsers.mustRestart(501), "only the process whose extension tried")
        XCTAssertEqual(changes.value, 1)
        // Its extension tries again every minute: nothing changes.
        XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }, .mustRestart)
        XCTAssertEqual(changes.value, 1)
    }

    func testAskingWhichBrowserRunsRemembersNoProcess() {
        let browsers = browsers()
        // `rule` alone is what the panel's question uses: only a connection marks a process.
        XCTAssertEqual(browsers.rule(.unverified) { kernel(chromeHash) }, .mustRestart)
        XCTAssertFalse(browsers.mustRestart(500))
    }

    func testAProcessTheKernelDoesNotVouchForIsRefusedEvenWithARecordedHash() {
        let browsers = browsers()
        _ = browsers.rule(passed(chrome, chromeHash)) { nil }
        XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { nil }, .refused, "no signature, or gone")
        XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash, flags: 0x2000_0000) }, .refused, "not valid")
        XCTAssertEqual(
            browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash, flags: KernelCodeStatus.valid | KernelCodeStatus.debugged) },
            .refused, "debugged"
        )
        XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash, team: nil) }, .refused, "names no team")
        XCTAssertFalse(browsers.mustRestart(500), "refused outright: restarting would change nothing")
    }

    func testAProgramTheDiskSaysIsNoBrowserIsRefusedWithoutAskingTheKernel() {
        let browsers = browsers()
        _ = browsers.rule(passed(chrome, chromeHash)) { nil }
        let ruling = browsers.ruleConnection(from: 500, .notBrowser) {
            XCTFail("the disk-bound check passed: there is nothing to fall back from")
            return kernel(chromeHash)
        }
        XCTAssertEqual(ruling, .refused)
        XCTAssertFalse(browsers.mustRestart(500))
    }

    func testARecordedHashUnderAnotherTeamIsNotThatBrowser() {
        let browsers = browsers()
        _ = browsers.rule(passed(chrome, chromeHash)) { nil }
        XCTAssertEqual(browsers.rule(.unverified) { kernel(chromeHash, team: "ZZZZZZZZZZ") }, .mustRestart)
    }

    func testTheNewestHashesOfABrowserAreKept() {
        let browsers = browsers()
        let hashes = (0..<UInt8(VerifiedBrowsers.hashesPerBrowser + 2)).map { Data(repeating: 0xA0 + $0, count: 20) }
        for hash in hashes { _ = browsers.rule(passed(chrome, hash)) { nil } }
        _ = browsers.rule(passed(ego, egoHash)) { nil }
        for old in hashes.prefix(2) { XCTAssertNil(browsers.identity(forCDHash: old), "the oldest are dropped") }
        for kept in hashes.suffix(VerifiedBrowsers.hashesPerBrowser) { XCTAssertEqual(browsers.identity(forCDHash: kept), chrome) }
        XCTAssertEqual(browsers.identity(forCDHash: egoHash), ego, "another browser's records are its own")
        // Seen again, a hash is the newest: the program that keeps connecting is not the one dropped.
        let first = hashes[2]
        _ = browsers.rule(passed(chrome, first)) { nil }
        _ = browsers.rule(passed(chrome, chromeHash)) { nil }
        XCTAssertEqual(browsers.identity(forCDHash: first), chrome)
        XCTAssertNil(browsers.identity(forCDHash: hashes[3]))
    }

    func testOnlySoManyBrowsersAreKept() {
        let browsers = browsers()
        for index in 0...VerifiedBrowsers.browserLimit {
            let identity = ChromiumBrowserIdentity(bundleID: "com.example.b\(index)", teamID: "TEAM000000", bundleURL: ego.bundleURL, name: "b", signer: nil)
            _ = browsers.rule(passed(identity, Data(repeating: UInt8(index), count: 20) + Data([0xFF]))) { nil }
        }
        XCTAssertNil(browsers.identity(forCDHash: Data(repeating: 0, count: 20) + Data([0xFF])))
        XCTAssertNotNil(browsers.identity(forCDHash: Data(repeating: 1, count: 20) + Data([0xFF])))
    }

    func testABrowserLetInAfterAllNoLongerHasToRestart() {
        let browsers = browsers()
        XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }, .mustRestart)
        XCTAssertTrue(browsers.mustRestart(500))
        // The disk is its own again (the update was rolled back): the full check passes.
        XCTAssertEqual(browsers.ruleConnection(from: 500, passed(chrome, chromeHash)) { nil }, .browser(chrome))
        XCTAssertFalse(browsers.mustRestart(500))
    }

    func testALaterProcessWithTheSamePidDoesNotHaveToRestart() {
        let current = Current(start)
        let browsers = VerifiedBrowsers(started: { _ in current.value })
        XCTAssertEqual(browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }, .mustRestart)
        XCTAssertTrue(browsers.mustRestart(500))
        // The browser was restarted, and its pid went to another process.
        current.value = ProcessStart(seconds: 900, microseconds: 0)
        XCTAssertFalse(browsers.mustRestart(500))
        current.value = nil
        XCTAssertFalse(browsers.mustRestart(500), "no such process")
    }

    func testOnlySoManyProcessesWait() {
        let browsers = browsers()
        for pid in 1...pid_t(VerifiedBrowsers.restartLimit + 3) {
            _ = browsers.ruleConnection(from: pid, .unverified) { kernel(chromeHash) }
        }
        XCTAssertFalse(browsers.mustRestart(1))
        XCTAssertTrue(browsers.mustRestart(pid_t(VerifiedBrowsers.restartLimit + 3)))
    }

    func testRecordsAreSafeFromManyThreads() {
        let browsers = browsers()
        // As many programs as one browser keeps, so none is dropped whatever the order.
        let programs = VerifiedBrowsers.hashesPerBrowser
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            let hash = Data(repeating: UInt8(index % programs + 1), count: 20)
            _ = browsers.ruleConnection(from: pid_t(index % 5 + 1), passed(chrome, hash)) { nil }
            _ = browsers.ruleConnection(from: pid_t(index % 5 + 1), .unverified) { kernel(Data(repeating: 0xEE, count: 20)) }
            _ = browsers.identity(forCDHash: hash)
            _ = browsers.mustRestart(pid_t(index % 5 + 1))
        }
        for program in 1...programs {
            XCTAssertEqual(browsers.identity(forCDHash: Data(repeating: UInt8(program), count: 20)), chrome)
        }
        XCTAssertNil(browsers.identity(forCDHash: Data(repeating: 0xEE, count: 20)), "never verified, never recorded")
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0
        func increment() { lock.lock(); stored += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private final class Current: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: ProcessStart?
        init(_ value: ProcessStart?) { stored = value }
        var value: ProcessStart? {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }
}

/// The server's use of the decision: the process that is checked is the host's parent, and the kernel's word counts
/// only for it. Real processes stand in for the host; the full check is scripted.
final class StaleBrowserHostParentTests: XCTestCase {
    private var children: [Process] = []
    private var orphans: [pid_t] = []

    override func tearDown() {
        for child in children where child.isRunning { child.terminate() }
        for pid in orphans { kill(pid, SIGKILL) }
        children = []
        orphans = []
    }

    /// A process whose parent is this one, as the host's parent is the browser.
    private func child() throws -> pid_t {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        children.append(process)
        return process.processIdentifier
    }

    func testTheHostsParentIsWhatIsCheckedAndRecorded() throws {
        let browsers = VerifiedBrowsers()
        let host = try child()
        var checked: [pid_t] = []
        let identity = BrowserBridgeServer.browser(ofHost: host, browsers: browsers, check: {
            checked.append($0)
            return passed(chrome, chromeHash)
        }, kernel: { _, _ in
            XCTFail("the full check passed")
            return nil
        }, pipes: { _, _ in true })
        XCTAssertEqual(identity, chrome)
        XCTAssertEqual(checked, [getpid()], "the process that started the host")
        XCTAssertEqual(browsers.identity(forCDHash: chromeHash), chrome)

        // The browser updated on disk: the same parent is now known by the kernel's word about it.
        var asked: [[pid_t]] = []
        let stale = BrowserBridgeServer.browser(ofHost: host, browsers: browsers, check: { _ in .unverified }, kernel: { parent, child in
            asked.append([parent, child])
            return kernel(chromeHash)
        }, pipes: { _, _ in true })
        XCTAssertEqual(stale, chrome)
        XCTAssertEqual(asked, [[getpid(), host]])
    }

    func testAHostWhoseBrowserNeverPassedIsTurnedAwayAndItsBrowserRemembered() throws {
        let browsers = VerifiedBrowsers()
        let host = try child()
        let identity = BrowserBridgeServer.browser(ofHost: host, browsers: browsers, check: { _ in .unverified }, kernel: { _, _ in
            KernelCodeStatus(flags: KernelCodeStatus.valid, cdhash: chromeHash, teamID: chrome.teamID, start: ProcessStart.of(getpid())!)
        }, pipes: { _, _ in true })
        XCTAssertNil(identity, "turned away, as before")
        XCTAssertTrue(browsers.mustRestart(getpid()), "the browser process that tried")
        XCTAssertFalse(browsers.mustRestart(host))
    }

    func testAHostWhosePipePeerCheckFailsIsRefused() throws {
        let browsers = VerifiedBrowsers()
        let host = try child()
        let identity = BrowserBridgeServer.browser(
            ofHost: host,
            browsers: browsers,
            check: { _ in passed(chrome, chromeHash) },
            kernel: { _, _ in nil },
            pipes: { _, _ in false }
        )
        XCTAssertNil(identity)
    }

    func testParentIsValidatedBeforePipePeerCheckRuns() throws {
        let browsers = VerifiedBrowsers()
        let host = try child()
        var order: [String] = []
        let accepted = BrowserBridgeServer.browser(
            ofHost: host,
            browsers: browsers,
            check: { _ in
                order.append("check")
                return passed(chrome, chromeHash)
            },
            kernel: { _, _ in nil },
            pipes: { _, _ in
                order.append("pipes")
                return true
            }
        )
        XCTAssertEqual(accepted, chrome)
        XCTAssertEqual(order, ["check", "pipes"])

        var pipesCalled = false
        let refused = BrowserBridgeServer.browser(
            ofHost: host,
            browsers: browsers,
            check: { _ in .notBrowser },
            kernel: { _, _ in nil },
            pipes: { _, _ in
                pipesCalled = true
                return true
            }
        )
        XCTAssertNil(refused)
        XCTAssertFalse(pipesCalled)
    }

    func testBrowserOfHostRefusesWhenParentIdentityChangesAroundPipeCheck() throws {
        let browsers = VerifiedBrowsers()
        let host = try child()
        let initialParent: pid_t = 500
        let initialStart = ProcessStart(seconds: 10, microseconds: 1)
        let changedStart = ProcessStart(seconds: 11, microseconds: 2)

        // Missing initial start time fails closed before calling check or pipes.
        XCTAssertNil(BrowserBridgeServer.browser(
            ofHost: host,
            browsers: browsers,
            check: { _ in XCTFail("check must not run"); return passed(chrome, chromeHash) },
            kernel: { _, _ in nil },
            pipes: { _, _ in XCTFail("pipes must not run"); return true },
            parentPID: { _ in initialParent },
            processStart: { _ in nil }
        ))

        // Parent pid changes between check and pipes.
        var pidCalls = 0
        XCTAssertNil(BrowserBridgeServer.browser(
            ofHost: host,
            browsers: browsers,
            check: { _ in passed(chrome, chromeHash) },
            kernel: { _, _ in nil },
            pipes: { _, _ in XCTFail("pipes must not run"); return true },
            parentPID: { _ in
                pidCalls += 1
                return pidCalls == 1 ? initialParent : 501
            },
            processStart: { _ in initialStart }
        ))

        // Parent start time changes between check and pipes.
        var startCalls = 0
        XCTAssertNil(BrowserBridgeServer.browser(
            ofHost: host,
            browsers: browsers,
            check: { _ in passed(chrome, chromeHash) },
            kernel: { _, _ in nil },
            pipes: { _, _ in XCTFail("pipes must not run"); return true },
            parentPID: { _ in initialParent },
            processStart: { _ in
                startCalls += 1
                return startCalls == 1 ? initialStart : changedStart
            }
        ))

        // Parent pid changes after pipes.
        var afterPipesPIDCalls = 0
        XCTAssertNil(BrowserBridgeServer.browser(
            ofHost: host,
            browsers: browsers,
            check: { _ in passed(chrome, chromeHash) },
            kernel: { _, _ in nil },
            pipes: { _, _ in true },
            parentPID: { _ in
                afterPipesPIDCalls += 1
                return afterPipesPIDCalls <= 2 ? initialParent : 501
            },
            processStart: { _ in initialStart }
        ))

        // Parent start time changes after pipes.
        var afterPipesStartCalls = 0
        XCTAssertNil(BrowserBridgeServer.browser(
            ofHost: host,
            browsers: browsers,
            check: { _ in passed(chrome, chromeHash) },
            kernel: { _, _ in nil },
            pipes: { _, _ in true },
            parentPID: { _ in initialParent },
            processStart: { _ in
                afterPipesStartCalls += 1
                return afterPipesStartCalls <= 2 ? initialStart : changedStart
            }
        ))
    }

    #if PP_DIRECT
    func testBrowserOfHostVerifiesRealChildPipeOwnership() throws {
        let browsers = VerifiedBrowsers()
        var fdsToClose: [Int32] = []
        var extraPIDs: [pid_t] = []
        defer {
            for pid in extraPIDs {
                kill(pid, SIGKILL)
                var status: Int32 = 0
                waitpid(pid, &status, 0)
            }
            for fd in fdsToClose where fd >= 0 { close(fd) }
        }

        func spawn(stdinFD: Int32, stdoutFD: Int32, inheritFD: Int32? = nil) throws -> pid_t {
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_adddup2(&actions, stdinFD, STDIN_FILENO)
            posix_spawn_file_actions_adddup2(&actions, stdoutFD, STDOUT_FILENO)
            if let inheritFD { posix_spawn_file_actions_addinherit_np(&actions, inheritFD) }
            var attrs: posix_spawnattr_t?
            posix_spawnattr_init(&attrs)
            defer { posix_spawnattr_destroy(&attrs) }
            posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
            let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("60"), nil]
            defer { argv.forEach { free($0) } }
            var pid: pid_t = 0
            guard posix_spawn(&pid, "/bin/sleep", &actions, &attrs, argv, environ) == 0 else {
                throw POSIXError(.EIO)
            }
            extraPIDs.append(pid)
            return pid
        }

        var toExclusive: [Int32] = [-1, -1]
        var fromExclusive: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&toExclusive), 0)
        XCTAssertEqual(pipe(&fromExclusive), 0)
        fdsToClose += toExclusive + fromExclusive
        let exclusive = try spawn(stdinFD: toExclusive[0], stdoutFD: fromExclusive[1])
        close(toExclusive[0]); close(fromExclusive[1])
        fdsToClose.removeAll { $0 == toExclusive[0] || $0 == fromExclusive[1] }
        XCTAssertEqual(
            BrowserBridgeServer.browser(ofHost: exclusive, browsers: browsers, check: { _ in passed(chrome, chromeHash) }, kernel: { _, _ in nil }),
            chrome
        )

        let devNull = open("/dev/null", O_RDWR)
        XCTAssertGreaterThanOrEqual(devNull, 0)
        fdsToClose.append(devNull)
        let nonPipe = try spawn(stdinFD: devNull, stdoutFD: devNull)
        XCTAssertNil(
            BrowserBridgeServer.browser(ofHost: nonPipe, browsers: browsers, check: { _ in passed(chrome, chromeHash) }, kernel: { _, _ in nil })
        )

        var toShared: [Int32] = [-1, -1]
        var fromShared: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&toShared), 0)
        XCTAssertEqual(pipe(&fromShared), 0)
        fdsToClose += toShared + fromShared
        let sharedHost = try spawn(stdinFD: toShared[0], stdoutFD: fromShared[1])
        _ = try spawn(stdinFD: devNull, stdoutFD: devNull, inheritFD: toShared[1])
        close(toShared[0]); close(fromShared[1])
        fdsToClose.removeAll { $0 == toShared[0] || $0 == fromShared[1] }
        XCTAssertNil(
            BrowserBridgeServer.browser(ofHost: sharedHost, browsers: browsers, check: { _ in passed(chrome, chromeHash) }, kernel: { _, _ in nil })
        )
    }
    #endif

    func testAHostWhoseParentIsGoneIsRefusedBeforeAnyCheck() throws {
        // A shell starts the "host" and ends: the host is left to launchd, as when a browser quits.
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "/bin/sleep 60 >/dev/null 2>&1 & echo $!"]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let host = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        orphans.append(host)
        let deadline = Date().addingTimeInterval(5)
        while ChromiumBrowserCheck.parentPID(of: host) != nil, Date() < deadline { usleep(20_000) }

        let browsers = VerifiedBrowsers()
        _ = browsers.rule(passed(chrome, chromeHash)) { nil }
        let identity = BrowserBridgeServer.browser(ofHost: host, browsers: browsers, check: { _ in
            XCTFail("launchd is no browser: nothing is checked")
            return .unverified
        }, kernel: { _, _ in kernel(chromeHash) })
        XCTAssertNil(identity)
    }

    #if PP_DIRECT
    func testTheKernelsWordCountsOnlyForTheHostsOwnParent() throws {
        let host = try child()
        let other = try child()
        // This test runner is the host's parent: the kernel's view of it is read.
        let own = try XCTUnwrap(BrowserBridgeServer.kernelStatus(ofParent: getpid(), ofHost: host))
        XCTAssertEqual(own, KernelCode.status(ofProcess: getpid()))
        XCTAssertEqual(own.start, ProcessStart.of(getpid()))
        // A process that is not the host's parent, however valid: nothing, though the kernel has a view of it.
        XCTAssertNotNil(KernelCode.status(ofProcess: other))
        XCTAssertNil(BrowserBridgeServer.kernelStatus(ofParent: other, ofHost: host), "the pid is not the host's parent (any more)")
        XCTAssertNil(BrowserBridgeServer.kernelStatus(ofParent: getpid(), ofHost: 0))
    }
    #endif
}

/// The whole path of a connection with real sockets: the decision, then the person's answer about the browser, as
/// for any browser. The host's signature and the full check are scripted (a test cannot be signed as the host).
@MainActor
final class StaleBrowserConnectionTests: XCTestCase {
    private var path: String!
    private var server: BrowserBridgeServer?
    private let browsers = VerifiedBrowsers()
    private let script = Script()
    private var host: Process?

    private var served: [String] = []
    private var peers: [Set<BridgePeer>] = []
    private var apps: [BridgePeer: ChromiumBrowserIdentity] = [:]
    private var asked: [ChromiumBrowserIdentity] = []
    private var allow = true

    /// What the full check and the kernel say of the browser, changed between connections.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var check: BrowserProcessCheck = .unverified
        private var status: KernelCodeStatus?
        private var host: pid_t = 0
        func set(_ check: BrowserProcessCheck, kernel status: KernelCodeStatus? = nil) {
            lock.lock(); self.check = check; self.status = status; lock.unlock()
        }
        func setHost(_ pid: pid_t) { lock.lock(); host = pid; lock.unlock() }
        var current: (check: BrowserProcessCheck, kernel: KernelCodeStatus?, host: pid_t) {
            lock.lock(); defer { lock.unlock() }; return (check, status, host)
        }
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(BrowserBridge.chromeSupported, "Chrome is in the direct channel only")
        path = FileManager.default.temporaryDirectory.appendingPathComponent("pps-\(UUID().uuidString.prefix(8)).sock").path
        // A process whose parent is this one stands in for the host: its parent is "the browser".
        let host = Process()
        host.executableURL = URL(fileURLWithPath: "/bin/sleep")
        host.arguments = ["120"]
        try host.run()
        self.host = host
        script.setHost(host.processIdentifier)
        let browsers = browsers
        let script = script
        let server = BrowserBridgeServer(
            handler: { [weak self] frame, _ in
                self?.served.append(String(decoding: frame, as: UTF8.self))
                return Data(#"{"type":"tab","id":1}"#.utf8)
            },
            changed: { [weak self] peers, apps in
                self?.peers.append(peers)
                self?.apps = apps
            },
            approve: { [weak self] identity, answer in
                self?.asked.append(identity)
                answer(self?.allow ?? false)
            },
            refused: { _, _ in .hold(answer: nil) },
            browsers: browsers,
            identify: { _ in
                let now = script.current
                let identity = BrowserBridgeServer.browser(ofHost: now.host, browsers: browsers, check: { _ in now.check }, kernel: { _, _ in now.kernel }, pipes: { _, _ in true })
                return identity.map { (.chrome, $0) }
            }
        )
        try server.start(path: path)
        self.server = server
    }

    override func tearDown() {
        server?.stop()
        server = nil
        if host?.isRunning == true { host?.terminate() }
        if let path { try? FileManager.default.removeItem(atPath: path) }
    }

    /// Connects, sends one tab report and gives back its answer, or "closed" when the app turned it away, or "silent"
    /// when it is held unanswered.
    private func connect() async throws -> String {
        let path = try XCTUnwrap(path)
        let done = expectation(description: "connection")
        let box = Box()
        DispatchQueue.global().async {
            defer { done.fulfill() }
            guard let fd = try? BridgeSocket.connect(path: path) else { return box.set("failed") }
            defer { close(fd) }
            BridgeSocket.setTimeout(fd, seconds: 1)
            guard (try? BridgeSocket.writeAll(fd, BridgeFrame.encode(Data(#"{"type":"tab","id":1,"url":"https://github.com"}"#.utf8)))) != nil else { return box.set("closed") }
            var reader = BridgeFrame.Reader()
            var pending: [Data] = []
            do {
                box.set(String(decoding: try BridgeSocket.readFrame(fd, reader: &reader, pending: &pending), as: UTF8.self))
            } catch BridgeError.closed {
                box.set("closed")
            } catch {
                box.set("silent")
            }
        }
        await fulfillment(of: [done], timeout: 10)
        // What the server queued for the main actor lands.
        try await Task.sleep(nanoseconds: 150_000_000)
        return box.value
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = ""
        func set(_ value: String) { lock.lock(); stored = value; lock.unlock() }
        var value: String { lock.lock(); defer { lock.unlock() }; return stored }
    }

    func testAnAllowedBrowserKeepsFillingAfterItUpdatedOnDisk() async throws {
        // It connects once, with the disk as it runs.
        script.set(passed(chrome, chromeHash))
        let first = try await connect()
        XCTAssertEqual(first, #"{"type":"tab","id":1}"#)
        // The browser updates itself on disk. Its extension reconnects (a new host, the same browser process).
        script.set(.unverified, kernel: kernel(chromeHash))
        served = []
        let second = try await connect()
        XCTAssertEqual(second, #"{"type":"tab","id":1}"#, "served like any connection of that browser")
        XCTAssertEqual(served.count, 1)
        XCTAssertEqual(asked, [chrome, chrome], "the usual decision, about the recorded browser")
        XCTAssertTrue(peers.contains { $0.count == 1 }, "a connected profile")
        XCTAssertFalse(browsers.mustRestart(getpid()))
    }

    func testABrowserThePersonRefusedStaysRefusedAfterItUpdatedOnDisk() async throws {
        allow = false
        script.set(passed(ego, egoHash))
        let first = try await connect()
        XCTAssertEqual(first, "silent", "held: open and unanswered")
        script.set(.unverified, kernel: kernel(egoHash, team: ego.teamID))
        let second = try await connect()
        XCTAssertEqual(second, "silent", "known as the same browser, and held as the same browser")
        XCTAssertEqual(asked, [ego, ego])
        XCTAssertTrue(served.isEmpty, "nothing it sends reaches the bridge")
        XCTAssertTrue(peers.allSatisfy(\.isEmpty), "never a connected profile")
    }

    func testABrowserUpdatedBeforeItEverConnectedIsTurnedAwayAndMustRestart() async throws {
        script.set(.unverified, kernel: KernelCodeStatus(
            flags: KernelCodeStatus.valid, cdhash: chromeHash, teamID: chrome.teamID, start: ProcessStart.of(getpid())!
        ))
        let answer = try await connect()
        XCTAssertEqual(answer, "closed", "turned away as before")
        XCTAssertTrue(asked.isEmpty, "nobody is asked about a browser that is not known")
        XCTAssertTrue(served.isEmpty)
        XCTAssertTrue(browsers.mustRestart(getpid()))
    }

    func testAnUpdatedProgramWithAnotherHashIsNotTheRecordedBrowser() async throws {
        script.set(passed(chrome, chromeHash))
        _ = try await connect()
        served = []
        asked = []
        // Another program, valid to the kernel, claiming the same team: its hash was never verified.
        script.set(.unverified, kernel: kernel(updatedHash))
        let answer = try await connect()
        XCTAssertEqual(answer, "closed")
        XCTAssertTrue(asked.isEmpty)
        XCTAssertTrue(served.isEmpty)
    }
}

/// The panel's first line: docs/UX.md, "A browser that updated itself".
@MainActor
final class RestartBannerTests: XCTestCase {
    private var directory: URL!
    private var session: VaultSession?
    private var defaults: UserDefaults!
    private var suite = ""
    private static let egoID = "com.example.passwordpie-tests.ego"

    override func setUpWithError() throws {
        try XCTSkipUnless(BrowserBridge.chromeSupported, "Chrome is in the direct channel only")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("passwordpie-restart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", directory.appendingPathComponent("test.kdbx").path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        suite = "passwordpie-restart-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        ChromiumBrowsers.assume(Self.egoID, isChromium: true)
    }

    override func tearDownWithError() throws {
        ChromiumBrowsers.assume(Self.egoID, isChromium: nil)
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        defaults?.removePersistentDomain(forName: suite)
        session = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func bridge() -> BrowserBridge {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        self.session = session
        let bridge = BrowserBridge(session: session, defaults: defaults, browsers: VerifiedBrowsers(started: { _ in start }))
        bridge.identityOfRunning = { _ in nil }
        return bridge
    }

    func testTheLineSaysToRestartOnlyTheBrowserWhoseExtensionTried() {
        let bridge = bridge()
        let chromeID = BrowserBridge.chromeBundleID
        XCTAssertEqual(bridge.banner(frontBundleID: chromeID, pid: 500, name: "Google Chrome"), .addChrome, "no extension tried: Chrome's line")

        XCTAssertEqual(bridge.browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }, .mustRestart)
        let line = bridge.banner(frontBundleID: chromeID, pid: 500, name: "Google Chrome")
        XCTAssertEqual(line, .restartBrowser(subject: "Chrome"))
        XCTAssertEqual(line?.title, "Restart Chrome to Reconnect")
        // Another process of the same browser (a second copy, or Chrome after its restart) keeps Chrome's line.
        XCTAssertEqual(bridge.banner(frontBundleID: chromeID, pid: 501, name: "Google Chrome"), .addChrome)
        XCTAssertEqual(bridge.banner(frontBundleID: chromeID), .addChrome, "the process in front is not known")
        // Another app in front has no line.
        XCTAssertNil(bridge.banner(frontBundleID: "com.apple.TextEdit", pid: 500, name: "TextEdit"))
    }

    func testTheRestartLineComesBeforeTheQuestionAndGoesWhenTheBrowserIsLetIn() {
        let bridge = bridge()
        bridge.setApproval(.denied, bundleID: Self.egoID, teamID: ego.teamID, name: "ego lite")
        XCTAssertEqual(bridge.banner(frontBundleID: Self.egoID, pid: 500, name: "ego lite"), .allowBrowser(name: "ego lite"))
        // Until it restarts it cannot be asked about, or connect.
        _ = bridge.browsers.ruleConnection(from: 500, .unverified) { kernel(egoHash, team: ego.teamID) }
        XCTAssertEqual(bridge.banner(frontBundleID: Self.egoID, pid: 500, name: "ego lite"), .restartBrowser(subject: "“ego lite”"))
        // Let in after all: the line follows the usual rules again.
        _ = bridge.browsers.ruleConnection(from: 500, passed(ego, egoHash)) { nil }
        XCTAssertEqual(bridge.banner(frontBundleID: Self.egoID, pid: 500, name: "ego lite"), .allowBrowser(name: "ego lite"))
    }

    func testAConnectedProfileInFrontHasNoLine() {
        let bridge = bridge()
        _ = bridge.browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }
        let peer = BridgePeer(.chrome, link: 1)
        bridge.connectionsChanged([peer], apps: [peer: chrome])
        XCTAssertNil(bridge.banner(frontBundleID: BrowserBridge.chromeBundleID, pid: 500, name: "Google Chrome"))
    }

    func testThePanelHearsWhenABrowserMustRestart() async {
        let bridge = bridge()
        let heard = expectation(description: "the panel's line is asked for again")
        let watch = bridge.objectWillChange.sink { heard.fulfill() }
        _ = bridge.browsers.ruleConnection(from: 500, .unverified) { kernel(chromeHash) }
        await fulfillment(of: [heard], timeout: 5)
        watch.cancel()
    }

    func testTheLineIsWordsAndNotAButton() {
        XCTAssertFalse(ExtensionBanner.restartBrowser(subject: "Chrome").isAction)
        XCTAssertTrue(ExtensionBanner.addChrome.isAction)
        XCTAssertTrue(ExtensionBanner.enableSafari.isAction)
        XCTAssertTrue(ExtensionBanner.allowBrowser(name: "ego lite").isAction)
        // Clicking it opens nothing and asks nothing.
        let bridge = bridge()
        var opened = 0
        var questions = 0
        bridge.openInBrowser = { _, _ in opened += 1 }
        bridge.askToAllow = { _, _ in questions += 1 }
        bridge.install(.restartBrowser(subject: "Chrome"), in: FrontApp(bundleID: BrowserBridge.chromeBundleID, bundleURL: nil))
        XCTAssertEqual(opened, 0)
        XCTAssertEqual(questions, 0)
    }

    func testHowTheLineNamesTheBrowser() {
        XCTAssertEqual(ExtensionBanner.restartSubject(bundleID: "com.google.Chrome", name: "Google Chrome"), "Chrome")
        XCTAssertEqual(ExtensionBanner.restartSubject(bundleID: "com.google.Chrome.beta", name: "Google Chrome Beta"), "Chrome Beta")
        XCTAssertEqual(ExtensionBanner.restartSubject(bundleID: "com.google.Chrome.canary", name: "anything"), "Chrome Canary")
        XCTAssertEqual(ExtensionBanner.restartSubject(bundleID: "com.citrolabs.ego.lite", name: "ego lite"), "“ego lite”", "another browser's own name is quoted")
        XCTAssertEqual(ExtensionBanner.restartSubject(bundleID: "com.example.fake", name: "Chrome"), "“Chrome”")
        XCTAssertEqual(ExtensionBanner.restartSubject(bundleID: "com.example.fake", name: nil), "This Browser")
        XCTAssertEqual(ExtensionBanner.restartSubject(bundleID: nil, name: "  "), "This Browser")
    }

    func testTheLineFitsThePanel() {
        // The row is as wide as the panel, and its words start after the icon: Chrome's line must not be cut off.
        let room = Metrics.width - MenuMetrics.titleX - 10
        for subject in ["Chrome", "Chrome Canary", "“ego lite”", "“Microsoft Edge”", "This Browser"] {
            let title = ExtensionBanner.restartBrowser(subject: subject).title
            let width = (title as NSString).size(withAttributes: [.font: MenuMetrics.font]).width
            XCTAssertLessThanOrEqual(width, room, title)
        }
    }

    func testTheRuleByItself() {
        func line(front: Bool, denied: String? = nil, restart: String? = nil, supported: Bool = true) -> ExtensionBanner? {
            extensionBanner(
                frontBundleID: BrowserBridge.chromeBundleID, chromeInFront: front, safariEnabled: true,
                chromeSupported: supported, deniedName: denied, restartSubject: restart
            )
        }
        XCTAssertEqual(line(front: false), .addChrome)
        XCTAssertEqual(line(front: false, restart: "Chrome"), .restartBrowser(subject: "Chrome"))
        XCTAssertEqual(line(front: false, denied: "ego lite", restart: "“ego lite”"), .restartBrowser(subject: "“ego lite”"))
        XCTAssertNil(line(front: true, restart: "Chrome"), "connected")
        XCTAssertNil(line(front: false, restart: "Chrome", supported: false), "the App Store version has no Chrome extension")
        XCTAssertNil(extensionBanner(
            frontBundleID: BrowserBridge.safariBundleID, chromeInFront: false, safariEnabled: true, chromeSupported: true, restartSubject: "Chrome"
        ))
    }
}

/// Return on a login that no extension can fill: docs/UX.md, "Fill in the browser".
@MainActor
final class FillPageInFrontTests: XCTestCase {
    private var directory: URL!
    private var session: VaultSession!
    private var defaults: UserDefaults!
    private var suite = ""
    private var typed: [[FillKeystroke]] = []
    private var pages: [URL] = []
    private var pauses: [TimeInterval] = []
    private var hidden = 0
    private var events: [String] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("passwordpie-fillpage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", directory.appendingPathComponent("test.kdbx").path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        suite = "passwordpie-fillpage-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        defaults?.removePersistentDomain(forName: suite)
        session = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func entry(url: String = "https://github.com/login", password: String = "hunter2") -> VaultEntry {
        var entry = VaultEntry()
        entry.title = "GitHub"
        entry.url = url
        entry.username = "octocat"
        entry.password = password
        return entry
    }

    /// An unlocked database with one GitHub login, and a session that records what it would type and open: nothing is
    /// typed, opened or asked of Accessibility.
    private func github(url: String = "https://github.com/login") throws -> UUID {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        session.saveEditing(entry(url: url))
        session.canTypeKeystrokes = { true }
        session.typeKeystrokes = { [weak self] in
            self?.typed.append($0)
            self?.events.append("type")
        }
        session.openWebPage = { [weak self] in
            self?.pages.append($0)
            self?.events.append("open")
        }
        session.afterFillPause = { [weak self] seconds, work in
            self?.pauses.append(seconds)
            work()
        }
        session.hidePanel = { [weak self] in
            self?.hidden += 1
            self?.events.append("hide")
        }
        self.session = session
        return try XCTUnwrap(session.allEntries.first { $0.title == "GitHub" }).id
    }

    private let keystrokes: [FillKeystroke] = [.text("octocat"), .tab, .text("hunter2")]

    // MARK: Return, in the session

    func testReturnTypesIntoTheSignInPageInFrontInsteadOfOpeningTheSiteAgain() throws {
        let id = try github()
        var asked = 0
        session.signInPageCheck = { [weak self] _, _ in
            { answer in
                asked += 1
                self?.events.append("check")
                answer(true)
            }
        }
        session.fill(id, .fillOrOpen)
        XCTAssertEqual(typed, [keystrokes])
        XCTAssertTrue(pages.isEmpty, "the site is not opened again")
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(events, ["hide", "check", "type"], "asked once the panel gave the keyboard back, right before typing")
        XCTAssertEqual(pauses, [VaultSession.focusPause])
    }

    func testReturnOpensTheSiteAsBeforeWhenThePageInFrontIsNotItsSignInPage() throws {
        let id = try github()
        session.signInPageCheck = { _, _ in { $0(false) } }
        session.fill(id, .fillOrOpen)
        XCTAssertEqual(pages, [URL(string: "https://github.com/login")!])
        XCTAssertEqual(typed, [keystrokes])
        XCTAssertEqual(events, ["hide", "open", "type"])
        XCTAssertEqual(pauses, [VaultSession.focusPause, VaultSession.pageLoadPause], "the page gets its time to load")
    }

    func testReturnOverAnAppThatIsNoBrowserInFrontIsOpenAndFillAsBefore() throws {
        let id = try github()
        session.signInPageCheck = { _, _ in nil }
        session.fill(id, .fillOrOpen)
        XCTAssertEqual(events, ["open", "hide", "type"])
        XCTAssertEqual(pauses, [VaultSession.pageLoadPause])
        XCTAssertEqual(typed, [keystrokes])
    }

    func testReturnOnALoginWithNoOpenableAddressNeverAsksAndTypesAfterTheFocusPause() throws {
        let id = try github(url: "")
        session.signInPageCheck = { _, _ in
            XCTFail("no website to open, so no page to compare")
            return nil
        }
        session.fill(id, .fillOrOpen)
        XCTAssertEqual(events, ["hide", "type"])
        XCTAssertEqual(pauses, [VaultSession.focusPause])
        XCTAssertTrue(pages.isEmpty)
        XCTAssertEqual(typed, [keystrokes])
    }

    func testOpenAndFillAndFillNeverAskAboutThePage() throws {
        let id = try github()
        session.signInPageCheck = { _, _ in
            XCTFail("only Return asks")
            return nil
        }
        session.fill(id, .openAndFill)
        XCTAssertEqual(events, ["open", "hide", "type"])
        events = []
        session.fill(id, .fill)
        XCTAssertEqual(events, ["hide", "type"])
        events = []
        session.fill(id, .open)
        XCTAssertEqual(events, ["open", "hide"])
    }

    func testAFillThroughTheExtensionAsksNothingAndTypesNothing() throws {
        let id = try github()
        session.browserFill = { _, _, _ in true }
        session.signInPageCheck = { _, _ in
            XCTFail("the extension filled")
            return nil
        }
        session.fill(id, .fillOrOpen)
        XCTAssertTrue(typed.isEmpty)
        XCTAssertTrue(pages.isEmpty)
    }

    // MARK: Which page counts

    func testOnlyAPageOfTheAccountsSiteCounts() {
        let github = entry()
        XCTAssertTrue(typesIntoPageInFront(entry: github, preferredWebsite: nil, signInPageURL: "https://github.com/login"))
        XCTAssertTrue(typesIntoPageInFront(entry: github, preferredWebsite: nil, signInPageURL: "https://gist.github.com/session"), "the same site")
        XCTAssertFalse(typesIntoPageInFront(entry: github, preferredWebsite: nil, signInPageURL: "https://github.com.evil.example/login"))
        XCTAssertFalse(typesIntoPageInFront(entry: github, preferredWebsite: nil, signInPageURL: "https://example.com/login"))
        XCTAssertFalse(typesIntoPageInFront(entry: github, preferredWebsite: nil, signInPageURL: "http://github.com/login"), "no step down from https")
        XCTAssertFalse(typesIntoPageInFront(entry: github, preferredWebsite: nil, signInPageURL: nil), "no sign-in form with the caret in it")
        XCTAssertFalse(typesIntoPageInFront(entry: entry(password: ""), preferredWebsite: nil, signInPageURL: "https://github.com/login"))
        // The website the person picked in the account's details.
        XCTAssertTrue(typesIntoPageInFront(entry: github, preferredWebsite: "https://github.example.org", signInPageURL: "https://github.example.org/sso"))
    }

    func testWhatAccessibilityMustSayOfTheCaret() {
        typealias Focused = BrowserURLReader.FocusedElement
        let field = kAXTextFieldRole as String
        let page = "https://github.com/login"
        XCTAssertEqual(
            BrowserURLReader.signInPageURL(of: Focused(role: field, subrole: nil, webAreas: [page], passwordFieldOnPage: true)), page,
            "the username field of a page that shows a password field"
        )
        XCTAssertNil(
            BrowserURLReader.signInPageURL(of: Focused(role: field, subrole: kAXSecureTextFieldSubrole as String, webAreas: [page], passwordFieldOnPage: true)),
            "the caret in the password field: the username would be typed into it, and the password into what follows"
        )
        XCTAssertNil(
            BrowserURLReader.signInPageURL(of: Focused(role: field, subrole: nil, webAreas: [], passwordFieldOnPage: false)),
            "the address bar: typing there would send the password to the search suggestions"
        )
        XCTAssertNil(BrowserURLReader.signInPageURL(of: Focused(role: field, subrole: nil, webAreas: [], passwordFieldOnPage: true)))
        XCTAssertNil(
            BrowserURLReader.signInPageURL(of: Focused(role: field, subrole: nil, webAreas: [page], passwordFieldOnPage: false)),
            "a search box on a page without a sign-in form"
        )
        XCTAssertNil(
            BrowserURLReader.signInPageURL(of: Focused(role: "AXWebArea", subrole: nil, webAreas: [page], passwordFieldOnPage: true)),
            "the caret is in no field: the keys would be the page's shortcuts"
        )
        XCTAssertNil(BrowserURLReader.signInPageURL(of: Focused(role: kAXButtonRole as String, subrole: nil, webAreas: [page], passwordFieldOnPage: true)))
        XCTAssertNil(
            BrowserURLReader.signInPageURL(of: Focused(role: field, subrole: nil, webAreas: ["https://ads.example/frame", page], passwordFieldOnPage: true)),
            "a frame inside the page may be another site's"
        )
        XCTAssertNil(BrowserURLReader.signInPageURL(of: Focused(role: field, subrole: nil, webAreas: [nil], passwordFieldOnPage: true)))
        XCTAssertNil(BrowserURLReader.signInPageURL(of: Focused(role: field, subrole: nil, webAreas: ["chrome://settings"], passwordFieldOnPage: true)))
        XCTAssertNil(BrowserURLReader.signInPageURL(of: Focused(role: nil, subrole: nil, webAreas: [page], passwordFieldOnPage: true)))
    }

    // MARK: The bridge's check

    /// `verified` is whether the app's signature says it is the browser it calls itself; `frontNow` the app in front
    /// when the answer comes.
    private func bridgeCheck(front: FrontApp?, page: String?, website: String? = nil, verified: Bool = true, frontNow: pid_t? = nil) async -> Bool? {
        let session = VaultSession(writes: .inline)
        self.session = session
        let bridge = BrowserBridge(session: session, defaults: defaults)
        let read = Read()
        bridge.readSignInPage = { pid in
            read.pids.append(pid)
            return page
        }
        bridge.isVerifiedBrowser = { pid, browser in
            read.verified.append("\(pid) \(browser.rawValue)")
            return verified
        }
        bridge.frontmostPID = { frontNow ?? front?.pid }
        guard let check = bridge.signInPageCheck(entry(), website: website, front: front) else {
            XCTAssertTrue(read.pids.isEmpty, "nothing is read for an app that is no browser in front")
            XCTAssertTrue(read.verified.isEmpty)
            return nil
        }
        let answered = expectation(description: "answered")
        var result = false
        check { onPage in
            result = onPage
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 5)
        XCTAssertEqual(read.verified.count, 1, "its signature is checked every time")
        XCTAssertEqual(read.pids, verified ? [front?.pid].compactMap { $0 } : [], "only a verified browser's own process is read")
        return result
    }

    private final class Read: @unchecked Sendable {
        var pids: [pid_t] = []
        var verified: [String] = []
    }

    func testAnAppThatOnlySaysItIsABrowserIsNeverTypedInto() async {
        // Its bundle ID and its accessibility tree are its own words: a sign-in page of the account's site, it says.
        let fake = FrontApp(bundleID: BrowserBridge.chromeBundleID, bundleURL: URL(fileURLWithPath: "/tmp/Fake Chrome.app"), inFront: true, pid: 4242)
        let unverified = await bridgeCheck(front: fake, page: "https://github.com/login", verified: false)
        XCTAssertEqual(unverified, false, "Return opens the website in the real browser, as before")
        let fakeSafari = FrontApp(bundleID: BrowserBridge.safariBundleID, bundleURL: URL(fileURLWithPath: "/tmp/Safari.app"), inFront: true, pid: 77)
        let unsigned = await bridgeCheck(front: fakeSafari, page: "https://github.com/login", verified: false)
        XCTAssertEqual(unsigned, false)
    }

    func testNothingIsTypedWhenAnotherAppCameToTheFrontMeanwhile() async {
        let chromeApp = FrontApp(bundleID: BrowserBridge.chromeBundleID, bundleURL: URL(fileURLWithPath: "/tmp/Test Chrome.app"), inFront: true, pid: 4242)
        let moved = await bridgeCheck(front: chromeApp, page: "https://github.com/login", frontNow: 9999)
        XCTAssertEqual(moved, false, "the keystrokes would go to that app")
        let same = await bridgeCheck(front: chromeApp, page: "https://github.com/login", frontNow: 4242)
        XCTAssertEqual(same, true)
    }

    func testByItselfTheBridgeVerifiesNoBrowserItWasNotGivenACheckFor() {
        // The real check is set where the bridge is made; this process is neither Safari nor a Chromium browser.
        let session = VaultSession(writes: .inline)
        self.session = session
        let bridge = BrowserBridge(session: session, defaults: defaults)
        XCTAssertFalse(bridge.isVerifiedBrowser(getpid(), .chrome))
        XCTAssertFalse(bridge.isVerifiedBrowser(getpid(), .safari))
        XCTAssertNil(BrowserBridge.verifiedChromiumBrowser(getpid(), browsers: VerifiedBrowsers()))
    }

    func testTheBridgeAsksOnlyOfABrowserThatIsInFront() async {
        let chromeApp = URL(fileURLWithPath: "/tmp/Test Chrome.app")
        let chromeID = BrowserBridge.chromeBundleID
        let onGitHub = await bridgeCheck(front: FrontApp(bundleID: chromeID, bundleURL: chromeApp, inFront: true, pid: 4242), page: "https://github.com/login")
        XCTAssertEqual(onGitHub, true)
        let elsewhere = await bridgeCheck(front: FrontApp(bundleID: chromeID, bundleURL: chromeApp, inFront: true, pid: 4242), page: "https://example.com/login")
        XCTAssertEqual(elsewhere, false)
        let noForm = await bridgeCheck(front: FrontApp(bundleID: chromeID, bundleURL: chromeApp, inFront: true, pid: 4242), page: nil)
        XCTAssertEqual(noForm, false)
        let safari = await bridgeCheck(front: FrontApp(bundleID: BrowserBridge.safariBundleID, bundleURL: URL(fileURLWithPath: "/Applications/Safari.app"), inFront: true, pid: 77), page: "https://github.com/login")
        XCTAssertEqual(safari, true, "any browser PasswordPie knows, with or without an extension")
        // Not in front (the panel opened over Preferences), no process known, or not a browser: Return is as before.
        let behind = await bridgeCheck(front: FrontApp(bundleID: chromeID, bundleURL: chromeApp, inFront: false, pid: 4242), page: "https://github.com/login")
        XCTAssertNil(behind)
        let unknown = await bridgeCheck(front: FrontApp(bundleID: chromeID, bundleURL: chromeApp, inFront: true), page: "https://github.com/login")
        XCTAssertNil(unknown)
        let editor = await bridgeCheck(front: FrontApp(bundleID: "com.apple.TextEdit", bundleURL: nil, inFront: true, pid: 9), page: "https://github.com/login")
        XCTAssertNil(editor)
        let none = await bridgeCheck(front: nil, page: "https://github.com/login")
        XCTAssertNil(none)
    }
}
