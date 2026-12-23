import Foundation
import Testing
@testable import FinTSKit

/// The first sign-in against the scripted bank: anonymous dialog, method choice, then one synchronisation dialog.
struct LoginTests {
    private static func anonymous(_ methods: [[String]]) -> FakeBank.Step {
        { r in
            var rep = Rep()
            rep.envelope = false
            rep.data = DFx.parameterSegments(methods).map { Datum(ref: nil, segment: $0) }
            return try rep.http(r)
        }
    }
    /// HKEND is answered in the form of its dialog: unencrypted for the anonymous one.
    private static let end: FakeBank.Step = { r in
        var rep = Rep(global: [Code("0100")])
        rep.envelope = r.message.encryptionHeader != nil
        return try rep.http(r)
    }
    private func login(methods: [[String]] = [DFx.decoupledMethod(), DFx.group7("942")], _ steps: [FakeBank.Step],
                       requested: Int? = nil, cancel: Bool = false)
        async -> (access: FinTSAccess?, error: FinTSDialogError?, bank: FakeBank, asked: [Int]) {
        let trace = Trace(), clock = TestClock(), asked = Asked()
        let bank = FakeBank([Self.anonymous(methods)] + steps, end: Self.end, trace: trace)
        let environment = DialogEnvironment(
            send: { try await bank.send($0) }, sleep: { clock.advance(Double($0.components.seconds)) }, confirm: { true },
            readTAN: { try? FinTSTAN(DFx.tan) }, event: { trace.add(.event($0)) }, now: { clock.now() }, timeZone: DFx.zone)
        do {
            let access = try await FinTSLogin.run(
                bankCode: DFx.bankCode, product: DFx.product(), securityFunction: requested,
                credentials: { method in
                    asked.add(method.securityFunction)
                    return cancel ? nil : (try DFx.user(), try FinTSPIN(DFx.pin))
                }, environment: environment)
            return (access, nil, bank, asked.values)
        } catch { return (nil, error as? FinTSDialogError, bank, asked.values) }
    }
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int] = []
        func add(_ value: Int) { lock.withLock { stored.append(value) } }
        var values: [Int] { lock.withLock { stored } }
    }

    @Test func appApprovalYieldsTheAccessWithoutThePIN() async throws {
        let result = await login([DFx.initStep(.required()), DFx.pending(), DFx.approved(syn: DFx.system)])
        let access = try #require(result.access)
        #expect(access == FinTSAccess(bankCode: DFx.bankCode, userID: DFx.userID, customerID: DFx.customerID,
                                      securityFunction: 921, systemID: DFx.system))
        #expect(result.asked == [921])
        #expect(!String(decoding: try JSONEncoder().encode(access), as: UTF8.self).contains(DFx.pin))
        #expect("\(access)" == "FinTSAccess(<redacted>)")
        let sent = await result.bank.sent
        #expect(sent.map(\.isEnd) == [false, true, false, false, false, true])
        // The anonymous dialog never carries an identity or the PIN.
        for request in sent.prefix(2) { #expect(DFx.secrets.dropLast(2).allSatisfy { request.count(of: $0) == 0 }) }
        #expect(sent[2].segment("HKSYN") != nil)
    }

    @Test func aRejectedPINIsSentOnceAndNothingFollows() async {
        let result = await login([DFx.failing([Code("9942")])])
        #expect(result.error == .authenticationFailed("9942"))
        let sent = await result.bank.sent
        #expect(sent.count == 3)
        #expect(sent.reduce(0) { $0 + $1.count(of: DFx.pin) } == 1)
    }

    @Test func thePINIsNotAskedForWithoutASettledMethod() async {
        let none = await login(methods: [DFx.group7("942"), DFx.group7("943")], [])
        #expect(none.error == .methodChoiceRequired([942, 943]))
        let several = await login(methods: [DFx.decoupledMethod("921"), DFx.decoupledMethod("922")], [])
        #expect(several.error == .methodChoiceRequired([921, 922]))
        let unknown = await login([], requested: 999)
        #expect(unknown.error == .methodChoiceRequired([921, 942]))
        for result in [none, several, unknown] {
            #expect(result.asked.isEmpty)
            #expect(await result.bank.total == 2)
        }
    }

    @Test func thePINIsNotAskedForWithAMethodTheDialogWouldRefuse() async {
        let optical = await login(methods: [DFx.decoupledMethod(), DFx.group7("910", dk: "HHDOPT1")], [], requested: 910)
        #expect(optical.error == .scaUnsupported(.optical))
        let medium = await login(methods: [DFx.group7("942", mediumRequired: "2", activeMedia: "2")], [], requested: 942)
        #expect(medium.error == .scaUnsupported(.tanMediumRequired))
        for result in [optical, medium] {
            #expect(result.asked.isEmpty)
            #expect(await result.bank.total == 2)
        }
    }

    @Test func aRequestedMethodIsUsed() async {
        let result = await login([DFx.initStep(.exempt, syn: DFx.system)], requested: 942)
        #expect(result.access?.securityFunction == 942)
        #expect(result.asked == [942])
    }

    @Test func cancellingAtThePINSendsNothingPersonal() async {
        let result = await login([], cancel: true)
        #expect(result.error == .scaCancelled)
        #expect(await result.bank.total == 2)
    }
}
