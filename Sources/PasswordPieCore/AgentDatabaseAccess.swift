import Foundation

#if PP_DIRECT
/// "Agents may use this database": the database's own switch, kept in its custom data (key `PasswordPie.AgentAccess`),
/// under the master key and moving with the file, so it is the same on every Mac that uses the file and writing the
/// app's preferences cannot turn it on. Off without a record, and off with one this version cannot read, which is then
/// left as it is. See docs/ONE_COPY.md, "The switch".
public struct AgentDatabaseAccess: Equatable, Sendable {
    public static let customDataKey = AgentAccessRecord.customDataKey

    private var record: AgentAccessRecord?
    /// The key is there at all, readable or not.
    public let hasRecord: Bool

    /// What `customData` says.
    public init(customData: [String: String]) {
        let text = customData[Self.customDataKey]
        hasRecord = text != nil
        record = AgentAccessRecord(text: text)
    }

    /// Agents may use the database.
    public var enabled: Bool { record?.enabled ?? false }

    /// A record is there that this version cannot read: it counts as off, and `set` leaves it alone.
    public var unreadable: Bool { hasRecord && record == nil }

    /// Turns it on or off at `now`, later than what was said before also when the clock says otherwise: this is the newer
    /// decision. Does nothing to a record this version cannot read.
    public mutating func set(_ on: Bool, at now: Date = Date()) {
        guard !unreadable else { return }
        let seconds = max(now.timeIntervalSince1970.rounded(), (record?.at ?? 0) + 1)
        record = AgentAccessRecord(enabled: on, at: seconds)
    }

    /// Writes the record into `customData`. A record this version cannot read, or none, leaves `customData` as it is.
    public func write(into customData: inout [String: String]) {
        guard let text = record?.text else { return }
        customData[Self.customDataKey] = text
    }
}
#endif
