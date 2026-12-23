// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// Formals C.3.1.3, pp.53–54. The registration value is only serialized into HKVVB.
public struct FinTSProduct: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// What kontor reports as its version, to banks and in HTTP headers (an..5).
    public static let kontorVersion = "0.1"
    let id: String, version: String
    public init(id: String, version: String) throws(FinTSDialogError) {
        guard (1...25).contains(id.unicodeScalars.count), (1...5).contains(version.unicodeScalars.count),
              isAN(id), isAN(version), !boundarySpace(id), !boundarySpace(version) else { throw .invalidProduct }
        self.id = id; self.version = version
    }
    public var description: String { "FinTSProduct(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
public enum DialogStep: Sendable, Equatable { case initialization, order, statusRequest, end }
public enum ResponseViolation: Sendable, Equatable {
    case encrypted, messageNumber, missingReference, referenceMismatch, dialogID, missingBankParameters
    case unencrypted, abortWithoutError, missingTANResponse, unclearAuthentication, missingSystemID, invalidContinuation,
         missingOrderData
}
/// Why the configured two-step method cannot be used (PIN/TAN B.4.3, pp.50–55; B.5.2, pp.64–69).
public enum SCAIssue: Sendable, Equatable { case noHKTAN7, notDecoupled, push, tanEntry, tanMediumRequired, optical }
public struct FeedbackCode: Sendable, Equatable, CustomStringConvertible {
    public let step: DialogStep
    public let code: String
    public let segment: String?
    public var description: String { code + (segment.map { " (\($0))" } ?? "") }
}
public struct ProbeResult: Sendable, Equatable, CustomStringConvertible,
                           CustomDebugStringConvertible, CustomReflectable {
    public let parameters: BankParameters
    public let feedback: [FeedbackCode]
    public var description: String { "ProbeResult(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
public enum FinTSDialogError: Error, Sendable, Equatable, CustomStringConvertible,
                              CustomDebugStringConvertible, CustomReflectable {
    case invalidBankCode, invalidProduct, bodyTooLarge, bodyNotBase64, bodyIsRawFinTS
    case invalidUser, invalidPIN, invalidTAN, invalidSecurityFunction
    case bankRejected(DialogStep, [FeedbackCode])
    case unexpectedResponse(DialogStep, ResponseViolation)
    case bankParameters(FinTSError)
    case invalidSystemID, pinTanNotOffered, pinLengthRejected(Int?, Int?), scaUnsupported(SCAIssue)
    case methodChoiceRequired([Int])
    case methodNotAllowed([Int]), authenticationFailed(String), accessLocked(String), bankAborted([FeedbackCode])
    case notReadOnly(String), dialogClosed, dialogBusy
    case orderNotOffered(FinTSAccount.Order), invalidStatements(MT940Error)
    case scaNotApproved([FeedbackCode]), scaTimedOut, scaCancelled, scaPollLimit, tanRejected([FeedbackCode])
    case transportFailed(DialogStep), invalidRequest(DialogStep, FinTSError), invalidResponse(DialogStep, FinTSError)
    public var description: String {
        switch self {
        case .invalidBankCode: "bank code must be exactly 8 ASCII digits"
        case .invalidUser:
            "invalid FinTS user or customer ID: require 1–30 Latin-1 characters, no line breaks or boundary spaces, "
                + "and not the anonymous ID"
        case .invalidPIN: "invalid PIN: require 1–99 Latin-1 characters, no line breaks or boundary spaces"
        case .invalidTAN: "invalid TAN: require 1–99 Latin-1 characters, no line breaks or boundary spaces"
        case .invalidSecurityFunction:
            "invalid security setup: require a two-step security function 900–997 and, if set, "
                + "a TAN medium name of 1–32 Latin-1 characters without line breaks or boundary spaces"
        case .invalidProduct:
            "invalid FinTS product ID or version: require 1–25 / 1–5 Latin-1 characters, "
                + "no line breaks or boundary spaces"
        case .bodyTooLarge: "bank response exceeds \(FinTSHTTPBody.maximumBytes) bytes"
        case .bodyNotBase64: "bank response is not base64; the HTTPS body-encoding assumption did not hold"
        case .bodyIsRawFinTS: "bank response is an unencoded FinTS message; the HTTPS base64 assumption did not hold"
        case .bankRejected(let step, let codes):
            "bank rejected dialog \(step): \(codes.map(\.description).joined(separator: ", "))"
        case .unexpectedResponse(let step, let violation): "unexpected bank response to dialog \(step): \(violation)"
        case .bankParameters(let error): "dialog completed, but the bank parameters are unreadable: \(error)"
        case .invalidSystemID:
            "invalid customer system ID: require 1–30 Latin-1 characters, no line breaks or boundary spaces, and not 0"
        case .pinTanNotOffered: "the bank parameters offer no PIN/TAN access"
        case .pinLengthRejected(let minimum, let maximum):
            "the PIN length is outside the bank's limits (\(minimum.map(String.init) ?? "?")–"
                + "\(maximum.map(String.init) ?? "?") characters); nothing was sent"
        case .scaUnsupported(let issue): "the TAN method cannot be used: \(issue)"
        case .methodChoiceRequired(let offered):
            "choose one of the bank's TAN methods: \(offered.map(String.init).joined(separator: ", "))"
        case .methodNotAllowed(let allowed):
            "the TAN method is not allowed for this user; allowed: \(allowed.map(String.init).joined(separator: ", "))"
        case .authenticationFailed(let code): "bank reports a PIN failure (\(code)); check the PIN before trying again"
        case .accessLocked(let code): "bank reports the access as locked (\(code))"
        case .bankAborted(let codes): "bank aborted the dialog: \(codes.map(\.description).joined(separator: ", "))"
        case .notReadOnly(let id): "refusing to send \(validSegmentID(id) ? id : "<invalid>"): not a read-only order"
        case .orderNotOffered(let order): "the bank does not offer \(order.rawValue) in version 6"
        case .invalidStatements(let error): "unreadable statements from the bank: \(error)"
        case .dialogBusy: "another order is still in progress in this FinTS dialog"
        case .dialogClosed: "the FinTS dialog has already ended"
        case .scaNotApproved(let codes):
            "the bank reports the approval as not given: \(codes.map(\.description).joined(separator: ", "))"
        case .scaTimedOut: "the approval was not given within 7 minutes"
        case .scaCancelled: "cancelled"
        case .scaPollLimit: "the approval was not given within the bank's number of status requests"
        case .tanRejected(let codes):
            "the bank rejected the TAN: \(codes.map(\.description).joined(separator: ", ")); it is not sent again"
        case .transportFailed(let step): "no reply from the bank to dialog \(step)"
        case .invalidRequest(let step, let error): "could not build the request for dialog \(step): \(error)"
        case .invalidResponse(let step, let error): "unreadable bank response to dialog \(step): \(error)"
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
/// Formals C.5, pp.63–66; PIN/TAN pp.46, 64–66. No retry or version fallback.
/// A terminal failure leaves any open anonymous dialog to time out at the bank.
/// Aborts with versions other than 300 fail in message parsing (Formals B.7.6, pp.39–40).
public enum AnonymousDialog {
    public typealias Send = @Sendable (Data) async throws -> Data
    public static func validateBankCode(_ bankCode: String) throws(FinTSDialogError) {
        guard bankCode.utf8.count == 8, isDigits(bankCode) else { throw .invalidBankCode }
    }
    public static func run(bankCode: String, product: FinTSProduct, send: Send) async throws -> ProbeResult {
        try validateBankCode(bankCode)
        let initial = FinTSMessage(dialogID: "0", messageNumber: 1, segments: [
            Segment(id: "HKIDN", number: 2, version: 2, elements: [
                [.text("280"), .text(bankCode)], [.text("9999999999")], [.text("0")], [.text("0")]
            ]),
            Segment(id: "HKVVB", number: 3, version: 3,
                    elements: ["0", "0", "0", product.id, product.version].map { [.text($0)] }),
            Segment(id: "HKTAN", number: 4, version: 7, elements: [[.text("4")], [.text("HKIDN")]])
        ])
        let (reply, initCodes) = try await exchange(initial, step: .initialization, send: send)
        guard reply.segments.filter({ $0.id == "HIBPA" }).count == 1
        else { throw FinTSDialogError.unexpectedResponse(.initialization, .missingBankParameters) }
        let end = FinTSMessage(dialogID: reply.dialogID, messageNumber: 2, segments: [
            Segment(id: "HKEND", number: 2, version: 1, elements: [[.text(reply.dialogID)]])
        ])
        let (_, endCodes) = try await exchange(end, step: .end, send: send)
        do {
            return ProbeResult(parameters: try BankParameters(segments: reply.segments), feedback: initCodes + endCodes)
        } catch { throw FinTSDialogError.bankParameters(error) }
    }
    private static func exchange(_ request: FinTSMessage, step: DialogStep, send: Send) async throws
        -> (FinTSMessage, [FeedbackCode]) {
        let body = try await send(FinTSHTTPBody.encode(request.serialized()))
        let reply = try FinTSMessage(parsing: FinTSHTTPBody.decode(body))
        guard reply.encryptionHeader == nil, !reply.segments.contains(where: { ["HNSHK", "HNSHA"].contains($0.id) })
        else { throw FinTSDialogError.unexpectedResponse(step, .encrypted) }
        let feedback = try reply.feedback()
        let codes = feedback.map { entry in
            var segment: String?
            if case .segment(let number) = entry.scope {
                segment = request.segments.first { $0.number == number }?.id ?? "segment \(number)"
            }
            return FeedbackCode(step: step, code: entry.code, segment: segment)
        }
        guard !feedback.contains(where: { $0.kind == .error })
        else { throw FinTSDialogError.bankRejected(step, codes) }
        guard reply.messageNumber == request.messageNumber
        else { throw FinTSDialogError.unexpectedResponse(step, .messageNumber) }
        guard let reference = reply.reference
        else { throw FinTSDialogError.unexpectedResponse(step, .missingReference) }
        guard reference.messageNumber == request.messageNumber, reference.dialogID == reply.dialogID
        else { throw FinTSDialogError.unexpectedResponse(step, .referenceMismatch) }
        // Formals F, pp.115, 117.
        guard step != .initialization || reply.dialogID != "0"
        else { throw FinTSDialogError.unexpectedResponse(step, .dialogID) }
        guard step != .end || reply.dialogID == request.dialogID
        else { throw FinTSDialogError.unexpectedResponse(step, .dialogID) }
        return (reply, codes)
    }
}
