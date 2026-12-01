import AppKit
import PasswordPieBridge
import PasswordPieCore
import XCTest
@testable import PasswordPie

/// PasswordPie and PasswordPie Dev (`make install`) are two apps that share the sockets, the shortcut and Chrome's host
/// manifests, so one runs at a time (docs/CHANNELS.md, "Your own build").
@MainActor
final class OtherAppTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The app and the parts that check its signature (the host, the Safari handler, the tool) are compiled as the same
    /// one of the two.
    func testTheAppAndItsPartsAreTheSameApp() {
        XCTAssertEqual(AppNamespace.id, BridgeConstants.appIdentifier)
        XCTAssertEqual(AppNamespace.release, BridgeConstants.releaseAppIdentifier)
        XCTAssertEqual(AppNamespace.development, BridgeConstants.developmentAppIdentifier)
        XCTAssertNotEqual(AppNamespace.otherID, AppNamespace.id)
        XCTAssertEqual(Set([AppNamespace.id, AppNamespace.otherID]), [AppNamespace.release, AppNamespace.development])
    }

    func testTheSecondAppSaysWhichOneIsRunningAndWhatQuitsIt() {
        let question = OtherApp.question(own: "PasswordPie Dev", other: "PasswordPie")
        XCTAssertEqual(question.title, "PasswordPie is running")
        XCTAssertEqual(question.detail, "PasswordPie Dev and PasswordPie share the keyboard shortcut and the connection to your browsers, so only one of them runs at a time. Quit PasswordPie to use PasswordPie Dev.")
        XCTAssertEqual(question.quitOther, "Quit PasswordPie")
        XCTAssertEqual(question.cancel, "Cancel")
        // From the released app's side.
        XCTAssertEqual(OtherApp.question(own: "PasswordPie", other: "PasswordPie Dev").title, "PasswordPie Dev is running")
        XCTAssertEqual(OtherApp.question(own: "PasswordPie", other: "PasswordPie Dev").quitOther, "Quit PasswordPie Dev")
        XCTAssertEqual(OtherApp.question(), OtherApp.question(own: AppNamespace.appName, other: AppNamespace.otherName))
    }

    func testNothingNamedLikeTheOtherAppRunsHere() {
        XCTAssertEqual(OtherApp.running(bundleID: "com.passwordpie.tests.nothing-\(UUID().uuidString)"), [])
    }

    /// The question comes before the app opens a socket, registers the shortcut or writes Chrome's host manifests: an app
    /// that then quits has changed nothing the running one uses.
    func testTheQuestionComesBeforeAnythingSharedIsTouched() throws {
        let source = try String(contentsOf: Self.root.appendingPathComponent("Sources/PasswordPieApp/PasswordPieApp.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "func applicationDidFinishLaunching(")).upperBound
        let body = source[start...]
        let question = try XCTUnwrap(body.range(of: "OtherApp.makeWayOrExit()")).lowerBound
        for later in ["updates.installAtLaunch()", "VaultSession()", "startBrowserBridge()", "startAgentAccess()", "buildStatusItem()", "registerHotkey()"] {
            XCTAssertLessThan(question, try XCTUnwrap(body.range(of: later), later).lowerBound, later)
        }
        // A bare debug binary and a preview bundle run beside the installed app in tests: only release builds ask.
        let guarded = try XCTUnwrap(body.range(of: "#if !DEBUG\n        // Before anything is opened or written: the socket, the shortcut, Chrome's host manifests.\n        OtherApp.makeWayOrExit()\n        #endif"))
        XCTAssertLessThan(guarded.lowerBound, try XCTUnwrap(body.range(of: "updates.installAtLaunch()")).lowerBound)
        // The manifests are written only by an app that got this far.
        let bridge = try String(contentsOf: Self.root.appendingPathComponent("Sources/PasswordPieApp/BrowserBridge.swift"), encoding: .utf8)
        XCTAssertEqual(bridge.components(separatedBy: "ChromeHostManifest.install(").count - 1, 2, "at launch and when a browser starts, both inside start()")
    }

    /// A browser keeps the host it started, and both apps sign theirs alike. The app that runs tells a host from
    /// another copy to leave, so the browser starts the one the manifests now name.
    func testAHostFromAnotherCopyIsToldToLeave() throws {
        let own = URL(fileURLWithPath: "/Users/me/Applications/PasswordPie Dev.app/Contents/MacOS/PasswordPieBrowserHost")
        let name = "PasswordPieBrowserHost"
        XCTAssertEqual(BrowserBridgeServer.hostName, name)
        XCTAssertFalse(BrowserBridgeServer.isForeignHost(path: own.path, name: name, ownHost: own))
        XCTAssertTrue(BrowserBridgeServer.isForeignHost(path: "/Applications/PasswordPie.app/Contents/MacOS/PasswordPieBrowserHost", name: name, ownHost: own))
        XCTAssertTrue(BrowserBridgeServer.isForeignHost(path: "/Users/me/Applications/PasswordPie.app/Contents/MacOS/PasswordPieBrowserHost", name: name, ownHost: own))
        // A host whose file is gone (its app was replaced or removed while it ran): the kernel keeps its name.
        XCTAssertTrue(BrowserBridgeServer.isForeignHost(path: nil, name: name, ownHost: own))
        // Only a host is told to leave: the Safari extension and anything else that connects is just not let in.
        XCTAssertFalse(BrowserBridgeServer.isForeignHost(path: "/Users/me/Applications/PasswordPie Dev.app/Contents/PlugIns/PasswordPieSafari.appex/Contents/MacOS/PasswordPieSafari", name: "PasswordPieSafari", ownHost: own))
        XCTAssertFalse(BrowserBridgeServer.isForeignHost(path: "/usr/bin/nc", name: "nc", ownHost: own))
        XCTAssertFalse(BrowserBridgeServer.isForeignHost(path: nil, name: "nc", ownHost: own))
        XCTAssertFalse(BrowserBridgeServer.isForeignHost(path: nil, name: nil, ownHost: own))
        // A bare binary has no host of its own and writes no manifest: it takes the host a browser has.
        XCTAssertFalse(BrowserBridgeServer.isForeignHost(path: own.path, name: name, ownHost: nil))
        XCTAssertFalse(BrowserBridgeServer.isForeignHost(path: nil, name: name, ownHost: nil))
        XCTAssertNil(BrowserBridgeServer.ownHost, "these tests are not an app bundle")
        // The same file through a link is the same host.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("other-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appendingPathComponent("PasswordPieBrowserHost")
        try Data().write(to: real)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertFalse(BrowserBridgeServer.isForeignHost(path: link.path, name: name, ownHost: real))
        XCTAssertEqual(BrowserBridgeServer.executablePath(of: getpid()).map { URL(fileURLWithPath: $0).lastPathComponent }, "xctest")
        XCTAssertEqual(BrowserBridgeServer.processName(of: getpid()), "xctest")
        // Told to leave before its signature is checked (a host whose file is gone cannot pass that) and before its
        // browser is looked at or asked about.
        let server = try String(contentsOf: Self.root.appendingPathComponent("Sources/PasswordPieApp/BrowserBridgeServer.swift"), encoding: .utf8)
        let evict = try XCTUnwrap(server.range(of: "isForeignHost(path: executablePath(of: peer), name: processName(of: peer), ownHost: ownHost) {\n            kill(peer, SIGTERM)\n            return nil\n        }"))
        XCTAssertLessThan(evict.lowerBound, try XCTUnwrap(server.range(of: "PeerIdentity.verifiedIdentifier(ofPeer: fd, allowed: Set(peers.keys))")).lowerBound)
        XCTAssertLessThan(evict.lowerBound, try XCTUnwrap(server.range(of: "ChromiumBrowserCheck.identity(ofProcess: parent)")).lowerBound)
    }

    func testPasswordPieDevMarksItsPieInTheMenuBar() throws {
        func pixels(_ image: NSImage) throws -> Data {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let plain = MenuBarIcon.image(development: false)
        let marked = MenuBarIcon.image(development: true)
        XCTAssertNotEqual(try pixels(plain), try pixels(marked))
        XCTAssertTrue(marked.isTemplate, "tinted by macOS like the pie")
        XCTAssertEqual(marked.size, plain.size)
        // The mark and the silent-use dot are in opposite corners, and both can show.
        XCTAssertLessThan(MenuBarIcon.developmentMark.maxX + 1.4, MenuBarIcon.dotCenter.x - MenuBarIcon.dotRadius - 1.4)
        XCTAssertNotEqual(try pixels(marked), try pixels(MenuBarIcon.image(dot: true, development: true)))
        XCTAssertTrue(NSRect(origin: .zero, size: MenuBarIcon.size).contains(MenuBarIcon.developmentMark))
        // Marked exactly when the copy is named PasswordPie Dev: these tests are not, like the released app.
        XCTAssertEqual(MenuBarIcon.marksDevelopmentBuild, AppNamespace.appName == AppNamespace.developmentName)
        XCTAssertFalse(MenuBarIcon.marksDevelopmentBuild, "the released app's pie is unchanged")
        XCTAssertEqual(try pixels(MenuBarIcon.image()), try pixels(plain))
        let icon = try String(contentsOf: Self.root.appendingPathComponent("Sources/PasswordPieApp/MenuBarIcon.swift"), encoding: .utf8)
        XCTAssertTrue(icon.contains("static let marksDevelopmentBuild = AppNamespace.appName == AppNamespace.developmentName\n"))
    }

    /// The names a person sees say which of the two apps this is.
    func testMenusAndWindowsUseThisAppsName() throws {
        let app = try String(contentsOf: Self.root.appendingPathComponent("Sources/PasswordPieApp/PasswordPieApp.swift"), encoding: .utf8)
        for line in [#""Show \(AppNamespace.appName)""#, #""Quit \(AppNamespace.appName)""#, #"window.title = "\(AppNamespace.appName) Preferences""#] {
            XCTAssertTrue(app.contains(line), line)
        }
        let panel = try String(contentsOf: Self.root.appendingPathComponent("Sources/PasswordPieApp/PanelController.swift"), encoding: .utf8)
        XCTAssertEqual(panel.components(separatedBy: #""Quit \(AppNamespace.appName)""#).count - 1, 2)
        XCTAssertFalse(app.contains(#""Quit PasswordPie""#) || panel.contains(#""Quit PasswordPie""#))
        XCTAssertEqual(AboutCopy.menuTitle, "About \(AppNamespace.appName)")
    }
}
