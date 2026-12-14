// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// Formals B.4.2, p.22 (id is an..30); C.3.1.2, p.51; C.5, p.63 (anonymous ID). Redacted: no description,
/// dump or mirror shows the bank code, user ID or customer ID.
public struct FinTSUser: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let bankCode: String, userID: String, customerID: String
    public init(bankCode: String, userID: String, customerID: String) throws(FinTSDialogError) {
        try AnonymousDialog.validateBankCode(bankCode)
        guard isIdentity(userID), isIdentity(customerID) else { throw .invalidUser }
        self.bankCode = bankCode; self.userID = userID; self.customerID = customerID
    }
    public var description: String { "FinTSUser(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// PIN/TAN D, p.117 (an..99). Swift strings cannot be zeroed, so the PIN stays in memory until released.
public struct FinTSPIN: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let text: String
    public init(_ text: String) throws(FinTSDialogError) {
        guard isSecret(text) else { throw .invalidPIN }
        self.text = text
    }
    public var description: String { "FinTSPIN(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// PIN/TAN D, p.149 (an..99). Sent only with HKTAN process 2 (PIN/TAN B.9.7, p.79).
public struct FinTSTAN: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let text: String
    public init(_ text: String) throws(FinTSDialogError) {
        guard isSecret(text) else { throw .invalidTAN }
        self.text = text
    }
    public var description: String { "FinTSTAN(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Two-step security function 900–997 (PIN/TAN B.8.2, p.77; B.9.4, p.78) and the optional
/// TAN medium name, an..32 (PIN/TAN B.5.2, pp.65–66; D, p.117).
public struct SecuritySetup: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let securityFunction: Int, tanMedium: String?
    public init(securityFunction: Int, tanMedium: String?) throws(FinTSDialogError) {
        guard (900...997).contains(securityFunction),
              tanMedium.map({ isPlainAN($0, maximum: 32) }) ?? true else { throw .invalidSecurityFunction }
        self.securityFunction = securityFunction; self.tanMedium = tanMedium
    }
    public var description: String { "SecuritySetup(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// an..max without line breaks or boundary spaces, which the serializer would reject (Formals B.4.1, p.21).
func isPlainAN(_ text: String, maximum: Int) -> Bool {
    (1...maximum).contains(text.unicodeScalars.count) && isAN(text) && !boundarySpace(text)
}
/// User and customer IDs are id (an..30) and never the anonymous customer ID (Formals C.5, p.63).
func isIdentity(_ text: String) -> Bool { isPlainAN(text, maximum: 30) && text != "9999999999" }
private func isSecret(_ text: String) -> Bool { isPlainAN(text, maximum: 99) }
