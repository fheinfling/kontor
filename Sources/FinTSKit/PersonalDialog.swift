// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// The network, clock and console of a personal dialog, injected so the dialog stays pure.
public struct DialogEnvironment: Sendable {
    public var send: AnonymousDialog.Send
    public var event: @Sendable (DialogEvent) -> Void
    public var now: @Sendable () -> Date
    public var timeZone: TimeZone
    public init(send: @escaping AnonymousDialog.Send, event: @escaping @Sendable (DialogEvent) -> Void,
                now: @escaping @Sendable () -> Date, timeZone: TimeZone) {
        self.send = send; self.event = event; self.now = now; self.timeZone = timeZone
    }
}
public enum DialogEvent: Sendable, Equatable { case noApprovalNeeded }

public struct SynchronizationResult: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
                                     CustomReflectable {
    public let systemID: String
    public let allowedSecurityFunctions: [Int]
    public var description: String { "SynchronizationResult(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The reply that completed an order: its data segments, its feedback codes and the continuation token.
struct OrderReply: Sendable {
    let segments: [Segment]
    let codes: [FeedbackCode]
    let continuation: String?
}

/// One personal PIN/TAN dialog (Formals C.3–C.4, pp.49–62; PIN/TAN B.4.3, pp.50–55). Replies are checked for
/// structure before their feedback is trusted. Nothing is retried; a failure after the first reply ends the
/// dialog unless the rule in `end()` forbids it.
public actor PersonalDialog: CustomStringConvertible, CustomReflectable {
    /// PIN failures and locks (Rückmeldungscodes pp.23–25; PIN/TAN pp.71, 83): no message carrying the PIN follows.
    static let authenticationFailureCodes: Set = ["9340", "9350", "9360", "9910", "9942"]
    static let lockCodes: Set = ["9330", "9930", "9931", "3931", "3938"]
    /// Read-only orders; grown only by a PR with a reason.
    static let readOnlyOrders: Set = ["HKSAL", "HKKAZ"]

    private struct Reply {
        let request: FinTSMessage
        let message: FinTSMessage
        let feedback: [Feedback]
        let codes: [FeedbackCode]
    }

    private let user: FinTSUser, pin: FinTSPIN, security: SecuritySetup, systemID: String?
    private let parameters: BankParameters, environment: DialogEnvironment
    private var dialogID: String?
    private var messageNumber = 0
    private var ended = false
    /// 9800, an abort message, or a PIN-failure or lock code: the bank's timeout ends the dialog (§4.5 deviation).
    private var endForbidden = false
    /// Data segments of the reply that completed the initialisation (the UPD lives here).
    public private(set) var initializationSegments: [Segment] = []
    /// From 3920 in the first reply; empty if absent (PIN/TAN p.72).
    public private(set) var allowedSecurityFunctions: [Int] = []

    private init(user: FinTSUser, pin: FinTSPIN, security: SecuritySetup, systemID: String?,
                 parameters: BankParameters, environment: DialogEnvironment) {
        self.user = user; self.pin = pin; self.security = security; self.systemID = systemID
        self.parameters = parameters; self.environment = environment
    }

    /// First login: two-step init with HKSYN mode 0, then HKEND; no order may follow (Formals C.8, pp.74–76).
    public static func synchronize(user: FinTSUser, pin: FinTSPIN, product: FinTSProduct, security: SecuritySetup,
                                   parameters: BankParameters,
                                   environment: DialogEnvironment) async throws(FinTSDialogError) -> SynchronizationResult {
        try checkPreconditions(pin: pin, security: security, parameters: parameters)
        let dialog = PersonalDialog(user: user, pin: pin, security: security, systemID: nil,
                                    parameters: parameters, environment: environment)
        let replies = try await dialog.initialize(product: product, synchronize: true)
        let systemID = try await dialog.systemID(replies)
        await dialog.end()
        return SynchronizationResult(systemID: systemID, allowedSecurityFunctions: await dialog.allowedSecurityFunctions)
    }

    public static func open(user: FinTSUser, pin: FinTSPIN, product: FinTSProduct, systemID: String,
                            security: SecuritySetup, parameters: BankParameters,
                            environment: DialogEnvironment) async throws(FinTSDialogError) -> PersonalDialog {
        guard isPlainAN(systemID, maximum: 30), systemID != "0" else { throw .invalidSystemID }
        try checkPreconditions(pin: pin, security: security, parameters: parameters)
        let dialog = PersonalDialog(user: user, pin: pin, security: security, systemID: systemID,
                                    parameters: parameters, environment: environment)
        _ = try await dialog.initialize(product: product, synchronize: false)
        return dialog
    }

    /// Checked before anything is sent (design §4.1). A wrong PIN length would only spend a failure count.
    private static func checkPreconditions(pin: FinTSPIN, security: SecuritySetup,
                                           parameters: BankParameters) throws(FinTSDialogError) {
        guard let pinTan = parameters.pinTan else { throw .pinTanNotOffered }
        // HKTAN #7 is needed for decoupled approval (PIN/TAN B.5.2, p.64; HITANS #7, pp.173–175).
        guard let method = parameters.method(security.securityFunction), method.hitansVersion >= 7
        else { throw .scaUnsupported(.noHKTAN7) }
        guard method.dkMethod == .decoupled, method.decoupled != nil
        else { throw .scaUnsupported(method.dkMethod == .decoupledPush ? .push : .notDecoupled) }
        // PIN/TAN B.5.2, pp.65–66: the medium name is mandatory with more than one active medium.
        if method.mediumRequired == 2, (method.activeMedia ?? 0) > 1, security.tanMedium == nil {
            throw .scaUnsupported(.tanMediumRequired)
        }
        let length = pin.text.unicodeScalars.count
        if length < (pinTan.minimumPIN ?? 0) || length > (pinTan.maximumPIN ?? Int.max) {
            throw .pinLengthRejected(pinTan.minimumPIN, pinTan.maximumPIN)
        }
    }

    /// Message 1 (Formals C.3, pp.49–54; PIN/TAN B.4.3.4, p.53); returns the first and the completing reply.
    private func initialize(product: FinTSProduct,
                            synchronize: Bool) async throws(FinTSDialogError) -> (first: Reply, complete: Reply) {
        do throws(FinTSDialogError) {
            let bpdVersion = parameters.bpdVersion
            let first = try await exchange(.initialization) { context throws(FinTSError) in
                try PersonalMessage.initialization(context, bpdVersion: bpdVersion, product: product,
                                                   synchronize: synchronize)
            }
            allowedSecurityFunctions = try allowedFunctions(first)
            if !allowedSecurityFunctions.isEmpty, !allowedSecurityFunctions.contains(security.securityFunction) {
                throw .methodNotAllowed(allowedSecurityFunctions)
            }
            let complete = try await authenticate(first, step: .initialization, tanSent: true)
            initializationSegments = Self.dataSegments(complete.message)
            return (first, complete)
        } catch {
            await end()
            throw error
        }
    }

    /// 3920 against HKVVB: parameters 1…10 are security functions, read as strict dig 3 (PIN/TAN p.72).
    private func allowedFunctions(_ reply: Reply) throws(FinTSDialogError) -> [Int] {
        let hkvvb = reply.request.segments.first { $0.id == "HKVVB" }?.number
        var allowed: [Int] = []
        for entry in reply.feedback where entry.code == "3920" && entry.scope == .segment(hkvvb ?? 0) {
            for index in entry.parameters.indices {
                let value: String?
                do {
                    value = try entry.parameter(index + 1, .dig) { $0.utf8.count == 3 && (900...999).contains(Int($0) ?? 0) }
                } catch { throw .invalidResponse(.initialization, error) }
                if let value, let function = Int(value), !allowed.contains(function) { allowed.append(function) }
            }
        }
        return allowed
    }

    /// Exactly one HISYN #4 in the first or the completing reply; DE2 is the customer system ID
    /// (Formals C.8, pp.74–77). The reply HISYN arrives in is not specified, so either is accepted.
    private func systemID(_ replies: (first: Reply, complete: Reply)) async throws(FinTSDialogError) -> String {
        var messages = [replies.first.message]
        if replies.complete.message.messageNumber != replies.first.message.messageNumber { messages.append(replies.complete.message) }
        let found = messages.flatMap { $0.segments.filter { $0.id == "HISYN" } }
        guard found.count == 1, found[0].version == 4, let value = try? found[0].an(2), isPlainAN(value, maximum: 30),
              value != "0" else {
            await end()
            throw .unexpectedResponse(.initialization, .missingSystemID)
        }
        return value
    }

    /// One read-only order per message, with HKTAN process 4 unless HIPINS marks it as not TAN-required
    /// (PIN/TAN B.5.2, pp.64–66; p.76). `continuation` is parameter 1 of 3040 (Formals B.6.3, pp.28–29).
    func order(_ segment: Segment) async throws(FinTSDialogError) -> OrderReply {
        guard Self.readOnlyOrders.contains(segment.id) else { throw .notReadOnly(segment.id) }
        guard dialogID != nil, !ended, systemID != nil else { throw .dialogClosed }
        do throws(FinTSDialogError) {
            let tanSent = parameters.pinTan?.tanRequired[segment.id] != false
            let reply = try await exchange(.order) { context throws(FinTSError) in
                try PersonalMessage.order(context, segment, tanSegment: tanSent)
            }
            let complete = try await authenticate(reply, step: .order, tanSent: tanSent)
            let direct = complete.message.messageNumber == reply.message.messageNumber
            let orderNumber = direct ? reply.request.segments.first { $0.id == segment.id }?.number : nil
            return OrderReply(segments: Self.dataSegments(complete.message), codes: complete.codes,
                              continuation: try continuation(complete, orderNumber: orderNumber))
        } catch {
            await end()
            throw error
        }
    }

    /// One 3040 at most. Without SCA it must reference the order segment; after an SCA (`orderNumber` nil) the
    /// references point at the follow-up message (design R6), so any segment reference is accepted. an..35
    /// (Formals B.6.3, p.28).
    private func continuation(_ complete: Reply, orderNumber: Int?) throws(FinTSDialogError) -> String? {
        let entries = complete.feedback.filter { $0.code == "3040" }
        guard let entry = entries.first else { return nil }
        guard entries.count == 1, case .segment(let number) = entry.scope, orderNumber.map({ $0 == number }) ?? true,
              let token = try? entry.parameter(1, .an, { isPlainAN($0, maximum: 35) })
        else { throw .unexpectedResponse(.order, .invalidContinuation) }
        return token
    }

    /// The SCA outcome of a reply that passed the checks (PIN/TAN B.4.3.3–B.4.3.4, pp.51–55; p.72).
    private func authenticate(_ reply: Reply, step: DialogStep, tanSent: Bool) async throws(FinTSDialogError) -> Reply {
        let codes = Set(reply.feedback.map(\.code))
        guard tanSent else {
            if codes.contains("0030") { throw .unexpectedResponse(step, .unclearAuthentication) }
            return reply
        }
        let reference = try tanReference(reply, process: "4", step: step)
        let required = codes.contains("0030"), exempt = codes.contains("3076") || reference == "noref"
        if exempt, !required {
            environment.event(.noApprovalNeeded)
            return reply
        }
        guard required, !exempt else { throw .unexpectedResponse(step, .unclearAuthentication) }
        throw .scaUnsupported(.tanEntry)
    }

    /// Exactly one HITAN #7 answering `process`; DE4 Auftragsreferenz is strict an..35 (PIN/TAN B.5.2, pp.67–68).
    private func tanReference(_ reply: Reply, process: String, step: DialogStep) throws(FinTSDialogError) -> String {
        let responses = reply.message.segments.filter { $0.id == "HITAN" }
        guard responses.count == 1, responses[0].version == 7 else { throw .unexpectedResponse(step, .missingTANResponse) }
        let hitan = responses[0]
        let answered: String?, reference: String?
        do { answered = try hitan.an(2); reference = try hitan.an(4) } catch { throw .invalidResponse(step, error) }
        guard answered == process, let reference else { throw .unexpectedResponse(step, .missingTANResponse) }
        guard isPlainAN(reference, maximum: 35) else { throw .invalidResponse(step, .invalidValue(hitan.position(4), .an)) }
        return reference
    }

    /// Sends one message and checks the reply: structure before feedback (design §4.3; Formals B.7.6, pp.39–40;
    /// F, pp.115–117). `rejection` maps error codes that are neither PIN failures nor locks.
    private func exchange(_ step: DialogStep,
                          rejection: (([FeedbackCode]) -> FinTSDialogError)? = nil,
                          _ build: (PersonalMessage.Context) throws(FinTSError) -> FinTSMessage)
        async throws(FinTSDialogError) -> Reply {
        messageNumber += 1
        let number = messageNumber
        let context = PersonalMessage.Context(user: user, pin: pin, security: security, systemID: systemID,
                                              dialogID: dialogID ?? "0", messageNumber: number,
                                              now: environment.now(), timeZone: environment.timeZone)
        let request: FinTSMessage, wire: Data
        do { request = try build(context); wire = try request.serialized() } catch { throw .invalidRequest(step, error) }
        let body: Data
        do { body = try await environment.send(FinTSHTTPBody.encode(wire)) } catch { throw .transportFailed(step) }
        let decoded = try FinTSHTTPBody.decode(body), message: FinTSMessage
        do { message = try FinTSMessage(parsing: decoded) } catch { throw .invalidResponse(step, error) }

        let abortForm = message.encryptionHeader == nil && !message.segments.isEmpty
            && message.segments.allSatisfy { $0.id == "HIRMG" || $0.id == "HIRMS" }
            && (message.dialogID == "unbekannt" || message.dialogID == dialogID)
            && [1, 9999, number].contains(message.messageNumber)
        if abortForm { endForbidden = true }
        if !abortForm {
            guard message.encryptionHeader != nil else { throw .unexpectedResponse(step, .unencrypted) }
            guard message.messageNumber == number else { throw .unexpectedResponse(step, .messageNumber) }
            guard let reference = message.reference else { throw .unexpectedResponse(step, .missingReference) }
            guard reference.dialogID == message.dialogID, reference.messageNumber == number
            else { throw .unexpectedResponse(step, .referenceMismatch) }
            if let dialogID {
                guard message.dialogID == dialogID else { throw .unexpectedResponse(step, .dialogID) }
            } else {
                // The ID is echoed in every later message, so it must be serializable (Formals B.4.1, p.21).
                guard message.dialogID != "0", !boundarySpace(message.dialogID)
                else { throw .unexpectedResponse(step, .dialogID) }
                dialogID = message.dialogID
            }
        }
        let feedback: [Feedback]
        do { feedback = try message.feedback() } catch { throw .invalidResponse(step, error) }
        let codes = feedback.map { entry in
            var segment: String?
            if case .segment(let number) = entry.scope {
                segment = request.segments.first { $0.number == number }?.id ?? "segment \(number)"
            }
            return FeedbackCode(step: step, code: entry.code, segment: segment)
        }
        let hasError = feedback.contains { $0.kind == .error }
        if abortForm { throw hasError ? .bankAborted(codes) : .unexpectedResponse(step, .abortWithoutError) }
        if feedback.contains(where: { $0.code == "9800" }) { endForbidden = true }
        if let code = feedback.first(where: { Self.lockCodes.contains($0.code) })?.code {
            endForbidden = true
            throw .accessLocked(code)
        }
        if let code = feedback.first(where: { Self.authenticationFailureCodes.contains($0.code) })?.code {
            endForbidden = true
            throw .authenticationFailed(code)
        }
        if hasError { throw rejection?(codes) ?? .bankRejected(step, codes) }
        return Reply(request: request, message: message, feedback: feedback, codes: codes)
    }

    /// Everything but feedback, HITAN and the bank's own signature segments (PIN/TAN p.73).
    private static func dataSegments(_ message: FinTSMessage) -> [Segment] {
        message.segments.filter { !["HIRMG", "HIRMS", "HITAN", "HNSHK", "HNSHA"].contains($0.id) }
    }

    /// Sends HKEND once (Formals C.4, pp.61–62) iff the dialog ID is known, the dialog has not ended, and no reply
    /// carried 9800, an abort or a PIN-failure or lock code: HKEND carries the PIN (PIN/TAN p.117) and would count
    /// against the failure limit (p.83). Never throws; the reply is checked and otherwise ignored. Either way the
    /// dialog is closed: no order follows.
    public func end() async {
        guard !ended else { return }
        ended = true
        guard dialogID != nil, !endForbidden else { return }
        _ = try? await exchange(.end, PersonalMessage.end)
    }

    public nonisolated var description: String { "PersonalDialog(<redacted>)" }
    public nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
}
