import Foundation
@testable import PasswordPieCore
import XCTest

final class WalletTransactionTests: XCTestCase {
    private let to = "0x3535353535353535353535353535353535353535"
    private let token = "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359"
    private let legacy = #"{"chainId":1,"nonce":9,"gasPrice":"20000000000","gasLimit":21000,"to":"0x3535353535353535353535353535353535353535","value":1000000000000000000,"data":"0x"}"#
    private let transfer = "0xa9059cbb0000000000000000000000003535353535353535353535353535353535353535000000000000000000000000000000000000000000000000000000000ee6b280"

    private func decode(_ input: String) throws -> DecodedSigningRequest {
        try DecodedSigningRequest(transaction: Data(input.utf8))
    }

    private func hex(_ input: String) throws -> Data { try XCTUnwrap(Data(ethereumHex: input)) }

    private var dynamic: String {
        let key = String(repeating: "ab", count: 32)
        return #"""
        {
          "chainId":"0x89","nonce":"9","gas":"0x109a0","type":"0x2","maxFeePerGas":"31000000000",
          "maxPriorityFeePerGas":2000000000,"to":"\#(token)","data":"\#(transfer)",
          "accessList":[{"address":"\#(to)","storageKeys":["0x\#(key)"]}]
        }
        """#
    }

    // https://eips.ethereum.org/EIPS/eip-155#example
    func testLegacySigningPreimageAndSignature() throws {
        let unsigned = try hex("ec098504a817c800825208943535353535353535353535353535353535353535880de0b6b3a764000080018080")
        let signed = try hex("f86c098504a817c800825208943535353535353535353535353535353535353535880de0b6b3a76400008025a028ef61340bd939bc2195fe537567866003e1a15d3c71ff63e1590620aa636276a067cbe9d8997f761aecb703304b3800ccf555c9f3dc64214b297fb1966a3b6d83")
        let request = try decode(legacy)
        XCTAssertEqual(request.digest.ethereumHex, "daf5a779ae972f972197303d7b574746c7ef83eadac0f2791ad23db92e4c8e53")
        XCTAssertEqual(request.action, .nativeTransfer)
        XCTAssertEqual(request.nativeValueWei, "1000000000000000000")
        XCTAssertEqual(request.maxFeeWei, "420000000000000")
        XCTAssertEqual(request.recipient, to)
        let decoded = try TransactionFixture(encoded: signed)
        XCTAssertEqual(decoded.unsigned, unsigned)
        XCTAssertEqual(decoded.encoded, signed)
        XCTAssertEqual(try TransactionFixture(encoded: unsigned).encoded, unsigned)
        XCTAssertEqual(try request.signedTransaction(signature: XCTUnwrap(decoded.signature)), signed)
    }

    // Offline reference: viem 2.58.15 serializeTransaction, keccak256, signTransaction (EIP-155 example key).
    func testDynamicFeeTransactionWithAccessList() throws {
        let unsigned = try hex("0x02f8a88189098477359400850737be7600830109a0943c499c542cef5e3811e1192ce70d8cc03d5c335980b844a9059cbb0000000000000000000000003535353535353535353535353535353535353535000000000000000000000000000000000000000000000000000000000ee6b280f838f7943535353535353535353535353535353535353535e1a0abababababababababababababababababababababababababababababababab")
        let signed = try hex("0x02f8eb8189098477359400850737be7600830109a0943c499c542cef5e3811e1192ce70d8cc03d5c335980b844a9059cbb0000000000000000000000003535353535353535353535353535353535353535000000000000000000000000000000000000000000000000000000000ee6b280f838f7943535353535353535353535353535353535353535e1a0abababababababababababababababababababababababababababababababab80a022ff6f2cf4d65554dc41ea6773d604efddba3b417c889002c81fb37cb300cb49a0336c3fb3a1060320f056b8bc8d7d3fc7dd0152ab61990ed568443105934bd6a9")
        let request = try decode(dynamic)
        XCTAssertEqual(request.digest, try hex("0x424e542098c3eeb8273c7bee36ec8b43ce59faf09fd9e1fdb18270df7b587670"))
        XCTAssertEqual(request.chainID, 137)
        XCTAssertEqual(request.nonce, "9")
        XCTAssertEqual(request.action, .erc20Transfer)
        XCTAssertEqual(request.contract, token)
        XCTAssertEqual(request.recipient, to)
        XCTAssertEqual(request.amount, "250000000")
        XCTAssertEqual(request.nativeValueWei, "0")
        XCTAssertEqual(request.maxFeeWei, "2108000000000000")
        XCTAssertTrue(request.summary.contains("USDC"))
        XCTAssertEqual(request.transaction?.unsigned, unsigned)
        XCTAssertEqual(try TransactionFixture(encoded: unsigned).encoded, unsigned)
        let decoded = try TransactionFixture(encoded: signed)
        XCTAssertEqual(decoded.encoded, signed)
        XCTAssertEqual(decoded.unsigned, unsigned)
        XCTAssertEqual(try request.signedTransaction(signature: XCTUnwrap(decoded.signature)), signed)
        XCTAssertEqual(decoded.signature?.last, 0)
        let signature = try Secp256k1.sign(digest: request.digest, privateKey: Data(repeating: 0x46, count: 32))
        XCTAssertEqual(try request.signedTransaction(signature: signature), signed)
    }

    func testNoBlindSignOrSpoofedSummary() {
        for data in [Data(repeating: 7, count: 32), Data(("0x" + String(repeating: "ff", count: 32)).utf8),
                     Data(#"{"method":"eth_sign","params":[]}"#.utf8), Data(#"{"digest":"0x01"}"#.utf8)] {
            XCTAssertThrowsError(try DecodedSigningRequest(transaction: data)) {
                XCTAssertEqual($0 as? WalletPayloadError, .blindSignForbidden)
            }
            XCTAssertThrowsError(try DecodedSigningRequest(typedData: data)) {
                XCTAssertEqual($0 as? WalletPayloadError, .blindSignForbidden)
            }
        }
        for extra in [#""action":"transfer""#, #""summary":"1 USDC""#, #""from":"0x""#, #""v":0"#, #""nonce":9"#,
                      #""no\u006ece":0"#, #""maxFeePerGas":2"#, #""accessList":[]"#, #""gas":1"#, #""type":"0x2""#] {
            XCTAssertThrowsError(try decode("{" + extra + "," + legacy.dropFirst()), extra)
        }
    }

    func testStrictQuantitiesAndAddress() throws {
        let max = "115792089237316195423570985008687907853269984665640564039457584007913129639935"
        let set: (String) -> String = { self.legacy.replacingOccurrences(of: "1000000000000000000", with: $0) }
        XCTAssertEqual(try decode(set(max)).nativeValueWei, max)
        XCTAssertEqual(try decode(set("\"0x" + String(repeating: "FF", count: 32) + "\"")).nativeValueWei, max)
        for input in [max + "0", "0.01", "01", "false", "1e9", "-1", "null", #""0x""#, #""0xgg""#, #""+5""#] {
            XCTAssertThrowsError(try decode(set(input)), input)
        }
        for (old, bad) in [("2000000000,", "32000000000,"), ("0x89", "0x0"), ("0x109a0", "0xfffffffffffffffff"),
                           ("0x109a0", "0x0"), ("0x2", "0x1"), (token, token.lowercased().replacingOccurrences(of: "c", with: "C")),
                           (token, "0x01"), (transfer, "0xa"), ("abab", "ab"), ("31000000000", max)] {
            XCTAssertThrowsError(try decode(dynamic.replacingOccurrences(of: old, with: bad)), old)
        }
    }

    func testTransferAndApprovalRequireExactABI() throws {
        let call = { (data: String) in try self.decode(self.dynamic.replacingOccurrences(of: self.transfer, with: data)) }
        let approve = transfer.replacingOccurrences(of: "a9059cbb", with: "095ea7b3")
        let approval = try call(approve)
        XCTAssertEqual(approval.action, .erc20Approve)
        XCTAssertEqual(approval.recipient, to)
        XCTAssertEqual(approval.amount, "250000000")
        XCTAssertNil(approval.rawApprovalArgument)
        XCTAssertEqual(approval.summary, "Approve 250 USDC")
        for bytes in [transfer + "00", String(transfer.dropLast(2)), "0xa9059cbbff" + transfer.dropFirst(12),
                      approve + "00", "0x095ea7b3ff" + approve.dropFirst(12), "0x1234", "0xdeadbeef"] {
            let request = try call(bytes)
            XCTAssertEqual(request.action, .contractCall)
            XCTAssertNil(request.amount)
            XCTAssertEqual(request.selector, String(bytes.prefix(10)))
            XCTAssertEqual(request.dataLength, (bytes.count - 2) / 2)
        }
    }

    func testUnverifiedApproveDoesNotAssumeAnERC20Amount() throws {
        let wallet = try CryptoWallet(address: to, network: "Polygon", quickSign: true)
        let max = "115792089237316195423570985008687907853269984665640564039457584007913129639935"
        let data = "0x095ea7b3" + String(transfer.dropFirst(10).dropLast(64)) + String(repeating: "f", count: 64)
        let approve = dynamic.replacingOccurrences(of: transfer, with: data)
        // Both a different contract on Polygon and the same address on another chain are unverified.
        for input in [approve.replacingOccurrences(of: token, with: to),
                      approve.replacingOccurrences(of: "0x89", with: "0x1")] {
            let request = try decode(input)
            XCTAssertEqual(request.action, .unverifiedApprove)
            XCTAssertEqual(request.recipient, to)
            XCTAssertEqual(request.rawApprovalArgument, max)
            XCTAssertNil(request.amount)
            XCTAssertNil(request.token)
            XCTAssertNil(CryptoWalletPolicy.quote(request))
            XCTAssertEqual(request.summary, "Unverified approve (ERC-20 or ERC-721)")
            XCTAssertEqual(CryptoWalletPolicy.decide(wallet: wallet, request: request, today: 0, conflict: false),
                           .walletPassword(reasons: [.unverifiedApprove]))
        }
    }

    func testRLPBoundariesAndInvalidEncodings() throws {
        for size in [0, 1, 54, 55, 56, 255, 256, 2048] {
            let item = RLP.list([.bytes(Data(repeating: 0xab, count: size)), .list([.bytes(Data([0]))])])
            XCTAssertEqual(try RLP.decode(item.encoded), item)
        }
        for bytes in ["", "8101", "b80101", "b9003800", "bfFFFFFFFFFFFFFFFF", "8000", "c18100", "f80180", "f9003880", "c280"] {
            XCTAssertThrowsError(try RLP.decode(hex(bytes)), bytes)
        }
        var nested = RLP.bytes(Data())
        for _ in 0..<80 { nested = .list([nested]) }
        XCTAssertThrowsError(try RLP.decode(nested.encoded))
    }

    func testInvalidSignatureAndLeadingZeroQuantities() throws {
        let request = try decode(dynamic)
        for signature in [Data(), Data(repeating: 0, count: 65), Data(repeating: 1, count: 64) + [2],
                          Data(repeating: 255, count: 64) + [1], Data(repeating: 0xa0, count: 64) + [1]] {
            XCTAssertThrowsError(try request.signedTransaction(signature: signature))
        }
        let raw = try XCTUnwrap(request.transaction?.unsigned)
        guard case .list(var fields) = try RLP.decode(Data(raw.dropFirst())) else { return XCTFail() }
        for (index, bad) in [(0, RLP.bytes(Data([0, 137]))), (1, .bytes(Data([0]))), (5, .bytes(Data([1]))),
                             (8, .list([.bytes(Data())]))] {
            var invalid = fields
            invalid[index] = bad
            XCTAssertThrowsError(try TransactionFixture(encoded: Data([2]) + RLP.list(invalid).encoded))
        }
        fields.append(contentsOf: [.bytes(Data([2])), .bytes(Data([1])), .bytes(Data([1]))])
        XCTAssertThrowsError(try TransactionFixture(encoded: Data([2]) + RLP.list(fields).encoded))
        XCTAssertThrowsError(try TransactionFixture(encoded: raw + [0]))
    }

    // EIP-712 Mail and a second viem vector covering nested arrays, integer boundaries, bytes and flags.
    private let mail = #"{"domain":{"name":"Ether Mail","version":"1","chainId":1,"verifyingContract":"0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},"types":{"Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}],"Mail":[{"name":"from","type":"Person"},{"name":"to","type":"Person"},{"name":"contents","type":"string"}]},"primaryType":"Mail","message":{"from":{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"},"to":{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},"contents":"Hello, Bob!"}}"#
    private let order = #"{"domain":{"name":"Test","chainId":137},"types":{"Order":[{"name":"items","type":"Item[][2]"},{"name":"memo","type":"bytes"}],"Item":[{"name":"cost","type":"int24"},{"name":"flag","type":"bool"},{"name":"tag","type":"bytes3"},{"name":"id","type":"uint256"}]},"primaryType":"Order","message":{"items":[[{"cost":-8388608,"flag":true,"tag":"0x414243","id":"115792089237316195423570985008687907853269984665640564039457584007913129639935"}],[]],"memo":"0x0102"}}"#

    func testEIP712ReferenceDigestAndReviewFields() throws {
        let req = try DecodedSigningRequest(typedData: Data(mail.utf8))
        XCTAssertEqual(req.digest, try hex("0xbe609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2"))
        XCTAssertEqual(req.action, .eip712TypedData)
        XCTAssertEqual(req.chainID, 1)
        XCTAssertEqual(req.typedData?.primaryType, "Mail")
        XCTAssertTrue(req.typedData?.domain.contains("Ether Mail") == true)
        XCTAssertTrue(req.typedData?.message.contains("Hello, Bob!") == true)
        XCTAssertFalse(req.summary.contains("Bob"))
        XCTAssertNil(try req.signedTransaction(signature: Data(repeating: 1, count: 65)))
        let explicit = mail.replacingOccurrences(of: #""types":{"#, with: #""types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],"#)
        XCTAssertEqual(try DecodedSigningRequest(typedData: Data(explicit.utf8)).digest, req.digest)
        XCTAssertEqual(try DecodedSigningRequest(typedData: Data(order.utf8)).digest, try hex("0x7690c74374de02fd42f5f92a1a3f42663180e385b918d459fee386c9acc28920"))
    }

    func testRejectMalformedTypedData() {
        for (old, bad) in [("Item[][2]", "Item[][3]"), ("Item[][2]", "Item[0]"), ("Item[][2]", "Unknown[]"),
                           ("8388608", "8388609"), ("24", "16"), ("true", "1"), ("0x414243", "0x41"),
                           ("bytes3", "bytes33"), ("uint256", "uint"), ("uint256", "uint7"), ("cost", "flag"),
                           ("\"memo\":\"0x0102\"", "\"memo\":\"0x0102\",\"other\":1"), ("Order", "Order()"),
                           ("\"chainId\":137", "\"chainId\":137,\"chainId\":1"), ("\"cost\":-8388608,", "")] {
            let input = Data(order.replacingOccurrences(of: old, with: bad).utf8)
            XCTAssertThrowsError(try DecodedSigningRequest(typedData: input), bad)
        }
        let oversized = order + String(repeating: " ", count: 65536)
        XCTAssertThrowsError(try EIP712TypedData(json: Data(oversized.utf8)))
        let deep = String(repeating: "[", count: 500) + String(repeating: "]", count: 500)
        for bad in [order + "{}", order + "!", deep, order.replacingOccurrences(of: "true", with: deep)] {
            XCTAssertThrowsError(try DecodedSigningRequest(typedData: Data(bad.utf8)))
        }
    }

    func testBadAddressAndTypedMessageDisplaySafety() throws {
        let replacement = "0x" + String(repeating: "ab", count: 33)
        let invalid = mail.replacingOccurrences(of: "0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826", with: replacement)
        XCTAssertThrowsError(try EIP712TypedData(json: Data(invalid.utf8)))
        let escaped = mail.replacingOccurrences(of: "Hello, Bob!", with: #"Hello\nWallet: \u202e"#)
        let message = try EIP712TypedData(json: Data(escaped.utf8)).message
        XCTAssertTrue(message.contains(#"Hello\u{a}Wallet: \u{202e}"#))
    }

    func testRecursiveTypeAndZeroLengthArrays() throws {
        let tree = #"{"types":{"Node":[{"name":"next","type":"Node[]"}]},"primaryType":"Node","domain":{},"message":{"next":[{"next":[]}]}}"#
        let payload = try EIP712TypedData(json: Data(tree.utf8))
        XCTAssertEqual(payload.encodedType, "Node(Node[] next)")
        XCTAssertNil(payload.chainID)
        XCTAssertTrue(payload.message.contains("[]"))
    }

    func testSignedParityAndLeadingZeroSignatureBytes() throws {
        let signature = Data(repeating: 0, count: 31) + [3] + Data(repeating: 0, count: 31) + [4, 1]
        for input in [legacy, dynamic] {
            let request = try decode(input)
            let raw = try XCTUnwrap(request.signedTransaction(signature: signature))
            let tx = try TransactionFixture(encoded: raw)
            XCTAssertEqual(tx.signature, signature)
            XCTAssertEqual(tx.unsigned, request.transaction?.unsigned)
            XCTAssertEqual(tx.encoded, raw)
        }
    }
}

/// Only test fixtures need wire decoding; the signer accepts unsigned structured fields.
private struct TransactionFixture {
    let signature: Data?
    let unsigned: Data
    let encoded: Data

    init(encoded data: Data) throws {
        let dynamic = data.first == 2
        var fields = try RLP.decode(dynamic ? data.dropFirst() : data).items
        if dynamic && fields.count == 12 {
            signature = try Self.signature(EVMNumber.small(fields[9].quantity), fields[10], fields[11])
            fields.removeLast(3)
        } else if !dynamic, fields.count == 9, try !fields[7].quantity.isEmpty || !fields[8].quantity.isEmpty {
            let v = try EVMNumber.small(fields[6].quantity)
            guard v >= 37 else { throw WalletPayloadError.invalidTransaction }
            signature = try Self.signature((v - 35) % 2, fields[7], fields[8])
            fields[6] = .bytes(RLP.magnitude((v - 35) / 2))
            fields[7] = .bytes(Data())
            fields[8] = .bytes(Data())
        } else {
            signature = nil
        }
        let transaction = try EthereumTransaction(fields, dynamic: dynamic)
        unsigned = transaction.unsigned
        encoded = try signature.map { try transaction.signed(signature: $0) } ?? transaction.unsigned
    }

    private static func signature(_ parity: UInt64, _ r: RLP, _ s: RLP) throws -> Data {
        guard parity <= 1 else { throw WalletPayloadError.invalidTransaction }
        return try EVMNumber.word(r.quantity) + EVMNumber.word(s.quantity) + [UInt8(parity)]
    }
}

private extension RLP {
    static func decode(_ data: Data) throws -> RLP {
        guard data.count <= 131_072 else { throw WalletPayloadError.invalidTransaction }
        var i = data.startIndex
        let value = try read(data, cursor: &i, end: data.endIndex, depth: 0)
        guard i == data.endIndex else { throw WalletPayloadError.invalidTransaction }
        return value
    }

    private static func read(_ data: Data, cursor i: inout Int, end: Int, depth: Int) throws -> RLP {
        guard depth < 32, i < end else { throw WalletPayloadError.invalidTransaction }
        let tag = data[i]
        i += 1
        if tag < 128 { return .bytes(Data([tag])) }
        let list = tag >= 192
        var length = Int(tag) - (list ? 192 : 128)
        if length > 55 {
            let width = length - 55
            guard width <= 3, width <= end - i, data[i] != 0 else { throw WalletPayloadError.invalidTransaction }
            length = data[i..<(i + width)].reduce(0) { $0 * 256 + Int($1) }
            guard length > 55 else { throw WalletPayloadError.invalidTransaction }
            i += width
        }
        guard length <= end - i else { throw WalletPayloadError.invalidTransaction }
        let limit = i + length
        if !list {
            guard length != 1 || data[i] >= 128 else { throw WalletPayloadError.invalidTransaction }
            defer { i = limit }
            return .bytes(Data(data[i..<limit]))
        }
        var values = [RLP]()
        while i < limit { values.append(try read(data, cursor: &i, end: limit, depth: depth + 1)) }
        return .list(values)
    }
}
