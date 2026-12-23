// Written from the FinTS 4.1 Finanzdatenformate MT940 layouts (DF pp.113-114, pp.191-230) and the kontor design
// notes; not derived from any other MT940 or FinTS implementation. All data is synthetic.
import Foundation
import Testing
import FinTSKit

/// Reading used for ambiguities in the contract (also listed in the PR notes):
/// - statement indexes are 0-based, line numbers are 1-based and point at the line holding the offending tag;
/// - the `tag` of `.malformed` includes the colons, e.g. ":61:";
/// - every statement in the fixtures is closed by a `-` line;
/// - `Statement.account` is the `:25:` value verbatim.
struct MT940Tests {
    // MARK: helpers

    private let account = ":25:12345678/1234567890"

    private func latin1(_ text: String) -> Data {
        Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
    }
    private func file(_ lines: [String], eol: String = "\r\n") -> Data {
        latin1(lines.joined(separator: eol) + eol)
    }
    private func day(_ year: Int, _ month: Int, _ dayOfMonth: Int) -> FinTSDate {
        guard let value = try? FinTSDate(year: year, month: month, day: dayOfMonth) else {
            fatalError("bad fixture date")
        }
        return value
    }
    private func dec(_ text: String) -> Decimal {
        guard let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            fatalError("bad fixture decimal")
        }
        return value
    }
    private func equal<T: Equatable>(
        _ actual: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let matches = actual == expected
        #expect(matches, "Value mismatch; contents withheld", sourceLocation: sourceLocation)
    }
    /// One statement with opening C0,00 and the given entry lines.
    private func single(_ entryLines: [String], closing: String, ref: String = "SNTLREF") -> [String] {
        [":20:\(ref)", account, ":28C:0/1", ":60F:C261229EUR0,00"] + entryLines + [":62F:\(closing)", "-"]
    }
    private func onlyEntry(_ lines: [String]) throws -> MT940.Entry {
        let statements = try MT940.parse(file(lines))
        #expect(statements.count == 1)
        #expect(statements[0].entries.count == 1)
        return statements[0].entries[0]
    }
    private func parseError(_ data: Data) -> MT940Error? {
        do {
            _ = try MT940.parse(data)
            return nil
        } catch {
            return error
        }
    }

    // MARK: 1. multi-statement file

    private var twoStatementLines: [String] {
        [
            ":20:SNTLREF0001", account, ":28C:0/1",
            ":60F:C261229EUR1000,00",
            ":61:2612301230CR424242,42NTRFSNTLCUSTA//SNTLBANKA",
            ":86:166?00SNTLBOOKA?20SNTLPURPA?32SNTLNAMEA",
            ":61:261230D424242,00NMSCNONREF",
            ":62M:C261230EUR1000,42",
            "-",
            ":20:SNTLREF0002", account, ":28C:0/2",
            ":60M:C261230EUR1000,42",
            ":61:2612311231D0,42NCHGSNTLCUSTB",
            ":62F:C261231EUR1000,00",
            ":64:C261231EUR1000,00",
            ":65:C270102EUR1000,00",
            ":86:SNTLTRAILER",
            "-",
        ]
    }

    @Test func multiStatementFileParsesIntoExactModel() throws {
        let statements = try MT940.parse(file(twoStatementLines))
        #expect(statements.count == 2)
        let first = statements[0]
        #expect(first.account == "12345678/1234567890")
        #expect(first.currency == "EUR")
        equal(first.opening, dec("1000.00"))
        equal(first.closing, dec("1000.42"))
        equal(first.closingDate, day(2026, 12, 30))
        #expect(first.entries.count == 2)

        let a = first.entries[0]
        equal(a.valueDate, day(2026, 12, 30))
        equal(a.bookingDate, day(2026, 12, 30))
        #expect(a.mark == .credit)
        equal(a.amount, dec("424242.42"))
        #expect(a.transactionCode == "NTRF")
        #expect(a.customerReference == "SNTLCUSTA")
        #expect(a.bankReference == "SNTLBANKA")
        #expect(a.gvc == "166")
        #expect(a.bookingText == "SNTLBOOKA")
        #expect(a.purpose == "SNTLPURPA")
        #expect(a.counterpartyName == "SNTLNAMEA")
        #expect(a.counterpartyIBAN == nil)
        #expect(a.counterpartyBIC == nil)
        #expect(a.endToEndReference == nil)
        #expect(a.mandateReference == nil)
        #expect(a.creditorID == nil)

        // No booking date and no :86: at all.
        let b = first.entries[1]
        equal(b.valueDate, day(2026, 12, 30))
        equal(b.bookingDate, day(2026, 12, 30))
        #expect(b.mark == .debit)
        equal(b.amount, dec("-424242.00"))
        #expect(b.transactionCode == "NMSC")
        #expect(b.customerReference == "NONREF")
        #expect(b.bankReference == nil)
        #expect(b.gvc == nil)
        #expect(b.bookingText == nil)
        #expect(b.purpose == nil)
        #expect(b.counterpartyName == nil)

        // Second statement: :60M: opening, :62F: closing; :64:/:65:/trailing :86: add no entries.
        let second = statements[1]
        equal(second.opening, dec("1000.42"))
        equal(second.closing, dec("1000.00"))
        equal(second.closingDate, day(2026, 12, 31))
        #expect(second.entries.count == 1)
        equal(second.entries[0].amount, dec("-0.42"))
        #expect(second.entries[0].customerReference == "SNTLCUSTB")
        equal(second.entries[0].bookingDate, day(2026, 12, 31))
    }

    // MARK: 2. marks, signs, balance check

    private let markLines = [
        ":61:261230C424242,10NTRFSNTLC1",
        ":61:261230D1,10NTRFSNTLC2",
        ":61:261230RC2,20NTRFSNTLC3",
        ":61:261230RD3,30NTRFSNTLC4",
    ]

    @Test func allFourMarksHaveTheirSigns() throws {
        let statements = try MT940.parse(file(single(markLines, closing: "C261230EUR424242,10")))
        let entries = statements[0].entries
        #expect(entries.map(\.mark) == [.credit, .debit, .reversalCredit, .reversalDebit])
        equal(entries.map(\.amount), [dec("424242.10"), dec("-1.10"), dec("-2.20"), dec("3.30")])
    }

    @Test func currencyLetterAfterMarkIsAccepted() throws {
        let lines = [
            ":61:261230CR424242,10NTRFSNTLC1",
            ":61:261230DR1,10NTRFSNTLC2",
            ":61:261230RCR2,20NTRFSNTLC3",
            ":61:261230RDR3,30NTRFSNTLC4",
        ]
        let entries = try MT940.parse(file(single(lines, closing: "C261230EUR424242,10")))[0].entries
        #expect(entries.map(\.mark) == [.credit, .debit, .reversalCredit, .reversalDebit])
        equal(entries.map(\.amount), [dec("424242.10"), dec("-1.10"), dec("-2.20"), dec("3.30")])
        #expect(entries.map(\.customerReference) == ["SNTLC1", "SNTLC2", "SNTLC3", "SNTLC4"])
    }

    @Test func changedAmountIsBalanceMismatch() {
        var lines = markLines
        lines[1] = ":61:261230D1,11NTRFSNTLC2"
        #expect(parseError(file(single(lines, closing: "C261230EUR424242,10"))) == .balanceMismatch(statement: 0))
    }

    @Test func swappedReversalSignsAreBalanceMismatch() {
        // Closing computed as if RC were +2.20 and RD were -3.30: must not pass.
        #expect(parseError(file(single(markLines, closing: "C261230EUR424237,70"))) == .balanceMismatch(statement: 0))
    }

    @Test func balanceMismatchReportsTheRightStatementIndex() {
        var lines = twoStatementLines
        lines[lines.firstIndex(of: ":62F:C261231EUR1000,00")!] = ":62F:C261231EUR1000,01"
        #expect(parseError(file(lines)) == .balanceMismatch(statement: 1))
    }

    @Test func debitBalancesAreNegative() throws {
        let toCredit = [":20:SNTLREF", account, ":28C:0/1", ":60F:D261229EUR500,00",
                        ":61:261230C424242,00NTRFNONREF", ":62F:C261230EUR423742,00", "-"]
        let s1 = try MT940.parse(file(toCredit))[0]
        equal(s1.opening, dec("-500.00"))
        equal(s1.closing, dec("423742.00"))
        let toDebit = [":20:SNTLREF", account, ":28C:0/1", ":60F:C261229EUR100,00",
                       ":61:261230D424242,00NTRFNONREF", ":62F:D261230EUR424142,00", "-"]
        let s2 = try MT940.parse(file(toDebit))[0]
        equal(s2.opening, dec("100.00"))
        equal(s2.closing, dec("-424142.00"))
    }

    @Test func intermediateOpeningAndClosingMarksBothSign() throws {
        let lines = [":20:SNTLREF", account, ":28C:0/1", ":60M:D261229EUR10,00",
                     ":61:261230C424242,00NTRFNONREF", ":62M:C261230EUR424232,00", "-"]
        let s = try MT940.parse(file(lines))[0]
        equal(s.opening, dec("-10.00"))
        equal(s.closing, dec("424232.00"))
    }

    @Test func firstStatementMayCarryZeroOpeningDate() throws {
        let lines = [":20:SNTLREF", account, ":28C:0/1", ":60F:C000000EUR0,00",
                     ":61:261230C1,00NTRFNONREF", ":62F:C261230EUR1,00", "-"]
        let s = try MT940.parse(file(lines))[0]
        equal(s.closing, dec("1.00"))
    }

    // MARK: 3. booking date year rule

    @Test func decemberValueJanuaryBookingRollsForward() throws {
        let e = try onlyEntry(single([":61:2612310102C1,00NTRFNONREF"], closing: "C261231EUR1,00"))
        equal(e.valueDate, day(2026, 12, 31))
        equal(e.bookingDate, day(2027, 1, 2))
    }

    @Test func januaryValueDecemberBookingRollsBack() throws {
        let e = try onlyEntry(single([":61:2701021231C1,00NTRFNONREF"], closing: "C270102EUR1,00"))
        equal(e.valueDate, day(2027, 1, 2))
        equal(e.bookingDate, day(2026, 12, 31))
    }

    /// Banks may send a whole year as one statement, so the closing date says nothing about an entry's year.
    @Test func aLongStatementKeepsEachEntrysOwnYear() throws {
        let lines = single([":61:2512301231C1,00NTRFNONREF", ":61:2512310102C1,00NTRFNONREF", ":61:2603020301C1,00NTRFNONREF",
                            ":61:2606150615C1,00NTRFNONREF", ":61:260620C1,00NTRFNONREF", ":61:2612221222C1,00NTRFNONREF"],
                           closing: "C261223EUR6,00")
        #expect(try MT940.parse(file(lines))[0].entries.map(\.bookingDate)
            == [day(2025, 12, 31), day(2026, 1, 2), day(2026, 3, 1), day(2026, 6, 15), day(2026, 6, 20), day(2026, 12, 22)])
    }

    @Test func ordinaryBookingDateTakesTheValueYear() throws {
        let e = try onlyEntry(single([":61:2606150615C1,00NTRFNONREF"], closing: "C260615EUR1,00"))
        equal(e.bookingDate, day(2026, 6, 15))
    }

    /// Not the closing date: that is the day of the request, so a repeated fetch would move the booking.
    @Test func missingBookingDateUsesTheValueDate() throws {
        let e = try onlyEntry(single([":61:261231C1,00NTRFNONREF"], closing: "C270102EUR1,00"))
        equal(e.valueDate, day(2026, 12, 31))
        equal(e.bookingDate, day(2026, 12, 31))
    }

    @Test func intermediateClosingAllowsABookingInTheNextYear() throws {
        let lines = [":20:SNTLREF", account, ":28C:0/1", ":60F:C261229EUR0,00",
                     ":61:2612310102C1,00NTRFNONREF", ":62M:C261231EUR1,00", "-"]
        let e = try MT940.parse(file(lines))[0].entries[0]
        equal(e.bookingDate, day(2027, 1, 2))
    }

    @Test func sixDigitYearsUseTheCenturyRule() throws {
        let nineties = try onlyEntry(single([":61:9912311231C1,00NTRFNONREF"], closing: "C991231EUR1,00"))
        equal(nineties.valueDate, day(1999, 12, 31))
        equal(nineties.bookingDate, day(1999, 12, 31))

        // 00 maps to 2000 and a December booking date is the closest to the value date in 1999.
        let turn = try onlyEntry(single([":61:0001021231C1,00NTRFNONREF"], closing: "C000102EUR1,00"))
        equal(turn.valueDate, day(2000, 1, 2))
        equal(turn.bookingDate, day(1999, 12, 31))
    }

    @Test func centuryRuleBoundaryAt79And80() throws {
        let late = try MT940.parse(file(single([], closing: "C791231EUR0,00")))
        equal(late[0].closingDate, day(2079, 12, 31))
        let early = try MT940.parse(file(single([], closing: "C801231EUR0,00")))
        equal(early[0].closingDate, day(1980, 12, 31))
    }

    // MARK: 4. line endings, continuation, :61: shape

    @Test func lfOnlyInputGivesTheSameModelAsCRLF() throws {
        let crlf = try MT940.parse(file(twoStatementLines))
        let lf = try MT940.parse(file(twoStatementLines, eol: "\n"))
        equal(lf, crlf)
    }

    @Test func mixedLineEndingsAreTolerated() throws {
        var text = ""
        for (index, line) in twoStatementLines.enumerated() {
            text += line + (index % 2 == 0 ? "\r\n" : "\n")
        }
        equal(try MT940.parse(latin1(text)), try MT940.parse(file(twoStatementLines)))
    }

    @Test func latin1BytesAreMappedLosslessly() throws {
        let lines = single([":61:261230C1,00NTRFNONREF", ":86:166?32SNTL\u{E4}\u{F6}\u{FC}\u{DF}\u{FF}"],
                           closing: "C261230EUR1,00")
        let e = try onlyEntry(lines)
        #expect(e.counterpartyName == "SNTL\u{E4}\u{F6}\u{FC}\u{DF}\u{FF}")
    }

    @Test func continuationLinesOf86AreJoinedWithoutSeparator() throws {
        let e = try onlyEntry(single([
            ":61:261230C1,00NTRFNONREF",
            ":86:166?00SNTLBOOK?20SNTL Mie",
            "te Nov",
            "ember?32SNTLNA",
            "ME",
        ], closing: "C261230EUR1,00"))
        #expect(e.bookingText == "SNTLBOOK")
        #expect(e.purpose == "SNTL Miete November")
        #expect(e.counterpartyName == "SNTLNAME")
    }

    @Test func bankReferenceIsOptional() throws {
        let lines = [":61:261230C1,00NTRFSNTLCUST1//SNTLBANK1", ":61:261230C1,00NTRFSNTLCUST2"]
        let entries = try MT940.parse(file(single(lines, closing: "C261230EUR2,00")))[0].entries
        #expect(entries.map(\.customerReference) == ["SNTLCUST1", "SNTLCUST2"])
        #expect(entries.map(\.bankReference) == ["SNTLBANK1", nil])
    }

    @Test func supplementaryLineIsNotPartOfTheReferences() throws {
        let entries = try MT940.parse(file(single([
            ":61:261230D424242,42NTRFSNTLCUST1//SNTLBANK1",
            "/OCMT/EUR424242,42/",
            ":86:166?20SNTLPURP1",
            ":61:261230D1,00NTRFSNTLCUST2",
            "/CHGS/EUR1,00/",
        ], closing: "D261230EUR424243,42")))[0].entries
        #expect(entries.count == 2)
        #expect(entries[0].customerReference == "SNTLCUST1")
        #expect(entries[0].bankReference == "SNTLBANK1")
        equal(entries[0].amount, dec("-424242.42"))
        #expect(entries[0].purpose == "SNTLPURP1")
        #expect(entries[1].customerReference == "SNTLCUST2")
        #expect(entries[1].bankReference == nil)
        #expect(entries[1].purpose == nil)
    }

    @Test func entriesKeepTheirOwn86() throws {
        let entries = try MT940.parse(file(single([
            ":61:261230C1,00NTRFNONREF", ":86:166?20SNTLONE",
            ":61:261230C1,00NTRFNONREF", ":86:166?20SNTLTWO",
        ], closing: "C261230EUR2,00")))[0].entries
        #expect(entries.map(\.purpose) == ["SNTLONE", "SNTLTWO"])
    }

    // MARK: 5. :86:

    @Test func structuredSubfieldsMapToEntryFields() throws {
        let e = try onlyEntry(single([
            ":61:261230C1,00NTRFNONREF",
            ":86:166?00SNTLBOOKTXT?10SNTLJRNL?20SNTLPA?21SNTLPB?22SNTLPC?23SNTLPD?24SNTLPE",
            "?25SNTLPF?26SNTLPG?27SNTLPH?28SNTLPI?29SNTLPJ?30SNTLBIC00?31DE00123456781234567890",
            "?32SNTLNAME1?33SNTLNAME2?34000?60SNTLPK?61SNTLPL?62SNTLPM?63SNTLPN",
        ], closing: "C261230EUR1,00"))
        #expect(e.gvc == "166")
        #expect(e.bookingText == "SNTLBOOKTXT")
        #expect(e.purpose == "SNTLPASNTLPBSNTLPCSNTLPDSNTLPESNTLPFSNTLPGSNTLPHSNTLPISNTLPJSNTLPKSNTLPLSNTLPMSNTLPN")
        #expect(e.counterpartyBIC == "SNTLBIC00")
        #expect(e.counterpartyIBAN == "DE00123456781234567890")
        #expect(e.counterpartyName == "SNTLNAME1SNTLNAME2")
    }

    @Test func subfieldsMayAppearInAnyOrder() throws {
        let e = try onlyEntry(single([
            ":61:261230C1,00NTRFNONREF",
            ":86:051?33SNTLN2?31DE00123456781234567890?21SNTLP2?20SNTLP1?32SNTLN1?00SNTLBT",
        ], closing: "C261230EUR1,00"))
        #expect(e.gvc == "051")
        #expect(e.counterpartyName == "SNTLN1SNTLN2")
        #expect(e.purpose == "SNTLP1SNTLP2")
        #expect(e.bookingText == "SNTLBT")
    }

    @Test func sepaIdentifiersAreSplitAndPurposeIsSVWZ() throws {
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:166?00SNTLBOOK?20EREF+SNTLE2E0001?21KREF+SNTLKREF01?22MREF+SNTLMANDATE0001",
            "?23CRED+DE98ZZZ09999999999?24SVWZ+SNTLREMIT?25ABWA+SNTLOTHER?30SNTLBIC00",
            "?31DE00123456781234567890?32SNTLNAME",
        ], closing: "D261230EUR1,00"))
        #expect(e.endToEndReference == "SNTLE2E0001")
        #expect(e.mandateReference == "SNTLMANDATE0001")
        #expect(e.creditorID == "DE98ZZZ09999999999")
        #expect(e.purpose == "SNTLREMIT")
        #expect(e.counterpartyIBAN == "DE00123456781234567890")
        #expect(e.counterpartyBIC == "SNTLBIC00")
        #expect(e.counterpartyName == "SNTLNAME")
    }

    @Test func everySepaIdentifierEndsThePrecedingValue() throws {
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:105?20EREF+SNTLE2E?21COAM+1,50?22MREF+SNTLMAN?23OAMT+2,50?24CRED+SNTLCRED",
            "?25IBAN+DE00123456781234567890?26SVWZ+SNTLREMIT?27ABWE+SNTLULTIMATE?28DEBT+SNTLDEBT",
            "?29BIC+SNTLBIC00",
        ], closing: "D261230EUR1,00"))
        #expect(e.endToEndReference == "SNTLE2E")
        #expect(e.mandateReference == "SNTLMAN")
        #expect(e.creditorID == "SNTLCRED")
        #expect(e.purpose == "SNTLREMIT")
    }

    @Test(arguments: ["KREF+", "DEBT+", "COAM+", "OAMT+", "ABWA+", "ABWE+", "IBAN+", "BIC+"])
    func everyUnexposedIdentifierEndsThePurpose(_ identifier: String) throws {
        // Review nit: each identifier kontor does not expose must still end the value before it.
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:105?20SVWZ+SNTLREMIT?21\(identifier)SNTLX",
        ], closing: "D261230EUR1,00"))
        #expect(e.purpose == "SNTLREMIT")
    }

    @Test func identifierContinuedAcrossSubfieldsIsReassembled() throws {
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:166?20EREF+SNTLE2E?21OVERFLOW?22MREF+SNTLMAN?23DATE?24CRED+SNTLCRED?25ID",
            "?26SVWZ+SNTLA?27SNTLB?28SNTLC?29SNTLD?60SNTLE?61SNTLF?62ABWA+SNTLX",
        ], closing: "D261230EUR1,00"))
        #expect(e.endToEndReference == "SNTLE2EOVERFLOW")
        #expect(e.mandateReference == "SNTLMANDATE")
        #expect(e.creditorID == "SNTLCREDID")
        #expect(e.purpose == "SNTLASNTLBSNTLCSNTLDSNTLESNTLF")
    }

    @Test func identifierContinuedInsideALineBreakIsReassembled() throws {
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:166?20EREF+SNTLE2",
            "E?21OVER?22SVWZ+SNTLA",
            "B?23CD",
        ], closing: "D261230EUR1,00"))
        #expect(e.endToEndReference == "SNTLE2EOVER")
        #expect(e.purpose == "SNTLABCD")
    }

    @Test func kreferenceInStructured86DoesNotLeakIntoPurposeOrOtherIdentifiers() throws {
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:166?20EREF+SNTLE2E?21KREF+SNTLKREF01?22SVWZ+SNTLREMIT",
        ], closing: "D261230EUR1,00"))
        #expect(e.endToEndReference == "SNTLE2E")
        #expect(e.mandateReference == nil)
        #expect(e.creditorID == nil)
        #expect(e.purpose == "SNTLREMIT")
    }

    @Test func withoutSVWZPurposeIsTheJoinedPlainPurpose() throws {
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:166?20SNTLP1?21SNTLP2?22SNTLP3",
        ], closing: "D261230EUR1,00"))
        #expect(e.purpose == "SNTLP1SNTLP2SNTLP3")
        #expect(e.endToEndReference == nil)
    }

    @Test func unstructured86IsPurposeOnly() throws {
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:SNTL FREE TEXT ONE",
            "SNTL FREE TEXT TWO",
        ], closing: "D261230EUR1,00"))
        #expect(e.purpose == "SNTL FREE TEXT ONESNTL FREE TEXT TWO")
        #expect(e.gvc == nil)
        #expect(e.bookingText == nil)
        #expect(e.counterpartyName == nil)
        #expect(e.counterpartyIBAN == nil)
        #expect(e.counterpartyBIC == nil)
        #expect(e.endToEndReference == nil)
    }

    @Test func digitsWithoutQuestionMarkAtPositionFourStayUnstructured() throws {
        let e = try onlyEntry(single([
            ":61:261230D1,00NTRFNONREF",
            ":86:166 SNTL ?20NOT A SUBFIELD",
        ], closing: "D261230EUR1,00"))
        #expect(e.gvc == nil)
        #expect(e.purpose == "166 SNTL ?20NOT A SUBFIELD")
    }

    // MARK: 6. malformed input and error privacy

    private func lineNumber(of line: String, in lines: [String]) -> Int {
        guard let index = lines.firstIndex(of: line) else { fatalError("fixture line missing") }
        return index + 1
    }

    @Test(arguments: [
        ":61:261230C1,00",                   // truncated after the amount
        ":61:2612",                          // truncated inside the value date
        ":61:261230",                        // no mark
        ":61:261230C1,00N",                  // truncated transaction code
        ":61:261230C1,00NTR",                // truncated transaction code
        ":61:261230C100NTRFSNTLCUST",        // amount without the mandatory comma
        ":61:261230X1,00NTRFSNTLCUST",       // unknown mark
        ":61:261330C1,00NTRFSNTLCUST",       // month 13
        ":61:261230C1,00XTRFSNTLCUST",       // transaction code does not start with N
        ":61:",                              // empty
    ])
    func malformed61IsReportedWithLineAndTag(bad: String) {
        let lines = single([bad], closing: "C261230EUR1,00")
        #expect(parseError(file(lines)) == .malformed(statement: 0, line: lineNumber(of: bad, in: lines), tag: ":61:"))
    }

    @Test func malformedEntryInSecondStatementReportsStatementIndexAndLine() {
        var lines = twoStatementLines
        let good = ":61:2612311231D0,42NCHGSNTLCUSTB"
        let bad = ":61:2612311231D0,42"
        lines[lines.firstIndex(of: good)!] = bad
        #expect(parseError(file(lines)) == .malformed(statement: 1, line: lineNumber(of: bad, in: lines), tag: ":61:"))
    }

    @Test func truncatedFinalLineWithoutNewlineIsMalformed() {
        let data = latin1(":20:SNTLREF\r\n\(account)\r\n:28C:0/1\r\n:60F:C261229EUR0,00\r\n:61:261230C1,")
        #expect(parseError(data) == .malformed(statement: 0, line: 5, tag: ":61:"))
    }

    @Test func errorsNeverContainFieldContent() {
        let secretLine = ":61:261230C1,00SNTLSECRET"          // missing N
        let lines = single([secretLine], closing: "C261230EUR1,00")
        let malformed = parseError(file(lines))
        var mismatchLines = markLines
        mismatchLines[1] = ":61:261230D1,11NTRFSNTLC2"
        let mismatch = parseError(file(single(mismatchLines, closing: "C261230EUR424242,10")))
        let tooLarge = parseError(Data(repeating: 0x41, count: 64 * 1024 * 1024 + 1))
        #expect(malformed != nil && mismatch != nil && tooLarge != nil)
        for error in [malformed, mismatch, tooLarge].compactMap({ $0 }) {
            let rendered = [
                String(describing: error), String(reflecting: error),
                "\(error)", error.localizedDescription,
            ]
            for text in rendered {
                for forbidden in ["SNTL", "424242", "1234567890", "12345678", "EUR"] {
                    #expect(!text.contains(forbidden), "error text leaked field content")
                }
            }
        }
    }

    @Test func malformedDescriptionUsesOnlyTagFromTheFixedSet() {
        let bad = ":61:261230C1,00"
        let error = parseError(file(single([bad], closing: "C261230EUR1,00")))
        #expect(error == .malformed(statement: 0, line: 5, tag: ":61:"))
        let text = error.map { String(describing: $0) } ?? ""
        #expect(text.contains("61"))
    }

    @Test func entryAndStatementDescriptionsAreRedacted() throws {
        let statements = try MT940.parse(file(twoStatementLines))
        let statement = statements[0]
        let entry = statement.entries[0]
        for text in [String(describing: statement), String(reflecting: statement),
                     String(describing: entry), String(reflecting: entry), "\(entry)"] {
            #expect(text.hasSuffix("(<redacted>)"), "description not redacted")
            for forbidden in ["SNTL", "424242", "1234567890", "EUR"] {
                #expect(!text.contains(forbidden), "description leaked field content")
            }
        }
        #expect(Mirror(reflecting: statement).children.isEmpty)
        #expect(Mirror(reflecting: entry).children.isEmpty)
    }

    // MARK: 7. caps

    private func manyEntries(_ count: Int) -> Data {
        // Each entry is C0,01, so the closing balance is count / 100.
        let cents = count
        let closing = "\(cents / 100),\(String(format: "%02d", cents % 100))"
        var text = ":20:SNTLREF\r\n\(account)\r\n:28C:0/1\r\n:60F:C261229EUR0,00\r\n"
        text.reserveCapacity(count * 34 + 200)
        for _ in 0..<count { text += ":61:261230C0,01NTRFSNTLX\r\n" }
        text += ":62F:C261230EUR\(closing)\r\n-\r\n"
        return latin1(text)
    }

    @Test func exactlyOneHundredThousandEntriesAreAccepted() throws {
        let statements = try MT940.parse(manyEntries(100_000))
        #expect(statements.count == 1)
        #expect(statements[0].entries.count == 100_000)
    }

    @Test func moreThanOneHundredThousandEntriesAreTooLarge() {
        #expect(parseError(manyEntries(100_001)) == .tooLarge)
    }

    @Test func inputOver64MiBIsTooLarge() {
        #expect(parseError(Data(repeating: 0x20, count: 64 * 1024 * 1024 + 1)) == .tooLarge)
    }
}
