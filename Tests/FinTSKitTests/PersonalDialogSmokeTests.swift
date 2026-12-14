// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Smoke tests for the personal dialog with a scripted fake bank; synthetic Testbank values only.
struct PersonalDialogSmokeTests {
    /// Records each request and answers from a script indexed by request number.
    actor FakeBank {
        var requests: [FinTSMessage] = []
        let script: @Sendable (Int, FinTSMessage) -> Data
        init(_ script: @escaping @Sendable (Int, FinTSMessage) -> Data) { self.script = script }
        func receive(_ body: Data) throws -> Data {
            let request = try FinTSMessage(parsing: try FinTSHTTPBody.decode(body))
            requests.append(request)
            return script(requests.count, request)
        }
        var bodies: [Segment] { requests.flatMap { $0.segments } }
    }

    static func seg(_ id: String, _ version: Int, reference: Int? = nil, _ elements: [[String]]) -> Segment {
        Segment(id: id, number: 0, version: version, reference: reference, elements: elements.map { $0.map(Field.text) })
    }
    static func feedback(_ code: String, reference: Int? = nil, _ parameters: [String] = []) -> Segment {
        seg(reference == nil ? "HIRMG" : "HIRMS", 2, reference: reference, [[code, "", "SNTL-TEXT"] + parameters])
    }
    /// An enveloped reply to `request` in dialog DLG1.
    static func reply(_ request: FinTSMessage, _ segments: [Segment], dialog: String = "DLG1") -> Data {
        let envelope = seg("HNVSK", 3, [["PIN", "2"]])
        let message = FinTSMessage(dialogID: dialog, messageNumber: request.messageNumber,
                                   reference: MessageReference(dialogID: dialog, messageNumber: request.messageNumber),
                                   encryptionHeader: envelope, segments: segments)
        return FinTSHTTPBody.encode((try? message.serialized()) ?? Data())
    }
    static let exempt = [feedback("0010"), feedback("3076", reference: 5), feedback("3920", reference: 4, ["921", "942"]),
                         seg("HITAN", 7, reference: 5, [["4"], [""], ["noref"], ["nochallenge"]]),
                         seg("HIUPA", 4, [["TESTUSER1"], ["3"], ["0"]])]

    private func parameters() throws -> BankParameters {
        let method = ["921", "2", "TECH", "Decoupled", "", "TestApp", "", "", "", "32", "N", "2", "N", "0", "0",
                      "N", "N", "00", "0", "N", "", "30", "5", "2", "J", "J"]
        return try BankParameters(segments: [
            Self.seg("HIBPA", 3, [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"]]),
            Self.seg("HIPINS", 1, [["1"], ["1"], ["0"], ["5", "20", "6", "", "", "HKSAL", "N", "HKKAZ", "J"]]),
            Self.seg("HITANS", 7, [["1"], ["1"], ["0"], ["N", "N", "1"] + method]),
        ])
    }
    private func open(_ bank: FakeBank) async throws -> PersonalDialog {
        let environment = DialogEnvironment(
            send: { try await bank.receive($0) }, sleep: { _ in }, confirm: { true }, readTAN: { nil }, event: { _ in },
            now: { Date(timeIntervalSince1970: 1_700_000_000) }, timeZone: try #require(TimeZone(secondsFromGMT: 0)))
        return try await PersonalDialog.open(
            user: try FinTSUser(bankCode: "12345678", userID: "TESTUSER1", customerID: "TESTCUST1"),
            pin: try FinTSPIN("SNTLPIN1"), product: try FinTSProduct(id: "TESTPRODUCT", version: "1.0"),
            systemID: "SYSID1", security: try SecuritySetup(securityFunction: 921, tanMedium: nil),
            parameters: try parameters(), environment: environment)
    }
    private func failure(_ bank: FakeBank) async -> FinTSDialogError? {
        do { _ = try await open(bank); return nil } catch let error as FinTSDialogError { return error } catch { return nil }
    }

    @Test func exemptInitOpensAndEndsOnce() async throws {
        let bank = FakeBank { index, request in
            Self.reply(request, index == 1 ? Self.exempt : [Self.feedback("0100")])
        }
        let dialog = try await open(bank)
        #expect(await dialog.allowedSecurityFunctions == [921, 942])
        #expect(await dialog.initializationSegments.map(\.id) == ["HIUPA"])
        await dialog.end()
        await dialog.end()
        #expect(await bank.requests.count == 2)
        #expect(await bank.bodies.filter { $0.id == "HKEND" }.count == 1)
    }

    @Test func pinFailureSendsNoEnd() async throws {
        let bank = FakeBank { _, request in Self.reply(request, [Self.feedback("9942")]) }
        #expect(await failure(bank) == .authenticationFailed("9942"))
        #expect(await bank.requests.count == 1)
    }

    @Test func approvalRequiredFailsClosedWithEnd() async throws {
        let bank = FakeBank { index, request in
            Self.reply(request, index == 1
                ? [Self.feedback("0010"), Self.feedback("0030", reference: 5),
                   Self.seg("HITAN", 7, reference: 5, [["4"], [""], ["SNTLREF1"], ["SNTL-CHALLENGE"]])]
                : [Self.feedback("0100")])
        }
        #expect(await failure(bank) == .scaUnsupported(.tanEntry))
        #expect(await bank.bodies.map(\.id).filter { $0 == "HKEND" }.count == 1)
    }

    @Test func methodOutsideThe3920ListIsRefused() async throws {
        let bank = FakeBank { index, request in
            Self.reply(request, index == 1
                ? [Self.feedback("0010"), Self.feedback("3920", reference: 4, ["942"])] : [Self.feedback("0100")])
        }
        #expect(await failure(bank) == .methodNotAllowed([942]))
        #expect(await bank.requests.count == 2)
    }

    @Test func ordersAreReadOnlyAndCarryTheContinuation() async throws {
        let bank = FakeBank { index, request in
            switch index {
            case 1: Self.reply(request, Self.exempt)
            case 2: Self.reply(request, [Self.feedback("0010"), Self.feedback("3040", reference: 3, ["SNTLTOKEN1"]),
                                         Self.seg("HISAL", 7, [["1"]])])
            default: Self.reply(request, [Self.feedback("0100")])
            }
        }
        let dialog = try await open(bank)
        await #expect(throws: FinTSDialogError.notReadOnly("HKCCS")) {
            try await dialog.order(Self.seg("HKCCS", 1, [["1"]]))
        }
        let reply = try await dialog.order(Self.seg("HKSAL", 7, [["1"]]))
        #expect(reply.segments.map(\.id) == ["HISAL"])
        #expect(reply.continuation == "SNTLTOKEN1")
        // HIPINS marks HKSAL as not TAN-required, so no HKTAN follows the order.
        #expect(await bank.requests[1].segments.map(\.id) == ["HNSHK", "HKSAL", "HNSHA"])
    }

    @Test func bankEndedDialogSendsNothingMore() async throws {
        let bank = FakeBank { index, request in
            Self.reply(request, index == 1 ? Self.exempt : [Self.feedback("9800"), Self.feedback("9010", reference: 3)])
        }
        let dialog = try await open(bank)
        await #expect(throws: FinTSDialogError.self) { try await dialog.order(Self.seg("HKSAL", 7, [["1"]])) }
        await #expect(throws: FinTSDialogError.dialogClosed) { try await dialog.order(Self.seg("HKSAL", 7, [["1"]])) }
        await dialog.end()
        #expect(await bank.requests.count == 2)
    }
}
