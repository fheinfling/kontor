import Foundation
import KontorCore
import Testing

@testable import KontorApple
@testable import KontorCLI

/// The same fixture cipher as KontorCoreTests. Deliberately insecure; never use outside tests.
struct TestFieldCipher: FieldCipher {
    enum Failure: Error { case context }

    func seal(_ plaintext: Data, context: String) throws -> Data {
        Data((Data(context.utf8) + Data([0]) + plaintext).map { $0 ^ 0xa5 })
    }

    func open(_ sealed: Data, context: String) throws -> Data {
        let decoded = Data(sealed.map { $0 ^ 0xa5 })
        let prefix = Data(context.utf8) + Data([0])
        guard decoded.starts(with: prefix) else { throw Failure.context }
        return Data(decoded.dropFirst(prefix.count))
    }

    func blindIndex(_ value: String, context: String) -> String {
        // A reversible stand-in for a keyed MAC; production uses HMAC-SHA256.
        (Data(context.utf8) + Data([0]) + Data(value.utf8)).map { String(format: "%02x", $0 ^ 0x5a) }.joined()
    }
}

private struct FakeConnector: Connector {
    let connectionID = "fake"
    let kind = ConnectionKind(rawValue: "test")
    let at = Date(timeIntervalSince1970: 1_700_000_000)

    func accounts() async throws -> [AccountRecord] {
        [AccountRecord(externalID: "giro", provider: "testbank", kind: .current, name: "Giro", currency: "EUR")]
    }
    func balances() async throws -> [BalanceRecord] {
        [BalanceRecord(accountExternalID: "giro", at: at, amount: Decimal(1234), currency: "EUR")]
    }
    func transactions(since: Date?) async throws -> [TransactionRecord] { [] }
}

@Test func syncStoresAccountsOfAnInjectedConnector() async throws {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("kontor-\(UUID().uuidString)/kontor.db").path
    defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }

    let status = await KontorCommandLine.run(
        arguments: ["sync"], connectors: { [FakeConnector()] },
        openLedger: { try Ledger(path: path, cipher: TestFieldCipher()) },
        secrets: RecordingSecretStore(), allowedHosts: { AllowedHosts(text: "fints.testbank.example") }
    )

    #expect(status == 0)
    let ledger = try Ledger(path: path, cipher: TestFieldCipher())
    let accounts = try await ledger.accounts()
    #expect(accounts.map(\.connectionID) == ["fake"])
    #expect(accounts.map(\.name) == ["Giro"])
    #expect(accounts.first?.balance == Decimal(1234))
    #expect(try await ledger.recentSyncRuns().map(\.ok) == [true])
}

@Test func syncRefusesConnectorsSharingAConnectionID() async throws {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("kontor-\(UUID().uuidString)/kontor.db").path
    defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }

    let status = await KontorCommandLine.run(
        arguments: ["sync"], connectors: { [FakeConnector(), FakeConnector()] },
        openLedger: { try Ledger(path: path, cipher: TestFieldCipher()) },
        secrets: RecordingSecretStore(), allowedHosts: { AllowedHosts(text: "fints.testbank.example") }
    )

    #expect(status == 1)
    let ledger = try Ledger(path: path, cipher: TestFieldCipher())
    #expect(try await ledger.accounts().isEmpty)
    #expect(try await ledger.recentSyncRuns().isEmpty)
}
