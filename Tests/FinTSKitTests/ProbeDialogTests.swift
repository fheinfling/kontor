// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Formals C.5, pp.63–66; F, pp.115, 117, 134. Synthetic fixtures use the production serializer.
struct ProbeDialogTests {
    private enum FixtureFailure: Error { case noResponse }
    private actor Bank {
        let replies: [Data]
        private(set) var requests = 0
        init(_ replies: [Data]) { self.replies = replies }
        func send(_ body: Data) throws -> Data {
            let index = requests
            requests += 1
            guard replies.indices.contains(index) else { throw FixtureFailure.noResponse }
            return replies[index]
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
    private func fails<E: Error & Equatable, T>(_ expected: E,
                                               sourceLocation: SourceLocation = #_sourceLocation,
                                               _ body: () async throws -> T) async {
        do {
            _ = try await body()
            Issue.record("Expected rejection", sourceLocation: sourceLocation)
        } catch let error as E {
            equal(error, expected, sourceLocation: sourceLocation)
        } catch {
            Issue.record("Unexpected error type; contents withheld", sourceLocation: sourceLocation)
        }
    }
    private func run(_ bank: Bank, code: String = "12345678") async throws -> ProbeResult {
        try await AnonymousDialog.run(
            bankCode: code, product: FinTSProduct(id: "TESTPRODUCTID", version: "0.1"),
            send: { try await bank.send($0) }
        )
    }
    private func hibpa(versions: Int = 1) -> Segment {
        Segment(id: "HIBPA", number: 3, version: 3, elements: [
            [.text("7")], [.text("280"), .text("12345678")], [.text("Testbank")],
            [.text("1")], [.text("1")], Array(repeating: .text("300"), count: versions)
        ])
    }

    @Test func fullWidthBankCodeIsRejectedBeforeSending() async {
        await check {
            let bank = Bank([])
            await fails(FinTSDialogError.invalidBankCode) { try await run(bank, code: "１２３４５６７８") }
            equal(await bank.requests, 0)
        }
    }

    @Test func bodyRejectsVerticalTabAndFormFeed() async {
        await check {
            for invalid in ["eA==\u{000B}", "eA==\u{000C}"] {
                let bank = Bank([Data(invalid.utf8)])
                await fails(FinTSDialogError.bodyNotBase64) { try await run(bank) }
                equal(await bank.requests, 1)
            }
        }
    }

    @Test func initializationRejectsZeroDialogIDBeforeSendingEnd() async {
        await check {
            let replies = try [1, 2].map { number in
                let feedback = Segment(id: "HIRMG", number: 2, version: 2,
                                       elements: [[.text("0010"), .text(""), .text("Synthetic reply")]])
                return try FinTSMessage(
                    dialogID: "0", messageNumber: number,
                    reference: MessageReference(dialogID: "0", messageNumber: number),
                    segments: number == 1 ? [feedback, hibpa()] : [feedback]
                ).serialized().base64EncodedData()
            }
            let bank = Bank(replies)
            await fails(FinTSDialogError.unexpectedResponse(.initialization, .dialogID)) { try await run(bank) }
            equal(await bank.requests, 1)
        }
    }

    @Test func bodyRejectsNoncanonicalBase64PaddingBits() async {
        await check {
            let body = Data("eB==".utf8)
            // Foundation accepts these padding bits; the canonical re-encode check must reject them.
            equal(Data(base64Encoded: body), Data("x".utf8))
            await fails(FinTSDialogError.bodyNotBase64) { try FinTSHTTPBody.decode(body) }
        }
    }

    @Test func bankParametersRejectTenthFinTSVersionAtItsExactPosition() async {
        await check {
            equal(try BankParameters(segments: [hibpa(versions: 9)]).fintsVersions.count, 9)
            let position = FieldPosition(segmentID: "HIBPA", segmentNumber: 3, element: 7, component: 10)
            await fails(FinTSError.unexpectedField(position)) {
                try BankParameters(segments: [hibpa(versions: 10)])
            }
        }
    }
}
