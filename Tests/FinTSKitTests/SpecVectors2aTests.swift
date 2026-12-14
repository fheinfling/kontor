// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
import FinTSKit

/// Page numbers are the source documents' page markers.
/// F: Formals (2017-10-06), pp.23–24, 35, 39–40, 45, 51, 53–54, 62–66, 87, 115, 128, 134, 141.
/// P: Security PIN/TAN (2020-07-10), pp.45–46, 64–66.
/// HTTP framing, failure ordering and redaction are probe policies, not additional FinTS requirements.
/// All wire bytes, escaping and lengths are constructed without the FinTSKit serializer.
@Suite(.serialized)
struct SpecVectors2aTests {
    private let productID = "TESTPRODUCTID"
    private let dialogID = "TESTDIALOG42"
    private enum FixtureError: Error { case nonLatin1, unexpectedRequest }
    private final class SendFailure: Error, Sendable {}

    private actor Bank {
        enum Reply: Sendable { case body(Data), failure(SendFailure) }
        let replies: [Reply]
        private(set) var requests: [Data] = []
        init(_ replies: [Reply]) { self.replies = replies }
        func send(_ request: Data) throws -> Data {
            let index = requests.count
            requests.append(request)
            guard replies.indices.contains(index) else { throw FixtureError.unexpectedRequest }
            switch replies[index] {
            case .body(let body): return body
            case .failure(let error): throw error
            }
        }
    }

    // Never give Swift Testing an actual wire, model, unexpected error, or reflected value to print.
    private func equal<T: Equatable>(_ actual: T, _ expected: T,
                                     sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }
    private func check(sourceLocation: SourceLocation = #_sourceLocation,
                       _ action: () async throws -> Void) async {
        do { try await action() }
        catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }
    private func redacted<T>(_ value: T, sourceLocation: SourceLocation = #_sourceLocation) {
        var output = ""
        dump(value, to: &output)
        for rendering in [String(describing: value), String(reflecting: value), output] {
            for marker in [productID, dialogID, "testuser", "FIXTURE-ECHO", "HNHBK:", "SE5IQks6"] {
                equal(rendering.contains(marker), false, sourceLocation: sourceLocation)
            }
        }
    }
    private func failure(sourceLocation: SourceLocation = #_sourceLocation,
                         matching: (any Error) -> Bool, _ action: () async throws -> Void) async {
        do {
            try await action()
            Issue.record("Expected terminal failure", sourceLocation: sourceLocation)
        } catch {
            equal(matching(error), true, sourceLocation: sourceLocation)
            redacted(error, sourceLocation: sourceLocation)
        }
    }
    private func protocolFailure(_ expected: FinTSError, sourceLocation: SourceLocation = #_sourceLocation,
                                 _ action: () async throws -> Void) async {
        await failure(sourceLocation: sourceLocation, matching: { ($0 as? FinTSError) == expected }, action)
    }

    private func bytes(_ text: String) throws -> Data {
        var result = Data()
        for scalar in text.unicodeScalars {
            guard let byte = UInt8(exactly: scalar.value) else { throw FixtureError.nonLatin1 }
            result.append(byte)
        }
        return result
    }
    private func escaped(_ text: String) -> String {
        text.map { "+:'?@".contains($0) ? "?" + String($0) : String($0) }.joined()
    }
    // F pp.23–24, 128: size is the complete Latin-1 message, including the fixed-width size field.
    private func frame(_ body: String, segmentCount: Int, dialog: String = "TESTDIALOG42",
                       number: Int = 1, reference: String? = "TESTDIALOG42:1",
                       version: Int = 300) throws -> Data {
        let prefix = "HNHBK:1:3+"
        let tail = "+\(version)+\(escaped(dialog))+\(number)"
            + (reference.map { "+" + $0 } ?? "") + "'" + body
            + "HNHBS:\(segmentCount + 2):1+\(number)'"
        let count = try bytes(prefix + tail).count + 12
        let digits = String(count)
        return try bytes(prefix + String(repeating: "0", count: 12 - digits.count) + digits + tail)
    }
    private func hibpa(_ number: Int = 3, version: Int = 3, fields: String? = nil) -> String {
        "HIBPA:\(number):\(version):3+"
            + (fields ?? "7+280:12345678+Testbank+1+1+300+4096+30+60") + "'"
    }
    private func initReply(dialog: String = "TESTDIALOG42", number: Int = 1,
                           reference: String? = "TESTDIALOG42:1") throws -> Data {
        try frame("HIRMG:2:2+0010::FIXTURE-ECHO TESTPRODUCTID'" + hibpa(), segmentCount: 2,
                  dialog: dialog, number: number, reference: reference)
    }
    private func endReply(dialog: String = "TESTDIALOG42", number: Int = 2,
                          reference: String? = "TESTDIALOG42:2") throws -> Data {
        try frame("HIRMG:2:2+0100::FIXTURE-ECHO TESTPRODUCTID'", segmentCount: 1,
                  dialog: dialog, number: number, reference: reference)
    }
    private func initRequest(product: String = "TESTPRODUCTID", version: String = "0.1") throws -> Data {
        try frame("HKIDN:2:2+280:12345678+9999999999+0+0'"
                  + "HKVVB:3:3+0+0+0+\(escaped(product))+\(escaped(version))'"
                  + "HKTAN:4:7+4+HKIDN'", segmentCount: 3, dialog: "0", reference: nil)
    }
    private func endRequest(dialog: String = "TESTDIALOG42") throws -> Data {
        try frame("HKEND:2:1+\(escaped(dialog))'", segmentCount: 1,
                  dialog: dialog, number: 2, reference: nil)
    }
    private func run(_ bank: Bank, code: String = "12345678") async throws -> ProbeResult {
        try await AnonymousDialog.run(bankCode: code, product: FinTSProduct(id: productID, version: "0.1"),
                                      send: { try await bank.send($0) })
    }
    private func requests(_ bank: Bank, count: Int, dialog: String = "TESTDIALOG42",
                          sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let actual = await bank.requests
        equal(actual.count, count, sourceLocation: sourceLocation)
        if let first = actual.first {
            equal(first, try initRequest().base64EncodedData(), sourceLocation: sourceLocation)
        }
        if actual.count >= 2 {
            equal(actual[1], try endRequest(dialog: dialog).base64EncodedData(), sourceLocation: sourceLocation)
        }
    }
    private func position(_ element: Int, _ component: Int = 1) -> FieldPosition {
        FieldPosition(segmentID: "HIBPA", segmentNumber: 3, element: element, component: component)
    }
    private func codes(_ values: [FeedbackCode], steps: [DialogStep], codes: [String], segments: [String?],
                       sourceLocation: SourceLocation = #_sourceLocation) {
        equal(values.map(\.step), steps, sourceLocation: sourceLocation)
        equal(values.map(\.code), codes, sourceLocation: sourceLocation)
        equal(values.map(\.segment), segments, sourceLocation: sourceLocation)
        redacted(values, sourceLocation: sourceLocation)
    }
    private func rejected(_ error: any Error, step: DialogStep, expectedCodes: [String],
                          segments: [String?]) -> Bool {
        guard let error = error as? FinTSDialogError,
              case .bankRejected(let actualStep, let feedback) = error else { return false }
        // The design does not specify whether a rejection also carries successful feedback.
        // Pin the rejection reasons exactly, and require the correct step for every returned code.
        let reasons = feedback.filter { !$0.code.hasPrefix("0") && !$0.code.hasPrefix("3") }
        return actualStep == step && feedback.allSatisfy { $0.step == step }
            && reasons.map(\.code) == expectedCodes && reasons.map(\.segment) == segments
    }

    @Test func exactAnonymousExchangeAndHIBPASummary() async { await check {
        let reply = try frame("HIRMG:2:2+0010::FIXTURE-ECHO TESTPRODUCTID'"
                              + "HIRMS:3:2:3+3050::FIXTURE-ECHO TESTPRODUCTID'"
                              + "HIRMS:4:2:4+3076::FIXTURE-ECHO TESTPRODUCTID'" + hibpa(5), segmentCount: 4)
        let bank = Bank([.body(reply.base64EncodedData()), .body(try endReply().base64EncodedData())])
        let result = try await run(bank)
        try await requests(bank, count: 2)
        equal(result.parameters.bankCode, "12345678")
        equal(result.parameters.bankName, "Testbank")
        equal(result.parameters.bpdVersion, 7)
        equal(result.parameters.fintsVersions, [300])
        codes(result.feedback, steps: [.initialization, .initialization, .initialization, .end],
              codes: ["0010", "3050", "3076", "0100"], segments: [nil, "HKVVB", "HKTAN", nil])
        redacted(result)
        let first = try initRequest()
        equal(first.range(of: try bytes(productID)) != nil, true) // Positive redaction control.
        equal(first.count, 133)
        equal(try endRequest().count, 77)
    } }

    @Test func independentlySizedFixturesParseWithStepOneAPI() async { await check {
        let initMessage = try FinTSMessage(parsing: initRequest())
        equal(initMessage.dialogID, "0")
        equal(initMessage.messageNumber, 1)
        equal(initMessage.reference, nil)
        equal(initMessage.encryptionHeader, nil)
        equal(initMessage.segments.map(\.id), ["HKIDN", "HKVVB", "HKTAN"])
        equal(initMessage.segments.map(\.number), [2, 3, 4])
        equal(initMessage.segments.map(\.version), [2, 3, 7])
        equal(try initMessage.segments[0].an(3), "9999999999")
        equal(try initMessage.segments[1].an(5), productID)
        equal(initMessage.segments[2].elements.count, 2)
        let reply = try FinTSMessage(parsing: initReply())
        equal(reply.reference, MessageReference(dialogID: dialogID, messageNumber: 1))
        equal(try reply.feedback().map(\.code), ["0010"])
        equal(try FinTSMessage(parsing: endReply()).messageNumber, 2)
    } }

    @Test func encodingIsPaddedStandardBase64WithoutLineBreaks() async { await check {
        for (plain, encoded) in [(Data([0]), "AA=="), (Data([0, 255]), "AP8="),
                                  (Data([0, 255, 254]), "AP/+")] {
            equal(FinTSHTTPBody.encode(plain), Data(encoded.utf8))
            equal(try FinTSHTTPBody.decode(Data(encoded.utf8)), plain)
        }
        equal(FinTSHTTPBody.encode(try initRequest()), try initRequest().base64EncodedData())
    } }

    @Test func MIMEWhitespaceAndDecodedCRLFAreTolerated() async { await check {
        for suffix in ["", "\r", "\n", "\r\n", "\r\n\r\n", "\n\r\r\n"] {
            func wrapped(_ wire: Data) -> Data {
                let encoded = (wire + Data(suffix.utf8)).base64EncodedData()
                var result = Data([0x20, 0x09, 0x0D, 0x0A])
                for (index, byte) in encoded.enumerated() {
                    result.append(byte)
                    if (index + 1).isMultiple(of: 76) { result.append(contentsOf: [0x0D, 0x0A]) }
                    if (index + 1).isMultiple(of: 7) { result.append(contentsOf: [0x20, 0x09]) }
                }
                result.append(contentsOf: [0x0D, 0x0A])
                return result
            }
            let first = try initReply(), last = try endReply()
            equal(try FinTSHTTPBody.decode(wrapped(first)), first)
            let bank = Bank([.body(wrapped(first)), .body(wrapped(last))])
            equal(try await run(bank).parameters.bankName, "Testbank")
            try await requests(bank, count: 2)
        }
    } }

    @Test func nonMIMEWhitespaceAndMalformedBase64StopBeforeHKEND() async { await check {
        let invalid = [Data(), Data(" \t\r\n".utf8), Data("*".utf8), Data("AA".utf8), Data("AP8".utf8),
                       Data("AA=".utf8), Data("AA==*".utf8), Data("AA==\u{0B}".utf8),
                       Data("AA==\u{0C}".utf8), Data("AA==\u{00A0}".utf8), Data("AP-_".utf8)]
        for body in invalid {
            let bank = Bank([.body(body)])
            await failure(matching: { if case .bodyNotBase64? = $0 as? FinTSDialogError { true } else { false } }) {
                _ = try await run(bank)
            }
            try await requests(bank, count: 1)
        }
    } }

    @Test func rawFinTSHasItsOwnErrorAndNeverFallsBack() async { await check {
        let bank = Bank([.body(try initReply())])
        await failure(matching: { if case .bodyIsRawFinTS? = $0 as? FinTSDialogError { true } else { false } }) {
            _ = try await run(bank)
        }
        try await requests(bank, count: 1)
    } }

    @Test func rawPrefixCheckPrecedesWhitespaceRemoval() async { await check {
        let bank = Bank([.body(Data([0x20]) + (try initReply()))])
        await failure(matching: { if case .bodyNotBase64? = $0 as? FinTSDialogError { true } else { false } }) {
            _ = try await run(bank)
        }
        try await requests(bank, count: 1)
    } }

    @Test func otherDecodedSuffixesRemainVisibleToTheStrictParser() async { await check {
        let wire = try initReply()
        for suffix in [" ", "\t", "\r\nX", "\r\n "] {
            let altered = wire + Data(suffix.utf8)
            equal(try FinTSHTTPBody.decode(altered.base64EncodedData()), altered)
            let bank = Bank([.body(altered.base64EncodedData())])
            let expected = FinTSError.syntax(.unexpectedEnd, offset: altered.count)
            await protocolFailure(expected) { _ = try await run(bank) }
            try await requests(bank, count: 1)
        }
    } }

    @Test func countedTrailingCRLFStillFailsMessageSize() async { await check {
        var wire = try initReply()
        let digits = String(wire.count + 2)
        wire.replaceSubrange(10..<22, with: (String(repeating: "0", count: 12 - digits.count) + digits).utf8)
        let bank = Bank([.body((wire + Data([13, 10])).base64EncodedData())])
        await protocolFailure(.invalidMessage(.sizeMismatch)) { _ = try await run(bank) }
        try await requests(bank, count: 1)
    } }

    @Test func internalCRIsNotTransportWhitespace() async { await check {
        let body = "HIRMG:2:2+0010::Fixture'" + hibpa() + "\r"
        let wire = try frame(body, segmentCount: 2)
        let trailerStart = wire.count - Data("HNHBS:4:1+1'".utf8).count - 1
        let bank = Bank([.body(wire.base64EncodedData())])
        await protocolFailure(.syntax(.invalidSegmentHeader, offset: trailerStart)) { _ = try await run(bank) }
        try await requests(bank, count: 1)
    } }

    @Test func responseBodyCapIsCheckedBeforeRawDetectionOrDecoding() async { await check {
        equal(FinTSHTTPBody.maximumBytes, 2 * FinTSLimit.messageBytes.value)
        var oversized = Data("HNHBK:".utf8)
        oversized.append(Data(repeating: 0x20, count: FinTSHTTPBody.maximumBytes + 1 - oversized.count))
        let bank = Bank([.body(oversized)])
        await failure(matching: { if case .bodyTooLarge? = $0 as? FinTSDialogError { true } else { false } }) {
            _ = try await run(bank)
        }
        try await requests(bank, count: 1)
    } }

    @Test func exactBodyCapReachesBase64Validation() async { await check {
        let bank = Bank([.body(Data(repeating: 0x20, count: FinTSHTTPBody.maximumBytes))])
        await failure(matching: { if case .bodyNotBase64? = $0 as? FinTSDialogError { true } else { false } }) {
            _ = try await run(bank)
        }
        try await requests(bank, count: 1)
    } }

    @Test func decodedMessageCapIsIndependentOfHTTPBodyCap() async { await check {
        let body = Data(repeating: 0x41, count: FinTSLimit.messageBytes.value + 1).base64EncodedData()
        equal(body.count < FinTSHTTPBody.maximumBytes, true)
        let bank = Bank([.body(body)])
        await protocolFailure(.limitExceeded(.messageBytes)) { _ = try await run(bank) }
        try await requests(bank, count: 1)
    } }
}

extension SpecVectors2aTests {
    private func unexpected(_ error: any Error, step: DialogStep, violation: ResponseViolation) -> Bool {
        guard case .unexpectedResponse(let actualStep, let actual)? = error as? FinTSDialogError,
              step == actualStep else { return false }
        switch (actual, violation) {
        case (.encrypted, .encrypted), (.messageNumber, .messageNumber), (.missingReference, .missingReference),
             (.referenceMismatch, .referenceMismatch), (.dialogID, .dialogID),
             (.missingBankParameters, .missingBankParameters): return true
        default: return false
        }
    }
    private func replyFailure(_ body: Data, atEnd: Bool = false,
                              sourceLocation: SourceLocation = #_sourceLocation,
                              matching: (any Error) -> Bool) async throws {
        let replies: [Bank.Reply] = atEnd
            ? [.body(try initReply().base64EncodedData()), .body(body)] : [.body(body)]
        let bank = Bank(replies)
        await failure(sourceLocation: sourceLocation, matching: matching) { _ = try await run(bank) }
        try await requests(bank, count: atEnd ? 2 : 1, sourceLocation: sourceLocation)
    }

    @Test func anyErrorFeedbackIsTerminalIncludingAfterMessageSuccess() async { await check {
        // F pp.35–36, 45; fail-closed policy also covers unassigned code classes.
        for (messageCode, segmentCode, reference, expected, mapped) in [
            ("9050", "9075", 4, ["9050", "9075"], [nil, "HKTAN"] as [String?]),
            ("0010", "9210", 2, ["9210"], ["HKIDN"]),
            ("0010", "9078", 3, ["9078"], ["HKVVB"]),
            ("0010", "9123", 77, ["9123"], ["segment 77"]),
            ("0010", "8123", 4, ["8123"], ["HKTAN"])
        ] {
            let wire = try frame("HIRMG:2:2+\(messageCode)::FIXTURE-ECHO TESTPRODUCTID'"
                                 + "HIRMS:3:2:\(reference)+\(segmentCode)::FIXTURE-ECHO TESTPRODUCTID'",
                                 segmentCount: 2, number: 2, reference: nil)
            // Also lacks HIBPA and has the wrong header: feedback must win first.
            try await replyFailure(wire.base64EncodedData()) {
                rejected($0, step: .initialization, expectedCodes: expected, segments: mapped)
            }
        }
    } }

    @Test func abortAnd9800StopWithoutHKEND() async { await check {
        // F p.40: initialization abort uses 1. 9999 is an additional defensive input, not an init template.
        for number in [1, 9999] {
            let wire = try frame("HIRMG:2:2+9800::FIXTURE-ECHO TESTPRODUCTID'", segmentCount: 1,
                                 dialog: "unbekannt", number: number, reference: "unbekannt:1")
            try await replyFailure(wire.base64EncodedData()) {
                rejected($0, step: .initialization, expectedCodes: ["9800"], segments: [nil])
            }
        }
    } }

    @Test func warningCodesRemainNonterminalAndSegmentMappingUsesTheRequest() async { await check {
        let warningCodes = ["3920", "3956", "3076", "3040", "3050"]
        let body = "HIRMG:2:2+0010::Fixture'"
            + "HIRMS:3:2:2+0020::Fixture'"
            + "HIRMS:4:2:4+" + warningCodes.map { $0 + "::FIXTURE-ECHO TESTPRODUCTID" }.joined(separator: "+") + "'"
            + "HIRMS:5:2:77+3010::Fixture'" + hibpa(6)
        let last = try frame("HIRMG:2:2+0100::Fixture'HIRMS:3:2:2+3010::Fixture'",
                             segmentCount: 2, number: 2, reference: "TESTDIALOG42:2")
        let bank = Bank([.body(try frame(body, segmentCount: 5).base64EncodedData()), .body(last.base64EncodedData())])
        let result = try await run(bank)
        codes(result.feedback, steps: Array(repeating: .initialization, count: 8) + [.end, .end],
              codes: ["0010", "0020"] + warningCodes + ["3010", "0100", "3010"],
              segments: [nil, "HKIDN"] + Array(repeating: "HKTAN", count: 5) + ["segment 77", nil, "HKEND"])
        try await requests(bank, count: 2)
    } }

    @Test func headerChecksRunInOrderForBothReplies() async { await check {
        for atEnd in [false, true] {
            let number = atEnd ? 2 : 1
            let step: DialogStep = atEnd ? .end : .initialization
            // No HIBPA: each header violation must precede the initialization-only HIBPA check.
            let body = "HIRMG:2:2+0010::Fixture'"
            let cases: [(Int, String, String?, ResponseViolation)] = [
                (number + 1, "OTHER", nil, .messageNumber),
                (number, "OTHER", nil, .missingReference),
                (number, "OTHER", "OTHER:\(number + 1)", .referenceMismatch),
                (number, "OTHER", "TESTDIALOG42:\(number)", .referenceMismatch)
            ]
            for (replyNumber, dialog, reference, violation) in cases {
                let wire = try frame(body, segmentCount: 1, dialog: dialog, number: replyNumber, reference: reference)
                try await replyFailure(wire.base64EncodedData(), atEnd: atEnd) {
                    unexpected($0, step: step, violation: violation)
                }
            }
        }
    } }

    @Test func initializationReferenceMustUseTheNewDialogID() async { await check {
        try await replyFailure(initReply(reference: "0:1").base64EncodedData()) {
            unexpected($0, step: .initialization, violation: .referenceMismatch)
        }
    } }

    @Test func endReplyMustStayInTheEstablishedDialog() async { await check {
        try await replyFailure(endReply(dialog: "OTHER", reference: "OTHER:2").base64EncodedData(), atEnd: true) {
            unexpected($0, step: .end, violation: .dialogID)
        }
    } }

    @Test func escapedLatin1DialogIDIsReusedVerbatim() async { await check {
        let dialog = "D+:'?@\u{FC}"
        let first = try initReply(dialog: dialog, reference: escaped(dialog) + ":1")
        let last = try endReply(dialog: dialog, reference: escaped(dialog) + ":2")
        let bank = Bank([.body(first.base64EncodedData()), .body(last.base64EncodedData())])
        _ = try await run(bank)
        try await requests(bank, count: 2, dialog: dialog)
    } }

    @Test func boundarySpaceInDialogIDFailsBeforeSendingHKEND() async { await check {
        for dialog in [" TESTDIALOG42", "TESTDIALOG42 "] {
            let bank = Bank([.body(try initReply(dialog: dialog, reference: dialog + ":1").base64EncodedData())])
            await protocolFailure(.invalidMessage(.invalidHeader)) { _ = try await run(bank) }
            try await requests(bank, count: 1)
        }
    } }

    @Test func encryptedReplyIsRejectedBeforeFeedbackOrHeaderChecks() async { await check {
        // Structural envelope only: its opaque header is sufficient for the PR 1b framing boundary.
        for atEnd in [false, true] {
            let inner = "HIRMG:2:2+9800::FIXTURE-ECHO TESTPRODUCTID'"
            let body = "HNVSK:998:3+0'HNVSD:999:1+@\(try bytes(inner).count)@" + inner + "'"
            let wire = try frame(body, segmentCount: 1, number: 9999, reference: nil)
            try await replyFailure(wire.base64EncodedData(), atEnd: atEnd) {
                unexpected($0, step: atEnd ? .end : .initialization, violation: .encrypted)
            }
        }
    } }

    @Test func signedAnonymousRepliesAreRejected() async { await check {
        // F p.63; design Q11. Signature contents are opaque at this framing boundary.
        // Section 4.3 only mentions encryptionHeader: Q11 must also cover these signature segments.
        for atEnd in [false, true] {
            let number = atEnd ? 2 : 1
            let body = "HNSHK:2:4+opaque'HIRMG:3:2+0010::Fixture'"
                + hibpa(4) + "HNSHA:5:2+opaque'"
            let wire = try frame(body, segmentCount: 4, number: number, reference: "TESTDIALOG42:\(number)")
            try await replyFailure(wire.base64EncodedData(), atEnd: atEnd) {
                unexpected($0, step: atEnd ? .end : .initialization, violation: .encrypted)
            }
        }
    } }

    @Test func malformedMessagePrecedesFeedbackRejection() async { await check {
        var wire = try frame("HIRMG:2:2+9800::FIXTURE-ECHO TESTPRODUCTID'", segmentCount: 1)
        wire.replaceSubrange(10..<22, with: "000000000001".utf8)
        try await replyFailure(wire.base64EncodedData()) {
            ($0 as? FinTSError) == .invalidMessage(.sizeMismatch)
        }
    } }

    @Test func unsupportedAbortVersionPropagatesBeforeFeedback() async { await check {
        let wire = try frame("HIRMG:2:2+9800::Fixture'", segmentCount: 1,
                             dialog: "unbekannt", reference: "unbekannt:1", version: 220)
        try await replyFailure(wire.base64EncodedData()) {
            ($0 as? FinTSError) == .invalidMessage(.unsupportedVersion)
        }
    } }

    @Test func feedbackParseFailuresAreTerminalBeforeHeaderChecks() async { await check {
        let cases: [(String, Int, FinTSError)] = [
            (hibpa(2), 1, .invalidMessage(.messageFeedbackCount)),
            ("HIRMG:2:2+0010::Fixture'HIRMG:3:2+0010::Fixture'", 2, .invalidMessage(.messageFeedbackCount)),
            ("HIRMG:2:2+0010::Fixture'HIRMS:3:2:4+bad::TESTPRODUCTID'", 2,
             .invalidValue(FieldPosition(segmentID: "HIRMS", segmentNumber: 3, element: 2, component: 1), .dig)),
            ("HIRMG:2:1+0010::Fixture'", 1, .unsupportedSegmentVersion(segmentID: "HIRMG", segmentNumber: 2))
        ]
        for atEnd in [false, true] {
            for (body, count, expected) in cases {
                let wire = try frame(body, segmentCount: count, number: 9999, reference: nil)
                try await replyFailure(wire.base64EncodedData(), atEnd: atEnd) { ($0 as? FinTSError) == expected }
            }
        }
    } }

    @Test func initializationRequiresExactlyOneHIBPA() async { await check {
        for count in [0, 2] {
            let body = "HIRMG:2:2+0010::Fixture'" + (count == 0 ? "" : hibpa(3) + hibpa(4))
            let wire = try frame(body, segmentCount: count + 1)
            try await replyFailure(wire.base64EncodedData()) {
                unexpected($0, step: .initialization, violation: .missingBankParameters)
            }
        }
    } }

    @Test func endFeedbackErrorsWinOverBadEndHeader() async { await check {
        let wire = try frame("HIRMG:2:2+9050::FIXTURE-ECHO TESTPRODUCTID'"
                             + "HIRMS:3:2:2+9210::FIXTURE-ECHO TESTPRODUCTID'", segmentCount: 2,
                             dialog: "OTHER", number: 9999, reference: nil)
        try await replyFailure(wire.base64EncodedData(), atEnd: true) {
            rejected($0, step: .end, expectedCodes: ["9050", "9210"], segments: [nil, "HKEND"])
        }
    } }

    @Test func invalidEndBodyStopsWithoutRetry() async { await check {
        try await replyFailure(Data("*TESTPRODUCTID*".utf8), atEnd: true) {
            if case .bodyNotBase64? = $0 as? FinTSDialogError { true } else { false }
        }
    } }

    @Test func sendFailureIsRethrownUnchangedWithoutRetry() async { await check {
        for atEnd in [false, true] {
            let sentinel = SendFailure()
            let replies: [Bank.Reply] = atEnd
                ? [.body(try initReply().base64EncodedData()), .failure(sentinel)] : [.failure(sentinel)]
            let bank = Bank(replies)
            await failure(matching: { ($0 as? SendFailure) === sentinel }) { _ = try await run(bank) }
            try await requests(bank, count: atEnd ? 2 : 1)
        }
    } }

    @Test func invalidBankCodesNeverCallTheTransport() async { await check {
        for code in ["", "1234567", "123456789", "1234567a", " 12345678", "12345678 ",
                     "１２３４５６７８", "1234567\n", "TESTPRODUCTID"] {
            let bank = Bank([])
            await failure(matching: { if case .invalidBankCode? = $0 as? FinTSDialogError { true } else { false } }) {
                _ = try await run(bank, code: code)
            }
            try await requests(bank, count: 0)
        }
    } }

    @Test func invalidProductsAreRejectedWithoutExposingTheirContents() async { await check {
        let invalidIDs = ["", String(repeating: "X", count: 26), " TESTPRODUCTID", "TESTPRODUCTID ",
                          "TESTPRODUCTID\r", "TESTPRODUCTID\n", "TESTPRODUCTID\t", "TESTPRODUCTID\u{A0}",
                          "TESTPRODUCTID\u{100}"]
        let invalidVersions = ["", "0.1.10", " 0.1", "0.1 ", "0\r1", "0\n1", "0\u{100}"]
        for (id, version) in invalidIDs.map({ ($0, "0.1") }) + invalidVersions.map({ (productID, $0) }) {
            await failure(matching: { if case .invalidProduct? = $0 as? FinTSDialogError { true } else { false } }) {
                _ = try FinTSProduct(id: id, version: version)
            }
        }
    } }

    @Test func productLengthUsesScalarsAndEscapesOnlyOnTheWire() async { await check {
        for (id, version) in [(productID, "0.1"), (String(repeating: "\u{FC}", count: 25), "0.123"),
                              ("T+:'?@ P", "1?+@'")] {
            let product = try FinTSProduct(id: id, version: version)
            redacted(product)
            var dumped = ""
            dump(product, to: &dumped)
            for rendering in [String(describing: product), String(reflecting: product), dumped] {
                equal(rendering.contains(id), false)
            }
            let bank = Bank([.body(try initReply().base64EncodedData()), .body(try endReply().base64EncodedData())])
            _ = try await AnonymousDialog.run(bankCode: "12345678", product: product, send: { try await bank.send($0) })
            let sent = await bank.requests
            equal(sent.count, 2)
            equal(sent.first, try initRequest(product: id, version: version).base64EncodedData())
        }
    } }
}

extension SpecVectors2aTests {
    @Test func HIBPAFieldsUseTheirSpecifiedPositions() async { await check {
        // F pp.87, 134. Deliberately distinguish the version lists from the language list.
        for fields in ["19+280:12345678+Testbank+8+1:2:3+220:300",
                       "19+280:12345678+Testbank+8+1:2:3+220:300+++",
                       "19+280:12345678+Testbank+8+1:2:3+220:300+4096+30+60"] {
            let first = try frame("HIRMG:2:2+0010::Fixture'" + hibpa(fields: fields), segmentCount: 2)
            let bank = Bank([.body(first.base64EncodedData()), .body(try endReply().base64EncodedData())])
            let result = try await run(bank)
            equal(result.parameters.bpdVersion, 19)
            equal(result.parameters.bankCode, "12345678")
            equal(result.parameters.bankName, "Testbank")
            equal(result.parameters.fintsVersions, [220, 300])
            try await requests(bank, count: 2)
        }
    } }

    @Test func HIBPANameIsLatin1AndUnescapedOnce() async { await check {
        let name = "Testbank \u{FC}+:'?@"
        let fields = "7+280:12345678+" + escaped(name) + "+1+1+300"
        let first = try frame("HIRMG:2:2+0010::Fixture'" + hibpa(fields: fields), segmentCount: 2)
        let bank = Bank([.body(first.base64EncodedData()), .body(try endReply().base64EncodedData())])
        equal(try await run(bank).parameters.bankName, name)
        try await requests(bank, count: 2)
    } }

    @Test func unknownSegmentsAndLaterSummaryScopeAreIgnored() async { await check {
        // F p.91; unknown versions of read segments are not parsed, even if their bodies are unreadable there.
        let first = try frame("HIRMG:2:2+0010::Fixture'HIXYZS:3:99+TESTPRODUCTID'"
                              + "HITANS:4:99+TESTPRODUCTID'" + hibpa(5)
                              + "HIKOM:6:99+TESTPRODUCTID'HIPINS:7:99+TESTPRODUCTID'", segmentCount: 6)
        let bank = Bank([.body(first.base64EncodedData()), .body(try endReply().base64EncodedData())])
        let result = try await run(bank)
        equal(result.parameters.bankName, "Testbank")
        equal(result.parameters.fintsVersions, [300])
        redacted(result)
        try await requests(bank, count: 2)
    } }

    @Test func malformedHIBPAIsParsedOnlyAfterSuccessfulHKEND() async { await check {
        let cases: [(String, FinTSError)] = [
            ("+280:12345678+Testbank+1+1+300", .missingValue(position(2))),
            ("07+280:12345678+Testbank+1+1+300", .invalidValue(position(2), .num)),
            ("TESTPRODUCTID+280:12345678+Testbank+1+1+300", .invalidValue(position(2), .num)),
            ("7+280:+Testbank+1+1+300", .missingValue(position(3, 2))),
            ("7+280:@13@TESTPRODUCTID+Testbank+1+1+300", .invalidValue(position(3, 2), .an)),
            ("7+280:12345678++1+1+300", .missingValue(position(4))),
            ("7+280:12345678+Testbank\nTESTPRODUCTID+1+1+300", .invalidValue(position(4), .an)),
            ("7+280:12345678+Testbank+1+1", .missingValue(position(7))),
            ("7+280:12345678+Testbank+1+1+0300", .invalidValue(position(7), .num)),
            ("7+280:12345678+Testbank+1+1+300:TESTPRODUCTID", .invalidValue(position(7, 2), .num))
        ]
        for (fields, expected) in cases {
            let first = try frame("HIRMG:2:2+0010::Fixture'" + hibpa(fields: fields), segmentCount: 2)
            let bank = Bank([.body(first.base64EncodedData()), .body(try endReply().base64EncodedData())])
            await failure(matching: {
                guard case .bankParameters(let underlying)? = $0 as? FinTSDialogError else { return false }
                return underlying == expected
            }) { _ = try await run(bank) }
            try await requests(bank, count: 2)
        }
    } }

    @Test func unknownHIBPAVersionsFailAfterHKEND() async { await check {
        for version in [2, 4] {
            let first = try frame("HIRMG:2:2+0010::Fixture'" + hibpa(version: version), segmentCount: 2)
            let bank = Bank([.body(first.base64EncodedData()), .body(try endReply().base64EncodedData())])
            await failure(matching: {
                guard case .bankParameters(let underlying)? = $0 as? FinTSDialogError else { return false }
                return underlying == .unsupportedSegmentVersion(segmentID: "HIBPA", segmentNumber: 3)
            }) { _ = try await run(bank) }
            try await requests(bank, count: 2)
        }
    } }

    @Test func endFailureWinsOverMalformedHIBPA() async { await check {
        let first = try frame("HIRMG:2:2+0010::Fixture'" + hibpa(fields: "bad"), segmentCount: 2)
        let last = try frame("HIRMG:2:2+9800::FIXTURE-ECHO TESTPRODUCTID'", segmentCount: 1,
                             number: 2, reference: "TESTDIALOG42:2")
        let bank = Bank([.body(first.base64EncodedData()), .body(last.base64EncodedData())])
        await failure(matching: { rejected($0, step: .end, expectedCodes: ["9800"], segments: [nil]) }) {
            _ = try await run(bank)
        }
        try await requests(bank, count: 2)
    } }

    @Test func invalidBankNameCharsetFailsAtTypedReadAfterHKEND() async { await check {
        let text = "HIRMG:2:2+0010::Fixture'" + hibpa(fields: "7+280:12345678+Testbank\u{A0}+1+1+300")
        let wire = try frame(text, segmentCount: 2)
        let bank = Bank([.body(wire.base64EncodedData()), .body(try endReply().base64EncodedData())])
        await failure(matching: {
            ($0 as? FinTSDialogError) == .bankParameters(.invalidValue(position(4), .an))
        }) { _ = try await run(bank) }
        try await requests(bank, count: 2)
    } }

    @Test func dialogIdentifiersWithControlsFailBeforeHKEND() async { await check {
        for byte in [UInt8(0), 0x13, 0x7F, 0x80, 0x9F, 0xA0] {
            let dialog = "TEST" + String(Unicode.Scalar(byte)) + "DIALOG"
            for wire in [try initReply(dialog: dialog), try initReply(reference: dialog + ":1")] {
                try await replyFailure(wire.base64EncodedData()) {
                    ($0 as? FinTSError) == .invalidMessage(.invalidHeader)
                }
            }
        }
    } }
}

extension SpecVectors2aTests {
    @Test func echoedProductInHIBPAIsAbsentFromModelDescriptions() async { await check {
        let first = try frame("HIRMG:2:2+0010::Fixture'"
                              + hibpa(fields: "7+280:12345678+Testbank TESTPRODUCTID+1+1+300"), segmentCount: 2)
        let bank = Bank([.body(first.base64EncodedData()), .body(try endReply().base64EncodedData())])
        let result = try await run(bank)
        // Preserve the parsed field for the CLI scrubber; descriptions and mirrors must remain safe.
        equal(result.parameters.bankName, "Testbank TESTPRODUCTID")
        redacted(result.parameters)
        redacted(result)
        try await requests(bank, count: 2)
    } }
}
