// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// PR 3c, no-SCA path and everything shared by all paths: preconditions, init, reply checks, the HKEND rule,
/// HKSYN, orders and the read-only allowlist. Message layouts: Formals C.3-C.4 pp.49-62, C.8 pp.74-78,
/// B.7 pp.32-40, F pp.115-117; PIN/TAN B.4-B.5 pp.51-68, B.9 pp.77-79.
struct PersonalDialogTests {
    // MARK: preconditions: nothing is sent

    @Test func missingHIPINSIsRejectedBeforeSending() async throws {
        let rig = Rig([])
        let result = try await rig.open(try DFx.parameters([DFx.decoupledMethod()], pins: false))
        #expect(result.failure == .pinTanNotOffered)
        #expect(await rig.counts().total == 0)
    }

    @Test func unknownSecurityFunctionIsRejectedBeforeSending() async throws {
        let rig = Rig([])
        let result = try await rig.open(try DFx.decoupledBPD(), sf: 950)
        #expect(result.failure == .scaUnsupported(.noHKTAN7))
        #expect(await rig.counts().total == 0)
    }

    @Test func decoupledMethodInAVersionSixOnlyBankIsRejectedBeforeSending() async throws {
        let rig = Rig([])
        let params = try DFx.parameters([DFx.group6("921", dk: "Decoupled")], version: 6)
        let result = try await rig.open(params)
        #expect(result.failure == .scaUnsupported(.noHKTAN7))
        #expect(await rig.counts().total == 0)
    }

    @Test func decoupledPushIsRejectedBeforeSending() async throws {
        let rig = Rig([])
        let params = try DFx.parameters([DFx.group7("922", dk: "DecoupledPush", decoupled: ["30", "5", "2", "J", "J"])])
        let result = try await rig.open(params, sf: 922)
        #expect(result.failure == .scaUnsupported(.push))
        #expect(await rig.counts().total == 0)
    }

    @Test(arguments: ["HHD", "HHDUC", "HHDOPT1"]) func opticalMethodsAreRejectedBeforeSending(_ dk: String) async throws {
        let rig = Rig([])
        let result = try await rig.open(try DFx.entryBPD(dk: dk), sf: 923)
        #expect(result.failure == .scaUnsupported(.optical))
        #expect(await rig.counts().total == 0)
        let sync = try await Rig([]).synchronize(try DFx.entryBPD(dk: dk), sf: 923)
        #expect(sync.failure == .scaUnsupported(.optical))
    }

    @Test func requiredMediumWithSeveralActiveMediaAndNoMediumIsRejectedBeforeSending() async throws {
        let rig = Rig([])
        let result = try await rig.open(try DFx.entryBPD(mediumRequired: "2", activeMedia: "2"), sf: 923)
        #expect(result.failure == .scaUnsupported(.tanMediumRequired))
        #expect(await rig.counts().total == 0)
    }

    @Test func configuredMediumOrASingleMediumSatisfiesTheMediumRule() async throws {
        // A medium is configured: proceeds, and HKTAN process 4 carries it as DE12.
        let withMedium = Rig([DFx.initStep(.exempt)])
        let opened = try await withMedium.open(try DFx.entryBPD(mediumRequired: "2", activeMedia: "2"), sf: 923, medium: "PHONE1")
        #expect(opened.value != nil)
        let hktan = try #require(await withMedium.sent().first?.segment("HKTAN"))
        #expect(hktan.field(12) == .text("PHONE1"))
        // One active medium, or the medium not required: no error without a medium.
        for (required, active) in [("2", "1"), ("1", "2"), ("0", "")] {
            let rig = Rig([DFx.initStep(.exempt)])
            let result = try await rig.open(try DFx.entryBPD(mediumRequired: required, activeMedia: active), sf: 923)
            #expect(result.value != nil)
        }
    }

    @Test(arguments: ["1234", String(repeating: "A", count: 21)])
    func pinOutsideTheHIPINSLengthsIsRejectedBeforeSending(_ pin: String) async throws {
        let rig = Rig([])
        let result = try await rig.open(try DFx.decoupledBPD(), pin: pin)
        #expect(result.failure == .pinLengthRejected(5, 20))
        #expect(await rig.counts().total == 0)
        let sync = try await Rig([]).synchronize(try DFx.decoupledBPD(), pin: pin)
        #expect(sync.failure == .pinLengthRejected(5, 20))
    }

    @Test(arguments: ["12345", String(repeating: "A", count: 20)])
    func pinAtTheHIPINSBoundsIsAccepted(_ pin: String) async throws {
        let rig = Rig([DFx.initStep(.exempt)])
        let result = try await rig.open(try DFx.decoupledBPD(), pin: pin)
        #expect(result.value != nil)
    }

    @Test func pinLengthIsNotCheckedWhenHIPINSGivesNoLimits() async throws {
        let rig = Rig([DFx.initStep(.exempt)])
        let result = try await rig.open(try DFx.parameters([DFx.decoupledMethod()], minPIN: "", maxPIN: ""), pin: "1")
        #expect(result.value != nil)
    }

    // MARK: init, no SCA

    @Test func exemptInitOpensWithOneRequestAndNoEnd() async throws {
        let rig = Rig([DFx.initStep(.exempt, allowed: ["921", "922"])])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let counts = await rig.counts()
        #expect(counts.total == 1 && counts.ends == 0)
        #expect(rig.trace.events == [.noApprovalNeeded])
        let first = try #require(await rig.sent().first)
        #expect(first.ids == ["HNSHK", "HKIDN", "HKVVB", "HKTAN", "HNSHA"])
        #expect(first.dialogID == "0" && first.number == 1)
        #expect(first.segment("HKVVB")?.field(2) == .text(String(DFx.bpdVersion)))
        #expect(first.segment("HKIDN")?.field(4) == .text(DFx.system))
        #expect(first.segment("HNSHK")?.field(3) == .text("921"))
        #expect(first.segment("HKTAN")?.field(2) == .text("4") && first.segment("HKTAN")?.field(3) == .text("HKIDN"))
        #expect(first.userSignature == [.text(DFx.pin)])
        #expect(first.count(of: DFx.pin) == 1)
        #expect(await dialog.allowedSecurityFunctions == [921, 922])
        let data = await dialog.initializationSegments.map(\.id)
        #expect(data.contains("HIUPA"))
        #expect(!data.contains { ["HIRMG", "HIRMS", "HITAN", "HNSHK", "HNSHA"].contains($0) })
    }

    @Test func allowedSecurityFunctionsAreEmptyWithout3920() async throws {
        let rig = Rig([DFx.initStep(.exempt)])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await dialog.allowedSecurityFunctions.isEmpty)
    }

    @Test(arguments: [DFx.SCA.noref, .norefWith0030, .exemptWithReference])
    func everyNoScaSignalCompletesTheInitWithoutPolling(_ sca: DFx.SCA) async throws {
        let rig = Rig([DFx.initStep(sca)])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.value != nil)
        #expect(rig.trace.events == [.noApprovalNeeded])
        #expect(await rig.counts().total == 1)
        #expect(rig.trace.sleeps.isEmpty && rig.trace.confirms == 0)
    }

    @Test func missingOrDuplicateHITANFailsWithMissingTANResponseAndEnds() async throws {
        let none = Rig([DFx.initStep(.exempt, edit: { $0.data.removeAll { $0.segment.id == "HITAN" } })])
        let noneResult = try await none.open(try DFx.decoupledBPD())
        #expect(violation(noneResult.failure)?.1 == .missingTANResponse)
        #expect(violation(noneResult.failure)?.0 == .initialization)
        let counts = await none.counts()
        #expect(counts.total == 2 && counts.ends == 1)

        let twice = Rig([DFx.initStep(.exempt, edit: { rep in rep.data += rep.data.filter { $0.segment.id == "HITAN" } })])
        let twiceResult = try await twice.open(try DFx.decoupledBPD())
        #expect(violation(twiceResult.failure)?.1 == .missingTANResponse)
        #expect(await twice.counts().ends == 1)
    }

    @Test(arguments: ["", String(repeating: "R", count: 36), " SNTLREF"])
    func aMalformedHITANReferenceFailsClosedAndEnds(_ reference: String) async throws {
        let rig = Rig([wireText(reference, DFx.initStep(.required(ref: serializable(reference))))])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure != nil)
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
        #expect(rig.trace.sleeps.isEmpty)
    }

    @Test func noScaSignalAndNoApprovalRequestIsUnclearAndEnds() async throws {
        let rig = Rig([DFx.initStep(.none)])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .unexpectedResponse(.initialization, .unclearAuthentication))
        let counts = await rig.counts()
        #expect(counts.total == 2 && counts.ends == 1)
    }

    @Test func bankSignatureSegmentsInsideTheEnvelopeAreIgnored() async throws {
        let rig = Rig([DFx.initStep(.exempt, edit: { $0.bankSecurity = true })])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(!(await dialog.initializationSegments).contains { ["HNSHK", "HNSHA"].contains($0.id) })
    }

    // MARK: reply checks on reply 1 (dialog ID unknown: no HKEND)

    @Test func reply1StructureViolationsEndWithoutHKEND() async throws {
        let cases: [(String, @Sendable (inout Rep) -> Void, ResponseViolation)] = [
            ("unencrypted", { $0.envelope = false }, .unencrypted),
            ("number", { $0.number = 2 }, .messageNumber),
            ("no reference", { $0.reference = .none }, .missingReference),
            ("reference number", { $0.reference = .explicit(DFx.dialog, 5) }, .referenceMismatch),
            ("reference dialog", { $0.reference = .explicit("SNTLOTHER", 1) }, .referenceMismatch),
            ("dialog zero", { $0.dialogID = "0"; $0.reference = .explicit("0", 1) }, .dialogID)
        ]
        for (name, edit, expected) in cases {
            let rig = Rig([DFx.initStep(.exempt, edit: edit)])
            let result = try await rig.open(try DFx.decoupledBPD())
            #expect(violation(result.failure)?.0 == .initialization, "\(name)")
            #expect(violation(result.failure)?.1 == expected, "\(name)")
            let counts = await rig.counts()
            #expect(counts.total == 1 && counts.ends == 0, "\(name)")
        }
    }

    @Test func structureIsCheckedBeforeFeedback() async throws {
        let rig = Rig([DFx.failing([Code("9210", "Synthetic error")], edit: { $0.number = 2 })])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(violation(result.failure)?.1 == .messageNumber)
    }

    @Test func undecodableBodiesAreTerminalWithoutHKEND() async throws {
        let rig = Rig([{ _ in Data("not base64!".utf8) }])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .bodyNotBase64)
        let counts = await rig.counts()
        #expect(counts.total == 1 && counts.ends == 0)
        let garbage = Rig([{ _ in FinTSHTTPBody.encode(Data("HNHBK:1:3+garbage'".utf8)) }])
        let parsed = try await garbage.open(try DFx.decoupledBPD())
        #expect(parsed.failure != nil)
        #expect(await garbage.counts().ends == 0)
    }

    // MARK: abort form

    @Test(arguments: [1, 9999]) func abortOnReply1IsBankAbortedWithoutHKEND(_ number: Int) async throws {
        let rig = Rig([DFx.abort(number: number)])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .bankAborted([FeedbackCode(step: .initialization, code: "9010", segment: nil)]))
        let counts = await rig.counts()
        #expect(counts.total == 1 && counts.ends == 0)
    }

    @Test func abortMayCarryHIRMSAndAnyHeaderDialogID() async throws {
        let withSegment = Rig([DFx.abort(withHIRMS: true)])
        #expect(try await withSegment.open(try DFx.decoupledBPD()).failure != nil)
        #expect(await withSegment.counts().ends == 0)
    }

    @Test func abortInAnOpenDialogUsesTheKnownDialogOrUnbekanntAndSendsNoEnd() async throws {
        for (dialog, number) in [("unbekannt", 1), (DFx.dialog, 2), (DFx.dialog, 9999), ("unbekannt", 2)] {
            let rig = Rig([DFx.initStep(.exempt), DFx.abort(dialog: dialog, number: number)])
            let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
            let result = await order(opened, saldo())
            guard case .bankAborted(let codes)? = result.failure else { Issue.record("expected bankAborted for \(dialog)/\(number)"); continue }
            #expect(codes.map(\.code) == ["9010"])
            #expect(codes.first?.step == .order)
            let counts = await rig.counts()
            #expect(counts.total == 2 && counts.ends == 0)
            await opened.end()
            #expect(await rig.counts().ends == 0)
        }
    }

    @Test func abortWithoutAnErrorIsUnexpectedAndSendsNoEnd() async throws {
        let init1 = Rig([DFx.abort([Code("0010", "Synthetic note")])])
        let first = try await init1.open(try DFx.decoupledBPD())
        #expect(first.failure == .unexpectedResponse(.initialization, .abortWithoutError))
        #expect(await init1.counts().ends == 0)

        let later = Rig([DFx.initStep(.exempt), DFx.abort([Code("0010", "Synthetic note")], dialog: DFx.dialog, number: 2)])
        let opened = try #require(try await later.open(try DFx.decoupledBPD()).value)
        #expect(await order(opened, saldo()).failure == .unexpectedResponse(.order, .abortWithoutError))
        #expect(await later.counts().ends == 0) // reading: an abort message was received
    }

    @Test func notAnAbortFormFallsThroughToTheEnvelopeCheck() async throws {
        // Reply 1 under a real dialog ID is not an abort (D is unknown, so only unbekannt qualifies).
        let wrongDialog = Rig([DFx.abort(dialog: DFx.dialog, number: 1)])
        let first = try await wrongDialog.open(try DFx.decoupledBPD())
        #expect(first.failure == .unexpectedResponse(.initialization, .unencrypted))
        #expect(await wrongDialog.counts().ends == 0)

        // Number 5 is not in {1, 9999, m}; extra segments are not an abort form: unencrypted, then HKEND.
        for step in [DFx.abort(dialog: DFx.dialog, number: 5), DFx.abort(dialog: DFx.dialog, number: 2, extraSegment: true)] {
            let rig = Rig([DFx.initStep(.exempt), step])
            let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
            #expect(await order(opened, saldo()).failure == .unexpectedResponse(.order, .unencrypted))
            let counts = await rig.counts()
            #expect(counts.total == 3 && counts.ends == 1)
        }
    }

    // MARK: structure violations in later replies (D known: HKEND sent)

    @Test func orderReplyStructureViolationsSendOneEnd() async throws {
        let cases: [(String, @Sendable (inout Rep) -> Void, ResponseViolation)] = [
            ("unencrypted", { $0.envelope = false }, .unencrypted),
            ("number", { $0.number = 3 }, .messageNumber),
            ("no reference", { $0.reference = .none }, .missingReference),
            ("reference", { $0.reference = .explicit(DFx.dialog, 9) }, .referenceMismatch),
            ("dialog", { $0.dialogID = "SNTLOTHER"; $0.reference = .explicit("SNTLOTHER", 2) }, .dialogID)
        ]
        for (name, edit, expected) in cases {
            let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt, edit: edit)])
            let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
            let result = await order(opened, saldo())
            #expect(violation(result.failure)?.0 == .order, "\(name)")
            #expect(violation(result.failure)?.1 == expected, "\(name)")
            let counts = await rig.counts()
            #expect(counts.total == 3 && counts.ends == 1, "\(name)")
        }
    }

    // MARK: classified bank errors and the HKEND rule

    @Test(arguments: ["9340", "9350", "9360", "9910", "9942"])
    func authenticationFailureCodesNeverGetAnEnd(_ code: String) async throws {
        for onSegment in [nil, "HKVVB"] as [String?] {
            let rig = Rig([DFx.failing([Code(code)], on: onSegment)])
            let result = try await rig.open(try DFx.decoupledBPD())
            #expect(result.failure == .authenticationFailed(code))
            let counts = await rig.counts()
            #expect(counts.total == 1 && counts.ends == 0)
        }
    }

    @Test(arguments: ["9330", "9930", "9931"])
    func lockCodesNeverGetAnEnd(_ code: String) async throws {
        let rig = Rig([DFx.failing([Code(code)])])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .accessLocked(code))
        #expect(await rig.counts().ends == 0)
    }

    @Test func pinFailureOnAnOrderIsClassifiedAndLaterEndIsANoOp() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.failing([Code("9942")], on: "HKSAL")])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await order(opened, saldo()).failure == .authenticationFailed("9942"))
        await opened.end()
        await opened.end()
        let counts = await rig.counts()
        #expect(counts.total == 2 && counts.ends == 0)
    }

    @Test func aLockWarningTogetherWithAnErrorSuppressesTheEnd() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.failing([Code("3938", "Synthetic"), Code("9210", "Synthetic")], on: "HKSAL")])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await order(opened, saldo()).failure != nil)
        #expect(await rig.counts().ends == 0)
    }

    @Test func aLockCodeAsAWarningStopsTheDialogWithoutAnEnd() async throws {
        // Adjudication: 3931 and 3938 are lock codes although the bank sends them as warnings (§4.5 sets);
        // the dialog stops as locked and never sends HKEND, even on an otherwise successful init.
        let rig = Rig([DFx.initStep(.exempt, edit: { $0.global.append(Code("3931", "Synthetic warning")) })])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .accessLocked("3931"))
        #expect(await rig.counts().ends == 0)
    }

    @Test func code9800NeverGetsAnEnd() async throws {
        let onInit = Rig([DFx.failing([Code("9800", "Dialog abgebrochen")])])
        let initResult = try await onInit.open(try DFx.decoupledBPD())
        guard case .bankRejected(let step, let codes)? = initResult.failure else { Issue.record("expected bankRejected"); return }
        #expect(step == .initialization && codes.map(\.code).contains("9800"))
        #expect(await onInit.counts().ends == 0)

        let onOrder = Rig([DFx.initStep(.exempt), DFx.failing([Code("9800", "Dialog abgebrochen")], on: "HKSAL")])
        let opened = try #require(try await onOrder.open(try DFx.decoupledBPD()).value)
        #expect(await order(opened, saldo()).failure != nil)
        #expect(await onOrder.counts().ends == 0)
    }

    @Test func otherErrorsOnAnOrderAreBankRejectedAndSendOneEnd() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.failing([Code("9210", "Synthetic", ["SNTLPARAM"])], on: "HKSAL")])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let result = await order(opened, saldo())
        guard case .bankRejected(let step, let codes)? = result.failure else { Issue.record("expected bankRejected"); return }
        #expect(step == .order)
        #expect(codes.contains(FeedbackCode(step: .order, code: "9210", segment: "HKSAL")))
        #expect(!allText(result.failure).contains("SNTLPARAM") && !allText(result.failure).contains("Synthetic"))
        let counts = await rig.counts()
        #expect(counts.total == 3 && counts.ends == 1)
    }

    @Test func otherErrorsOnReply1AreBankRejectedAndEnd() async throws {
        let rig = Rig([DFx.failing([Code("9210")], on: "HKVVB")])
        let result = try await rig.open(try DFx.decoupledBPD())
        guard case .bankRejected(let step, let codes)? = result.failure else { Issue.record("expected bankRejected"); return }
        #expect(step == .initialization && codes.contains(FeedbackCode(step: .initialization, code: "9210", segment: "HKVVB")))
        let counts = await rig.counts()
        #expect(counts.total == 2 && counts.ends == 1) // D is known from a structurally valid reply 1
    }

    // MARK: transport

    @Test func transportFailureOnReply1SendsNothingMore() async throws {
        let rig = Rig([DFx.transportFailure])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure != nil)
        let counts = await rig.counts()
        #expect(counts.total == 1 && counts.ends == 0)
    }

    @Test func transportFailureOnAnOrderTriesExactlyOneEnd() async throws {
        for end in [nil, DFx.transportFailure] as [FakeBank.Step?] {
            let rig = Rig([DFx.initStep(.exempt), DFx.transportFailure], end: end)
            let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
            let result = await order(opened, saldo())
            #expect(result.failure != nil)
            let counts = await rig.counts()
            #expect(counts.total == 3 && counts.ends == 1)
            await opened.end()
            #expect(await rig.counts().total == 3)
        }
    }

    @Test func theOriginalErrorWinsOverAFailingEnd() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.failing([Code("9210")], on: "HKSAL")],
                      end: DFx.failing([Code("9210")]))
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let result = await order(opened, saldo())
        guard case .bankRejected(.order, _)? = result.failure else { Issue.record("original error expected"); return }
    }

    // MARK: end()

    @Test func endSendsOneHKENDWithTheSamePinProfileAndSecurityFunction() async throws {
        let rig = Rig([DFx.initStep(.exempt)])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        await opened.end()
        await opened.end()
        let all = await rig.sent()
        #expect(all.count == 2)
        let end = all[1]
        #expect(end.ids == ["HNSHK", "HKEND", "HNSHA"])
        #expect(end.dialogID == DFx.dialog && end.number == 2)
        #expect(end.segment("HKEND")?.field(2) == .text(DFx.dialog))
        #expect(end.segment("HNSHK")?.field(2, 1) == .text("PIN") && end.segment("HNSHK")?.field(2, 2) == .text("2"))
        #expect(end.segment("HNSHK")?.field(3) == .text("921"))
        #expect(end.segment("HNSHK")?.field(7, 3) == .text(DFx.system))
        #expect(end.userSignature == [.text(DFx.pin)])
    }

    @Test func endSwallowsAFailingOrMalformedEndReply() async throws {
        let replies: [FakeBank.Step] = [
            DFx.failing([Code("9210")]), DFx.abort(), DFx.transportFailure,
            { r in try Rep(envelope: false, global: [Code("0100")]).http(r) },
            { r in try Rep(dialogID: "SNTLOTHER", global: [Code("0100")]).http(r) },
            { r in try Rep(global: [Code("0010")]).http(r) }
        ]
        for reply in replies {
            let rig = Rig([DFx.initStep(.exempt)], end: reply)
            let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
            await opened.end()
            await opened.end()
            #expect(await rig.counts().ends == 1)
        }
    }

    // MARK: 3920

    @Test func methodMissingFrom3920FailsWithTheAllowedListAndEnds() async throws {
        let rig = Rig([DFx.initStep(.exempt, allowed: ["922", "923"])])
        let result = try await rig.open(try DFx.decoupledBPD())
        #expect(result.failure == .methodNotAllowed([922, 923]))
        let counts = await rig.counts()
        #expect(counts.total == 2 && counts.ends == 1)
        // Also when SCA was requested: it fails before any polling.
        let sca = Rig([DFx.initStep(.required(), allowed: ["923"])])
        #expect(try await sca.open(try DFx.decoupledBPD()).failure == .methodNotAllowed([923]))
        #expect(await sca.counts().total == 2 && sca.trace.sleeps.isEmpty)
    }

    @Test func every3920ParameterPositionIsReadStrictly() async throws {
        let ten = (0..<9).map { String(910 + $0) } + ["921"]
        let ok = Rig([DFx.initStep(.exempt, allowed: ten)])
        let dialog = try #require(try await ok.open(try DFx.decoupledBPD()).value)
        #expect(await dialog.allowedSecurityFunctions == ten.compactMap(Int.init))
        for bad in ["92", "1000", "899", "9a1", "9 1", "0921"] {
            for position in [0, 9] {
                var list = ten
                list[position] = bad
                let rig = Rig([DFx.initStep(.exempt, allowed: list)])
                let result = try await rig.open(try DFx.decoupledBPD())
                #expect(result.failure != nil, "\(bad) at \(position)")
                let counts = await rig.counts()
                #expect(counts.others == 1 && counts.ends == 1, "\(bad) at \(position)")
            }
        }
    }

    // MARK: synchronise

    @Test func synchronizeSendsHKSYNAsPartyZeroAndEndsAfterwards() async throws {
        let rig = Rig([DFx.initStep(.exempt, allowed: ["921", "922"], syn: DFx.system)])
        let result = try #require(try await rig.synchronize(try DFx.decoupledBPD()).value)
        #expect(result.systemID == DFx.system)
        #expect(result.allowedSecurityFunctions == [921, 922])
        #expect(!String(describing: result).contains(DFx.system))
        let all = await rig.sent()
        #expect(all.count == 2)
        #expect(all[0].ids == ["HNSHK", "HKIDN", "HKVVB", "HKTAN", "HKSYN", "HNSHA"])
        #expect(all[0].segment("HKSYN")?.field(2) == .text("0"))
        #expect(all[0].segment("HKIDN")?.field(4) == .text("0"))
        #expect(all[0].segment("HNSHK")?.field(7, 3) == .text("0"))
        #expect(all[1].isEnd && all[1].segment("HNSHK")?.field(7, 3) == .text("0"))
        #expect(all[1].segment("HKEND")?.field(2) == .text(DFx.dialog))
    }

    @Test func hisynInTheFinalStatusReplyIsFound() async throws {
        let rig = Rig([DFx.initStep(.required()), DFx.pending(), DFx.approved(syn: "SNTLSYS02")])
        let result = try #require(try await rig.synchronize(try DFx.decoupledBPD()).value)
        #expect(result.systemID == "SNTLSYS02")
        let counts = await rig.counts()
        #expect(counts.others == 3 && counts.ends == 1)
    }

    @Test func hisynInReply1IsFoundWhenTheStatusReplyHasNone() async throws {
        let rig = Rig([DFx.initStep(.required(), syn: "SNTLSYS03"), DFx.approved()])
        let result = try #require(try await rig.synchronize(try DFx.decoupledBPD()).value)
        #expect(result.systemID == "SNTLSYS03")
        #expect(await rig.counts().ends == 1)
    }

    @Test func missingHISYNFailsAndStillEnds() async throws {
        let rig = Rig([DFx.initStep(.exempt)])
        let result = try await rig.synchronize(try DFx.decoupledBPD())
        #expect(result.failure == .unexpectedResponse(.initialization, .missingSystemID))
        let counts = await rig.counts()
        #expect(counts.others == 1 && counts.ends == 1)
    }

    @Test(arguments: ["0", "", " SNTLSYS", "SNTLSYS ", String(repeating: "S", count: 31)])
    func aMalformedSystemIDIsMissing(_ id: String) async throws {
        let rig = Rig([wireText(id, DFx.initStep(.exempt, syn: serializable(id)))])
        let result = try await rig.synchronize(try DFx.decoupledBPD())
        #expect(result.failure == .unexpectedResponse(.initialization, .missingSystemID))
        #expect(await rig.counts().ends == 1)
    }

    @Test func aThirtyCharacterSystemIDIsAccepted() async throws {
        let id = String(repeating: "S", count: 30)
        let rig = Rig([DFx.initStep(.exempt, syn: id)])
        #expect(try await rig.synchronize(try DFx.decoupledBPD()).value?.systemID == id)
    }

    @Test func onlyAVersionFourHISYNCounts() async throws {
        let rig = Rig([DFx.initStep(.exempt, edit: { $0.data.append(DFx.hisyn("SNTLSYS04", version: 3)) })])
        let result = try await rig.synchronize(try DFx.decoupledBPD())
        #expect(result.failure == .unexpectedResponse(.initialization, .missingSystemID))
    }

    @Test func twoHISYNSegmentsAreNotExactlyOne() async throws {
        let rig = Rig([DFx.initStep(.exempt, syn: "SNTLSYS05", edit: { $0.data.append(DFx.hisyn("SNTLSYS06")) })])
        let result = try await rig.synchronize(try DFx.decoupledBPD())
        #expect(result.failure == .unexpectedResponse(.initialization, .missingSystemID))
        #expect(await rig.counts().ends == 1)
    }

    @Test func synchronizeChecks3920AndReplyStructureLikeOpen() async throws {
        let notAllowed = Rig([DFx.initStep(.exempt, allowed: ["922"], syn: DFx.system)])
        #expect(try await notAllowed.synchronize(try DFx.decoupledBPD()).failure == .methodNotAllowed([922]))
        #expect(await notAllowed.counts().ends == 1)
        let pinFailure = Rig([DFx.failing([Code("9942")])])
        #expect(try await pinFailure.synchronize(try DFx.decoupledBPD()).failure == .authenticationFailed("9942"))
        #expect(await pinFailure.counts().ends == 0)
        let unencrypted = Rig([DFx.initStep(.exempt, syn: DFx.system, edit: { $0.envelope = false })])
        #expect(violation(try await unencrypted.synchronize(try DFx.decoupledBPD()).failure)?.1 == .unencrypted)
        #expect(await unencrypted.counts().total == 1)
    }

    // MARK: orders

    @Test func anOrderWithTANRequiredCarriesHKTANAndReturnsItsDataSegments() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt, data: [DFx.balance, DFx.upd])])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let reply = try #require(await order(opened, saldo()).value)
        #expect(reply.segments.map(\.id) == ["HISAL", "HIUPA"])
        #expect(reply.codes.contains { $0.code == "0020" && $0.segment == "HKSAL" })
        #expect(reply.continuation == nil)
        let sent = try #require(await rig.sent().last)
        #expect(sent.ids == ["HNSHK", "HKSAL", "HKTAN", "HNSHA"])
        #expect(sent.dialogID == DFx.dialog && sent.number == 2)
        #expect(sent.segment("HKTAN")?.field(2) == .text("4") && sent.segment("HKTAN")?.field(3) == .text("HKSAL"))
        #expect(sent.segment("HNSHK")?.field(7, 3) == .text(DFx.system))
        #expect(sent.userSignature == [.text(DFx.pin)] && sent.count(of: DFx.pin) == 1)
        #expect(rig.trace.events == [.noApprovalNeeded, .noApprovalNeeded])
        #expect(await rig.counts().ends == 0)
    }

    @Test func anOrderHIPINSMarksNoTANOmitsHKTAN() async throws {
        let params = try DFx.parameters([DFx.decoupledMethod()], pairs: ["HKSAL", "N", "HKKAZ", "J", "HKTAN", "J"])
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(noTAN: true), DFx.orderStep(.exempt, id: "HKKAZ", data: [DFx.statements])])
        let opened = try #require(try await rig.open(params).value)
        let first = try #require(await order(opened, saldo()).value)
        #expect(first.segments.map(\.id) == ["HISAL"])
        let second = try #require(await order(opened, statementsRequest()).value)
        #expect(second.segments.map(\.id) == ["HIKAZ"])
        let all = await rig.sent()
        #expect(all[1].ids == ["HNSHK", "HKSAL", "HNSHA"] && all[1].number == 2)
        #expect(all[2].ids == ["HNSHK", "HKKAZ", "HKTAN", "HNSHA"] && all[2].number == 3)
        #expect(rig.trace.events == [.noApprovalNeeded, .noApprovalNeeded]) // none for the HKTAN-less order
    }

    @Test func anOrderAbsentFromHIPINSStillGetsHKTAN() async throws {
        let params = try DFx.parameters([DFx.decoupledMethod()], pairs: ["HKTAN", "J"])
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt)])
        let opened = try #require(try await rig.open(params).value)
        _ = await order(opened, saldo())
        #expect(await rig.sent().last?.ids.contains("HKTAN") == true) // reading: only an explicit N omits it
    }

    @Test func messageNumbersAndTheEndFollowTheOrders() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt), DFx.orderStep(.exempt)])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        _ = await order(opened, saldo())
        _ = await order(opened, saldo())
        await opened.end()
        #expect(await rig.sent().map(\.number) == [1, 2, 3, 4])
        let secrefs = await rig.sent().compactMap { sent -> Int? in
            if case .text(let text)? = sent.segment("HNSHK")?.field(8) { Int(text) } else { nil }
        }
        #expect(secrefs.count == 4 && secrefs == secrefs.sorted() && Set(secrefs).count == 4)
    }

    @Test func continuationTokenIsReadFromA3040ReferencingTheOrder() async throws {
        let token = String(repeating: "T", count: 35)
        let rig = Rig([DFx.initStep(.exempt),
                       DFx.orderStep(.exempt, codes: [Code("0020"), Code("3040", "Es liegen weitere Informationen vor", [token])])])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await order(opened, saldo()).value?.continuation == token)
    }

    @Test(arguments: ["", String(repeating: "T", count: 36), " SNTLPAGE", "SNTLPAGE "])
    func aMalformedContinuationTokenFailsAndEnds(_ token: String) async throws {
        let step = DFx.orderStep(.exempt, codes: [Code("0020"), Code("3040", "Es liegen weitere Informationen vor",
                                                                    [serializable(token)])])
        let rig = Rig([DFx.initStep(.exempt), wireText(token, step)])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await order(opened, saldo()).failure == .unexpectedResponse(.order, .invalidContinuation))
        let counts = await rig.counts()
        #expect(counts.total == 3 && counts.ends == 1)
    }

    @Test func aContinuationTokenWithAControlCharacterFailsClosed() async throws {
        let step: FakeBank.Step = { r in
            let body = try DFx.orderStep(.exempt, codes: [Code("0020"), Code("3040", "Weitere Informationen", ["PAGEXXPAGE"])])(r)
            return patched(body, placeholder: "PAGEXXPAGE", with: Array("PAGE".utf8) + [0x07, 0x7F] + Array("PAGE".utf8))
        }
        let rig = Rig([DFx.initStep(.exempt), step])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await order(opened, saldo()).failure == .unexpectedResponse(.order, .invalidContinuation))
        #expect(await rig.counts().ends == 1)
    }

    @Test func aMissingTANResponseOnAnOrderFailsAndEnds() async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt, edit: { $0.data.removeAll { $0.segment.id == "HITAN" } })])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        #expect(await order(opened, saldo()).failure == .unexpectedResponse(.order, .missingTANResponse))
        #expect(await rig.counts().ends == 1)
    }

    // MARK: read-only allowlist

    @Test(arguments: ["HKCCS", "HKUEB", "HKCAZ", "HKSPA", "HKWPD", "HKTAN", "HKEND", "HKIDN", "HKSYN", "HKVVB", "HKSAl", "hksal", ""])
    func nonReadOnlySegmentsAreRejectedBeforeSendingAndTheDialogStaysUsable(_ id: String) async throws {
        let rig = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt)])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let forbidden = Segment(id: id, number: 0, version: 1, elements: [[.text("x")]])
        guard case .notReadOnly? = await order(opened, forbidden).failure else { Issue.record("expected notReadOnly for \(id)"); return }
        #expect(await rig.counts().total == 1)
        #expect(await order(opened, saldo()).value != nil)
        #expect(await rig.counts().total == 2)
    }

    @Test func theRejectedSegmentIDIsNamedInTheError() async throws {
        let rig = Rig([DFx.initStep(.exempt)])
        let opened = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let result = await order(opened, Segment(id: "HKCCS", number: 0, version: 1, elements: [[.text("x")]]))
        #expect(result.failure == .notReadOnly("HKCCS"))
    }

    @Test func everySegmentIDOnTheWireIsFromTheAllowlist() async throws {
        let allowed: Set = ["HNHBK", "HNVSK", "HNVSD", "HNHBS", "HNSHK", "HNSHA", "HKIDN", "HKVVB", "HKTAN", "HKSYN", "HKEND",
                            "HKSAL", "HKKAZ"]
        var seen: Set<String> = []
        // Plain dialog with both orders, decoupled polling, TAN entry and synchronisation.
        let plain = Rig([DFx.initStep(.exempt), DFx.orderStep(.exempt), DFx.orderStep(.exempt, id: "HKKAZ", data: [DFx.statements])])
        let opened = try #require(try await plain.open(try DFx.decoupledBPD()).value)
        _ = await order(opened, saldo())
        _ = await order(opened, statementsRequest())
        _ = await order(opened, Segment(id: "HKCCS", number: 0, version: 1, elements: [[.text("x")]]))
        await opened.end()
        let decoupled = Rig([DFx.initStep(.required()), DFx.pending(), DFx.approved()])
        await (try #require(try await decoupled.open(try DFx.decoupledBPD()).value)).end()
        let entry = Rig([DFx.initStep(.required(with3955: false)), DFx.submitted()], tans: [DFx.tan])
        await (try #require(try await entry.open(try DFx.entryBPD(), sf: 923).value)).end()
        let sync = Rig([DFx.initStep(.exempt, syn: DFx.system)])
        _ = try await sync.synchronize(try DFx.decoupledBPD())
        for rig in [plain, decoupled, entry, sync] {
            for request in await rig.sent() {
                seen.formUnion(request.ids)
                seen.formUnion(["HNHBK", "HNHBS", request.message.encryptionHeader?.id ?? "HNVSK", "HNVSD"])
            }
        }
        #expect(seen.subtracting(allowed).isEmpty)
        #expect(seen.isSuperset(of: ["HKIDN", "HKVVB", "HKTAN", "HKSYN", "HKEND", "HKSAL", "HKKAZ"]))
    }
}

/// Text with a boundary space cannot be serialized (the encoder rejects it), so the reply is built with a
/// same-length placeholder and the real bytes are patched onto the wire.
private func serializable(_ text: String) -> String {
    text.first == " " || text.last == " " ? text.replacingOccurrences(of: " ", with: "Q") : text
}

private func wireText(_ text: String, _ step: @escaping FakeBank.Step) -> FakeBank.Step {
    let placeholder = serializable(text)
    guard placeholder != text else { return step }
    return { request in patched(try step(request), placeholder: placeholder, with: Array(text.utf8)) }
}
