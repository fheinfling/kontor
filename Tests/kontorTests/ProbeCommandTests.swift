// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
import FinTSKit
@testable import KontorCLI

/// Synthetic shell fixtures for Formals C.5, pp.63–66; D.2, p.87.
struct ProbeCommandTests {
    private let productID = "TESTPRODUCTID"
    private enum FixtureFailure: Error { case noReply }
    private actor Replies {
        let bodies: [Data]
        var requests = 0
        init(_ bodies: [Data]) { self.bodies = bodies }
        func send(_ body: Data) throws -> Data {
            requests += 1
            guard requests <= bodies.count else { throw FixtureFailure.noReply }
            return bodies[requests - 1]
        }
    }

    private func equal<T: Equatable>(_ actual: T, _ expected: T,
                                      sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }

    private func check(sourceLocation: SourceLocation = #_sourceLocation,
                       _ body: () async throws -> Void) async {
        do { try await body() }
        catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }

    private func segment(_ id: String, _ version: Int, _ fields: [[String]], reference: Int? = nil) -> Segment {
        Segment(id: id, number: 2, version: version, reference: reference,
                elements: fields.map { $0.map(Field.text) })
    }

    private func replies(bankCode: String = "12345678") throws -> [Data] {
        let messageFeedback = segment("HIRMG", 2, [["0010", "", "Synthetic feedback TESTPRODUCTID"]])
        let bpd = segment("HIBPA", 3, [["7"], ["280", bankCode], ["Testbank"], ["1"], ["1"], ["300"]])
        let initSegments = [messageFeedback,
                            segment("HIRMS", 2, [["3050", "", "Synthetic warning"]], reference: 3),
                            segment("HIRMS", 2, [["3076", "", "Synthetic warning"]], reference: 4), bpd]
        let exchanges = [(1, initSegments), (2, [segment("HIRMG", 2, [["0100", "", "Synthetic end"]])])]
        return try exchanges.map { number, segments in
            try FinTSMessage(dialogID: "TESTDIALOG42", messageNumber: number,
                             reference: MessageReference(dialogID: "TESTDIALOG42", messageNumber: number),
                             segments: segments).serialized().base64EncodedData()
        }
    }

    @Test func shortSummaryMatchesExpectedOutput() async {
        await check {
            let bank = Replies(try replies())
            let output = try await KontorCommandLine.probe(bankCode: "12345678", url: try #require(URL(string: "https://fints.testbank.example/")),
                                                  productID: productID, send: { try await bank.send($0) })
            let expected = """
                anonymous FinTS dialog with bank code 12345678 completed
                bank:          Testbank
                bank code:     12345678 (as requested)
                BPD version:   7
                FinTS:         300
                limits:        not given
                https access:  not in the BPD
                feedback:      init 0010, 3050 (HKVVB), 3076 (HKTAN); end 0100
                """
            equal(output, expected)
            equal(await bank.requests, 2)
        }
    }

    @Test func summaryDescribesDifferentBankData() async {
        await check {
            let bank = Replies(try replies(bankCode: "87654321"))
            let output = try await KontorCommandLine.probe(bankCode: "12345678", url: try #require(URL(string: "https://fints.testbank.example/")),
                                                  productID: productID, send: { try await bank.send($0) })
            let namesMismatch = output.contains("87654321 (differs from the requested 12345678)")
            #expect(namesMismatch)
            equal(await bank.requests, 2)
        }
    }
}
