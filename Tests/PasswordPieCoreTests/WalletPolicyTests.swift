import Foundation
import SQLite3
import XCTest
@testable import PasswordPieCore

final class WalletPolicyTests: XCTestCase {
    private let address = "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
    private let polygon = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359"
    private let eth = "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
    private let day = Date(timeIntervalSince1970: 1_728_000_000)
    private func makeWallet() throws -> CryptoWallet {
        try CryptoWallet(address: address, network: "Polygon", quickSign: true)
    }

    private func transfer(_ amount: UInt64 = 250_000_000, chain: UInt64 = 137, token: String? = nil, gasPrice: String = "1",
                          value: Int = 0, selector: String = "a9059cbb", nonce: Int = 0, recipient: String = "35") throws -> DecodedSigningRequest {
        let to = token ?? polygon
        let word = String(amount, radix: 16)
        let data = selector + String(repeating: "0", count: 24) + String(repeating: recipient, count: 20)
            + String(repeating: "0", count: 64 - word.count) + word
        let json = #"{"chainId":\#(chain),"gasLimit":100000,"gasPrice":"\#(gasPrice)","nonce":\#(nonce),"value":\#(value),"to":"\#(to)","data":"0x\#(data)"}"#
        return try DecodedSigningRequest(transaction: Data(json.utf8))
    }

    private func file() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("ledger.sqlite")
    }

    func testReservedWalletFieldsAreNotOrdinaryTemplateSecrets() throws {
        var entry = VaultEntry()
        entry.title = "Studio"
        entry.url = "https://example.org"
        let wallet = try makeWallet()
        wallet.write(into: &entry, keystore: "encrypted")
        XCTAssertEqual(entry.category, .cryptoWallet)
        XCTAssertEqual(try CryptoWallet(entry: entry), wallet)
        XCTAssertTrue(EntryMerge.isReservedKey("PasswordPie.Wallet.Keystore"))
        XCTAssertTrue(try XCTUnwrap(entry.fields.first { $0.key == CryptoWallet.keystoreKey }).protected)
        XCTAssertFalse(TemplateForm.read(entry, as: .cryptoWallet).boundKeys.contains(CryptoWallet.keystoreKey))
        XCTAssertEqual(entry.value(for: "Wallet Daily Limit"), "1000")
        XCTAssertEqual(CryptoWallet.dollars(1_000_000_000), "$1,000")
        XCTAssertEqual(CryptoWallet.dollars(12_345_000_001), "$12,345.000001")
        XCTAssertEqual(try CryptoWallet.parseUSD("12.345678"), 12_345_678)
        for bad in ["1e3", "0.0000001", "-1", "100000000000000000000", "1.", ""] {
            XCTAssertThrowsError(try CryptoWallet.parseUSD(bad))
        }
        entry.setValue("oops", for: "Wallet Signing Paused")
        XCTAssertThrowsError(try CryptoWallet(entry: entry))
        #if PP_DIRECT
        var sharing = AgentSharing()
        sharing.set(folder: ["Agents"], shared: true)
        entry.groupPath = ["Agents"]
        XCTAssertFalse(sharing.covers(entry))
        XCTAssertTrue(sharing.allowsWallet(entry), "wallets default to visible unless hidden")
        XCTAssertFalse(sharing.isWalletHidden(entry))

        sharing.setWalletHidden(entry.id, hidden: true)
        XCTAssertFalse(sharing.covers(entry))
        XCTAssertFalse(sharing.allowsWallet(entry))
        XCTAssertTrue(sharing.isWalletHidden(entry))

        var customData: [String: String] = [:]
        sharing.write(into: &customData)
        let reloaded = AgentSharing(customData: customData)
        XCTAssertFalse(reloaded.allowsWallet(entry))
        XCTAssertTrue(reloaded.isWalletHidden(entry))

        sharing.setWalletHidden(entry.id, hidden: false)
        XCTAssertTrue(sharing.allowsWallet(entry))
        XCTAssertFalse(sharing.isWalletHidden(entry))

        let unreadable = AgentSharing(customData: [AgentSharing.customDataKey: "{not-json"])
        XCTAssertTrue(unreadable.unreadable)
        XCTAssertFalse(unreadable.allowsWallet(entry), "unreadable sharing record must fail closed")
        XCTAssertTrue(unreadable.isWalletHidden(entry))

        entry.trashed = true
        XCTAssertFalse(sharing.allowsWallet(entry))
        #endif
    }

    func testExactContractsFeesAndNonTransferEscalations() throws {
        let ledger = WalletSigningLedger(url: try file())
        var wallet = try makeWallet()
        try ledger.enroll(address: address)
        func decide(_ tx: DecodedSigningRequest) -> WalletPolicyDecision {
            ledger.evaluate(wallet: wallet, request: tx, now: day)
        }
        for token in WalletStablecoin.all {
            XCTAssertEqual(try EthereumAddress.checksummed(token.contract), token.contract)
            let expected: WalletPolicyDecision = token.chainID == 8453 || token.chainID == 10
                ? .walletPassword(reasons: [.unboundedL1DataFee]) : .touchID
            XCTAssertEqual(try decide(transfer(chain: token.chainID, token: token.contract)), expected)
        }
        XCTAssertEqual(WalletStablecoin.all.count, 19)
        XCTAssertEqual(try decide(transfer(1_000_000_000)), .touchID)
        XCTAssertEqual(try decide(transfer(1_000_000_001)), .walletPassword(reasons: [.overLimit(today: 0, amount: 1_000_000_001, limit: 1_000_000_000)]))
        XCTAssertEqual(try decide(transfer(1, gasPrice: "100000000000000")), .touchID)
        XCTAssertEqual(try decide(transfer(1, gasPrice: "100000000000001")), .walletPassword(reasons: [.gasCap]))
        XCTAssertEqual(try decide(transfer(1, chain: 1, token: eth, gasPrice: "50000000001")), .walletPassword(reasons: [.gasCap]))
        XCTAssertEqual(try decide(transfer(value: 1)), .walletPassword(reasons: [.nativeValue]))
        XCTAssertEqual(try decide(transfer(chain: 1)), .walletPassword(reasons: [.unpricedToken]))
        XCTAssertEqual(try decide(transfer(selector: "095ea7b3")), .walletPassword(reasons: [.approval]))
        XCTAssertEqual(try decide(transfer(selector: "deadbeef")), .walletPassword(reasons: [.contractCall]))
        let native = try DecodedSigningRequest(transaction: Data(#"{"chainId":1,"gasLimit":21000,"gasPrice":1,"nonce":0,"to":"0x3535353535353535353535353535353535353535","value":1}"#.utf8))
        XCTAssertEqual(decide(native), .walletPassword(reasons: [.nativeTransfer]))
        let typed = try DecodedSigningRequest(typedData: Data(#"{"types":{"EIP712Domain":[],"Order":[{"name":"size","type":"uint256"}]},"domain":{},"primaryType":"Order","message":{"size":100}}"#.utf8))
        XCTAssertEqual(decide(typed), .walletPassword(reasons: [.typedData]))
        wallet.quickSign = false
        XCTAssertEqual(try decide(transfer()), .walletPassword(reasons: [.quickSignDisabled]))
        wallet.paused = true
        XCTAssertEqual(try decide(transfer()), .paused)
        let paused = try transfer()
        XCTAssertThrowsError(try ledger.reserve(wallet: wallet, request: paused, authorized: .walletPassword,
                                                reviewed: ledger.review(wallet: wallet, request: paused, now: day), now: day))
    }

    func testBaseAndOptimismRejectQuickSigningBelowBothCaps() throws {
        let ledger = WalletSigningLedger(url: try file()), wallet = try makeWallet()
        try ledger.enroll(address: address)
        let data = try XCTUnwrap(transfer().transaction?.calldata.ethereumHex)
        for chain: UInt64 in [8453, 10] {
            let token = try XCTUnwrap(WalletStablecoin.all.first { $0.chainID == chain && $0.symbol == "USDC" })
            let json = #"{"chainId":\#(chain),"gas":70000,"maxFeePerGas":1000000000,"maxPriorityFeePerGas":1,"nonce":0,"to":"\#(token.contract)","data":"0x\#(data)"}"#
            let request = try DecodedSigningRequest(transaction: Data(json.utf8))
            XCTAssertEqual(ledger.evaluate(wallet: wallet, request: request, now: day),
                           .walletPassword(reasons: [.unboundedL1DataFee]))
            XCTAssertThrowsError(try ledger.reserve(wallet: wallet, request: request, authorized: .touchID,
                                                    reviewed: ledger.review(wallet: wallet, request: request, now: day), now: day))
        }
    }

    func testUnknownCallNonceTracksAllCalldataButNotFeeBumps() throws {
        let ledger = WalletSigningLedger(url: try file()), wallet = try makeWallet()
        try ledger.enroll(address: address)
        let request = try transfer(1, selector: "deadbeef")
        let hold = try ledger.reserve(wallet: wallet, request: request, authorized: .walletPassword,
                                      reviewed: ledger.review(wallet: wallet, request: request, now: day), now: day)
        try ledger.commit(hold)
        let bump = try transfer(1, gasPrice: "2", selector: "deadbeef")
        let changed = try transfer(2, selector: "deadbeef")
        XCTAssertEqual(ledger.evaluate(wallet: wallet, request: bump, now: day),
                       .walletPassword(reasons: [.contractCall]))
        XCTAssertEqual(ledger.evaluate(wallet: wallet, request: changed, now: day),
                       .walletPassword(reasons: [.contractCall, .nonceConflict]))
    }

    func testWalletPasswordReviewRejectsChangedTotalsAndRisksBeforeCharging() throws {
        let first = try transfer(600_000_000, nonce: 1), next = try transfer(600_000_000, nonce: 2)
        let small = try transfer(100_000_000, nonce: 3)
        var wallet = try makeWallet()
        wallet.quickSign = false
        let ledger = WalletSigningLedger(url: try file())
        try ledger.enroll(address: address)
        let stale = ledger.review(wallet: wallet, request: next, now: day)
        let sameTier = ledger.review(wallet: wallet, request: small, now: day)
        let other = WalletSigningLedger(url: ledger.url)
        let hold = try other.reserve(wallet: wallet, request: first, authorized: .walletPassword,
                                     reviewed: other.review(wallet: wallet, request: first, now: day), now: day)
        try other.commit(hold)
        XCTAssertEqual(stale.signedToday, 0)
        XCTAssertEqual(stale.decision, .walletPassword(reasons: [.quickSignDisabled]))
        XCTAssertEqual(sameTier.decision, ledger.evaluate(wallet: wallet, request: small, now: day))
        for (request, reviewed) in [(next, stale), (small, sameTier)] {
            XCTAssertThrowsError(try ledger.reserve(wallet: wallet, request: request, authorized: .walletPassword,
                                                    reviewed: reviewed, now: day)) { error in
                XCTAssertEqual(error as? WalletSigningLedger.Problem, .authorizationChanged)
            }
        }
        XCTAssertEqual(try ledger.signedToday(address: address, now: day), 600_000_000)
        XCTAssertEqual(try ledger.log(address: address).count, 1)
        let fresh = ledger.review(wallet: wallet, request: next, now: day)
        XCTAssertEqual(fresh.signedToday, 600_000_000)
        XCTAssertEqual(fresh.decision, .walletPassword(reasons: [
            .overLimit(today: 600_000_000, amount: 600_000_000, limit: 1_000_000_000), .quickSignDisabled
        ]))
        _ = try ledger.reserve(wallet: wallet, request: next, authorized: .walletPassword, reviewed: fresh, now: day)
        XCTAssertEqual(try ledger.signedToday(address: address, now: day), 1_200_000_000)
    }

    func testUnverifiedApprovalArgumentChangeInvalidatesReviewEvenWithIdenticalSpend() throws {
        let unknown = "0x3535353535353535353535353535353535353535"
        let first = try transfer(1, token: unknown, selector: "095ea7b3")
        let next = try transfer(2, token: unknown, selector: "095ea7b3")
        let wallet = try makeWallet(), ledger = WalletSigningLedger(url: try file())
        try ledger.enroll(address: address)
        let stale = ledger.review(wallet: wallet, request: next, now: day)
        let hold = try ledger.reserve(wallet: wallet, request: first, authorized: .walletPassword,
                                      reviewed: ledger.review(wallet: wallet, request: first, now: day), now: day)
        try ledger.commit(hold)
        let fresh = ledger.review(wallet: wallet, request: next, now: day)
        XCTAssertEqual(stale.signedToday, fresh.signedToday)
        guard case .walletPassword(let risks) = fresh.decision else { return XCTFail() }
        XCTAssertTrue(risks.contains(.nonceConflict))
        XCTAssertThrowsError(try ledger.reserve(wallet: wallet, request: next, authorized: .walletPassword,
                                                reviewed: stale, now: day)) { error in
            XCTAssertEqual(error as? WalletSigningLedger.Problem, .authorizationChanged)
        }
        XCTAssertEqual(try ledger.log(address: address).count, 1)
        XCTAssertEqual(try ledger.signedToday(address: address, now: day), 0)
    }

    func testReservationsPersistAndCannotRefundCommittedSignaturesOrSplitAcrossChains() throws {
        let path = try file(), wallet = try makeWallet(), first = try transfer(800_000_000)
        let ledger = WalletSigningLedger(url: path)
        try ledger.enroll(address: address)
        let second = WalletSigningLedger(url: path)
        let tx = try transfer(300_000_000, chain: 1, token: eth)
        let hold = try ledger.reserve(wallet: wallet, request: first, authorized: .touchID,
                                      reviewed: ledger.review(wallet: wallet, request: first, now: day), now: day)
        XCTAssertThrowsError(try second.reserve(wallet: wallet, request: tx, authorized: .touchID,
                                                reviewed: second.review(wallet: wallet, request: tx, now: day), now: day))
        XCTAssertEqual(try second.signedToday(address: address.lowercased(), now: day), 800_000_000)
        try ledger.release(hold)
        XCTAssertEqual(try second.signedToday(address: address, now: day), 0)
        let reserved = try second.reserve(wallet: wallet, request: first, authorized: .touchID,
                                          reviewed: second.review(wallet: wallet, request: first, now: day), now: day)
        try second.commit(reserved)
        XCTAssertThrowsError(try second.release(reserved))
        XCTAssertEqual(try ledger.signedToday(address: address, now: day.addingTimeInterval(86399)), 800_000_000)
        let next = day.addingTimeInterval(86400)
        XCTAssertEqual(try ledger.signedToday(address: address, now: next), 0)
        XCTAssertEqual(ledger.evaluate(wallet: wallet, request: tx, now: next), .touchID)
        for change in [try transfer(5), try transfer(800_000_000, recipient: "36")] {
            XCTAssertEqual(ledger.evaluate(wallet: wallet, request: change, now: next), .walletPassword(reasons: [.nonceConflict]))
        }
        let over = try ledger.reserve(wallet: wallet, request: tx, authorized: .walletPassword,
                                      reviewed: ledger.review(wallet: wallet, request: tx, now: day), now: day)
        try ledger.commit(over)
        XCTAssertEqual(try ledger.signedToday(address: address, now: day), 1_100_000_000)
        XCTAssertEqual(try second.log(address: address).map(\.status), ["signed", "signed"])
    }

    func testReadsUseCommittedSnapshotWhileAnotherConnectionHasTheWriterSlot() throws {
        let path = try file(), ledger = WalletSigningLedger(url: path)
        let wallet = try makeWallet(), tx = try transfer()
        try ledger.enroll(address: address)
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path, &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        XCTAssertEqual(sqlite3_exec(writer, "BEGIN IMMEDIATE; DELETE FROM wallets", nil, nil, nil), SQLITE_OK)
        defer { sqlite3_exec(writer, "ROLLBACK", nil, nil, nil) }
        XCTAssertEqual(try ledger.signedToday(address: address, now: day), 0)
        XCTAssertTrue(try ledger.log(address: address).isEmpty)
        XCTAssertEqual(ledger.review(wallet: wallet, request: tx, now: day).decision, .touchID)
    }

    func testMissingAndBrokenLedgerNeverResetToZero() throws {
        let path = try file(), wallet = try makeWallet(), tx = try transfer()
        let ledger = WalletSigningLedger(url: path)
        XCTAssertEqual(ledger.evaluate(wallet: wallet, request: tx, now: day), .walletPassword(reasons: [.ledgerUnavailable]))
        try ledger.enroll(address: address)
        try Data("not a database".utf8).write(to: path)
        XCTAssertEqual(ledger.evaluate(wallet: wallet, request: tx, now: day), .walletPassword(reasons: [.ledgerUnavailable]))
        XCTAssertThrowsError(try ledger.reserve(wallet: wallet, request: tx, authorized: .touchID,
                                                reviewed: ledger.review(wallet: wallet, request: tx, now: day), now: day))
    }

    func testSimultaneousApprovalsRecheckTheLimitInsideTheWrite() async throws {
        let path = try file(), wallet = try makeWallet(), tx = try transfer(600_000_000), now = day
        let ledger = WalletSigningLedger(url: path)
        try ledger.enroll(address: address)
        let reviewed = ledger.review(wallet: wallet, request: tx, now: now)
        let successes = await withTaskGroup(of: Bool.self, returning: Int.self) { tasks in
            for _ in 0..<4 {
                tasks.addTask {
                    let other = WalletSigningLedger(url: path)
                    return (try? other.reserve(wallet: wallet, request: tx, authorized: .touchID,
                                               reviewed: reviewed, now: now)) != nil
                }
            }
            var count = 0
            for await result in tasks where result { count += 1 }
            return count
        }
        XCTAssertEqual(successes, 1)
        XCTAssertEqual(try ledger.signedToday(address: address, now: now), 600_000_000)
        XCTAssertEqual(try ledger.log(address: address).map(\.status), ["reserved"])
        try ledger.enroll(address: address)
        XCTAssertEqual(try ledger.signedToday(address: address, now: now), 600_000_000)
        XCTAssertEqual(ledger.evaluate(wallet: wallet, request: tx, now: now.addingTimeInterval(-1)),
                       .walletPassword(reasons: [.ledgerUnavailable]))
        let other = "0x3535353535353535353535353535353535353535"
        try ledger.enroll(address: other)
        XCTAssertEqual(try ledger.signedToday(address: other, now: now), 0)
        XCTAssertThrowsError(try ledger.sign(wallet: wallet, request: tx, authorized: .walletPassword,
                                             reviewed: ledger.review(wallet: wallet, request: tx, now: now),
                                             privateKey: Data(repeating: 1, count: 32), now: now))
        XCTAssertEqual(try ledger.log(address: address).count, 1)
    }

    func testDAIRoundsUpOnlyForBudget() throws {
        let token = try XCTUnwrap(WalletStablecoin.lookup(chainID: 1, contract: "0x6B175474E89094C44Da98b954EedeAC495271d0F"))
        XCTAssertEqual(token.displayAmount("1230000000000000001"), "1.230000000000000001")
        XCTAssertEqual(token.usdMicros("1230000000000000001"), 1_230_001)
        XCTAssertEqual(token.usdMicros("1"), 1)
        XCTAssertEqual(token.usdMicros("0"), 0)
    }
}
