import Foundation
import FinTSKit
import KontorApple
import KontorCore
import KontorFinTS

extension KontorCommandLine {
    static func fintsLogin(_ arguments: [String], secrets: any SecretStore, allowedHosts: () -> AllowedHosts,
                           console: Console) async throws {
        let usage = CLIError.usage("expected fints login BLZ URL [--method NUMBER]")
        var method: Int?
        if arguments.count == 4, arguments[2] == "--method", let number = Int(arguments[3]) { method = number }
        else if arguments.count != 2 { throw usage }
        let (bankCode, url) = try bankArguments(arguments)
        let transport = try HTTPSTransport(url: url, allowedHosts: allowedHosts())
        defer { transport.close() }
        try await login(bankCode: bankCode, url: url, method: method, secrets: secrets, console: console,
                        send: transport.post, sleep: { try await Task.sleep(for: $0) })
    }

    static func login(bankCode: String, url: URL, method: Int?, secrets: any SecretStore, console: Console,
                      send: @escaping AnonymousDialog.Send,
                      sleep: @escaping @Sendable (Duration) async throws -> Void) async throws {
        try await FinTSBanks(secrets: secrets).signIn(
            bankCode: bankCode, url: url, method: method,
            credentials: { method in
                console.show("Signing in at \(printable(url.host ?? "")) with \"\(printable(method.name))\". "
                    + "kontor only reads accounts. The PIN is used now and not stored.")
                guard let userID = console.ask("Login name: ", false), !userID.isEmpty,
                      let pin = console.ask("PIN or password (not shown): ", true), !pin.isEmpty else { return nil }
                // Without a separate customer ID the user ID stands in for it (Formals C.3.1.2, p.51).
                return (try FinTSUser(bankCode: bankCode, userID: userID, customerID: userID), try FinTSPIN(pin))
            },
            environment: environment(
                console, approval: "Approve the sign-in in your banking app now. Approve nothing but a sign-in.",
                send: send, sleep: sleep)
        )
        console.show("Signed in. The login name and the bank's system ID are in the Keychain; the PIN is not.")
    }

    /// The terminal side of a dialog. `approval` tells the user what they may approve.
    static func environment(_ console: Console, approval: String, send: @escaping AnonymousDialog.Send,
                            sleep: @escaping @Sendable (Duration) async throws -> Void) -> DialogEnvironment {
        DialogEnvironment(
            send: send, sleep: sleep,
            confirm: { console.ask("Press Return once you have approved, or type n to cancel: ", false)?.isEmpty == true },
            readTAN: { console.ask("TAN (not shown): ", true).flatMap { try? FinTSTAN($0) } },
            event: { show($0, approval: approval, on: console) }, now: { Date() }, timeZone: .current
        )
    }

    private static func show(_ event: DialogEvent, approval: String, on console: Console) {
        func bank(_ challenge: String?) -> String { challenge.map { "\nMessage from the bank: \(printable($0))" } ?? "" }
        switch event {
        case .approvalRequested(let challenge, _, _):
            console.show(approval + bank(challenge))
        case .tanRequested(let challenge): console.show("The bank asks for a TAN." + bank(challenge))
        case .approved: console.show("Approved.")
        case .stillPending, .noApprovalNeeded: break
        }
    }
}
