import Foundation

/// Public policy and identity only. The encrypted key is not a standard password, template field or attachment.
public struct CryptoWallet: Equatable, Sendable {
    public static let keystoreKey = "PasswordPie.Wallet.Keystore"
    public static let addressKey = "Wallet Address"
    public static let networkKey = "Wallet Network"
    public static let limitCurrency = "USD"
    public static let defaultDailyLimitMicros: UInt64 = 1_000_000_000
    private static let limitKey = "Wallet Daily Limit"
    private static let pausedKey = "Wallet Signing Paused"
    private static let quickKey = "Wallet Touch ID Quick Sign"

    public let address: String
    public var network: String
    public var dailyLimitMicros: UInt64
    public var paused: Bool
    public var quickSign: Bool

    public enum Problem: Error { case invalidEntry, invalidLimit }

    /// A broken or incomplete wallet must never fall through to normal password handling.
    public static func isWallet(_ entry: VaultEntry) -> Bool {
        entry.fields.contains { field in
            field.key.caseInsensitiveCompare(addressKey) == .orderedSame || field.key.lowercased().hasPrefix("passwordpie.wallet.")
        }
    }

    public init(address: String, network: String, dailyLimitMicros: UInt64 = CryptoWallet.defaultDailyLimitMicros, paused: Bool = false, quickSign: Bool = false) throws {
        guard EthereumAddress.isValid(address), !network.isEmpty else { throw Problem.invalidEntry }
        self.address = try EthereumAddress.checksummed(address)
        self.network = network
        self.dailyLimitMicros = dailyLimitMicros
        self.paused = paused
        self.quickSign = quickSign
    }

    public init(entry: VaultEntry) throws {
        func field(_ key: String) throws -> VaultField {
            let matches = entry.fields.filter { $0.key.caseInsensitiveCompare(key) == .orderedSame }
            guard matches.count == 1, let field = matches.first, field.key == key, !field.value.isEmpty else {
                throw Problem.invalidEntry
            }
            return field
        }
        guard try field(Self.keystoreKey).protected,
              let paused = try Bool(field(Self.pausedKey).value),
              let quick = try Bool(field(Self.quickKey).value) else { throw Problem.invalidEntry }
        try self.init(address: field(Self.addressKey).value, network: field(Self.networkKey).value,
                      dailyLimitMicros: Self.parseUSD(field(Self.limitKey).value), paused: paused, quickSign: quick)
    }

    public func write(into entry: inout VaultEntry, keystore: String) {
        entry.setValue(keystore, for: Self.keystoreKey, protected: true)
        entry.setValue(address, for: Self.addressKey)
        entry.setValue(network, for: Self.networkKey)
        entry.setValue(Self.usd(dailyLimitMicros), for: Self.limitKey)
        entry.setValue(String(paused), for: Self.pausedKey)
        entry.setValue(String(quickSign), for: Self.quickKey)
    }

    public static func parseUSD(_ text: String) throws -> UInt64 {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard parts.count <= 2, !parts.isEmpty, fraction.count <= 6,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let amount = UInt64(String(parts[0]) + fraction + String(repeating: "0", count: 6 - fraction.count)) else {
            throw Problem.invalidLimit
        }
        return amount
    }

    public static func usd(_ micros: UInt64) -> String { decimal(String(micros), places: 6) }

    public static func dollars(_ micros: UInt64) -> String {
        "$" + grouped(usd(micros))
    }

    public static func grouped(_ value: String) -> String {
        let parts = value.split(separator: ".")
        guard !parts.isEmpty else { return value }
        let whole = String(parts[0])
        var text = ""
        for (index, digit) in whole.enumerated() {
            if index > 0, (whole.count - index).isMultiple(of: 3) { text += "," }
            text.append(digit)
        }
        if parts.count == 2 { text += "." + parts[1] }
        return text
    }

    public static func decimal(_ raw: String, places: Int) -> String {
        let digits = String(repeating: "0", count: max(0, places + 1 - raw.count)) + raw
        var fraction = digits.suffix(places)
        while fraction.last == "0" { fraction.removeLast() }
        return String(digits.dropLast(places)) + (fraction.isEmpty ? "" : "." + fraction)
    }
}
