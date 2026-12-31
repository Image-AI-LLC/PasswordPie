import Foundation
import SQLite3

/// Independent of the removable Activity log. A reservation is a charge, including after a crash.
/// There is no public operation for refunding it or marking an unsigned request as signed.
public struct WalletSigningLedger: Sendable {
    public struct Record: Sendable, Equatable {
        public let time: Date
        public let chainID: UInt64?
        public let summary: String
        public let digest: String
        public let status: String
    }

    public struct Signature: Sendable {
        public let bytes: Data
        public let transaction: Data?
    }

    public enum Problem: Error {
        case unavailable, authorizationChanged, wrongKey
    }

    /// Read the displayed spend and risks together. A review cannot authorize another request or wallet.
    public struct Review: Equatable, Sendable {
        public let signedToday: UInt64?
        public let decision: WalletPolicyDecision
        fileprivate let wallet: CryptoWallet
        fileprivate let digest: Data

        fileprivate init(wallet: CryptoWallet, request: DecodedSigningRequest, today: UInt64?, conflict: Bool) {
            signedToday = today
            decision = CryptoWalletPolicy.decide(wallet: wallet, request: request, today: today, conflict: conflict)
            self.wallet = wallet
            digest = request.digest
        }
    }

    struct Reservation {
        let ticket: String
    }

    public let url: URL
    public init(url: URL) { self.url = url }

    /// Only the owner's setup flow creates a database or enrolls an address. Neither reading nor signing
    /// creates one: losing the file or an enrollment must not silently give a signer another day's budget.
    public func enroll(address: String) throws {
        let account = try Self.account(address)
        try transaction(create: true) { db in
            try db.run("CREATE TABLE IF NOT EXISTS wallets (address TEXT PRIMARY KEY NOT NULL)")
            try db.run("""
                CREATE TABLE IF NOT EXISTS signatures (
                    ticket TEXT PRIMARY KEY NOT NULL, address TEXT NOT NULL, stamp INTEGER NOT NULL,
                    chain TEXT NOT NULL, nonce TEXT NOT NULL, intent TEXT NOT NULL, micros TEXT NOT NULL,
                    digest TEXT NOT NULL, summary TEXT NOT NULL, signed INTEGER NOT NULL DEFAULT 0
                )
                """)
            try db.run("CREATE INDEX IF NOT EXISTS daily ON signatures(address, stamp)")
            try db.run("CREATE INDEX IF NOT EXISTS replacements ON signatures(address, chain, nonce)")
            try db.run("INSERT OR IGNORE INTO wallets VALUES (?)", [account])
        }
    }

    private static func account(_ address: String) throws -> String {
        guard EthereumAddress.isValid(address) else { throw Problem.unavailable }
        return address.lowercased()
    }

    public static func reset(after now: Date) -> Date {
        Date(timeIntervalSince1970: (floor(now.timeIntervalSince1970 / 86400) + 1) * 86400)
    }

    public func signedToday(address: String, now: Date = Date()) throws -> UInt64 {
        let account = try Self.account(address)
        return try transaction(readOnly: true) { try $0.total(account, now) }
    }

    public func log(address: String, limit: Int = 50) throws -> [Record] {
        let account = try Self.account(address)
        return try transaction(readOnly: true) { db in
            try db.requireEnrollment(account)
            let rows = try db.run("""
                SELECT stamp, chain, summary, digest, signed FROM signatures
                WHERE address = ? ORDER BY stamp DESC, rowid DESC LIMIT ?
                """, [account, String(min(200, max(0, limit)))])
            return try rows.map { row in
                guard let time = Int64(row[0]), row[1].isEmpty || UInt64(row[1]) != nil,
                      ["0", "1"].contains(row[4]) else { throw Problem.unavailable }
                return Record(time: Date(timeIntervalSince1970: Double(time)), chainID: UInt64(row[1]),
                              summary: row[2], digest: row[3], status: row[4] == "1" ? "signed" : "reserved")
            }
        }
    }

    /// Fee bumps alone are not a new payment. Changing asset, destination, method, or either value is.
    private func intent(_ request: DecodedSigningRequest) -> String {
        var fields = [request.action.rawValue, request.contract ?? "", request.recipient ?? "", request.amount ?? "", request.nativeValueWei]
        if request.action == .contractCall || request.action == .unverifiedApprove, let tx = request.transaction {
            fields.append(Keccak256.hash(tx.calldata).ethereumHex)
        }
        return fields.joined(separator: ":")
    }

    private func review(_ db: Database, wallet: CryptoWallet, request: DecodedSigningRequest, now: Date) throws -> Review {
        let account = wallet.address.lowercased()
        let total = try db.total(account, now)
        var conflict = false
        if let chain = request.chainID, let nonce = request.nonce {
            conflict = try !db.run("""
                SELECT 1 FROM signatures WHERE address = ? AND chain = ? AND nonce = ? AND intent <> ? LIMIT 1
                """, [account, String(chain), nonce, intent(request)]).isEmpty
        }
        return Review(wallet: wallet, request: request, today: total, conflict: conflict)
    }

    public func review(wallet: CryptoWallet, request: DecodedSigningRequest, now: Date = Date()) -> Review {
        do { return try transaction(readOnly: true) { try review($0, wallet: wallet, request: request, now: now) } }
        catch { return Review(wallet: wallet, request: request, today: nil, conflict: false) }
    }

    public func evaluate(wallet: CryptoWallet, request: DecodedSigningRequest, now: Date = Date()) -> WalletPolicyDecision {
        review(wallet: wallet, request: request, now: now).decision
    }

    func reserve(wallet: CryptoWallet, request: DecodedSigningRequest, authorized: WalletAuthorization,
                 reviewed: Review, now: Date) throws -> Reservation {
        try transaction { db in
            // BEGIN IMMEDIATE covers the comparison AND insertion. A password is not a blanket
            // override for risks or spending that appeared after the owner saw the prompt.
            guard let current = try? review(db, wallet: wallet, request: request, now: now),
                  current == reviewed, current.decision != .paused,
                  authorized == .walletPassword || current.decision == .touchID else {
                throw Problem.authorizationChanged
            }
            let reservation = Reservation(ticket: UUID().uuidString)
            let amount = CryptoWalletPolicy.quote(request) ?? (request.action == .erc20Transfer && request.token != nil ? UInt64.max : 0)
            try db.run("""
                INSERT INTO signatures (ticket,address,stamp,chain,nonce,intent,micros,digest,summary)
                VALUES (?,?,?,?,?,?,?,?,?)
                """, [reservation.ticket, wallet.address.lowercased(), String(Int64(now.timeIntervalSince1970)),
                      request.chainID.map(String.init) ?? "", request.nonce ?? "", intent(request), String(amount),
                      "0x" + request.digest.ethereumHex, request.summary])
            return reservation
        }
    }

    func commit(_ reservation: Reservation) throws {
        try transaction { db in
            try db.run("UPDATE signatures SET signed=1 WHERE ticket=? AND signed=0", [reservation.ticket])
            guard sqlite3_changes(db.handle) == 1 else { throw Problem.unavailable }
        }
    }

    func release(_ reservation: Reservation) throws {
        try transaction { db in
            try db.run("DELETE FROM signatures WHERE ticket=? AND signed=0", [reservation.ticket])
            guard sqlite3_changes(db.handle) == 1 else { throw Problem.unavailable }
        }
    }

    /// No suspension between the final policy check and signing. The caller owns and wipes the input.
    public func sign(wallet: CryptoWallet, request: DecodedSigningRequest, authorized: WalletAuthorization,
                     reviewed: Review, privateKey: Data, now: Date = Date()) throws -> Signature {
        guard try Secp256k1.address(privateKey: privateKey) == wallet.address else { throw Problem.wrongKey }
        let reservation = try reserve(wallet: wallet, request: request, authorized: authorized, reviewed: reviewed, now: now)
        let bytes: Data
        do { bytes = try Secp256k1.sign(digest: request.digest, privateKey: privateKey) }
        catch {
            try release(reservation)
            throw error
        }
        // From here even a failed commit, serialization failure or broken socket keeps the charge.
        try commit(reservation)
        return Signature(bytes: bytes, transaction: try request.signedTransaction(signature: bytes))
    }

    /// Readers see one committed snapshot without taking the writer slot or waiting on the UI thread.
    /// BEGIN IMMEDIATE still serializes the final review and reservation across processes.
    private func transaction<T>(create: Bool = false, readOnly: Bool = false, _ work: (Database) throws -> T) throws -> T {
        var handle: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_NOFOLLOW | (create ? SQLITE_OPEN_CREATE : 0)
        defer { sqlite3_close(handle) }
        // On macOS /var is a symlink. Resolve the parent, never a substituted ledger file.
        guard url.isFileURL, let directory = realpath(url.deletingLastPathComponent().path, nil) else { throw Problem.unavailable }
        defer { free(directory) }
        let path = String(cString: directory) + "/" + url.lastPathComponent
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw Problem.unavailable
        }
        if create, chmod(path, 0o600) != 0 { throw Problem.unavailable }
        let db = Database(handle: handle)
        if readOnly {
            try db.run("BEGIN")
        } else {
            sqlite3_busy_timeout(handle, 2000)
            try db.run("PRAGMA synchronous=FULL")
            try db.run("PRAGMA fullfsync=ON")
            try db.run("BEGIN IMMEDIATE")
        }
        do {
            let value = try work(db)
            try db.run("COMMIT")
            return value
        } catch {
            _ = try? db.run("ROLLBACK")
            throw error
        }
    }

    private struct Database {
        let handle: OpaquePointer

        func requireEnrollment(_ address: String) throws {
            guard try !run("SELECT 1 FROM wallets WHERE address=?", [address]).isEmpty else { throw Problem.unavailable }
        }

        func total(_ account: String, _ now: Date) throws -> UInt64 {
            try requireEnrollment(account)
            let start = Int64(WalletSigningLedger.reset(after: now).timeIntervalSince1970) - 86400
            // Future rows indicate a clock rollback. Never use that to reopen yesterday's allowance.
            let rows = try run("SELECT micros, stamp FROM signatures WHERE address=? AND stamp >= ?", [account, String(start)])
            var total: UInt64 = 0
            for row in rows {
                guard let value = UInt64(row[0]), let stamp = Int64(row[1]), stamp < start + 86400 else { throw Problem.unavailable }
                total = value > UInt64.max - total ? .max : total + value
            }
            return total
        }

        @discardableResult
        func run(_ sql: String, _ bindings: [String] = []) throws -> [[String]] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Problem.unavailable }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (index, value) in bindings.enumerated() {
                guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) == SQLITE_OK else { throw Problem.unavailable }
            }
            var rows: [[String]] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE: return rows
                case SQLITE_ROW:
                    var row: [String] = []
                    for index in 0..<sqlite3_column_count(statement) {
                        guard let bytes = sqlite3_column_text(statement, index) else { throw Problem.unavailable }
                        row.append(String(cString: bytes))
                    }
                    rows.append(row)
                default: throw Problem.unavailable
                }
            }
        }
    }
}
