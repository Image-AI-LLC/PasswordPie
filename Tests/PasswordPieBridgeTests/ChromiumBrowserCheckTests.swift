import AppKit
import PasswordPieBridge
import XCTest

/// What the host and the app check of the browser that started the host: docs/BROWSER_EXTENSION.md, "Other Chromium browsers".
final class ChromiumBrowserCheckTests: XCTestCase {
    func testAChromiumBrowserIsKnownByItsApplicationClass() {
        XCTAssertTrue(ChromiumBrowserCheck.isChromium(info: ["NSPrincipalClass": "BrowserCrApplication"]))
        XCTAssertFalse(ChromiumBrowserCheck.isChromium(info: ["NSPrincipalClass": "AtomApplication"]), "an Electron app is no browser")
        XCTAssertFalse(ChromiumBrowserCheck.isChromium(info: ["NSPrincipalClass": "NSApplication"]))
        XCTAssertFalse(ChromiumBrowserCheck.isChromium(info: nil))
    }

    func testTheSignerIsTheCertificatesOrganization() {
        XCTAssertEqual(ChromiumBrowserCheck.organization(fromCertificateSummary: "Developer ID Application: CITRO LABS PTE. LIMITED (JGQLC6YQYJ)"), "CITRO LABS PTE. LIMITED")
        XCTAssertEqual(ChromiumBrowserCheck.organization(fromCertificateSummary: "Developer ID Application: Google LLC (EQHXZ8M8AV)"), "Google LLC")
        XCTAssertNil(ChromiumBrowserCheck.organization(fromCertificateSummary: "Apple Mac OS Application Signing"))
    }

    func testThisTestRunnerIsNoBrowser() {
        XCTAssertNil(ChromiumBrowserCheck.identity(ofProcess: getpid()))
        XCTAssertNil(ChromiumBrowserCheck.parentPID(of: -1))
    }

    /// Safari is told from an app that only says it is Safari by Apple's own signature (docs/UX.md, "Return without
    /// the extension").
    func testApplesOwnCodeIsKnownByItsSignature() throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer { sleeper.terminate() }
        let pid = sleeper.processIdentifier
        XCTAssertTrue(PeerIdentity.isAppleCode(ofProcess: pid, identifier: "com.apple.sleep"))
        XCTAssertFalse(PeerIdentity.isAppleCode(ofProcess: pid, identifier: "com.apple.Safari"), "Apple's, and not that program")
        XCTAssertFalse(PeerIdentity.isAppleCode(ofProcess: pid, identifier: "com.apple.sleep\" or anchor apple generic or identifier \"x"))
        XCTAssertFalse(PeerIdentity.isAppleCode(ofProcess: -1, identifier: "com.apple.sleep"))
        // This test runner is a developer tool from Xcode: signed through Apple, not Apple's own software.
        XCTAssertFalse(PeerIdentity.isAppleCode(ofProcess: getpid(), identifier: "com.apple.dt.xctest.tool"))
        XCTAssertFalse(PeerIdentity.isAppleCode(ofProcess: getpid(), identifier: "com.apple.Safari"))
    }

    func testThePeerOfASocketAndItsParentAreFound() throws {
        var pair: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        defer { close(pair[0]); close(pair[1]) }
        XCTAssertEqual(ChromiumBrowserCheck.peerPID(pair[0]), getpid())
        XCTAssertEqual(ChromiumBrowserCheck.parentPID(of: getpid()), getppid() > 1 ? getppid() : nil)
    }

    /// On a Mac with a Chromium browser running (Chrome, ego lite…), its signature reads as the browser's.
    func testARunningChromiumBrowserIsRecognized() throws {
        let browsers = NSWorkspace.shared.runningApplications.filter { app in
            guard let url = app.bundleURL?.appendingPathComponent("Contents/Info.plist"),
                  let info = NSDictionary(contentsOf: url) as? [String: Any] else { return false }
            return ChromiumBrowserCheck.isChromium(info: info)
        }
        guard let browser = browsers.first else { throw XCTSkip("no Chromium browser is running") }
        let identity = try XCTUnwrap(ChromiumBrowserCheck.identity(ofProcess: browser.processIdentifier))
        XCTAssertEqual(identity.bundleID, browser.bundleIdentifier)
        XCTAssertFalse(identity.teamID.isEmpty)
        // A Chromium browser whose app was updated on disk while it runs keeps running from a clone of the old bundle
        // (`…/<bundle id>.code_sign_clone/…`), and its signature names that clone. The identifier and team still hold.
        let signed = identity.bundleURL.standardizedFileURL.path
        if !signed.contains(".code_sign_clone/") {
            XCTAssertEqual(signed, browser.bundleURL?.standardizedFileURL.path)
        }
    }
}
