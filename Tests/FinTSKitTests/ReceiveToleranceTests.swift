// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Synthetic receive-policy cases; Formals B.4, pp.21–22; F, pp.129–132; H.1, pp.139–142.
struct ReceiveToleranceTests {
    private enum FixtureError: Error { case missingSegment }

    private func equal<T: Equatable>(_ actual: T, _ expected: T,
                                     sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, "Value mismatch; contents withheld", sourceLocation: sourceLocation)
    }
    private func check(_ body: () throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) {
        do { try body() }
        catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }
    private func fails<T>(_ expected: FinTSError, sourceLocation: SourceLocation = #_sourceLocation,
                          _ body: () throws -> T) {
        do {
            _ = try body()
            Issue.record("Expected rejection", sourceLocation: sourceLocation)
        } catch let error as FinTSError {
            equal(error, expected, sourceLocation: sourceLocation)
        } catch { Issue.record("Wrong error type; contents withheld", sourceLocation: sourceLocation) }
    }
    private func segment(_ wire: Data) throws -> Segment {
        guard let result = try FinTSSyntax.parse(wire).first else { throw FixtureError.missingSegment }
        return result
    }
    private func escaped(_ bytes: [UInt8]) -> Data {
        var wire = Data()
        for byte in bytes {
            if [43, 58, 39, 63, 64].contains(byte) { wire.append(63) }
            wire.append(byte)
        }
        return wire
    }
    private var excluded: [UInt8] {
        Array(0...9) + [11, 12] + Array(14...31) + Array(127...160)
    }

    @Test func everyTextByteMapsToItsLatin1Scalar() { check {
        let octets = Array(UInt8.min...UInt8.max)
        let wire = Data("HKTST:2:1+".utf8) + escaped(octets) + Data("'".utf8)
        for input in [wire, (Data([0]) + wire).dropFirst()] {
            let parsed = try segment(input)
            let text = try parsed.txt(2)
            equal(text?.unicodeScalars.map(\.value), octets.map(UInt32.init))
            equal(text?.unicodeScalars.count, 256)
            fails(.unrepresentable(parsed.position(2))) { try FinTSSyntax.serialize([parsed]) }
        }
    } }

    @Test func feedbackKeepsNulDelAndC1WithoutTruncation() { check {
        let octets: [UInt8] = [0x00, 0x7F, 0x80, 0x9F]
        let wire = Data("HIRMG:2:2+9800::Synthetic stop+9078::x".utf8)
            + Data(octets) + Data("y+3079::Synthetic note'".utf8)
        let parsed = try segment(wire)
        let message = FinTSMessage(dialogID: "unbekannt", messageNumber: 1, segments: [parsed])
        let items = try message.feedback()
        equal(items.map(\.code), ["9800", "9078", "3079"])
        equal(items.map(\.kind), [.error, .error, .warning])
        equal(items[1].text.unicodeScalars.map(\.value), [120, 0, 127, 128, 159, 121])
        equal(items[1].text.unicodeScalars.count, 6)
        fails(.unrepresentable(parsed.position(3, 3))) { try message.serialized() }
    } }

    @Test func feedbackParametersRequireStrictReadingBeforeUse() { check {
        for byte in excluded {
            let wire = Data("HIRMG:2:2+3920::Synthetic methods:9".utf8) + Data([byte])
                + Data("4+3040::Synthetic continuation:p".utf8) + Data([byte]) + Data("q'".utf8)
            let parsed = try segment(wire)
            let items = try FinTSMessage(dialogID: "0", messageNumber: 1, segments: [parsed]).feedback()
            equal(items.map(\.code), ["3920", "3040"])
            equal(items[0].parameters[0].unicodeScalars.map(\.value), [57, UInt32(byte), 52])
            equal(items[1].parameters[0].unicodeScalars.map(\.value), [112, UInt32(byte), 113])
            fails(.invalidValue(parsed.position(2, 4), .dig)) { try parsed.dig(2, 4) }
            fails(.invalidValue(parsed.position(3, 4), .an)) { try parsed.an(3, 4) }
        }
    } }

    @Test func interpretedReadersFailClosed() { check {
        // id and code use the an reader: there are no separate APIs for these derived formats.
        let readers: [(String, String, FinTSFormat, (Segment) throws -> Bool)] = [
            ("an", "Testbank", .an, { try $0.an(2) != nil }),
            ("id", "testuser", .an, { try $0.an(2) != nil }),
            ("code", "4", .an, { try $0.an(2) != nil }),
            ("num", "12", .num, { try $0.num(2) != nil }),
            ("dig", "0012", .dig, { try $0.dig(2) != nil }),
            ("dat", "20261129", .dat, { try $0.date(2) != nil }),
            ("tim", "123456", .tim, { try $0.time(2) != nil }),
            ("jn", "J", .jn, { try $0.jn(2) != nil }),
            ("cur", "EUR", .cur, { try $0.cur(2) != nil }),
            ("wrt", "12,3", .wrt, { try $0.wrt(2) != nil })
        ]
        equal(readers.map { $0.0 }, ["an", "id", "code", "num", "dig", "dat", "tim", "jn", "cur", "wrt"])
        for (_, valid, format, read) in readers {
            let prefix = Data("HKTST:2:1+".utf8) + Data(valid.utf8)
            equal(try read(segment(prefix + Data("'".utf8))), true)
            for byte in excluded + [10, 13] {
                let parsed = try segment(prefix + Data([byte, 39]))
                fails(.invalidValue(parsed.position(2), format)) { try read(parsed) }
            }
        }
    } }

    @Test func sharedReaderIsStrictWithoutOptIn() { check {
        for byte in excluded {
            let parsed = try segment(Data("HKTST:2:1+x".utf8) + Data([byte, 39]))
            fails(.invalidValue(parsed.position(2), .an)) {
                try parsed.read(2, 1, .an) { $0 }
            }
        }
    } }

    @Test func segmentHeaderAndFeedbackIdentifiersStayStrict() { check {
        for byte in excluded {
            for index in 0..<4 {
                var parts = [Data("HKTST".utf8), Data("2".utf8), Data("1".utf8), Data("1".utf8)]
                parts[index].append(byte)
                var wire = Data()
                for (index, part) in parts.enumerated() {
                    if index > 0 { wire.append(58) }
                    wire.append(part)
                }
                wire.append(39)
                fails(.syntax(.invalidSegmentHeader, offset: 0)) { try FinTSSyntax.parse(wire) }
            }
            for (prefix, suffix, component, format) in [
                ("HIRMG:2:2+90", "8::Synthetic text'", 1, FinTSFormat.dig),
                ("HIRMG:2:2+9078:2", ":Synthetic text'", 2, FinTSFormat.an)
            ] {
                let parsed = try segment(Data(prefix.utf8) + Data([byte]) + Data(suffix.utf8))
                fails(.invalidValue(parsed.position(2, component), format)) {
                    try FinTSMessage(dialogID: "0", messageNumber: 1, segments: [parsed]).feedback()
                }
            }
        }
    } }

    @Test func syntaxAndEscapesKeepTheirMeaningBesideControls() { check {
        for byte in excluded {
            fails(.syntax(.invalidEscape, offset: 11)) {
                try FinTSSyntax.parse(Data("HKTST:2:1+x?".utf8) + Data([byte, 39]))
            }
            let wire = Data("HKTST:2:1+x".utf8) + Data([byte])
                + Data("'HKTST:3:1+y'".utf8)
            let parsed = try FinTSSyntax.parse(wire)
            equal(parsed.count, 2)
            equal(try parsed[0].txt(2)?.unicodeScalars.map(\.value), [120, UInt32(byte)])
            equal(try parsed[1].an(2), "y")
            let escapedSyntax = Data("HKTST:2:1+".utf8) + Data([byte])
                + Data("?+?:?'???@".utf8) + Data([byte, 39])
            equal(try segment(escapedSyntax).txt(2)?.unicodeScalars.map(\.value),
                  [UInt32(byte), 43, 58, 39, 63, 64, UInt32(byte)])
        }
    } }

    @Test func interpretedBankNameRejectsControlsAtTheTypedBoundary() { check {
        for byte in excluded {
            let wire = Data("HIBPA:3:3+7+280:12345678+Testbank".utf8) + Data([byte])
                + Data("+1+1+300'".utf8)
            let parsed = try segment(wire)
            fails(.invalidValue(parsed.position(4), .an)) { try BankParameters(segments: [parsed]) }
        }
    } }
}
