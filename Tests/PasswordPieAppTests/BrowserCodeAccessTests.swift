import Foundation
import PasswordPieCore
import XCTest
@testable import PasswordPie

/// Two-step codes in the browser are free in both channels (Safari and Chrome).
@MainActor
final class BrowserCodeAccessTests: XCTestCase {
    func testCodesAreAllowedWithPremium() {
        XCTAssertTrue(browserCodeAllowed(appPremium: { true }))
    }

    func testCodesAreAllowedWithoutPremium() {
        XCTAssertTrue(browserCodeAllowed(appPremium: { false }))
    }

    /// The decision takes nothing from the request: no token an extension sends can change it.
    func testTheDecisionReadsNothingTheExtensionSent() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let channel = try String(contentsOf: sources.appendingPathComponent("PasswordPieApp/PremiumChannel.swift"), encoding: .utf8)
        XCTAssertTrue(channel.contains("func browserCodeAllowed(appPremium:"))
        let fill = try String(contentsOf: sources.appendingPathComponent("PasswordPieCore/BrowserFill.swift"), encoding: .utf8)
        XCTAssertFalse(fill.contains("var entitlement"), "the request has no field for a proof of Premium")
        XCTAssertFalse(fill.contains("var pass:"))
    }

    /// The old `directChannelCodesAreFree` switch is gone; `browserCodeAllowed` unconditionally allows TOTP codes.
    func testBrowserCodeAllowedHasNoFreeCodesSwitch() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PasswordPieApp")
        let text = try String(contentsOf: sources.appendingPathComponent("PremiumChannel.swift"), encoding: .utf8)
        XCTAssertFalse(text.contains("directChannelCodesAreFree"))
        let decision = try XCTUnwrap(text.range(of: "func browserCodeAllowed")).lowerBound
        let body = String(text[decision...])
        let code = body.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }.joined()
        XCTAssertFalse(code.contains("hasPremium"))
        XCTAssertTrue(code.contains("return true"))
    }
}
