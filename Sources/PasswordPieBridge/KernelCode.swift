import Darwin
import Foundation

// What the kernel itself says about the code a process runs. The full check (`PeerIdentity.verifiedSignature`) reads
// the signature from disk and binds it to the running code, so it fails for a browser that updated itself on disk and
// was not restarted. The kernel still knows which program that process is: it keeps the code directory hash it loaded
// at exec and checks every page against it. See docs/BROWSER_EXTENSION.md, "A browser updated on disk".

/// When a process started. With its pid it names one process for good: a pid is given out again, the pair is not.
public struct ProcessStart: Hashable, Sendable {
    public let seconds: UInt64
    public let microseconds: UInt64

    public init(seconds: UInt64, microseconds: UInt64) {
        self.seconds = seconds
        self.microseconds = microseconds
    }

    /// Nil when no such process runs.
    public static func of(_ pid: pid_t) -> ProcessStart? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessStart(seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec)
    }
}

/// The kernel's view of one running process's code signature.
public struct KernelCodeStatus: Equatable, Sendable {
    /// `CS_OPS_STATUS`: the process's code-signing flags.
    public let flags: UInt32
    /// `CS_OPS_CDHASH`: the hash of the code directory the kernel loaded for the main executable, which names the
    /// program: its code pages, Info.plist, entitlements, identifier and team are all sealed by it.
    public let cdhash: Data
    /// `CS_OPS_TEAMID`: the team the code directory names. Nil for ad-hoc signed code and Apple's own. The kernel does
    /// not check the certificate behind it, so by itself this proves nothing about who signed the program.
    public let teamID: String?
    /// The process these were read from.
    public let start: ProcessStart

    /// `CS_VALID`: every page the process has used matches its code directory. Once cleared it is never set again.
    public static let valid: UInt32 = 0x0000_0001
    /// `CS_DEBUGGED`: the process is or was debugged, and may run pages that do not match. Once set it stays.
    public static let debugged: UInt32 = 0x1000_0000

    public init(flags: UInt32, cdhash: Data, teamID: String?, start: ProcessStart) {
        self.flags = flags
        self.cdhash = cdhash
        self.teamID = teamID
        self.start = start
    }

    /// The process still is exactly the program `cdhash` names, and that program names a team: its signature is valid
    /// to the kernel, it was never debugged, and it is not ad-hoc signed. Whose program it is, this does not say: only a
    /// hash the full check vouched for earlier does (`VerifiedBrowser`).
    public var runsTeamSignedCodeIntact: Bool {
        flags & Self.valid != 0 && flags & Self.debugged == 0
            && cdhash.contains(where: { $0 != 0 }) && !(teamID ?? "").isEmpty
    }
}

#if PP_DIRECT
/// Reads `KernelCodeStatus` with `csops`, the call Security.framework itself uses for the same questions. It is not in
/// the public SDK, so it is looked up by name and declared here. Direct channel only: the App Store build has no Chrome
/// host, and none of this.
public enum KernelCode {
    private typealias CSOps = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer?, Int) -> Int32

    /// `int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize)`, in libSystem. Nil should a later
    /// macOS drop it: every caller then gets no status, and falls back to refusing.
    private static let csops: CSOps? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops").map {
        unsafeBitCast($0, to: CSOps.self)
    }

    private static let statusOperation: UInt32 = 0
    private static let cdhashOperation: UInt32 = 5
    private static let teamOperation: UInt32 = 14
    /// The kernel hands out the first 20 bytes of the code directory's hash, whatever the hash type, and takes no
    /// other buffer size.
    private static let cdhashLength = 20

    /// The kernel's view of the process `pid`, or nil when it has no signature, is gone, or its pid went to another
    /// process while this read. The flags are read last: `CS_VALID` is never set again once cleared and `CS_DEBUGGED`
    /// never cleared once set, so flags that are good after the hash was read were good when it was read. The start
    /// time is the same before and after, so one process answered all three.
    public static func status(ofProcess pid: pid_t) -> KernelCodeStatus? {
        guard pid > 0, let csops, let start = ProcessStart.of(pid) else { return nil }
        var hash = [UInt8](repeating: 0, count: cdhashLength)
        guard csops(pid, cdhashOperation, &hash, hash.count) == 0 else { return nil }
        let team = teamID(of: pid, csops)
        var flags: UInt32 = 0
        guard csops(pid, statusOperation, &flags, MemoryLayout<UInt32>.size) == 0,
              ProcessStart.of(pid) == start else { return nil }
        return KernelCodeStatus(flags: flags, cdhash: Data(hash), teamID: team, start: start)
    }

    /// The kernel answers with an 8-byte header (a type, then the whole length, big-endian) and the team as a C
    /// string. It fails with `ENOENT` for code that names no team.
    private static func teamID(of pid: pid_t, _ csops: CSOps) -> String? {
        var buffer = [UInt8](repeating: 0, count: 8 + 256)
        guard csops(pid, teamOperation, &buffer, buffer.count) == 0 else { return nil }
        let length = Int(buffer[4]) << 24 | Int(buffer[5]) << 16 | Int(buffer[6]) << 8 | Int(buffer[7])
        guard length > 8, length <= buffer.count else { return nil }
        let text = buffer[8..<length].prefix { $0 != 0 }
        return text.isEmpty ? nil : String(decoding: text, as: UTF8.self)
    }
}
#endif
