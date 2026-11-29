// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.

import Foundation
import Testing
import FinTSKit

// References are to Formals 2017-10-06, PDF page markers, not printed page numbers.
// Protocol assertions: B.1, B.3.3, B.4.1, F, H.1, I.3.
// API, diagnostics, resource caps and redaction assertions are project contracts.
// Deliberate design differences: T-S21 accepts leading-zero binary lengths;
// T-S34/T-X20 accept version zero; T-W1 corrects escaping and byte count;
// T-X18 restricts ID prefixes; T-S34/T-X19 reject non-alphanumeric IDs.
// T-S21 writes canonical lengths; T-S24 caps total length digits at nine.
// Receive tolerance and the digit cap are project policy; see H.1.4 p.141.
// Every fixture is synthetic. Helpers expose only Boolean/count diagnostics,
// even when the implementation's own redaction is defective.

@Suite(.serialized)
struct SpecVectors1aTests {
    private func equal<T: Equatable>(
        _ actual: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let matches = actual == expected
        #expect(matches, "Value mismatch; contents withheld", sourceLocation: sourceLocation)
    }

    private func bytes(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) -> Data {
        var result = Data()
        for scalar in text.unicodeScalars {
            guard let byte = UInt8(exactly: scalar.value) else {
                Issue.record("Non-Latin-1 test fixture", sourceLocation: sourceLocation)
                return Data()
            }
            result.append(byte)
        }
        return result
    }

    private func segment(
        _ elements: [[Field]] = [], id: String = "HKTST", number: Int = 2,
        version: Int = 1, reference: Int? = nil
    ) -> Segment {
        Segment(id: id, number: number, version: version, reference: reference, elements: elements)
    }

    private func position(_ element: Int = 2, _ component: Int = 1) -> FieldPosition {
        FieldPosition(segmentID: "HKTST", segmentNumber: 2, element: element, component: component)
    }

    private func parsed(
        _ input: Data, sourceLocation: SourceLocation = #_sourceLocation
    ) -> [Segment]? {
        do { return try FinTSSyntax.parse(input) }
        catch {
            Issue.record("Unexpected parse error; contents withheld", sourceLocation: sourceLocation)
            return nil
        }
    }

    private func serialized(
        _ segments: [Segment], sourceLocation: SourceLocation = #_sourceLocation
    ) -> Data? {
        do { return try FinTSSyntax.serialize(segments) }
        catch {
            Issue.record("Unexpected serialization error; contents withheld", sourceLocation: sourceLocation)
            return nil
        }
    }

    private func roundTrip(
        _ wire: String, count: Int, _ expected: [Segment],
        canonical: String? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let input = bytes(wire, sourceLocation: sourceLocation)
        equal(input.count, count, sourceLocation: sourceLocation)
        guard let first = parsed(input, sourceLocation: sourceLocation) else { return }
        equal(first, expected, sourceLocation: sourceLocation)
        guard let output = serialized(first, sourceLocation: sourceLocation) else { return }
        equal(output, canonical.map { bytes($0) } ?? input, sourceLocation: sourceLocation)
        guard let second = parsed(output, sourceLocation: sourceLocation) else { return }
        equal(second, expected, sourceLocation: sourceLocation)
        equal(serialized(second, sourceLocation: sourceLocation), output, sourceLocation: sourceLocation)
    }

    @discardableResult
    private func error(
        _ expected: FinTSError, sourceLocation: SourceLocation = #_sourceLocation,
        operation: () throws(FinTSError) -> Void
    ) -> FinTSError? {
        do {
            try operation()
            Issue.record("Expected an error", sourceLocation: sourceLocation)
            return nil
        } catch {
            equal(error, expected, sourceLocation: sourceLocation)
            let ascii = String(describing: error).unicodeScalars.allSatisfy { $0.value < 128 }
            #expect(ascii, "Non-ASCII error description", sourceLocation: sourceLocation)
            return error
        }
    }

    @discardableResult
    private func parseError(
        _ wire: String, count: Int, _ violation: SyntaxViolation, offset: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> FinTSError? {
        let input = bytes(wire, sourceLocation: sourceLocation)
        equal(input.count, count, sourceLocation: sourceLocation)
        return error(.syntax(violation, offset: offset), sourceLocation: sourceLocation) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    private func write(
        _ model: [Segment], _ wire: String, count: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let expected = bytes(wire, sourceLocation: sourceLocation)
        equal(expected.count, count, sourceLocation: sourceLocation)
        guard let output = serialized(model, sourceLocation: sourceLocation) else { return }
        equal(output, expected, sourceLocation: sourceLocation)
        equal(parsed(output, sourceLocation: sourceLocation), model, sourceLocation: sourceLocation)
    }

    // H.1.1–H.1.5 pp.139–142; F pp.131–132.
    @Test("T-S1") func tS1() {
        roundTrip("HNHBS:5:1+1'", count: 12, [segment([[.text("1")]], id: "HNHBS", number: 5)])
    }

    @Test("T-S2") func tS2() {
        roundTrip("HKTST:2:1+a:b+++c::d'", count: 21, [segment([
            [.text("a"), .text("b")], [.text("")], [.text("")], [.text("c"), .text(""), .text("d")]
        ])])
    }

    @Test("T-S3") func tS3() {
        roundTrip("HKTST:2:1+a++'", count: 14, [segment([[.text("a")], [.text("")], [.text("")]])])
    }

    @Test("T-S4") func tS4() {
        roundTrip("HKTST:2:1+a:'", count: 13, [segment([[.text("a"), .text("")]])])
    }

    @Test("T-S5") func tS5() {
        roundTrip("HIRMS:4:2:3+0020::Testtext \u{FC}'", count: 29, [segment(
            [[.text("0020"), .text(""), .text("Testtext \u{FC}")]],
            id: "HIRMS", number: 4, version: 2, reference: 3
        )])
    }

    @Test("T-S6") func tS6() {
        roundTrip("HIRMS:4:2:+x'", count: 13,
                  [segment([[.text("x")]], id: "HIRMS", number: 4, version: 2)],
                  canonical: "HIRMS:4:2+x'")
    }

    @Test("T-S7") func tS7() {
        roundTrip("HKTST:2:1+red?+blue?:?'q?'??x?@node'", count: 36,
                  [segment([[.text("red+blue:'q'?x@node")]])])
    }

    @Test("T-S8") func tS8() {
        roundTrip("HKTST:2:1+probe????'", count: 20, [segment([[.text("probe??")]])])
    }

    @Test("T-S9") func tS9() {
        roundTrip("HKTST:2:1+a??+b'", count: 16, [segment([[.text("a?")], [.text("b")]])])
    }

    @Test("T-S10") func tS10() {
        roundTrip("HKTST:2:1+a?+b'", count: 15, [segment([[.text("a+b")]])])
    }

    @Test("T-S11") func tS11() {
        parseError("HKTST:2:1+a?b'", count: 14, .invalidEscape, offset: 11)
    }

    @Test("T-S12") func tS12() {
        parseError("HKTST:2:1+a?", count: 12, .invalidEscape, offset: 11)
    }

    @Test("T-S13") func tS13() {
        parseError("HKTST:2:1+a", count: 11, .unexpectedEnd, offset: 11)
    }

    @Test("T-S14") func tS14() {
        parseError("", count: 0, .unexpectedEnd, offset: 0)
    }

    @Test("T-S15") func tS15() {
        roundTrip("HKTST:2:1+@5@a+:'?+b'", count: 21,
                  [segment([[.binary(Data([0x61, 0x2B, 0x3A, 0x27, 0x3F]))], [.text("b")]])])
    }

    @Test("T-S16") func tS16() {
        roundTrip("HKTST:2:1+2:@3@x'y:5'", count: 21,
                  [segment([[.text("2"), .binary(Data([0x78, 0x27, 0x79])), .text("5")]])])
    }

    @Test("T-S17") func tS17() {
        roundTrip("HKTST:2:1+@0@'", count: 14, [segment([[.binary(Data())]])])
    }

    @Test("T-S18") func tS18() {
        roundTrip("HKTST:2:1+@4@\u{00}\u{80}\u{A0}\u{FF}'", count: 18,
                  [segment([[.binary(Data([0x00, 0x80, 0xA0, 0xFF]))]])])
    }

    @Test("T-S19") func tS19() {
        parseError("HKTST:2:1+@10@abc'", count: 18, .binaryLengthExceedsInput, offset: 10)
    }

    @Test("T-S20") func tS20() {
        parseError("HKTST:2:1+@4@abc'", count: 17, .unexpectedEnd, offset: 17)
    }

    @Test("T-S21") func tS21() {
        roundTrip("HKTST:2:1+@05@abcde'", count: 20, [segment([[.binary(bytes("abcde"))]])],
                  canonical: "HKTST:2:1+@5@abcde'")
    }

    @Test("Leading-zero binary length serializes canonically") func binaryLengthCanonicalization() {
        roundTrip("HKTST:2:1+@05@hello'", count: 20, [segment([[.binary(bytes("hello"))]])],
                  canonical: "HKTST:2:1+@5@hello'")
    }

    @Test("T-S22") func tS22() {
        parseError("HKTST:2:1+@@'", count: 13, .invalidBinaryLength, offset: 10)
        parseError("HKTST:2:1+@5x@abcde'", count: 20, .invalidBinaryLength, offset: 10)
    }

    @Test("T-S23") func tS23() {
        parseError("HKTST:2:1+@5", count: 12, .unexpectedEnd, offset: 12)
    }

    @Test("T-S24") func tS24() {
        parseError("HKTST:2:1+@1000000000@x'", count: 24, .invalidBinaryLength, offset: 10)
        parseError("HKTST:2:1+@0000000000@'", count: 23, .invalidBinaryLength, offset: 10)
        roundTrip("HKTST:2:1+@000000005@hello'", count: 27,
                  [segment([[.binary(bytes("hello"))]])], canonical: "HKTST:2:1+@5@hello'")
        parseError("HKTST:2:1+@000000012@hello'", count: 27, .binaryLengthExceedsInput, offset: 10)
    }

    @Test("T-S25") func tS25() {
        parseError("HKTST:2:1+@999999999@x'", count: 23, .binaryLengthExceedsInput, offset: 10)
    }

    @Test("T-S26") func tS26() {
        parseError("HKTST:2:1+@2@abc'", count: 17, .misplacedBinary, offset: 15)
    }

    @Test("T-S27") func tS27() {
        parseError("HKTST:2:1+ab@2@xy'", count: 18, .misplacedBinary, offset: 12)
    }

    @Test("T-S28") func tS28() {
        roundTrip("HKTST:2:1+?@2?@xy'", count: 18, [segment([[.text("@2@xy")]])])
    }

    @Test("T-S29") func tS29() {
        for byte in [UInt8(0x09), 0x00, 0x7F, 0x80, 0x9F, 0xA0] {
            let text = "a" + String(Unicode.Scalar(byte)) + "b"
            let input = bytes("HKTST:2:1+" + text + "'")
            equal(input.count, 14)
            equal(parsed(input), [segment([[.text(text)]])])
        }
    }

    @Test("T-S30") func tS30() {
        let text = "a\r\nb"
        equal(text.unicodeScalars.count, 4)
        roundTrip("HKTST:2:1+" + text + "'", count: 15, [segment([[.text(text)]])])
    }

    @Test("T-S31") func tS31() {
        let text = "\u{E4}\u{F6}\u{FC}\u{DF}\u{A4}\u{FF}"
        roundTrip("HKTST:2:1+" + text + "'", count: 17, [segment([[.text(text)]])])
    }

    @Test("T-S32") func tS32() {
        roundTrip("HKEND:3:1'", count: 10, [segment(id: "HKEND", number: 3)])
    }

    @Test("T-S33") func tS33() {
        roundTrip("HNHBS:1:1'HKEND:2:1+0'", count: 22,
                  [segment(id: "HNHBS", number: 1), segment([[.text("0")]], id: "HKEND")])
    }

    @Test("T-S34") func tS34() {
        let invalid: [(String, Int)] = [
            ("hnhbs:1:1'", 10), ("HNHBS:01:1'", 11), ("HNHBS:0:1'", 10),
            ("HNHBS:1'", 8), ("HNHBS:1:1:2:3'", 14), ("HNHBS:1000:1'", 13),
            ("HNHBS:1:1:0'", 12), ("HNHBS::1'", 9), ("TOOLONG:1:1'", 12),
            ("1HBS:1:1'", 9), ("HNHBS:1:@1@1'", 13), ("'", 1), ("HK?:ST:1:1'", 11)
        ]
        for (wire, count) in invalid {
            parseError(wire, count: count, .invalidSegmentHeader, offset: 0)
        }
        roundTrip("HNHBS:1:0'", count: 10, [segment(id: "HNHBS", number: 1, version: 0)])
    }

    @Test("T-S35") func tS35() {
        // A p.16 also excludes this prefix; the first segment occupies ten bytes.
        parseError("HNHBS:1:1'1X:2:1'", count: 17, .invalidSegmentHeader, offset: 10)
    }

    @Test("T-S36") func tS36() {
        let input = bytes("XXHNHBS:1:1+1'").dropFirst(2)
        equal(input.startIndex, 2)
        equal(input.count, 12)
        equal(parsed(input), [segment([[.text("1")]], id: "HNHBS", number: 1)])
    }

    @Test("T-S37") func tS37() {
        let input = bytes("XXHKTST:2:1+a?b'").dropFirst(2)
        equal(input.startIndex, 2)
        equal(input.count, 14)
        error(.syntax(.invalidEscape, offset: 11)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    @Test("T-S38") func tS38() {
        roundTrip("HKEND:1:1+'", count: 11, [segment([[.text("")]], id: "HKEND", number: 1)])
    }

    @Test("T-S39") func tS39() {
        parseError("HKTST:2:1+a'\r\n", count: 14, .unexpectedEnd, offset: 14)
    }

    @Test("T-W1") func tW1() {
        write([segment([[.text("a+b:c'd?e@f")]])], "HKTST:2:1+a?+b?:c?'d??e?@f'", count: 27)
    }

    @Test("T-W2") func tW2() {
        write([segment([[.binary(Data([0x27, 0x2B, 0x3F]))]])], "HKTST:2:1+@3@'+?'", count: 17)
    }

    @Test("T-W3") func tW3() {
        // B.3.3 p.20: independently counted as 10 + 4 + 1 = 15 bytes.
        write([segment([[.text("a\r\nb")]])], "HKTST:2:1+a\r\nb'", count: 15)
    }

    @Test("T-W4") func tW4() {
        write([segment([[.text("\u{E4}")]])], "HKTST:2:1+\u{E4}'", count: 12)
    }

    @Test("T-W5") func tW5() {
        for text in ["\u{20AC}", "\u{A0}", "\t", "a\u{308}", "\u{1F600}", "\u{0}", "\u{85}"] {
            let model = [segment([[.text(text)]])]
            error(.unrepresentable(position())) {
                () throws(FinTSError) in _ = try FinTSSyntax.serialize(model)
            }
        }
    }

    @Test("T-W6") func tW6() {
        let model = [segment([[.text("x")], [.text("ok"), .text("\u{20AC}")]])]
        error(.unrepresentable(position(3, 2))) {
            () throws(FinTSError) in _ = try FinTSSyntax.serialize(model)
        }
    }

    @Test("T-W7") func tW7() {
        let pair = [segment(), segment(id: "hkTST", number: 1)]
        error(.invalidSegment(index: 1)) {
            () throws(FinTSError) in _ = try FinTSSyntax.serialize(pair)
        }
        let invalid = [segment(id: ""), segment(number: 0), segment(version: 1_000),
                       segment(reference: 0), segment([[]])]
        for item in invalid {
            error(.invalidSegment(index: 0)) {
                () throws(FinTSError) in _ = try FinTSSyntax.serialize([item])
            }
        }
    }

    @Test("T-W8") func tW8() {
        write([segment([[.text("0020"), .text(""), .text("x")]],
                       id: "HIRMS", number: 4, version: 2, reference: 3)],
              "HIRMS:4:2:3+0020::x'", count: 20)
    }

    @Test("T-W9") func tW9() {
        equal(serialized([]), Data())
    }

    // The following thresholds are project limits, not limits from H.1.
    @Test("T-L1") func tL1() {
        equal(FinTSLimit.messageBytes.value, 16_777_216)
        let input = Data(repeating: 0x41, count: 16_777_217)
        error(.limitExceeded(.messageBytes)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    @Test("T-L2") func tL2() {
        let input = Data(repeating: 0x41, count: 16_777_216)
        error(.syntax(.unexpectedEnd, offset: 16_777_216)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    @Test("T-L3") func tL3() {
        equal(FinTSLimit.segments.value, 999)
        let input = bytes(String(repeating: "HKEND:1:1'", count: 999))
        equal(input.count, 9_990)
        guard let result = parsed(input) else { return }
        equal(result, Array(repeating: segment(id: "HKEND", number: 1), count: 999))
        equal(serialized(result), input)
    }

    @Test("T-L4") func tL4() {
        let input = bytes(String(repeating: "HKEND:1:1'", count: 1_000))
        equal(input.count, 10_000)
        error(.limitExceeded(.segments)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    @Test("T-L5") func tL5() {
        equal(FinTSLimit.fields.value, 250_000)
        let input = bytes("HKTST:1:1+" + String(repeating: ":", count: 249_996) + "'")
        equal(input.count, 250_007)
        guard let result = parsed(input) else { return }
        equal(result, [segment([Array(repeating: .text(""), count: 249_997)], number: 1)])
        equal(serialized(result), input)
    }

    @Test("T-L6") func tL6() {
        let input = bytes("HKTST:1:1+" + String(repeating: ":", count: 249_997) + "'")
        equal(input.count, 250_008)
        error(.limitExceeded(.fields)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    @Test("T-L7") func tL7() {
        let payload = Data(repeating: 0x78, count: 16_777_000)
        var input = bytes("HKTST:1:1+@16777000@")
        equal(input.count, 20)
        input.append(payload)
        input.append(0x27)
        equal(input.count, 16_777_021)
        let clock = ContinuousClock()
        let start = clock.now
        guard let result = parsed(input) else { return }
        let elapsed = start.duration(to: clock.now)
        #expect(elapsed < .seconds(10), "Project parse-time budget exceeded")
        equal(result, [segment([[.binary(payload)]], number: 1)])
        equal(serialized(result), input)
    }

    private func redacted<T>(
        _ value: T, excluding sentinels: [String], childless: Bool = false,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var dumped = ""
        dump(value, to: &dumped)
        let forms = ["\(value)", String(describing: value), String(reflecting: value), dumped]
        for form in forms {
            for sentinel in sentinels {
                let hidden = !form.contains(sentinel)
                #expect(hidden, "Redaction failure; contents withheld", sourceLocation: sourceLocation)
            }
        }
        if childless {
            equal(Mirror(reflecting: value).children.count, 0, sourceLocation: sourceLocation)
        }
    }

    @Test("T-R1") func tR1() {
        let input = bytes("HNSHA:5:2+1000000++testpin'")
        equal(input.count, 27)
        guard let result = parsed(input) else { return }
        equal(result.count, 1)
        guard let item = result.first else { return }
        let expected = segment([[.text("1000000")], [.text("")], [.text("testpin")]],
                               id: "HNSHA", number: 5, version: 2)
        equal(item, expected)
        redacted(item, excluding: ["testpin", "1000000"], childless: true)
        guard let field = item.field(4) else {
            Issue.record("Missing field in redaction fixture")
            return
        }
        equal(field, .text("testpin"))
        redacted(field, excluding: ["testpin"], childless: true)
    }

    @Test("T-R2") func tR2() {
        let errors = [
            parseError("HKTST:2:1+a?b'", count: 14, .invalidEscape, offset: 11),
            parseError("HKTST:2:1+@10@abc'", count: 18, .binaryLengthExceedsInput, offset: 10),
            parseError("HKTST:2:1+@2@abc'", count: 17, .misplacedBinary, offset: 15),
            error(.unrepresentable(position())) { () throws(FinTSError) in
                let input = bytes("HKTST:2:1+a\u{80}b'")
                equal(input.count, 14)
                let model = try FinTSSyntax.parse(input)
                equal(model, [segment([[.text("a\u{80}b")]])])
                _ = try FinTSSyntax.serialize(model)
            },
            error(.unrepresentable(position())) { () throws(FinTSError) in
                _ = try FinTSSyntax.serialize([segment([[.text("\u{20AC}")]])])
            }
        ]
        for item in errors {
            guard let item else { continue }
            redacted(item, excluding: ["a?b", "abc", "\u{20AC}", "\u{80}"])
        }
    }

    // I.3 p.188; B.1 p.17; H.1.3 p.140.
    @Test("T-X1: complete Latin-1 repertoire") func tX1() {
        let syntax: Set<UInt8> = [0x2B, 0x3A, 0x27, 0x3F, 0x40]
        let repertoire = [UInt8(0x0A), 0x0D] + Array(UInt8(0x20)...UInt8(0x7E))
            + Array(UInt8(0xA1)...UInt8(0xFF))
        var input = bytes("HKTST:2:1+")
        var text = ""
        for byte in repertoire {
            if syntax.contains(byte) { input.append(0x3F) }
            input.append(byte)
            text.unicodeScalars.append(Unicode.Scalar(byte))
        }
        input.append(0x27)
        equal(repertoire.count, 192)
        equal(input.count, 208)
        equal(parsed(input), [segment([[.text(text)]])])
        equal(serialized([segment([[.text(text)]])]), input)
    }

    @Test("T-X2: every excluded Latin-1 byte") func tX2() {
        let excluded = Array(UInt8(0)...UInt8(9)) + [UInt8(11), 12]
            + Array(UInt8(14)...UInt8(31)) + Array(UInt8(127)...UInt8(160))
        equal(excluded.count, 64)
        for byte in excluded {
            var input = bytes("HKTST:2:1+x")
            input.append(byte)
            input.append(0x27)
            let value = "x" + String(Unicode.Scalar(byte))
            equal(parsed(input), [segment([[.text(value)]])])
            error(.unrepresentable(position())) {
                () throws(FinTSError) in _ = try FinTSSyntax.serialize([segment([[.text(value)]])])
            }
        }
    }

    @Test("T-X3: Latin-1 decoding does not guess UTF-8") func tX3() {
        var input = bytes("HKTST:2:1+")
        input.append(contentsOf: [0xC3, 0xA4, 0x27])
        let model = [segment([[.text("\u{C3}\u{A4}")]])]
        equal(parsed(input), model)
        equal(serialized(model), input)
        let received = bytes("HKTST:2:1+\u{E2}\u{82}\u{AC}'")
        equal(received.count, 14)
        equal(parsed(received), [segment([[.text("\u{E2}\u{82}\u{AC}")]])])
    }

    // H.1.3–H.1.4 pp.140–141.
    @Test("T-X4: all binary octets and a nonzero Data index") func tX4() {
        let payload = Data(UInt8.min...UInt8.max)
        var input = bytes("HKTST:2:1+@256@")
        equal(input.count, 15)
        input.append(payload)
        input.append(contentsOf: bytes(":tail+done'"))
        equal(input.count, 282)
        let model = [segment([[.binary(payload), .text("tail")], [.text("done")]])]
        equal(parsed(input), model)
        equal(serialized(model), input)
        var padded = Data([0xFF, 0x00, 0x80])
        padded.append(input)
        padded.append(0xFF)
        let slice = padded.dropFirst(3).dropLast()
        equal(slice.startIndex, 3)
        equal(parsed(slice), model)
        let slicedPayload = Data([0x00] + Array(payload) + [0x00]).dropFirst().dropLast()
        equal(serialized([segment([[.binary(slicedPayload), .text("tail")], [.text("done")]])]), input)
    }

    @Test("T-X5: binary component boundaries") func tX5() {
        roundTrip("HKTST:2:1+@0@:@1@@+@1@?'", count: 24,
                  [segment([[.binary(Data()), .binary(Data([0x40]))], [.binary(Data([0x3F]))]])])
        for suffix in ["x", "?+", "@0@", "\u{80}"] {
            let input = bytes("HKTST:2:1+@0@" + suffix + "'")
            error(.syntax(.misplacedBinary, offset: 13)) {
                () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
            }
        }
    }

    @Test("T-X6: binary EOF boundaries") func tX6() {
        parseError("HKTST:2:1+@", count: 11, .unexpectedEnd, offset: 11)
        parseError("HKTST:2:1+@0@", count: 13, .unexpectedEnd, offset: 13)
        parseError("HKTST:2:1+@1@", count: 13, .binaryLengthExceedsInput, offset: 10)
        parseError("HKTST:2:1+@1@x", count: 14, .unexpectedEnd, offset: 14)
        parseError("HKTST:2:1+@2@x", count: 14, .binaryLengthExceedsInput, offset: 10)
    }

    @Test("T-X7: binary length token errors") func tX7() {
        roundTrip("HKTST:2:1+@00@'", count: 15, [segment([[.binary(Data())]])],
                  canonical: "HKTST:2:1+@0@'")
        for token in ["-1", "+1", " 1", "1 ", "1.0", "1,0", "1?@", "\u{B2}"] {
            let input = bytes("HKTST:2:1+@" + token + "@x'")
            error(.syntax(.invalidBinaryLength, offset: 10)) {
                () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
            }
        }
    }

    @Test("T-X8: adjacent escapes and structural separators") func tX8() {
        roundTrip("HKTST:2:1+???+???:???'???@+end'", count: 31,
                  [segment([[.text("?+?:?'?@")], [.text("end")]])])
        for tail in ["a", "\r", "\n", "\u{80}", "\u{FC}"] {
            parseError("HKTST:2:1+?" + tail + "'", count: 13, .invalidEscape, offset: 10)
        }
        parseError("HKTST:2:1+?'", count: 12, .unexpectedEnd, offset: 12)
    }

    // H.1.5 pp.141–142; B.3.1 p.19.
    @Test("T-X9: omitted, zero and empty binary stay distinct") func tX9() {
        roundTrip("HKTST:2:1++0+@0@+::+'", count: 21, [segment([
            [.text("")], [.text("0")], [.binary(Data())], [.text(""), .text(""), .text("")], [.text("")]
        ])])
    }

    @Test("T-X10: repeated optional slots") func tX10() {
        roundTrip("HKTST:2:1+r+s++++t+u'", count: 21, [segment([
            [.text("r")], [.text("s")], [.text("")], [.text("")], [.text("")], [.text("t")], [.text("u")]
        ])])
    }

    @Test("T-X11: public field indexing and integer extremes") func tX11() {
        let item = segment([[.text("a"), .text("")], [.binary(Data())], [.text("0")]])
        equal(item.field(2), .text("a"))
        equal(item.field(2, 2), .text(""))
        equal(item.field(3), .binary(Data()))
        equal(item.field(4), .text("0"))
        for element in [Int.min, -1, 0, 1, 5, Int.max] { equal(item.field(element), nil) }
        for component in [Int.min, -1, 0, 3, Int.max] { equal(item.field(2, component), nil) }
        equal(segment().field(2), nil)
        equal(segment([[]]).field(2), nil)
    }

    @Test("T-X12: error offsets after Latin-1 and binary") func tX12() {
        parseError("HKTST:2:1+\u{FC}?x'", count: 14, .invalidEscape, offset: 11)
        parseError("HKEND:1:1'HKTST:2:1+@3@\u{80}'@+x?z'",
                   count: 31, .invalidEscape, offset: 28)
        let input = bytes("XXHKEND:1:1'HKTST:2:1+@3@\u{80}'@+x?z'").dropFirst(2)
        error(.syntax(.invalidEscape, offset: 28)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    @Test("T-X13: error precedence") func tX13() {
        parseError("HKTST:2:1+x?z\u{00}'", count: 15, .invalidEscape, offset: 11)
        parseError("HKTST:2:1+x\u{00}?z'", count: 15, .invalidEscape, offset: 12)
        parseError("HKTST:0:1+x?z'", count: 14, .invalidSegmentHeader, offset: 0)
        parseError("HKTST:2:1+x?z'bad:0:0'", count: 22, .invalidEscape, offset: 11)
        var oversized = Data(repeating: 0x00, count: 16_777_217)
        oversized[0] = 0x3F
        error(.limitExceeded(.messageBytes)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(oversized)
        }
    }

    @Test("T-X14: valid input at the byte cap") func tX14() {
        let payload = Data(repeating: 0x00, count: 16_777_195)
        var input = bytes("HKTST:2:1+@16777195@")
        input.append(payload)
        input.append(0x27)
        equal(input.count, 16_777_216)
        guard let result = parsed(input) else { return }
        equal(result, [segment([[.binary(payload)]])])
        equal(serialized(result), input)
        input.append(0x27)
        error(.limitExceeded(.messageBytes)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    @Test("T-X15: fields accumulate across segments and header references") func tX15() {
        let prefix = "HKTST:1:1:2+x'HKTST:2:1+"
        let input = bytes(prefix + String(repeating: ":", count: 249_991) + "'")
        guard let result = parsed(input) else { return }
        equal(result, [segment([[.text("x")]], number: 1, reference: 2),
                       segment([Array(repeating: .text(""), count: 249_992)])])
        let oversized = bytes(prefix + String(repeating: ":", count: 249_992) + "'")
        error(.limitExceeded(.fields)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(oversized)
        }
        equal(parsed(bytes("HKEND:1:1'")), [segment(id: "HKEND", number: 1)])
    }

    @Test("T-X16: limits precede errors in the excess structure") func tX16() {
        let tooManySegments = bytes(String(repeating: "HKEND:1:1'", count: 999) + "\u{00}")
        error(.limitExceeded(.segments)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(tooManySegments)
        }
        let tooManyFields = bytes("HKTST:1:1+" + String(repeating: ":", count: 249_997) + "\u{00}'")
        error(.limitExceeded(.fields)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(tooManyFields)
        }
    }

    // F pp.131–132; B.4.1 p.21. Integer extremes must not trap.
    @Test("T-X17: header numeric boundaries") func tX17() {
        roundTrip("HKTST:999:999:999'", count: 18,
                  [segment(number: 999, version: 999, reference: 999)])
        let invalid = [segment(number: -1), segment(number: 1_000), segment(number: Int.min),
                       segment(number: Int.max), segment(version: -1), segment(version: Int.min),
                       segment(version: Int.max), segment(reference: -1), segment(reference: 1_000),
                       segment(reference: Int.min), segment(reference: Int.max)]
        for item in invalid {
            error(.invalidSegment(index: 0)) {
                () throws(FinTSError) in _ = try FinTSSyntax.serialize([item])
            }
        }
        for header in ["HKTST:1:01", "HKTST:1:1000", "HKTST:1:1:01", "HKTST:1:1:1000",
                       "HKTST:-1:1", "HKTST:1:-1", "HKTST:1:1:-1",
                       "HKTST:1:1:2:"] {
            let input = bytes(header + "'")
            error(.syntax(.invalidSegmentHeader, offset: 0)) {
                () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
            }
        }
    }

    // A p.16 and F p.131. The design's general ASCII regex is insufficient.
    @Test("T-X18: segment namespaces") func tX18() {
        for prefix in ["H", "B", "D", "G", "V", "X"] {
            let id = prefix + "QTST"
            roundTrip(id + ":2:1'", count: 10, [segment(id: id)])
        }
        for id in ["AQTST", "IQTST", "ZQTST"] {
            parseError(id + ":2:1'", count: 10, .invalidSegmentHeader, offset: 0)
            error(.invalidSegment(index: 0)) {
                () throws(FinTSError) in _ = try FinTSSyntax.serialize([segment(id: id)])
            }
        }
    }

    @Test("T-X19: header ID character set") func tX19() {
        // F p.131; B.3.3 p.20; H.1.3 p.140.
        parseError("HK?+A:2:1'", count: 10, .invalidSegmentHeader, offset: 0)
        parseError("HK??A:2:1'", count: 10, .invalidSegmentHeader, offset: 0)
        parseError("HK?@A:2:1'", count: 10, .invalidSegmentHeader, offset: 0)
        parseError("HK?'A:2:1'", count: 10, .invalidSegmentHeader, offset: 0)
        parseError("H?:?+?'???@:2:1'", count: 16, .invalidSegmentHeader, offset: 0)
        parseError("HK\u{C4}ST:2:1'", count: 10, .invalidSegmentHeader, offset: 0)
        for id in ["HK+A", "HK?A", "HK@A", "HK'A", "H:+'?@", "HK\u{C4}ST"] {
            error(.invalidSegment(index: 0)) {
                () throws(FinTSError) in _ = try FinTSSyntax.serialize([segment(id: id)])
            }
        }
        parseError("H?:?+?'???@X:2:1'", count: 17, .invalidSegmentHeader, offset: 0)
        parseError("HK\rST:2:1'", count: 10, .invalidSegmentHeader, offset: 0)
    }

    @Test("T-X20: version zero at the lexical boundary") func tX20() {
        roundTrip("HKTST:2:0'", count: 10, [segment(version: 0)])
    }

    @Test("T-X21: schema-dependent whitespace preservation") func tX21() {
        // C.3.2.5 p.60; F p.119. B.4.1 p.21 is not sufficient to justify
        // unconditional lexical trimming; sender validation needs field metadata.
        roundTrip("HIKIM:2:2+Testsubject+  Testtext\r\n  '", count: 37,
                  [segment([[.text("Testsubject")], [.text("  Testtext\r\n  ")]],
                           id: "HIKIM", version: 2)])
        roundTrip("HKTST:2:1+@3@ x '", count: 17, [segment([[.binary(bytes(" x "))]])])
    }

    @Test("T-X22: binary and container redaction") func tX22() {
        let text = Field.text("testuser-testpin")
        let binary = Field.binary(bytes("testuser-testpin"))
        let item = segment([[text, binary]])
        for field in [text, binary] {
            redacted(field, excluding: ["testuser", "testpin", "74657374"], childless: true)
        }
        redacted(item, excluding: ["testuser", "testpin"], childless: true)
        redacted([item], excluding: ["testuser", "testpin"])
        redacted([[text, binary]], excluding: ["testuser", "testpin"])
    }

    @Test("T-X23: invalid IDs are redacted before validation") func tX23() {
        // Review change 8.
        for id in ["testpin", "testuser\n", "HK\u{20AC}ST", "HKTST+testpin"] {
            let item = segment([[.text("testpin")]], id: id)
            redacted(item, excluding: [id, "testpin", "testuser"], childless: true)
            let sanitized = String(describing: item).contains("<invalid>")
            #expect(sanitized)
            if let failure = error(.invalidSegment(index: 0), operation: {
                () throws(FinTSError) in _ = try FinTSSyntax.serialize([item])
            }) {
                redacted(failure, excluding: [id, "testpin", "testuser"])
            }
        }
    }

    @Test("T-X24: errors do not retain binary claims or contents") func tX24() {
        if let failure = parseError("HKTST:2:1+@999999999@testpin'", count: 29,
                                    .binaryLengthExceedsInput, offset: 10) {
            redacted(failure, excluding: ["999999999", "testpin"])
        }
        if let failure = parseError("testpin:1:1'", count: 12, .invalidSegmentHeader, offset: 0) {
            redacted(failure, excluding: ["testpin"])
        }
    }

    @Test("T-X25: model defaults and empty component arrays") func tX25() {
        let item = Segment(id: "HKTST", number: 0, version: 1, elements: [])
        equal(item.reference, nil)
        error(.invalidSegment(index: 0)) {
            () throws(FinTSError) in _ = try FinTSSyntax.serialize([item])
        }
        let invalid = [segment(), segment([[.text("ok")], []])]
        error(.invalidSegment(index: 1)) {
            () throws(FinTSError) in _ = try FinTSSyntax.serialize(invalid)
        }
    }

    @Test("T-X26: error position includes the actual segment") func tX26() {
        let item = segment([[.text("x")], [.text("ok"), .text("\u{20AC}")]], number: 37)
        let expected = FieldPosition(segmentID: "HKTST", segmentNumber: 37, element: 3, component: 2)
        error(.unrepresentable(expected)) {
            () throws(FinTSError) in _ = try FinTSSyntax.serialize([segment(number: 1), item])
        }
    }

    // F pp.131–132; B.3.3 p.20; B.4.1 p.21.
    @Test("T-X28: header faults isolated from body faults") func tX28() {
        for header in ["@5@HKTST:1:1", "HKTST:@1@1:1", "HKTST:1:@1@1",
                       "HKTST:1:1:@1@1", "HTOOLNG:1:1", ":1:1", "HKTST:1:",
                       "HKTST:99999999999999999999:1", "HKTST:1:99999999999999999999",
                       "HKTST:1:1:99999999999999999999", "HKTST:1:\u{B2}"] {
            let input = bytes(header + "'")
            error(.syntax(.invalidSegmentHeader, offset: 0)) {
                () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
            }
        }
        roundTrip("HKTSTX:2:1'", count: 11, [segment(id: "HKTSTX")])
        roundTrip("HKTST:2:1:'", count: 11, [segment()], canonical: "HKTST:2:1'")
        let input = bytes("XXHKEND:1:1'HKTST:0:1'").dropFirst(2)
        error(.syntax(.invalidSegmentHeader, offset: 10)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(input)
        }
    }

    @Test("T-X29: empty reference counts toward the field limit") func tX29() {
        let prefix = "HKTST:1:1:+"
        let input = bytes(prefix + String(repeating: ":", count: 249_995) + "'")
        guard let result = parsed(input) else { return }
        equal(result, [segment([Array(repeating: .text(""), count: 249_996)], number: 1)])
        equal(serialized(result), bytes("HKTST:1:1+" + String(repeating: ":", count: 249_995) + "'"))
        let oversized = bytes(prefix + String(repeating: ":", count: 249_996) + "'")
        error(.limitExceeded(.fields)) {
            () throws(FinTSError) in _ = try FinTSSyntax.parse(oversized)
        }
    }
}
