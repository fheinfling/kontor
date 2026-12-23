// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Fixtures for the personal dialog tests: a scripted fake bank that records every request, a deterministic clock,
/// a shared trace of events/sleeps/confirms, and bank replies built as enveloped messages with the production
/// serializer. Layouts: Formals B.7 pp.32-36 (HIRMG/HIRMS), B.7.6 pp.39-40 (abort), C.3 pp.49-56 (init),
/// C.8 pp.74-78 (HKSYN/HISYN), F pp.115-117; PIN/TAN B.4.3 pp.51-56, B.5.2 pp.61-68 (HITAN), B.9 pp.77-79.
/// Synthetic Testbank values only: no real bank, user or product identifies anything.

// MARK: shared values

enum DFx {
    static let bankCode = "12345678", userID = "TESTUSER1", customerID = "TESTCUST1"
    static let pin = "SNTLPIN1", tan = "SNTLTAN1"
    static let system = "SNTLSYS01", dialog = "SNTLDLG01", reference = "SNTLREF01", productID = "TESTPRODUCT"
    static let bpdVersion = 7
    static let start = Date(timeIntervalSince1970: 1_700_000_000)
    static let zone = TimeZone(secondsFromGMT: 7200) ?? .gmt
    static let secrets = [pin, tan, userID, customerID, system, dialog, reference]

    static func user() throws -> FinTSUser { try FinTSUser(bankCode: bankCode, userID: userID, customerID: customerID) }
    static func product() throws -> FinTSProduct { try FinTSProduct(id: productID, version: "1.0") }
}

// MARK: trace, clock, queues

enum TraceEntry: Equatable, Sendable {
    case event(DialogEvent), sleep(Int), confirm, readTAN, send(Int, [String])
}

final class Trace: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [TraceEntry] = []
    func add(_ entry: TraceEntry) { lock.lock(); storage.append(entry); lock.unlock() }
    var entries: [TraceEntry] { lock.lock(); defer { lock.unlock() }; return storage }
    var events: [DialogEvent] { entries.compactMap { if case .event(let event) = $0 { event } else { nil } } }
    var sleeps: [Int] { entries.compactMap { if case .sleep(let seconds) = $0 { seconds } else { nil } } }
    var confirms: Int { entries.filter { $0 == .confirm }.count }
    var tanReads: Int { entries.filter { $0 == .readTAN }.count }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return DFx.start.addingTimeInterval(offset) }
    func advance(_ seconds: TimeInterval) { lock.lock(); offset += seconds; lock.unlock() }
}

final class Queue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T]
    init(_ items: [T]) { self.items = items }
    func next() -> T? { lock.lock(); defer { lock.unlock() }; return items.isEmpty ? nil : items.removeFirst() }
}

// MARK: the fake bank

enum BankFailure: Error { case transport, scriptExhausted, malformedRequest }

/// One request as the bank saw it: the raw wire plus the parsed envelope contents.
struct Sent: Sendable {
    let wire: Data
    let message: FinTSMessage
    var ids: [String] { message.segments.map(\.id) }
    var number: Int { message.messageNumber }
    var dialogID: String { message.dialogID }
    var isEnd: Bool { ids.contains("HKEND") }
    func segment(_ id: String) -> Segment? { message.segments.first { $0.id == id } }
    func number(of id: String) -> Int? { segment(id)?.number }
    func count(of text: String) -> Int {
        let bytes = [UInt8](wire), pattern = text.unicodeScalars.map { UInt8($0.value) }
        guard !pattern.isEmpty, bytes.count >= pattern.count else { return 0 }
        return (0...(bytes.count - pattern.count)).filter { Array(bytes[$0..<$0 + pattern.count]) == pattern }.count
    }
    /// HNSHA DE4: the PIN and, only in the TAN submission, the TAN.
    var userSignature: [Field] { message.segments.last(where: { $0.id == "HNSHA" })?.elements.dropFirst(2).first ?? [] }
}

actor FakeBank {
    typealias Step = @Sendable (Sent) throws -> Data
    private var steps: [Step]
    private let endStep: Step
    private let trace: Trace
    private(set) var sent: [Sent] = []

    init(_ steps: [Step], end: @escaping Step = { try Rep(global: [Code("0100", "Dialog beendet")]).http($0) },
         trace: Trace) {
        self.steps = steps; self.endStep = end; self.trace = trace
    }
    func send(_ body: Data) throws -> Data {
        guard let raw = Data(base64Encoded: body), let message = try? FinTSMessage(parsing: raw)
        else { throw BankFailure.malformedRequest }
        let request = Sent(wire: raw, message: message)
        sent.append(request)
        trace.add(.send(request.number, request.ids))
        let step: Step
        if request.isEnd { step = endStep } else {
            guard !steps.isEmpty else { throw BankFailure.scriptExhausted }
            step = steps.removeFirst()
        }
        return try step(request)
    }
    var total: Int { sent.count }
    var endCount: Int { sent.filter(\.isEnd).count }
    var orderCount: Int { sent.count - endCount }
}

// MARK: reply construction

struct Code: Sendable {
    let code: String, text: String, params: [String]
    init(_ code: String, _ text: String = "Synthetic feedback", _ params: [String] = []) {
        self.code = code; self.text = text; self.params = params
    }
}
/// A bank data segment; `ref` names the request segment it answers (header DE4), by segment ID.
struct Datum: Sendable { let ref: String?; let segment: Segment }

struct Rep: Sendable {
    enum Ref: Sendable { case matching, none, explicit(String, Int) }
    var dialogID: String?
    var number: Int?
    var reference = Ref.matching
    var envelope = true
    var global = [Code("0010")]
    var feedback: [(String, [Code])] = []
    var data: [Datum] = []
    var bankSecurity = false

    func message(_ r: Sent) -> FinTSMessage {
        let dialog = dialogID ?? (r.dialogID == "0" ? DFx.dialog : r.dialogID)
        let ref: MessageReference? = switch reference {
        case .matching: MessageReference(dialogID: dialog, messageNumber: r.number)
        case .none: nil
        case .explicit(let id, let number): MessageReference(dialogID: id, messageNumber: number)
        }
        func feedbackSegment(_ id: String, _ codes: [Code], reference: Int?) -> Segment {
            Segment(id: id, number: 0, version: 2, reference: reference, elements: codes.map {
                [.text($0.code), .text(""), .text($0.text)] + $0.params.map(Field.text)
            })
        }
        var body = [feedbackSegment("HIRMG", global, reference: nil)]
        body += feedback.map { feedbackSegment("HIRMS", $0.1, reference: r.number(of: $0.0) ?? 999) }
        body += data.map { datum in
            var segment = datum.segment
            segment.reference = datum.ref.flatMap { r.number(of: $0) }
            return segment
        }
        if bankSecurity {
            body.insert(Segment(id: "HNSHK", number: 0, version: 4, elements: [[.text("garbage")]]), at: 0)
            body.append(Segment(id: "HNSHA", number: 0, version: 2, elements: [[.text("garbage")]]))
        }
        return FinTSMessage(dialogID: dialog, messageNumber: number ?? r.number, reference: ref,
                            encryptionHeader: envelope ? DFx.bankEnvelope : nil, segments: body)
    }
    func http(_ r: Sent) throws -> Data { FinTSHTTPBody.encode(try message(r).serialized()) }
}

extension DFx {
    static let bankEnvelope = Segment(id: "HNVSK", number: 998, version: 3, elements: [
        [.text("PIN"), .text("1")], [.text("998")], [.text("1")], [.text("2"), .text(""), .text("0")],
        [.text("1"), .text("20231115"), .text("001320")],
        [.text("2"), .text("2"), .text("13"), .binary(Data(count: 8)), .text("5"), .text("1")],
        [.text("280"), .text(bankCode), .text("kundensystem"), .text("V"), .text("0"), .text("0")], [.text("0")]
    ])
    static func seg(_ id: String, _ version: Int, _ elements: [[String]]) -> Segment {
        Segment(id: id, number: 0, version: version, elements: elements.map { $0.map(Field.text) })
    }
    static let upd = seg("HIUPA", 4, [["SNTL-UPA"]])
    static let balance = seg("HISAL", 7, [["SNTL-BALANCE"]])
    static let statements = seg("HIKAZ", 7, [["SNTL-STATEMENTS"]])
    static func hisyn(_ id: String, version: Int = 4) -> Datum { Datum(ref: "HKSYN", segment: seg("HISYN", version, [[id]])) }

    /// HITAN DE2 process, DE3 hash, DE4 Auftragsreferenz, DE5 challenge, DE6 HHD_UC (binary).
    static func hitan(_ process: String, ref: String?, challenge: String? = "nochallenge", version: Int = 7,
                      hhduc: Data? = nil) -> Datum {
        var elements: [[Field]] = [[.text(process)], [.text("")], [.text(ref ?? "")], [.text(challenge ?? "")]]
        if let hhduc { elements.append([.binary(hhduc)]) }
        return Datum(ref: "HKTAN", segment: Segment(id: "HITAN", number: 0, version: version, elements: elements))
    }

    enum SCA {
        case exempt                                   // 3076 + dummy HITAN
        case noref                                    // dummy HITAN only
        case norefWith0030                            // 0030 but the dummy reference
        case exemptWithReference                      // 3076 but a real reference
        case required(ref: String = DFx.reference, challenge: String? = "Bitte in der App freigeben",
                      with3955: Bool = true, push: Bool = false)
        case requiredNoHITAN                          // 0030 + 3955, no HITAN
        case none                                     // no TAN codes at all, real reference
    }
    static func scaParts(_ sca: SCA, version: Int = 7) -> (codes: [Code], data: [Datum]) {
        switch sca {
        case .exempt: ([Code("3076", "Keine starke Authentifizierung erforderlich")], [hitan("4", ref: "noref", version: version)])
        case .noref: ([], [hitan("4", ref: "noref", version: version)])
        case .norefWith0030: ([Code("0030", "Auftrag empfangen")], [hitan("4", ref: "noref", version: version)])
        case .exemptWithReference: ([Code("3076", "Keine starke Authentifizierung erforderlich")],
                                    [hitan("4", ref: reference, challenge: "x", version: version)])
        case .required(let ref, let challenge, let with3955, let push):
            ([Code("0030", "Auftrag empfangen, Freigabe erforderlich")]
                + (with3955 ? [Code("3955", "Sicherheitsfreigabe erfolgt ueber anderen Kanal")] : [])
                + (push ? [Code("3957", "Auf Push Nachricht warten")] : []),
             [hitan("4", ref: ref, challenge: challenge, version: version)])
        case .requiredNoHITAN: ([Code("0030"), Code("3955")], [])
        case .none: ([], [hitan("4", ref: reference, challenge: "x", version: version)])
        }
    }

    typealias Edit = @Sendable (inout Rep) -> Void
    /// Reply 1: HIRMG 0010; HIRMS to HKVVB with 0020 and optionally 3920; HIRMS to HKTAN; HITAN; data.
    static func initStep(_ sca: SCA = .exempt, allowed: [String]? = nil, data: [Segment]? = nil, syn: String? = nil,
                         version: Int = 7, edit: @escaping Edit = { _ in }) -> FakeBank.Step {
        { r in
            let parts = scaParts(sca, version: version)
            var rep = Rep()
            var vvb = [Code("0020", "Dialoginitialisierung erfolgreich")]
            if let allowed { vvb.append(Code("3920", "Zugelassene Verfahren", allowed)) }
            rep.feedback = [("HKVVB", vvb)]
            if !parts.codes.isEmpty { rep.feedback.append(("HKTAN", parts.codes)) }
            rep.data = parts.data + (data ?? [upd]).map { Datum(ref: nil, segment: $0) } + (syn.map { [hisyn($0)] } ?? [])
            edit(&rep)
            return try rep.http(r)
        }
    }
    /// Reply to an order (default HKSAL).
    static func orderStep(_ sca: SCA = .exempt, id: String = "HKSAL", data: [Segment]? = nil,
                          codes: [Code] = [Code("0020", "Auftrag ausgefuehrt")], noTAN: Bool = false,
                          version: Int = 7, edit: @escaping Edit = { _ in }) -> FakeBank.Step {
        { r in
            let parts = scaParts(sca, version: version)
            var rep = Rep()
            rep.feedback = [(id, codes)]
            if !noTAN {
                if !parts.codes.isEmpty { rep.feedback.append(("HKTAN", parts.codes)) }
                rep.data = parts.data
            }
            rep.data += (data ?? [balance]).map { Datum(ref: id, segment: $0) }
            edit(&rep)
            return try rep.http(r)
        }
    }
    /// Reply to HKTAN process S (status) or 2 (TAN submission).
    static func tanStep(_ process: String, codes: [Code], ref: String? = DFx.reference, challenge: String? = "nochallenge",
                        data: [Segment] = [], syn: String? = nil, version: Int = 7, omitHITAN: Bool = false,
                        edit: @escaping Edit = { _ in }) -> FakeBank.Step {
        { r in
            var rep = Rep()
            rep.feedback = [("HKTAN", codes)]
            if !omitHITAN { rep.data = [hitan(process, ref: ref, challenge: challenge, version: version)] }
            rep.data += data.map { Datum(ref: nil, segment: $0) } + (syn.map { [hisyn($0)] } ?? [])
            edit(&rep)
            return try rep.http(r)
        }
    }
    static func pending(challenge: String? = "nochallenge", extra: [Code] = []) -> FakeBank.Step {
        tanStep("S", codes: [Code("3956", "Starke Kundenauthentifizierung noch ausstehend")] + extra, challenge: challenge)
    }
    static func approved(data: [Segment] = [upd], syn: String? = nil, edit: @escaping Edit = { _ in }) -> FakeBank.Step {
        tanStep("S", codes: [Code("0020", "Auftrag ausgefuehrt"), Code("0900", "Sicherheitsfreigabe gueltig")],
                data: data, syn: syn, edit: edit)
    }
    static func submitted(data: [Segment] = [upd], version: Int = 7, edit: @escaping Edit = { _ in }) -> FakeBank.Step {
        tanStep("2", codes: [Code("0020", "Auftrag ausgefuehrt"), Code("0900", "TAN gueltig")], data: data,
                version: version, edit: edit)
    }
    /// A reply carrying only the given feedback in HIRMG (and optionally HIRMS to a request segment).
    static func failing(_ codes: [Code], on segment: String? = nil, edit: @escaping Edit = { _ in }) -> FakeBank.Step {
        { r in
            var rep = Rep()
            if let segment { rep.feedback = [(segment, codes)] } else { rep.global = codes }
            edit(&rep)
            return try rep.http(r)
        }
    }
    /// Abort message: no envelope, HIRMG only (Formals B.7.6, pp.39-40).
    static func abort(_ codes: [Code] = [Code("9010", "Nachricht abgebrochen")], dialog: String = "unbekannt",
                      number: Int? = 1, withHIRMS: Bool = false, extraSegment: Bool = false) -> FakeBank.Step {
        { r in
            var rep = Rep()
            rep.envelope = false; rep.dialogID = dialog; rep.number = number; rep.global = codes
            if withHIRMS { rep.feedback = [("HKIDN", [Code("0010")])] }
            if extraSegment { rep.data = [Datum(ref: nil, segment: seg("HIKIM", 2, [["SNTL"]]))] }
            return try rep.http(r)
        }
    }
    static let transportFailure: FakeBank.Step = { _ in throw BankFailure.transport }
}

// MARK: bank parameters (BPD)

extension DFx {
    /// One v6 method group: 21 components. One v7 group: 26 components, fields 22...26 = `decoupled`.
    static func group6(_ sf: String, dk: String = "mobileTAN", name: String = "TestTAN", mediumRequired: String = "0",
                       activeMedia: String = "") -> [String] {
        [sf, "2", "SNTL-TECH-\(sf)", dk, "", name, "6", "1", "SNTL-RETURN", "32", "N", "2", "N", "0", "0", "N", "N", "00",
         mediumRequired, "N", activeMedia]
    }
    static func group7(_ sf: String, dk: String = "mobileTAN", name: String = "TestTAN", mediumRequired: String = "0",
                       activeMedia: String = "", decoupled: [String] = ["", "", "", "", ""]) -> [String] {
        let isDecoupled = dk == "Decoupled" || dk == "DecoupledPush"
        return [sf, "2", "SNTL-TECH-\(sf)", dk, "", name, isDecoupled ? "" : "6", isDecoupled ? "" : "1", "SNTL-RETURN",
                "32", "N", "2", "N", "0", "0", "N", "N", "00", mediumRequired, "N", activeMedia] + decoupled
    }
    /// Decoupled fields 22...26: maximum status requests, first wait, next wait, manual confirmation, automatic polling.
    static func decoupledMethod(_ sf: String = "921", max: String = "30", first: String = "5", next: String = "2",
                                manual: String = "J", automatic: String = "J") -> [String] {
        group7(sf, dk: "Decoupled", name: "TestApp", decoupled: [max, first, next, manual, automatic])
    }
    static let defaultPairs = ["HKSAL", "J", "HKKAZ", "J", "HKTAN", "J"]

    static func parameters(_ methods: [[String]], version: Int = 7, pins: Bool = true, minPIN: String = "5",
                           maxPIN: String = "20", pairs: [String]? = nil) throws -> BankParameters {
        try BankParameters(segments: parameterSegments(methods, version: version, pins: pins, minPIN: minPIN,
                                                       maxPIN: maxPIN, pairs: pairs))
    }
    static func parameterSegments(_ methods: [[String]], version: Int = 7, pins: Bool = true, minPIN: String = "5",
                                  maxPIN: String = "20", pairs: [String]? = nil) -> [Segment] {
        var segments = [seg("HIBPA", 3, [[String(bpdVersion)], ["280", bankCode], ["Testbank"], ["1"], ["1"], ["300"],
                                          ["1024"], ["60"], ["300"]])]
        segments[0].number = 2
        var components = ["N", "N", "1"]
        for method in methods { components += method }
        var tans = seg("HITANS", version, [["1"], ["1"], ["0"], components])
        tans.number = 8
        segments.append(tans)
        if pins {
            var hipins = seg("HIPINS", 1, [["1"], ["1"], ["0"],
                                           [minPIN, maxPIN, "6", "SNTL-USER-LABEL", "SNTL-CUST-LABEL"] + (pairs ?? defaultPairs)])
            hipins.number = 5
            segments.append(hipins)
        }
        return segments
    }
    static func decoupledBPD(max: String = "30", first: String = "5", next: String = "2", manual: String = "J",
                             automatic: String = "J") throws -> BankParameters {
        try parameters([decoupledMethod(max: max, first: first, next: next, manual: manual, automatic: automatic),
                        group7("923", dk: "mobileTAN", name: "TestSMS")])
    }
    static func entryBPD(dk: String = "mobileTAN", version: Int = 7, mediumRequired: String = "0",
                         activeMedia: String = "") throws -> BankParameters {
        let method = version == 7 ? group7("923", dk: dk, mediumRequired: mediumRequired, activeMedia: activeMedia)
                                  : group6("923", dk: dk, mediumRequired: mediumRequired, activeMedia: activeMedia)
        return try parameters([method], version: version)
    }
}

// MARK: the rig

enum Outcome {}
extension Result {
    var value: Success? { if case .success(let value) = self { value } else { nil } }
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}

final class Hooks: @unchecked Sendable {
    var whileReadingTAN: (@Sendable () async -> Void)?
    var whileConfirming: (@Sendable () async -> Void)?
    var whileSending: (@Sendable () async -> Void)?
}

final class Rig: @unchecked Sendable {
    let trace = Trace(), clock = TestClock()
    let bank: FakeBank
    private let confirms: Queue<Bool>, tans: Queue<String?>
    /// Seconds the injected clock advances for each `confirm()` (a user who takes their time).
    var confirmDelay: TimeInterval = 0
    /// Code run inside `readTAN()` / `confirm()` while the dialog is suspended there (actor reentrancy tests).
    let hooks = Hooks()

    init(_ steps: [FakeBank.Step], end: FakeBank.Step? = nil, confirms: [Bool] = [], tans: [String?] = []) {
        let trace = self.trace
        bank = end.map { FakeBank(steps, end: $0, trace: trace) } ?? FakeBank(steps, trace: trace)
        self.confirms = Queue(confirms); self.tans = Queue(tans)
    }

    func environment() -> DialogEnvironment {
        let trace = self.trace, clock = self.clock, bank = self.bank, confirms = self.confirms, tans = self.tans
        let delay = confirmDelay, hooks = self.hooks
        return DialogEnvironment(
            send: { body in
                await hooks.whileSending?()
                return try await bank.send(body)
            },
            sleep: { duration in
                let seconds = Int(duration.components.seconds)
                trace.add(.sleep(seconds)); clock.advance(TimeInterval(seconds))
            },
            confirm: {
                trace.add(.confirm); clock.advance(delay)
                await hooks.whileConfirming?()
                return confirms.next() ?? true
            },
            readTAN: {
                trace.add(.readTAN)
                await hooks.whileReadingTAN?()
                guard let entry = tans.next(), let text = entry else { return nil }
                return try? FinTSTAN(text)
            },
            event: { trace.add(.event($0)) },
            now: { clock.now() },
            timeZone: DFx.zone)
    }

    func open(_ parameters: BankParameters, sf: Int = 921, medium: String? = nil, pin: String = DFx.pin,
              system: String = DFx.system) async throws -> Result<PersonalDialog, FinTSDialogError> {
        let user = try DFx.user(), secret = try FinTSPIN(pin), security = try SecuritySetup(securityFunction: sf, tanMedium: medium)
        let product = try DFx.product(), environment = environment()
        do {
            return .success(try await PersonalDialog.open(user: user, pin: secret, product: product, systemID: system,
                                                          security: security, parameters: parameters, environment: environment))
        } catch { return .failure(error) }
    }

    func synchronize(_ parameters: BankParameters, sf: Int = 921, medium: String? = nil,
                     pin: String = DFx.pin) async throws -> Result<SynchronizationResult, FinTSDialogError> {
        let user = try DFx.user(), secret = try FinTSPIN(pin), security = try SecuritySetup(securityFunction: sf, tanMedium: medium)
        let product = try DFx.product(), environment = environment()
        do {
            return .success(try await PersonalDialog.synchronize(user: user, pin: secret, product: product, security: security,
                                                                 parameters: parameters, environment: environment))
        } catch { return .failure(error) }
    }

    func sent() async -> [Sent] { await bank.sent }
    func counts() async -> (total: Int, ends: Int, others: Int) {
        let all = await bank.sent
        return (all.count, all.filter(\.isEnd).count, all.filter { !$0.isEnd }.count)
    }
}

func order(_ dialog: PersonalDialog, _ segment: Segment) async -> Result<OrderReply, FinTSDialogError> {
    do { return .success(try await dialog.order(segment)) } catch { return .failure(error) }
}
func saldo(version: Int = 7) -> Segment {
    Segment(id: "HKSAL", number: 0, version: version,
            elements: [[.text("1234567890"), .text(""), .text("280"), .text(DFx.bankCode)], [.text("N")]])
}
func statementsRequest() -> Segment {
    Segment(id: "HKKAZ", number: 0, version: 7,
            elements: [[.text("1234567890"), .text(""), .text("280"), .text(DFx.bankCode)], [.text("N")]])
}

/// Shorthand for typed-throw outcomes.
func dialogError<T>(_ result: Result<T, FinTSDialogError>) -> FinTSDialogError? { result.failure }
func violation(_ error: FinTSDialogError?) -> (DialogStep, ResponseViolation)? {
    if case .unexpectedResponse(let step, let violation)? = error { return (step, violation) }
    return nil
}
func allText(_ error: FinTSDialogError?) -> String {
    guard let error else { return "" }
    var dumped = ""
    dump(error, to: &dumped)
    return [String(describing: error), String(reflecting: error), dumped].joined(separator: "\n")
}
func allText(_ events: [DialogEvent]) -> String {
    events.map { event in
        var dumped = ""
        dump(event, to: &dumped)
        return [String(describing: event), String(reflecting: event), dumped].joined(separator: "\n")
    }.joined(separator: "\n")
}

/// Replaces `placeholder` in the base64 body by raw bytes of the same length (text the serializer refuses to write,
/// such as C0 and C1 controls, arrives on the wire like this).
func patched(_ body: Data, placeholder: String, with bytes: [UInt8]) -> Data {
    guard var raw = Data(base64Encoded: body) else { return body }
    let pattern = Data(placeholder.utf8)
    precondition(pattern.count == bytes.count)
    if let range = raw.range(of: pattern) { raw.replaceSubrange(range, with: bytes) }
    return raw.base64EncodedData()
}
