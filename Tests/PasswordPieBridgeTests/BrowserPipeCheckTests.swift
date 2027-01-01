import Darwin
import Foundation
import XCTest
@testable import PasswordPieBridge

/// Unit tests for pipe-peer ownership verification using scripted process and descriptor snapshots.
final class BrowserPipeCheckUnitTests: XCTestCase {
    private let hostPID: pid_t = 200
    private let parentPID: pid_t = 100
    private let otherPID: pid_t = 300
    private let hostStart = ProcessStart(seconds: 10, microseconds: 20)
    private let parentStart = ProcessStart(seconds: 5, microseconds: 6)

    private let stdinHost = BrowserPipeCheck.PipeEnd(
        handle: 0x1001, peerHandle: 0x1002, openFlags: UInt32(FREAD), statusFlags: 0
    )
    private let stdinPeer = BrowserPipeCheck.PipeEnd(
        handle: 0x1002, peerHandle: 0x1001, openFlags: UInt32(FWRITE), statusFlags: 0
    )
    private let stdoutHost = BrowserPipeCheck.PipeEnd(
        handle: 0x2001, peerHandle: 0x2002, openFlags: UInt32(FWRITE), statusFlags: 0
    )
    private let stdoutPeer = BrowserPipeCheck.PipeEnd(
        handle: 0x2002, peerHandle: 0x2001, openFlags: UInt32(FREAD), statusFlags: 0
    )

    private final class ScriptedSystem: @unchecked Sendable {
        private let lock = NSLock()
        var parentByPID: [pid_t: pid_t?]
        var startByPID: [pid_t: ProcessStart?]
        var pidList: [pid_t]?
        var fdLists: [pid_t: BrowserPipeCheck.FDListResult]
        var pipeInfos: [String: BrowserPipeCheck.PipeInfoResult]
        var sleeps: [useconds_t] = []
        var onSleep: (() -> Void)?
        var afterFirstScanHook: (() -> Void)?
        private var didRunPostScanHook = false

        init(base: BrowserPipeCheckUnitTests) {
            parentByPID = [base.hostPID: base.parentPID]
            startByPID = [base.hostPID: base.hostStart, base.parentPID: base.parentStart]
            pidList = [base.hostPID, base.parentPID, base.otherPID]
            fdLists = [
                base.parentPID: .descriptors([10, 11]),
                base.otherPID: .descriptors([])
            ]
            pipeInfos = [
                Self.key(base.hostPID, STDIN_FILENO): .pipe(base.stdinHost),
                Self.key(base.hostPID, STDOUT_FILENO): .pipe(base.stdoutHost),
                Self.key(base.parentPID, 10): .pipe(base.stdinPeer),
                Self.key(base.parentPID, 11): .pipe(base.stdoutPeer)
            ]
        }

        static func key(_ pid: pid_t, _ fd: Int32) -> String { "\(pid):\(fd)" }

        func makeSystem(triggerPostScanOnPID: pid_t? = nil) -> BrowserPipeCheck.System {
            BrowserPipeCheck.System(
                parentPID: { [self] pid in
                    lock.lock(); defer { lock.unlock() }
                    return parentByPID[pid] ?? nil
                },
                processStart: { [self] pid in
                    lock.lock(); defer { lock.unlock() }
                    return startByPID[pid] ?? nil
                },
                allPIDs: { [self] in
                    lock.lock(); defer { lock.unlock() }
                    return pidList
                },
                pipeFDs: { [self] pid in
                    lock.lock()
                    let result = fdLists[pid] ?? .descriptors([])
                    if let trigger = triggerPostScanOnPID, pid == trigger, !didRunPostScanHook {
                        didRunPostScanHook = true
                        let hook = afterFirstScanHook
                        lock.unlock()
                        hook?()
                        return result
                    }
                    lock.unlock()
                    return result
                },
                pipeInfo: { [self] pid, fd in
                    lock.lock(); defer { lock.unlock() }
                    return pipeInfos[Self.key(pid, fd)] ?? .unavailable
                },
                sleepMicroseconds: { [self] delay in
                    lock.lock()
                    sleeps.append(delay)
                    let hook = onSleep
                    lock.unlock()
                    hook?()
                }
            )
        }
    }

    private func shared(_ end: BrowserPipeCheck.PipeEnd) -> BrowserPipeCheck.PipeEnd {
        BrowserPipeCheck.PipeEnd(
            handle: end.handle,
            peerHandle: end.peerHandle,
            openFlags: end.openFlags,
            statusFlags: end.statusFlags | UInt32(PROC_FP_SHARED)
        )
    }

    func testSoleParentHoldingBothUnsharedPeerEndsIsAccepted() {
        let scripted = ScriptedSystem(base: self)
        XCTAssertTrue(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: scripted.makeSystem()))
        XCTAssertTrue(scripted.sleeps.isEmpty)
    }

    func testInvalidPIDsOrMismatchedParentAreRejected() {
        let scripted = ScriptedSystem(base: self)
        let system = scripted.makeSystem()
        XCTAssertFalse(BrowserPipeCheck.verify(host: 0, parent: parentPID, system: system))
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: 1, system: system))
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: hostPID, system: system))
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, maxAttempts: 0, system: system))

        scripted.parentByPID[hostPID] = 999
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: scripted.makeSystem()))

        let missingHostStart = ScriptedSystem(base: self)
        missingHostStart.startByPID[hostPID] = nil
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: missingHostStart.makeSystem()))

        let missingParentStart = ScriptedSystem(base: self)
        missingParentStart.startByPID[parentPID] = nil
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: missingParentStart.makeSystem()))
    }

    func testNonPipeStdinOrStdoutIsRejected() {
        for failure: BrowserPipeCheck.PipeInfoResult in [.unavailable, .failed] {
            let badStdin = ScriptedSystem(base: self)
            badStdin.pipeInfos[ScriptedSystem.key(hostPID, STDIN_FILENO)] = failure
            XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: badStdin.makeSystem()))

            let badStdout = ScriptedSystem(base: self)
            badStdout.pipeInfos[ScriptedSystem.key(hostPID, STDOUT_FILENO)] = failure
            XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: badStdout.makeSystem()))
        }
    }

    func testZeroHandlesAndClosedPeersAreRejected() {
        let zeroStdin = ScriptedSystem(base: self)
        zeroStdin.pipeInfos[ScriptedSystem.key(hostPID, STDIN_FILENO)] = .pipe(
            .init(handle: 0, peerHandle: 0x1002, openFlags: UInt32(FREAD), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: zeroStdin.makeSystem()))

        let zeroStdinPeer = ScriptedSystem(base: self)
        zeroStdinPeer.pipeInfos[ScriptedSystem.key(hostPID, STDIN_FILENO)] = .pipe(
            .init(handle: 0x1001, peerHandle: 0, openFlags: UInt32(FREAD), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: zeroStdinPeer.makeSystem()))

        let zeroStdout = ScriptedSystem(base: self)
        zeroStdout.pipeInfos[ScriptedSystem.key(hostPID, STDOUT_FILENO)] = .pipe(
            .init(handle: 0, peerHandle: 0x2002, openFlags: UInt32(FWRITE), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: zeroStdout.makeSystem()))

        let closedStdoutPeer = ScriptedSystem(base: self)
        closedStdoutPeer.pipeInfos[ScriptedSystem.key(hostPID, STDOUT_FILENO)] = .pipe(
            .init(handle: 0x2001, peerHandle: 0, openFlags: UInt32(FWRITE), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: closedStdoutPeer.makeSystem()))
    }

    func testSamePipeForStdinAndStdoutIsRejected() {
        let scripted = ScriptedSystem(base: self)
        scripted.pipeInfos[ScriptedSystem.key(hostPID, STDOUT_FILENO)] = .pipe(
            .init(handle: stdinHost.peerHandle, peerHandle: stdinHost.handle, openFlags: UInt32(FWRITE), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: scripted.makeSystem()))
    }

    func testUnexpectedPipeDirectionsAreRejected() {
        let hostStdinWrite = ScriptedSystem(base: self)
        hostStdinWrite.pipeInfos[ScriptedSystem.key(hostPID, STDIN_FILENO)] = .pipe(
            .init(handle: stdinHost.handle, peerHandle: stdinHost.peerHandle, openFlags: UInt32(FWRITE), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: hostStdinWrite.makeSystem()))

        let hostStdoutRead = ScriptedSystem(base: self)
        hostStdoutRead.pipeInfos[ScriptedSystem.key(hostPID, STDOUT_FILENO)] = .pipe(
            .init(handle: stdoutHost.handle, peerHandle: stdoutHost.peerHandle, openFlags: UInt32(FREAD), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: hostStdoutRead.makeSystem()))

        let parentStdinPeerRead = ScriptedSystem(base: self)
        parentStdinPeerRead.pipeInfos[ScriptedSystem.key(parentPID, 10)] = .pipe(
            .init(handle: stdinPeer.handle, peerHandle: stdinPeer.peerHandle, openFlags: UInt32(FREAD), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentStdinPeerRead.makeSystem()))

        let parentStdoutPeerWrite = ScriptedSystem(base: self)
        parentStdoutPeerWrite.pipeInfos[ScriptedSystem.key(parentPID, 11)] = .pipe(
            .init(handle: stdoutPeer.handle, peerHandle: stdoutPeer.peerHandle, openFlags: UInt32(FWRITE), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentStdoutPeerWrite.makeSystem()))
    }

    func testMissingOrDuplicatePeerInParentIsRejected() {
        let missingStdin = ScriptedSystem(base: self)
        missingStdin.fdLists[parentPID] = .descriptors([11])
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: missingStdin.makeSystem()))

        let missingStdout = ScriptedSystem(base: self)
        missingStdout.fdLists[parentPID] = .descriptors([10])
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: missingStdout.makeSystem()))

        let duplicatePeer = ScriptedSystem(base: self)
        duplicatePeer.fdLists[parentPID] = .descriptors([10, 11, 12])
        duplicatePeer.pipeInfos[ScriptedSystem.key(parentPID, 12)] = .pipe(stdinPeer)
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: duplicatePeer.makeSystem()))
    }

    func testSharedParentPeerOrUnexplainedSharedHostEndIsRejectedWithoutRetry() {
        let sharedParentPeer = ScriptedSystem(base: self)
        sharedParentPeer.pipeInfos[ScriptedSystem.key(parentPID, 10)] = .pipe(shared(stdinPeer))
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: sharedParentPeer.makeSystem()))
        XCTAssertTrue(sharedParentPeer.sleeps.isEmpty)

        let sharedParentStdoutPeer = ScriptedSystem(base: self)
        sharedParentStdoutPeer.pipeInfos[ScriptedSystem.key(parentPID, 11)] = .pipe(shared(stdoutPeer))
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: sharedParentStdoutPeer.makeSystem()))
        XCTAssertTrue(sharedParentStdoutPeer.sleeps.isEmpty)

        let mismatchedStdinPeer = ScriptedSystem(base: self)
        mismatchedStdinPeer.pipeInfos[ScriptedSystem.key(parentPID, 10)] = .pipe(
            .init(handle: stdinPeer.handle, peerHandle: 0x9999, openFlags: stdinPeer.openFlags, statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: mismatchedStdinPeer.makeSystem()))

        let mismatchedStdoutPeer = ScriptedSystem(base: self)
        mismatchedStdoutPeer.pipeInfos[ScriptedSystem.key(parentPID, 11)] = .pipe(
            .init(handle: stdoutPeer.handle, peerHandle: 0x9999, openFlags: stdoutPeer.openFlags, statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: mismatchedStdoutPeer.makeSystem()))

        let mismatchedParentChildEnd = ScriptedSystem(base: self)
        mismatchedParentChildEnd.fdLists[parentPID] = .descriptors([10, 11, 12])
        mismatchedParentChildEnd.pipeInfos[ScriptedSystem.key(parentPID, 12)] = .pipe(
            .init(handle: stdinHost.handle, peerHandle: 0x9999, openFlags: stdinHost.openFlags, statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: mismatchedParentChildEnd.makeSystem()))

        let mismatchedParentStdoutChildEnd = ScriptedSystem(base: self)
        mismatchedParentStdoutChildEnd.fdLists[parentPID] = .descriptors([10, 11, 12])
        mismatchedParentStdoutChildEnd.pipeInfos[ScriptedSystem.key(parentPID, 12)] = .pipe(
            .init(handle: stdoutHost.handle, peerHandle: 0x9999, openFlags: stdoutHost.openFlags, statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: mismatchedParentStdoutChildEnd.makeSystem()))

        let unrelatedParentPeerMatch = ScriptedSystem(base: self)
        unrelatedParentPeerMatch.fdLists[parentPID] = .descriptors([10, 11, 12])
        unrelatedParentPeerMatch.pipeInfos[ScriptedSystem.key(parentPID, 12)] = .pipe(
            .init(handle: 0x8888, peerHandle: stdinHost.handle, openFlags: UInt32(FWRITE), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: unrelatedParentPeerMatch.makeSystem()))

        let sharedHostStdin = ScriptedSystem(base: self)
        sharedHostStdin.pipeInfos[ScriptedSystem.key(hostPID, STDIN_FILENO)] = .pipe(shared(stdinHost))
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: sharedHostStdin.makeSystem()))
        XCTAssertTrue(sharedHostStdin.sleeps.isEmpty)

        let sharedHostStdout = ScriptedSystem(base: self)
        sharedHostStdout.pipeInfos[ScriptedSystem.key(hostPID, STDOUT_FILENO)] = .pipe(shared(stdoutHost))
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: sharedHostStdout.makeSystem()))
        XCTAssertTrue(sharedHostStdout.sleeps.isEmpty)
    }

    func testHostEndClearedBetweenInitialReadAndParentScanRetries() {
        let race = ScriptedSystem(base: self)
        race.pipeInfos[ScriptedSystem.key(hostPID, STDIN_FILENO)] = .pipe(shared(stdinHost))
        race.pipeInfos[ScriptedSystem.key(hostPID, STDOUT_FILENO)] = .pipe(shared(stdoutHost))
        race.afterFirstScanHook = {
            // Simulate parent closing both temporary child-end descriptors right after the initial host pipe read.
            race.pipeInfos[ScriptedSystem.key(self.hostPID, STDIN_FILENO)] = .pipe(self.stdinHost)
            race.pipeInfos[ScriptedSystem.key(self.hostPID, STDOUT_FILENO)] = .pipe(self.stdoutHost)
        }
        XCTAssertTrue(BrowserPipeCheck.verify(
            host: hostPID,
            parent: parentPID,
            maxAttempts: 3,
            retryDelayMicroseconds: 100,
            system: race.makeSystem(triggerPostScanOnPID: parentPID)
        ))
        XCTAssertEqual(race.sleeps, [100])
    }

    func testOnlyDirectChannelUsesLiveLibproc() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let markers = ["proc_listallpids", "PROC_PIDLISTFDS", "PROC_PIDFDPIPEINFO"]
        var matching: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard let first = markers.compactMap({ text.range(of: $0)?.lowerBound }).min() else { continue }
            matching.append(file.lastPathComponent)
            let guarded = try XCTUnwrap(text.range(of: "\n#if PP_DIRECT\n"), file.lastPathComponent)
            XCTAssertLessThan(guarded.lowerBound, first, file.lastPathComponent)
            XCTAssertTrue(text.hasSuffix("#endif\n"), file.lastPathComponent)
        }
        XCTAssertEqual(matching, ["BrowserPipeCheck.swift"])
        let checkSource = try String(contentsOf: sources.appendingPathComponent("PasswordPieBridge/BrowserPipeCheck.swift"), encoding: .utf8)
        XCTAssertTrue(checkSource.contains("#else\n        return false\n        #endif"))
    }

    func testParentHoldingChildEndRetriesUntilClosedOrBudgetExpires() {
        let transient = ScriptedSystem(base: self)
        transient.fdLists[parentPID] = .descriptors([10, 11, 12])
        transient.pipeInfos[ScriptedSystem.key(hostPID, STDIN_FILENO)] = .pipe(shared(stdinHost))
        transient.pipeInfos[ScriptedSystem.key(parentPID, 12)] = .pipe(shared(stdinHost))
        transient.onSleep = {
            transient.fdLists[self.parentPID] = .descriptors([10, 11])
            transient.pipeInfos[ScriptedSystem.key(self.hostPID, STDIN_FILENO)] = .pipe(self.stdinHost)
            transient.pipeInfos[ScriptedSystem.key(self.parentPID, 12)] = nil
        }
        XCTAssertTrue(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, maxAttempts: 3, retryDelayMicroseconds: 100, system: transient.makeSystem()))
        XCTAssertEqual(transient.sleeps, [100])

        let transientStdout = ScriptedSystem(base: self)
        transientStdout.fdLists[parentPID] = .descriptors([10, 11, 12])
        transientStdout.pipeInfos[ScriptedSystem.key(hostPID, STDOUT_FILENO)] = .pipe(shared(stdoutHost))
        transientStdout.pipeInfos[ScriptedSystem.key(parentPID, 12)] = .pipe(shared(stdoutHost))
        transientStdout.onSleep = {
            transientStdout.fdLists[self.parentPID] = .descriptors([10, 11])
            transientStdout.pipeInfos[ScriptedSystem.key(self.hostPID, STDOUT_FILENO)] = .pipe(self.stdoutHost)
            transientStdout.pipeInfos[ScriptedSystem.key(self.parentPID, 12)] = nil
        }
        XCTAssertTrue(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, maxAttempts: 3, retryDelayMicroseconds: 100, system: transientStdout.makeSystem()))
        XCTAssertEqual(transientStdout.sleeps, [100])

        let persistent = ScriptedSystem(base: self)
        persistent.fdLists[parentPID] = .descriptors([10, 11, 12])
        persistent.pipeInfos[ScriptedSystem.key(hostPID, STDIN_FILENO)] = .pipe(shared(stdinHost))
        persistent.pipeInfos[ScriptedSystem.key(parentPID, 12)] = .pipe(shared(stdinHost))
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, maxAttempts: 3, retryDelayMicroseconds: 100, system: persistent.makeSystem()))
        XCTAssertEqual(persistent.sleeps, [100, 100])
    }

    func testThirdProcessHoldingAnyPipeHandleIsRejected() {
        for end in [stdinPeer, stdoutPeer, stdinHost, stdoutHost] {
            let scripted = ScriptedSystem(base: self)
            scripted.fdLists[otherPID] = .descriptors([7])
            scripted.pipeInfos[ScriptedSystem.key(otherPID, 7)] = .pipe(end)
            XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: scripted.makeSystem()))
        }

        let matchingPeerOnly = ScriptedSystem(base: self)
        matchingPeerOnly.fdLists[otherPID] = .descriptors([7])
        matchingPeerOnly.pipeInfos[ScriptedSystem.key(otherPID, 7)] = .pipe(
            .init(handle: 0x9999, peerHandle: stdinHost.handle, openFlags: UInt32(FWRITE), statusFlags: 0)
        )
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: matchingPeerOnly.makeSystem()))
    }

    func testProcessAndDescriptorEnumerationErrorsBehaveFailClosed() {
        let noPIDs = ScriptedSystem(base: self)
        noPIDs.pidList = nil
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: noPIDs.makeSystem()))

        for result: BrowserPipeCheck.FDListResult in [.skipped, .failed] {
            let parentFDsFail = ScriptedSystem(base: self)
            parentFDsFail.fdLists[parentPID] = result
            XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentFDsFail.makeSystem()))
        }

        let otherSkipped = ScriptedSystem(base: self)
        otherSkipped.fdLists[otherPID] = .skipped
        XCTAssertTrue(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: otherSkipped.makeSystem()))

        let otherFailed = ScriptedSystem(base: self)
        otherFailed.fdLists[otherPID] = .failed
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: otherFailed.makeSystem()))

        let parentUnrelatedClosed = ScriptedSystem(base: self)
        parentUnrelatedClosed.fdLists[parentPID] = .descriptors([10, 11, 99])
        parentUnrelatedClosed.pipeInfos[ScriptedSystem.key(parentPID, 99)] = .unavailable
        XCTAssertTrue(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentUnrelatedClosed.makeSystem()))

        let parentPipeInfoFailed = ScriptedSystem(base: self)
        parentPipeInfoFailed.fdLists[parentPID] = .descriptors([10, 11, 99])
        parentPipeInfoFailed.pipeInfos[ScriptedSystem.key(parentPID, 99)] = .failed
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentPipeInfoFailed.makeSystem()))

        let otherClosed = ScriptedSystem(base: self)
        otherClosed.fdLists[otherPID] = .descriptors([4])
        otherClosed.pipeInfos[ScriptedSystem.key(otherPID, 4)] = .unavailable
        XCTAssertTrue(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: otherClosed.makeSystem()))

        let otherFailedInfo = ScriptedSystem(base: self)
        otherFailedInfo.fdLists[otherPID] = .descriptors([4])
        otherFailedInfo.pipeInfos[ScriptedSystem.key(otherPID, 4)] = .failed
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: otherFailedInfo.makeSystem()))
    }

    func testStateChangesDuringScanAreRejectedByPostScanRecheck() {
        let parentChanged = ScriptedSystem(base: self)
        parentChanged.afterFirstScanHook = { parentChanged.parentByPID[self.hostPID] = 1 }
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentChanged.makeSystem(triggerPostScanOnPID: otherPID)))

        let hostStartChanged = ScriptedSystem(base: self)
        hostStartChanged.afterFirstScanHook = {
            hostStartChanged.startByPID[self.hostPID] = ProcessStart(seconds: 99, microseconds: 1)
        }
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: hostStartChanged.makeSystem(triggerPostScanOnPID: otherPID)))

        let parentStartChanged = ScriptedSystem(base: self)
        parentStartChanged.afterFirstScanHook = {
            parentStartChanged.startByPID[self.parentPID] = ProcessStart(seconds: 99, microseconds: 2)
        }
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentStartChanged.makeSystem(triggerPostScanOnPID: otherPID)))

        let hostStdinSharedAfterScan = ScriptedSystem(base: self)
        hostStdinSharedAfterScan.afterFirstScanHook = {
            hostStdinSharedAfterScan.pipeInfos[ScriptedSystem.key(self.hostPID, STDIN_FILENO)] = .pipe(self.shared(self.stdinHost))
        }
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: hostStdinSharedAfterScan.makeSystem(triggerPostScanOnPID: otherPID)))

        let parentStdinPeerSharedAfterScan = ScriptedSystem(base: self)
        parentStdinPeerSharedAfterScan.afterFirstScanHook = {
            parentStdinPeerSharedAfterScan.pipeInfos[ScriptedSystem.key(self.parentPID, 10)] = .pipe(self.shared(self.stdinPeer))
        }
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentStdinPeerSharedAfterScan.makeSystem(triggerPostScanOnPID: otherPID)))

        let parentPeerSharedAfterScan = ScriptedSystem(base: self)
        parentPeerSharedAfterScan.afterFirstScanHook = {
            parentPeerSharedAfterScan.pipeInfos[ScriptedSystem.key(self.parentPID, 11)] = .pipe(self.shared(self.stdoutPeer))
        }
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: parentPeerSharedAfterScan.makeSystem(triggerPostScanOnPID: otherPID)))

        let hostStdoutReplacedAfterScan = ScriptedSystem(base: self)
        hostStdoutReplacedAfterScan.afterFirstScanHook = {
            hostStdoutReplacedAfterScan.pipeInfos[ScriptedSystem.key(self.hostPID, STDOUT_FILENO)] = .pipe(
                .init(handle: 0x3001, peerHandle: 0x3002, openFlags: UInt32(FWRITE), statusFlags: 0)
            )
        }
        XCTAssertFalse(BrowserPipeCheck.verify(host: hostPID, parent: parentPID, system: hostStdoutReplacedAfterScan.makeSystem(triggerPostScanOnPID: otherPID)))
    }
}

#if PP_DIRECT
/// Integration tests for pipe-peer ownership verification against real Darwin pipes, sockets, and processes.
final class BrowserPipeCheckSystemTests: XCTestCase {
    private var children: [pid_t] = []
    private var openFDs: [Int32] = []
    private var tempDirs: [URL] = []

    override func tearDown() {
        for pid in children {
            kill(pid, SIGKILL)
            var status: Int32 = 0
            waitpid(pid, &status, 0)
        }
        children = []
        for fd in openFDs where fd >= 0 {
            close(fd)
        }
        openFDs = []
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs = []
    }

    private func trackFD(_ fd: Int32) -> Int32 {
        if fd >= 0 { openFDs.append(fd) }
        return fd
    }

    private func closeTracked(_ fd: Int32) {
        if let index = openFDs.firstIndex(of: fd) {
            openFDs.remove(at: index)
        }
        close(fd)
    }

    private func makePipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&fds), 0)
        guard fds[0] >= 0, fds[1] >= 0 else {
            throw POSIXError(.EIO)
        }
        return (trackFD(fds[0]), trackFD(fds[1]))
    }

    private func spawnSleep(stdinFD: Int32, stdoutFD: Int32, inheritFD: Int32? = nil) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }

        posix_spawn_file_actions_adddup2(&actions, stdinFD, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stdoutFD, STDOUT_FILENO)
        if let inheritFD {
            posix_spawn_file_actions_addinherit_np(&actions, inheritFD)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("60"), nil]
        defer { argv.forEach { free($0) } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, "/bin/sleep", &actions, &attributes, argv, environ)
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO)
        }
        children.append(pid)
        return pid
    }

    private func spawnExclusiveChild() throws -> (pid: pid_t, toChildWrite: Int32, fromChildRead: Int32) {
        let toChild = try makePipe()
        let fromChild = try makePipe()
        let pid = try spawnSleep(stdinFD: toChild.read, stdoutFD: fromChild.write)
        closeTracked(toChild.read)
        closeTracked(fromChild.write)
        return (pid, toChild.write, fromChild.read)
    }

    func testExclusiveParentPipeOwnershipIsAccepted() throws {
        let session = try spawnExclusiveChild()
        XCTAssertTrue(BrowserPipeCheck.verify(host: session.pid, parent: getpid()))
    }

    func testNonPipeStdinAndStdoutAreRejected() throws {
        let devNull = trackFD(open("/dev/null", O_RDWR))
        XCTAssertGreaterThanOrEqual(devNull, 0)
        let nullChild = try spawnSleep(stdinFD: devNull, stdoutFD: devNull)
        XCTAssertFalse(BrowserPipeCheck.verify(host: nullChild, parent: getpid()))

        var pair: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        let sockA = trackFD(pair[0])
        let sockB = trackFD(pair[1])
        let sockChild = try spawnSleep(stdinFD: sockA, stdoutFD: sockA)
        closeTracked(sockA)
        XCTAssertFalse(BrowserPipeCheck.verify(host: sockChild, parent: getpid()))
        closeTracked(sockB)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pp-fifo-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        let fifoPath = dir.appendingPathComponent("in.fifo").path
        XCTAssertEqual(mkfifo(fifoPath, 0o600), 0)
        let fifoFD = trackFD(open(fifoPath, O_RDWR))
        XCTAssertGreaterThanOrEqual(fifoFD, 0)
        let fromChild = try makePipe()
        let fifoChild = try spawnSleep(stdinFD: fifoFD, stdoutFD: fromChild.write)
        closeTracked(fromChild.write)
        XCTAssertFalse(BrowserPipeCheck.verify(host: fifoChild, parent: getpid()))
    }

    func testSamePipeAndReversedDirectionsAreRejected() throws {
        let shared = try makePipe()
        let samePipeChild = try spawnSleep(stdinFD: shared.read, stdoutFD: shared.write)
        closeTracked(shared.read)
        closeTracked(shared.write)
        XCTAssertFalse(BrowserPipeCheck.verify(host: samePipeChild, parent: getpid()))

        let pipeA = try makePipe()
        let pipeB = try makePipe()
        let reversedChild = try spawnSleep(stdinFD: pipeA.write, stdoutFD: pipeB.read)
        closeTracked(pipeA.write)
        closeTracked(pipeB.read)
        XCTAssertFalse(BrowserPipeCheck.verify(host: reversedChild, parent: getpid()))
    }

    func testClosedPeerEndIsRejected() throws {
        let session = try spawnExclusiveChild()
        closeTracked(session.toChildWrite)
        XCTAssertFalse(BrowserPipeCheck.verify(host: session.pid, parent: getpid()))
    }

    func testDuplicatePeerDescriptorInParentIsRejected() throws {
        let session = try spawnExclusiveChild()
        let duplicate = trackFD(dup(session.toChildWrite))
        XCTAssertGreaterThanOrEqual(duplicate, 0)
        XCTAssertFalse(BrowserPipeCheck.verify(host: session.pid, parent: getpid()))
        closeTracked(duplicate)
        XCTAssertTrue(BrowserPipeCheck.verify(host: session.pid, parent: getpid()))
    }

    func testExtraPeerDescriptorHeldByAnotherProcessIsRejected() throws {
        let devNull = trackFD(open("/dev/null", O_RDWR))
        XCTAssertGreaterThanOrEqual(devNull, 0)

        let toChild = try makePipe()
        let fromChild = try makePipe()
        let host = try spawnSleep(stdinFD: toChild.read, stdoutFD: fromChild.write)
        let extra = try spawnSleep(stdinFD: devNull, stdoutFD: devNull, inheritFD: toChild.write)
        closeTracked(toChild.read)
        closeTracked(fromChild.write)

        // Both parent and third process hold the peer end.
        XCTAssertFalse(BrowserPipeCheck.verify(host: host, parent: getpid()))

        // Even after parent drops its peer descriptor, the third process still holds it.
        closeTracked(toChild.write)
        XCTAssertFalse(BrowserPipeCheck.verify(host: host, parent: getpid()))

        kill(extra, SIGKILL)
        var status: Int32 = 0
        waitpid(extra, &status, 0)
        children.removeAll { $0 == extra }
    }

    func testExtraHostEndHeldByAnotherProcessIsRejected() throws {
        let devNull = trackFD(open("/dev/null", O_RDWR))
        XCTAssertGreaterThanOrEqual(devNull, 0)

        let toChild = try makePipe()
        let fromChild = try makePipe()
        let host = try spawnSleep(stdinFD: toChild.read, stdoutFD: fromChild.write)
        _ = try spawnSleep(stdinFD: devNull, stdoutFD: devNull, inheritFD: fromChild.write)
        closeTracked(toChild.read)
        closeTracked(fromChild.write)

        XCTAssertFalse(BrowserPipeCheck.verify(host: host, parent: getpid()))
    }

    func testPeerDescriptorQueuedOverUnixSocketIsRejected() throws {
        let session = try spawnExclusiveChild()
        var pair: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        let sender = trackFD(pair[0])
        let receiver = trackFD(pair[1])

        var byte: UInt8 = 0x50
        let align = MemoryLayout<UInt32>.size
        let alignUp: (Int) -> Int = { ($0 + align - 1) & ~(align - 1) }
        let hdrSize = alignUp(MemoryLayout<cmsghdr>.size)
        let payloadSize = MemoryLayout<Int32>.size
        let controlSpace = hdrSize + alignUp(payloadSize)
        var control = [UInt8](repeating: 0, count: controlSpace)
        var fdToSend = session.toChildWrite
        let sent = withUnsafeMutablePointer(to: &byte) { bytePointer -> Int in
            var iov = iovec(iov_base: bytePointer, iov_len: 1)
            return withUnsafeMutablePointer(to: &iov) { iovPointer -> Int in
                control.withUnsafeMutableBytes { raw -> Int in
                    var header = cmsghdr(
                        cmsg_len: socklen_t(hdrSize + payloadSize),
                        cmsg_level: SOL_SOCKET,
                        cmsg_type: SCM_RIGHTS
                    )
                    memcpy(raw.baseAddress!, &header, MemoryLayout<cmsghdr>.size)
                    memcpy(raw.baseAddress!.advanced(by: hdrSize), &fdToSend, payloadSize)
                    var message = msghdr()
                    message.msg_iov = iovPointer
                    message.msg_iovlen = 1
                    message.msg_control = raw.baseAddress
                    message.msg_controllen = socklen_t(controlSpace)
                    return sendmsg(sender, &message, 0)
                }
            }
        }
        XCTAssertEqual(sent, 1)
        XCTAssertFalse(BrowserPipeCheck.verify(host: session.pid, parent: getpid()))

        closeTracked(sender)
        closeTracked(receiver)
        XCTAssertTrue(BrowserPipeCheck.verify(host: session.pid, parent: getpid()))
    }

    func testPeerDescriptorRetainedByFileportIsRejected() throws {
        typealias FileportMakeport = @convention(c) (Int32, UnsafeMutablePointer<mach_port_name_t>) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "fileport_makeport") else {
            throw XCTSkip("fileport_makeport unavailable")
        }
        let makeport = unsafeBitCast(symbol, to: FileportMakeport.self)
        let session = try spawnExclusiveChild()
        var port: mach_port_name_t = 0
        XCTAssertEqual(makeport(session.fromChildRead, &port), 0)
        var portAllocated = true
        defer {
            if portAllocated { mach_port_deallocate(mach_task_self_, port) }
        }
        XCTAssertFalse(BrowserPipeCheck.verify(host: session.pid, parent: getpid()))
        XCTAssertEqual(mach_port_deallocate(mach_task_self_, port), KERN_SUCCESS)
        portAllocated = false
        XCTAssertTrue(BrowserPipeCheck.verify(host: session.pid, parent: getpid()))
    }

    func testTransientlyOpenChildEndInParentSettlesAndPersistentOneFails() throws {
        let toChild = try makePipe()
        let fromChild = try makePipe()
        let host = try spawnSleep(stdinFD: toChild.read, stdoutFD: fromChild.write)
        closeTracked(fromChild.write)

        let childEnd = toChild.read
        let closed = expectation(description: "parent closed child end")
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(25)) {
            close(childEnd)
            closed.fulfill()
        }
        if let index = openFDs.firstIndex(of: childEnd) {
            openFDs.remove(at: index)
        }
        XCTAssertTrue(BrowserPipeCheck.verify(host: host, parent: getpid()))
        wait(for: [closed], timeout: 2)

        let stuckTo = try makePipe()
        let stuckFrom = try makePipe()
        let stuckHost = try spawnSleep(stdinFD: stuckTo.read, stdoutFD: stuckFrom.write)
        closeTracked(stuckFrom.write)
        XCTAssertFalse(BrowserPipeCheck.verify(
            host: stuckHost,
            parent: getpid(),
            maxAttempts: 4,
            retryDelayMicroseconds: 5_000,
            system: .live
        ))
    }

    func testInvalidPIDsFailClosedWithoutCrashing() {
        XCTAssertFalse(BrowserPipeCheck.verify(host: 0, parent: getpid()))
        XCTAssertFalse(BrowserPipeCheck.verify(host: -1, parent: getpid()))
        XCTAssertFalse(BrowserPipeCheck.verify(host: 999_999, parent: getpid()))
        XCTAssertFalse(BrowserPipeCheck.verify(host: getpid(), parent: 0))
    }
}
#endif
