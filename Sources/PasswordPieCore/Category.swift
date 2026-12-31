import Foundation

/// Item categories PasswordPie can derive from a KeePass entry.
public enum ItemCategory: Int, CaseIterable, Sendable, Comparable {
    case login
    case secureNote
    case creditCard
    case identity
    case password
    case document
    case cryptoWallet

    public static func < (lhs: ItemCategory, rhs: ItemCategory) -> Bool { lhs.rawValue < rhs.rawValue }

    public var singularName: String {
        switch self {
        case .login: return "Login"
        case .secureNote: return "Secure Note"
        case .creditCard: return "Credit Card"
        case .identity: return "Identity"
        case .password: return "Password"
        case .document: return "Document"
        case .cryptoWallet: return "Crypto Wallet"
        }
    }

    public var pluralName: String {
        switch self {
        case .login: return "Logins"
        case .secureNote: return "Secure Notes"
        case .creditCard: return "Credit Cards"
        case .identity: return "Identities"
        case .password: return "Passwords"
        case .document: return "Documents"
        case .cryptoWallet: return "Crypto Wallets"
        }
    }

    /// From its case name, such as `creditCard`. For launch arguments that open the editor on a kind.
    public static func named(_ name: String) -> ItemCategory? {
        allCases.first { "\($0)".caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Header of the group in search results.
    public var searchGroupTitle: String {
        switch self {
        case .login: return "Open Login"
        case .creditCard: return "Fill Credit Card"
        case .identity: return "Fill Identity"
        case .password: return "Show Password"
        default: return pluralName
        }
    }

    /// Sort key for category groups.
    var order: Int {
        switch self {
        case .login: return 10000
        case .secureNote: return 20000
        case .creditCard: return 30000
        case .identity: return 40000
        case .password: return 50000
        case .document: return 60000
        case .cryptoWallet: return 70000
        }
    }
}

// The field names that sort an item, lowercased. A strong name decides before a login's website or username does; a weak
// one only for an item with neither and no password, because logins often carry an Email or an Expires field.
// The names come from the forms (ItemTemplates.swift) and from the apps PasswordPie imports. docs/UX.md, "How an item is sorted".
private let decisiveCardKeys: Set<String> = [
    "card number", "cardnumber", "credit card number", "ccnum", "cc number", "cardholder name"
]
private let strongCardKeys: Set<String> = [
    "cardholder", "card holder", "name on card", "cvv", "cvc", "cvv2"
]
private let weakCardKeys: Set<String> = [
    "expires", "expiry", "expiry date", "expiration date", "valid thru", "pin", "security code"
]
private let decisiveIdentityKeys: Set<String> = ["first name", "firstname", "last name", "lastname"]
private let strongIdentityKeys: Set<String> = [
    "given name", "surname", "family name", "full name",
    "street", "street address", "address 1", "address1", "postal code", "zip code", "postcode"
]
private let weakIdentityKeys: Set<String> = [
    "email", "e-mail", "email address", "phone", "phone number", "telephone", "company", "organization", "birthday",
    "date of birth", "city", "state", "province", "country", "address"
]

/// A name in `names`, alone or after a section as 1Password exports write it ("Credit Card Fields_cardholder name").
private func holdsAny(_ keys: Set<String>, of names: Set<String>) -> Bool {
    keys.contains { key in
        if names.contains(key) { return true }
        guard let underscore = key.lastIndex(of: "_") else { return false }
        return names.contains(String(key[key.index(after: underscore)...]))
    }
}

extension VaultEntry {
    /// KeePass has no item types, so the category comes from which fields are filled in.
    public var category: ItemCategory {
        if CryptoWallet.isWallet(self) { return .cryptoWallet }
        let keys = Set(fields.filter { !$0.value.isEmpty }.map { $0.key.lowercased() })
        if keys.contains(where: { $0.hasPrefix("card_") }) || holdsAny(keys, of: decisiveCardKeys) { return .creditCard }
        if keys.contains(where: { $0.hasPrefix("identity_") }) || holdsAny(keys, of: decisiveIdentityKeys) { return .identity }
        // A shop's login may keep a ZIP code or a CVV; its website still makes it a login.
        if !url.isEmpty { return .login }
        if holdsAny(keys, of: strongCardKeys) { return .creditCard }
        if holdsAny(keys, of: strongIdentityKeys) { return .identity }
        if !username.isEmpty { return .login }
        if !password.isEmpty { return .password }
        if holdsAny(keys, of: weakCardKeys) { return .creditCard }
        if holdsAny(keys, of: weakIdentityKeys) { return .identity }
        return .secureNote
    }
}
