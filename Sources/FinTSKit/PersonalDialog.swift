// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// The network, clock and console of a personal dialog, injected so the dialog stays pure.
public struct DialogEnvironment: Sendable {
    public var send: AnonymousDialog.Send
    public var sleep: @Sendable (Duration) async throws -> Void
    /// Manual polling: true = poll now, false = cancel.
    public var confirm: @Sendable () async -> Bool
    /// TAN entry: nil cancels.
    public var readTAN: @Sendable () async -> FinTSTAN?
    public var event: @Sendable (DialogEvent) -> Void
    public var now: @Sendable () -> Date
    public var timeZone: TimeZone
    public init(send: @escaping AnonymousDialog.Send, sleep: @escaping @Sendable (Duration) async throws -> Void,
                confirm: @escaping @Sendable () async -> Bool, readTAN: @escaping @Sendable () async -> FinTSTAN?,
                event: @escaping @Sendable (DialogEvent) -> Void, now: @escaping @Sendable () -> Date,
                timeZone: TimeZone) {
        self.send = send; self.sleep = sleep; self.confirm = confirm; self.readTAN = readTAN
        self.event = event; self.now = now; self.timeZone = timeZone
    }
}
/// Challenges are display-safe (`PersonalDialog.displaySafe`).
public enum DialogEvent: Sendable, Equatable {
    case approvalRequested(challenge: String?, automatic: Bool, limit: Int)
    case stillPending(statusRequest: Int, limit: Int)
    case tanRequested(challenge: String?)
    case approved, noApprovalNeeded
}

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

    private let user: FinTSUser, pin: FinTSPIN, product: FinTSProduct, security: SecuritySetup, systemID: String?
    let parameters: BankParameters
    private let method: BankParameters.TANMethod, environment: DialogEnvironment
    private var dialogID: String?
    private var messageNumber = 0
    private var ended = false
    /// One order at a time: a second order must not be sent before the first reply was checked (§4.5).
    private var orderInFlight = false
    /// Messages sent whose reply is not yet checked; end() waits for them so HKEND never overtakes a PIN-failure
    /// or lock reply (§4.5).
    private var awaitingReply = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// 9800, an abort message, or a PIN-failure or lock code: the bank's timeout ends the dialog (§4.5 deviation).
    private var endForbidden = false
    /// Earlier Auftragsreferenzen and TANs of this dialog: a later challenge must never echo them (§9).
    private var usedSecrets: [String] = []
    /// Data segments of the reply that completed the initialisation (the UPD lives here).
    public private(set) var initializationSegments: [Segment] = []
    /// From 3920 in the first reply; empty if absent (PIN/TAN p.72).
    public private(set) var allowedSecurityFunctions: [Int] = []

    private init(user: FinTSUser, pin: FinTSPIN, product: FinTSProduct, security: SecuritySetup, systemID: String?,
                 parameters: BankParameters, environment: DialogEnvironment) throws(FinTSDialogError) {
        self.user = user; self.pin = pin; self.product = product; self.security = security; self.systemID = systemID
        self.parameters = parameters; self.environment = environment
        method = try Self.checkPreconditions(pin: pin, security: security, parameters: parameters)
    }

    /// First login: two-step init with HKSYN mode 0, then HKEND; no order may follow (Formals C.8, pp.74–76).
    public static func synchronize(user: FinTSUser, pin: FinTSPIN, product: FinTSProduct, security: SecuritySetup,
                                   parameters: BankParameters,
                                   environment: DialogEnvironment) async throws(FinTSDialogError) -> SynchronizationResult {
        let dialog = try PersonalDialog(user: user, pin: pin, product: product, security: security, systemID: nil,
                                        parameters: parameters, environment: environment)
        let replies = try await dialog.initialize(synchronize: true)
        let systemID = try await dialog.systemID(replies)
        await dialog.end()
        return SynchronizationResult(systemID: systemID, allowedSecurityFunctions: await dialog.allowedSecurityFunctions)
    }

    public static func open(user: FinTSUser, pin: FinTSPIN, product: FinTSProduct, systemID: String,
                            security: SecuritySetup, parameters: BankParameters,
                            environment: DialogEnvironment) async throws(FinTSDialogError) -> PersonalDialog {
        guard isPlainAN(systemID, maximum: 30), systemID != "0" else { throw .invalidSystemID }
        let dialog = try PersonalDialog(user: user, pin: pin, product: product, security: security, systemID: systemID,
                                        parameters: parameters, environment: environment)
        _ = try await dialog.initialize(synchronize: false)
        return dialog
    }

    /// Checked before anything is sent (design §4.1). A wrong PIN length would only spend a failure count.
    /// `parameters.method` lists the highest HITANS version only (#6 or #7). Decoupled needs #7 (PIN/TAN B.5.2,
    /// p.64; pp.173–175); TAN entry works from #6 (B.4.3.3, pp.51–53); optical and push methods are out of scope.
    private static func checkPreconditions(pin: FinTSPIN, security: SecuritySetup,
                                           parameters: BankParameters) throws(FinTSDialogError) -> BankParameters.TANMethod {
        let method = try usableMethod(security: security, parameters: parameters)
        let length = pin.text.unicodeScalars.count, limits = parameters.pinTan
        if length < (limits?.minimumPIN ?? 0) || length > (limits?.maximumPIN ?? Int.max) {
            throw .pinLengthRejected(limits?.minimumPIN, limits?.maximumPIN)
        }
        return method
    }

    /// The part that needs no PIN, so a caller can refuse before asking for one.
    static func usableMethod(security: SecuritySetup,
                             parameters: BankParameters) throws(FinTSDialogError) -> BankParameters.TANMethod {
        guard parameters.pinTan != nil else { throw .pinTanNotOffered }
        guard let method = parameters.method(security.securityFunction) else { throw .scaUnsupported(.noHKTAN7) }
        switch method.dkMethod {
        case .hhd, .hhduc, .hhdopt1: throw .scaUnsupported(.optical)
        case .decoupledPush: throw .scaUnsupported(.push)
        case .decoupled:
            guard method.hitansVersion >= 7 else { throw .scaUnsupported(.noHKTAN7) }
            guard method.decoupled != nil else { throw .scaUnsupported(.notDecoupled) }
        case .app, .mobileTAN, .other, .absent: break
        }
        // PIN/TAN B.5.2, pp.65–66: the medium name is mandatory with more than one active medium.
        if method.mediumRequired == 2, (method.activeMedia ?? 0) > 1, security.tanMedium == nil {
            throw .scaUnsupported(.tanMediumRequired)
        }
        return method
    }

    /// Message 1 (Formals C.3, pp.49–54; PIN/TAN B.4.3.4, p.53); returns the first and the completing reply.
    private func initialize(synchronize: Bool) async throws(FinTSDialogError) -> (first: Reply, complete: Reply) {
        do throws(FinTSDialogError) {
            let bpdVersion = parameters.bpdVersion, product = product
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

    /// At most one HISYN #4 per reply, in the first and/or the completing reply; DE2 is the customer system ID
    /// (Formals C.8, pp.74–77). The reply HISYN arrives in is not specified, so either is accepted; if both carry
    /// one, they must agree.
    private func systemID(_ replies: (first: Reply, complete: Reply)) async throws(FinTSDialogError) -> String {
        var messages = [replies.first.message]
        if replies.complete.message.messageNumber != replies.first.message.messageNumber { messages.append(replies.complete.message) }
        let perMessage = messages.map { $0.segments.filter { $0.id == "HISYN" } }
        let values = perMessage.flatMap { $0 }.map { segment -> String? in
            guard segment.version == 4, let value = try? segment.an(2), isPlainAN(value, maximum: 30), value != "0"
            else { return nil }
            return value
        }
        guard perMessage.allSatisfy({ $0.count <= 1 }), let value = values.first ?? nil,
              values.allSatisfy({ $0 == value }) else {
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
        guard !orderInFlight else { throw .dialogBusy }
        orderInFlight = true
        defer { orderInFlight = false }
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
        let (hitan, reference) = try tanResponse(reply, process: "4", step: step)
        // A dummy reference can never be approved, so `noref` means no SCA even next to 0030 (design §4.4).
        let required = codes.contains("0030") && reference != "noref"
        let exempt = codes.contains("3076") || reference == "noref"
        if exempt, !required {
            environment.event(.noApprovalNeeded)
            return reply
        }
        guard required, !exempt else { throw .unexpectedResponse(step, .unclearAuthentication) }
        let challenge: String?
        do { challenge = try hitan.txt(5).flatMap { $0 == "nochallenge" ? nil : $0 } } catch { throw .invalidResponse(step, error) }
        // A system ID arriving with this reply (first login) is scrubbed like the configured one.
        let newSystemIDs = reply.message.segments.filter { $0.id == "HISYN" }.compactMap { try? $0.an(2) }
        let display = challenge.map { text in
            Self.displaySafe(text, scrubbing: [product.id, user.userID, user.customerID, systemID, dialogID, reference,
                                               pin.text].compactMap { $0 } + newSystemIDs + usedSecrets)
        }
        usedSecrets.append(reference)
        if method.dkMethod == .decoupled {
            // PIN/TAN B.4.3.4, p.54: 3955 signals decoupled approval, 3957 a push the product cannot receive.
            guard !codes.contains("3957") else { throw .scaUnsupported(.push) }
            guard codes.contains("3955") else { throw .scaUnsupported(.tanEntry) }
            return try await poll(reference: reference, challenge: display)
        }
        guard !codes.contains("3955"), !codes.contains("3957") else { throw .unexpectedResponse(step, .unclearAuthentication) }
        let optical: Data?
        do { optical = try hitan.bin(6) } catch { throw .invalidResponse(step, error) }
        guard optical?.isEmpty ?? true else { throw .scaUnsupported(.optical) }
        return try await enterTAN(reference: reference, challenge: display, step: step)
    }

    /// TAN entry, process variant 2 (PIN/TAN B.4.3.3, pp.51–53): one TAN with HKTAN process 2, never a second.
    private func enterTAN(reference: String, challenge: String?, step: DialogStep) async throws(FinTSDialogError) -> Reply {
        environment.event(.tanRequested(challenge: challenge))
        guard let tan = await environment.readTAN() else { throw .scaCancelled }
        usedSecrets.append(tan.text)
        let reply = try await exchange(step, rejection: { .tanRejected($0) }) { context throws(FinTSError) in
            try PersonalMessage.submitTAN(context, reference: reference, tan: tan)
        }
        try completion(reply, process: "2", reference: reference, step: step)
        environment.event(.approved)
        return reply
    }

    /// Decoupled status queries, HKTAN process S (PIN/TAN B.4.3.4, pp.54–55; B.4.4, p.55; HITANS #7 fields 22–26,
    /// pp.174–175). Never more than the bank's number: extra queries may count as wrong TANs (pp.111, 132).
    private func poll(reference: String, challenge: String?) async throws(FinTSDialogError) -> Reply {
        guard let polling = method.decoupled else { throw .scaUnsupported(.notDecoupled) }
        let limit = min(polling.maximumStatusRequests == 0 ? 60 : polling.maximumStatusRequests, 60)
        let automatic = polling.automatedPolling == true
        environment.event(.approvalRequested(challenge: challenge, automatic: automatic, limit: limit))
        let start = environment.now()
        for request in 1...limit {
            let wait = max(1, request == 1 ? polling.firstWait : polling.nextWait)
            // The bank's window should be at least 8 minutes (p.55); stop before 7.
            guard environment.now().timeIntervalSince(start) + Double(wait) <= 420 else { throw .scaTimedOut }
            do { try await environment.sleep(.seconds(wait)) } catch { throw .scaCancelled }
            if !automatic, !(await environment.confirm()) { throw .scaCancelled }
            // The wait or the user's confirmation may have taken longer: never send after the deadline.
            guard environment.now().timeIntervalSince(start) <= 420 else { throw .scaTimedOut }
            let reply = try await exchange(.statusRequest, rejection: { .scaNotApproved($0) }) { context throws(FinTSError) in
                try PersonalMessage.status(context, reference: reference)
            }
            if reply.feedback.contains(where: { $0.code == "3956" }) {
                environment.event(.stillPending(statusRequest: request, limit: limit))
                continue
            }
            try completion(reply, process: "S", reference: reference, step: .statusRequest)
            environment.event(.approved)
            return reply
        }
        throw .scaPollLimit
    }

    /// The completing reply answers the follow-up HKTAN with the same Auftragsreferenz (PIN/TAN pp.53, 55).
    private func completion(_ reply: Reply, process: String, reference: String, step: DialogStep) throws(FinTSDialogError) {
        guard try tanResponse(reply, process: process, step: step).reference == reference
        else { throw .unexpectedResponse(step, .missingTANResponse) }
    }

    /// Exactly one HITAN in the method's version answering `process`; DE4 Auftragsreferenz is strict an..35
    /// (PIN/TAN B.5.1, pp.61–62; B.5.2, pp.67–68: the same positions in #6 and #7).
    private func tanResponse(_ reply: Reply, process: String,
                             step: DialogStep) throws(FinTSDialogError) -> (segment: Segment, reference: String) {
        let responses = reply.message.segments.filter { $0.id == "HITAN" }
        guard responses.count == 1, responses[0].version == method.hitansVersion
        else { throw .unexpectedResponse(step, .missingTANResponse) }
        let hitan = responses[0]
        let answered: String?, reference: String?
        do { answered = try hitan.an(2); reference = try hitan.an(4) } catch { throw .invalidResponse(step, error) }
        guard answered == process, let reference else { throw .unexpectedResponse(step, .missingTANResponse) }
        guard isPlainAN(reference, maximum: 35) else { throw .invalidResponse(step, .invalidValue(hitan.position(4), .an)) }
        return (hitan, reference)
    }

    /// Design §9: the challenge is the only bank text shown. Latin-1 only, C0 (with NUL), DEL and C1 become `?`, each
    /// line break (CR, LF or CR LF) one space; then the given identities become `<…>`; then at most 2048 characters.
    static func displaySafe(_ text: String, scrubbing identities: [String]) -> String {
        var safe = String.UnicodeScalarView()
        var afterCR = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A where afterCR: break
            case 0x0A, 0x0D: safe.append(" ")
            case 0x20...0x7E, 0xA0...0xFF: safe.append(scalar)
            default: safe.append("?")
            }
            afterCR = scalar.value == 0x0D
        }
        var result = String(safe)
        for identity in identities.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: identity, with: "<…>")
        }
        return String(String.UnicodeScalarView(result.unicodeScalars.prefix(2048)))
    }

    /// Sends one message and checks the reply: structure before feedback (design §4.3; Formals B.7.6, pp.39–40;
    /// F, pp.115–117). `rejection` maps error codes that are neither PIN failures nor locks.
    private func exchange(_ step: DialogStep,
                          rejection: (([FeedbackCode]) -> FinTSDialogError)? = nil,
                          _ build: (PersonalMessage.Context) throws(FinTSError) -> FinTSMessage)
        async throws(FinTSDialogError) -> Reply {
        // Actor reentrancy: end() may have run while this task waited for a TAN, a confirmation or a sleep.
        // After that, nothing carrying the PIN or a TAN is sent, except the one HKEND from end() itself.
        guard !ended || step == .end else { throw .dialogClosed }
        let number = messageNumber + 1
        let context = PersonalMessage.Context(user: user, pin: pin, security: security, systemID: systemID,
                                              dialogID: dialogID ?? "0", messageNumber: number,
                                              now: environment.now(), timeZone: environment.timeZone,
                                              tanVersion: method.hitansVersion)
        let request: FinTSMessage, wire: Data
        do { request = try build(context); wire = try request.serialized() } catch { throw .invalidRequest(step, error) }
        // Only a message that is actually sent consumes a number; a failed build leaves no gap.
        messageNumber = number
        awaitingReply += 1
        defer {
            awaitingReply -= 1
            if awaitingReply == 0 { idleWaiters.forEach { $0.resume() }; idleWaiters = [] }
        }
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
        // A message still waiting for its reply is checked first: a PIN-failure or lock code there forbids HKEND.
        while awaitingReply > 0 { await withCheckedContinuation { idleWaiters.append($0) } }
        guard dialogID != nil, !endForbidden else { return }
        _ = try? await exchange(.end, PersonalMessage.end)
    }

    public nonisolated var description: String { "PersonalDialog(<redacted>)" }
    public nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
}
