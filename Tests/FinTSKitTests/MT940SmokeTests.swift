// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Synthetic smoke vectors for DF C.8.3, p215–230.
struct MT940SmokeTests {
    private let lines = [
        "", ":20:SNTLREF", ":25:12345678/1234567890", ":28C:1/1", ":60F:C261230EUR1000,00",
        ":61:2612301230CR424,42NTRFNONREF//SNTLBANK",
        ":86:166?00SEPA-GUTSCHRIFT?20EREF+SNTLE2E?21KREF+SNTLK?22SVWZ+SNTL pur",
        "pose?30SNTLBICXXX?31DE00123456781234567890?32SNTL Na?33me",
        ":61:2612311231DR42,42NDDTNONREF", ":86:105?20MREF+SNTLM?21CRED+SNTLCRED?22SVWZ+SNTL", "?23DD",
        ":62M:C261231EUR1382,00", "-",
        ":20:SNTLREF", ":25:12345678/1234567890", ":28C:1/2", ":60M:C261231EUR1382,00",
        ":61:2612310102RC4242,NMSCNONREF", ":86:SNTL unstructured",
        ":61:2701020102RD4242,NMSCNONREF", ":61:270102D0,42NCHGNONREF", ":62F:C270102EUR1381,58", "-",
    ]
    private func data(_ lines: [String], separator: String = "\r\n") -> Data {
        Data((lines.joined(separator: separator) + separator).unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
    }
    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> FinTSDate { try FinTSDate(year: year, month: month, day: day) }
    private func rejects(_ input: [String], _ expected: MT940Error, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try MT940.parse(data(input))
            Issue.record("Expected rejection", sourceLocation: sourceLocation)
        } catch {
            #expect(error == expected, sourceLocation: sourceLocation)
            #expect(!String(describing: error).contains("SNTL"), sourceLocation: sourceLocation)
        }
    }

    @Test func parsesStatementsSignsDatesAndDetails() throws {
        let statements = try MT940.parse(data(lines))
        #expect(try MT940.parse(data(lines, separator: "\n")) == statements)
        #expect(statements.count == 2)
        let first = statements[0], second = statements[1]
        let yearEnd = try date(2026, 12, 31), newYear = try date(2027, 1, 2)
        #expect(first.account == "12345678/1234567890" && first.currency == "EUR")
        #expect(first.opening == 1000 && first.closing == 1382 && first.closingDate == yearEnd)
        let credit = first.entries[0]
        #expect(credit.mark == .credit && credit.amount == Decimal(string: "424.42"))
        #expect(credit.transactionCode == "NTRF" && credit.customerReference == "NONREF" && credit.bankReference == "SNTLBANK")
        #expect(credit.gvc == "166" && credit.bookingText == "SEPA-GUTSCHRIFT" && credit.purpose == "SNTL purpose")
        #expect(credit.endToEndReference == "SNTLE2E" && credit.counterpartyName == "SNTL Name")
        #expect(credit.counterpartyBIC == "SNTLBICXXX" && credit.counterpartyIBAN == "DE00123456781234567890")
        let debit = first.entries[1]
        #expect(debit.amount == Decimal(string: "-42.42") && debit.mandateReference == "SNTLM")
        #expect(debit.creditorID == "SNTLCRED" && debit.purpose == "SNTLDD" && debit.bookingText == nil)
        #expect(second.entries.map(\.mark) == [.reversalCredit, .reversalDebit, .debit])
        #expect(second.entries.map(\.amount) == [-4242, 4242, Decimal(string: "-0.42")!])
        #expect(second.entries[0].valueDate == yearEnd && second.entries[0].bookingDate == newYear)
        #expect(second.entries[2].bookingDate == newYear)
        #expect(second.entries[0].gvc == nil && second.entries[0].purpose == "SNTL unstructured")
        #expect(!String(describing: first).contains("SNTL") && !String(describing: credit).contains("SNTL"))
    }

    @Test func rejectsMismatchTruncationAndMissingTerminator() {
        var changed = lines
        changed[5] = ":61:2612301230CR424,43NTRFNONREF//SNTLBANK"
        rejects(changed, .balanceMismatch(statement: 0))
        changed = lines
        changed[19] = ":61:2701020102RD4242,"
        rejects(changed, .malformed(statement: 1, line: 20, tag: ":61:"))
        rejects(Array(lines.dropLast()), .malformed(statement: 1, line: 23, tag: "-"))
    }
}
