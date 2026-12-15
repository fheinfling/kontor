// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Mutation-testing follow-ups for the personal dialog (PR 3c): behaviour the design (§4, §9), the PR 3c contract
/// and its adjudication require but no earlier test pinned. Layouts: Formals B.7 pp.32-40, C.3-C.8 pp.49-77,
/// F p.129; PIN/TAN B.4.3 pp.51-56, B.5 pp.58-68, p.72. Synthetic Testbank values and sentinels only.
struct Mutation3cPersonalDialogTests {
    // MARK: SCA outcome table (design §4.4, adjudication 1)

    @Test func exemptionNextToAnApprovalRequestForARealReferenceIsUnclear() async throws {
        // 3076 and 0030 together with a real reference: neither "no SCA" nor "SCA" (adjudication 1, ruling 1).
        let conflicting: DFx.Edit = { rep in
            rep.feedback = rep.feedback.map { $0.0 == "HKTAN" ? ($0.0, $0.1 + [Code("0030"), Code("3955")]) : $0 }
        }
        for (parameters, sf) in [(try DFx.decoupledBPD(), 921), (try DFx.entryBPD(), 923)] {
            let rig = Rig([DFx.initStep(.exemptWithReference, edit: conflicting)], tans: [DFx.tan])
            let result = try await rig.open(parameters, sf: sf)
            #expect(result.failure == .unexpectedResponse(.initialization, .unclearAuthentication), "SF \(sf)")
            #expect(rig.trace.events.isEmpty && rig.trace.sleeps.isEmpty && rig.trace.tanReads == 0, "SF \(sf)")
            let counts = await rig.counts()
            #expect(counts.others == 1 && counts.ends == 1, "SF \(sf)")
        }
    }

    @Test func aPushSignalOnATanEntryMethodIsUnclearAndNeverAsksForATAN() async throws {
        // Adjudication 1: 3957 on the TAN-entry path is unclear, like 3955.
        let rig = Rig([DFx.initStep(.required(with3955: false, push: true))], tans: [DFx.tan])
        let result = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(result.failure == .unexpectedResponse(.initialization, .unclearAuthentication))
        #expect(rig.trace.tanReads == 0 && rig.trace.events.isEmpty)
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
    }

    @Test func anApprovalRequestOnAnOrderSentWithoutHKTANFailsClosed() async throws {
        // No HKTAN was sent (HIPINS: N), yet the bank asks for approval: no SCA outcome applies, so it fails closed.
        let params = try DFx.parameters([DFx.decoupledMethod()], pairs: ["HKSAL", "N", "HKKAZ", "J", "HKTAN", "J"])
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(codes: [Code("0020"), Code("0030")], noTAN: true)])
        let dialog = try #require(try await rig.open(params).value)
        #expect(await order(dialog, saldo()).failure == .unexpectedResponse(.order, .unclearAuthentication))
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1)
    }

    @Test func anEmptyHHDUCChallengeIsNotOptical() async throws {
        // Only a non-empty HHD_UC challenge marks an optical method (PR 3c contract, Q6).
        let rig = Rig([{ r in
            var rep = Rep()
            let parts = DFx.scaParts(.required(with3955: false))
            rep.feedback = [("HKVVB", [Code("0020")]), ("HKTAN", parts.codes)]
            rep.data = [DFx.hitan("4", ref: DFx.reference, challenge: "Bitte TAN eingeben", hhduc: Data())]
            return try rep.http(r)
        }, DFx.submitted()], tans: [DFx.tan])
        let result = try await rig.open(try DFx.entryBPD(), sf: 923)
        #expect(result.value != nil)
        #expect(rig.trace.events == [.tanRequested(challenge: "Bitte TAN eingeben"), .approved])
        #expect(rig.trace.tanReads == 1)
    }

    // MARK: TAN entry and polling order of effects

    @Test func theTANIsRequestedBeforeItIsRead() async throws {
        let rig = Rig([DFx.initStep(.required(challenge: "Bitte TAN eingeben", with3955: false)), DFx.submitted()],
                      tans: [DFx.tan])
        _ = try await rig.open(try DFx.entryBPD(), sf: 923)
        let kinds = rig.trace.entries.compactMap { entry -> String? in
            switch entry {
            case .event(.tanRequested): "requested"
            case .readTAN: "read"
            default: nil
            }
        }
        #expect(kinds == ["requested", "read"])
    }

    @Test func aFailingWaitCancelsWithoutAStatusRequestAndEndsOnce() async throws {
        // Adjudication 1: a sleep that throws (for example a cancelled task) is `.scaCancelled`.
        let rig = Rig([DFx.initStep(.required())])
        var environment = rig.environment()
        environment.sleep = { _ in throw CancellationError() }
        let user = try DFx.user(), pin = try FinTSPIN(DFx.pin), product = try DFx.product()
        let security = try SecuritySetup(securityFunction: 921, tanMedium: nil), parameters = try DFx.decoupledBPD()
        var failure: FinTSDialogError?
        do {
            _ = try await PersonalDialog.open(user: user, pin: pin, product: product, systemID: DFx.system, security: security,
                                              parameters: parameters, environment: environment)
        } catch { failure = error }
        #expect(failure == .scaCancelled)
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
    }

    // MARK: sentinels in the challenge (contract: PIN, user, system ID, dialog ID, Auftragsreferenz never in events)

    @Test func dialogIDReferenceAndPINAreScrubbedFromTheChallengeInBothFlavours() async throws {
        let text = "Pay \(DFx.dialog) \(DFx.reference) \(DFx.pin) end"
        let decoupled = Rig([DFx.initStep(.required(challenge: text)), DFx.approved()])
        _ = try await decoupled.open(try DFx.decoupledBPD())
        let entry = Rig([DFx.initStep(.required(challenge: text, with3955: false)), DFx.submitted()], tans: [DFx.tan])
        _ = try await entry.open(try DFx.entryBPD(), sf: 923)
        for events in [decoupled.trace.events, entry.trace.events] {
            #expect(!events.isEmpty)
            let shown = allText(events)
            for value in [DFx.dialog, DFx.reference, DFx.pin] { #expect(!shown.contains(value)) }
            #expect(shown.contains("Pay ") && shown.contains(" end"))
        }
    }

    @Test func aSystemIDArrivingWithTheFirstLoginIsScrubbedFromTheChallenge() async throws {
        let newID = "SNTLSYS07"
        let rig = Rig([DFx.initStep(.required(challenge: "Neues Geraet \(newID) freigeben"), syn: newID), DFx.approved()])
        let result = try #require(try await rig.synchronize(try DFx.decoupledBPD()).value)
        #expect(result.systemID == newID)
        let shown = allText(rig.trace.events)
        #expect(shown.contains("Neues Geraet ") && !shown.contains(newID))
    }

    @Test func anEarlierTANAndReferenceAreScrubbedFromALaterChallenge() async throws {
        // Review finding: the scrub list must cover every TAN and Auftragsreferenz used earlier in the dialog.
        let later = "SNTLREF9"
        let echo = "Again \(DFx.tan) \(DFx.reference) end"
        let rig = Rig([DFx.initStep(.required(challenge: "first", with3955: false)), DFx.submitted(),
                       DFx.orderStep(.required(ref: later, challenge: echo, with3955: false)),
                       DFx.tanStep("2", codes: [Code("0020")], ref: later, data: [DFx.balance])],
                      tans: [DFx.tan, "SNTLTAN2"])
        let dialog = try #require(try await rig.open(try DFx.entryBPD(), sf: 923).value)
        _ = try #require(await order(dialog, saldo()).value)
        let shown = allText(rig.trace.events)
        #expect(shown.contains("Again ") && shown.contains(" end"))
        #expect(!shown.contains(DFx.tan) && !shown.contains(DFx.reference))
    }

    @Test func aSystemIDRepeatedInBothRepliesIsAcceptedWhenTheyAgree() async throws {
        let same = Rig([DFx.initStep(.required(), syn: "SNTLSYS08"), DFx.approved(syn: "SNTLSYS08")])
        #expect(try await same.synchronize(try DFx.decoupledBPD()).value?.systemID == "SNTLSYS08")
        let differ = Rig([DFx.initStep(.required(), syn: "SNTLSYS08"), DFx.approved(syn: "SNTLSYS09")])
        #expect(try await differ.synchronize(try DFx.decoupledBPD()).failure
                == .unexpectedResponse(.initialization, .missingSystemID))
        #expect(await differ.counts().ends == 1)
    }

    // MARK: actor reentrancy (review nit): nothing with the PIN or a TAN after HKEND, one order at a time

    @Test func endWhileWaitingForATANSendsNoTANAfterHKEND() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.required(with3955: false)),
                       DFx.tanStep("2", codes: [Code("0020")], data: [DFx.balance])], tans: [DFx.tan])
        let dialog = try #require(try await rig.open(try DFx.entryBPD(), sf: 923).value)
        rig.hooks.whileReadingTAN = { await dialog.end() }
        #expect(await order(dialog, saldo()).failure == .dialogClosed)
        let sent = await rig.sent()
        #expect(sent.count == 3 && sent.last?.isEnd == true)
        #expect(!sent.contains { $0.userSignature == [.text(DFx.pin), .text(DFx.tan)] })
    }

    @Test func endWhileWaitingForAConfirmationSendsNoStatusRequest() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.required()), DFx.approved(data: [DFx.balance])],
                      confirms: [true])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD(automatic: "N")).value)
        rig.hooks.whileConfirming = { await dialog.end() }
        #expect(await order(dialog, saldo()).failure == .dialogClosed)
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 1)
        #expect((await rig.sent()).last?.isEnd == true)
    }

    @Test func aSecondOrderWhileOneIsInFlightIsRefusedAndSendsNothing() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.required(with3955: false)),
                       DFx.tanStep("2", codes: [Code("0020")], data: [DFx.balance])], tans: [DFx.tan])
        let dialog = try #require(try await rig.open(try DFx.entryBPD(), sf: 923).value)
        let second = Box<Result<OrderReply, FinTSDialogError>>()
        rig.hooks.whileReadingTAN = { second.value = await order(dialog, saldo()) }
        let first = await order(dialog, saldo())
        #expect(second.value?.failure == .dialogBusy)
        #expect(first.value?.segments.map(\.id) == ["HISAL"])
        let counts = await rig.counts()
        #expect(counts.others == 3 && counts.ends == 0)
    }

    @Test func endWhileAReplyIsPendingWaitsForItAndHonoursALockCode() async throws {
        // Review nit: end() from another task (Ctrl-C) while an order waits for its reply must not send HKEND
        // before that reply is checked; a lock code there forbids HKEND (§4.5).
        let rig = Rig([DFx.initStep(.exempt), DFx.failing([Code("9931", "Synthetic lock")])])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let cancel = Box<Task<Void, Never>>(), fired = Box<Bool>()
        rig.hooks.whileSending = {
            guard fired.value == nil else { return }
            fired.value = true
            cancel.value = Task { await dialog.end() }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(await order(dialog, saldo()).failure == .accessLocked("9931"))
        await cancel.value?.value
        let counts = await rig.counts()
        #expect(counts.others == 2 && counts.ends == 0)
    }

    @Test func aRequestThatFailsToBuildConsumesNoMessageNumber() async throws {
        // Review nit: an unserializable order field (boundary space) is refused locally; HKEND is message 2.
        let rig = Rig([DFx.initStep(.exempt)])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        var bad = saldo()
        bad.elements[0][0] = .text("1234567890 ")
        guard case .invalidRequest(.order, _)? = await order(dialog, bad).failure else {
            Issue.record("expected invalidRequest(.order)"); return
        }
        let sent = await rig.sent()
        #expect(sent.count == 2 && sent[1].isEnd && sent[1].number == 2)
    }

    @Test func aRequiredMediumIsAlsoEnforcedForVersionSixMethods() async throws {
        let rig = Rig([])
        let bpd = try DFx.entryBPD(version: 6, mediumRequired: "2", activeMedia: "2")
        #expect(try await rig.open(bpd, sf: 923).failure == .scaUnsupported(.tanMediumRequired))
        #expect(await rig.counts().total == 0)
    }

    // MARK: displaySafe (design §9; adjudication 1: clean, then scrub, then cut)

    @Test func everyLineBreakBecomesItsOwnSpace() {
        for text in ["a\n\nb", "a\r\rb", "a\r\n\r\nb", "a\n\r\nb", "a\r\n\nb"] {
            #expect(PersonalDialog.displaySafe(text, scrubbing: []) == "a  b", "\(Array(text.unicodeScalars))")
        }
    }

    @Test func anIdentifierStraddlingTheCutIsScrubbedWhole() async throws {
        let padding = String(repeating: "x", count: 2045)
        #expect(PersonalDialog.displaySafe(padding + "SNTLONE", scrubbing: ["SNTLONE"]) == padding + "<\u{2026}>")
        let rig = Rig([DFx.initStep(.required(challenge: padding + DFx.userID)), DFx.approved()])
        _ = try await rig.open(try DFx.decoupledBPD())
        #expect(rig.trace.events.first == .approvalRequested(challenge: padding + "<\u{2026}>", automatic: true, limit: 30))
    }

    // MARK: strict reading (design §4.2)

    @Test func securityFunctionsAtBothEndsOf3920sRangeAreAccepted() async throws {
        let rig = Rig([DFx.initStep(.exempt, allowed: ["900", "921", "999"])])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await dialog.allowedSecurityFunctions == [900, 921, 999])
    }

    @Test func a3920NotAnsweringHKVVBIsIgnored() async throws {
        let elsewhere: [DFx.Edit] = [
            { $0.feedback.append(("HKTAN", [Code("3920", "Zugelassene Verfahren", ["922"])])) },
            { $0.global.append(Code("3920", "Zugelassene Verfahren", ["922"])) }
        ]
        for edit in elsewhere {
            let rig = Rig([DFx.initStep(.exempt, edit: edit)])
            let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
            #expect(await dialog.allowedSecurityFunctions.isEmpty)
            #expect(await rig.counts().total == 1)
        }
    }

    @Test func a3040ThatDoesNotReferenceTheOrderFailsAndEnds() async throws {
        let page = Code("3040", "Es liegen weitere Informationen vor", ["SNTLPAGE"])
        let misplaced: [DFx.Edit] = [
            { $0.feedback.append(("HKTAN", [page])) },
            { $0.global.append(page) }
        ]
        for edit in misplaced {
            let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt, edit: edit)])
            let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
            #expect(await order(dialog, saldo()).failure == .unexpectedResponse(.order, .invalidContinuation))
            let counts = await rig.counts()
            #expect(counts.total == 3 && counts.ends == 1)
        }
    }

    @Test func twoContinuationTokensAreAmbiguousAndFailClosed() async throws {
        let codes = [Code("0020"), Code("3040", "Weitere Informationen", ["SNTLPAGE1"]),
                     Code("3040", "Weitere Informationen", ["SNTLPAGE2"])]
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt, codes: codes)])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await order(dialog, saldo()).failure == .unexpectedResponse(.order, .invalidContinuation))
        #expect(await rig.counts().ends == 1)
    }

    @Test func anAbortCarryingHIRMSIsStillAnAbortAndGetsNoEnd() async throws {
        // Design §4.3: the abort form is HIRMG only, "HIRMS allowed"; §4.5: no HKEND after an abort.
        let rig = Rig([DFx.initStep(.exempt), DFx.abort(dialog: DFx.dialog, number: 2, withHIRMS: true)])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        guard case .bankAborted(let codes)? = await order(dialog, saldo()).failure else {
            Issue.record("expected bankAborted"); return
        }
        #expect(codes.contains { $0.code == "9010" && $0.step == .order })
        await dialog.end()
        let counts = await rig.counts()
        #expect(counts.total == 2 && counts.ends == 0)
    }

    @Test func aDialogIDTheClientCannotEchoFailsTheOpen() async throws {
        // Design §4.2: D is echoed in every later message, including HKEND, so it must be a plain identifier.
        for raw in [" SNTLDLG", "SNTLDLG "] {
            let placeholder = raw.replacingOccurrences(of: " ", with: "Q")
            let step: FakeBank.Step = { r in
                var body = try DFx.initStep(.exempt, edit: { $0.dialogID = placeholder })(r)
                body = patched(body, placeholder: placeholder, with: Array(raw.utf8))
                return patched(body, placeholder: placeholder, with: Array(raw.utf8))
            }
            let rig = Rig([step])
            let result = try await rig.open(try DFx.decoupledBPD())
            #expect(result.failure != nil, "\(raw)")
            #expect(await rig.counts().total == 1, "\(raw)")
        }
    }

    // MARK: Feedback.parameter (design §4.2: strict reader at the parameter's own position)

    private func feedback(_ parameters: [String], patch: (String, [UInt8])? = nil) throws -> (Feedback, Segment) {
        let entries: [[Field]] = [[.text("0020"), .text(""), .text("Synthetic")],
                                  [.text("3920"), .text(""), .text("Synthetic")] + parameters.map(Field.text)]
        let message = FinTSMessage(dialogID: DFx.dialog, messageNumber: 2,
                                   reference: MessageReference(dialogID: DFx.dialog, messageNumber: 2), encryptionHeader: nil,
                                   segments: [Segment(id: "HIRMG", number: 0, version: 2, elements: [[.text("0010"), .text(""), .text("Synthetic")]]),
                                              Segment(id: "HIRMS", number: 0, version: 2, reference: 4, elements: entries)])
        var wire = try message.serialized()
        if let (placeholder, bytes) = patch, let range = wire.range(of: Data(placeholder.utf8)) {
            wire.replaceSubrange(range, with: bytes)
        }
        let parsed = try FinTSMessage(parsing: wire)
        let hirms = try #require(parsed.segments.first { $0.id == "HIRMS" })
        let entry = try #require(try parsed.feedback().first { $0.code == "3920" })
        return (entry, hirms)
    }

    @Test func aBadParameterFailsAtItsOwnPosition() throws {
        let (entry, hirms) = try feedback(["921", "9a1"])
        #expect(try entry.parameter(1, .dig) { _ in true } == "921")
        let expected = FieldPosition(segmentID: "HIRMS", segmentNumber: hirms.number, element: 3, component: 5)
        #expect(throws: FinTSError.invalidValue(expected, .dig)) { try entry.parameter(2, .dig) { _ in true } }
        #expect(throws: FinTSError.invalidValue(expected, .dig)) { try entry.parameter(2, .dig) { $0 == "9a1" } }
        #expect(throws: FinTSError.invalidValue(expected, .an)) { try entry.parameter(2, .an) { _ in false } }
    }

    @Test func anParametersRejectControlCharactersAndLineBreaks() throws {
        for bytes: [UInt8] in [[0x50, 0x07, 0x51], [0x50, 0x0A, 0x51], [0x50, 0x7F, 0x51]] {
            let (entry, hirms) = try feedback(["PXQ"], patch: ("PXQ", bytes))
            let expected = FieldPosition(segmentID: "HIRMS", segmentNumber: hirms.number, element: 3, component: 4)
            #expect(throws: FinTSError.invalidValue(expected, .an), "\(bytes)") { try entry.parameter(1, .an) { _ in true } }
        }
    }

    @Test func anEmptyOrAbsentParameterIsNil() throws {
        let (entry, _) = try feedback(["921", "", "922"])
        #expect(try entry.parameter(2, .dig) { _ in false } == nil)
        #expect(try entry.parameter(2, .an) { _ in false } == nil)
        #expect(try entry.parameter(9, .dig) { _ in false } == nil)
        #expect(try entry.parameter(3, .dig) { _ in true } == "922")
    }

    // MARK: orders

    @Test func anApprovedOrderReportsTheCompletingRepliesCodes() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.required()), DFx.approved(data: [DFx.balance], edit: {
            $0.global.append(Code("3010", "Keine Eintraege"))
        })])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let reply = try #require(await order(dialog, saldo()).value)
        #expect(reply.codes.contains(FeedbackCode(step: .statusRequest, code: "3010", segment: nil)))
    }

    // MARK: preconditions (design §4.1; adjudication 1: `.invalidSystemID`)

    @Test func pinLengthCountsCharactersNotBytes() async throws {
        for pin in ["SNTL\u{00E4}", "\u{00E4}\u{00F6}\u{00FC}\u{00DF}\u{00E9}"] {
            let rig = Rig([DFx.initStep(.exempt)])
            let result = try await rig.open(try DFx.parameters([DFx.decoupledMethod()], minPIN: "5", maxPIN: "5"), pin: pin)
            #expect(result.value != nil, "\(pin.unicodeScalars.count) characters")
        }
    }

    @Test func anInvalidSystemIDIsRefusedBeforeSending() async throws {
        for system in ["0", String(repeating: "S", count: 31), " SNTLSYS", "SNTLSYS "] {
            let rig = Rig([DFx.initStep(.exempt)])
            #expect(try await rig.open(try DFx.decoupledBPD(), system: system).failure == .invalidSystemID, "\(system)")
            #expect(await rig.counts().total == 0, "\(system)")
        }
    }

    // MARK: HKTAN versions in the builders (PIN/TAN B.5.1 pp.58-59; B.5.2 p.65: process S exists only in #7)

    private func context(tanVersion: Int) throws -> PersonalMessage.Context {
        PersonalMessage.Context(user: try DFx.user(), pin: try FinTSPIN(DFx.pin),
                                security: try SecuritySetup(securityFunction: 923, tanMedium: nil), systemID: DFx.system,
                                dialogID: DFx.dialog, messageNumber: 2, now: DFx.start, timeZone: DFx.zone,
                                tanVersion: tanVersion)
    }

    @Test func statusQueriesExistOnlyInHKTANSeven() throws {
        #expect(throws: FinTSError.invalidArgument(.num)) {
            try PersonalMessage.status(try context(tanVersion: 6), reference: DFx.reference)
        }
        #expect(try PersonalMessage.status(try context(tanVersion: 7), reference: DFx.reference).segments
            .first { $0.id == "HKTAN" }?.version == 7)
        #expect(try PersonalMessage.submitTAN(try context(tanVersion: 6), reference: DFx.reference, tan: try FinTSTAN(DFx.tan))
            .segments.first { $0.id == "HKTAN" }?.version == 6)
    }

    @Test func hktanVersionsOtherThanSixAndSevenAreRefused() throws {
        for version in [5, 8] {
            let c = try context(tanVersion: version)
            #expect(throws: FinTSError.invalidArgument(.num), "\(version)") { try PersonalMessage.order(c, saldo(), tanSegment: true) }
            #expect(throws: FinTSError.invalidArgument(.num), "\(version)") {
                try PersonalMessage.submitTAN(c, reference: DFx.reference, tan: try FinTSTAN(DFx.tan))
            }
            var initial = c
            initial.dialogID = "0"; initial.messageNumber = 1
            #expect(throws: FinTSError.invalidArgument(.num), "\(version)") {
                try PersonalMessage.initialization(initial, bpdVersion: DFx.bpdVersion, product: try DFx.product(),
                                                   synchronize: false)
            }
        }
    }
}

final class Box<T>: @unchecked Sendable { var value: T? }
