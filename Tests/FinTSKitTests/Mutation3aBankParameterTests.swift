// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
// Target: FinTSKitTests. Mutation-test gaps of PR 3a in BankParameters. Synthetic Testbank values only.
import Foundation
import Testing
@testable import FinTSKit

/// Layouts as in BankParametersSummaryTests: HITANS method groups start at DE5 component 4,
/// stride 21 (v6) or 26 (v7); HIPINS pairs start at DE5 component 6; HIKOM entries start at element 4.
struct Mutation3aBankParameterTests {
    private func equal<T: Equatable>(_ actual: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }
    private func check(sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
        do { try body() } catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }
    private func seg(_ id: String, _ version: Int, _ number: Int, _ elements: [[String]]) -> Segment {
        Segment(id: id, number: number, version: version, elements: elements.map { $0.map(Field.text) })
    }
    private func position(_ id: String, _ number: Int, _ element: Int, _ component: Int) -> FieldPosition {
        FieldPosition(segmentID: id, segmentNumber: number, element: element, component: component)
    }
    private func parse(_ segments: [Segment]) throws -> BankParameters { try BankParameters(segments: segments) }
    private func failure(_ segments: [Segment]) -> FinTSError? {
        do { _ = try BankParameters(segments: segments); return nil } catch { return error }
    }
    private let urn = "urn:iso:std:iso:20022:tech:xsd:camt.052.001.08"

    private func hibpa() -> Segment {
        seg("HIBPA", 3, 2, [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"], ["1024"], ["60"], ["300"]])
    }
    private func group6(_ sf: String, dk: String = "mobileTAN", name: String, process: String = "2",
                        mediumRequired: String = "0", activeMedia: String = "") -> [String] {
        [sf, process, "SNTL-TECH-\(sf)", dk, "", name, "6", "1", "SNTL-RETURN", "32", "N", "2", "N", "0", "0", "N", "N",
         "00", mediumRequired, "N", activeMedia]
    }
    private func group7(_ sf: String, dk: String = "mobileTAN", name: String, process: String = "2",
                        decoupled: [String] = ["", "", "", "", ""]) -> [String] {
        [sf, process, "SNTL-TECH-\(sf)", dk, "", name, "6", "1", "SNTL-RETURN", "32", "N", "2", "N", "0", "0",
         "N", "N", "00", "0", "N", ""] + decoupled
    }
    private func hitans(_ version: Int, number: Int = 8, _ groups: [[String]]) -> Segment {
        seg("HITANS", version, number, [["1"], ["1"], ["0"], ["N", "N", "1"] + groups.flatMap { $0 }])
    }
    private func header(_ id: String, _ version: Int, _ number: Int, _ parameters: [String]) -> Segment {
        seg(id, version, number, [["1"], ["1"], ["0"], parameters])
    }

    // MARK: security function and process (PIN/TAN pp.142-143)

    @Test func securityFunctionBoundsNineHundredAndNineNinetySevenAreInclusive() { check {
        let bank = try parse([hibpa(), hitans(7, [group7("900", name: "Low"), group7("997", name: "High")])])
        equal(bank.tanMethods.map(\.securityFunction), [900, 997])
        equal(failure([hibpa(), hitans(7, [group7("899", name: "Below")])]), .invalidValue(position("HITANS", 8, 5, 4), .dig))
    } }

    @Test func securityFunctionWithALeadingZeroIsInvalid() {
        // "0921" parses as 921 but is not a three-digit code.
        equal(failure([hibpa(), hitans(7, [group7("0921", name: "Padded")])]), .invalidValue(position("HITANS", 8, 5, 4), .dig))
    }

    @Test func processOneIsAcceptedAndKeptAsOne() { check {
        let v7 = try parse([hibpa(), hitans(7, [group7("942", name: "OneStep", process: "1"), group7("944", name: "Two")])])
        equal(v7.tanMethods.map(\.process), [1, 2])
        let v6 = try parse([hibpa(), hitans(6, [group6("942", name: "OneStep", process: "1")])])
        equal(v6.method(942)?.process, 1)
    } }

    // MARK: DK method (PIN/TAN p.123)

    @Test func dkMethodWithSurroundingSpacesIsOther() { check {
        let groups = [group6("901", dk: "Decoupled ", name: "A"), group6("902", dk: " App", name: "B")]
        let bank = try parse([hibpa(), hitans(6, groups)])
        equal(bank.tanMethods.map(\.dkMethod), [.other, .other])
    } }

    // MARK: medium fields in v6 and v7 (PIN/TAN pp.172–174: fields 19 and 21 at the same positions)

    @Test func versionSixMethodsCarryTheirMediumFields() { check {
        let bank = try parse([hibpa(), hitans(6, [group6("942", name: "OldSMS", mediumRequired: "2", activeMedia: "3")])])
        equal(bank.method(942)?.mediumRequired, 2)
        equal(bank.method(942)?.activeMedia, 3)
    } }

    // MARK: truncation (Formals H.1 p.141)

    @Test func lastGroupTruncatedBeforeItsNameIsMissingValueNotDropped() {
        // Second v7 group starts at component 30; its process field is 31 and its name field 35.
        let sms = group7("942", name: "TestSMS")
        for (keep, component) in [(5, 35), (3, 35), (1, 31)] {
            let segment = hitans(7, [sms] + [Array(group7("944", name: "Cut").prefix(keep))])
            equal(failure([hibpa(), segment]), .missingValue(position("HITANS", 8, 5, component)))
        }
    }

    // MARK: required flags (Messages p.41, p.104, pp.408-414)

    @Test func sepaListWithoutTheNationalFlagIsMissingValue() {
        equal(failure([hibpa(), header("HISPAS", 1, 5, ["J"])]), .missingValue(position("HISPAS", 5, 5, 2)))
    }

    @Test func statementFlagsAreRequired() {
        equal(failure([hibpa(), header("HIKAZS", 7, 5, ["90"])]), .missingValue(position("HIKAZS", 5, 5, 2)))
        equal(failure([hibpa(), header("HIKAZS", 7, 5, ["90", "J"])]), .missingValue(position("HIKAZS", 5, 5, 3)))
        equal(failure([hibpa(), header("HICAZS", 1, 6, ["365", "J"])]), .missingValue(position("HICAZS", 6, 5, 3)))
    }

    // MARK: unparsed and version ranges

    @Test func duplicateUnknownVersionsAreListedOnce() { check {
        let hikom5 = seg("HIKOM", 5, 3, [["280", "12345678"], ["1"]])
        let bank = try parse([hibpa(), hitans(8, number: 8, [group7("950", name: "X")]), hitans(8, number: 9, [group7("951", name: "Y")]),
                              hikom5, hikom5])
        equal(bank.unparsed, ["HIKOM 5", "HITANS 8"])
    } }

    @Test func knownVersionRangeEdges() { check {
        let bank = try parse([hibpa(), header("HISALS", 8, 5, ["N"]), header("HISALS", 4, 6, ["N"]),
                              header("HIKAZS", 5, 7, ["90", "J", "N"]), header("HIWPDS", 1, 8, ["J"]),
                              seg("HIPINS", 2, 9, [["1"], ["1"], ["0"], ["5", "20", "6"]])])
        equal(bank.transactions["HKSAL"], [8])          // HISALS 5...8
        equal(bank.transactions["HKKAZ"] == nil, true)  // HIKAZS 6...7
        equal(bank.statementParameters["HKKAZ"] == nil, true)
        equal(bank.transactions["HKWPD"], [1])          // HIWPDS: every version
        equal(bank.pinTan == nil, true)                 // HIPINS 1 only
        equal(bank.unparsed, ["HIKAZS 5", "HIPINS 2", "HISALS 4"])
    } }

    // MARK: HIPINS pairs (PIN/TAN p.76)

    @Test func lastPinTanPairIsRead() { check {
        let segment = seg("HIPINS", 1, 5, [["1"], ["1"], ["0"], ["5", "20", "6", "", "", "HKSAL", "N", "HKTAN", "J"]])
        let bank = try parse([hibpa(), segment])
        equal(bank.pinTan?.tanRequired, ["HKSAL": false, "HKTAN": true])
    } }

    @Test func pinTanPairWithoutItsIdentifierIsMissingValue() {
        let segment = seg("HIPINS", 1, 5, [["1"], ["1"], ["0"], ["5", "20", "6", "", "", "", "J"]])
        equal(failure([hibpa(), segment]), .missingValue(position("HIPINS", 5, 5, 6)))
    }

    // MARK: HIKOM (Formals p.122, p.195)

    @Test func hikomEntryWithoutServiceOrAddressIsMissingValue() {
        let noService = seg("HIKOM", 4, 3, [["280", "12345678"], ["1"], ["", "https://fints.testbank.example/fints"]])
        equal(failure([hibpa(), noService]), .missingValue(position("HIKOM", 3, 4, 1)))
        let noAddress = seg("HIKOM", 4, 3, [["280", "12345678"], ["1"], ["2", "SNTL-TCP"], ["3", ""]])
        equal(failure([hibpa(), noAddress]), .missingValue(position("HIKOM", 3, 5, 2)))
    }

    // MARK: camt formats (Messages p.104, pp.831-832)

    @Test func camtPatternDotsAreLiteralAndOutsideValuesAreCounted() { check {
        let lookalikes = ["urn:iso:std:iso:20022:tech:xsd:camtX052.001.08", "urn:iso:std:iso:20022:tech:xsd:camt.052X001.08",
                          "urn:iso:std:iso:20022:tech:xsd:camt.052.001X08"]
        let bank = try parse([hibpa(), header("HICAZS", 1, 5, ["365", "J", "N", urn] + lookalikes)])
        equal(bank.camtFormats, [urn])
        equal(bank.camtOtherFormats, 3)
    } }

    @Test func emptyFormatEntriesAreNeitherKeptNorCounted() { check {
        let bank = try parse([hibpa(), header("HICAZS", 1, 5, ["365", "J", "N", "", urn, "", "urn:example:SNTL-OTHER"])])
        equal(bank.camtFormats, [urn])
        equal(bank.camtOtherFormats, 1)
    } }
}
