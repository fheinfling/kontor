// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Supplemental cases absent from SpecVectors1bTests. Formals B.5/B.8, pp.23–24, 41–42.
struct MessageTests {
    private func equal<T: Equatable>(_ actual: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }
    private func fails<T>(_ expected: FinTSError, sourceLocation: SourceLocation = #_sourceLocation,
                          _ body: () throws -> T) {
        do { _ = try body(); Issue.record("Expected rejection", sourceLocation: sourceLocation) }
        catch let error as FinTSError { equal(error, expected, sourceLocation: sourceLocation) }
        catch { Issue.record("Unexpected error type; contents withheld", sourceLocation: sourceLocation) }
    }
    private func sized(_ text: String, sizeField: Range<Int> = messageSizeField) -> Data {
        // All fixtures are synthetic Latin-1.
        var data = Data(text.unicodeScalars.map { UInt8($0.value) })
        data.replaceSubrange(sizeField, with: paddedDigits(data.count, width: messageSizeWidth).utf8)
        return data
    }
    @Test func feedbackIgnoresOnlyTrailingEmptyElements() throws {
        // Formals H.1.5, p.141.
        let header = "HNHBK:1:3+000000000000+300+0+1'"
        for body in ["HIRMG:2:2+0010::ok+'", "HIRMG:2:2+0010::ok++'"] {
            let entries = try FinTSMessage(parsing: sized(header + body + "HNHBS:3:1+1'")).feedback()
            equal(entries.count, 1)
            equal(entries.first?.scope, .message)
            equal(entries.first?.kind, .success)
            equal(entries.first?.code, "0010")
        }
        fails(.missingValue(FieldPosition(segmentID: "HIRMG", segmentNumber: 2, element: 3, component: 1))) {
            try FinTSMessage(parsing: sized(header + "HIRMG:2:2+0010::ok++0020::later'HNHBS:3:1+1'")).feedback()
        }
        let entries = try FinTSMessage(parsing: sized(header
            + "HIRMG:2:2+0010::ok'HIRMS:3:2:2+0020::ok+'HNHBS:4:1+1'")).feedback()
        equal(entries.count, 2)
        equal(entries.last?.scope, .segment(2))
        equal(entries.last?.code, "0020")
        fails(.missingValue(FieldPosition(segmentID: "HIRMG", segmentNumber: 2, element: 3, component: 1))) {
            try FinTSMessage(parsing: sized(header + "HIRMG:2:2+0010::ok+:'HNHBS:3:1+1'")).feedback()
        }
    }
    @Test func envelopePayloadEnforcesComponentLimit() {
        let payload = "HKTST:2:1+" + String(repeating: "x:", count: 250_000) + "x'"
        let wire = "HNHBK:1:3+000000000000+300+0+1'HNVSK:998:3+0'HNVSD:999:1+@"
            + String(payload.utf8.count) + "@" + payload + "'HNHBS:3:1+1'"
        fails(.limitExceeded(.fields)) { try FinTSMessage(parsing: sized(wire)) }
    }
    @Test func framingErrorPrecedence() {
        let header = "HNHBK:1:3+000000000000+"
        // Also breaks unsupportedVersion (220).
        fails(.invalidMessage(.invalidHeader)) {
            try FinTSMessage(parsing: sized(header + "220++1'HNHBS:2:1+1'"))
        }
        // Also breaks sizeMismatch (zero size) and missingTrailer.
        fails(.invalidMessage(.unsupportedVersion)) {
            try FinTSMessage(parsing: Data((header + "220+0+1'").utf8))
        }
        // Also breaks missingTrailer.
        fails(.invalidMessage(.sizeMismatch)) {
            try FinTSMessage(parsing: Data((header + "300+0+1'").utf8))
        }
        // Also breaks messageNumberMismatch (2 vs 1) and invalidEnvelope (HNVSK version 2).
        fails(.invalidMessage(.invalidTrailer)) {
            try FinTSMessage(parsing: sized(header + "300+0+1'HNVSK:998:2+0'HNHBS:2:2+2'"))
        }
        // Also breaks invalidEnvelope (HNVSK version 2).
        fails(.invalidMessage(.messageNumberMismatch)) {
            try FinTSMessage(parsing: sized(header + "300+0+1'HNVSK:998:2+0'HNHBS:2:1+2'"))
        }
        // Also breaks segmentNumbering (body 7, trailer 9).
        fails(.invalidMessage(.misplacedControlSegment)) {
            try FinTSMessage(parsing: sized(header + "300+0+1'HNHBK:7:3+0'HNHBS:9:1+1'"))
        }
    }
    @Test func innerOffsetsUseOriginalNoncanonicalOuterBytes() {
        // All four controls normalize, and the HNVSK binary contains a decoy payload.
        let payload = "HKTST:2:1+x?z'"
        let prefix = "HNHBK:1:3:+000000000000+300+0+1+'HNVSK:998:3:+@00014@" + payload
            + "'HNVSD:999:1:+@00014@"
        let range = (messageSizeField.lowerBound + 1)..<(messageSizeField.upperBound + 1)
        let data = sized(prefix + payload + "'HNHBS:3:1:+1'", sizeField: range)
        let padded = Data([0, 0, 0]) + data
        fails(.syntax(.invalidEscape, offset: prefix.utf8.count + 11)) {
            try FinTSMessage(parsing: padded.dropFirst(3))
        }
    }
    @Test func envelopeOverheadCountsTowardsWireLimit() {
        let body = Segment(id: "HKTST", number: 0, version: 1,
                           elements: [[.binary(Data(repeating: 0, count: FinTSLimit.messageBytes.value - 25))]])
        let encryption = Segment(id: "HNVSK", number: 0, version: 3, elements: [[.text("0")]])
        fails(.limitExceeded(.messageBytes)) {
            try FinTSMessage(dialogID: "0", messageNumber: 1, encryptionHeader: encryption, segments: [body]).serialized()
        }
    }
    @Test func checkedInMessageSeedsReachMessageAndFeedbackProperties() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // Same synthetic T-M/T-ENV-OK fixtures as SpecVectors1bTests.
        func frame(_ body: String, trailer: String, dialog: String = "0", number: Int = 1,
                   reference: String = "") -> Data {
            sized("HNHBK:1:3+000000000000+300+" + dialog + "+" + String(number) + reference + "'" + body + trailer)
        }
        func encryption(bank: Bool) -> String {
            "HNVSK:998:3+PIN:1+998+1+" + (bank ? "2" : "1") + "::0+1:20260101:"
                + (bank ? "120001" : "120000") + "+2:2:13:@8@" + String(repeating: "\0", count: 8)
                + ":5:1+280:12345678:testuser:V:0:0+0'"
        }
        func envelope(_ payload: String, encryption: String) -> String {
            encryption + "HNVSD:999:1+@" + String(payload.unicodeScalars.count) + "@" + payload + "'"
        }
        let plain = "HKIDN:2:2+280:12345678+testuser+0+0'HKVVB:3:3+0+0+0+TESTPRODUCTID+1.0'"
        let signed = "HNSHK:2:4+PIN:1+999+1000000+1+1+1::0+1+1:20260101:120000+1:999:1+6:10:16"
            + "+280:12345678:testuser:S:0:0'HKIDN:3:2+280:12345678+testuser+0+1'"
            + "HKVVB:4:3+0+0+0+TESTPRODUCTID+1.0'HNSHA:5:2+1000000++testpin'"
        let bank = "HIRMG:2:2+0010::Testtext A+3060::Testtext B'HIRMS:3:2:3+0020::Text C ü'"
            + "HIRMS:4:2:4+0020::Text D ü+3920::Text E ü:942:944'"
        let edge = "HIRMG:2:2+9050::Testtext F'HIRMS:3:2:3+9210:2,3:Text G ü:P1?:x::P3"
            + "+3040::Testtext H:testpoint?+1'"
        let fixtures = [
            ("T-M1", frame(plain, trailer: "HNHBS:4:1+1'")),
            ("T-M2", frame(envelope(signed, encryption: encryption(bank: false)), trailer: "HNHBS:6:1+1'")),
            ("T-M3", frame(envelope(bank, encryption: encryption(bank: true)), trailer: "HNHBS:5:1+1'",
                           dialog: "testdialog1", reference: "+testdialog1:1")),
            ("T-M4", frame("HIRMG:2:2+9800::Testtext I'", trailer: "HNHBS:3:1+1'",
                           dialog: "unbekannt", reference: "+unbekannt:1")),
            ("T-M5", frame(edge, trailer: "HNHBS:4:1+2'", dialog: "testdialog1", number: 2, reference: "+testdialog1:2")),
            ("T-ENV-OK", frame(envelope("HKEND:2:1+0'", encryption: "HNVSK:998:3+0'"), trailer: "HNHBS:3:1+1'"))
        ]
        for (name, expected) in fixtures {
            let data = try Data(contentsOf: root.appendingPathComponent("Fuzz/Corpus/FinTSFuzz/" + name + ".fints"))
            equal(data, expected)
            let parsed = try FinTSMessage(parsing: data)
            equal(try parsed.serialized(), data)
            if ["T-M3", "T-M4", "T-M5"].contains(name) { #expect(try !parsed.feedback().isEmpty) }
        }
    }
}
