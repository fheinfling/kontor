import Foundation
import Testing

@testable import KontorCore

@Test func freshDatabaseCreatesCurrentSchema() throws {
    let path = NSTemporaryDirectory() + "kontor-schema-\(UUID().uuidString).db"
    defer {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }
    _ = try Ledger(path: path, cipher: TestFieldCipher())
    let db = try Database(path: path)
    #expect(try db.query("PRAGMA user_version").first?["user_version"]?.int64 == 6)
    let tables = try db.query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").compactMap { $0["name"]?.string }
    #expect(tables == [
        "account", "activity", "balance_snapshot", "connection", "holding_set", "holding_snapshot",
        "sync_cursor", "sync_run", "transaction",
    ])
    #expect(try db.query("SELECT name FROM sqlite_master WHERE type = 'trigger'").isEmpty)
    for table in ["account", "transaction", "activity"] {
        #expect(try db.query("PRAGMA table_info('\(table)')").contains { $0["name"]?.string == "external_id_sealed" })
    }
    for table in ["balance_snapshot", "holding_snapshot"] {
        #expect(try db.query("PRAGMA table_info('\(table)')").contains { $0["name"]?.string == "run_id" })
    }
    let indexes = try db.query("SELECT name FROM sqlite_master WHERE type = 'index' AND sql IS NOT NULL ORDER BY name")
        .compactMap { $0["name"]?.string }
    #expect(indexes == [
        "activity_account_at", "balance_snapshot_account_at", "balance_snapshot_account_run",
        "holding_snapshot_account_at", "holding_snapshot_account_run", "transaction_account_booked",
    ])
    #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
}

@Test(arguments: [1, 2, 3, 4, 7])
func unsupportedSchemaIsRefusedAndDataKept(version: Int) throws {
    let path = NSTemporaryDirectory() + "kontor-schema-\(UUID().uuidString).db"
    defer {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }
    do {
        let db = try Database(path: path)
        try db.execute("CREATE TABLE retained (value TEXT); INSERT INTO retained VALUES ('keep me')")
        try db.execute("PRAGMA user_version = \(version)")
    }
    do {
        _ = try Ledger(path: path, cipher: TestFieldCipher())
        Issue.record("schema v\(version) was opened")
    } catch let error as UnsupportedSchemaError {
        // Never tell someone to delete a database that only needs a newer kontor.
        #expect(error.description.contains("delete") == (version < 6))
    }
    #expect(!FileManager.default.fileExists(atPath: path + ".v\(version)-backup"))
    let db = try Database(path: path)
    #expect(try db.query("PRAGMA user_version").first?["user_version"]?.int64 == Int64(version))
    #expect(try db.query("SELECT value FROM retained").first?["value"]?.string == "keep me")
    #expect(try db.query("SELECT name FROM sqlite_master WHERE name = 'account'").isEmpty)
}

/// Turns a file into what the previous version wrote.
private func makeV5(_ path: String) async throws {
    let ledger = try Ledger(path: path, cipher: TestFieldCipher())
    try await ledger.upsertConnection(id: "test", kind: .test)
    try await ledger.upsertAccounts(connectionID: "test", [
        AccountRecord(externalID: "d", provider: "testbank", kind: .depot, name: "Depot", currency: "EUR", isPortfolio: true)
    ])
    let run = try await ledger.startSyncRun(connectionID: "test")
    try await ledger.recordHoldings(connectionID: "test", runID: run, at: Date(), [v5Holding])
    try await ledger.upsertTransactions(connectionID: "test", [
        TransactionRecord(accountExternalID: "d", externalID: "t", bookedAt: Date(), amount: 5, currency: "EUR")
    ])
    let db = try Database(path: path)
    try db.execute("ALTER TABLE holding_snapshot DROP COLUMN purchase_price; PRAGMA user_version = 5")
}

private let v5Holding = HoldingRecord(accountExternalID: "d", at: Date(timeIntervalSince1970: 1_700_000_000), isin: "I", name: "Fund",
                                      quantity: 2, price: 3, value: 6, currency: "EUR")

private func remove(_ path: String) {
    for suffix in ["", "-wal", "-shm", ".v5-backup", ".v5-backup-wal", ".v5-backup-shm"] {
        try? FileManager.default.removeItem(atPath: path + suffix)
    }
}

@Test func previousSchemaIsBackedUpAndUpgradedWithItsData() async throws {
    let path = NSTemporaryDirectory() + "kontor-schema-\(UUID().uuidString).db"
    defer { remove(path) }
    try await makeV5(path)
    let ledger = try Ledger(path: path, cipher: TestFieldCipher())
    let account = try #require(try await ledger.accounts().first)
    #expect(try await ledger.latestHoldings(accountID: account.id) == [v5Holding])
    #expect(try await ledger.transactions(accountID: account.id).map(\.amount) == [5])

    var priced = v5Holding
    priced.purchasePrice = Decimal(string: "2.5")
    let run = try await ledger.startSyncRun(connectionID: "test")
    try await ledger.recordHoldings(connectionID: "test", runID: run, at: Date(), [priced])
    #expect(try await ledger.latestHoldings(accountID: account.id) == [priced])

    let backup = path + ".v5-backup"
    #expect(try FileManager.default.attributesOfItem(atPath: backup)[.posixPermissions] as? Int == 0o600)
    let copy = try Database(path: backup)
    #expect(try copy.query("PRAGMA user_version").first?["user_version"]?.int64 == 5)
    #expect(try copy.query("PRAGMA integrity_check").first?["integrity_check"]?.string == "ok")
    #expect(try copy.query("SELECT * FROM holding_snapshot").count == 1)
    #expect(try copy.query("SELECT * FROM \"transaction\"").count == 1)
    let folder = URL(fileURLWithPath: path).deletingLastPathComponent().path, name = URL(fileURLWithPath: path).lastPathComponent
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasPrefix(name + ".partial") }.isEmpty)
}

@Test func withoutABackupNothingIsUpgraded() async throws {
    let path = NSTemporaryDirectory() + "kontor-schema-\(UUID().uuidString).db"
    defer { remove(path) }
    try await makeV5(path)
    // A folder in the backup's place: it cannot be stored.
    try FileManager.default.createDirectory(atPath: path + ".v5-backup", withIntermediateDirectories: false)
    #expect(throws: DatabaseError.self) { try Ledger(path: path, cipher: TestFieldCipher()) }
    let db = try Database(path: path)
    #expect(try db.query("PRAGMA user_version").first?["user_version"]?.int64 == 5)
    #expect(try db.query("PRAGMA table_info('holding_snapshot')").contains { $0["name"]?.string == "purchase_price" } == false)
}

@Test func twoProcessesOpeningAnOldFileUpgradeItOnce() async throws {
    let path = NSTemporaryDirectory() + "kontor-schema-\(UUID().uuidString).db"
    defer { remove(path) }
    try await makeV5(path)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 1...4 { group.addTask { _ = try Ledger(path: path, cipher: TestFieldCipher()) } }
        try await group.waitForAll()
    }
    #expect(try Database(path: path + ".v5-backup").query("PRAGMA user_version").first?["user_version"]?.int64 == 5)
}

@Test func currentSchemaOpensWhileAnotherConnectionWrites() throws {
    let path = NSTemporaryDirectory() + "kontor-schema-\(UUID().uuidString).db"
    defer {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }
    _ = try Ledger(path: path, cipher: TestFieldCipher())
    let writer = try Database(path: path)
    try writer.transaction {
        try writer.run("INSERT INTO connection (id, kind) VALUES ('test', 'test')")
        _ = try Ledger(path: path, cipher: TestFieldCipher())
    }
}
