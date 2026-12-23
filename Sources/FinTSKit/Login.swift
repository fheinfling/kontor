// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// What a completed first sign-in leaves for later dialogs: who signs in, with which TAN method, and the customer
/// system ID the bank issued. Never the PIN. The caller stores it with its other secrets.
public struct FinTSAccess: Sendable, Equatable, Codable, CustomStringConvertible, CustomDebugStringConvertible,
                           CustomReflectable {
    public let bankCode: String, userID: String, customerID: String
    public let securityFunction: Int
    public let systemID: String
    public var description: String { "FinTSAccess(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The first sign-in at a bank, independent of how the user is asked: an anonymous dialog reads the current bank
/// parameters, then one synchronisation dialog proves the credentials and obtains the system ID
/// (Formals C.5, p.63; C.8, pp.74–77). Nothing is retried, so one call spends at most one PIN attempt.
public enum FinTSLogin {
    /// `credentials` is asked only once the bank has answered and a TAN method is settled, so the PIN is not
    /// requested for a sign-in that cannot work. nil cancels.
    public static func run(
        bankCode: String, product: FinTSProduct, securityFunction: Int?,
        credentials: @Sendable (BankParameters.TANMethod) async throws -> (user: FinTSUser, pin: FinTSPIN)?,
        environment: DialogEnvironment
    ) async throws -> FinTSAccess {
        let parameters = try await AnonymousDialog.run(bankCode: bankCode, product: product,
                                                       send: environment.send).parameters
        let method = try method(in: parameters, requested: securityFunction)
        let security = try SecuritySetup(securityFunction: method.securityFunction, tanMedium: nil)
        _ = try PersonalDialog.usableMethod(security: security, parameters: parameters)
        guard let (user, pin) = try await credentials(method) else { throw FinTSDialogError.scaCancelled }
        let result = try await PersonalDialog.synchronize(user: user, pin: pin, product: product, security: security,
                                                          parameters: parameters, environment: environment)
        return FinTSAccess(bankCode: user.bankCode, userID: user.userID, customerID: user.customerID,
                           securityFunction: method.securityFunction, systemID: result.systemID)
    }

    /// A dialog for orders with a stored access. As in `run`, the PIN is asked only once the bank has answered and
    /// the stored method still works, and nothing is retried. The caller ends the dialog.
    public static func open(
        _ access: FinTSAccess, product: FinTSProduct,
        pin: @Sendable (BankParameters.TANMethod) async throws -> FinTSPIN?, environment: DialogEnvironment
    ) async throws -> PersonalDialog {
        let user = try FinTSUser(bankCode: access.bankCode, userID: access.userID, customerID: access.customerID)
        let parameters = try await AnonymousDialog.run(bankCode: access.bankCode, product: product,
                                                       send: environment.send).parameters
        let security = try SecuritySetup(securityFunction: access.securityFunction, tanMedium: nil)
        let method = try PersonalDialog.usableMethod(security: security, parameters: parameters)
        guard let pin = try await pin(method) else { throw FinTSDialogError.scaCancelled }
        return try await PersonalDialog.open(user: user, pin: pin, product: product, systemID: access.systemID,
                                             security: security, parameters: parameters, environment: environment)
    }

    /// The requested method, or the bank's only app-approval (Decoupled) method. Never a guess between several.
    static func method(in parameters: BankParameters,
                       requested: Int?) throws(FinTSDialogError) -> BankParameters.TANMethod {
        let candidates = parameters.tanMethods.filter {
            requested.map { [function = $0.securityFunction] in $0 == function } ?? ($0.dkMethod == .decoupled)
        }
        guard candidates.count == 1 else {
            throw .methodChoiceRequired(parameters.tanMethods.map(\.securityFunction))
        }
        return candidates[0]
    }
}
