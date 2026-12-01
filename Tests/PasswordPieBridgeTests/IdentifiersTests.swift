import Foundation
import PasswordPieBridge
import XCTest

/// The peer check trusts signing identifiers, and the socket lives in the App Group, so the bundle files, the
/// entitlements and the Makefile must say what `BridgeConstants` says, or the extensions stop connecting.
final class IdentifiersTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.root.appendingPathComponent(path))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], path)
    }

    /// `make install` compiles with `PP_DEV_EXTENSION` and builds PasswordPie Dev; every other build is the release's
    /// namespace (docs/CHANNELS.md, "Your own build"). `swift test -Xswiftc -DPP_DEV_EXTENSION` runs the first half.
    func testTheNamespaceIsComPasswordpie() {
        XCTAssertEqual(BridgeConstants.releaseAppIdentifier, "com.passwordpie")
        XCTAssertEqual(BridgeConstants.developmentAppIdentifier, "com.passwordpie.dev")
        #if PP_DEV_EXTENSION
        XCTAssertEqual(BridgeConstants.appIdentifier, "com.passwordpie.dev")
        XCTAssertEqual(BridgeConstants.safariExtensionIdentifier, "com.passwordpie.dev.safari")
        #else
        XCTAssertEqual(BridgeConstants.appIdentifier, "com.passwordpie")
        XCTAssertEqual(BridgeConstants.safariExtensionIdentifier, "com.passwordpie.safari")
        #endif
        // Shared by both: one socket, one host signature, one host name for the Chrome extension.
        XCTAssertEqual(BridgeConstants.chromeHostIdentifier, "com.passwordpie.browser-host")
        XCTAssertEqual(BridgeConstants.appGroup, "2S468LUF8V.com.passwordpie")
        XCTAssertEqual(BridgeConstants.nativeHostName, "com.passwordpie")
    }

    /// A part of one app refuses the other app on the socket, and says which refusal it is: Chrome's host leaves for
    /// the other app (its browser then starts the running app's host), and keeps trying for anything else.
    func testAPartRefusesTheOtherAppAndSaysSo() throws {
        XCTAssertNil(BridgeClient.refusal(forServer: BridgeConstants.appIdentifier))
        XCTAssertEqual(BridgeClient.refusal(forServer: BridgeConstants.otherAppIdentifier), .otherApp)
        XCTAssertEqual(BridgeClient.refusal(forServer: nil), .system(EPERM), "not signed by our team, or not PasswordPie")
        XCTAssertEqual(BridgeClient.refusal(forServer: BridgeConstants.chromeHostIdentifier), .system(EPERM))
        XCTAssertEqual(Set([BridgeConstants.appIdentifier, BridgeConstants.otherAppIdentifier]), ["com.passwordpie", "com.passwordpie.dev"])
        #if PP_DEV_EXTENSION
        XCTAssertEqual(BridgeClient.refusal(forServer: "com.passwordpie"), .otherApp)
        #else
        XCTAssertEqual(BridgeClient.refusal(forServer: "com.passwordpie.dev"), .otherApp)
        #endif
        let host = try String(contentsOf: Self.root.appendingPathComponent("Sources/PasswordPieBrowserHost/main.swift"), encoding: .utf8)
        XCTAssertTrue(host.contains("""
                        fd = try BridgeClient.connect()
                    } catch BridgeError.otherApp {
                        exit(0)
                    } catch {
                        sleep(1)
                        continue
                    }
        """), "the host leaves for the other app, and waits a second for an app that is not running")
    }

    func testBundlesAreSignedWithTheIdentifiersThePeerCheckTrusts() throws {
        // The files in Sources/ are the release's. `make install` rewrites the copies in its bundle.
        let app = BridgeConstants.releaseAppIdentifier
        XCTAssertEqual(try plist("Sources/PasswordPieApp/Info.plist")["CFBundleIdentifier"] as? String, app)
        XCTAssertEqual(try plist("Sources/PasswordPieSafari/Info.plist")["CFBundleIdentifier"] as? String, "\(app).safari")
        XCTAssertEqual(try plist("Sources/PasswordPieAutoFill/Info.plist")["CFBundleIdentifier"] as? String, "\(app).autofill")
        let makefile = try String(contentsOf: Self.root.appendingPathComponent("Makefile"), encoding: .utf8)
        XCTAssertTrue(makefile.contains("HOST_ID := \(BridgeConstants.chromeHostIdentifier)\n"), "Makefile signs the Chrome host as chromeHostIdentifier")
    }

    /// What the released app is to macOS, to its own parts and to the updater, spelled out: adding PasswordPie Dev must
    /// change none of it. The three bundle IDs, the three signing identifiers of the bare executables, the App Group.
    func testTheReleasedAppKeepsItsIdentity() throws {
        XCTAssertEqual(try plist("Sources/PasswordPieApp/Info.plist")["CFBundleIdentifier"] as? String, "com.passwordpie")
        XCTAssertEqual(try plist("Sources/PasswordPieApp/Info.plist")["CFBundleName"] as? String, "PasswordPie")
        XCTAssertEqual(try plist("Sources/PasswordPieSafari/Info.plist")["CFBundleIdentifier"] as? String, "com.passwordpie.safari")
        XCTAssertEqual(try plist("Sources/PasswordPieSafari/Info.plist")["CFBundleDisplayName"] as? String, "PasswordPie")
        XCTAssertEqual(try plist("Sources/PasswordPieAutoFill/Info.plist")["CFBundleIdentifier"] as? String, "com.passwordpie.autofill")
        XCTAssertEqual(try plist("Sources/PasswordPieAutoFill/Info.plist")["CFBundleDisplayName"] as? String, "PasswordPie")
        let makefile = try String(contentsOf: Self.root.appendingPathComponent("Makefile"), encoding: .utf8)
        for line in ["APP := PasswordPie.app", "HOST_ID := com.passwordpie.browser-host", "UPDATER_ID := com.passwordpie.updater", "CLI_ID := com.passwordpie.cli"] {
            XCTAssertTrue(makefile.contains("\n\(line)\n") || makefile.hasPrefix("\(line)\n"), line)
        }
        for name in ["direct", "mas", "safari-extension", "browser-host", "cli"] {
            let groups = try plist("Entitlements/\(name).entitlements")["com.apple.security.application-groups"] as? [String]
            XCTAssertEqual(groups, ["2S468LUF8V.com.passwordpie"], name)
        }
        // Every recipe but `install` lays out and signs the bundle as it is in Sources/: none of them renames it or
        // compiles PasswordPie Dev's namespace in.
        for target in ["mas-dev", "dist-mas", "dist-direct"] {
            let start = try XCTUnwrap(makefile.range(of: "\n\(target):")).upperBound
            let recipe = String(makefile[start..<(try XCTUnwrap(makefile.range(of: "\n\n", range: start..<makefile.endIndex)).lowerBound)])
            XCTAssertTrue(recipe.contains("$(call assemble_app,"), target)
            for dev in ["dev_identity", "PP_DEV_EXTENSION", "$(DEV_ID)", "$(DEV_NAME)", "$(DEST)"] {
                XCTAssertFalse(recipe.contains(dev), "\(target) must not use \(dev)")
            }
        }
        let assemble = try XCTUnwrap(makefile.range(of: "define assemble_app\n")).upperBound
        let layout = String(makefile[assemble..<(try XCTUnwrap(makefile.range(of: "\nendef", range: assemble..<makefile.endIndex)).lowerBound)])
        XCTAssertFalse(layout.contains("DEV_"), "the shared layout is the release's")
    }

    /// The release is signed with Developer ID and `make install` with a development certificate. Under one bundle ID,
    /// macOS dropped the permissions granted to one whenever the other was installed.
    func testMakeInstallBuildsAnAppOfItsOwn() throws {
        let makefile = try String(contentsOf: Self.root.appendingPathComponent("Makefile"), encoding: .utf8)
        XCTAssertTrue(makefile.contains("DEV_ID := \(BridgeConstants.developmentAppIdentifier)\n"), "the bundle ID the dev build's peer check trusts")
        XCTAssertTrue(makefile.contains("DEV_NAME := PasswordPie Dev\n"), "AppNamespace.developmentName: the app shows this name when its bundle has it")
        XCTAssertTrue(makefile.contains("DEST := $(PREFIX)/$(DEV_NAME).app\n"), "installed beside the release, not over it")

        let install = try XCTUnwrap(makefile.range(of: "\ninstall:")).upperBound
        let recipe = String(makefile[install..<(try XCTUnwrap(makefile.range(of: "\n\n", range: install..<makefile.endIndex)).lowerBound)])
        // The app and both extensions: an extension's bundle ID must start with its app's.
        XCTAssertTrue(recipe.contains("$(call dev_identity,$(APP))"), recipe)
        let identity = try XCTUnwrap(makefile.range(of: "define dev_identity\n")).upperBound
        let rewrite = String(makefile[identity..<(try XCTUnwrap(makefile.range(of: "\nendef", range: identity..<makefile.endIndex)).lowerBound)])
        XCTAssertTrue(rewrite.contains(#"-c "Set :CFBundleIdentifier $(DEV_ID)" -c "Set :CFBundleName $(DEV_NAME)" "$(1)/Contents/Info.plist""#), rewrite)
        XCTAssertTrue(rewrite.contains(#"-c "Set :CFBundleIdentifier $(DEV_ID).safari""#), rewrite)
        XCTAssertTrue(rewrite.contains(#"-c "Set :CFBundleIdentifier $(DEV_ID).autofill""#), rewrite)
        // Safari lists an extension under the name in its manifest: without this, two rows both say PasswordPie.
        XCTAssertTrue(rewrite.contains(#"plutil -replace name -string "$(DEV_NAME)" "$(1)/Contents/PlugIns/$(SAFARI_APPEX)/Contents/Resources/manifest.json""#), rewrite)
        // Rewritten before signing: a signature seals Info.plist.
        let rewritten = try XCTUnwrap(recipe.range(of: "$(call dev_identity,$(APP))")).lowerBound
        let signed = try XCTUnwrap(recipe.range(of: "$(call sign_app_sh,")).lowerBound
        XCTAssertLessThan(rewritten, signed)
        // The copy an earlier `make install` left under the release's bundle ID goes; a release is never removed.
        XCTAssertTrue(recipe.contains(#"old="$(PREFIX)/$(APP)"; if [ -d "$$old" ] && codesign -dvv "$$old" 2>&1 | grep -q -e '^Authority=Apple Development' -e '^Signature=adhoc'; then"#), recipe)
        // Only this target compiles the dev namespace in, and only this target rewrites a bundle.
        XCTAssertEqual(makefile.components(separatedBy: "-DPP_DEV_EXTENSION").count - 1, recipe.components(separatedBy: "-DPP_DEV_EXTENSION").count - 1)
        XCTAssertEqual(makefile.components(separatedBy: "$(call dev_identity,").count - 1, 1)
    }

    func testEveryProcessOnTheBridgeSharesTheAppGroup() throws {
        for name in ["direct", "mas", "safari-extension", "browser-host"] {
            let groups = try plist("Entitlements/\(name).entitlements")["com.apple.security.application-groups"] as? [String]
            XCTAssertEqual(groups, [BridgeConstants.appGroup], name)
        }
    }
}
