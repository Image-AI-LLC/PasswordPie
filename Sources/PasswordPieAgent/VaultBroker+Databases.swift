import Foundation

// The approval window when a request's secrets are in more than one database (docs/ONE_COPY.md, section 5): each row says
// its database, as Preferences names it. With one database nothing changes.

public extension AgentVault {
    /// The file's name, for a vault that has no list of databases to name it by.
    func agentDatabaseName(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

extension VaultBroker {
    /// `rows` with each one's database named (`databases` holds each row's database path), when they come from more than
    /// one database; as they are otherwise.
    func naming(_ rows: [AgentApprovalRow], _ databases: [String]) -> [AgentApprovalRow] {
        guard Set(databases).count > 1, rows.count == databases.count else { return rows }
        return zip(rows, databases).map { row, path in
            var row = row
            row.database = vault.agentDatabaseName(path)
            return row
        }
    }
}
