#if PP_DIRECT
import AppKit
import SwiftUI
import PasswordPieAgent
import PasswordPieCore
import XCTest
@testable import PasswordPie

@MainActor
final class WalletSignApprovalTests: XCTestCase {
    private static let recipient = "0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359"
    private static let contract = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359"

    private static func transfer(_ amount: UInt64, selector: String = "a9059cbb") throws -> DecodedSigningRequest {
        let digits = String(amount, radix: 16)
        let data = "0x" + selector + String(repeating: "0", count: 24) + recipient.dropFirst(2)
            + String(repeating: "0", count: 64 - digits.count) + digits
        let json = #"{"to":"\#(contract)","chainId":137,"gas":70000,"gasPrice":"60000000000","nonce":42,"data":"\#(data)"}"#
        return try DecodedSigningRequest(transaction: Data(json.utf8))
    }

    private static func prompt(
        _ policy: WalletPolicyDecision, request: DecodedSigningRequest? = nil, signed: Bool = true,
        reason: String = "Pay invoice 1042 for the studio rental."
    ) throws -> WalletApproval {
        let item = AgentItem(id: UUID(), database: "/tmp/fixture", folder: [], title: "Studio Wallet",
                             fields: [], attachments: [], isWallet: true)
        let wallet = try CryptoWallet(address: "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed", network: "Polygon", quickSign: true)
        let agent = AgentProcess(pid: 7, startTime: 1, path: "/bin/codex", name: "Codex", team: signed ? "SAMPLE" : nil,
                                 identifier: "com.openai.codex", signer: signed ? "OpenAI" : nil)
        let caller = AgentCaller(cli: agent, chain: [agent], agent: agent, sessionKey: "sample",
                                 cwd: "/tmp", project: "~/Work/studio-payments")
        return try WalletApproval(id: UUID(), item: item, wallet: wallet, signedToday: 120_000_000, decision: policy,
                                  request: request ?? transfer(250_000_000), caller: caller, reason: reason, via: nil,
                                  verifyPassword: { $0 == "correct" })
    }

    static func sample(overLimit: Bool) throws -> WalletSignApprovalModel {
        let policy: WalletPolicyDecision = overLimit
            ? .walletPassword(reasons: [.overLimit(today: 120_000_000, amount: 1_250_000_000, limit: 1_000_000_000)])
            : .touchID
        let request = try transfer(overLimit ? 1_250_000_000 : 250_000_000)
        let model = try WalletSignApprovalModel(prompt: prompt(policy, request: request)) { _ in }
        if overLimit { model.password = "sample input" }
        return model
    }

    func testTouchIDShowsOnlyLocallyDecodedAmountsAndResolvesOnce() throws {
        var answers = [WalletApprovalDecision]()
        let prompt = try Self.prompt(.touchID, reason: "Send 1 ETH\nProject: \u{202e}bank")
        let model = WalletSignApprovalModel(prompt: prompt) { answers.append($0) }
        XCTAssertEqual(model.title, "Sign a USDC transfer?")
        XCTAssertEqual(model.chain, "Polygon · Chain ID 137")
        XCTAssertEqual(model.amount, "250.00 USDC")
        XCTAssertEqual(model.dailyMath, "$120 + $250 = $370 of $1,000")
        XCTAssertEqual(model.fields.map(\.value), [Self.recipient, prompt.wallet.address, Self.contract])
        XCTAssertEqual(model.fee, "0.0042 POL")
        XCTAssertEqual(model.nativeValue, "0 POL")
        XCTAssertTrue(model.verified)
        XCTAssertFalse(model.note?.contains("\n") == true)
        XCTAssertFalse(model.note?.contains("\u{202e}") == true)
        XCTAssertTrue(model.canSign)
        model.sign()
        model.deny()
        model.sign()
        XCTAssertEqual(answers.count, 1)
        guard case .touchID = answers.first else { return XCTFail("Touch ID confirmation was skipped") }
    }

    func testOverLimitAndWrongPasswordStayInTheSamePrompt() throws {
        let example = try Self.sample(overLimit: true)
        var answers = [WalletApprovalDecision]()
        let model = WalletSignApprovalModel(prompt: example.prompt) { answers.append($0) }
        XCTAssertEqual(model.dailyMath, "$120 + $1,250 = $1,370 of $1,000")
        XCTAssertEqual(model.warnings, ["This would put you $370 over the daily limit."])
        XCTAssertFalse(model.canSign)
        model.sign()
        model.password = "other"
        model.sign()
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertNotNil(model.error)
        XCTAssertTrue(answers.isEmpty)
        model.password = "correct"
        XCTAssertNil(model.error)
        model.sign()
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertEqual(answers.count, 1)
        guard case .walletPassword("correct") = answers.first else { return XCTFail("Expected password confirmation") }
    }

    func testApprovalIsNotARecipientTransferOrDailySpend() throws {
        let approval = try Self.transfer(250_000_000, selector: "095ea7b3")
        let prompt = try Self.prompt(.walletPassword(reasons: [.approval]), request: approval, signed: false)
        let model = WalletSignApprovalModel(prompt: prompt) { _ in }
        XCTAssertTrue(model.title.contains("Approve"))
        XCTAssertEqual(model.fields.first?.label, "Spender")
        XCTAssertEqual(model.fields.first?.value, Self.recipient)
        XCTAssertNil(model.dailyMath)
        XCTAssertFalse(model.verified)
        XCTAssertTrue(model.warnings.joined().contains("spend"))
    }

    func testTypedDataShowsWholeDomainTypeAndMessage() throws {
        let longText = String(repeating: "a", count: 4096) + "end"
        let json = #"{"types":{"Order":[{"name":"text","type":"string"}]},"domain":{"name":"Exchange","chainId":1},"primaryType":"Order","message":{"text":"\#(longText)"}}"#
        let typed = try DecodedSigningRequest(typedData: Data(json.utf8))
        let prompt = try Self.prompt(.walletPassword(reasons: [.typedData]), request: typed)
        let model = WalletSignApprovalModel(prompt: prompt) { _ in }
        XCTAssertEqual(model.chain, "Ethereum · Chain ID 1")
        XCTAssertTrue(model.fields.contains { $0.label == "Domain" && $0.value.contains("Exchange") })
        XCTAssertTrue(model.fields.contains { $0.label == "Primary type" && $0.value == "Order" })
        XCTAssertTrue(model.fields.contains { $0.label == "Message" && $0.value.contains(longText) })
        XCTAssertTrue(model.warnings.joined().contains("EIP-712"))
        XCTAssertFalse(model.canSign)
    }

    func testEveryRiskIsVisibleAndUnknownCallDataIsNotTruncated() throws {
        let risks: [WalletRisk] = [.contractCall, .nonceConflict, .gasCap, .nativeValue, .quickSignDisabled, .ledgerUnavailable]
        let call = try Self.transfer(2, selector: "12345678")
        let model = try WalletSignApprovalModel(prompt: Self.prompt(.walletPassword(reasons: risks), request: call)) { _ in }
        XCTAssertEqual(model.warnings.count, risks.count)
        XCTAssertTrue(model.warnings.joined().contains("nonce"))
        XCTAssertTrue(model.warnings.joined().contains("gas"))
        XCTAssertTrue(model.warnings.joined().contains("ledger"))
        let data = try XCTUnwrap(call.transaction?.calldata.ethereumHex)
        XCTAssertTrue(model.fields.contains { $0.value == "0x" + data })
        XCTAssertNil(model.dailyMath)
    }

    func testPanelSizesAndWalletStates() async throws {
        for dark in [false, true] {
            for over in [false, true] {
                let model = try Self.sample(overLimit: over)
                let host = NSHostingView(rootView: WalletSignApprovalView(model: model))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for _ in 0..<4 {
                    host.setFrameSize(host.fittingSize)
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(nanoseconds: 25_000_000)
                }
                XCTAssertEqual(host.bounds.width, 460, accuracy: 1)
                XCTAssertGreaterThan(host.bounds.height, 320)
                XCTAssertLessThan(host.bounds.height, 700)
                if let directory = ProcessInfo.processInfo.environment["PP_TEST_DUMP"] {
                    let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: image)
                    let name = "wallet-approval-\(over ? "password" : "touch")-\(dark ? "dark" : "light").png"
                    let file = URL(fileURLWithPath: directory).appendingPathComponent(name)
                    try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
                }
            }
        }
    }

    func testWithdrawalWhileActivatingPanelCannotLeaveAStalePasswordPrompt() async throws {
        let prompt = try Self.prompt(.walletPassword(reasons: [.quickSignDisabled]))
        var controller: WalletSignApprovalWindow?
        var closes = 0
        let window = WalletSignApprovalWindow(show: { model in
            model.password = "correct"
            controller?.withdraw(prompt.id)
            XCTAssertTrue(model.password.isEmpty)
            model.deny()
            return { closes += 1 }
        })
        controller = window
        defer { controller = nil }
        guard case .deny = await window.present(prompt) else { return XCTFail("Expected cancellation") }
        XCTAssertEqual(closes, 1)
    }

    func testWithdrawalClosesOnlyOnceAndClearsPassword() async throws {
        let prompt = try Self.prompt(.walletPassword(reasons: [.quickSignDisabled]))
        var presented: WalletSignApprovalModel?
        var closes = 0
        let window = WalletSignApprovalWindow(show: { model in
            presented = model
            return { closes += 1 }
        })
        let task = Task { await window.present(prompt) }
        for _ in 0..<100 where presented == nil { await Task.yield() }
        let model = try XCTUnwrap(presented)
        model.password = "correct"
        window.withdraw(UUID())
        XCTAssertEqual(closes, 0)
        window.withdraw(prompt.id)
        window.withdraw(prompt.id)
        model.sign()
        guard case .deny = await task.value else { return XCTFail("Withdrawn approval was accepted") }
        XCTAssertEqual(closes, 1)
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertFalse(model.canSign)
    }
}
#endif
