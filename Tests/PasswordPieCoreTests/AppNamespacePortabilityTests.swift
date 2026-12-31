import CArgon2
import XCTest
@testable import PasswordPieCore

final class AppNamespacePortabilityTests: XCTestCase {
    func testAppGroupAndKeychainIdentifiers() {
        XCTAssertEqual(AppNamespace.teamID, "2S468LUF8V")
        XCTAssertEqual(AppNamespace.macOSAppGroupID, "2S468LUF8V.com.passwordpie")
        #if PP_DEV_EXTENSION
        XCTAssertEqual(AppNamespace.iOSAppGroupID, "group.com.passwordpie.dev")
        XCTAssertEqual(AppNamespace.sharedKeychainSuffix, "com.passwordpie.dev.shared")
        XCTAssertEqual(AppNamespace.keychainAccessGroup(), "2S468LUF8V.com.passwordpie.dev.shared")
        XCTAssertEqual(AppNamespace.keychainAccessGroup(teamPrefix: "ABCD123456"), "ABCD123456.com.passwordpie.dev.shared")
        XCTAssertEqual(AppNamespace.keychainAccessGroup(teamPrefix: "ABCD123456."), "ABCD123456.com.passwordpie.dev.shared")
        #else
        XCTAssertEqual(AppNamespace.iOSAppGroupID, "group.com.passwordpie")
        XCTAssertEqual(AppNamespace.sharedKeychainSuffix, "com.passwordpie.shared")
        XCTAssertEqual(AppNamespace.keychainAccessGroup(), "2S468LUF8V.com.passwordpie.shared")
        XCTAssertEqual(AppNamespace.keychainAccessGroup(teamPrefix: "ABCD123456"), "ABCD123456.com.passwordpie.shared")
        XCTAssertEqual(AppNamespace.keychainAccessGroup(teamPrefix: "ABCD123456."), "ABCD123456.com.passwordpie.shared")
        #endif
        #if os(iOS)
        XCTAssertEqual(AppNamespace.appGroupID, AppNamespace.iOSAppGroupID)
        #else
        XCTAssertEqual(AppNamespace.appGroupID, AppNamespace.macOSAppGroupID)
        #endif
    }

    func testVendoredArgon2MatchesReferenceVectors() throws {
        let idSingle = try argon2(
            Data("password".utf8),
            salt: Data("somesalt".utf8),
            memoryKiB: 64,
            iterations: 2,
            parallelism: 1,
            version: 0x13,
            type: Argon2_id
        )
        XCTAssertEqual(hex(idSingle), "16a1a498734609dd01456da406de9f3d9da93e6c86c300a12fc1465214ce4922")

        let dSingle = try argon2(
            Data("password".utf8),
            salt: Data("somesalt".utf8),
            memoryKiB: 64,
            iterations: 2,
            parallelism: 1,
            version: 0x13,
            type: Argon2_d
        )
        XCTAssertEqual(hex(dSingle), "f920d95538648465abeeba6ae06ea532ed26df314aff60150237d8fe116f62cd")

        let idThreaded = try argon2(
            Data("password".utf8),
            salt: Data("somesalt".utf8),
            memoryKiB: 256,
            iterations: 3,
            parallelism: 2,
            version: 0x13,
            type: Argon2_id
        )
        XCTAssertEqual(hex(idThreaded), "a3161de99d0e7c0762364b2c4b3ea2b950005973f8879d54287fd8bd56921f36")
    }

    func testTouchIDEnrollmentOfferInteractionNotAllowedMatchesPlatform() {
        let offer = TouchIDEnrollment.offer(hardware: true, probe: errSecInteractionNotAllowed)
        #if os(iOS)
        XCTAssertEqual(offer, .available)
        #else
        XCTAssertEqual(offer, .unreadable)
        #endif
    }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
