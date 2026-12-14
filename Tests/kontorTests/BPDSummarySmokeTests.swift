// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit
import KontorApple
@testable import KontorCLI

/// Implementer smoke tests for the full BPD summary (synthetic Testbank data only).
struct BPDSummarySmokeTests {
    private actor Replies {
        let bodies: [Data]
        var requests = 0
        init(_ bodies: [Data]) { self.bodies = bodies }
        func send(_ body: Data) -> Data { requests += 1; return bodies[requests - 1] }
    }
    private func segment(_ id: String, _ version: Int, _ fields: [[String]], reference: Int? = nil) -> Segment {
        Segment(id: id, number: 2, version: version, reference: reference, elements: fields.map { $0.map(Field.text) })
    }
    private func parameterSegment(_ id: String, _ version: Int, _ body: [String]) -> Segment {
        segment(id, version, [["1"], ["1"], ["0"], body])
    }
    private var bpd: [Segment] {
        let decoupled = ["921", "2", "TestID", "Decoupled", "", "TestApp", "", "", "Testreturn", "2048", "N", "1", "N",
                         "0", "0", "N", "N", "00", "0", "N", "", "30", "5", "2", "N", "J"]
        return [
            segment("HIBPA", 3, [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"], ["1024"], ["60"], ["300"]]),
            segment("HIKOM", 4, [["280", "12345678"], ["1"], ["2", "SENTINEL-TCP"],
                                 ["3", "https://fints.testbank.example/", "", "MIM", "1"]]),
            segment("HIPINS", 1, [["1"], ["1"], ["0"], ["5", "20", "6", "SENTINEL-LABEL", "SENTINEL-LABEL", "HKSAL", "N",
                                                         "HKKAZ", "J", "HKCAZ", "J", "HKSPA", "N", "HKWPD", "J", "HKTAN", "J"]]),
            parameterSegment("HITANS", 6, ["J", "N", "0", "942", "2", "TestID", "mobileTAN", "", "TestSMS"]),
            parameterSegment("HITANS", 7, ["J", "N", "0"] + decoupled + ["942", "2", "TestID", "mobileTAN", "", "TestSMS"]),
            parameterSegment("HITANS", 8, ["SENTINEL-UNKNOWN"]),
            parameterSegment("HISALS", 7, ["x"]), parameterSegment("HISALS", 5, ["x"]), parameterSegment("HISALS", 6, ["x"]),
            parameterSegment("HIKAZS", 6, ["90", "N", "J"]), parameterSegment("HIKAZS", 7, ["365", "J", "N"]),
            parameterSegment("HICAZS", 1, ["365", "J", "N", "urn:iso:std:iso:20022:tech:xsd:camt.052.001.08"]),
            parameterSegment("HISPAS", 3, ["J", "J", "N", "J"]), parameterSegment("HISPAS", 1, ["J", "N", "N"]),
            parameterSegment("HIWPDS", 6, ["J"]),
        ]
    }
    private func replies(_ parameters: [Segment]) throws -> [Data] {
        let initSegments = [segment("HIRMG", 2, [["0010", "", "SENTINEL-FEEDBACK"]]),
                            segment("HIRMS", 2, [["3050", "", "SENTINEL-FEEDBACK"]], reference: 3),
                            segment("HIRMS", 2, [["3076", "", "SENTINEL-FEEDBACK"]], reference: 4)] + parameters
        let exchanges = [(1, initSegments), (2, [segment("HIRMG", 2, [["0100", "", "SENTINEL-FEEDBACK"]])])]
        return try exchanges.map { number, segments in
            try FinTSMessage(dialogID: "SENTINELDIALOG", messageNumber: number,
                             reference: MessageReference(dialogID: "SENTINELDIALOG", messageNumber: number),
                             segments: segments).serialized().base64EncodedData()
        }
    }

    @Test func fullSummaryMatchesTheGolden() async throws {
        let bank = Replies(try replies(bpd))
        let output = try await KontorCommandLine.probe(
            bankCode: "12345678", url: try #require(URL(string: "https://fints.testbank.example/")),
            productID: "TESTPRODUCTID", send: { await bank.send($0) })
        #expect(output == """
            anonymous FinTS dialog with bank code 12345678 completed
            bank:          Testbank
            bank code:     12345678 (as requested)
            BPD version:   7
            FinTS:         300
            limits:        message 1024 KiB; dialog timeout 60-300 s
            https access:  same URL as used, filter MIM 1
            PIN/TAN:       PIN 5-20 characters, TAN up to 6
            HKTAN:         versions 6, 7 (7 needed for app approval)
            TAN methods:   921 Decoupled "TestApp"
                           942 mobileTAN "TestSMS"
            decoupled:     921: up to 30 status requests, first after 5 s, then every 2 s; automatic polling: yes; medium name: not required
            balances:      HKSAL 5, 6, 7; TAN required: no
            statements:    HKKAZ (MT940) 6, 7; TAN required: yes; 365 days; all accounts: no; entry count: yes
                           HKCAZ (camt) 1; TAN required: yes; 365 days; urn:iso:std:iso:20022:tech:xsd:camt.052.001.08
            SEPA accounts: HKSPA 1, 3; TAN required: no; national account form: allowed
            depot:         HKWPD 6; TAN required: yes
            not parsed:    HITANS 8
            feedback:      init 0010, 3050 (HKVVB), 3076 (HKTAN); end 0100
            """)
        #expect(!output.contains("SENTINEL"))
        #expect(!output.contains("fints.testbank.example"))
    }

    @Test func decoupledWithoutStatusRequestCountIsMissing() throws {
        var group = ["921", "2", "TestID", "Decoupled", "", "TestApp"] + Array(repeating: "", count: 15)
        group += ["", "5", "2"]
        let hitans = parameterSegment("HITANS", 7, ["J", "N", "0"] + group)
        #expect(throws: FinTSError.missingValue(FieldPosition(segmentID: "HITANS", segmentNumber: 2, element: 5, component: 25))) {
            try BankParameters(segments: [bpd[0], hitans])
        }
    }

    @Test func fintsEgressIsRequiredWhateverTheEnvironment() throws {
        let unconfined = EgressConfinement.Status.unconfined(reason: "test")
        #expect(throws: CLIError.self) { try KontorCommandLine.checkEgress(required: true, status: unconfined, environment: [:]) }
        #expect(throws: CLIError.self) {
            try KontorCommandLine.checkEgress(status: unconfined, environment: ["KONTOR_REQUIRE_EGRESS": "1"])
        }
        try KontorCommandLine.checkEgress(required: true, status: .confined(group: "kontor"), environment: [:])
    }

    @Test func zeroMessageSizeMeansNotLimited() async throws {
        var parameters = bpd
        parameters[0] = segment("HIBPA", 3, [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"], ["0"]])
        let bank = Replies(try replies(parameters))
        let output = try await KontorCommandLine.probe(
            bankCode: "12345678", url: try #require(URL(string: "https://fints.testbank.example/")),
            productID: "TESTPRODUCTID", send: { await bank.send($0) })
        #expect(output.contains("limits:        message size not limited\n"))
    }
}
