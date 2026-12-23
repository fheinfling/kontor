import Foundation
import FinTSKit
import KontorCore

/// One bank sign-in as the secret store keeps it. The URL is stored with it, so a later PIN goes to the same server.
public struct StoredLogin: Codable, Equatable, Sendable {
    public let url: URL
    public let access: FinTSAccess
}

public enum FinTSBanksError: Error, CustomStringConvertible {
    case unreadableLogins, noProductID

    public var description: String {
        switch self {
        case .unreadableLogins: "the stored bank sign-ins are unreadable (Keychain item \(FinTSBanks.loginsKey))"
        case .noProductID:
            "no FinTS product ID in the Keychain (service com.franzheinfling.kontor, account \(FinTSBanks.productIDKey)); "
                + "add it with: security add-generic-password -s com.franzheinfling.kontor -a \(FinTSBanks.productIDKey) -w"
        }
    }
}

/// Signing in at a bank and reading its accounts, independent of how the user is asked. The caller supplies the
/// connection, the questions and the messages through `DialogEnvironment`. The PIN is never stored.
public struct FinTSBanks: Sendable {
    /// JSON object of `StoredLogin` by bank code. Holds no PIN.
    static let loginsKey = "fints.logins.v1"
    static let productIDKey = "fints.product-id"
    private let secrets: any SecretStore

    public init(secrets: any SecretStore) { self.secrets = secrets }

    public func productID() throws -> String {
        guard let id = try secrets.getString(Self.productIDKey) else { throw FinTSBanksError.noProductID }
        return id
    }

    public func logins() throws -> [String: StoredLogin] {
        guard let data = try secrets.get(Self.loginsKey) else { return [:] }
        // Refuse rather than overwrite: the item may hold other banks' sign-ins.
        guard let logins = try? JSONDecoder().decode([String: StoredLogin].self, from: data)
        else { throw FinTSBanksError.unreadableLogins }
        return logins
    }

    /// The first sign-in; stores what later dialogs need. `credentials` as in `FinTSLogin.run`.
    public func signIn(
        bankCode: String, url: URL, method: Int?,
        credentials: @Sendable (BankParameters.TANMethod) async throws -> (user: FinTSUser, pin: FinTSPIN)?,
        environment: DialogEnvironment
    ) async throws {
        // Read before contact: a broken item must not surface after the PIN was spent.
        _ = try logins()
        let access = try await FinTSLogin.run(bankCode: bankCode, product: product(), securityFunction: method,
                                              credentials: credentials, environment: environment)
        // Read again: another sign-in may have finished during the approval.
        var logins = try logins()
        logins[bankCode] = StoredLogin(url: url, access: access)
        try secrets.set(Self.loginsKey, try JSONEncoder().encode(logins))
    }

    /// Reads all accounts into the ledger in one dialog. Throws if the sign-in fails; after that every outcome is in
    /// the result, as `SyncEngine` records it. Nothing is retried.
    public func sync(
        _ login: StoredLogin, into ledger: Ledger, now: Date,
        pin: @Sendable (BankParameters.TANMethod) async throws -> FinTSPIN?, environment: DialogEnvironment
    ) async throws -> SyncResult {
        let dialog = try await FinTSLogin.open(login.access, product: product(), pin: pin, environment: environment)
        let id = await ledger.opaqueConnectionID(kind: .fints, name: login.access.bankCode)
        let result = await SyncEngine(ledger: ledger).sync(FinTSConnector(connectionID: id, dialog: dialog, now: now))
        await dialog.end()
        return result
    }

    private func product() throws -> FinTSProduct {
        try FinTSProduct(id: productID(), version: FinTSProduct.kontorVersion)
    }
}
