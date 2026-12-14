// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// PR 3c-2, TAN entry (non-decoupled two-step; PIN/TAN B.4.3.3 pp.51-53, B.5.2 pp.61-68, B.9.7 p.79),
/// the display-safe challenge (design §9) and sentinel hygiene.
struct PersonalDialogTANEntryTests {
    private let challengeText = "Bitte TAN eingeben"

    // MARK: happy path

    @Test func tanEntryRunsRequestReadSubmitApprove() async throws {
        let rig = Rig([DFx.initStep(.required(challenge: challengeText, with3955: false)), DFx.submitted()], tans: [DFx.tan])
        let dialog = try #require(try await rig.open(try DFx.entryBPD(), sf: 923).value)
        #expect(rig.trace.events == [.tanRequested(challenge: challengeText), .approved])
        #expect(rig.trace.tanReads == 1 && rig.trace.confirms == 0 && rig.trace.sleeps.isEmpty)
        let all = await rig.sent()
        #expect(all.count == 2)
        let submit = all[1]
        #expect(submit.ids == ["HNSHK", "HKTAN", "HNSHA"])
        #expect(submit.dialogID == DFx.dialog && submit.number == 2)
        let tan = try #require(submit.segment("HKTAN"))
        #expect(tan.version == 7)
        #expect(tan.field(2) == .text("2") && tan.field(3) == .text("") && tan.field(4) == .text("")
                && tan.field(5) == .text("") && tan.field(6) == .text(DFx.reference) && tan.field(7) == .text("N"))
        #expect(submit.userSignature == [.text(DFx.pin), .text(DFx.tan)])
        #expect(submit.count(of: DFx.tan) == 1 && submit.count(of: DFx.pin) == 1)
        #expect(all[0].count(of: DFx.tan) == 0)
        #expect(await dialog.initializationSegments.map(\.id).contains("HIUPA"))
        await dialog.end()
        let end = try #require(await rig.sent().last)
        #expect(end.isEnd && end.userSignature == [.text(DFx.pin)] && end.count(of: DFx.tan) == 0)
        #expect(await rig.counts().total == 3)
    }

    @Test func noMessageButTheSubmissionCarriesAColonInItsSignature() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false)), DFx.submitted(), DFx.orderStep(.exempt)], tans: [DFx.tan])
        let dialog = try #require(try await rig.open(try DFx.entryBPD(), sf: 923).value)
        _ = await order(dialog, saldo())
        await dialog.end()
        let all = await rig.sent()
        #expect(all.map { $0.userSignature.count } == [1, 2, 1, 1])
        #expect(all.map { $0.count(of: DFx.tan) } == [0, 1, 0, 0])
    }

    @Test func versionSixBanksGetHKTANVersionSixWithTheSameFieldPositions() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false), version: 6), DFx.submitted(version: 6)], tans: [DFx.tan])
        let dialog = try #require(try await rig.open(try DFx.entryBPD(version: 6), sf: 923).value)
        let all = await rig.sent()
        #expect(all[0].segment("HKTAN")?.version == 6)
        let tan = try #require(all[1].segment("HKTAN"))
        #expect(tan.version == 6)
        #expect(tan.field(2) == .text("2") && tan.field(6) == .text(DFx.reference) && tan.field(7) == .text("N"))
        #expect(all[1].userSignature == [.text(DFx.pin), .text(DFx.tan)])
        #expect(rig.trace.events.last == .approved)
        await dialog.end()
    }

    @Test(arguments: ["mobileTAN", "App", "SNTLOtherKind", ""])
    func everyNonOpticalNonDecoupledMethodTakesTheTanEntryPath(_ dk: String) async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false)), DFx.submitted()], tans: [DFx.tan])
        let dialog = try await rig.open(try DFx.entryBPD(dk: dk), sf: 923).value
        #expect(dialog != nil)
        #expect(rig.trace.tanReads == 1)
    }

    @Test func tanEntryAlsoWorksForAnOrderAndTheMediumStaysOutOfTheSubmission() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.required(challenge: challengeText, with3955: false)),
                       DFx.tanStep("2", codes: [Code("0020")], data: [DFx.balance])], tans: [DFx.tan])
        let dialog = try #require(try await rig.open(try DFx.entryBPD(), sf: 923, medium: "PHONE1").value)
        let reply = try #require(await order(dialog, saldo()).value)
        #expect(reply.segments.map(\.id) == ["HISAL"])
        let all = await rig.sent()
        #expect(all.count == 3 && all[2].number == 3)
        #expect(all[1].segment("HKTAN")?.field(12) == .text("PHONE1"))
        #expect(all[2].segment("HKTAN")?.field(12) == nil)
        #expect(all[2].userSignature == [.text(DFx.pin), .text(DFx.tan)])
        #expect(rig.trace.events == [.noApprovalNeeded, .tanRequested(challenge: challengeText), .approved])
    }

    @Test func aDummyReferenceNeverAsksForATAN() async throws {
        let rig = Rig([DFx.initStep(.norefWith0030)], tans: [DFx.tan])
        _ = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(rig.trace.tanReads == 0)
        #expect(rig.trace.events == [.noApprovalNeeded])
    }

    @Test func nochallengeIsNilInTheTanEvent() async throws {
        let rig = Rig([DFx.initStep(.required(challenge: "nochallenge", with3955: false)), DFx.submitted()], tans: [DFx.tan])
        _ = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(rig.trace.events.first == .tanRequested(challenge: nil))
    }

    // MARK: cancellation, rejection, no retry

    @Test func noTANMeansCancelledAndTheDialogIsEnded() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false))], tans: [nil])
        let result = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(result.failure == .scaCancelled)
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
        #expect(rig.trace.tanReads == 1)
    }

    @Test(arguments: ["9210", "9941", "9050"]) func aNineThousandCodeAfterSubmissionIsTanRejectedAndEnds(_ code: String) async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false)), DFx.failing([Code(code, "Synthetic")], on: "HKTAN")],
                      tans: [DFx.tan, "SNTLTAN2"])
        let result = try await rig.open(try DFx.entryBPD(), sf: 923)
        guard case .tanRejected(let codes)? = result.failure else { Issue.record("expected tanRejected"); return }
        #expect(codes.map(\.code).contains(code))
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1) // no second submitTAN
        #expect(rig.trace.tanReads == 1)
        #expect(!allText(result.failure).contains(DFx.tan))
    }

    @Test func tanRejectionAtMessageLevelIsAlsoRejected() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false)), DFx.failing([Code("9941", "Synthetic")])], tans: [DFx.tan])
        guard case .tanRejected? = try await rig.open(try DFx.entryBPD(), sf: 923).failure else { Issue.record("expected tanRejected"); return }
        #expect(await rig.counts().ends == 1)
    }

    @Test func code9800AfterSubmissionIsRejectedWithoutAnEnd() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false)), DFx.failing([Code("9800")], on: "HKTAN")], tans: [DFx.tan])
        guard case .tanRejected? = try await rig.open(try DFx.entryBPD(), sf: 923).failure else { Issue.record("expected tanRejected"); return }
        #expect(await rig.counts().ends == 0)
    }

    @Test func pinFailureAndLockCodesAfterSubmissionAreClassifiedWithoutAnEnd() async throws {
        let pin = Rig([DFx.initStep(.required(with3955: false)), DFx.failing([Code("9942")])], tans: [DFx.tan])
        #expect(try await pin.open(try DFx.entryBPD(), sf: 923).failure == .authenticationFailed("9942"))
        #expect(await pin.counts().ends == 0)
        let lock = Rig([DFx.initStep(.required(with3955: false)), DFx.failing([Code("9931")], on: "HKTAN")], tans: [DFx.tan])
        #expect(try await lock.open(try DFx.entryBPD(), sf: 923).failure == .accessLocked("9931"))
        #expect(await lock.counts().ends == 0)
    }

    @Test func aSubmissionReplyThatAsksAgainIsNeverAnsweredWithASecondTAN() async throws {
        let again = DFx.tanStep("4", codes: [Code("0030")], ref: "SNTLREF02", challenge: "Noch eine TAN")
        let rig = Rig([DFx.initStep(.required(with3955: false)), again], tans: [DFx.tan, "SNTLTAN2"])
        let result = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(violation(result.failure)?.1 == .missingTANResponse)
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1)
        #expect(rig.trace.tanReads == 1)
    }

    @Test func aSubmissionReplyForAnotherReferenceOrProcessIsMissingTANResponse() async throws {
        let wrong: [FakeBank.Step] = [
            DFx.tanStep("2", codes: [Code("0020")], ref: "SNTLOTHER"), DFx.tanStep("S", codes: [Code("0020")]),
            DFx.tanStep("2", codes: [Code("0020")], omitHITAN: true)
        ]
        for step in wrong {
            let rig = Rig([DFx.initStep(.required(with3955: false)), step], tans: [DFx.tan])
            let result = try await rig.open(try DFx.entryBPD(), sf: 923)
            #expect(violation(result.failure)?.1 == .missingTANResponse)
            #expect(await rig.counts().ends == 1)
        }
    }

    @Test func submissionReplyStructureViolationsSendOneEnd() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false)), DFx.tanStep("2", codes: [Code("0020")], edit: { $0.number = 9 })],
                      tans: [DFx.tan])
        let result = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(violation(result.failure)?.1 == .messageNumber)
        #expect(await rig.counts().ends == 1)
    }

    @Test func transportFailureOnTheSubmissionTriesExactlyOneEnd() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false)), DFx.transportFailure], tans: [DFx.tan])
        #expect(try await rig.open(try DFx.entryBPD(), sf: 923).failure != nil)
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1)
    }

    // MARK: unsupported signals on the TAN entry path

    @Test func opticalChallengeEndsAndNeverAsksForATAN() async throws {
        let rig = Rig([{ r in
            var rep = Rep()
            let parts = DFx.scaParts(.required(with3955: false))
            rep.feedback = [("HKVVB", [Code("0020")]), ("HKTAN", parts.codes)]
            rep.data = [DFx.hitan("4", ref: DFx.reference, challenge: "Optisch", hhduc: Data([1, 2, 3]))]
            return try rep.http(r)
        }], tans: [DFx.tan])
        let result = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(result.failure == .scaUnsupported(.optical))
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
        #expect(rig.trace.tanReads == 0 && rig.trace.events.isEmpty)
    }

    @Test func decoupledSignalOnATanEntryMethodIsUnclear() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: true))], tans: [DFx.tan])
        let result = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(result.failure == .unexpectedResponse(.initialization, .unclearAuthentication))
        #expect(rig.trace.tanReads == 0 && rig.trace.events.isEmpty)
        #expect(await rig.counts().ends == 1)
    }

    // MARK: display-safe challenge (design §9)

    private func challenge(raw: [UInt8]) async throws -> String? {
        let placeholder = String(repeating: "Q", count: raw.count)
        let step: FakeBank.Step = { r in
            let body = try DFx.initStep(.required(challenge: "A" + placeholder + "B"))(r)
            return patched(body, placeholder: placeholder, with: raw)
        }
        let rig = Rig([step, DFx.approved()])
        _ = try await rig.open(try DFx.decoupledBPD())
        guard case .approvalRequested(let text, _, _)? = rig.trace.events.first else { return nil }
        return text
    }

    @Test func controlCharactersBecomeQuestionMarksOnTheWayToTheEvent() async throws {
        #expect(try await challenge(raw: [0x00, 0x01, 0x09, 0x1B, 0x1F]) == "A?????B")
        #expect(try await challenge(raw: [0x7F]) == "A?B")
        #expect(try await challenge(raw: [0x80, 0x85, 0x9F]) == "A???B")
        #expect(try await challenge(raw: [0xA0, 0xE4, 0xFF]) == "A\u{00A0}\u{00E4}\u{00FF}B") // Latin-1 stays
    }

    @Test func lineBreaksBecomeOneSpace() async throws {
        #expect(try await challenge(raw: [0x0D, 0x0A]) == "A B")
        #expect(try await challenge(raw: [0x0A]) == "A B")
        #expect(try await challenge(raw: [0x0D]) == "A B")
    }

    @Test func theChallengeIsCutAtTwoThousandFortyEightCharacters() async throws {
        for (length, expected) in [(2047, 2047), (2048, 2048), (2049, 2048), (3000, 2048)] {
            let text = String(repeating: "x", count: length)
            let rig = Rig([DFx.initStep(.required(challenge: text)), DFx.approved()])
            _ = try await rig.open(try DFx.decoupledBPD())
            guard case .approvalRequested(let shown?, _, _)? = rig.trace.events.first else { Issue.record("no event"); return }
            #expect(shown.count == expected, "length \(length)")
        }
    }

    @Test func identifiersAreScrubbedFromTheChallengeInBothFlavours() async throws {
        let text = "Pay \(DFx.userID) \(DFx.customerID) \(DFx.system) \(DFx.productID) end"
        let decoupled = Rig([DFx.initStep(.required(challenge: text)), DFx.approved()])
        _ = try await decoupled.open(try DFx.decoupledBPD())
        let entry = Rig([DFx.initStep(.required(challenge: text, with3955: false)), DFx.submitted()], tans: [DFx.tan])
        _ = try await entry.open(try DFx.entryBPD(), sf: 923)
        for events in [decoupled.trace.events, entry.trace.events] {
            let shown = allText(events)
            for value in [DFx.userID, DFx.customerID, DFx.system, DFx.productID] { #expect(!shown.contains(value)) }
            #expect(shown.contains("Pay ") && shown.contains(" end"))
        }
    }

    @Test func anIdentifierStraddlingTheCutDoesNotLeakAPrefix() async throws {
        // Reading: scrubbing happens before the 2048 cut, so no part of the user ID survives at the boundary.
        let text = String(repeating: "x", count: 2045) + DFx.userID
        let rig = Rig([DFx.initStep(.required(challenge: text)), DFx.approved()])
        _ = try await rig.open(try DFx.decoupledBPD())
        guard case .approvalRequested(let shown?, _, _)? = rig.trace.events.first else { Issue.record("no event"); return }
        #expect(shown.count <= 2048)
        #expect(!shown.contains("TEST"))
    }

    // MARK: displaySafe, direct

    private func safe(_ text: String, scrubbing: [String] = []) -> String {
        PersonalDialog.displaySafe(text, scrubbing: scrubbing)
    }

    @Test func displaySafeMapsCharactersOutsideLatin1ToQuestionMarks() {
        #expect(safe("a\u{20AC}b") == "a?b")
        #expect(safe("a\u{1F600}b") == "a?b")
        #expect(safe("caf\u{00E9}") == "caf\u{00E9}")
    }

    @Test func displaySafeReplacesEveryControlRangeBoundary() {
        #expect(safe("\u{001F} \u{007E}\u{007F}\u{0080}\u{009F}\u{00A0}") == "? ~???\u{00A0}")
        #expect(safe("a\tb\u{0000}c") == "a?b?c")
    }

    @Test func displaySafeTurnsEachLineBreakFormIntoOneSpace() {
        #expect(safe("a\r\nb") == "a b")
        #expect(safe("a\nb") == "a b")
        #expect(safe("a\rb") == "a b")
    }

    @Test func displaySafeCutsToTwoThousandFortyEight() {
        #expect(safe(String(repeating: "y", count: 2048)).count == 2048)
        #expect(safe(String(repeating: "y", count: 2049)).count == 2048)
        #expect(safe("").isEmpty)
    }

    @Test func displaySafeScrubsEveryGivenValueEveryTime() {
        let shown = safe("a SNTLONE b SNTLTWO c SNTLONE", scrubbing: ["SNTLONE", "SNTLTWO"])
        #expect(!shown.contains("SNTLONE") && !shown.contains("SNTLTWO"))
        #expect(shown == "a <\u{2026}> b <\u{2026}> c <\u{2026}>") // reading: the placeholder is the literal "<…>"
    }

    @Test func displaySafeLeavesTextAloneWhenNothingMatches() {
        #expect(safe("plain text", scrubbing: [DFx.userID]) == "plain text")
    }

    // MARK: sentinel hygiene across paths

    @Test func noSentinelReachesAnyErrorOrEventOnAnyTANEntryPath() async throws {
        let text = "TAN fuer \(DFx.userID) \(DFx.customerID) \(DFx.system) \(DFx.productID)"
        var shown: [String] = []
        let scripts: [([FakeBank.Step], [String?])] = [
            ([DFx.initStep(.required(challenge: text, with3955: false)), DFx.submitted()], [DFx.tan]),
            ([DFx.initStep(.required(challenge: text, with3955: false))], [nil]),
            ([DFx.initStep(.required(challenge: text, with3955: false)),
              DFx.failing([Code("9941", DFx.tan, [DFx.dialog, DFx.reference])], on: "HKTAN")], [DFx.tan]),
            ([DFx.initStep(.required(challenge: text, with3955: false)), DFx.failing([Code("9942", DFx.pin)])], [DFx.tan]),
            ([DFx.initStep(.required(challenge: text, with3955: true))], [DFx.tan]),
            ([DFx.initStep(.exempt, allowed: ["922"])], [])
        ]
        for (steps, tans) in scripts {
            let rig = Rig(steps, tans: tans)
            let result = try await rig.open(try DFx.entryBPD(), sf: 923)
            shown += [allText(result.failure), allText(rig.trace.events), String(describing: result)]
        }
        let joined = shown.joined(separator: "\n")
        for secret in DFx.secrets + [DFx.productID] { #expect(!joined.contains(secret), "a sentinel leaked") }
    }

    @Test func noSentinelAppearsInOrderErrorsOrTheSyncResultDescription() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.failing([Code("9210", DFx.pin, [DFx.userID, DFx.dialog])], on: "HKSAL")])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let failure = await order(dialog, saldo()).failure
        let sync = Rig([DFx.initStep(.exempt, syn: DFx.system)])
        let result = try #require(try await sync.synchronize(try DFx.decoupledBPD()).value)
        var dumped = ""
        dump(result, to: &dumped)
        let joined = [allText(failure), String(describing: result), String(reflecting: result), dumped].joined(separator: "\n")
        for secret in DFx.secrets { #expect(!joined.contains(secret), "a sentinel leaked") }
    }
}
