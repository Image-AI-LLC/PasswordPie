import Darwin
import Foundation

/// Verifies that a browser host process communicates over two distinct pipes whose peer ends are held exclusively by
/// its validated parent process. Direct channel only: the App Store build has no browser host and fails closed.
public enum BrowserPipeCheck {
    struct PipeEnd: Equatable, Sendable {
        let handle: UInt64
        let peerHandle: UInt64
        let openFlags: UInt32
        let statusFlags: UInt32

        var isShared: Bool { statusFlags & UInt32(PROC_FP_SHARED) != 0 }
        var isReadOnly: Bool { (openFlags & UInt32(FREAD | FWRITE)) == UInt32(FREAD) }
        var isWriteOnly: Bool { (openFlags & UInt32(FREAD | FWRITE)) == UInt32(FWRITE) }
    }

    enum FDListResult: Equatable, Sendable {
        case descriptors([Int32])
        case skipped
        case failed
    }

    enum PipeInfoResult: Equatable, Sendable {
        case pipe(PipeEnd)
        case unavailable
        case failed
    }

    enum PassResult: Equatable, Sendable {
        case verified
        case parentStillHoldsChildEnd
        case rejected
    }

    struct System: Sendable {
        let parentPID: @Sendable (pid_t) -> pid_t?
        let processStart: @Sendable (pid_t) -> ProcessStart?
        let allPIDs: @Sendable () -> [pid_t]?
        let pipeFDs: @Sendable (pid_t) -> FDListResult
        let pipeInfo: @Sendable (pid_t, Int32) -> PipeInfoResult
        let sleepMicroseconds: @Sendable (useconds_t) -> Void
    }

    /// Returns true only when `host`'s stdin and stdout are distinct pipes with expected directions and `parent` is the
    /// sole holder of both peer ends, with no extra descriptor holding either end in any process.
    public static func verify(host: pid_t, parent: pid_t) -> Bool {
        #if PP_DIRECT
        return verify(host: host, parent: parent, system: .live)
        #else
        return false
        #endif
    }

    static func verify(
        host: pid_t,
        parent: pid_t,
        maxAttempts: Int = 40,
        retryDelayMicroseconds: useconds_t = 5_000,
        system: System
    ) -> Bool {
        guard maxAttempts > 0 else { return false }
        for attempt in 0..<maxAttempts {
            switch verifyPass(host: host, parent: parent, system: system) {
            case .verified:
                return true
            case .rejected:
                return false
            case .parentStillHoldsChildEnd:
                guard attempt + 1 < maxAttempts else { return false }
                system.sleepMicroseconds(retryDelayMicroseconds)
            }
        }
        return false
    }

    static func verifyPass(host: pid_t, parent: pid_t, system: System) -> PassResult {
        guard host > 0, parent > 1, host != parent else { return .rejected }
        guard system.parentPID(host) == parent else { return .rejected }
        guard let hostStart = system.processStart(host),
              let parentStart = system.processStart(parent) else { return .rejected }

        guard case .pipe(let stdinEnd) = system.pipeInfo(host, STDIN_FILENO),
              case .pipe(let stdoutEnd) = system.pipeInfo(host, STDOUT_FILENO) else { return .rejected }
        guard stdinEnd.handle != 0, stdinEnd.peerHandle != 0,
              stdoutEnd.handle != 0, stdoutEnd.peerHandle != 0 else { return .rejected }

        let handles: Set<UInt64> = [stdinEnd.handle, stdinEnd.peerHandle, stdoutEnd.handle, stdoutEnd.peerHandle]
        guard handles.count == 4 else { return .rejected }
        guard stdinEnd.isReadOnly, stdoutEnd.isWriteOnly else { return .rejected }

        guard case .descriptors(let parentPipeFDs) = system.pipeFDs(parent) else { return .rejected }
        var stdinPeerFD: Int32?
        var stdoutPeerFD: Int32?
        var parentHoldsStdinHostEnd = false
        var parentHoldsStdoutHostEnd = false

        for fd in parentPipeFDs {
            switch system.pipeInfo(parent, fd) {
            case .failed:
                return .rejected
            case .unavailable:
                continue
            case .pipe(let info):
                if info.handle == stdinEnd.peerHandle {
                    guard stdinPeerFD == nil, info.peerHandle == stdinEnd.handle, info.isWriteOnly, !info.isShared else {
                        return .rejected
                    }
                    stdinPeerFD = fd
                } else if info.handle == stdoutEnd.peerHandle {
                    guard stdoutPeerFD == nil, info.peerHandle == stdoutEnd.handle, info.isReadOnly, !info.isShared else {
                        return .rejected
                    }
                    stdoutPeerFD = fd
                } else if info.handle == stdinEnd.handle {
                    guard info.peerHandle == stdinEnd.peerHandle else { return .rejected }
                    parentHoldsStdinHostEnd = true
                } else if info.handle == stdoutEnd.handle {
                    guard info.peerHandle == stdoutEnd.peerHandle else { return .rejected }
                    parentHoldsStdoutHostEnd = true
                } else if handles.contains(info.peerHandle) {
                    return .rejected
                }
            }
        }

        guard let stdinPeerFD, let stdoutPeerFD else { return .rejected }
        let stdinNeedsRecheck = stdinEnd.isShared && !parentHoldsStdinHostEnd
        let stdoutNeedsRecheck = stdoutEnd.isShared && !parentHoldsStdoutHostEnd
        if stdinNeedsRecheck || stdoutNeedsRecheck {
            var cleared = true
            if stdinNeedsRecheck {
                guard case .pipe(let rechecked) = system.pipeInfo(host, STDIN_FILENO),
                      rechecked.handle == stdinEnd.handle,
                      rechecked.peerHandle == stdinEnd.peerHandle,
                      rechecked.isReadOnly else { return .rejected }
                if rechecked.isShared { cleared = false }
            }
            if stdoutNeedsRecheck {
                guard case .pipe(let rechecked) = system.pipeInfo(host, STDOUT_FILENO),
                      rechecked.handle == stdoutEnd.handle,
                      rechecked.peerHandle == stdoutEnd.peerHandle,
                      rechecked.isWriteOnly else { return .rejected }
                if rechecked.isShared { cleared = false }
            }
            return cleared ? .parentStillHoldsChildEnd : .rejected
        }
        if stdinEnd.isShared || stdoutEnd.isShared || parentHoldsStdinHostEnd || parentHoldsStdoutHostEnd {
            return .parentStillHoldsChildEnd
        }

        guard let pids = system.allPIDs() else { return .rejected }
        for pid in Set(pids) where pid > 0 && pid != host && pid != parent {
            switch system.pipeFDs(pid) {
            case .failed:
                return .rejected
            case .skipped:
                continue
            case .descriptors(let fds):
                for fd in fds {
                    switch system.pipeInfo(pid, fd) {
                    case .failed:
                        return .rejected
                    case .unavailable:
                        continue
                    case .pipe(let info):
                        if handles.contains(info.handle) || handles.contains(info.peerHandle) {
                            return .rejected
                        }
                    }
                }
            }
        }

        guard case .pipe(let recheckedStdin) = system.pipeInfo(host, STDIN_FILENO),
              recheckedStdin.handle == stdinEnd.handle,
              recheckedStdin.peerHandle == stdinEnd.peerHandle,
              recheckedStdin.isReadOnly,
              !recheckedStdin.isShared,
              case .pipe(let recheckedStdout) = system.pipeInfo(host, STDOUT_FILENO),
              recheckedStdout.handle == stdoutEnd.handle,
              recheckedStdout.peerHandle == stdoutEnd.peerHandle,
              recheckedStdout.isWriteOnly,
              !recheckedStdout.isShared,
              case .pipe(let recheckedStdinPeer) = system.pipeInfo(parent, stdinPeerFD),
              recheckedStdinPeer.handle == stdinEnd.peerHandle,
              recheckedStdinPeer.peerHandle == stdinEnd.handle,
              recheckedStdinPeer.isWriteOnly,
              !recheckedStdinPeer.isShared,
              case .pipe(let recheckedStdoutPeer) = system.pipeInfo(parent, stdoutPeerFD),
              recheckedStdoutPeer.handle == stdoutEnd.peerHandle,
              recheckedStdoutPeer.peerHandle == stdoutEnd.handle,
              recheckedStdoutPeer.isReadOnly,
              !recheckedStdoutPeer.isShared,
              system.parentPID(host) == parent,
              system.processStart(host) == hostStart,
              system.processStart(parent) == parentStart else { return .rejected }

        return .verified
    }
}

#if PP_DIRECT
extension BrowserPipeCheck.System {
    static let live = BrowserPipeCheck.System(
        parentPID: { ChromiumBrowserCheck.parentPID(of: $0) },
        processStart: { ProcessStart.of($0) },
        allPIDs: { liveAllPIDs() },
        pipeFDs: { livePipeFDs(of: $0) },
        pipeInfo: { livePipeInfo(of: $0, fd: $1) },
        sleepMicroseconds: { usleep($0) }
    )

    private static let maxPIDCapacity = 1 << 20
    private static let maxFDCapacity = 1 << 20

    private static func liveAllPIDs() -> [pid_t]? {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return nil }
        var capacity = max(Int(estimate) + 256, 256)
        while capacity <= maxPIDCapacity {
            let bufferSize = Int32(capacity * MemoryLayout<pid_t>.size)
            var pids = [pid_t](repeating: 0, count: capacity)
            let count = pids.withUnsafeMutableBytes { raw in
                proc_listallpids(raw.baseAddress, bufferSize)
            }
            guard count > 0 else { return nil }
            if Int(count) < capacity {
                return pids.prefix(Int(count)).filter { $0 > 0 }
            }
            if capacity > maxPIDCapacity / 2 { return nil }
            capacity *= 2
        }
        return nil
    }

    private static func livePipeFDs(of pid: pid_t) -> BrowserPipeCheck.FDListResult {
        guard pid > 0 else { return .failed }
        let entrySize = MemoryLayout<proc_fdinfo>.size
        errno = 0
        let estimateBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        if estimateBytes <= 0 {
            if estimateBytes == 0 && errno == 0 { return .descriptors([]) }
            if errno == ESRCH || errno == EPERM { return .skipped }
            return .failed
        }

        var capacity = max(Int(estimateBytes) / entrySize + 64, 64)
        while capacity <= maxFDCapacity {
            let bufferSize = Int32(capacity * entrySize)
            var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
            errno = 0
            let actualBytes = entries.withUnsafeMutableBytes { raw in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, bufferSize)
            }
            if actualBytes <= 0 {
                if actualBytes == 0 && errno == 0 { return .descriptors([]) }
                if errno == ESRCH || errno == EPERM { return .skipped }
                return .failed
            }
            let count = Int(actualBytes) / entrySize
            if count < capacity {
                return .descriptors(entries.prefix(count).compactMap { entry in
                    entry.proc_fdtype == PROX_FDTYPE_PIPE ? entry.proc_fd : nil
                })
            }
            if capacity > maxFDCapacity / 2 { return .failed }
            capacity *= 2
        }
        return .failed
    }

    private static func livePipeInfo(of pid: pid_t, fd: Int32) -> BrowserPipeCheck.PipeInfoResult {
        guard pid > 0, fd >= 0 else { return .unavailable }
        var info = pipe_fdinfo()
        let expected = Int32(MemoryLayout<pipe_fdinfo>.size)
        errno = 0
        let actual = proc_pidfdinfo(pid, fd, PROC_PIDFDPIPEINFO, &info, expected)
        if actual == expected {
            return .pipe(BrowserPipeCheck.PipeEnd(
                handle: info.pipeinfo.pipe_handle,
                peerHandle: info.pipeinfo.pipe_peerhandle,
                openFlags: info.pfi.fi_openflags,
                statusFlags: info.pfi.fi_status
            ))
        }
        if errno == EBADF || errno == ESRCH || errno == EPERM {
            return .unavailable
        }
        return .failed
    }
}
#endif
