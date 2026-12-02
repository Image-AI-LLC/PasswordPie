import Darwin
import Foundation
import XCTest
@testable import PasswordPieBridge

/// The kernel's word on a running process's code, and the host's rule that leans on it: docs/BROWSER_EXTENSION.md,
/// "A browser updated on disk".
final class KernelCodeStatusTests: XCTestCase {
    private let code = Data(repeating: 0xAB, count: 20)
    private let start = ProcessStart(seconds: 1, microseconds: 2)

    private func status(flags: UInt32, cdhash: Data? = nil, team: String? = "EQHXZ8M8AV") -> KernelCodeStatus {
        KernelCodeStatus(flags: flags, cdhash: cdhash ?? code, teamID: team, start: start)
    }

    func testOnlyValidNeverDebuggedTeamSignedCodeCounts() {
        let signed: UInt32 = 0x2000_0000
        XCTAssertTrue(status(flags: signed | KernelCodeStatus.valid).runsTeamSignedCodeIntact)
        XCTAssertTrue(status(flags: 0x2201_7b01).runsTeamSignedCodeIntact, "a browser's flags, as read on a Mac")
        XCTAssertFalse(status(flags: signed).runsTeamSignedCodeIntact, "a page no longer matched: the signature went invalid")
        XCTAssertFalse(
            status(flags: signed | KernelCodeStatus.valid | KernelCodeStatus.debugged).runsTeamSignedCodeIntact,
            "a debugged process may run anything"
        )
        XCTAssertFalse(status(flags: signed | KernelCodeStatus.valid, team: nil).runsTeamSignedCodeIntact, "ad-hoc signed, or Apple's own")
        XCTAssertFalse(status(flags: signed | KernelCodeStatus.valid, team: "").runsTeamSignedCodeIntact)
        XCTAssertFalse(status(flags: signed | KernelCodeStatus.valid, cdhash: Data()).runsTeamSignedCodeIntact)
        XCTAssertFalse(status(flags: signed | KernelCodeStatus.valid, cdhash: Data(count: 20)).runsTeamSignedCodeIntact, "no hash")
    }

    // MARK: The host's rule

    private var browser: BrowserProcessCheck {
        .browser(VerifiedBrowser(
            identity: ChromiumBrowserIdentity(
                bundleID: "com.google.Chrome", teamID: ChromiumBrowserIdentity.googleTeamID,
                bundleURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"), name: "Google Chrome", signer: "Google LLC"
            ),
            cdhash: code
        ))
    }

    func testTheHostConnectsForABrowserWithoutAskingTheKernel() {
        XCTAssertTrue(ChromiumBrowserCheck.hostMayConnect(browser) {
            XCTFail("the full check passed: the kernel is not asked")
            return nil
        })
    }

    func testTheHostStillRefusesAParentTheDiskSaysIsNoBrowser() {
        let intact = status(flags: KernelCodeStatus.valid)
        XCTAssertFalse(ChromiumBrowserCheck.hostMayConnect(.notBrowser) { intact }, "validly signed, and not a browser: as before")
    }

    func testTheHostLetsTheAppDecideWhenTheDiskNoLongerMatchesAnIntactParent() {
        XCTAssertTrue(ChromiumBrowserCheck.hostMayConnect(.unverified) { self.status(flags: KernelCodeStatus.valid) })
    }

    func testTheHostRefusesAParentTheKernelDoesNotVouchFor() {
        XCTAssertFalse(ChromiumBrowserCheck.hostMayConnect(.unverified) { nil }, "no signature at all")
        XCTAssertFalse(ChromiumBrowserCheck.hostMayConnect(.unverified) { self.status(flags: 0x2000_0000) }, "not valid")
        XCTAssertFalse(ChromiumBrowserCheck.hostMayConnect(.unverified) {
            self.status(flags: KernelCodeStatus.valid | KernelCodeStatus.debugged)
        }, "debugged")
        XCTAssertFalse(ChromiumBrowserCheck.hostMayConnect(.unverified) { self.status(flags: KernelCodeStatus.valid, team: nil) }, "ad-hoc")
    }
}

/// `csops` is for the direct download only: the App Store build has no Chrome host and must hold none of it.
final class KernelCodeChannelTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")

    func testOnlyDirectChannelCodeNamesTheKernelCall() throws {
        var naming: [String] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("\"csops\"") || text.contains("csops(") else { continue }
            naming.append(file.lastPathComponent)
            // Every use sits between `#if PP_DIRECT` and its `#endif`, which closes the file.
            let guarded = try XCTUnwrap(text.range(of: "\n#if PP_DIRECT\n"), file.lastPathComponent)
            let first = try XCTUnwrap([text.range(of: "\"csops\""), text.range(of: "csops(")].compactMap { $0?.lowerBound }.min())
            XCTAssertLessThan(guarded.lowerBound, first, file.lastPathComponent)
            XCTAssertTrue(text.hasSuffix("#endif\n"), file.lastPathComponent)
            XCTAssertNil(text.range(of: "#else", range: guarded.upperBound..<text.endIndex), file.lastPathComponent)
        }
        XCTAssertEqual(naming, ["KernelCode.swift"], "one place asks the kernel")
    }

    func testThisBuildHasTheReaderOnlyInTheDirectChannel() throws {
        let reader = try String(contentsOf: Self.sources.appendingPathComponent("PasswordPieBridge/KernelCode.swift"), encoding: .utf8)
        XCTAssertTrue(reader.contains("public enum KernelCode {"))
        let package = try String(contentsOf: Self.sources.deletingLastPathComponent().appendingPathComponent("Package.swift"), encoding: .utf8)
        // The bridge and the host get PP_DIRECT from the same switch as the app, so `PP_MAS=1` leaves it out of all three.
        for target in ["PasswordPieBridge", "PasswordPieBrowserHost"] {
            let start = try XCTUnwrap(package.range(of: "name: \"\(target)\","), target)
            let settings = try XCTUnwrap(package.range(of: "swiftSettings:", range: start.upperBound..<package.endIndex), target)
            let line = package[settings.lowerBound...].prefix { $0 != "\n" }
            XCTAssertTrue(line.contains("+ channelSettings"), "\(target): \(line)")
        }
    }
}

#if PP_DIRECT
/// What a scripted kernel answers: C calls cannot capture, so the script is here.
private enum ScriptedKernel {
    nonisolated(unsafe) static var hashes: [UInt8] = []
    nonisolated(unsafe) static var hashReads = 0
    nonisolated(unsafe) static var flags: UInt32 = 0

    static let call: KernelCode.CSOps = { _, operation, buffer, size in
        switch operation {
        case KernelCode.cdhashOperation:
            let value = hashes[min(hashReads, hashes.count - 1)]
            hashReads += 1
            memset(buffer, Int32(value), size)
            return 0
        case KernelCode.statusOperation:
            buffer?.storeBytes(of: flags, as: UInt32.self)
            return 0
        default:
            errno = ENOENT
            return -1
        }
    }
}

/// One answer from the kernel is three calls: they must be about one program.
final class KernelCodeReadTests: XCTestCase {
    func testAProcessThatBecameAnotherProgramDuringTheReadGivesNothing() {
        ScriptedKernel.flags = KernelCodeStatus.valid
        // The same program before and after the flags were read.
        ScriptedKernel.hashes = [0xAA, 0xAA]
        ScriptedKernel.hashReads = 0
        let steady = KernelCode.status(ofProcess: getpid(), csops: ScriptedKernel.call)
        XCTAssertEqual(steady?.cdhash, Data(repeating: 0xAA, count: 20))
        XCTAssertEqual(steady?.flags, KernelCodeStatus.valid)
        XCTAssertEqual(ScriptedKernel.hashReads, 2, "read before the flags and again after them")
        // An exec in between: the first hash was the old program's, the flags are the new one's.
        ScriptedKernel.hashes = [0xAA, 0xBB]
        ScriptedKernel.hashReads = 0
        XCTAssertNil(KernelCode.status(ofProcess: getpid(), csops: ScriptedKernel.call))
    }

    /// Why the hash is read twice: a pid and a start time do not name a program.
    func testAnExecKeepsThePidAndTheStartTimeAndBringsAnotherProgram() throws {
        // A shell that waits for a line, then execs sleep.
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "read line; exec /bin/sleep 30"]
        let input = Pipe()
        shell.standardInput = input
        try shell.run()
        defer { shell.terminate() }
        let pid = shell.processIdentifier
        let before = try XCTUnwrap(KernelCode.status(ofProcess: pid))
        input.fileHandleForWriting.write(Data("go\n".utf8))
        var after = before
        let deadline = Date().addingTimeInterval(5)
        while after.cdhash == before.cdhash, Date() < deadline {
            usleep(20_000)
            after = KernelCode.status(ofProcess: pid) ?? after
        }
        XCTAssertNotEqual(after.cdhash, before.cdhash, "another program")
        XCTAssertEqual(after.start, before.start, "in the same process")
    }
}

/// The system layer with real processes and no window: a team-signed program is copied to a folder of its own and
/// started, then the file is replaced by another signed program, as a browser's updater replaces the browser. The
/// process is started suspended and never runs a line of its code: the kernel has loaded its signature by then, which
/// is all these tests read.
final class StaleSignatureSystemTests: XCTestCase {
    private var folder: URL!
    private var children: [pid_t] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pp-stale-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for pid in children {
            kill(pid, SIGKILL)
            var status: Int32 = 0
            waitpid(pid, &status, 0)
        }
        children = []
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    /// Starts `executable` suspended, as a child of this process.
    private func startSuspended(_ executable: URL) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED))
        var pid: pid_t = 0
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup(executable.path), nil]
        defer { arguments.forEach { free($0) } }
        let result = posix_spawn(&pid, executable.path, nil, &attributes, arguments, environ)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        children.append(pid)
        return pid
    }

    /// Single-file programs signed by a developer team, as most Macs have them: the helper tools inside installed
    /// apps (every Chromium browser and Electron app has a `chrome_crashpad_handler`; PasswordPie has its host and its
    /// command-line tool). An app's main executable is no use: its signature binds the bundle around it. Xcode's own
    /// tools are no use either: the kernel counts them as Apple's and names no team for them.
    private func candidates() -> [URL] {
        let manager = FileManager.default
        let folders = ["/Applications", NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0) }
        var found: [URL] = []
        for app in folders.flatMap({ (try? manager.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] })
        where app.pathExtension == "app" {
            let contents = app.appendingPathComponent("Contents")
            var places = [contents.appendingPathComponent("Helpers"), contents.appendingPathComponent("MacOS")]
            let frameworks = (try? manager.contentsOfDirectory(at: contents.appendingPathComponent("Frameworks"), includingPropertiesForKeys: nil)) ?? []
            for framework in frameworks where framework.pathExtension == "framework" {
                places.append(framework.appendingPathComponent("Helpers"))
                let versions = (try? manager.contentsOfDirectory(at: framework.appendingPathComponent("Versions"), includingPropertiesForKeys: nil)) ?? []
                places += versions.map { $0.appendingPathComponent("Helpers") }
            }
            for place in places {
                for file in (try? manager.contentsOfDirectory(at: place, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])) ?? [] {
                    let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                    guard values?.isRegularFile == true, values?.isSymbolicLink != true, (values?.fileSize ?? .max) < 32 << 20,
                          manager.isExecutableFile(atPath: file.path) else { continue }
                    found.append(file)
                }
            }
        }
        // Helpers first: they are the ones that stand alone.
        return found.sorted { ($0.path.contains("/Helpers/") ? 0 : 1, $0.path) < ($1.path.contains("/Helpers/") ? 0 : 1, $1.path) }
    }

    private static var programs: [(original: URL, cdhash: Data)]?

    /// Two different team-signed programs, each proven to pass the full check from a folder of its own while it
    /// runs, and to be team-signed code to the kernel. Looked for once.
    private func twoSignedPrograms() throws -> [(copy: URL, cdhash: Data)] {
        if Self.programs == nil {
            var found: [(original: URL, cdhash: Data)] = []
            for (index, original) in candidates().prefix(60).enumerated() where found.count < 2 {
                let copy = folder.appendingPathComponent("candidate-\(index)")
                guard (try? FileManager.default.copyItem(at: original, to: copy)) != nil,
                      let pid = try? startSuspended(copy),
                      let signature = PeerIdentity.verifiedSignature(ofProcess: pid),
                      KernelCode.status(ofProcess: pid)?.runsTeamSignedCodeIntact == true,
                      !found.contains(where: { $0.cdhash == signature.cdhash }) else { continue }
                found.append((original, signature.cdhash))
            }
            Self.programs = found
        }
        guard let programs = Self.programs, programs.count == 2 else {
            throw XCTSkip("this Mac has no two team-signed single-file programs inside its apps (a Chromium browser's or an Electron app's helper tools)")
        }
        return try programs.enumerated().map { index, program in
            let copy = folder.appendingPathComponent("program-\(index)")
            try FileManager.default.copyItem(at: program.original, to: copy)
            return (copy, program.cdhash)
        }
    }

    func testTheKernelKeepsNamingTheProgramAfterItsFileIsReplaced() throws {
        let programs = try twoSignedPrograms()
        let path = folder.appendingPathComponent("browser")
        try FileManager.default.copyItem(at: programs[0].copy, to: path)
        let pid = try startSuspended(path)

        // Before: the disk-bound check passes, and the kernel names the same program, valid, never debugged, with the
        // team the signature on disk names.
        let signature = try XCTUnwrap(PeerIdentity.verifiedSignature(ofProcess: pid))
        XCTAssertEqual(signature.cdhash, programs[0].cdhash)
        let before = try XCTUnwrap(KernelCode.status(ofProcess: pid))
        XCTAssertEqual(before.cdhash, signature.cdhash, "what the full check saw is what the kernel loaded")
        XCTAssertEqual(before.teamID, signature.teamID)
        XCTAssertTrue(before.runsTeamSignedCodeIntact)
        XCTAssertEqual(before.start, ProcessStart.of(pid))

        // The update: another signed program takes the file's place, as a rename, which is how updaters do it. The
        // process keeps running the old file.
        let update = folder.appendingPathComponent("browser.new")
        try FileManager.default.copyItem(at: programs[1].copy, to: update)
        XCTAssertEqual(rename(update.path, path.path), 0)

        // After: the disk-bound check fails, and the kernel's answer has not changed.
        XCTAssertNil(PeerIdentity.verifiedSignature(ofProcess: pid), "the code on disk does not match what is running")
        XCTAssertEqual(ChromiumBrowserCheck.check(ofProcess: pid), .unverified)
        let after = try XCTUnwrap(KernelCode.status(ofProcess: pid))
        XCTAssertEqual(after.cdhash, signature.cdhash, "the kernel still names the program that runs")
        XCTAssertNotEqual(after.cdhash, programs[1].cdhash, "not the one on disk")
        XCTAssertEqual(after, before)
        XCTAssertTrue(after.runsTeamSignedCodeIntact)

        // A program started from the replaced file is the other one, to both.
        let fresh = try startSuspended(path)
        XCTAssertEqual(PeerIdentity.verifiedSignature(ofProcess: fresh)?.cdhash, programs[1].cdhash)
        XCTAssertEqual(KernelCode.status(ofProcess: fresh)?.cdhash, programs[1].cdhash)
    }

    /// Safari is told by Apple's own signature (`anchor apple`). A developer's program is signed through Apple too
    /// (`anchor apple generic`), and must not pass as Apple's under its own identifier.
    func testADevelopersProgramIsNotApplesOwn() throws {
        let programs = try twoSignedPrograms()
        let pid = try startSuspended(programs[0].copy)
        let signature = try XCTUnwrap(PeerIdentity.verifiedSignature(ofProcess: pid))
        XCTAssertFalse(PeerIdentity.isAppleCode(ofProcess: pid, identifier: signature.identifier))
        let apple = try startSuspended(URL(fileURLWithPath: "/bin/sleep"))
        XCTAssertTrue(PeerIdentity.isAppleCode(ofProcess: apple, identifier: "com.apple.sleep"))
    }

    func testTheKernelSaysNothingOfAProcessThatIsGone() throws {
        let programs = try twoSignedPrograms()
        let pid = try startSuspended(programs[0].copy)
        XCTAssertNotNil(KernelCode.status(ofProcess: pid))
        kill(pid, SIGKILL)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        children.removeAll { $0 == pid }
        XCTAssertNil(KernelCode.status(ofProcess: pid))
        XCTAssertNil(ProcessStart.of(pid))
        XCTAssertNil(KernelCode.status(ofProcess: 0))
        XCTAssertNil(KernelCode.status(ofProcess: -1))
    }

    func testCodeWithoutATeamIsNotTeamSignedToTheKernel() throws {
        // Apple's own: valid, and no team.
        let pid = try startSuspended(URL(fileURLWithPath: "/bin/sleep"))
        let apple = try XCTUnwrap(KernelCode.status(ofProcess: pid))
        XCTAssertNotEqual(apple.flags & KernelCodeStatus.valid, 0)
        XCTAssertEqual(apple.flags & KernelCodeStatus.debugged, 0)
        XCTAssertNil(apple.teamID)
        XCTAssertFalse(apple.runsTeamSignedCodeIntact)
        XCTAssertFalse(ChromiumBrowserCheck.hostMayConnect(.unverified) { apple }, "the host refuses a parent that names no team")
        XCTAssertEqual(ChromiumBrowserCheck.check(ofProcess: pid), .unverified, "and the full check never took it for a browser")
    }
}
#endif
