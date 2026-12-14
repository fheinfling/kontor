// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Smoke tests for decoupled polling and TAN entry; synthetic Testbank values only.
struct PersonalDialogSCASmokeTests {
    typealias Base = PersonalDialogSmokeTests
    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [DialogEvent] = []
        func append(_ event: DialogEvent) { lock.withLock { stored.append(event) } }
        var all: [DialogEvent] { lock.withLock { stored } }
    }

    private static let decoupled = ["921", "2", "TECH", "Decoupled", "", "TestApp", "", "", "", "32", "N", "2", "N",
                                    "0", "0", "N", "N", "00", "0", "N", "", "30", "5", "2", "J", "N"]
    private static func entry(_ dk: String) -> [String] {
        ["942", "2", "TECH", dk, "", "TestSMS", "6", "1", "", "32", "N", "2", "N", "0", "0", "N", "N", "00", "0", "N", ""]
    }

    private func open(_ bank: Base.FakeBank, hitans: Int, method: [String], function: Int, events: Events,
                      confirm: Bool = true, tan: String? = "SNTLTAN1") async throws -> PersonalDialog {
        let parameters = try BankParameters(segments: [
            Base.seg("HIBPA", 3, [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"]]),
            Base.seg("HIPINS", 1, [["1"], ["1"], ["0"], ["5", "20", "6", "", "", "HKSAL", "J"]]),
            Base.seg("HITANS", hitans, [["1"], ["1"], ["0"], ["N", "N", "1"] + method]),
        ])
        let environment = DialogEnvironment(
            send: { try await bank.receive($0) }, sleep: { _ in }, confirm: { confirm },
            readTAN: { tan.flatMap { try? FinTSTAN($0) } }, event: { events.append($0) },
            now: { Date(timeIntervalSince1970: 1_700_000_000) }, timeZone: try #require(TimeZone(secondsFromGMT: 0)))
        return try await PersonalDialog.open(
            user: try FinTSUser(bankCode: "12345678", userID: "TESTUSER1", customerID: "TESTCUST1"),
            pin: try FinTSPIN("SNTLPIN1"), product: try FinTSProduct(id: "TESTPRODUCT", version: "1.0"),
            systemID: "SYSID1", security: try SecuritySetup(securityFunction: function, tanMedium: nil),
            parameters: parameters, environment: environment)
    }
    private static func challenge(_ version: Int, _ codes: [String], process: String = "4") -> [Segment] {
        [Base.feedback("0010")] + codes.map { Base.feedback($0, reference: 5) }
            + [Base.seg("HITAN", version, reference: 5, [[process], [""], ["SNTLREF1"], ["Approve TESTUSER1\r\nnow"]])]
    }

    @Test func decoupledApprovalAfterOnePendingStatus() async throws {
        let events = Events()
        let bank = Base.FakeBank { index, request in
            switch index {
            case 1: Base.reply(request, Self.challenge(7, ["0030", "3955"]))
            case 2: Base.reply(request, [Base.feedback("0010"), Base.feedback("3956", reference: 3),
                                         Base.seg("HITAN", 7, reference: 3, [["S"], [""], ["SNTLREF1"]])])
            case 3: Base.reply(request, [Base.feedback("0020"), Base.seg("HITAN", 7, reference: 3, [["S"], [""], ["SNTLREF1"]]),
                                         Base.seg("HIUPA", 4, [["TESTUSER1"], ["3"], ["0"]])])
            default: Base.reply(request, [Base.feedback("0100")])
            }
        }
        let dialog = try await open(bank, hitans: 7, method: Self.decoupled, function: 921, events: events)
        #expect(await dialog.initializationSegments.map(\.id) == ["HIUPA"])
        #expect(events.all == [.approvalRequested(challenge: "Approve <…> now", automatic: false, limit: 30),
                               .stillPending(statusRequest: 1, limit: 30), .approved])
        await dialog.end()
        #expect(await bank.requests.count == 4)
    }

    @Test func manualCancelEndsTheDialog() async throws {
        let bank = Base.FakeBank { index, request in
            Base.reply(request, index == 1 ? Self.challenge(7, ["0030", "3955"]) : [Base.feedback("0100")])
        }
        await #expect(throws: FinTSDialogError.scaCancelled) {
            try await open(bank, hitans: 7, method: Self.decoupled, function: 921, events: Events(), confirm: false)
        }
        #expect(await bank.bodies.map(\.id).filter { $0 == "HKEND" || $0 == "HKTAN" }.count == 2)
    }

    @Test func tanEntryWithHKTANSix() async throws {
        let events = Events()
        let bank = Base.FakeBank { index, request in
            switch index {
            case 1: Base.reply(request, Self.challenge(6, ["0030"]))
            case 2: Base.reply(request, [Base.feedback("0020"), Base.seg("HITAN", 6, reference: 3, [["2"], [""], ["SNTLREF1"]])])
            default: Base.reply(request, [Base.feedback("0100")])
            }
        }
        let dialog = try await open(bank, hitans: 6, method: Self.entry("mobileTAN"), function: 942, events: events)
        #expect(events.all == [.tanRequested(challenge: "Approve <…> now"), .approved])
        let requests = await bank.requests
        #expect(requests.count == 2)
        #expect(requests.flatMap(\.segments).filter { $0.id == "HKTAN" }.map(\.version) == [6, 6])
        #expect(requests.map { $0.segments.last?.elements.last?.count } == [1, 2])
        await dialog.end()
    }

    @Test func rejectedTANIsNeverResent() async throws {
        let bank = Base.FakeBank { index, request in
            switch index {
            case 1: Base.reply(request, Self.challenge(6, ["0030"]))
            case 2: Base.reply(request, [Base.feedback("9050"), Base.feedback("9941", reference: 3)])
            default: Base.reply(request, [Base.feedback("0100")])
            }
        }
        await #expect(throws: FinTSDialogError.tanRejected([FeedbackCode(step: .initialization, code: "9050", segment: nil),
                                                             FeedbackCode(step: .initialization, code: "9941", segment: "HKTAN")])) {
            try await open(bank, hitans: 6, method: Self.entry("mobileTAN"), function: 942, events: Events())
        }
        #expect(await bank.bodies.map(\.id) == ["HNSHK", "HKIDN", "HKVVB", "HKTAN", "HNSHA",
                                                "HNSHK", "HKTAN", "HNSHA", "HNSHK", "HKEND", "HNSHA"])
    }

    @Test func opticalMethodSendsNothing() async throws {
        let bank = Base.FakeBank { _, request in Base.reply(request, [Base.feedback("0100")]) }
        await #expect(throws: FinTSDialogError.scaUnsupported(.optical)) {
            try await open(bank, hitans: 6, method: Self.entry("HHDUC"), function: 942, events: Events())
        }
        #expect(await bank.requests.isEmpty)
    }

    @Test func displaySafeRules() {
        let text = "a\u{0}b\u{7F}c\u{85}d\r\ne\rf\ng\u{20AC}h SYSID1 TESTUSER1X TESTUSER1"
        #expect(PersonalDialog.displaySafe(text, scrubbing: ["TESTUSER1", "TESTUSER1X", "SYSID1"])
                == "a?b?c?d e f g?h <…> <…> <…>")
        #expect(PersonalDialog.displaySafe(String(repeating: "x", count: 3000), scrubbing: []).count == 2048)
    }
}
