import Foundation
import FinTSKit
import KontorCore
import KontorFinTS

extension KontorCommandLine {
    static func fintsSync(_ arguments: [String], secrets: any SecretStore, allowedHosts: () -> AllowedHosts,
                          openLedger: () throws -> Ledger, console: Console) async throws -> Int32 {
        guard arguments.count <= 1 else { throw CLIError.usage("expected fints sync [BLZ]") }
        let logins = try storedLogins(secrets)
        guard let bankCode = arguments.first ?? (logins.count == 1 ? logins.keys.first : nil) else {
            throw CLIError.usage(logins.isEmpty ? "no bank sign-in stored; run `kontor fints login` first"
                                                : "several banks are stored; name one: fints sync BLZ")
        }
        guard let login = logins[bankCode] else {
            throw CLIError.usage("no sign-in stored for this bank code; run `kontor fints login` first")
        }
        let transport = try HTTPSTransport(url: login.url, allowedHosts: allowedHosts())
        defer { transport.session.finishTasksAndInvalidate() }
        return try await sync(login, secrets: secrets, ledger: try openLedger(), console: console, now: Date(),
                              send: transport.post, sleep: { try await Task.sleep(for: $0) })
    }

    static func sync(_ login: StoredLogin, secrets: any SecretStore, ledger: Ledger, console: Console, now: Date,
                     send: @escaping AnonymousDialog.Send,
                     sleep: @escaping @Sendable (Duration) async throws -> Void) async throws -> Int32 {
        let product = try FinTSProduct(id: try fintsProductID(secrets), version: fintsProductVersion)
        let dialog = try await FinTSLogin.open(
            login.access, product: product,
            pin: { method in
                console.show("Reading accounts at \(printable(login.url.host ?? "")) with \"\(printable(method.name))\". "
                    + "kontor only reads. The PIN is used now and not stored.")
                guard let pin = console.ask("PIN or password (not shown): ", true), !pin.isEmpty else { return nil }
                return try FinTSPIN(pin)
            },
            environment: environment(
                console, approval: "Approve in your banking app now. kontor only signs in and reads balances and "
                    + "transactions; the bank may ask more than once. Never approve a payment.",
                send: send, sleep: sleep)
        )
        let id = await ledger.opaqueConnectionID(kind: .fints, name: login.access.bankCode)
        let result = await SyncEngine(ledger: ledger).sync(FinTSConnector(connectionID: id, dialog: dialog, now: now))
        await dialog.end()
        guard result.ok else {
            throw CLIError.failed("the sync stopped: \(result.message ?? "unknown error"). Nothing was retried.")
        }
        console.show("Done: \(result.accounts) accounts, \(result.rows) balances and transactions stored.")
        return 0
    }
}
