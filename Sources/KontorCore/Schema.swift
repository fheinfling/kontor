import Foundation

/// A schema change edits this create script, bumps the version, and says in `upgrade` how to get there from the version
/// before. Files older than that are refused.
/// Also bump it when stored external IDs are derived differently (v5: MT940 booking year), or a re-sync
/// would insert every changed row a second time beside the old one.
enum Schema {
    private static let version: Int64 = 6
    private static let create = """
        CREATE TABLE connection (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'active',
            last_sync TEXT,
            needs_user_action TEXT
        );
        CREATE TABLE account (
            id INTEGER PRIMARY KEY,
            connection_id TEXT NOT NULL REFERENCES connection(id),
            external_id TEXT NOT NULL,
            external_id_sealed TEXT NOT NULL,
            provider TEXT NOT NULL,
            kind TEXT NOT NULL,
            name TEXT NOT NULL,
            iban_masked TEXT,
            currency TEXT NOT NULL,
            is_portfolio INTEGER NOT NULL DEFAULT 0,
            parent_id INTEGER REFERENCES account(id),
            hidden INTEGER NOT NULL DEFAULT 0,
            UNIQUE (connection_id, external_id)
        );
        CREATE TABLE balance_snapshot (
            id INTEGER PRIMARY KEY,
            account_id INTEGER NOT NULL REFERENCES account(id),
            at TEXT NOT NULL,
            amount TEXT NOT NULL,
            currency TEXT NOT NULL,
            run_id INTEGER NOT NULL REFERENCES sync_run(id)
        );
        CREATE INDEX balance_snapshot_account_at ON balance_snapshot(account_id, at);
        CREATE TABLE holding_snapshot (
            id INTEGER PRIMARY KEY,
            account_id INTEGER NOT NULL REFERENCES account(id),
            at TEXT NOT NULL,
            isin TEXT,
            name TEXT NOT NULL,
            quantity TEXT NOT NULL,
            price TEXT,
            value TEXT,
            purchase_price TEXT,
            currency TEXT NOT NULL,
            run_id INTEGER NOT NULL REFERENCES sync_run(id)
        );
        CREATE INDEX holding_snapshot_account_at ON holding_snapshot(account_id, at);
        CREATE TABLE "transaction" (
            id INTEGER PRIMARY KEY,
            account_id INTEGER NOT NULL REFERENCES account(id),
            external_id TEXT NOT NULL,
            external_id_sealed TEXT NOT NULL,
            booked_at TEXT NOT NULL,
            value_at TEXT,
            amount TEXT NOT NULL,
            currency TEXT NOT NULL,
            counterparty TEXT,
            purpose TEXT,
            category TEXT,
            booked INTEGER NOT NULL DEFAULT 1,
            raw_json TEXT,
            UNIQUE (account_id, external_id)
        );
        CREATE INDEX transaction_account_booked ON "transaction"(account_id, booked_at);
        CREATE TABLE activity (
            id INTEGER PRIMARY KEY,
            account_id INTEGER NOT NULL REFERENCES account(id),
            external_id TEXT NOT NULL,
            external_id_sealed TEXT NOT NULL,
            at TEXT NOT NULL,
            type TEXT NOT NULL,
            isin TEXT,
            quantity TEXT,
            price TEXT,
            fee TEXT,
            tax TEXT,
            amount TEXT NOT NULL,
            currency TEXT NOT NULL,
            raw_json TEXT,
            UNIQUE (account_id, external_id)
        );
        CREATE INDEX activity_account_at ON activity(account_id, at);
        CREATE TABLE sync_run (
            id INTEGER PRIMARY KEY,
            connection_id TEXT NOT NULL REFERENCES connection(id),
            started TEXT NOT NULL,
            finished TEXT,
            ok INTEGER,
            accounts INTEGER NOT NULL DEFAULT 0,
            rows INTEGER NOT NULL DEFAULT 0,
            error TEXT
        );
        CREATE UNIQUE INDEX balance_snapshot_account_run ON balance_snapshot(account_id, run_id);
        CREATE INDEX holding_snapshot_account_run ON holding_snapshot(account_id, run_id);
        CREATE TABLE holding_set (
            id INTEGER PRIMARY KEY,
            account_id INTEGER NOT NULL REFERENCES account(id),
            run_id INTEGER NOT NULL REFERENCES sync_run(id),
            at TEXT NOT NULL,
            UNIQUE (account_id, run_id)
        );
        CREATE TABLE sync_cursor (
            connection_id TEXT NOT NULL REFERENCES connection(id),
            stream TEXT NOT NULL,
            value TEXT NOT NULL,
            PRIMARY KEY (connection_id, stream)
        );
        """

    /// v5 → v6: the purchase price of a holding, unknown for those already stored.
    private static let upgrade = "ALTER TABLE holding_snapshot ADD COLUMN purchase_price TEXT"

    static func open(path: String) throws -> Database {
        let db = try Database(path: path)
        guard try checkedVersion(db, path: path) != version else { return db }
        try db.transaction {
            // Recheck under the write lock: another opener may have created or upgraded the schema meanwhile.
            let current = try checkedVersion(db, path: path)
            guard current != version else { return }
            if current == 0 {
                try db.execute(create)
            } else {
                try backUp(path, version: current)
                try db.execute(upgrade)
            }
            try db.execute("PRAGMA user_version = \(version)")
        }
        return db
    }

    /// A complete copy beside the database, taken while the caller holds the write lock. Its fields stay encrypted, so it
    /// needs the same key. kontor never deletes it.
    private static func backUp(_ path: String, version: Int64) throws {
        // In a private folder, so the copy is never readable by others, not even while it is written.
        let folder = "\(path).partial-\(UUID().uuidString)", partial = folder + "/copy.db"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: folder) }
        // A second connection: VACUUM cannot run inside the caller's transaction.
        try Database(path: path).run("VACUUM INTO ?", [.text(partial)])
        // Replaces a copy left by an upgrade that failed later on.
        guard chmod(partial, 0o600) == 0, rename(partial, "\(path).v\(version)-backup") == 0 else {
            throw DatabaseError(code: 14, message: "cannot store the backup")
        }
    }

    private static func checkedVersion(_ db: Database, path: String) throws -> Int64 {
        let current = try db.query("PRAGMA user_version").first?["user_version"]?.int64 ?? 0
        guard current == 0 || current == version || current == version - 1 else {
            throw UnsupportedSchemaError(version: current, isNewer: current > version, path: path)
        }
        return current
    }
}

public struct UnsupportedSchemaError: Error, CustomStringConvertible, Sendable {
    public let version: Int64
    public let isNewer: Bool
    public let path: String
    public var description: String {
        isNewer ? "the database (schema v\(version)) was written by a newer kontor; update this one"
            : "database schema v\(version) is from a pre-release build; delete \(path) and sync again"
    }
}
