import Foundation
import FinTSKit
import KontorCore
import Testing
@testable import KontorFinTS

/// Bank statements as ledger records. Synthetic values only.
struct FinTSRecordTests {
    private func records(_ entries: [String], opening: String = "C261201EUR100,", closing: String) throws -> [TransactionRecord] {
        let lines = [":20:SNTL", ":25:12345678/1234567890", ":28C:1", ":60F:\(opening)"] + entries
            + [":62F:C261231EUR\(closing)", "-", ""]
        return FinTSConnector.records(try MT940.parse(Data(lines.joined(separator: "\r\n").utf8)), account: "SNTLACC")
    }

    @Test func fieldsAreMappedAndControlCharactersRemoved() throws {
        let record = try #require(try records([
            ":61:2612311230D4,20NDDTNONREF",
            ":86:105?00LASTSCHRIFT?20EREF+SNTLE2E?21SVWZ+SNTL\u{1B}pur?31DE00123456781234567890?32SNTL Shop",
        ], closing: "95,80").first)
        #expect(record.accountExternalID == "SNTLACC" && record.externalID == "2026-12-30|-4.2|EUR|1")
        #expect(record.bookedAt == Date(timeIntervalSince1970: 1_798_588_800)) // 2026-12-30T00:00:00Z
        #expect(record.valueAt == Date(timeIntervalSince1970: 1_798_675_200))
        #expect(record.amount == Decimal(string: "-4.2") && record.currency == "EUR" && record.booked)
        #expect(record.counterparty == "SNTL Shop" && record.purpose == "SNTL pur")
        let raw = try JSONDecoder().decode([String: String].self, from: Data(try #require(record.raw).utf8))
        #expect(raw == ["transactionCode": "NDDT", "customerReference": "NONREF", "gvc": "105", "bookingText": "LASTSCHRIFT",
                        "counterpartyIBAN": "DE00123456781234567890", "endToEndReference": "SNTLE2E"])
    }

    /// Two equal payments on one day stay two rows, and a later fetch with changed text yields the same IDs.
    @Test func equalEntriesAreNumberedAndIDsIgnoreText() throws {
        let coffee = ":61:2612301230D2,50NMSCNONREF", other = ":61:2612301230D3,NMSCNONREF"
        let first = try records([coffee, ":86:SNTL one", other, coffee], closing: "92,")
        #expect(first.map(\.externalID) == ["2026-12-30|-2.5|EUR|1", "2026-12-30|-3|EUR|1", "2026-12-30|-2.5|EUR|2"])
        let later = try records([coffee, ":86:SNTL changed", other, coffee], closing: "92,")
        #expect(later.map(\.externalID) == first.map(\.externalID))
        #expect(later[0].purpose == "SNTL changed")
    }
}
