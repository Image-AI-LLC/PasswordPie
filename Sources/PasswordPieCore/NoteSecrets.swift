import Foundation

/// Secrets inside a secure note: a Wi-Fi password in the middle of the text. docs/UX.md, "A form for each kind of item".
///
/// The note keeps `{S:Secret 1}` where a secret stands, KeePass's placeholder for a field of the entry, and the value is a
/// protected field of that name. KeePassXC and Strongbox show the placeholder in the note and the value as a hidden field,
/// so nothing is lost or shown in the clear in another app.
public enum NoteSecrets {
    /// A secret in the note's text. `key` is the field it came from; nil for one marked since the note was read.
    public struct Span: Equatable, Sendable {
        /// In UTF-16 units of the text, as `NSString` and `NSTextView` count.
        public var range: NSRange
        public var key: String?

        public init(range: NSRange, key: String? = nil) {
            self.range = range
            self.key = key
        }
    }

    /// The names of new secrets' fields: Secret 1, Secret 2, …
    public static let keyPrefix = "Secret "

    private static let placeholder = try! NSRegularExpression(pattern: "\\{S:([^{}\\n]+)\\}")

    /// The placeholders in the note that name a field of the entry, in order.
    private static func placeholders(in entry: VaultEntry) -> [(range: NSRange, key: String)] {
        let notes = entry.notes as NSString
        guard notes.range(of: "{S:").location != NSNotFound else { return [] }
        // A field that is empty has nothing to hide: its placeholder stays as text.
        let keys = Set(entry.fields.filter { !$0.value.isEmpty }.map(\.key))
        return placeholder.matches(in: entry.notes, range: NSRange(location: 0, length: notes.length)).compactMap { match in
            let key = notes.substring(with: match.range(at: 1))
            return keys.contains(key) && !isStandard(key) ? (match.range, key) : nil
        }
    }

    private static func isStandard(_ key: String) -> Bool {
        ["Title", "UserName", "Password", "URL", "Notes"].contains(key)
    }

    /// The fields the note's secrets are kept in. The editor and the details do not list them again as other fields.
    public static func keys(in entry: VaultEntry) -> Set<String> {
        Set(placeholders(in: entry).map(\.key))
    }

    /// The note as written, each secret in its place, and where the secrets are.
    public static func read(_ entry: VaultEntry) -> (text: String, spans: [Span]) {
        let found = placeholders(in: entry)
        guard !found.isEmpty else { return (entry.notes, []) }
        let notes = entry.notes as NSString
        let text = NSMutableString()
        var spans: [Span] = []
        var cursor = 0
        for (range, key) in found {
            text.append(notes.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            let value = entry.value(for: key)
            spans.append(Span(range: NSRange(location: text.length, length: (value as NSString).length), key: key))
            text.append(value)
            cursor = range.location + range.length
        }
        text.append(notes.substring(from: cursor))
        return (text as String, spans)
    }

    /// Writes the note: each secret becomes a placeholder and a protected field. A secret keeps the field it came from;
    /// a new one takes the first free Secret N. Fields of secrets no longer in the note are removed.
    public static func write(text: String, spans: [Span], into entry: inout VaultEntry) {
        let before = keys(in: entry)
        let source = text as NSString
        let ordered = spans
            .filter { $0.range.length > 0 && $0.range.location + $0.range.length <= source.length }
            .sorted { $0.range.location < $1.range.location }
        var taken = Set(entry.fields.map(\.key)).subtracting(before)
        var kept: [String: String] = [:]
        var named: [(Span, String)] = []
        for span in ordered {
            let value = source.substring(with: span.range)
            // A key used twice ({S:Code} in two places) stays one field while both places hold the same secret.
            if let key = span.key, before.contains(key), kept[key] == nil || kept[key] == value {
                kept[key] = value
                named.append((span, key))
            } else {
                named.append((span, ""))
            }
        }
        taken.formUnion(kept.keys)
        var number = 1
        for index in named.indices where named[index].1.isEmpty {
            while taken.contains(keyPrefix + String(number)) { number += 1 }
            named[index].1 = keyPrefix + String(number)
            taken.insert(named[index].1)
        }
        let notes = NSMutableString()
        var cursor = 0
        for (span, key) in named where span.range.location >= cursor {
            notes.append(source.substring(with: NSRange(location: cursor, length: span.range.location - cursor)))
            notes.append("{S:\(key)}")
            entry.setValue(source.substring(with: span.range), for: key, protected: true)
            cursor = span.range.location + span.range.length
        }
        notes.append(source.substring(from: cursor))
        let now = Set(named.map(\.1))
        entry.fields.removeAll { before.contains($0.key) && !now.contains($0.key) }
        entry.notes = notes as String
    }

    /// The note with each secret written as dots, for a place that shows the note without a way to reveal it.
    public static func masked(_ entry: VaultEntry) -> String {
        let (text, spans) = read(entry)
        let result = NSMutableString(string: text)
        for span in spans.reversed() {
            result.replaceCharacters(in: span.range, with: String(repeating: "•", count: 6))
        }
        return result as String
    }

    /// What a secret is called in the details: the words before it on its line ("password" in "password ••••"), or
    /// "secret" when the line has none or too many to be a label.
    /// Only the words after the secret before it on the line count: a label is never another secret.
    public static func label(of span: Span, in text: String, among spans: [Span] = []) -> String {
        let source = text as NSString
        var lineStart = source.lineRange(for: NSRange(location: span.range.location, length: 0)).location
        for other in spans where NSMaxRange(other.range) <= span.range.location {
            lineStart = max(lineStart, NSMaxRange(other.range))
        }
        let before = source.substring(with: NSRange(location: lineStart, length: span.range.location - lineStart))
        let words = before.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":-–—="))).split(separator: " ")
        guard (1...2).contains(words.count) else { return "secret" }
        return words.joined(separator: " ").lowercased()
    }
}
