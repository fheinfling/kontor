import Foundation
import FinTSKit
import KontorCore

/// One bank sign-in as the Keychain keeps it. The URL is stored with it, so a later PIN goes to the same server.
struct StoredLogin: Codable, Equatable {
    let url: URL
    let access: FinTSAccess
}

extension KontorCommandLine {
    /// JSON object of `StoredLogin` by bank code. Holds no PIN.
    static let fintsLoginsKey = "fints.logins.v1"

    static func storedLogins(_ secrets: any SecretStore) throws -> [String: StoredLogin] {
        guard let data = try secrets.get(fintsLoginsKey) else { return [:] }
        // Refuse rather than overwrite: the item may hold other banks' sign-ins.
        guard let logins = try? JSONDecoder().decode([String: StoredLogin].self, from: data) else {
            throw CLIError.failed("the stored bank sign-ins are unreadable (Keychain item \(fintsLoginsKey))")
        }
        return logins
    }

    static func fintsLogin(_ arguments: [String], secrets: any SecretStore, allowedHosts: () -> AllowedHosts,
                           console: Console) async throws {
        let usage = CLIError.usage("expected fints login BLZ URL [--method NUMBER]")
        var method: Int?
        if arguments.count == 4, arguments[2] == "--method", let number = Int(arguments[3]) { method = number }
        else if arguments.count != 2 { throw usage }
        let (bankCode, url) = try bankArguments(arguments)
        let transport = try HTTPSTransport(url: url, allowedHosts: allowedHosts())
        defer { transport.session.finishTasksAndInvalidate() }
        try await login(bankCode: bankCode, url: url, method: method, secrets: secrets, console: console,
                        send: transport.post, sleep: { try await Task.sleep(for: $0) })
    }

    static func login(bankCode: String, url: URL, method: Int?, secrets: any SecretStore, console: Console,
                      send: @escaping AnonymousDialog.Send,
                      sleep: @escaping @Sendable (Duration) async throws -> Void) async throws {
        // Read before contact: a broken item must not surface after the PIN was spent.
        _ = try storedLogins(secrets)
        let product = try FinTSProduct(id: try fintsProductID(secrets), version: fintsProductVersion)
        let environment = environment(
            console, approval: "Approve the sign-in in your banking app now. Approve nothing but a sign-in.",
            send: send, sleep: sleep)
        let access = try await FinTSLogin.run(
            bankCode: bankCode, product: product, securityFunction: method,
            credentials: { method in
                console.show("Signing in at \(printable(url.host ?? "")) with \"\(printable(method.name))\". "
                    + "kontor only reads accounts. The PIN is used now and not stored.")
                guard let userID = console.ask("Login name: ", false), !userID.isEmpty,
                      let pin = console.ask("PIN or password (not shown): ", true), !pin.isEmpty else { return nil }
                // Without a separate customer ID the user ID stands in for it (Formals C.3.1.2, p.51).
                return (try FinTSUser(bankCode: bankCode, userID: userID, customerID: userID), try FinTSPIN(pin))
            },
            environment: environment
        )
        // Read again: another sign-in may have finished during the approval.
        var logins = try storedLogins(secrets)
        logins[bankCode] = StoredLogin(url: url, access: access)
        try secrets.set(fintsLoginsKey, try JSONEncoder().encode(logins))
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
