import Foundation
import KontorApple
import KontorCore
import Testing
@testable import KontorCLI

/// Records every access. In-process CLI tests pass it instead of the Keychain, so no test (and no mutant) can read the
/// real Keychain or send a real product ID.
final class RecordingSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data]
    private(set) var reads: [String] = []
    init(_ values: [String: Data] = [:]) { self.values = values }
    func get(_ key: String) throws -> Data? { lock.withLock { reads.append(key); return values[key] } }
    func set(_ key: String, _ value: Data) throws { lock.withLock { values[key] = value } }
    func remove(_ key: String) throws { lock.withLock { _ = values.removeValue(forKey: key) } }
    func getOrCreate(_ key: String, create: () throws -> Data) throws -> Data {
        try lock.withLock {
            reads.append(key)
            if let value = values[key] { return value }
            let value = try create(); values[key] = value; return value
        }
    }
}

@Suite struct SecretStoreIsolationTests {
    private let endpoint = "https://fints.testbank.example/"

    @Test func unconfinedProbeRefusesBeforeTheSecretStoreIsRead() async {
        let store = RecordingSecretStore(["fints.product-id": Data("SNTLPRODUCT".utf8)])
        do {
            try await KontorCommandLine.fintsProbe(["12345678", endpoint], secrets: store, environment: [:],
                                                   status: .unconfined(reason: "test"))
            Issue.record("Expected refusal")
        } catch let error as CLIError {
            guard case .usage(let text) = error else { Issue.record("Expected usage error"); return }
            #expect(text.hasPrefix("refusing to connect: "))
        } catch { Issue.record("Wrong error type; contents withheld") }
        #expect(store.reads.isEmpty)
    }

    @Test func confinedProbeReadsTheInjectedStoreNotTheKeychain() async {
        let store = RecordingSecretStore()
        do {
            try await KontorCommandLine.fintsProbe(["12345678", endpoint], secrets: store, environment: [:],
                                                   status: .confined(group: "kontor"))
            Issue.record("Expected the missing product ID error")
        } catch let error as CLIError {
            guard case .failed(let text) = error else { Issue.record("Expected failed error"); return }
            #expect(text.hasPrefix("no FinTS product ID in the Keychain"))
        } catch { Issue.record("Wrong error type; contents withheld") }
        #expect(store.reads == ["fints.product-id"])
    }

    @Test func syncHonoursTheInjectedRequireEgressVariable() async {
        guard case .unconfined = EgressConfinement.status() else { return }
        struct NoLedger: Error {}
        struct Fake: Connector {
            let connectionID = "fake"; let kind = ConnectionKind(rawValue: "fake")
            func accounts() async throws -> [AccountRecord] { [] }
            func balances() async throws -> [BalanceRecord] { [] }
            func transactions(since: Date?) async throws -> [TransactionRecord] { [] }
        }
        do {
            _ = try await KontorCommandLine.execute("sync", [], connectors: { [Fake()] }, openLedger: { throw NoLedger() },
                                                    secrets: RecordingSecretStore(),
                                                    environment: ["KONTOR_REQUIRE_EGRESS": "1"])
            Issue.record("Expected refusal")
        } catch let error as CLIError {
            guard case .usage(let text) = error else { Issue.record("Expected usage error"); return }
            #expect(text.hasPrefix("refusing to connect: "))
        } catch { Issue.record("sync reached the ledger or failed otherwise; contents withheld") }
    }
}
