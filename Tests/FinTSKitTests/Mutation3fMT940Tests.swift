// Written from the FinTS 4.1 Finanzdatenformate MT940 layouts (DF pp.111-114, pp.191-230) and the kontor design
// notes; not derived from any other MT940 or FinTS implementation. All data is synthetic.
import Foundation
import Testing
import FinTSKit

/// Gaps found by mutation testing `MT940.swift`; each test pins behaviour the PR 3f contract or the DF requires.
struct Mutation3fMT940Tests {
    private static let fixedTags: Set = [":20:", ":21:", ":25:", ":28C:", ":60F:", ":60M:", ":61:", ":86:",
                                         ":62F:", ":62M:", ":64:", ":65:", "-"]
    private let head = [":20:SNTLREF", ":25:12345678/1234567890", ":28C:0/1", ":60F:C261229EUR0,00"]

    private func latin1(_ text: String) -> Data { Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }) }
    private func file(_ lines: [String]) -> Data { latin1(lines.map { $0 + "\r\n" }.joined()) }
    private func statement(_ body: [String], closing: String = "C261230EUR0,00") -> [String] {
        head + body + [":62F:\(closing)", "-"]
    }
    private func parseError(_ data: Data) -> MT940Error? {
        do { _ = try MT940.parse(data); return nil } catch { return error }
    }
    private func parseError(_ lines: [String]) -> MT940Error? { parseError(file(lines)) }
    private func entry(_ body: [String], closing: String) throws -> MT940.Entry {
        let statements = try MT940.parse(file(statement(body, closing: closing)))
        try #require(statements.count == 1 && statements[0].entries.count == 1)
        return statements[0].entries[0]
    }
    /// `.malformed` at the 1-based line holding `line`, statement 0.
    private func malformedAt(_ line: String, in lines: [String], _ tag: String) -> MT940Error {
        .malformed(statement: 0, line: (lines.firstIndex(of: line) ?? -2) + 1, tag: tag)
    }
    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> FinTSDate {
        try FinTSDate(year: year, month: month, day: day)
    }

    // MARK: caps

    @Test func inputOfExactly64MiBIsNotTooLarge() {
        let error = parseError(Data(repeating: 0x20, count: 64 * 1024 * 1024))
        #expect(error != nil && error != .tooLarge)
    }

    private func entries(_ count: Int, withDetails: Bool = false) -> String {
        let line = ":61:261230C0,01NTRFNONREF\r\n" + (withDetails ? ":86:SNTLX\r\n" : "")
        return String(repeating: line, count: count)
    }
    private func statementText(_ count: Int, withDetails: Bool = false) -> String {
        let closing = "\(count / 100),\(String(format: "%02d", count % 100))"
        return head.map { $0 + "\r\n" }.joined() + entries(count, withDetails: withDetails)
            + ":62F:C261230EUR\(closing)\r\n-\r\n"
    }

    @Test func entryCapCountsEntriesAcrossTheWholeInput() {
        #expect(parseError(latin1(statementText(50_001) + statementText(50_000))) == .tooLarge)
    }

    @Test func entryCapCountsEntriesNotDetailFields() throws {
        let statements = try MT940.parse(latin1(statementText(60_000, withDetails: true)))
        #expect(statements.first?.entries.count == 60_000)
    }

    // MARK: lines, terminator, continuation (DF p111: content never starts a line with ":" or "-")

    /// DF p113 forbids these line starts, but banks wrap the payer's text wherever it falls.
    @Test(arguments: ["-SNTL TWO", ":SNTL TWO", "-", ":8:SNTL"])
    func aWrappedDescriptionLineMayStartWithADashOrColon(line: String) throws {
        let entries = [":61:261230C1,00NTRFNONREF", ":86:SNTL ONE", line, ":61:261230C2,00NTRFNONREF", ":86:SNTL NEXT"]
        let parsed = try MT940.parse(file(statement(entries, closing: "C261230EUR3,00")))
        #expect(parsed.first?.entries.map(\.purpose) == ["SNTL ONE" + line, "SNTL NEXT"])
    }

    @Test(arguments: ["-SNTL", ":SNTL"]) func otherFieldsStillRefuseSuchLines(line: String) {
        let lines = statement([":61:261230C0,00NTRFNONREF", line])
        #expect(parseError(lines) == malformedAt(line, in: lines, ":61:"))
    }

    /// Text swallowing a broken entry must not pass: the amounts no longer add up.
    @Test func anEntryLostInTextFailsTheBalanceCheck() {
        let lines = statement([":61:261230C1,00NTRFNONREF", ":86:SNTL", ":61261230C2,00NTRFNONREF"], closing: "C261230EUR3,00")
        #expect(parseError(lines) == .balanceMismatch(statement: 0))
    }

    @Test func onlyABareDashTerminatesAStatement() {
        let lines = head + [":62F:C261230EUR0,00", "-SNTL"]
        #expect(parseError(lines) == malformedAt("-SNTL", in: lines, ":62F:"))
    }

    @Test func entryHasAtMostOneSupplementaryLine() {
        let lines = statement([":61:261230D1,00NTRFNONREF", "/OCMT/EUR1,00/", "/CHGS/EUR0,10/"], closing: "D261230EUR1,00")
        #expect(parseError(lines) == malformedAt("/CHGS/EUR0,10/", in: lines, ":61:"))
    }

    @Test func singleLineFieldRejectsAContinuationLine() {
        let lines = [":20:SNTLREF", "SNTLMORE"] + Array(statement([]).dropFirst())
        #expect(parseError(lines) == .malformed(statement: 0, line: 2, tag: ":20:"))
    }

    @Test func unknownTagIsMalformedAtItsLineWithATagFromTheFixedSet() throws {
        for lines in [[":99:SNTL"] + statement([]), [":20:SNTLREF", ":99:SNTL"] + Array(statement([]).dropFirst())] {
            let error = try #require(parseError(lines))
            guard case .malformed(let index, let line, let tag) = error else {
                Issue.record("expected .malformed"); continue
            }
            #expect(index == 0 && line == lines.firstIndex(of: ":99:SNTL")! + 1)
            #expect(Self.fixedTags.contains(tag))
        }
    }

    // MARK: field order (DF p213, p215-217)

    @Test func entryBeforeTheOpeningBalanceIsMalformed() {
        let lines = Array(head.dropLast()) + [":61:261230C0,00NTRFNONREF", ":62F:C261230EUR0,00", "-"]
        #expect(parseError(lines) == malformedAt(":61:261230C0,00NTRFNONREF", in: lines, ":61:"))
    }

    @Test func closingWithoutOpeningIsMalformed() {
        let lines = Array(head.dropLast()) + [":62F:C261230EUR0,00", "-"]
        #expect(parseError(lines) == malformedAt(":62F:C261230EUR0,00", in: lines, ":62F:"))
        // A later statement must not inherit the previous statement's opening balance.
        let second = [":20:SNTLREF2", ":25:12345678/1234567890", ":28C:0/2", ":62F:C261231EUR0,00", "-"]
        #expect(parseError(statement([]) + second) == .malformed(statement: 1, line: 10, tag: ":62F:"))
    }

    @Test func statementNumberBeforeTheAccountIsMalformed() {
        let lines = [":20:SNTLREF", ":28C:0/1", ":25:12345678/1234567890", ":60F:C261229EUR0,00", ":62F:C261230EUR0,00", "-"]
        #expect(parseError(lines) == .malformed(statement: 0, line: 2, tag: ":28C:"))
    }

    @Test func entryAfterTheClosingBalanceIsMalformed() {
        let late = ":61:261230C0,00NTRFNONREF"
        let lines = head + [":62F:C261230EUR0,00", ":86:SNTL", late, "-"]
        #expect(parseError(lines) == malformedAt(late, in: lines, ":61:"))
    }

    @Test func secondDetailFieldForOneEntryIsMalformed() {
        let lines = statement([":61:261230C0,00NTRFNONREF", ":86:SNTL ONE", ":86:SNTL TWO"])
        #expect(parseError(lines) == malformedAt(":86:SNTL TWO", in: lines, ":86:"))
    }

    @Test func optionalFieldsInTheirPlacesAreAccepted() throws {
        let entry = [":61:261230C1,00NTRFNONREF", ":86:SNTL OWN", ":62F:C261230EUR1,00"]
        let related = [":20:SNTLREF", ":21:SNTLRELATED"] + head.dropFirst() + entry + [":64:C261230EUR1,00", ":86:SNTL STATEMENT", "-"]
        let repeated = head + entry + [":65:C261231EUR1,00", ":65:C270101EUR1,00", "-"]
        for lines in [related, repeated] {
            let statements = try MT940.parse(file(lines))
            #expect(statements.count == 1 && statements[0].entries.map(\.purpose) == ["SNTL OWN"])
        }
    }

    @Test func statementLevelDetailsDoNotChangeTheLastEntry() throws {
        let lines = statement([":61:261230C1,00NTRFNONREF", ":86:166?20SNTLOWN"], closing: "C261230EUR1,00")
        let withTrailer = Array(lines.dropLast()) + [":86:SNTLTRAILER", "-"]
        let entries = try MT940.parse(file(withTrailer))[0].entries
        #expect(entries.map(\.purpose) == ["SNTLOWN"] && entries.map(\.gvc) == ["166"])
    }

    // MARK: header fields (DF p213-214)

    @Test(arguments: [":20:", ":21:", ":25:", ":28C:", ":28C:SNTL", ":28C:1/", ":28C:1/2X", ":28C:/1"])
    func emptyOrMalformedHeaderFieldIsMalformed(bad: String) {
        let tag = String(bad.prefix(through: bad.dropFirst().firstIndex(of: ":")!))
        var lines = statement([])
        switch tag {
        case ":20:": lines[0] = bad
        case ":21:": lines.insert(bad, at: 1)
        case ":25:": lines[1] = bad
        default: lines[2] = bad
        }
        #expect(parseError(lines) == malformedAt(bad, in: lines, tag))
    }

    // MARK: balances (DF p192, p214-217)

    @Test func firstStatementOpeningDateMayBeASingleZero() throws {
        var lines = statement([])
        lines[3] = ":60F:C0EUR0,00"
        #expect(try MT940.parse(file(lines)).count == 1)
    }

    @Test(arguments: [
        ":60F:X261229EUR0,00", ":60F:C12EUR0,00", ":60F:C261332EUR0,00", ":60F:C261229eur0,00", ":60F:C261229EUR0,00SNTL",
        ":62F:X261230EUR0,00", ":62F:C000000EUR0,00", ":62F:C0EUR0,00", ":62F:C261230USD0,00", ":62F:C261230EUR0,00SNTL",
        ":64:SNTL", ":64:C261230USD0,00", ":65:C261231USD0,00",
    ])
    func malformedOrForeignCurrencyBalanceIsMalformed(bad: String) {
        let tag = String(bad.prefix(through: bad.dropFirst().firstIndex(of: ":")!))
        var lines = statement([])
        switch tag {
        case ":60F:": lines[3] = bad
        case ":62F:": lines[4] = bad
        default: lines.insert(bad, at: 5)
        }
        #expect(parseError(lines) == malformedAt(bad, in: lines, tag))
    }

    // MARK: amounts (DF p112: `d` has an integer digit and a mandatory comma, at most 15 characters)

    @Test func amountOfFifteenCharactersIsAccepted() throws {
        let value = try entry([":61:261230C4242424242424,2NTRFNONREF"], closing: "C261230EUR4242424242424,2")
        #expect(value.amount == Decimal(string: "4242424242424.2", locale: Locale(identifier: "en_US_POSIX")))
    }

    @Test(arguments: [":61:261230C42424242424242,4NTRFNONREF", ":61:261230C,42NTRFNONREF"])
    func amountOverFifteenCharactersOrWithoutIntegerDigitIsMalformed(bad: String) {
        let lines = statement([bad])
        #expect(parseError(lines) == malformedAt(bad, in: lines, ":61:"))
    }

    // MARK: booking-date year: the candidate closest to the value date

    @Test func bookingYearIsTheCandidateClosestToTheValueDate() throws {
        let lines = statement([":61:2701010702C1,00NTRFNONREF", ":61:2701010703C1,00NTRFNONREF"],
                              closing: "C270101EUR2,00")
        let entries = try MT940.parse(file(lines))[0].entries
        // 2027-07-02 is 182 days after 2027-01-01 (2026-07-02 is 183 before); 2026-07-03 is 182 before.
        #expect(entries.map(\.bookingDate) == [try date(2027, 7, 2), try date(2026, 7, 3)])
    }

    @Test func bookingDateWithoutAValidYearIsMalformedAtItsEntry() {
        let bad = ":61:2612300230C1,00NTRFNONREF"
        let lines = statement([bad], closing: "C261230EUR1,00")
        #expect(parseError(lines) == malformedAt(bad, in: lines, ":61:"))
    }

    // MARK: :61: (DF p215)

    @Test func currencyLetterMustMatchTheAccountCurrency() {
        let bad = ":61:261230CX1,00NTRFNONREF"
        let lines = statement([bad], closing: "C261230EUR1,00")
        #expect(parseError(lines) == malformedAt(bad, in: lines, ":61:"))
    }

    @Test func transactionCodeIsThreeLettersOrDigits() throws {
        #expect(try entry([":61:261230C1,00N051NONREF"], closing: "C261230EUR1,00").transactionCode == "N051")
        let bad = ":61:261230C1,00NTR-SNTLREF"
        let lines = statement([bad], closing: "C261230EUR1,00")
        #expect(parseError(lines) == malformedAt(bad, in: lines, ":61:"))
    }

    @Test(arguments: [":61:261230C1,00NTRF", ":61:261230C1,00NTRF//SNTLBANK"])
    func missingCustomerReferenceIsMalformed(bad: String) {
        let lines = statement([bad], closing: "C261230EUR1,00")
        #expect(parseError(lines) == malformedAt(bad, in: lines, ":61:"))
    }

    @Test func referenceIsSplitAtTheFirstDoubleSlashOnly() throws {
        let value = try entry([":61:261230C1,00NTRFSNTL/REF//SNTL//BANK"], closing: "C261230EUR1,00")
        #expect(value.customerReference == "SNTL/REF" && value.bankReference == "SNTL//BANK")
    }

    @Test(arguments: [":61:261230C1,00NTRFSNTLREF/", ":61:261230C1,00NTRFSNTLREF//"])
    func trailingSlashesNeverYieldAnEmptyBankReference(line: String) {
        let lines = statement([line], closing: "C261230EUR1,00")
        do {
            let value = try MT940.parse(file(lines))[0].entries[0]
            #expect(value.bankReference == nil)
        } catch {
            #expect(error == malformedAt(line, in: lines, ":61:"))
        }
    }

    // MARK: :86: (DF p220-221)

    /// A `?` that starts no unused subfield is what the payer typed; it stays in the field it stands in.
    @Test(arguments: [("166?", "166?"), ("166?2", "166?2"), ("166?11SNTL", "166?11SNTL"),
                      ("166?20SNTL?99SNTL", "SNTL?99SNTL"), ("166?20SNTLA?20SNTLB", "SNTLA?20SNTLB"),
                      ("166?20SVWZ+SNTL ok? ja?21 und?", "SNTL ok? ja und?"),
                      ("166?20SVWZ+SNTLA?21SVWZ+SNTLB", "SNTLASVWZ+SNTLB")])
    func questionMarksAndRepeatedKeysAreText(content: String, purpose: String) throws {
        let value = try entry([":61:261230C1,00NTRFNONREF", ":86:" + content], closing: "C261230EUR1,00")
        #expect(value.purpose == purpose)
    }

    @Test func repeatedNamesAndReferencesKeepTheirText() throws {
        let value = try entry([":61:261230C1,00NTRFNONREF", ":86:166?20EREF+SNTLA?21EREF+SNTLB?32SNTLC?32SNTLD"],
                              closing: "C261230EUR1,00")
        #expect(value.endToEndReference == "SNTLAEREF+SNTLB" && value.counterpartyName == "SNTLC?32SNTLD")
    }

    @Test func twoDigitsThenQuestionMarkStayUnstructured() throws {
        let value = try entry([":61:261230C1,00NTRFNONREF", ":86:16A?20SNTL"], closing: "C261230EUR1,00")
        #expect(value.gvc == nil && value.purpose == "16A?20SNTL")
    }

    @Test func identifierSplitsOnlyAtTheStartOfASubfield() throws {
        let value = try entry([":61:261230C1,00NTRFNONREF", ":86:166?20SVWZ+SNTL A?21SNTL EREF+B"],
                              closing: "C261230EUR1,00")
        #expect(value.purpose == "SNTL ASNTL EREF+B" && value.endToEndReference == nil)
    }

    @Test func debtorIdentifierIsNeitherPurposeNorCreditorID() throws {
        let value = try entry([":61:261230C1,00NTRFNONREF", ":86:166?20SVWZ+SNTLP?21DEBT+SNTLD"],
                              closing: "C261230EUR1,00")
        #expect(value.purpose == "SNTLP" && value.creditorID == nil)
    }

    @Test func absentSubfieldsAreNil() throws {
        let value = try entry([":61:261230C1,00NTRFNONREF", ":86:166?00?20SNTLP"], closing: "C261230EUR1,00")
        #expect(value.purpose == "SNTLP" && value.bookingText == nil && value.counterpartyName == nil)
        #expect(value.counterpartyIBAN == nil && value.counterpartyBIC == nil && value.endToEndReference == nil)
        #expect(value.mandateReference == nil && value.creditorID == nil)
    }

    @Test func everyLatin1ByteIsMappedLosslessly() throws {
        let bytes = (UInt8(0x01)...UInt8(0xFF)).filter { $0 != 0x0A && $0 != 0x0D }
        var data = file(Array(head) + [":61:261230C1,00NTRFNONREF"])
        data.append(contentsOf: Array(":86:SNTL".utf8) + bytes + [0x0D, 0x0A])
        data.append(file([":62F:C261230EUR1,00", "-"]))
        let purpose = try MT940.parse(data)[0].entries[0].purpose
        #expect(purpose == "SNTL" + String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) })))
    }

    // MARK: redaction

    @Test func errorDescriptionNeverRendersATagOutsideTheFixedSet() {
        let error = MT940Error.malformed(statement: 0, line: 1, tag: "SNTLSECRET")
        for text in [String(describing: error), String(reflecting: error)] { #expect(!text.contains("SNTL")) }
    }
}
