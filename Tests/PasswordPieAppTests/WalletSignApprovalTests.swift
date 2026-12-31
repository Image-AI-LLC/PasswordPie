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

    private static func transfer(_ amount: UInt64, selector: String = "a9059cbb", chain: UInt64 = 137,
                                 contract: String? = nil) throws -> DecodedSigningRequest {
        let token = try XCTUnwrap(WalletStablecoin.all.first { $0.chainID == chain && $0.symbol == "USDC" })
        let digits = String(amount, radix: 16)
        let data = "0x" + selector + String(repeating: "0", count: 24) + recipient.dropFirst(2)
            + String(repeating: "0", count: 64 - digits.count) + digits
        let json = #"{"to":"\#(contract ?? token.contract)","chainId":\#(chain),"gas":70000,"gasPrice":"60000000000","nonce":42,"data":"\#(data)"}"#
        return try DecodedSigningRequest(transaction: Data(json.utf8))
    }

    private static func prompt(
        _ policy: WalletPolicyDecision, request: DecodedSigningRequest? = nil, signed: Bool = true,
        reason: String = "Pay invoice 1042 for the studio rental.",
        verify: @escaping @MainActor (String) async -> Bool = { $0 == "correct" }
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
                                  verifyPassword: verify)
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
        XCTAssertEqual(model.feeLabel, "Max fee")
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

    func testReconfirmationAddsANoticeWithoutReplacingReviewDetails() throws {
        let initial = try Self.sample(overLimit: true)
        XCTAssertNil(initial.reconfirmationNotice)
        var prompt = initial.prompt
        prompt.needsReconfirmation = true
        let review = WalletSignApprovalModel(prompt: prompt) { _ in }
        XCTAssertEqual(review.reconfirmationNotice, "Review again: spending or risks changed.")
        XCTAssertEqual(review.fields.map(\.value), initial.fields.map(\.value))
        XCTAssertEqual(review.warnings, initial.warnings)
        XCTAssertEqual(review.dailyMath, initial.dailyMath)
        XCTAssertFalse(review.canSign)
    }

    func testBaseAndOptimismShowOnlyExecutionFeeAsBounded() throws {
        for chain: UInt64 in [8453, 10] {
            let transfer = try Self.transfer(250_000_000, chain: chain)
            let prompt = try Self.prompt(.walletPassword(reasons: [.unboundedL1DataFee]), request: transfer)
            let model = WalletSignApprovalModel(prompt: prompt) { _ in }
            XCTAssertEqual(model.feeLabel, "Max L2 fee (+ L1 data)")
            XCTAssertEqual(model.fee, "0.0042 ETH")
            XCTAssertTrue(model.warnings.joined().contains("L1 data fee"))
            XCTAssertEqual(model.dailyMath, "$120 + $250 = $370 of $1,000")
            XCTAssertFalse(model.canSign)
        }
    }

    func testOverLimitAndWrongPasswordStayInTheSamePrompt() async throws {
        let example = try Self.sample(overLimit: true)
        var answers = [WalletApprovalDecision]()
        let model = WalletSignApprovalModel(prompt: example.prompt) { answers.append($0) }
        XCTAssertEqual(model.dailyMath, "$120 + $1,250 = $1,370 of $1,000")
        XCTAssertEqual(model.warnings, ["This would put you $370 over the daily limit."])
        XCTAssertFalse(model.canSign)
        model.sign()
        model.password = "other"
        let first = try XCTUnwrap(model.sign())
        XCTAssertTrue(model.busy)
        XCTAssertNil(model.sign())
        await first.value
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertNotNil(model.error)
        XCTAssertTrue(answers.isEmpty)
        model.password = "correct"
        XCTAssertNil(model.error)
        await model.sign()?.value
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertEqual(answers.count, 1)
        guard case .walletPassword = answers.first else { return XCTFail("Expected password confirmation") }
    }

    func testExplicitOwnerDenialResolvesAsDeny() async throws {
        let prompt = try Self.prompt(.touchID)
        let window = WalletSignApprovalWindow(show: { model in
            model.deny()
            return {}
        })
        guard case .deny = await window.present(prompt) else { return XCTFail("Expected explicit denial") }
    }

    func testWithdrawalDuringVerificationDiscardsLateSuccess() async throws {
        var withdraw: (() -> Void)?
        let prompt = try Self.prompt(.walletPassword(reasons: [.quickSignDisabled]), verify: { _ in
            withdraw?()
            await Task.yield()
            return true
        })
        var answers = [WalletApprovalDecision]()
        let model = WalletSignApprovalModel(prompt: prompt) { answers.append($0) }
        withdraw = { [weak model] in model?.dismiss() }
        model.password = "correct"
        let task = try XCTUnwrap(model.sign())
        XCTAssertTrue(model.busy)
        XCTAssertTrue(model.password.isEmpty)
        await task.value
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.canSign)
        XCTAssertEqual(answers.count, 1)
        guard case .dismissed = answers.first else { return XCTFail("Late verification was accepted") }
    }

    func testApprovalIsNotARecipientTransferOrDailySpend() throws {
        let approval = try Self.transfer(250_000_000, selector: "095ea7b3")
        let prompt = try Self.prompt(.walletPassword(reasons: [.approval]), request: approval, signed: false)
        let model = WalletSignApprovalModel(prompt: prompt) { _ in }
        XCTAssertTrue(model.title.contains("Approve"))
        XCTAssertEqual(model.amount, "250.00 USDC")
        XCTAssertEqual(model.fields.first?.label, "Spender")
        XCTAssertEqual(model.fields.first?.value, Self.recipient)
        XCTAssertNil(model.dailyMath)
        XCTAssertFalse(model.verified)
        XCTAssertTrue(model.warnings.joined().contains("spend"))
    }

    func testUnverifiedApprovalShowsRawArgumentsAndBothPossibleMeanings() throws {
        let contract = "0x3535353535353535353535353535353535353535"
        let request = try Self.transfer(250_000_000, selector: "095ea7b3", contract: contract)
        let prompt = try Self.prompt(.walletPassword(reasons: [.unverifiedApprove]), request: request)
        let model = WalletSignApprovalModel(prompt: prompt) { _ in }
        XCTAssertTrue(model.title.contains("unverified"))
        XCTAssertEqual(model.amount, "approve · 0x095ea7b3")
        XCTAssertTrue(model.fields.contains { $0.label == "Approved address" && $0.value == Self.recipient })
        XCTAssertTrue(model.fields.contains { $0.label == "Raw uint256 argument" && $0.value == "250000000" })
        XCTAssertTrue(model.fields.contains { $0.label == "Contract" && $0.value == contract })
        XCTAssertTrue(model.warnings.joined().contains("ERC-20 spending allowance"))
        XCTAssertTrue(model.warnings.joined().contains("ERC-721 NFT approval"))
        XCTAssertNil(model.dailyMath)
        XCTAssertFalse(model.canSign)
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
            let base = try Self.prompt(.walletPassword(reasons: [.unboundedL1DataFee]),
                                       request: Self.transfer(250_000_000, chain: 8453))
            let approval = try Self.transfer(12345, selector: "095ea7b3",
                                             contract: "0x3535353535353535353535353535353535353535")
            let ambiguous = try Self.prompt(.walletPassword(reasons: [.unverifiedApprove]), request: approval)
            var renewed = try Self.sample(overLimit: true).prompt
            renewed.needsReconfirmation = true
            let states = try [("touch", Self.sample(overLimit: false)), ("password", Self.sample(overLimit: true)),
                              ("base", WalletSignApprovalModel(prompt: base) { _ in }),
                              ("unverified", WalletSignApprovalModel(prompt: ambiguous) { _ in }),
                              ("renewed", WalletSignApprovalModel(prompt: renewed) { _ in })]
            for (state, model) in states {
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
                    let name = "wallet-approval-\(state)-\(dark ? "dark" : "light").png"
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
        guard case .dismissed = await window.present(prompt) else { return XCTFail("Expected cancellation") }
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
        guard case .dismissed = await task.value else { return XCTFail("Withdrawn approval was accepted") }
        XCTAssertEqual(closes, 1)
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertFalse(model.canSign)
    }
}
#endif
