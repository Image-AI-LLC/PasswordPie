import Darwin
import Foundation
import PasswordPieBridge

// PasswordPie's Chrome native messaging host. Chrome starts it for the PasswordPie extension and talks to it over
// stdin/stdout; it relays each frame to the PasswordPie app over the bridge socket and back. It keeps no state, and it
// never prints or logs a frame's contents. See docs/BROWSER_EXTENSION.md.

signal(SIGPIPE, SIG_IGN)

// The browser starts the host as its own child and passes the calling extension's origin first. The origin can be faked
// by whoever starts the host, so the host also requires its parent to be a browser built on Chromium, validly signed by
// a developer Apple knows. The app checks the same parent again and lets it in only when the person allowed that browser
// (Google's are allowed without asking). See docs/BROWSER_EXTENSION.md, "Other Chromium browsers".
//
// A browser that updated itself on disk and was not restarted fails that check here, although it is the browser it
// was. The host keeps nothing to know it by, so it then asks the kernel only whether its parent still runs team-signed
// code intact, and leaves the decision to the app, which has the hashes of the browsers it verified
// (`ChromiumBrowserCheck.hostMayConnect`; docs/BROWSER_EXTENSION.md, "A browser updated on disk").
// The host also verifies that its stdin and stdout are distinct pipes whose peer ends are held exclusively by that
// validated parent process (`BrowserPipeCheck.verify`), and keeps the parent's pid and start time anchored across both
// checks.
let caller = CommandLine.arguments.dropFirst().first ?? ""
let parent = getppid()
#if PP_DIRECT
let kernelStatus: () -> KernelCodeStatus? = { KernelCode.status(ofProcess: parent) }
#else
let kernelStatus: () -> KernelCodeStatus? = { nil }
#endif
guard parent > 1,
      BridgeConstants.chromeExtensionIDs.contains(where: { caller == "chrome-extension://\($0)/" }),
      let parentStart = ProcessStart.of(parent),
      ChromiumBrowserCheck.hostMayConnect(ChromiumBrowserCheck.check(ofProcess: parent), kernel: kernelStatus),
      getppid() == parent,
      ProcessStart.of(parent) == parentStart,
      BrowserPipeCheck.verify(host: getpid(), parent: parent),
      getppid() == parent,
      ProcessStart.of(parent) == parentStart else {
    FileHandle.standardError.write(Data("PasswordPie: refused a caller that is not the PasswordPie extension in a signed Chromium browser\n".utf8))
    exit(1)
}

final class Relay: @unchecked Sendable {
    private let lock = NSLock()
    private let outputLock = NSLock()
    private var socket: Int32 = -1

    /// Writes one frame to Chrome. Chrome reads the length in native byte order, which is little-endian on every Mac.
    func sendToChrome(_ payload: Data) {
        outputLock.lock()
        defer { outputLock.unlock() }
        try? BridgeSocket.writeAll(STDOUT_FILENO, BridgeFrame.encode(payload))
    }

    private func setSocket(_ fd: Int32) {
        lock.lock()
        socket = fd
        lock.unlock()
    }

    /// Writes one frame to the app. The lock covers the write, so the descriptor cannot be closed and reused under it.
    private func sendToApp(_ payload: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard socket >= 0 else { return false }
        return (try? BridgeSocket.writeAll(socket, BridgeFrame.encode(payload))) != nil
    }

    /// Forgets the connection and closes it, under the same lock as `sendToApp`.
    private func closeSocket(_ fd: Int32) {
        lock.lock()
        if socket == fd { socket = -1 }
        close(fd)
        lock.unlock()
    }

    /// Connects to the app, trying every second while it is not running, and copies its frames to Chrome. When a connection
    /// ends, the host exits rather than reconnecting: the app quit, or was updated, and an update replaces this executable
    /// too. A host still running the old code fails the app's signature check on every connection, so Chrome must start
    /// the new one, which it does when the extension's port reconnects.
    /// It also exits when the app on the socket is the other of the two apps (PasswordPie and PasswordPie Dev): the
    /// browser started this host from a manifest that the app now running has rewritten to its own host, and the
    /// extension's reconnect starts that one (docs/CHANNELS.md, "Your own build").
    func runAppSide() -> Never {
        while true {
            let fd: Int32
            do {
                fd = try BridgeClient.connect()
            } catch BridgeError.otherApp {
                exit(0)
            } catch {
                sleep(1)
                continue
            }
            setSocket(fd)
            var reader = BridgeFrame.Reader()
            var pending: [Data] = []
            while let frame = try? BridgeSocket.readFrame(fd, reader: &reader, pending: &pending) {
                sendToChrome(frame)
            }
            closeSocket(fd)
            exit(0)
        }
    }

    /// Copies Chrome's frames to the app. Exits when Chrome closes stdin, which it does when the extension's port closes.
    func runChromeSide() -> Never {
        var reader = BridgeFrame.Reader()
        var pending: [Data] = []
        while true {
            let frame: Data
            do {
                frame = try BridgeSocket.readFrame(STDIN_FILENO, reader: &reader, pending: &pending)
            } catch {
                exit(0)
            }
            if sendToApp(frame) { continue }
            // The toolbar button: start the app around this host when it is not running, then ask again.
            let running = AppLaunch.isAppRunning()
            switch AppLaunch.fallback(for: frame, appRunning: running) {
            case .none:
                sendToChrome(Self.error("app-unavailable", answering: frame))
            case .wait:
                if AppLaunch.retry(for: AppLaunch.runningWaitSeconds, { sendToApp(frame) }) { continue }
                sendToChrome(Self.error(AppLaunch.failureCode(appRunning: AppLaunch.isAppRunning()), answering: frame))
            case .launch:
                if let app = Bundle.main.executableURL.flatMap(AppLaunch.containingApp(of:)) { AppLaunch.open(app) }
                if AppLaunch.retry(for: AppLaunch.showWaitSeconds, { sendToApp(frame) }) { continue }
                sendToChrome(Self.error(AppLaunch.failureCode(appRunning: AppLaunch.isAppRunning()), answering: frame))
            }
        }
    }

    /// `{"type":"error","id":…,"code":…}` for a request the app could not get.
    static func error(_ code: String, answering frame: Data) -> Data {
        var answer: [String: Any] = ["type": "error", "code": code]
        if let request = try? JSONSerialization.jsonObject(with: frame) as? [String: Any], let id = request["id"] as? Int {
            answer["id"] = id
        }
        return (try? JSONSerialization.data(withJSONObject: answer)) ?? Data(#"{"type":"error","code":"app-unavailable"}"#.utf8)
    }
}

let relay = Relay()
Thread.detachNewThread { relay.runAppSide() }
relay.runChromeSide()
