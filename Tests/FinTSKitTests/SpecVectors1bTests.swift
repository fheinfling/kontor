// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
import FinTSKit

/// References use the source documents' PDF page markers.
/// F: Formals (2017-10-06), B.3–B.8, pp.19–42; F, pp.115–132; H, pp.139–142; I.3, p.188.
/// H: Security HBCI (2024-06-11), B.5.3–B.5.4, pp.45–46.
/// P: Security PIN/TAN (2020-07-10), B.9, pp.78–79.
/// Fixtures, framing, escaping, counts, and Decimal oracles are independent of FinTSKit.
/// Minimal HNVSK fixtures exercise the explicitly opaque PR 1b boundary, not security validation.
/// Step 3 must fail on any `.error` entry and stop without resending the PIN if a bank response throws.
struct SpecVectors1bTests {
    private enum FixtureFailure: Error { case nonLatin1, missingFixture }

    // Prevent Swift Testing from rendering input, actual errors, strings, or reflected values.
    private func check(_ body: () throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) {
        do { try body() } catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }

    private func equal<T: Equatable>(_ actual: T, _ expected: T,
                                      sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }

    private func fails<T>(_ expected: FinTSError, sourceLocation: SourceLocation = #_sourceLocation,
                          _ body: () throws -> T) {
        do {
            _ = try body()
            Issue.record("Expected FinTSError", sourceLocation: sourceLocation)
        } catch let error as FinTSError {
            equal(error, expected, sourceLocation: sourceLocation)
        } catch {
            Issue.record("Unexpected error type; contents withheld", sourceLocation: sourceLocation)
        }
    }

    private func bytes(_ text: String) throws -> Data {
        var result = Data()
        for scalar in text.unicodeScalars {
            guard let byte = UInt8(exactly: scalar.value) else { throw FixtureFailure.nonLatin1 }
            result.append(byte)
        }
        return result
    }

    private func escaped(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            if [43, 58, 39, 63, 64].contains(scalar.value) { result.append("?") }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private func position(_ id: String = "HKTST", _ number: Int = 2,
                          _ element: Int = 2, _ component: Int = 1) -> FieldPosition {
        FieldPosition(segmentID: id, segmentNumber: number, element: element, component: component)
    }

    private func segment(_ id: String, _ number: Int, _ version: Int,
                         _ reference: Int?, _ elements: [[Field]]) -> Segment {
        Segment(id: id, number: number, version: version, reference: reference, elements: elements)
    }

    private func segment(_ elements: [[Field]]) -> Segment { segment("HKTST", 2, 1, nil, elements) }

    private func parsedSegment(_ wire: String) throws -> Segment {
        let segments = try FinTSSyntax.parse(bytes(wire))
        equal(segments.count, 1)
        guard let first = segments.first else { throw FixtureFailure.missingFixture }
        return first
    }

    private func value(_ text: String) throws -> Segment {
        try parsedSegment("HKTST:2:1+" + escaped(text) + "'")
    }

    private func binaryValue(_ data: Data) -> Segment { segment([[.binary(data)]]) }

    private func decimal(_ significand: UInt64, _ exponent: Int = 0) -> Decimal {
        Decimal(sign: .plus, exponent: exponent, significand: Decimal(significand))
    }

    private func frame(_ middle: Data, dialog: String = "0", number: String = "1",
                       reference: String? = nil, trailer: String,
                       header: String = "HNHBK:1:3", version: String = "300",
                       suffix: String = "", declaredSize: String? = nil) throws -> Data {
        func assemble(_ size: String) throws -> Data {
            let ref = reference.map { "+" + $0 } ?? ""
            return try bytes(header + "+" + size + "+" + version + "+" + dialog + "+" + number + ref + "'")
                + middle + bytes(trailer + suffix)
        }
        if let declaredSize { return try assemble(declaredSize) }
        let count = try assemble("000000000000").count
        let digits = String(count)
        return try assemble(String(repeating: "0", count: 12 - digits.count) + digits)
    }

    private var plainBody: String {
        "HKIDN:2:2+280:12345678+testuser+0+0'HKVVB:3:3+0+0+0+TESTPRODUCTID+1.0'"
    }

    private var signedBody: String {
        "HNSHK:2:4+PIN:1+999+1000000+1+1+1::0+1+1:20260101:120000+1:999:1+6:10:16"
            + "+280:12345678:testuser:S:0:0'HKIDN:3:2+280:12345678+testuser+0+1'"
            + "HKVVB:4:3+0+0+0+TESTPRODUCTID+1.0'HNSHA:5:2+1000000++testpin'"
    }

    private func encryptionWire(bank: Bool = false) -> String {
        "HNVSK:998:3+PIN:1+998+1+" + (bank ? "2" : "1")
            + "::0+1:20260101:" + (bank ? "120001" : "120000")
            + "+2:2:13:@8@" + String(repeating: "\0", count: 8)
            + ":5:1+280:12345678:testuser:V:0:0+0'"
    }

    private func envelope(_ payload: Data, encryption: String? = nil,
                          dataHeader: String = "HNVSD:999:1", extra: String = "") throws -> Data {
        try bytes(encryption ?? encryptionWire()) + bytes(dataHeader + "+@" + String(payload.count) + "@")
            + payload + bytes(extra + "'")
    }

    private var bankBody: String {
        "HIRMG:2:2+0010::Testtext A+3060::Testtext B'"
            + "HIRMS:3:2:3+0020::Text C \u{FC}'"
            + "HIRMS:4:2:4+0020::Text D \u{FC}+3920::Text E \u{FC}:942:944'"
    }

    private var edgeBody: String {
        "HIRMG:2:2+9050::Testtext F'HIRMS:3:2:3+9210:2,3:Text G \u{FC}:P1?:x::P3"
            + "+3040::Testtext H:testpoint?+1'"
    }

    private func fixture(_ id: Int) throws -> Data {
        switch id {
        case 1: return try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'")
        case 2: return try frame(envelope(bytes(signedBody)), trailer: "HNHBS:6:1+1'")
        case 3: return try frame(envelope(bytes(bankBody), encryption: encryptionWire(bank: true)),
                                dialog: "testdialog1", reference: "testdialog1:1", trailer: "HNHBS:5:1+1'")
        case 4: return try frame(bytes("HIRMG:2:2+9800::Testtext I'"), dialog: "unbekannt",
                                reference: "unbekannt:1", trailer: "HNHBS:3:1+1'")
        case 5: return try frame(bytes(edgeBody), dialog: "testdialog1", number: "2",
                                reference: "testdialog1:2", trailer: "HNHBS:4:1+2'")
        case 6: return try frame(envelope(bytes("HKEND:2:1+0'"), encryption: "HNVSK:998:3+0'"),
                                trailer: "HNHBS:3:1+1'")
        default: throw FixtureFailure.missingFixture
        }
    }

    private func message(_ segments: [Segment], dialog: String = "0", number: Int = 1,
                         reference: MessageReference? = nil, encryption: Segment? = nil) -> FinTSMessage {
        FinTSMessage(dialogID: dialog, messageNumber: number, reference: reference,
                     encryptionHeader: encryption, segments: segments)
    }

    // Structural fixture, not valid HNVSK [H p.45] or a send template; step 3 validates its content.
    private func minimalEncryption() -> Segment { segment("HNVSK", 0, 3, nil, [[.text("0")]]) }
    private func endSegment() -> Segment { segment("HKEND", 0, 1, nil, [[.text("0")]]) }

    private func feedback(_ body: String) throws -> [Feedback] {
        try message(FinTSSyntax.parse(bytes(body))).feedback()
    }

    private func feedbackEqual(_ item: Feedback, scope: Feedback.Scope, code: String,
                               reference: String? = nil, text: String, parameters: [String] = [],
                               kind: Feedback.Kind, sourceLocation: SourceLocation = #_sourceLocation) {
        equal(item.scope, scope, sourceLocation: sourceLocation)
        equal(item.code, code, sourceLocation: sourceLocation)
        equal(item.referenceElement, reference, sourceLocation: sourceLocation)
        equal(item.text, text, sourceLocation: sourceLocation)
        equal(item.parameters, parameters, sourceLocation: sourceLocation)
        equal(item.kind, kind, sourceLocation: sourceLocation)
    }

    private func roundTrip(_ wire: Data) throws {
        let parsed = try FinTSMessage(parsing: wire)
        let encoded = try parsed.serialized()
        equal(encoded, wire)
        equal(try FinTSMessage(parsing: encoded), parsed)
    }

    private func redacted<T>(_ value: T, markers: [String],
                              sourceLocation: SourceLocation = #_sourceLocation) {
        var dumped = ""
        dump(value, to: &dumped)
        let renderings = [String(describing: value), String(reflecting: value), dumped]
        for rendering in renderings {
            for marker in markers {
                let hidden = !rendering.contains(marker)
                #expect(hidden, sourceLocation: sourceLocation)
            }
        }
        equal(Mirror(reflecting: value).children.count, 0, sourceLocation: sourceLocation)
    }
}

// F B.3–B.4, pp.19–22; I.3, p.188.
extension SpecVectors1bTests {
    @Test("T-V1") func tV1() { check {
        for (text, expected) in [("0", 0), ("7", 7), ("999", 999),
                                  ("999999999999999999", 999_999_999_999_999_999)] {
            equal(try value(text).num(2), expected)
        }
        equal(try value("").num(2), nil)
        for text in ["007", "-1", "+1", " 1", "1 ", "1,0", "9999999999999999999"] {
            fails(.invalidValue(position(), .num)) { try value(text).num(2) }
        }
        // Fits Int: rejection must come from the 18-digit cap.
        equal(Int("1000000000000000000"), 1_000_000_000_000_000_000)
        fails(.invalidValue(position(), .num)) { try value("1000000000000000000").num(2) }
        fails(.invalidValue(position(), .num)) { try parsedSegment("HKTST:2:1+@1@1'").num(2) }
    } }

    @Test("T-V2") func tV2() { check {
        let input = try parsedSegment("HKTST:2:1+a'")
        for (element, component) in [(3, 1), (1, 1), (2, 0), (Int.min, 1), (2, Int.max)] {
            equal(try input.num(element, component), nil)
        }
    } }

    @Test("T-V3") func tV3() { check {
        for text in ["0010", "000000000113"] { equal(try value(text).dig(2), text) }
        equal(try value("").dig(2), nil)
        for text in ["12a", "1 ", "-1", "+1", "1.0", "\u{B2}", "１２"] {
            let input = segment([[.text(text)]])
            fails(.invalidValue(position(), .dig)) { try input.dig(2) }
        }
    } }

    @Test("T-V4") func tV4() { check {
        equal(try value("J").jn(2), true)
        equal(try value("N").jn(2), false)
        equal(try value("").jn(2), nil)
        for text in ["j", "Y", "JN", "0", "n", " J"] {
            fails(.invalidValue(position(), .jn)) { try value(text).jn(2) }
        }
    } }

    @Test("T-V5") func tV5() { check {
        for (text, year, month, day) in [("20260131", 2026, 1, 31), ("20240229", 2024, 2, 29),
                                        ("20000229", 2000, 2, 29)] {
            let actual = try value(text).date(2)
            equal(actual, try FinTSDate(year: year, month: month, day: day))
            equal(actual?.year, year)
            equal(actual?.month, month)
            equal(actual?.day, day)
        }
        for text in ["20230229", "19000229", "20261301", "20260100", "20260431", "20260001",
                     "2026013", "202601310", "09991231", "2026-01-31"] {
            fails(.invalidValue(position(), .dat)) { try value(text).date(2) }
        }
        equal(try value("").date(2), nil)
    } }

    @Test("T-V6") func tV6() { check {
        for (text, hour, minute, second) in [("000000", 0, 0, 0), ("090507", 9, 5, 7), ("235959", 23, 59, 59)] {
            let actual = try value(text).time(2)
            equal(actual, try FinTSTime(hour: hour, minute: minute, second: second))
            equal(actual?.hour, hour)
            equal(actual?.minute, minute)
            equal(actual?.second, second)
        }
        for text in ["240000", "236000", "235960", "12345", "1234567", "12:00:00"] {
            fails(.invalidValue(position(), .tim)) { try value(text).time(2) }
        }
        equal(try value("").time(2), nil)
    } }

    @Test("T-V7") func tV7() { check {
        let cases: [(String, UInt64, Int)] = [
            ("0,", 0, 0), ("0,5", 5, -1), ("100,", 100, 0), ("100,2", 1002, -1),
            ("4567,89", 456789, -2), ("0,01", 1, -2), ("99999999999999,", 99_999_999_999_999, 0),
            ("1234567890,1234", 12_345_678_901_234, -4), ("0,0000000000001", 1, -13)
        ]
        for (text, significand, exponent) in cases {
            equal(try value(text).wrt(2), decimal(significand, exponent))
        }
        equal(try value("").wrt(2), nil)
        equal(try value("0,50").wrt(2), decimal(5, -1))
    } }

    @Test("T-V8") func tV8() { check {
        for text in ["100", ",5", "5.0", "1.000,00", "1,000,00", "-1,", "+1,", " 1,", "1, ",
                     "1,,0", "00,", "01,5", "1e3,", "999999999999999,", "0,00000000000000"] {
            fails(.invalidValue(position(), .wrt)) { try value(text).wrt(2) }
        }
        fails(.invalidValue(position(), .wrt)) { try parsedSegment("HKTST:2:1+@2@1,'").wrt(2) }
    } }

    @Test("T-V9") func tV9() { check {
        let a = try value("0,1").wrt(2)
        let b = try value("0,2").wrt(2)
        equal(a, decimal(1, -1))
        guard let a, let b else { throw FixtureFailure.missingFixture }
        equal(a + b, decimal(3, -1))
        for (text, significand, exponent) in [("9,8765432109876", UInt64(98_765_432_109_876), -13),
                                               ("87654321098,765", UInt64(87_654_321_098_765), -3)] {
            equal(try value(text).wrt(2), decimal(significand, exponent))
        }
    } }

    @Test("T-V10") func tV10() { check {
        equal(try value("EUR").cur(2), "EUR")
        for text in ["eur", "EU", "EURO", "E1R", "ÉUR", " EUR", "EU "] {
            fails(.invalidValue(position(), .cur)) { try value(text).cur(2) }
        }
    } }

    @Test("T-V11") func tV11() { check {
        fails(.invalidValue(position(), .an)) { try value("a\r\nb").an(2) }
        equal(try value("a\r\nb").txt(2), "a\r\nb")
        equal(try value("Testbank").an(2), "Testbank")
        fails(.invalidValue(position(), .an)) { try parsedSegment("HKTST:2:1+@1@x'").an(2) }
    } }

    @Test("T-V12") func tV12() { check {
        equal(try parsedSegment("HKTST:2:1+@1@x'").bin(2), Data([0x78]))
        equal(try parsedSegment("HKTST:2:1+@0@'").bin(2), Data())
        fails(.invalidValue(position(), .bin)) { try value("x").bin(2) }
        equal(try value("").bin(2), nil)
    } }

    @Test("T-V13") func tV13() { check {
        equal(try Field.num(0), .text("0"))
        equal(try Field.num(42), .text("42"))
        fails(.invalidArgument(.num)) { try Field.num(-1) }
        equal(Field.jn(true), .text("J"))
        equal(Field.jn(false), .text("N"))
        equal(Field.date(try FinTSDate(year: 2026, month: 1, day: 31)), .text("20260131"))
        equal(Field.time(try FinTSTime(hour: 9, minute: 5, second: 7)), .text("090507"))
    } }

    @Test("T-V14") func tV14() { check {
        for (year, month, day) in [(2026, 2, 29), (999, 12, 31), (10000, 1, 1), (2026, 0, 1),
                                   (Int.min, 1, 1), (2026, Int.max, 1), (2026, 1, Int.min)] {
            fails(.invalidArgument(.dat)) { try FinTSDate(year: year, month: month, day: day) }
        }
        let date = try FinTSDate(year: 2024, month: 2, day: 29)
        equal(date.day, 29)
        for (hour, minute, second) in [(24, 0, 0), (0, 60, 0), (0, 0, 60), (-1, 0, 0),
                                       (0, Int.min, 0), (0, 0, Int.max)] {
            fails(.invalidArgument(.tim)) { try FinTSTime(hour: hour, minute: minute, second: second) }
        }
    } }

    @Test("T-V15") func tV15() { check {
        let input = try parsedSegment("HKTST:7:1+a+b:x'")
        fails(.invalidValue(position("HKTST", 7, 3, 2), .num)) { try input.num(3, 2) }
    } }
}

// F B.5–B.8, pp.23–42; F, pp.115–132. H B.5.3–B.5.4, pp.45–46.
extension SpecVectors1bTests {
    private func plainSegments() -> [Segment] {
        [segment("HKIDN", 2, 2, nil, [[.text("280"), .text("12345678")], [.text("testuser")], [.text("0")], [.text("0")]]),
         segment("HKVVB", 3, 3, nil, [[.text("0")], [.text("0")], [.text("0")], [.text("TESTPRODUCTID")], [.text("1.0")]])]
    }

    private func encryptionModel(bank: Bool = false) -> Segment {
        segment("HNVSK", 998, 3, nil, [
            [.text("PIN"), .text("1")], [.text("998")], [.text("1")],
            [.text(bank ? "2" : "1"), .text(""), .text("0")],
            [.text("1"), .text("20260101"), .text(bank ? "120001" : "120000")],
            [.text("2"), .text("2"), .text("13"), .binary(Data(repeating: 0, count: 8)), .text("5"), .text("1")],
            [.text("280"), .text("12345678"), .text("testuser"), .text("V"), .text("0"), .text("0")], [.text("0")]
        ])
    }

    private func signedSegments() -> [Segment] {
        [segment("HNSHK", 2, 4, nil, [
            [.text("PIN"), .text("1")], [.text("999")], [.text("1000000")], [.text("1")], [.text("1")],
            [.text("1"), .text(""), .text("0")], [.text("1")],
            [.text("1"), .text("20260101"), .text("120000")], [.text("1"), .text("999"), .text("1")],
            [.text("6"), .text("10"), .text("16")],
            [.text("280"), .text("12345678"), .text("testuser"), .text("S"), .text("0"), .text("0")]
        ]), segment("HKIDN", 3, 2, nil, [[.text("280"), .text("12345678")], [.text("testuser")], [.text("0")], [.text("1")]]),
         segment("HKVVB", 4, 3, nil, [[.text("0")], [.text("0")], [.text("0")], [.text("TESTPRODUCTID")], [.text("1.0")]]),
         segment("HNSHA", 5, 2, nil, [[.text("1000000")], [.text("")], [.text("testpin")]])]
    }

    @Test("T-M1") func tM1() { check {
        let wire = try fixture(1)
        equal(wire.count, 113)
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed, message(plainSegments()))
        let unnumbered = plainSegments().map { original in
            var result = original
            result.number = 0
            return result
        }
        equal(try message(unnumbered).serialized(), wire)
    } }

    @Test("T-M2") func tM2() { check {
        let wire = try fixture(2)
        equal(wire.count, 359)
        equal(try bytes(signedBody).count, 198)
        equal(wire.range(of: try bytes("HNSHK:2:4"))?.lowerBound, 148)
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed, message(signedSegments(), encryption: encryptionModel()))
        let body = signedSegments().map { original in
            var result = original
            result.number = 0
            return result
        }
        var encryption = encryptionModel()
        encryption.number = 12
        equal(try message(body, encryption: encryption).serialized(), wire)
    } }

    @Test("T-M3") func tM3() { check {
        let wire = try fixture(3)
        // Independently counted synthetic replacement: 121 payload bytes, 306 wire bytes.
        equal(try bytes(bankBody).count, 121)
        equal(wire.count, 306)
        equal(wire.range(of: try bytes("HIRMG:2:2"))?.lowerBound, 172)
        equal(bankBody.utf8.count - (try bytes(bankBody).count), 3)
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed.dialogID, "testdialog1")
        equal(parsed.messageNumber, 1)
        equal(parsed.reference, MessageReference(dialogID: "testdialog1", messageNumber: 1))
        equal(parsed.encryptionHeader, encryptionModel(bank: true))
        equal(parsed.segments.map(\.number), [2, 3, 4])
        let items = try parsed.feedback()
        equal(items.count, 5)
        guard items.count == 5 else { throw FixtureFailure.missingFixture }
        feedbackEqual(items[0], scope: .message, code: "0010", text: "Testtext A", kind: .success)
        feedbackEqual(items[1], scope: .message, code: "3060", text: "Testtext B", kind: .warning)
        feedbackEqual(items[2], scope: .segment(3), code: "0020", text: "Text C \u{FC}", kind: .success)
        feedbackEqual(items[3], scope: .segment(4), code: "0020", text: "Text D \u{FC}", kind: .success)
        feedbackEqual(items[4], scope: .segment(4), code: "3920", text: "Text E \u{FC}", parameters: ["942", "944"], kind: .warning)
        try roundTrip(wire)
    } }

    @Test("T-M4") func tM4() { check {
        let wire = try fixture(4)
        equal(wire.count, 90)
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed.dialogID, "unbekannt")
        equal(parsed.reference, MessageReference(dialogID: "unbekannt", messageNumber: 1))
        equal(parsed.encryptionHeader, nil)
        let items = try parsed.feedback()
        equal(items.count, 1)
        guard let item = items.first else { throw FixtureFailure.missingFixture }
        feedbackEqual(item, scope: .message, code: "9800", text: "Testtext I", kind: .error)
    } }

    @Test("T-M5") func tM5() { check {
        let wire = try fixture(5)
        equal(wire.count, 164)
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed.dialogID, "testdialog1")
        equal(parsed.messageNumber, 2)
        equal(parsed.reference, MessageReference(dialogID: "testdialog1", messageNumber: 2))
        let items = try parsed.feedback()
        equal(items.count, 3)
        guard items.count == 3 else { throw FixtureFailure.missingFixture }
        feedbackEqual(items[0], scope: .message, code: "9050", text: "Testtext F", kind: .error)
        feedbackEqual(items[1], scope: .segment(3), code: "9210", reference: "2,3", text: "Text G \u{FC}",
                      parameters: ["P1:x", "", "P3"], kind: .error)
        feedbackEqual(items[2], scope: .segment(3), code: "3040", text: "Testtext H", parameters: ["testpoint+1"], kind: .warning)
    } }

    @Test("T-ENV-OK") func tEnvOK() { check {
        let wire = try fixture(6)
        equal(wire.count, 86)
        equal(wire.range(of: try bytes("HKEND:2:1"))?.lowerBound, 61)
        var encryption = minimalEncryption()
        encryption.number = 998
        var body = endSegment()
        body.number = 2
        equal(try FinTSMessage(parsing: wire), message([body], encryption: encryption))
        try roundTrip(wire)
    } }

    @Test("T-E1") func tE1() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", declaredSize: "000000000114")
        fails(.invalidMessage(.sizeMismatch)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E2") func tE2() { check {
        for size in ["00000000113", "0000000000113"] {
            let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", declaredSize: size)
            fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
        }
    } }

    @Test("T-E3") func tE3() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", declaredSize: "00000000011A")
        fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E4") func tE4() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", version: "220")
        fails(.invalidMessage(.unsupportedVersion)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E5") func tE5() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", version: "3a0")
        fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E6") func tE6() { check {
        let wrongNumber = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", header: "HNHBK:2:3")
        let inputs = try [wrongNumber, bytes(" ") + fixture(1), bytes("HNVSK:998:3+0'"), Data()]
        for wire in inputs { fails(.invalidMessage(.missingHeader)) { try FinTSMessage(parsing: wire) } }
    } }

    @Test("T-E7") func tE7() { check {
        let wire = try bytes("HNHBK:1:")
        equal(wire.count, 8)
        fails(.syntax(.unexpectedEnd, offset: 8)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E8") func tE8() { check {
        let wire = try frame(bytes(plainBody), trailer: "")
        equal(wire.count, 101)
        fails(.invalidMessage(.missingTrailer)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E9") func tE9() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+2'")
        fails(.invalidMessage(.messageNumberMismatch)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E10") func tE10() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:2+1'")
        fails(.invalidMessage(.invalidTrailer)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E11") func tE11() { check {
        let body = plainBody.replacingOccurrences(of: "HKVVB:3:3", with: "HKVVB:5:3")
        let wire = try frame(bytes(body), trailer: "HNHBS:4:1+1'")
        fails(.invalidMessage(.segmentNumbering)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E12") func tE12() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", header: "HNHBK:1:2")
        fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E13") func tE13() { check {
        let valid = try frame(bytes(plainBody), dialog: String(repeating: "x", count: 30), trailer: "HNHBS:4:1+1'")
        let invalid = try frame(bytes(plainBody), dialog: String(repeating: "x", count: 31), trailer: "HNHBS:4:1+1'")
        equal(valid.count, 142)
        equal(invalid.count, 143)
        equal(try FinTSMessage(parsing: valid).dialogID, String(repeating: "x", count: 30))
        fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: invalid) }
    } }

    @Test("T-E14") func tE14() { check {
        for (number, count) in [("0", 113), ("10000", 121)] {
            let wire = try frame(bytes(plainBody), number: number, trailer: "HNHBS:4:1+" + number + "'")
            equal(wire.count, count)
            fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
        }
    } }

    @Test("T-E15") func tE15() { check {
        let wire = try frame(bytes("HNHBS:2:1+1'"), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 55)
        fails(.invalidMessage(.misplacedControlSegment)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E16") func tE16() { check {
        let wire = try frame(bytes("HNVSK:998:3+0'HNVSD:999:1+abc'"), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 73)
        fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E17") func tE17() { check {
        let wire = try frame(bytes("HNVSK:998:3+0'HKEND:2:1+0'"), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 69)
        fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E18") func tE18() { check {
        let wire = try frame(envelope(Data(), encryption: "HNVSK:998:3+0'"), trailer: "HNHBS:2:1+1'")
        equal(wire.count, 73)
        fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E19") func tE19() { check {
        let wire = try frame(envelope(bytes("HKEND:2:1+0'"), encryption: "HNVSK:998:3+0'",
                                      dataHeader: "HNVSD:3:1"), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 84)
        fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E20") func tE20() { check {
        let encryption = encryptionWire().replacingOccurrences(of: "HNVSK:998", with: "HNVSK:2")
        let wire = try frame(envelope(bytes(signedBody), encryption: encryption), trailer: "HNHBS:6:1+1'")
        equal(wire.count, 357)
        fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E21") func tE21() { check {
        let payload = try bytes("HNVSD:999:1+@4@abcd'")
        equal(payload.count, 20)
        let wire = try frame(envelope(payload), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 180)
        fails(.invalidMessage(.misplacedControlSegment)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E22") func tE22() { check {
        let inner = try bytes(signedBody.replacingOccurrences(of: "testpin", with: "test?pin"))
        let wire = try frame(envelope(inner), trailer: "HNHBS:6:1+1'")
        equal(inner.count, 199)
        equal(wire.count, 360)
        equal(inner.range(of: try bytes("?p"))?.lowerBound, 194)
        equal(wire.range(of: try bytes("?p"))?.lowerBound, 342)
        fails(.syntax(.invalidEscape, offset: 342)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E23") func tE23() { check {
        let wire = try fixture(1) + bytes("\r\n")
        equal(wire.count, 115)
        fails(.syntax(.unexpectedEnd, offset: 115)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E24") func tE24() { check {
        var wire = try fixture(1)
        wire.append(Data(repeating: 0x78, count: 16_777_217 - wire.count))
        fails(.limitExceeded(.messageBytes)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-E25") func tE25() { check {
        let wire = try frame(bytes("HKEND:2:1+0'"), reference: "", trailer: "HNHBS:3:1+1'")
        let canonical = try frame(bytes("HKEND:2:1+0'"), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 56)
        equal(canonical.count, 55)
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed.reference, nil)
        equal(try parsed.serialized(), canonical)
        equal(try FinTSMessage(parsing: parsed.serialized()), parsed)
    } }

    @Test("T-E26") func tE26() { check {
        let wire = try frame(bytes("HKEND:2:1:+0'"), trailer: "HNHBS:3:1+1'")
        let canonical = try frame(bytes("HKEND:2:1+0'"), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 56)
        equal(canonical.count, 55)
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed.segments.first?.reference, nil)
        equal(try parsed.serialized(), canonical)
        equal(try FinTSMessage(parsing: parsed.serialized()), parsed)
    } }
}

extension SpecVectors1bTests {
    @Test("T-B1") func tB1() { check {
        for dialog in ["", String(repeating: "x", count: 31), "€"] {
            fails(.invalidMessage(.invalidHeader)) { try message(plainSegments(), dialog: dialog).serialized() }
        }
    } }

    @Test("T-B2") func tB2() { check {
        for number in [0, 10000, -1, Int.min, Int.max] {
            fails(.invalidMessage(.invalidHeader)) { try message(plainSegments(), number: number).serialized() }
        }
    } }

    @Test("T-B3") func tB3() { check {
        for id in ["HNHBS", "HNVSD", "HNHBK", "HNVSK"] {
            let body = [segment(id, 0, 1, nil, [[.text("1")]])]
            fails(.invalidMessage(.misplacedControlSegment)) { try message(body).serialized() }
        }
    } }

    @Test("T-B4") func tB4() { check {
        let encryption = segment("HNSHK", 0, 4, nil, [[.text("0")]])
        fails(.invalidMessage(.invalidEnvelope)) { try message([endSegment()], encryption: encryption).serialized() }
    } }

    @Test("T-B5") func tB5() { check {
        let body = Array(repeating: endSegment(), count: 997)
        let wire = try message(body).serialized()
        let outer = try FinTSSyntax.parse(wire)
        equal(outer.count, 999)
        equal(outer.last?.number, 999)
        equal(try FinTSMessage(parsing: wire).segments.map(\.number), Array(2...998))
        fails(.limitExceeded(.segments)) { try message(body + [endSegment()]).serialized() }
    } }

    @Test("T-B6") func tB6() { check {
        let body = Array(repeating: endSegment(), count: 995)
        let wire = try message(body, encryption: minimalEncryption()).serialized()
        let outer = try FinTSSyntax.parse(wire)
        equal(outer.map(\.number), [1, 998, 999, 997])
        equal(try FinTSMessage(parsing: wire).segments.map(\.number), Array(2...996))
        fails(.limitExceeded(.segments)) { try message(body + [endSegment()], encryption: minimalEncryption()).serialized() }
    } }

    @Test("T-B7") func tB7() { check {
        let body = segment("HKIDN", 0, 2, nil, [[.text("280"), .text("12345678")], [.text("t€st")]])
        fails(.unrepresentable(position("HKIDN", 2, 3, 1))) { try message([body]).serialized() }
    } }

    @Test("T-B8") func tB8() { check {
        let body = segment("HKIDN", 0, 2, nil, [[.text("280"), .text("12345678")], [.text("t€st")]])
        fails(.unrepresentable(position("HKIDN", 2, 3, 1))) {
            try message([body], encryption: minimalEncryption()).serialized()
        }
    } }

    @Test("T-B9") func tB9() { check {
        for id in 1...6 { try roundTrip(fixture(id)) }
    } }

    @Test("T-R3") func tR3() { check {
        let parsed = try FinTSMessage(parsing: fixture(2))
        redacted(parsed, markers: ["testpin", "testuser"])
        guard let signature = parsed.segments.last else { throw FixtureFailure.missingFixture }
        redacted(signature, markers: ["testpin", "testuser"])
        let response = try FinTSMessage(parsing: fixture(3))
        redacted(response, markers: ["testdialog1", "testuser", "Text C"])
        guard let reference = response.reference else { throw FixtureFailure.missingFixture }
        redacted(reference, markers: ["testdialog1"])
        for item in try response.feedback() {
            redacted(item, markers: ["Testtext", "Text C", "Text D", "Text E", "942", "944"])
        }
    } }
}

// F B.7.2–B.7.5, pp.32–36; F, pp.115, 129–131.
extension SpecVectors1bTests {
    @Test("T-F1") func tF1() { check {
        fails(.invalidMessage(.messageFeedbackCount)) { try feedback("HIRMS:2:2:3+0020::test'") }
        fails(.invalidMessage(.messageFeedbackCount)) { try message([]).feedback() }
    } }

    @Test("T-F2") func tF2() { check {
        fails(.invalidMessage(.messageFeedbackCount)) { try feedback("HIRMG:2:2+0010::a'HIRMG:3:2+0010::b'") }
    } }

    @Test("T-F3") func tF3() { check {
        fails(.missingValue(position("HIRMS", 3, 1, 4))) {
            try feedback("HIRMG:2:2+0010::a'HIRMS:3:2+0020::test'")
        }
    } }

    @Test("T-F4") func tF4() { check {
        fails(.unsupportedSegmentVersion(segmentID: "HIRMG", segmentNumber: 2)) { try feedback("HIRMG:2:3+0010::a'") }
    } }

    @Test("T-F5") func tF5() { check {
        fails(.missingValue(position("HIRMG", 2, 2, 1))) { try feedback("HIRMG:2:2'") }
    } }

    @Test("T-F6") func tF6() { check {
        for code in ["20", "002A", "@4@0010", "00010", "?+010", "-010"] {
            fails(.invalidValue(position("HIRMG", 2, 2, 1), .dig)) { try feedback("HIRMG:2:2+" + code + "::a'") }
        }
    } }

    @Test("T-F7") func tF7() { check {
        fails(.missingValue(position("HIRMG", 2, 2, 1))) { try feedback("HIRMG:2:2+::a'") }
    } }

    @Test("T-F8") func tF8() { check {
        for body in ["HIRMG:2:2+0010'", "HIRMG:2:2+0010::'"] {
            fails(.missingValue(position("HIRMG", 2, 2, 3))) { try feedback(body) }
        }
    } }

    @Test("T-F9") func tF9() { check {
        equal(try feedback("HIRMG:2:2+0010::a\nb'").first?.text, "a\nb")
    } }

    @Test("T-F10") func tF10() { check {
        let parameters = (1...10).map(String.init)
        let items = try feedback("HIRMG:2:2+0010::a:" + parameters.joined(separator: ":") + "'")
        equal(items.count, 1)
        equal(items.first?.parameters, parameters)
    } }

    @Test("T-F11") func tF11() { check {
        let parameters = (1...11).map(String.init).joined(separator: ":")
        fails(.unexpectedField(position("HIRMG", 2, 2, 14))) { try feedback("HIRMG:2:2+0010::a:" + parameters + "'") }
    } }

    @Test("T-F12") func tF12() { check {
        let body = "HIRMG:2:2+" + Array(repeating: "0010::a", count: 99).joined(separator: "+") + "'"
        equal(try feedback(body).count, 99)
    } }

    @Test("T-F13") func tF13() { check {
        let body = "HIRMG:2:2+" + Array(repeating: "0010::a", count: 100).joined(separator: "+") + "'"
        fails(.unexpectedField(position("HIRMG", 2, 101, 1))) { try feedback(body) }
    } }

    @Test("T-F14") func tF14() { check {
        let items = try feedback("HIRMG:2:2+0010:3:a'")
        equal(items.count, 1)
        guard let item = items.first else { throw FixtureFailure.missingFixture }
        feedbackEqual(item, scope: .message, code: "0010", reference: "3", text: "a", kind: .success)
    } }

    @Test("T-F15") func tF15() { check {
        // Conservative receive-side classification is an API policy, not a FinTS 3.0 code assignment.
        let items = try feedback("HIRMG:2:2+1010::x'HIRMS:3:2:3+5000::y'")
        equal(items.map(\.kind), [.error, .error])
    } }

    @Test("T-F16") func tF16() { check {
        let items = try feedback("HIRMG:2:2+0010::a+3010::b+9010::c'")
        equal(items.map(\.kind), [.success, .warning, .error])
    } }
}

extension SpecVectors1bTests {
    @Test("T-REVIEW5-HNHBK") func tReview5Header() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", header: "HNHBK:1:3:7")
        fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-REVIEW5-HNHBS") func tReview5Trailer() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1:7+1'")
        fails(.invalidMessage(.invalidTrailer)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-REVIEW5-HNVSK") func tReview5EncryptionHeader() { check {
        let wire = try frame(envelope(bytes("HKEND:2:1+0'"), encryption: "HNVSK:998:3:7+0'"),
                             trailer: "HNHBS:3:1+1'")
        fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-REVIEW5-HNVSD") func tReview5EncryptionData() { check {
        let wire = try frame(envelope(bytes("HKEND:2:1+0'"), dataHeader: "HNVSD:999:1:7"),
                             trailer: "HNHBS:3:1+1'")
        fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-REVIEW6") func tReview6EmptyEnvelope() { check {
        fails(.invalidMessage(.invalidEnvelope)) { try message([], encryption: minimalEncryption()).serialized() }
    } }

    @Test("T-REVIEW7") func tReview7ReferenceRedaction() { check {
        let reference = MessageReference(dialogID: "reference-marker-\u{FC}", messageNumber: 8371)
        redacted(reference, markers: ["reference-marker", "8371"])
    } }

    @Test("T-REVIEW8") func tReview8InvalidIDRedaction() { check {
        let input = segment("secret-id-marker", 2, 1, nil, [[.text("element-marker")]])
        redacted(input, markers: ["secret-id-marker", "element-marker"])
        let marked = String(describing: input).contains("<invalid>")
        #expect(marked)
    } }

    @Test("T-ALSO-BINARY-FIXPOINT") func tAlsoBinaryFixpoint() { check {
        let binary = Data([0x27, 0x40, 0x3F, 0x2B, 0x3A, 0x00, 0xFF, 0x0D, 0x0A])
        let payload = try bytes("HKTST:2:1+@9@") + binary + bytes(":tail'")
        equal(payload.count, 28)
        let wire = try frame(envelope(payload), trailer: "HNHBS:3:1+1'")
        let first = try FinTSMessage(parsing: wire)
        equal(first.segments, [segment([[.binary(binary), .text("tail")]])])
        let serialized = try first.serialized()
        equal(serialized, wire)
        let second = try FinTSMessage(parsing: serialized)
        equal(second, first)
        equal(try second.serialized(), serialized)
    } }

    @Test("T-ALSO-SECOND-HNHBK") func tAlsoSecondHeader() { check {
        let body = plainBody + "HNHBK:4:3+000000000000+300+0+1'"
        let wire = try frame(bytes(body), trailer: "HNHBS:5:1+1'")
        fails(.invalidMessage(.misplacedControlSegment)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-ALSO-TRAILING-SEGMENT") func tAlsoTrailingSegment() { check {
        for suffix in ["HKEND:5:1'", "HNHBK:5:3+000000000000+300+0+1'"] {
            let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", suffix: suffix)
            fails(.invalidMessage(.missingTrailer)) { try FinTSMessage(parsing: wire) }
        }
    } }
}

// Additional format coverage: F B.3–B.4, pp.19–22; I.3, p.188.
extension SpecVectors1bTests {
    @Test("T-X-ABSENT-ACCESSORS") func tExtraAbsentAccessors() { check {
        for input in [segment([]), segment([[.text("")]])] {
            for (element, component) in [(2, 1), (3, 1), (1, 1), (2, 0), (2, -1), (Int.min, Int.max)] {
                equal(try input.an(element, component), nil)
                equal(try input.txt(element, component), nil)
                equal(try input.num(element, component), nil)
                equal(try input.dig(element, component), nil)
                equal(try input.jn(element, component), nil)
                equal(try input.date(element, component), nil)
                equal(try input.time(element, component), nil)
                equal(try input.wrt(element, component), nil)
                equal(try input.cur(element, component), nil)
                equal(try input.bin(element, component), nil)
            }
        }
    } }

    @Test("T-X-BINARY-TYPE-BOUNDARY") func tExtraBinaryTypeBoundary() { check {
        for data in [Data(), Data([0x31]), Data([0x00, 0xFF, 0x27, 0x40])] {
            let input = binaryValue(data)
            fails(.invalidValue(position(), .an)) { try input.an(2) }
            fails(.invalidValue(position(), .txt)) { try input.txt(2) }
            fails(.invalidValue(position(), .num)) { try input.num(2) }
            fails(.invalidValue(position(), .dig)) { try input.dig(2) }
            fails(.invalidValue(position(), .jn)) { try input.jn(2) }
            fails(.invalidValue(position(), .dat)) { try input.date(2) }
            fails(.invalidValue(position(), .tim)) { try input.time(2) }
            fails(.invalidValue(position(), .wrt)) { try input.wrt(2) }
            fails(.invalidValue(position(), .cur)) { try input.cur(2) }
            equal(try input.bin(2), data)
        }
    } }

    @Test("T-X-TEXT-CHARSET") func tExtraTextCharset() { check {
        let scalars = (0x20...0x7E).map { Unicode.Scalar($0) } + (0xA1...0xFF).map { Unicode.Scalar($0) }
        let text = "x" + String(String.UnicodeScalarView(scalars.compactMap { $0 })) + "y"
        equal(try value(text).an(2), text)
        equal(try value(text + "\r\nz").txt(2), text + "\r\nz")
        // PR 2c: txt is on the receive allowlist and returns any Latin-1 scalar (U+0000–U+00FF) verbatim;
        // scalars outside Latin-1 cannot come from a received message and stay rejected. an stays strict.
        for latin1 in ["\0", "\t", "\u{7F}", "\u{80}", "\u{9F}", "\u{A0}"] {
            let input = segment([[.text("a" + latin1 + "b")]])
            fails(.invalidValue(position(), .an)) { try input.an(2) }
            equal(try input.txt(2), "a" + latin1 + "b")
        }
        for outside in ["€", "e\u{301}"] {
            let input = segment([[.text("a" + outside + "b")]])
            fails(.invalidValue(position(), .an)) { try input.an(2) }
            fails(.invalidValue(position(), .txt)) { try input.txt(2) }
        }
        for lineEnd in ["\r", "\n", "\r\n"] {
            fails(.invalidValue(position(), .an)) { try value("a" + lineEnd + "b").an(2) }
        }
    } }

    @Test("T-X-FORMAT-POSITIONS") func tExtraFormatPositions() { check {
        let input = segment("HKTST", 17, 1, nil, [[.text("keep")], [.text(""), .binary(Data())]])
        let pos = position("HKTST", 17, 3, 2)
        fails(.invalidValue(pos, .an)) { try input.an(3, 2) }
        fails(.invalidValue(pos, .txt)) { try input.txt(3, 2) }
        fails(.invalidValue(pos, .num)) { try input.num(3, 2) }
        fails(.invalidValue(pos, .dig)) { try input.dig(3, 2) }
        fails(.invalidValue(pos, .jn)) { try input.jn(3, 2) }
        fails(.invalidValue(pos, .dat)) { try input.date(3, 2) }
        fails(.invalidValue(pos, .tim)) { try input.time(3, 2) }
        fails(.invalidValue(pos, .wrt)) { try input.wrt(3, 2) }
        fails(.invalidValue(pos, .cur)) { try input.cur(3, 2) }
        fails(.invalidValue(position("HKTST", 17, 2, 1), .bin)) { try input.bin(2) }
    } }

    @Test("T-X-DATE-BOUNDARIES") func tExtraDateBoundaries() { check {
        for (year, february) in [(1000, 28), (1600, 29), (1700, 28), (1900, 28), (2000, 29),
                                 (2024, 29), (2100, 28), (2400, 29), (9999, 28)] {
            let monthLengths = [31, february, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            for (index, last) in monthLengths.enumerated() {
                let month = index + 1
                let monthText = month < 10 ? "0" + String(month) : String(month)
                for day in [1, last] {
                    let dayText = day < 10 ? "0" + String(day) : String(day)
                    let wire = String(year) + monthText + dayText
                    let expected = try FinTSDate(year: year, month: month, day: day)
                    equal(Field.date(expected), .text(wire))
                    equal(try value(wire).date(2), expected)
                }
                fails(.invalidArgument(.dat)) { try FinTSDate(year: year, month: month, day: last + 1) }
                fails(.invalidValue(position(), .dat)) { try value(String(year) + monthText + String(last + 1)).date(2) }
            }
        }
    } }

    @Test("T-X-TIME-CONSTRUCTORS") func tExtraTimeConstructors() { check {
        for (hour, minute, second, text) in [(0, 0, 0, "000000"), (1, 2, 3, "010203"), (23, 59, 59, "235959")] {
            equal(Field.time(try FinTSTime(hour: hour, minute: minute, second: second)), .text(text))
        }
    } }

    @Test("T-X-NUM-CONSTRUCTOR-BOUNDARIES") func tExtraNumConstructorBoundaries() { check {
        // Construction and reading share one range: whatever is built reads back unchanged.
        let largest = 999_999_999_999_999_999
        equal(try Field.num(largest), .text("999999999999999999"))
        equal(try segment([[try Field.num(largest)]]).num(2), largest)
        let wire = try FinTSSyntax.serialize([segment([[try Field.num(largest)]])])
        equal(try FinTSSyntax.parse(wire).first?.num(2), largest)
        for number in [largest + 1, Int.max, Int.min] {
            fails(.invalidArgument(.num)) { try Field.num(number) }
        }
        for text in ["00", "000", "1\n", "\r1", "1e2", "1_000"] {
            fails(.invalidValue(position(), .num)) { try value(text).num(2) }
        }
    } }

    @Test("T-X-WRT-CANONICAL-BOUNDARIES") func tExtraWrtBoundaries() { check {
        for text in ["0,00000000000001", "123456789012345,"] {
            fails(.invalidValue(position(), .wrt)) { try value(text).wrt(2) }
        }
        let cases: [(String, UInt64, Int)] = [
            ("0,0", 0, 0), ("0,00", 0, 0), ("7,00", 7, 0), ("7,10", 71, -1), ("7,0000000000000", 7, 0),
            ("0,000000000001", 1, -12), ("7,0000000000001", 70_000_000_000_001, -13)
        ]
        for (text, significand, exponent) in cases {
            let actual = try value(text).wrt(2)
            let expected = decimal(significand, exponent)
            equal(actual, expected)
            equal(actual?.exponent, expected.exponent)
        }
    } }

    @Test("T-X-SENDER-TEXT-BOUNDARY") func tExtraSenderTextBoundary() { check {
        for text in [" marker", "marker ", " marker "] {
            let body = segment("HKTST", 0, 1, nil, [[.text(text)]])
            fails(.unrepresentable(position("HKTST", 2, 2, 1))) { try message([body]).serialized() }
            fails(.unrepresentable(position("HKTST", 2, 2, 1))) {
                try message([body], encryption: minimalEncryption()).serialized()
            }
            let encryption = segment("HNVSK", 0, 3, nil, [[.text(text)]])
            fails(.unrepresentable(position("HNVSK", 998, 2, 1))) {
                try message([endSegment()], encryption: encryption).serialized()
            }
        }
    } }

    @Test("T-X-RECEIVE-TEXT-BOUNDARY") func tExtraReceiveTextBoundary() { check {
        let wire = try frame(bytes("HKTST:2:1+ marker '"), trailer: "HNHBS:3:1+1'")
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed.segments.first?.field(2), .text(" marker "))
        fails(.unrepresentable(position("HKTST", 2, 2, 1))) { try parsed.serialized() }
    } }

    @Test("T-X-SENDER-DIALOG-BOUNDARY") func tExtraSenderDialogBoundary() { check {
        for dialog in ["x ", " x", " x "] {
            fails(.invalidMessage(.invalidHeader)) { try message([endSegment()], dialog: dialog).serialized() }
            let reference = MessageReference(dialogID: dialog, messageNumber: 1)
            fails(.invalidMessage(.invalidHeader)) { try message([endSegment()], reference: reference).serialized() }
            let wire = try frame(bytes("HKEND:2:1+0'"), dialog: dialog, reference: dialog + ":1",
                                 trailer: "HNHBS:3:1+1'")
            let parsed = try FinTSMessage(parsing: wire)
            equal(parsed.dialogID, dialog)
            equal(parsed.reference, reference)
            fails(.invalidMessage(.invalidHeader)) { try parsed.serialized() }
        }
    } }
}

// Additional framing coverage: F B.5, pp.23–24; B.8, pp.41–42; F, pp.115–132.
extension SpecVectors1bTests {
    @Test("T-X-HEADER-SHAPE") func tExtraHeaderShape() { check {
        for dialog in ["", "@1@x", "a:b", "a\rb", "a\nb"] {
            let wire = try frame(bytes(plainBody), dialog: dialog, trailer: "HNHBS:4:1+1'")
            fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
        }
        for version in ["", "@3@300", "300:x", "0300", "?+300", "-300"] {
            let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", version: version)
            fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
        }
        for number in ["", "01", "-1", "?+1", "1:2", "@1@1"] {
            let wire = try frame(bytes(plainBody), number: number, trailer: "HNHBS:4:1+1'")
            fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
        }
        for reference in ["testdialog1:1+extra", "testdialog1:1+", "testdialog1:1:extra"] {
            let wire = try frame(bytes(plainBody), reference: reference, trailer: "HNHBS:4:1+1'")
            fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
        }
    } }

    @Test("T-X-HEADER-VERSION-WIDTH") func tExtraHeaderVersionWidth() { check {
        let wire = try frame(bytes(plainBody), trailer: "HNHBS:4:1+1'", version: "3000")
        fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-X-TRAILER-SHAPE") func tExtraTrailerShape() { check {
        for trailer in ["HNHBS:4:1'", "HNHBS:4:1+'", "HNHBS:4:1+0'", "HNHBS:4:1+10000'",
                        "HNHBS:4:1+01'", "HNHBS:4:1+?+1'", "HNHBS:4:1+-1'", "HNHBS:4:1+@1@1'",
                        "HNHBS:4:1+1:1'", "HNHBS:4:1+1+'", "HNHBS:4:1+1+extra'"] {
            let wire = try frame(bytes(plainBody), trailer: trailer)
            fails(.invalidMessage(.invalidTrailer)) { try FinTSMessage(parsing: wire) }
        }
    } }

    @Test("T-X-REFERENCE-PARSE") func tExtraReferenceParse() { check {
        for reference in ["testdialog1", ":1", "testdialog1:", "testdialog1:0", "testdialog1:10000",
                          "testdialog1:01", "testdialog1:?+1", "@1@x:1", "x:@1@1", "x\ny:1",
                          String(repeating: "x", count: 31) + ":1"] {
            let wire = try frame(bytes(plainBody), reference: reference, trailer: "HNHBS:4:1+1'")
            fails(.invalidMessage(.invalidHeader)) { try FinTSMessage(parsing: wire) }
        }
        let wire = try frame(bytes(plainBody), number: "17", reference: "testdialog1:9999", trailer: "HNHBS:4:1+17'")
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed.messageNumber, 17)
        equal(parsed.reference, MessageReference(dialogID: "testdialog1", messageNumber: 9999))
        try roundTrip(wire)
    } }

    @Test("T-X-REFERENCE-SERIALIZE") func tExtraReferenceSerialize() { check {
        for dialog in ["", String(repeating: "x", count: 31), "€", "x\ny", "x\ry"] {
            let reference = MessageReference(dialogID: dialog, messageNumber: 1)
            fails(.invalidMessage(.invalidHeader)) { try message(plainSegments(), reference: reference).serialized() }
        }
        for number in [0, -1, 10000, Int.min, Int.max] {
            let reference = MessageReference(dialogID: "testdialog1", messageNumber: number)
            fails(.invalidMessage(.invalidHeader)) { try message(plainSegments(), reference: reference).serialized() }
        }
    } }

    @Test("T-X-DIALOG-UNESCAPED-LENGTH") func tExtraDialogLength() { check {
        let dialog = String(repeating: "\u{FC}+", count: 15)
        equal(try bytes(dialog).count, 30)
        equal(try bytes(escaped(dialog)).count, 45)
        let reference = escaped(dialog) + ":9999"
        let wire = try frame(bytes(plainBody), dialog: escaped(dialog), number: "9999",
                             reference: reference, trailer: "HNHBS:4:1+9999'")
        let model = message(plainSegments(), dialog: dialog, number: 9999,
                            reference: MessageReference(dialogID: dialog, messageNumber: 9999))
        equal(try FinTSMessage(parsing: wire), model)
        equal(try model.serialized(), wire)
    } }

    @Test("T-X-NUMBERING") func tExtraNumbering() { check {
        for (body, trailer) in [("HKEND:3:1+0'", "HNHBS:3:1+1'"),
                                ("HKEND:2:1+0'HKTST:2:1+x'", "HNHBS:4:1+1'"),
                                ("HKEND:2:1+0'", "HNHBS:4:1+1'")] {
            let plain = try frame(bytes(body), trailer: trailer)
            fails(.invalidMessage(.segmentNumbering)) { try FinTSMessage(parsing: plain) }
            let wrapped = try frame(envelope(bytes(body)), trailer: trailer)
            fails(.invalidMessage(.segmentNumbering)) { try FinTSMessage(parsing: wrapped) }
        }
    } }

    @Test("T-X-NUMBER-ASSIGNMENT") func tExtraNumberAssignment() { check {
        let body = [segment("HKTST", 999, 1, 7, [[.text("x")]]), segment("HITST", -3, 2, 8, [[.text("y")]])]
        let expected = [segment("HKTST", 2, 1, 7, [[.text("x")]]), segment("HITST", 3, 2, 8, [[.text("y")]])]
        let model = message(body)
        equal(try FinTSMessage(parsing: model.serialized()).segments, expected)
        equal(model.segments, body)
        var encryption = minimalEncryption()
        encryption.number = -1
        encryption.reference = 7
        let parsed = try FinTSMessage(parsing: message(body, encryption: encryption).serialized())
        equal(parsed.segments, expected)
        equal(parsed.encryptionHeader?.number, 998)
        equal(parsed.encryptionHeader?.reference, nil)
    } }

    @Test("T-X-ENVELOPE-VERSIONS") func tExtraEnvelopeVersions() { check {
        for version in [1, 2, 4] {
            let wire = try frame(envelope(bytes("HKEND:2:1+0'"), encryption: "HNVSK:998:" + String(version) + "+0'"),
                                 trailer: "HNHBS:3:1+1'")
            fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
            var encryption = minimalEncryption()
            encryption.version = version
            fails(.invalidMessage(.invalidEnvelope)) { try message([endSegment()], encryption: encryption).serialized() }
        }
        let wire = try frame(envelope(bytes("HKEND:2:1+0'"), dataHeader: "HNVSD:999:2"), trailer: "HNHBS:3:1+1'")
        fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-X-ENVELOPE-CARDINALITY") func tExtraEnvelopeCardinality() { check {
        for extra in ["+extra", "+", ":extra", ":"] {
            let wire = try frame(envelope(bytes("HKEND:2:1+0'"), extra: extra), trailer: "HNHBS:3:1+1'")
            fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
        }
        for middle in ["HNVSK:998:3+0'HNVSD:999:1'", "HNVSK:998:3+0'HNVSD:999:1+'",
                       "HNVSK:998:3+0'HNVSD:999:1+@12@HKEND:2:1+0''HKTST:3:1+x'"] {
            let wire = try frame(bytes(middle), trailer: "HNHBS:3:1+1'")
            fails(.invalidMessage(.invalidEnvelope)) { try FinTSMessage(parsing: wire) }
        }
    } }

    @Test("T-X-ENVELOPE-RESERVED-NUMBERS") func tExtraEnvelopeReservedNumbers() { check {
        let body = (2...997).map { "HKEND:" + String($0) + ":1+0'" }.joined()
        let wire = try frame(envelope(bytes(body)), trailer: "HNHBS:998:1+1'")
        fails(.invalidMessage(.segmentNumbering)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-X-INNER-CONTROL-SEGMENTS") func tExtraInnerControlSegments() { check {
        for inner in ["HNVSK:2:3+0'", "HNHBK:2:3+000000000000+300+0+1'", "HNHBS:2:1+1'"] {
            let wire = try frame(envelope(bytes(inner)), trailer: "HNHBS:3:1+1'")
            fails(.invalidMessage(.misplacedControlSegment)) { try FinTSMessage(parsing: wire) }
        }
        let wire = try frame(bytes("HNVSD:2:1+@12@HKEND:2:1+0''"), trailer: "HNHBS:3:1+1'")
        fails(.invalidMessage(.misplacedControlSegment)) { try FinTSMessage(parsing: wire) }
    } }

    @Test("T-X-EMPTY-CONTROL-REFERENCES") func tExtraEmptyControlReferences() { check {
        let body = try envelope(bytes("HKEND:2:1+0'"), encryption: "HNVSK:998:3:+0'", dataHeader: "HNVSD:999:1:")
        let wire = try frame(body, trailer: "HNHBS:3:1:+1'", header: "HNHBK:1:3:")
        let parsed = try FinTSMessage(parsing: wire)
        equal(parsed.encryptionHeader?.reference, nil)
        equal(try parsed.serialized(), try fixture(6))
        equal(try FinTSMessage(parsing: parsed.serialized()), parsed)
    } }

    @Test("T-X-INNER-NORMALIZATION-FIXPOINT") func tExtraInnerNormalization() { check {
        let payload = try bytes("HKEND:2:1:+0'")
        let wire = try frame(envelope(payload, encryption: "HNVSK:998:3+0'"), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 87)
        let parsed = try FinTSMessage(parsing: wire)
        equal(try parsed.serialized(), try fixture(6))
        equal(try FinTSMessage(parsing: parsed.serialized()), parsed)
    } }

    @Test("T-X-BINARY-LENGTH-LEADING-ZEROS") func tExtraBinaryLengthLeadingZeros() { check {
        let wire = try frame(bytes("HNVSK:998:3+0'HNVSD:999:1+@0012@HKEND:2:1+0''"), trailer: "HNHBS:3:1+1'")
        equal(wire.count, 88)
        let parsed = try FinTSMessage(parsing: wire)
        let canonical = try fixture(6)
        equal(canonical.count, 86)
        equal(parsed, try FinTSMessage(parsing: canonical))
        equal(try parsed.serialized(), canonical)
        equal(try FinTSMessage(parsing: parsed.serialized()), parsed)
    } }

    @Test("T-X-SLICED-DATA") func tExtraSlicedData() { check {
        let wire = try fixture(2)
        let padded = Data(repeating: 0xFF, count: 37) + wire + Data([0])
        let slice = padded[37..<(37 + wire.count)]
        equal(slice.startIndex, 37)
        equal(try FinTSMessage(parsing: slice), try FinTSMessage(parsing: wire))
        let badInner = try bytes(signedBody.replacingOccurrences(of: "testpin", with: "test?pin"))
        let badWire = try frame(envelope(badInner), trailer: "HNHBS:6:1+1'")
        let badPadded = Data(repeating: 0, count: 37) + badWire
        fails(.syntax(.invalidEscape, offset: 342)) { try FinTSMessage(parsing: badPadded[37...]) }
    } }

    @Test("T-X-INNER-ERROR-OFFSETS") func tExtraInnerErrorOffsets() { check {
        let cases: [(String, SyntaxViolation, Int)] = [
            ("HKTST:2:1+x?z'", .invalidEscape, 11),
            ("HKTST:2:1+@99@x'", .binaryLengthExceedsInput, 10),
            ("HKTST:2:1+@x@x'", .invalidBinaryLength, 10),
            ("HKTST:2:1+@1@xy'", .misplacedBinary, 14),
            ("HKTST:2:1+x", .unexpectedEnd, 11),
            ("hktst:2:1+x'", .invalidSegmentHeader, 0)
        ]
        for (text, violation, relativeOffset) in cases {
            let payload = try bytes(text)
            let wire = try frame(envelope(payload), trailer: "HNHBS:3:1+1'")
            let start = wire.count - payload.count - (try bytes("'HNHBS:3:1+1'").count)
            equal(start, 147)
            fails(.syntax(violation, offset: start + relativeOffset)) { try FinTSMessage(parsing: wire) }
        }
        let payload = try bytes("HKTST:2:1+x\0'")
        let wire = try frame(envelope(payload), trailer: "HNHBS:3:1+1'")
        let received = try FinTSMessage(parsing: wire)
        equal(received.segments.first?.field(2), .text("x\0"))
        fails(.unrepresentable(position())) { try received.serialized() }
    } }

    @Test("T-X-PAYLOAD-OFFSET-DECOY") func tExtraPayloadOffsetDecoy() { check {
        let text = "HKTST:2:1+x?z'"
        let payload = try bytes(text)
        let encryption = "HNVSK:998:3+@" + String(payload.count) + "@" + text + "'"
        let wire = try frame(envelope(payload, encryption: encryption), trailer: "HNHBS:3:1+1'")
        let start = wire.count - payload.count - (try bytes("'HNHBS:3:1+1'").count)
        let firstOccurrence = wire.range(of: payload)?.lowerBound
        equal(firstOccurrence, 47)
        equal(start, 78)
        fails(.syntax(.invalidEscape, offset: start + 11)) { try FinTSMessage(parsing: wire) }
    } }
}

// Additional feedback coverage: F B.7, pp.31–36; F, pp.115, 129–131; H.1.5, pp.141–142.
extension SpecVectors1bTests {
    @Test("T-X-FEEDBACK-LENGTH-BOUNDARIES") func tExtraFeedbackLengthBoundaries() { check {
        let text = String(repeating: "\u{FC}", count: 80)
        let parameter = String(repeating: "+", count: 35)
        let reference = "123,456"
        let body = "HIRMG:2:2+9050::test'HIRMS:3:2:9+9210:" + reference + ":" + text + ":" + escaped(parameter) + "'"
        let items = try feedback(body)
        equal(items.count, 2)
        guard let item = items.last else { throw FixtureFailure.missingFixture }
        feedbackEqual(item, scope: .segment(9), code: "9210", reference: reference,
                      text: text, parameters: [parameter], kind: .error)
        equal(try feedback("HIRMG:2:2+0010::" + text + "x'").first?.text, text + "x")
        equal(try feedback("HIRMG:2:2+9050::test'HIRMS:3:2:9+9210:" + reference + "7:test'").last?.referenceElement,
              reference + "7")
        equal(try feedback("HIRMG:2:2+0010::test:" + escaped(parameter + "x") + "'").first?.parameters,
              [parameter + "x"])
    } }

    @Test("T-X-FEEDBACK-ESCAPED-TEXT-LENGTH") func tExtraFeedbackEscapedTextLength() { check {
        let text = String(repeating: "+:@?'", count: 16)
        equal(try bytes(text).count, 80)
        equal(try bytes(escaped(text)).count, 160)
        let items = try feedback("HIRMG:2:2+0010::" + escaped(text) + "'")
        equal(items.first?.text, text)
        equal(try feedback("HIRMG:2:2+0010::" + escaped(text + "+") + "'").first?.text, text + "+")
    } }

    @Test("T-X-FEEDBACK-POSITIONAL-PARAMETERS") func tExtraFeedbackPositionalParameters() { check {
        let items = try feedback("HIRMG:2:2+0010::test'HIRMS:3:2:7+3040::test::P2::'")
        equal(items.count, 2)
        equal(items.last?.parameters, ["", "P2", "", ""])
        let emptyTen = try feedback("HIRMG:2:2+0010::test" + String(repeating: ":", count: 10) + "'")
        equal(emptyTen.first?.parameters, Array(repeating: "", count: 10))
    } }

    @Test("T-X-FEEDBACK-HIRMS-VERSION") func tExtraFeedbackHIRMSVersion() { check {
        for version in [1, 3] {
            fails(.unsupportedSegmentVersion(segmentID: "HIRMS", segmentNumber: 3)) {
                try feedback("HIRMG:2:2+0010::a'HIRMS:3:" + String(version) + ":7+0020::b'")
            }
        }
    } }

    @Test("T-X-FEEDBACK-HIRMS-CARDINALITY") func tExtraFeedbackHIRMSCardinality() { check {
        let prefix = "HIRMG:2:2+9050::a'HIRMS:3:2:7"
        fails(.missingValue(position("HIRMS", 3, 2, 1))) { try feedback(prefix + "'") }
        let ninetyNine = Array(repeating: "3010::a", count: 99).joined(separator: "+")
        equal(try feedback(prefix + "+" + ninetyNine + "'").count, 100)
        fails(.unexpectedField(position("HIRMS", 3, 101, 1))) { try feedback(prefix + "+" + ninetyNine + "+3010::a'") }
    } }

    @Test("T-X-FEEDBACK-AN-TYPES") func tExtraFeedbackANTypes() { check {
        let prefix = "HIRMG:2:2+9050::a'HIRMS:3:2:7+9210:"
        for reference in ["@1@3", "3\r", "3\n"] {
            fails(.invalidValue(position("HIRMS", 3, 2, 2), .an)) { try feedback(prefix + reference + ":test'") }
        }
        for text in ["@4@test", "@0@"] {
            fails(.invalidValue(position("HIRMS", 3, 2, 3), .an)) { try feedback(prefix + ":" + text + "'") }
        }
        for parameter in ["@1@x", "@0@"] {
            fails(.invalidValue(position("HIRMS", 3, 2, 5), .an)) { try feedback(prefix + ":test:P1:" + parameter + "'") }
        }
        for text in ["a\rb", "a\nb", "a\r\nb"] {
            equal(try feedback(prefix + ":" + text + "'").last?.text, text)
            equal(try feedback(prefix + ":test:P1:" + text + "'").last?.parameters, ["P1", text])
        }
    } }

    @Test("T-X-FEEDBACK-LATER-ELEMENT-POSITION") func tExtraFeedbackLaterElementPosition() { check {
        fails(.invalidValue(position("HIRMS", 7, 3, 1), .dig)) {
            try feedback("HIRMG:2:2+9050::a'HIRMS:7:2:9+9210::b+bad::c'")
        }
        fails(.missingValue(position("HIRMS", 7, 3, 3))) {
            try feedback("HIRMG:2:2+9050::a'HIRMS:7:2:9+9210::b+9210::'")
        }
    } }

    @Test("T-X-FEEDBACK-NONFEEDBACK-SEGMENTS") func tExtraFeedbackNonfeedbackSegments() { check {
        let body = "HNSHK:2:4+opaque'HIRMG:3:2+0010::a'HITST:4:7+ignored'"
            + "HIRMS:5:2:9+0020::b+3010::c'HNSHA:6:2+testpin'"
        let items = try feedback(body)
        equal(items.map(\.scope), [.message, .segment(9), .segment(9)])
        equal(items.map(\.code), ["0010", "0020", "3010"])
    } }

    @Test("T-X-FEEDBACK-HIRMG-SEGMENT-REFERENCE") func tExtraFeedbackMessageSegmentReference() { check {
        equal(try feedback("HIRMG:2:2:7+0010::test'").map(\.scope), [.message])
    } }

    @Test("T-X-FEEDBACK-DUPLICATE-REFERENCE") func tExtraFeedbackDuplicateReference() { check {
        // F B.7.3, p.33.
        let items = try feedback("HIRMG:2:2+0010::a'HIRMS:3:2:7+0020::b'HIRMS:4:2:7+3010::c'")
        equal(items.map(\.scope), [.message, .segment(7), .segment(7)])
        equal(items.map(\.code), ["0010", "0020", "3010"])
    } }

    @Test("T-X-FEEDBACK-MESSAGE-SUCCESS-WITH-ERROR") func tExtraFeedbackMessageSuccessWithError() { check {
        // F B.7.2, p.32.
        equal(try feedback("HIRMG:2:2+0010::a'HIRMS:3:2:7+9210::b'").map(\.kind), [.success, .error])
    } }

    @Test("T-X-FEEDBACK-SEGMENT-CLASS-COMBINATION") func tExtraFeedbackSegmentClassCombination() { check {
        // F B.7.5.2, pp.35–36.
        equal(try feedback("HIRMG:2:2+9050::a'HIRMS:3:2:7+0020::b+9210::c'").map(\.kind), [.error, .success, .error])
        equal(try feedback("HIRMG:2:2+0010::a'HIRMS:3:2:7+0020::b+0020::c'").map(\.kind), [.success, .success, .success])
    } }

    @Test("T-X-FEEDBACK-ELEMENT-REFERENCE-FORMAT") func tExtraFeedbackElementReferenceFormat() { check {
        // F, p.115.
        for reference in ["0", "-1", "+1", "2,0", "2,,3", "word"] {
            let items = try feedback("HIRMG:2:2+9050::a'HIRMS:3:2:7+9210:" + escaped(reference) + ":b'")
            equal(items.last?.referenceElement, reference)
        }
    } }

    @Test("T-X-FEEDBACK-UNKNOWN-CLASSES") func tExtraFeedbackUnknownClasses() { check {
        // Design Q6: fail-closed classification without inventing FinTS 3.0 code meanings.
        for digit in [1, 2, 4, 5, 6, 7, 8] {
            let code = String(digit) + "123"
            equal(try feedback("HIRMG:2:2+" + code + "::test'").first?.kind, .error)
        }
        for (code, kind) in [("0999", Feedback.Kind.success), ("3999", .warning), ("9999", .error)] {
            let items = try feedback("HIRMG:2:2+" + code + "::test'")
            equal(items.first?.code, code)
            equal(items.first?.kind, kind)
        }
    } }

    @Test("T-X-ERROR-REDACTION") func tExtraErrorRedaction() { check {
        func safeError(_ expected: FinTSError, _ action: () throws -> Void) {
            fails(expected) {
                do {
                    try action()
                } catch {
                    var dumped = ""
                    dump(error, to: &dumped)
                    for rendering in [String(describing: error), String(reflecting: error), dumped] {
                        for marker in ["value-marker", "dialog-marker", "testpin", "testuser", "HNSHA:5:2+"] {
                            let hidden = !rendering.contains(marker)
                            #expect(hidden)
                        }
                    }
                    let ascii = String(describing: error).unicodeScalars.allSatisfy { $0.value < 128 }
                    #expect(ascii)
                    throw error
                }
            }
        }
        safeError(.invalidValue(position(), .num)) { _ = try value("value-marker").num(2) }
        safeError(.invalidMessage(.invalidHeader)) {
            _ = try message([], dialog: String(repeating: "dialog-marker", count: 4)).serialized()
        }
        safeError(.invalidValue(position("HIRMG", 2, 2, 3), .an)) {
            _ = try feedback("HIRMG:2:2+0010::@16@testpin\ntestuser'")
        }
        safeError(.syntax(.invalidEscape, offset: 345)) {
            let payload = try bytes(signedBody.replacingOccurrences(of: "testpin", with: "testpin?x"))
            _ = try FinTSMessage(parsing: frame(envelope(payload), trailer: "HNHBS:6:1+1'"))
        }
    } }
}
