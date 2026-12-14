// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
// Target: kontorTests. Mutation-test gaps of PR 3a in the probe summary renderer (FinTSProbe.parameterLines).
// Synthetic Testbank values only.
import Foundation
import Testing
@testable import FinTSKit
@testable import KontorCLI

/// Renders `KontorCommandLine.parameterLines` from synthetic BPD segments (layouts as in ProbeSummaryTests).
struct Mutation3aProbeSummaryTests {
    private let endpoint = "https://fints.testbank.example/fints"
    private let urnA = "urn:iso:std:iso:20022:tech:xsd:camt.052.001.08"
    private let urnB = "urn:iso:std:iso:20022:tech:xsd:camt.053.001.08"

    private func equal<T: Equatable>(_ actual: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }
    private func check(sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
        do { try body() } catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }
    private func seg(_ id: String, _ version: Int, _ elements: [[String]]) -> Segment {
        Segment(id: id, number: 2, version: version, elements: elements.map { $0.map(Field.text) })
    }
    private func header(_ id: String, _ version: Int, _ parameters: [String]) -> Segment {
        seg(id, version, [["1"], ["1"], ["0"], parameters])
    }
    private func hibpa(limits: [String] = ["1024", "60", "300"]) -> Segment {
        seg("HIBPA", 3, [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"]] + limits.map { [$0] })
    }
    private func hikom(_ entries: [[String]]) -> Segment { seg("HIKOM", 4, [["280", "12345678"], ["1"]] + entries) }
    private func group7(_ sf: String, dk: String, name: String, mediumRequired: String = "0", activeMedia: String = "",
                        decoupled: [String] = ["", "", "", "", ""]) -> [String] {
        let decoupledMethod = dk == "Decoupled" || dk == "DecoupledPush"
        return [sf, "2", "SNTL-TECH-\(sf)", dk, "", name, decoupledMethod ? "" : "6", decoupledMethod ? "" : "1",
                "SNTL-RETURN-TEXT", "32", "N", "2", "N", "0", "0", "N", "N", "00", mediumRequired, "N", activeMedia] + decoupled
    }
    private func hitans(_ groups: [[String]]) -> Segment { header("HITANS", 7, ["N", "N", "1"] + groups.flatMap { $0 }) }

    private func render(_ segments: [Segment], url: String? = nil) throws -> [String] {
        KontorCommandLine.parameterLines(try BankParameters(segments: [hibpa()] + segments), url: URL(string: url ?? endpoint)!)
    }
    private func render(limits: [String]) throws -> [String] {
        KontorCommandLine.parameterLines(try BankParameters(segments: [hibpa(limits: limits)]), url: URL(string: endpoint)!)
    }
    private func line(_ lines: [String], _ label: String) -> String? { lines.first { $0.hasPrefix(label + ":") } }

    // MARK: limits

    @Test func partialDialogTimeoutsShowAQuestionMark() { check {
        equal(line(try render(limits: ["1024", "60"]), "limits"), "limits:        message 1024 KiB; dialog timeout 60-? s")
        equal(line(try render(limits: ["", "", "300"]), "limits"), "limits:        dialog timeout ?-300 s")
    } }

    // MARK: https access (output whitelist: MIM/UUE only, address never printed)

    @Test func hikomWithoutAnHttpsEntryIsNotInTheBpd() { check {
        equal(line(try render([hikom([["2", "SNTL-TCP-ADDR"]])]), "https access"), "https access:  not in the BPD")
    } }

    @Test func laterHttpsEntryMatchingTheUrlIsFoundAndUUEIsPrinted() { check {
        let lines = try render([hikom([["3", "https://fints.testbank.example/SNTL-OTHER"], ["3", endpoint, "", "UUE", "2"]])])
        equal(line(lines, "https access"), "https access:  same URL as used, filter UUE 2")
    } }

    @Test func unlistedFilterAndItsVersionAreNotPrinted() { check {
        for filter in ["SNTL-FILTER", "mim", "B64"] {
            let lines = try render([hikom([["3", endpoint, "", filter, "3"]])])
            equal(line(lines, "https access"), "https access:  same URL as used")
            equal(lines.contains { $0.contains(filter) }, false)
        }
    } }

    @Test func httpsAddressComparisonIsCaseSensitive() { check {
        let lines = try render([hikom([["3", "https://FINTS.testbank.example/fints", "", "MIM", "1"]])])
        equal(line(lines, "https access"), "https access:  differs from the URL used")
    } }

    // MARK: PIN/TAN

    @Test func pinTanWithoutLengthsShowsQuestionMarks() { check {
        let lines = try render([seg("HIPINS", 1, [["1"], ["1"], ["0"], ["", "", ""]])])
        equal(line(lines, "PIN/TAN"), "PIN/TAN:       PIN ?-? characters, TAN up to ?")
    } }

    // MARK: TAN methods

    @Test func absentAndUnlistedDKMethodsRenderExactly() { check {
        let lines = try render([hitans([group7("942", dk: "", name: "TestSMS"), group7("960", dk: "SNTL-DK", name: "Odd")])])
        let methods = lines.drop { !$0.hasPrefix("TAN methods:") }.prefix(2)
        equal(Array(methods), ["TAN methods:   942 \"TestSMS\"", "               960 other \"Odd\""])
    } }

    @Test func absentPollingFlagIsPrintedAsNo() { check {
        let app = group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "5", "2", "", ""])
        equal(line(try render([hitans([app])]), "decoupled"),
              "decoupled:     921: up to 30 status requests, first after 5 s, then every 2 s; automatic polling: no; "
                  + "medium name: not required")
    } }

    @Test func mediumNameOneIsNotRequiredAndAbsentMediumIsOmitted() { check {
        let one = group7("921", dk: "Decoupled", name: "TestApp", mediumRequired: "1", activeMedia: "3",
                         decoupled: ["30", "5", "2", "J", "J"])
        let base = "decoupled:     921: up to 30 status requests, first after 5 s, then every 2 s; automatic polling: yes"
        equal(line(try render([hitans([one])]), "decoupled"), base + "; medium name: not required")
        let absent = group7("921", dk: "Decoupled", name: "TestApp", mediumRequired: "", decoupled: ["30", "5", "2", "J", "J"])
        equal(line(try render([hitans([absent])]), "decoupled"), base)
    } }

    // MARK: statements, SEPA, unparsed

    @Test func severalCamtFormatsAreCommaSeparated() { check {
        let lines = try render([header("HICAZS", 1, ["365", "J", "N", urnA, urnB])])
        equal(line(lines, "statements"), "statements:    HKCAZ (camt) 1; 365 days; \(urnA), \(urnB)")
    } }

    @Test func nationalAccountFormNotAllowedIsPrinted() { check {
        equal(line(try render([header("HISPAS", 1, ["J", "N"])]), "SEPA accounts"),
              "SEPA accounts: HKSPA 1; national account form: not allowed")
    } }

    @Test func severalUnparsedSegmentsAreCommaSeparated() { check {
        let lines = try render([header("HITANS", 8, ["SNTL"]), seg("HIKOM", 5, [["280", "12345678"]])])
        equal(line(lines, "not parsed"), "not parsed:    HIKOM 5, HITANS 8")
    } }
}
