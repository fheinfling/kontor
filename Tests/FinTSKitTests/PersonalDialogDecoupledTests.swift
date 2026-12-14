// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// PR 3c-2, decoupled approval and polling (design §4.4): PIN/TAN B.4.3.4 pp.53-56, B.5.2 pp.61-68,
/// HITANS v7 decoupled fields pp.173-175. Time comes only from the injected clock, `sleep` and `confirm`.
struct PersonalDialogDecoupledTests {
    private func pendingForever(_ count: Int) -> [FakeBank.Step] { Array(repeating: DFx.pending(), count: count) }

    // MARK: automatic polling

    @Test func automaticApprovalPollsOnTheBanksSchedule() async throws {
        let rig = Rig([DFx.initStep(.required(challenge: "Bitte in der App freigeben")), DFx.pending(), DFx.pending(), DFx.approved()])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD(max: "10", first: "5", next: "2")).value)
        #expect(rig.trace.sleeps == [5, 2, 2])
        #expect(rig.trace.confirms == 0)
        #expect(rig.trace.events == [
            .approvalRequested(challenge: "Bitte in der App freigeben", automatic: true, limit: 10),
            .stillPending(statusRequest: 1, limit: 10), .stillPending(statusRequest: 2, limit: 10), .approved
        ])
        var counts = await rig.counts()
        #expect(counts.others == 4 && counts.ends == 0)
        #expect(await dialog.initializationSegments.map(\.id).contains("HIUPA"))
        await dialog.end()
        counts = await rig.counts()
        #expect(counts.total == 5 && counts.ends == 1)
    }

    @Test func statusRequestsCarryTheReferenceAndOnlyThePin() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.pending(), DFx.approved()])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD(), medium: "PHONE1").value)
        let all = await rig.sent()
        #expect(all.map(\.number) == [1, 2, 3])
        for status in all.dropFirst() {
            #expect(status.dialogID == DFx.dialog)
            #expect(status.ids == ["HNSHK", "HKTAN", "HNSHA"])
            let tan = try #require(status.segment("HKTAN"))
            #expect(tan.field(2) == .text("S") && tan.field(6) == .text(DFx.reference) && tan.field(7) == .text("N"))
            #expect(tan.field(12) == nil) // the medium is never sent with a status request
            #expect(status.userSignature == [.text(DFx.pin)])
        }
        #expect(all[0].segment("HKTAN")?.field(12) == .text("PHONE1"))
        await dialog.end()
    }

    @Test func theApprovalEventComesBeforeTheFirstWait() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.approved()])
        _ = try await rig.open(try DFx.decoupledBPD())
        let kinds = rig.trace.entries.map { entry -> String in
            switch entry {
            case .event(.approvalRequested): "requested"
            case .event: "event"
            case .sleep: "sleep"
            case .confirm: "confirm"
            case .readTAN: "tan"
            case .send(_, let ids): ids.contains("HKTAN") && ids.count == 3 ? "status" : "send"
            }
        }
        #expect(kinds == ["send", "requested", "sleep", "status", "event"])
    }

    @Test func nochallengeBecomesNilAndLatin1TextIsKeptVerbatim() async throws {
        let none = Rig([DFx.initStep(.required(challenge: "nochallenge")), DFx.approved()])
        _ = try await none.open(try DFx.decoupledBPD())
        #expect(none.trace.events.first == .approvalRequested(challenge: nil, automatic: true, limit: 30))

        let text = "Bitte \u{00E4}\u{00F6}\u{00FC}\u{00DF} best\u{00E4}tigen"
        let umlauts = Rig([DFx.initStep(.required(challenge: text)), DFx.approved()])
        _ = try await umlauts.open(try DFx.decoupledBPD())
        #expect(umlauts.trace.events.first == .approvalRequested(challenge: text, automatic: true, limit: 30))
    }

    @Test func aPendingReplyMayCarryNewInstructionsWhichAreIgnored() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.pending(challenge: "Neue Anweisung"), DFx.approved()])
        let opened = try await rig.open(try DFx.decoupledBPD())
        #expect(opened.value != nil)
        #expect(rig.trace.events.count == 3) // requested, pending, approved: no second approval request
    }

    // MARK: manual polling

    @Test(arguments: [("J", "N"), ("J", ""), ("N", "N")]) func manualModeConfirmsBeforeEveryStatusRequest(
        _ manual: String, _ automatic: String) async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.pending(), DFx.approved()], confirms: [true, true])
        let params = try DFx.decoupledBPD(first: "5", next: "2", manual: manual, automatic: automatic)
        let dialog = try #require(try await rig.open(params).value)
        #expect(rig.trace.sleeps == [5, 2])
        #expect(rig.trace.confirms == 2)
        #expect(rig.trace.events.first == .approvalRequested(challenge: "Bitte in der App freigeben", automatic: false, limit: 30))
        // sleep, then confirm, then the status request
        let order = rig.trace.entries.compactMap { entry -> String? in
            switch entry { case .sleep: "sleep"; case .confirm: "confirm"; case .send(_, let ids): ids.count == 3 ? "status" : nil
            default: nil }
        }
        #expect(order == ["sleep", "confirm", "status", "sleep", "confirm", "status"])
        await dialog.end()
    }

    @Test func refusingTheFirstConfirmationCancelsWithoutAStatusRequest() async throws {
        let rig = Rig([DFx.initStep(.required())], confirms: [false])
        let result = try await rig.open(try DFx.decoupledBPD(automatic: "N"))
        #expect(result.failure == .scaCancelled)
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
        #expect(rig.trace.events.count == 1)
    }

    @Test func refusingALaterConfirmationCancelsAfterTheEarlierRequests() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.pending()], confirms: [true, false])
        let result = try await rig.open(try DFx.decoupledBPD(automatic: "N"))
        #expect(result.failure == .scaCancelled)
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1)
    }

    @Test func automaticModeNeverCallsConfirm() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.pending(), DFx.approved()], confirms: [false, false])
        #expect(try await rig.open(try DFx.decoupledBPD(automatic: "J")).value != nil)
        #expect(rig.trace.confirms == 0)
    }

    // MARK: limit

    @Test func theBanksMaximumIsNeverExceeded() async throws {
        let rig = Rig([DFx.initStep(.required())] + pendingForever(3))
        let result = try await rig.open(try DFx.decoupledBPD(max: "3"))
        #expect(result.failure == .scaPollLimit)
        let counts = await rig.counts()
        #expect(counts.others == 4 && counts.ends == 1)
        #expect(rig.trace.events == [
            .approvalRequested(challenge: "Bitte in der App freigeben", automatic: true, limit: 3),
            .stillPending(statusRequest: 1, limit: 3), .stillPending(statusRequest: 2, limit: 3),
            .stillPending(statusRequest: 3, limit: 3)
        ])
    }

    @Test(arguments: [("0", 60), ("100", 60), ("61", 60), ("60", 60), ("59", 59), ("1", 1)])
    func theLimitIsTheBanksMaximumCappedAtSixtyWithZeroMeaningSixty(_ max: String, _ limit: Int) async throws {
        let rig = Rig([DFx.initStep(.required())] + pendingForever(limit + 1))
        let result = try await rig.open(try DFx.decoupledBPD(max: max, first: "1", next: "1"))
        #expect(result.failure == .scaPollLimit)
        let counts = await rig.counts()
        #expect(counts.others == 1 + limit, "\(max)")
        #expect(counts.ends == 1)
        guard case .approvalRequested(_, _, let announced)? = rig.trace.events.first else { Issue.record("no request event"); return }
        #expect(announced == limit)
    }

    @Test func aWaitOfZeroIsRaisedToOneSecond() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.pending(), DFx.approved()])
        _ = try await rig.open(try DFx.decoupledBPD(first: "0", next: "0"))
        #expect(rig.trace.sleeps == [1, 1])
    }

    // MARK: deadline (420 seconds, injected clock)

    @Test func aWaitThatLandsExactlyOnTheDeadlineIsAllowed() async throws {
        // 20 + 100 + 100 + 100 + 100 = 420: the fifth wait ends exactly on the deadline; the sixth would cross it.
        let rig = Rig([DFx.initStep(.required())] + pendingForever(6))
        let result = try await rig.open(try DFx.decoupledBPD(max: "30", first: "20", next: "100"))
        #expect(result.failure == .scaTimedOut)
        #expect(rig.trace.sleeps == [20, 100, 100, 100, 100])
        let counts = await rig.counts()
        #expect(counts.others == 6 && counts.ends == 1)
    }

    @Test func aWaitThatWouldCrossTheDeadlineByOneSecondTimesOutBeforeSleeping() async throws {
        let rig = Rig([DFx.initStep(.required())] + pendingForever(6))
        let result = try await rig.open(try DFx.decoupledBPD(max: "30", first: "21", next: "100"))
        #expect(result.failure == .scaTimedOut)
        #expect(rig.trace.sleeps == [21, 100, 100, 100])
        let counts = await rig.counts()
        #expect(counts.others == 5 && counts.ends == 1)
    }

    @Test func aFirstWaitBeyondTheDeadlineTimesOutImmediately() async throws {
        let rig = Rig([DFx.initStep(.required())])
        let result = try await rig.open(try DFx.decoupledBPD(first: "421"))
        #expect(result.failure == .scaTimedOut)
        #expect(rig.trace.sleeps.isEmpty)
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
    }

    @Test func theDeadlineUsesTheClockNotTheSumOfWaits() async throws {
        // A user who takes 400 s to confirm: the second wait would end after 420 s on the clock.
        let rig = Rig([DFx.initStep(.required()), DFx.pending(), DFx.pending()], confirms: [true, true, true])
        rig.confirmDelay = 400
        let result = try await rig.open(try DFx.decoupledBPD(first: "5", next: "2", automatic: "N"))
        #expect(result.failure == .scaTimedOut)
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1)
    }

    // MARK: unsupported SCA signals

    @Test func push3957IsUnsupportedEvenWith3955AndEnds() async throws {
        let rig = Rig([DFx.initStep(.required(push: true))])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .scaUnsupported(.push))
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
        #expect(rig.trace.sleeps.isEmpty && rig.trace.events.isEmpty)
    }

    @Test func zeroThirtyWithout3955OnADecoupledMethodIsTanEntryUnsupportedAndEnds() async throws {
        let rig = Rig([DFx.initStep(.required(with3955: false))])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .scaUnsupported(.tanEntry))
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
        #expect(rig.trace.tanReads == 0 && rig.trace.events.isEmpty)
    }

    @Test func aDecoupledReplyWithoutAChallengeReferenceIsAMissingTANResponse() async throws {
        let rig = Rig([DFx.initStep(.requiredNoHITAN)])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(violation(result.failure)?.1 == .missingTANResponse)
        #expect(await rig.counts().ends == 1)
    }

    // MARK: errors while polling

    @Test func anOtherNineThousandCodeWhilePollingIsNotApprovedAndEnds() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.failing([Code("9210")], on: "HKTAN")])
        let result = try await rig.open(try DFx.decoupledBPD())
        guard case .scaNotApproved(let codes)? = result.failure else { Issue.record("expected scaNotApproved"); return }
        #expect(codes.contains(FeedbackCode(step: .statusRequest, code: "9210", segment: "HKTAN")))
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1)
    }

    @Test func code9800WhilePollingIsNotApprovedWithoutAnEnd() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.failing([Code("9800")], on: "HKTAN")])
        let result = try await rig.open(try DFx.decoupledBPD())
        guard case .scaNotApproved? = result.failure else { Issue.record("expected scaNotApproved"); return }
        #expect(await rig.counts().ends == 0)
    }

    @Test func pinAndLockCodesWhilePollingAreClassifiedWithoutAnEnd() async throws {
        let pin = Rig([DFx.initStep(.required()), DFx.failing([Code("9942")])])
        #expect(try await pin.open(try DFx.decoupledBPD()).failure == .authenticationFailed("9942"))
        #expect(await pin.counts().ends == 0)
        let locked = Rig([DFx.initStep(.required()), DFx.failing([Code("9931")], on: "HKTAN")])
        #expect(try await locked.open(try DFx.decoupledBPD()).failure == .accessLocked("9931"))
        #expect(await locked.counts().ends == 0)
    }

    @Test func anAbortWhilePollingIsBankAbortedWithoutAnEnd() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.abort(dialog: DFx.dialog, number: 2)])
        let result = try await rig.open(try DFx.decoupledBPD())
        guard case .bankAborted(let codes)? = result.failure else { Issue.record("expected bankAborted"); return }
        #expect(codes.first?.step == .statusRequest)
        #expect(await rig.counts().ends == 0)
    }

    @Test func structureViolationsInAStatusReplyUseTheStatusStepAndSendOneEnd() async throws {
        let steps: [(@Sendable (inout Rep) -> Void, ResponseViolation)] = [
            ({ $0.number = 5 }, .messageNumber), ({ $0.envelope = false }, .unencrypted),
            ({ $0.reference = .explicit(DFx.dialog, 7) }, .referenceMismatch)
        ]
        for (edit, expected) in steps {
            let bank = Rig([DFx.initStep(.required()), DFx.tanStep("S", codes: [Code("3956")], edit: edit)])
            let result = try await bank.open(try DFx.decoupledBPD())
            #expect(violation(result.failure)?.0 == .statusRequest)
            #expect(violation(result.failure)?.1 == expected)
            let counts = await bank.counts()
            #expect(counts.others == 2 && counts.ends == 1)
        }
    }

    @Test func transportFailureWhilePollingTriesExactlyOneEnd() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.pending(), DFx.transportFailure])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure != nil)
        let counts = await rig.counts()
        #expect(counts.others == 3 && counts.ends == 1)
    }

    // MARK: the completing reply

    @Test func aFinalReplyWithoutAnyTANResponseIsMissingTANResponse() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.tanStep("S", codes: [Code("0020")], omitHITAN: true)])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .unexpectedResponse(.statusRequest, .missingTANResponse))
        #expect(await rig.counts().ends == 1)
    }

    @Test func aFinalReplyForAnotherReferenceOrProcessIsMissingTANResponse() async throws {
        let wrong: [FakeBank.Step] = [
            DFx.tanStep("S", codes: [Code("0020")], ref: "SNTLOTHER"),
            DFx.tanStep("4", codes: [Code("0020")]),
            DFx.tanStep("S", codes: [Code("0020")], version: 6)
        ]
        for step in wrong {
            let rig = Rig([DFx.initStep(.required()), step])
            let result = try await rig.open(try DFx.decoupledBPD())
            #expect(violation(result.failure)?.1 == .missingTANResponse)
            #expect(await rig.counts().ends == 1)
        }
    }

    @Test func theCompletingReplysDataBecomesTheInitializationSegments() async throws {
        let rig = Rig([DFx.initStep(.required(), data: [DFx.seg("HIKIM", 2, [["SNTL-EARLY"]])]),
                       DFx.approved(data: [DFx.upd, DFx.seg("HIKIM", 2, [["SNTL-LATE"]])])])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let segments = await dialog.initializationSegments
        #expect(segments.map(\.id) == ["HIUPA", "HIKIM"])
        #expect(!segments.contains { $0.elements == [[.text("SNTL-EARLY")]] })
    }

    // MARK: orders that need approval

    @Test func anOrderCanRequireApprovalAndItsDataComesFromTheCompletingReply() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.required(), data: [DFx.seg("HISAL", 7, [["SNTL-EARLY"]])]),
                       DFx.pending(), DFx.approved(data: [DFx.balance])])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let reply = try #require(await order(dialog, saldo()).value)
        #expect(reply.segments.map(\.id) == ["HISAL"])
        #expect(reply.segments.first?.elements == DFx.balance.elements) // not the early one from the first reply
        #expect(rig.trace.events == [
            .noApprovalNeeded,
            .approvalRequested(challenge: "Bitte in der App freigeben", automatic: true, limit: 30),
            .stillPending(statusRequest: 1, limit: 30), .approved
        ])
        let all = await rig.sent()
        #expect(all.map(\.number) == [1, 2, 3, 4])
        #expect(all[2].segment("HKTAN")?.field(2) == .text("S"))
        let counts = await rig.counts()
        #expect(counts.total == 4 && counts.ends == 0)
    }

    @Test func aTimeoutOnAnOrderEndsTheDialogOnce() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.required())])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD(first: "500")).value)
        #expect(await order(dialog, saldo()).failure == .scaTimedOut)
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1)
        await dialog.end()
        #expect(await rig.counts().ends == 1)
    }

    // MARK: no leaks

    @Test func noSecretReachesAnEventOrAnErrorOnThePollingPaths() async throws {
        let challenge = "Freigabe \(DFx.userID) \(DFx.customerID) \(DFx.system) \(DFx.productID) erforderlich"
        var texts: [String] = []
        let paths: [[FakeBank.Step]] = [
            [DFx.initStep(.required(challenge: challenge)), DFx.pending(), DFx.approved()],
            [DFx.initStep(.required(challenge: challenge)), DFx.failing([Code("9210", DFx.pin, [DFx.userID])], on: "HKTAN")],
            [DFx.initStep(.required(challenge: challenge), data: nil), DFx.pending(), DFx.pending(), DFx.pending()]
        ]
        for steps in paths {
            let rig = Rig(steps)
            let result = try await rig.open(try DFx.decoupledBPD(max: "3", first: "1", next: "1"))
            texts.append(allText(result.failure))
            texts.append(allText(rig.trace.events))
        }
        let joined = texts.joined(separator: "\n")
        for secret in DFx.secrets { #expect(!joined.contains(secret), "leaked a sentinel") }
        #expect(!joined.contains(DFx.productID))
    }
}
