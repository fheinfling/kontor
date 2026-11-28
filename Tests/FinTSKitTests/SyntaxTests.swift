// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
import FinTSKit

/// Synthetic vectors for Formals H.1, pp.139–142; I.3, p.188; F, pp.131–132.
struct SyntaxTests {
    private func equal<T: Equatable>(
        _ actual: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let matches = actual == expected
        #expect(matches, "Value mismatch; contents withheld", sourceLocation: sourceLocation)
    }
    private func bytes(_ text: String) -> Data {
        Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
    }
    private func model(_ elements: [[Field]]) -> Segment {
        Segment(id: "HKTST", number: 2, version: 1, elements: elements)
    }
    private func roundTrip(_ input: Data, _ expected: [Segment],
                           sourceLocation: SourceLocation = #_sourceLocation) throws {
        let parsed = try FinTSSyntax.parse(input)
        equal(parsed, expected, sourceLocation: sourceLocation)
        let encoded = try FinTSSyntax.serialize(parsed)
        equal(encoded, input, sourceLocation: sourceLocation)
        let reparsed = try FinTSSyntax.parse(encoded)
        equal(reparsed, parsed, sourceLocation: sourceLocation)
        equal(try FinTSSyntax.serialize(reparsed), encoded, sourceLocation: sourceLocation)
    }
    private func checkErrorPrivacy(_ error: FinTSError, sourceLocation: SourceLocation) {
        var dumped = ""
        dump(error, to: &dumped)
        let descriptions = [String(describing: error), String(reflecting: error)]
        let ascii = descriptions.allSatisfy { $0.unicodeScalars.allSatisfy { $0.value < 128 } }
        let safe = (descriptions + [dumped]).allSatisfy { text in
            ["a?b", "abc", "€", "testpin", "testuser"].allSatisfy { !text.contains($0) }
        }
        #expect(ascii, sourceLocation: sourceLocation)
        #expect(safe, sourceLocation: sourceLocation)
    }
    private func parseError(_ input: Data, _ expected: FinTSError,
                            sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try FinTSSyntax.parse(input)
            Issue.record("Expected syntax rejection", sourceLocation: sourceLocation)
        } catch {
            #expect(error == expected, sourceLocation: sourceLocation)
            checkErrorPrivacy(error, sourceLocation: sourceLocation)
        }
    }
    private func writeError(_ segments: [Segment], _ expected: FinTSError,
                            sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try FinTSSyntax.serialize(segments)
            Issue.record("Expected serialization rejection", sourceLocation: sourceLocation)
        } catch {
            #expect(error == expected, sourceLocation: sourceLocation)
            checkErrorPrivacy(error, sourceLocation: sourceLocation)
        }
    }

    @Test("T-S7") func allEscapes() throws {
        let input = bytes("HKTST:2:1+alpha?+beta?:?'z?'?? ?@node'")
        #expect(input.count == 38)
        try roundTrip(input, [model([[.text("alpha+beta:'z'? @node")]])])
    }
    @Test("T-S34") func invalidHeaders() throws {
        for input in ["hnhbs:1:1'", "HNHBS:01:1'", "HNHBS:0:1'", "HNHBS:1'", "HNHBS:1:1:2:3'",
                      "HNHBS:1000:1'", "HNHBS:1:1:0'", "HNHBS::1'", "TOOLONG:1:1'",
                      "1HBS:1:1'", "HNHBS:1:@1@1'", "'", "HK?:ST:1:1'"] {
            parseError(bytes(input), .syntax(.invalidSegmentHeader, offset: 0))
        }
        try roundTrip(bytes("HNHBS:1:0'"), [Segment(id: "HNHBS", number: 1, version: 0, elements: [])])
    }

    @Test("T-W1") func writerVectors() throws {
        let segment = model([[.text("a+b:c'd?e@f")]])
        let expected = bytes("HKTST:2:1+a?+b?:c?'d??e?@f'")
        #expect(expected.count == 27)
        equal(try FinTSSyntax.serialize([segment]), expected)
        try roundTrip(expected, [segment])
    }

    @Test("T-R1") func modelRedaction() throws {
        let segment = try #require(FinTSSyntax.parse(bytes("HNSHA:5:2+1000000++testpin'")).first)
        let field = try #require(segment.field(4))
        checkRedacted(segment)
        checkRedacted(field)
        checkRedacted(Field.binary(bytes("testpin")))
        checkRedacted(Segment(id: "testpin\n", number: 1, version: 1, elements: [[.text("testuser")]]))
    }
    private func checkRedacted<T>(_ value: T, sourceLocation: SourceLocation = #_sourceLocation) {
        var dumped = ""
        dump(value, to: &dumped)
        let safe = [String(describing: value), String(reflecting: value), dumped].allSatisfy {
            !$0.contains("testpin") && !$0.contains("testuser")
        }
        #expect(safe, sourceLocation: sourceLocation)
        #expect(Mirror(reflecting: value).children.isEmpty, sourceLocation: sourceLocation)
    }
    @Test("T-R2") func errorRedaction() {
        let unsafePosition = FieldPosition(segmentID: "testpin\n", segmentNumber: 2, element: 2, component: 1)
        checkRedacted(unsafePosition)
        checkRedacted(FinTSError.unrepresentable(unsafePosition))
    }

    @Test func firstViolationAndLimitPrecedence() {
        parseError(bytes("bad:1:1+?x'"), .syntax(.invalidSegmentHeader, offset: 0))
        parseError(bytes("bad?x:1:1'"), .syntax(.invalidEscape, offset: 3))
        parseError(bytes(String(repeating: "HKEND:1:1'", count: 999)) + bytes("?x"), .limitExceeded(.segments))
        parseError(bytes("HKTST:1:1+") + Data(repeating: 58, count: 249_997) + bytes("?x'"), .limitExceeded(.fields))
    }
    @Test func writerLimits() {
        writeError(Array(repeating: model([]), count: 1000), .limitExceeded(.segments))
        writeError([model([Array(repeating: .text(""), count: 249_998)])], .limitExceeded(.fields))
        writeError([model([[.binary(Data(repeating: 120, count: 16_777_216))]])], .limitExceeded(.messageBytes))
    }
    @Test func everyAllowedTextByteAndEveryBinaryByte() throws {
        let allowed = [UInt8(10), 13] + Array(UInt8(32)...126) + Array(UInt8(161)...255)
        let text = String(String.UnicodeScalarView(allowed.map { Unicode.Scalar($0) }))
        let segment = model([[.text(text)], [.binary(Data(UInt8.min...UInt8.max))]])
        let serialized = try FinTSSyntax.serialize([segment])
        try roundTrip(serialized, [segment])
    }
}
