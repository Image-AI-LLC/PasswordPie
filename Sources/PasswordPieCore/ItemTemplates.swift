import Foundation

// The form each kind of item is edited and shown with. docs/UX.md, "A form for each kind of item".
//
// KeePass has no item kinds: a card is an entry with fields named like a card's. A template lists the rows of a kind,
// the name each row saves a new value under, and the names other apps and imports use for it. Reading an entry binds
// each row to the field that holds it; writing puts back only the rows that changed, under the name they were read from.

// MARK: Card numbers

/// A card network, told from the number's first digits.
public enum CardNetwork: String, CaseIterable, Sendable {
    case visa, mastercard, amex, discover, jcb, diners, unionPay, maestro

    public var name: String {
        switch self {
        case .visa: return "Visa"
        case .mastercard: return "Mastercard"
        case .amex: return "American Express"
        case .discover: return "Discover"
        case .jcb: return "JCB"
        case .diners: return "Diners Club"
        case .unionPay: return "UnionPay"
        case .maestro: return "Maestro"
        }
    }

    /// The lengths a full number of this network has.
    var lengths: Set<Int> {
        switch self {
        case .visa: return [13, 16, 19]
        case .mastercard: return [16]
        case .amex: return [15]
        case .discover, .jcb: return [16, 17, 18, 19]
        case .diners: return [14, 16, 19]
        case .unionPay: return [16, 17, 18, 19]
        case .maestro: return [12, 13, 14, 15, 16, 17, 18, 19]
        }
    }

    /// Where the spaces go, as group sizes. The last group takes what is left.
    var groups: [Int] {
        switch self {
        case .amex: return [4, 6, 5]
        default: return [4, 4, 4, 4, 3]
        }
    }

    /// Nil until the digits so far name a network.
    public static func detect(_ number: String) -> CardNetwork? {
        let digits = CardNumber.digits(number)
        guard let first = digits.first else { return nil }
        func prefix(_ count: Int) -> Int? { digits.count >= count ? Int(digits.prefix(count)) : nil }
        if first == "4" { return .visa }
        if let two = prefix(2) {
            if two == 34 || two == 37 { return .amex }
            if (51...55).contains(two) { return .mastercard }
            if two == 36 || two == 38 || two == 39 { return .diners }
            if two == 62 { return .unionPay }
            if two == 65 { return .discover }
            if two == 50 || (56...58).contains(two) { return .maestro }
        }
        if let three = prefix(3) {
            if (300...305).contains(three) || three == 309 { return .diners }
            if (644...649).contains(three) { return .discover }
        }
        if let four = prefix(4) {
            if (2221...2720).contains(four) { return .mastercard }
            if four == 6011 { return .discover }
            if (3528...3589).contains(four) { return .jcb }
            if [6304, 6759, 6761, 6762, 6763].contains(four) { return .maestro }
        }
        return nil
    }
}

public enum CardNumber {
    public static func digits(_ text: String) -> String {
        String(text.filter(\.isASCIIDigit))
    }

    /// In groups of four, or as the network writes it (Amex 4-6-5, a 14-digit Diners Club 4-6-4).
    public static func formatted(_ text: String) -> String {
        let digits = Array(Self.digits(text))
        guard !digits.isEmpty else { return "" }
        let network = CardNetwork.detect(String(digits))
        var groups = network?.groups ?? [4, 4, 4, 4, 3]
        if network == .diners, digits.count == 14 { groups = [4, 6, 4] }
        var parts: [String] = []
        var index = 0
        for (position, size) in groups.enumerated() where index < digits.count {
            let end = position == groups.count - 1 ? digits.count : min(index + size, digits.count)
            parts.append(String(digits[index..<end]))
            index = end
        }
        if index < digits.count { parts.append(String(digits[index...])) }
        return parts.joined(separator: " ")
    }

    public static func passesLuhn(_ text: String) -> Bool {
        let digits = Self.digits(text).compactMap(\.wholeNumberValue)
        guard digits.count >= 2 else { return false }
        var sum = 0
        for (offset, digit) in digits.reversed().enumerated() {
            if offset % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }

    /// A number of a full length that fails the checksum. Shorter numbers are still being typed and are not judged.
    public static func looksMistyped(_ text: String) -> Bool {
        let digits = Self.digits(text)
        let complete = CardNetwork.detect(digits).map { digits.count >= ($0.lengths.min() ?? 16) && $0.lengths.contains(digits.count) }
            ?? (digits.count >= 16)
        return complete && !passesLuhn(digits)
    }

    public static func lastFour(_ text: String) -> String {
        String(digits(text).suffix(4))
    }

    /// 12 to 19 digits with nothing but spaces and dashes between them: a number Proton Pass kept in the username.
    static func isPlausible(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.allSatisfy({ $0.isASCIIDigit || $0 == " " || $0 == "-" }) else { return false }
        return (12...19).contains(digits(trimmed).count)
    }
}

// MARK: Expiry dates

public enum CardExpiry {
    /// What the Expires row shows while it is typed in: up to four digits, with the slash after the month.
    public static func typed(_ text: String) -> String {
        let digits = String(CardNumber.digits(text).prefix(4))
        guard digits.count > 2 else { return digits }
        return String(digits.prefix(2)) + "/" + String(digits.dropFirst(2))
    }

    /// MM/YY from the forms apps save: `08/29`, `8/29`, `08/2029`, `2029-08` (Proton Pass), `0829`. Anything else is
    /// shown as it is.
    public static func display(_ stored: String) -> String {
        guard let (month, year) = parse(stored) else { return stored }
        return String(format: "%02d/%02d", month, year % 100)
    }

    /// From a month and a year kept apart (Bitwarden): `8` and `2029` are `08/29`.
    public static func display(month: String, year: String) -> String {
        let month = month.trimmingCharacters(in: .whitespaces), year = year.trimmingCharacters(in: .whitespaces)
        if month.isEmpty, year.isEmpty { return "" }
        guard let m = Int(month), (1...12).contains(m), let y = Int(year) else { return [month, year].filter { !$0.isEmpty }.joined(separator: "/") }
        return String(format: "%02d/%02d", m, y % 100)
    }

    /// The month without a leading zero and the four-digit year, as Bitwarden keeps them. Nil when it is not a date.
    public static func split(_ text: String) -> (month: String, year: String)? {
        guard let (month, year) = parse(text) else { return nil }
        return (String(month), String(year < 100 ? 2000 + year : year))
    }

    private static func parse(_ text: String) -> (Int, Int)? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let parts = text.split(whereSeparator: { $0 == "/" || $0 == "-" || $0 == "." || $0 == " " }).map(String.init)
        var month: Int?, year: Int?
        if parts.count == 2, parts.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }) {
            if parts[0].count == 4 {
                (year, month) = (Int(parts[0]), Int(parts[1]))
            } else if parts[0].count <= 2, parts[1].count == 2 || parts[1].count == 4 {
                (month, year) = (Int(parts[0]), Int(parts[1]))
            }
        } else if parts.count == 1, text.count == 4, text.allSatisfy(\.isASCIIDigit) {
            (month, year) = (Int(text.prefix(2)), Int(text.suffix(2)))
        } else if parts.count == 1, text.count == 6, text.allSatisfy(\.isASCIIDigit) {
            // 1Password's month-year field: 202206.
            if text.hasPrefix("19") || text.hasPrefix("20") {
                (year, month) = (Int(text.prefix(4)), Int(text.suffix(2)))
            } else {
                (month, year) = (Int(text.prefix(2)), Int(text.suffix(4)))
            }
        }
        guard let month, let year, (1...12).contains(month) else { return nil }
        return (month, year)
    }
}

// MARK: Templates

public enum StandardField: Sendable, Hashable {
    case username, password, url
}

/// What a row holds: a custom field (saved under `key` when the entry has none of `aliases`), or a standard one.
public enum TemplateSource: Sendable, Equatable {
    case custom(key: String, aliases: [String])
    case standard(StandardField)
}

public enum TemplateFieldKind: Sendable, Equatable {
    case text, secret, cardNumber, expiry, multiline, email, phone, date
}

public struct TemplateField: Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    public let source: TemplateSource
    public let kind: TemplateFieldKind
    /// Shown only when the entry holds a value for it: what an import made, and the username, password and website
    /// of an item whose form has no row for them.
    public let fillOnly: Bool
    /// The rows this one stands in for when it is filled and they are empty: a whole name for First and Last name.
    public let covers: [String]
    /// The heading of the group it starts, such as Address.
    public let section: String?

    init(_ id: String, _ label: String, _ source: TemplateSource, kind: TemplateFieldKind = .text, fillOnly: Bool = false,
         covers: [String] = [], section: String? = nil) {
        self.id = id
        self.label = label
        self.source = source
        self.kind = kind
        self.fillOnly = fillOnly
        self.covers = covers
        self.section = section
    }

    public var secret: Bool { kind == .secret }
}

/// Rows that sit side by side in the form and in the details.
public struct TemplateLine: Sendable, Equatable {
    public let ids: [String]
    public let weights: [Double]

    public init(_ ids: [String], weights: [Double]) {
        self.ids = ids
        self.weights = weights
    }

    public init(_ ids: String...) {
        self.init(ids, weights: ids.map { _ in 1 })
    }
}

/// A line of the form as shown: the rows it has, their widths, and the heading it starts (ADDRESS).
public struct TemplateFormLine: Equatable, Sendable {
    public var rows: [TemplateRow]
    public var weights: [Double]
    public var section: String?
}

public struct ItemTemplate: Sendable {
    public let category: ItemCategory
    public let fields: [TemplateField]

    /// Login keeps its own form, which has no rows here. A Document opens as a Secure Note.
    public static func of(_ category: ItemCategory) -> ItemTemplate {
        switch category {
        case .creditCard: return ItemTemplate(category: category, fields: card + extras)
        case .identity: return ItemTemplate(category: category, fields: identity + extras)
        case .password: return ItemTemplate(category: category, fields: [passwordRow] + extras.filter { $0.source != .standard(.password) })
        case .secureNote, .document: return ItemTemplate(category: category, fields: extras)
        case .cryptoWallet:
            // Only the public identity is a template. Policy changes and key material use the wallet editor.
            return ItemTemplate(category: category, fields: [
                TemplateField("wallet.address", "Address", custom(CryptoWallet.addressKey)),
                TemplateField("wallet.network", "Network", custom(CryptoWallet.networkKey))
            ])
        case .login: return ItemTemplate(category: category, fields: [])
        }
    }

    /// The kinds New Item offers, in the order of its picker.
    public static let creatable: [ItemCategory] = [.login, .creditCard, .identity, .secureNote, .password, .cryptoWallet]

    /// How the form lays its rows out: the rows of a line sit side by side, in proportion to `weights`. A row no line
    /// names gets a line of its own at the end. DESIGN.md, "Item editor".
    public var lines: [TemplateLine] {
        switch category {
        case .creditCard:
            return [TemplateLine("card.number"), TemplateLine("card.expires", "card.cvv", "card.pin"), TemplateLine("card.holder"),
                    TemplateLine("card.brand")]
        case .identity:
            return [
                TemplateLine("identity.name"), TemplateLine("identity.first", "identity.last"),
                TemplateLine("identity.birthday", "identity.phone"), TemplateLine("identity.email"), TemplateLine("identity.company"),
                TemplateLine("identity.username"), TemplateLine("identity.ssn"), TemplateLine("identity.passport"),
                TemplateLine("identity.license"), TemplateLine("identity.address"), TemplateLine("identity.street"),
                TemplateLine(["identity.city", "identity.state", "identity.postal"], weights: [1.4, 0.6, 1]), TemplateLine("identity.country"),
            ]
        case .password:
            return [TemplateLine("password.password")]
        case .login, .secureNote, .document, .cryptoWallet:
            return []
        }
    }

    private static func custom(_ key: String, _ aliases: String...) -> TemplateSource {
        .custom(key: key, aliases: [key.lowercased()] + aliases)
    }

    static let card: [TemplateField] = [
        TemplateField("card.holder", "Cardholder", custom("Cardholder name", "cardholder", "card holder", "name on card", "card_cardholdername")),
        TemplateField("card.number", "Card number", custom("Card number", "cardnumber", "credit card number", "ccnum", "cc number", "card_number", "number"), kind: .cardNumber),
        TemplateField("card.expires", "Expires", custom("Expires", "expiry", "expiry date", "expiration", "expiration date", "exp", "valid thru", "card_expirationdate"), kind: .expiry),
        TemplateField("card.cvv", "CVV", custom("CVV", "cvc", "cvv2", "security code", "verification number", "card_code", "card_cvv"), kind: .secret),
        TemplateField("card.pin", "PIN", custom("PIN", "card_pin"), kind: .secret),
        TemplateField("card.brand", "Brand", custom("Brand", "card_brand", "card type", "type"), fillOnly: true),
    ]

    static let identity: [TemplateField] = [
        TemplateField("identity.name", "Name", custom("Name", "identity_name", "full name"), fillOnly: true, covers: ["identity.first", "identity.last"]),
        TemplateField("identity.first", "First name", custom("First name", "firstname", "given name", "identity_firstname")),
        TemplateField("identity.last", "Last name", custom("Last name", "lastname", "surname", "family name", "identity_lastname")),
        TemplateField("identity.email", "Email", custom("Email", "e-mail", "email address", "identity_email"), kind: .email),
        TemplateField("identity.phone", "Phone", custom("Phone", "phone number", "telephone", "mobile", "identity_phone"), kind: .phone),
        TemplateField("identity.company", "Company", custom("Company", "organization", "organisation", "identity_company")),
        TemplateField("identity.birthday", "Birthday", custom("Birthday", "date of birth", "birth date", "dob"), kind: .date),
        TemplateField("identity.username", "Username", custom("identity_username"), fillOnly: true),
        TemplateField("identity.ssn", "Social Security number", custom("identity_ssn", "ssn", "social security number"), kind: .secret, fillOnly: true),
        TemplateField("identity.passport", "Passport number", custom("identity_passportNumber", "passport number"), kind: .secret, fillOnly: true),
        TemplateField("identity.license", "License number", custom("identity_licenseNumber", "license number", "driver's license"), kind: .secret, fillOnly: true),
        TemplateField(
            "identity.address", "Address", custom("Address", "identity_address"), kind: .multiline, fillOnly: true,
            covers: ["identity.street", "identity.city", "identity.state", "identity.postal", "identity.country"], section: "Address"
        ),
        TemplateField("identity.street", "Street", custom("Street", "street address", "address 1", "address1", "identity_address1"), section: "Address"),
        TemplateField("identity.city", "City", custom("City", "town", "identity_city")),
        TemplateField("identity.state", "State", custom("State", "province", "state/province", "region", "identity_state")),
        TemplateField("identity.postal", "ZIP", custom("Postal code", "zip", "zip code", "postcode", "identity_postalcode")),
        TemplateField("identity.country", "Country", custom("Country", "identity_country")),
    ]

    static let passwordRow = TemplateField("password.password", "Password", .standard(.password), kind: .secret)

    /// The standard fields of an item whose form has no row for them, so they stay visible and editable.
    static let extras: [TemplateField] = [
        TemplateField("extra.username", "Username", .standard(.username), fillOnly: true),
        TemplateField("extra.password", "Password", .standard(.password), kind: .secret, fillOnly: true),
        TemplateField("extra.url", "Website", .standard(.url), fillOnly: true),
    ]
}

// MARK: Reading and writing an entry

/// Where a row's value is kept in the entry.
public enum TemplateSlot: Sendable, Equatable {
    case standard(StandardField)
    case custom(String)
    /// A month and a year kept apart, shown as one Expires row.
    case expirySplit(month: String, year: String)
}

public struct TemplateRow: Sendable, Identifiable, Equatable {
    public let field: TemplateField
    public let slot: TemplateSlot
    /// As shown: an expiry as MM/YY.
    public var value: String
    /// What the entry held when it was read. Only a row whose value differs is written.
    public let original: String

    public var id: String { field.id }
}

public struct TemplateForm: Sendable, Equatable {
    public let category: ItemCategory
    public private(set) var rows: [TemplateRow]

    public static func read(_ entry: VaultEntry, as category: ItemCategory) -> TemplateForm {
        var rows: [TemplateRow] = []
        var usedStandard: Set<StandardField> = []
        var usedKeys: Set<String> = []
        // The exact name first; then a name after a section, as 1Password exports write them: "Credit Card Fields_cardholder
        // name", "Additional Details_PIN", "address_street".
        func field(matching aliases: [String]) -> VaultField? {
            let open = entry.fields.filter { !$0.value.isEmpty && !usedKeys.contains($0.key) }
            for alias in aliases {
                if let found = open.first(where: { $0.key.lowercased() == alias }) { return found }
            }
            for alias in aliases {
                if let found = open.first(where: { $0.key.lowercased().hasSuffix("_" + alias) }) { return found }
            }
            return nil
        }
        for spec in ItemTemplate.of(category).fields {
            switch spec.source {
            case .standard(let standard):
                guard !usedStandard.contains(standard) else { continue }
                let value = Self.value(of: standard, in: entry)
                if spec.fillOnly, value.isEmpty { continue }
                usedStandard.insert(standard)
                rows.append(TemplateRow(field: spec, slot: .standard(standard), value: value, original: value))
            case .custom(let key, let aliases):
                if let found = field(matching: aliases) {
                    usedKeys.insert(found.key)
                    let shown = spec.kind == .expiry ? CardExpiry.display(found.value) : found.value
                    rows.append(TemplateRow(field: spec, slot: .custom(found.key), value: shown, original: shown))
                } else if spec.kind == .expiry, let month = field(matching: ["card_expmonth"]), let year = field(matching: ["card_expyear"]) {
                    usedKeys.formUnion([month.key, year.key])
                    let shown = CardExpiry.display(month: month.value, year: year.value)
                    rows.append(TemplateRow(field: spec, slot: .expirySplit(month: month.key, year: year.key), value: shown, original: shown))
                } else if spec.id == "card.number", CardNumber.isPlausible(entry.username) {
                    usedStandard.insert(.username)
                    rows.append(TemplateRow(field: spec, slot: .standard(.username), value: entry.username, original: entry.username))
                } else if spec.id == "card.cvv", entry.password.count <= 4, entry.password.count >= 3, entry.password.allSatisfy(\.isASCIIDigit) {
                    usedStandard.insert(.password)
                    rows.append(TemplateRow(field: spec, slot: .standard(.password), value: entry.password, original: entry.password))
                } else {
                    rows.append(TemplateRow(field: spec, slot: .custom(key), value: "", original: ""))
                }
            }
        }
        return TemplateForm(category: category, rows: rows)
    }

    private static func value(of field: StandardField, in entry: VaultEntry) -> String {
        switch field {
        case .username: return entry.username
        case .password: return entry.password
        case .url: return entry.url
        }
    }

    /// The rows the form shows: a fill-only row that was read empty is left out, and so is a row a filled combined row
    /// stands in for.
    /// A value of only spaces, commas and line breaks (an import's empty address) counts as empty.
    public var visibleRows: [TemplateRow] {
        let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        let filled = { (row: TemplateRow) in !row.original.trimmingCharacters(in: blank).isEmpty }
        let covered = Set(rows.filter(filled).flatMap(\.field.covers))
        let present = Set(rows.filter(filled).map(\.field.id))
        return rows.filter { row in
            if row.field.fillOnly, !filled(row) { return false }
            return !covered.contains(row.field.id) || present.contains(row.field.id)
        }
    }

    /// The visible rows in the template's lines; a row no line names, such as a website kept from a login, comes last
    /// on a line of its own. A line starts a section (ADDRESS) when its first row's section differs from the last one shown.
    public var lines: [TemplateFormLine] {
        let visible = visibleRows
        var placed: Set<String> = []
        var lines: [TemplateFormLine] = []
        var lastSection: String?
        func add(_ rows: [TemplateRow], weights: [Double]) {
            var section: String?
            if let wanted = rows.first?.field.section, wanted != lastSection {
                section = wanted
                lastSection = wanted
            }
            lines.append(TemplateFormLine(rows: rows, weights: weights, section: section))
        }
        for line in ItemTemplate.of(category).lines {
            let members = line.ids.indices.compactMap { index in
                visible.first { $0.field.id == line.ids[index] }.map { ($0, line.weights[index]) }
            }
            guard !members.isEmpty else { continue }
            members.forEach { placed.insert($0.0.field.id) }
            add(members.map(\.0), weights: members.map(\.1))
        }
        for row in visible where !placed.contains(row.field.id) {
            add([row], weights: [1])
        }
        return lines
    }

    public func value(_ id: String) -> String {
        rows.first { $0.field.id == id }?.value ?? ""
    }

    public mutating func set(_ id: String, to value: String) {
        guard let index = rows.firstIndex(where: { $0.field.id == id }) else { return }
        rows[index].value = value
    }

    /// Every custom field the form reads or may write. The editor's Other fields leave these to the form.
    public var boundKeys: Set<String> {
        var keys: Set<String> = []
        for row in rows {
            switch row.slot {
            case .custom(let key): keys.insert(key)
            case .expirySplit(let month, let year): keys.formUnion([month, year])
            case .standard: break
            }
        }
        return keys
    }

    /// Puts back the rows that changed. A cleared custom field is removed; a card number is saved as digits.
    public func write(into entry: inout VaultEntry) {
        for row in rows where row.value != row.original {
            var value = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if row.field.kind == .cardNumber { value = CardNumber.digits(value).isEmpty ? value : CardNumber.digits(value) }
            switch row.slot {
            case .standard(.username): entry.username = value
            case .standard(.password): entry.password = value
            case .standard(.url): entry.url = value
            case .custom(let key):
                if value.isEmpty {
                    // The row shows the first field of its name; another of the same name is not the row's to remove.
                    if let index = entry.fields.firstIndex(where: { $0.key == key }) { entry.fields.remove(at: index) }
                } else {
                    entry.setValue(value, for: key, protected: row.field.secret ? true : nil)
                }
            case .expirySplit(let monthKey, let yearKey):
                if value.isEmpty {
                    entry.fields.removeAll { $0.key == monthKey || $0.key == yearKey }
                } else if let (month, year) = CardExpiry.split(value) {
                    entry.setValue(month, for: monthKey)
                    entry.setValue(year, for: yearKey)
                } else {
                    // Not a date: kept whole, in the month's field, so nothing typed is lost.
                    entry.setValue(value, for: monthKey)
                    entry.fields.removeAll { $0.key == yearKey }
                }
            }
        }
    }

    /// A title for a new item saved without one: "Visa •••• 1111", or an identity's name.
    public var suggestedTitle: String? {
        switch category {
        case .creditCard:
            let number = value("card.number")
            let last = CardNumber.lastFour(number)
            guard last.count == 4 else { return category.singularName }
            return "\(CardNetwork.detect(number)?.name ?? "Card") •••• \(last)"
        case .identity:
            let name = [value("identity.first"), value("identity.last")]
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            if !name.isEmpty { return name }
            let whole = value("identity.name").trimmingCharacters(in: .whitespaces)
            return whole.isEmpty ? category.singularName : whole
        default:
            return nil
        }
    }
}

/// What the picture of a card at the top of its details shows.
public struct CardFace: Sendable, Equatable {
    public let network: CardNetwork?
    public let lastFour: String
    public let holder: String
    public let expires: String

    public init(_ form: TemplateForm) {
        let number = form.value("card.number")
        network = CardNetwork.detect(number)
        lastFour = CardNumber.lastFour(number)
        holder = form.value("card.holder")
        expires = form.value("card.expires")
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
