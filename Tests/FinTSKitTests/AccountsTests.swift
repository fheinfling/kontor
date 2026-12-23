// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Accounts, balances and statements against the scripted bank. Synthetic values only. Layouts: HIUPD #6 Formals E.3
/// p.88; HKSAL/HISAL #6 Messages pp.45-47; HKKAZ/HIKAZ #6 Messages pp.38-41.
struct AccountsTests {
    static func upd(_ number: String = "1234567890", type: String = "1", orders: [[String]] = [["HKSAL", "1"], ["HKKAZ", "1"]],
                    version: Int = 6) -> Segment {
        DFx.seg("HIUPD", version, [[number, "SUB", "280", DFx.bankCode], ["DE00123456781234567890"], ["C"], [type], ["EUR"],
                                   ["SNTL Owner"], [""], ["SNTL Giro"], [""]] + orders + [["{\"Ver\""]])
    }
    static func hisal(_ sign: String = "C", number: String = "1234567890", version: Int = 6) -> Segment {
        DFx.seg("HISAL", version, [[number, "SUB", "280", DFx.bankCode], ["SNTL Giro"], ["EUR"], [sign, "1234,56", "EUR", "20261223"]])
    }
    static func hikaz(_ text: String, version: Int = 6) -> Segment {
        Segment(id: "HIKAZ", number: 0, version: version, elements: [[.binary(Data(text.utf8))]])
    }
    /// One statement per call; it ends with the terminator but no line break.
    static func statement(_ opening: String, _ closing: String, day: String, amount: String) -> String {
        [":20:SNTL", ":25:12345678/1234567890", ":28C:1", ":60F:C261201EUR\(opening)",
         ":61:26\(day)\(day)C\(amount)NTRFNONREF", ":86:166?20SNTL", ":62F:C26\(day)EUR\(closing)", "-"].joined(separator: "\r\n")
    }
    private static func parameters() throws -> BankParameters {
        let methods = DFx.parameterSegments([DFx.decoupledMethod()])
        return try BankParameters(segments: methods + [
            DFx.seg("HISALS", 6, [["1"], ["1"], ["0"]]), DFx.seg("HIKAZS", 6, [["1"], ["1"], ["0"], ["360", "N", "N"]])])
    }
    private func open(_ steps: [FakeBank.Step]) async throws -> (PersonalDialog, Rig) { try await open([Self.upd()], steps) }
    private func open(_ upd: [Segment], _ steps: [FakeBank.Step]) async throws -> (PersonalDialog, Rig) {
        let rig = Rig([DFx.initStep(data: upd)] + steps)
        return (try #require(try await rig.open(Self.parameters()).value), rig)
    }
    private func failure<T>(_ body: () async throws(FinTSDialogError) -> T) async -> FinTSDialogError? {
        do { _ = try await body(); return nil } catch { return error }
    }

    @Test func accountsCarryOnlyWhatTheBankLists() async throws {
        let general = DFx.seg("HIUPD", 6, [[""], [""], ["C"], [""], [""], ["SNTL Owner"], [""], [""], [""], ["HKSAL", "1"]])
        let (dialog, _) = try await open([DFx.upd, general, Self.upd(), Self.upd("99", type: "30", orders: [["HKWPD", "1"]])], [])
        let accounts = try await dialog.accounts()
        #expect(accounts.map(\.number) == ["1234567890", "99"])
        #expect(accounts[0].subaccount == "SUB" && accounts[0].country == "280" && accounts[0].bankCode == DFx.bankCode)
        #expect(accounts[0].iban == "DE00123456781234567890" && accounts[0].type == 1 && accounts[0].currency == "EUR")
        #expect(accounts[0].productName == "SNTL Giro")
        #expect(accounts[0].allows(.balance) && accounts[0].allows(.statements))
        #expect(!accounts[1].allows(.balance) && !accounts[1].allows(.statements))
        #expect("\(accounts)" == "[FinTSAccount(<redacted>), FinTSAccount(<redacted>)]")
        #expect(dialog.statementDays == 360 && dialog.bankName == "Testbank")
    }

    @Test func anUnknownAccountListVersionIsRefused() async throws {
        let (dialog, _) = try await open([Self.upd(version: 5)], [])
        guard case .invalidResponse(.initialization, .unsupportedSegmentVersion)? = await failure({ () async throws(FinTSDialogError) in
            try await dialog.accounts() }) else { Issue.record("accepted"); return }
    }

    @Test(arguments: [("C", "1234.56"), ("D", "-1234.56")])
    func theBookedBalanceIsSigned(sign: String, expected: String) async throws {
        let (dialog, rig) = try await open([DFx.orderStep(data: [Self.hisal(sign)])])
        let balance = try await dialog.balance(of: try await dialog.accounts()[0])
        #expect(balance.amount == Decimal(string: expected) && balance.currency == "EUR")
        let sent = try #require(await rig.sent().last?.segment("HKSAL"))
        #expect(sent.version == 6)
        #expect(sent.elements == [["1234567890", "SUB", "280", DFx.bankCode].map(Field.text), [.text("N")]])
    }

    @Test(arguments: [[], [hisal("X")], [hisal(number: "42")], [hisal(version: 7)], [hisal(), hisal()]])
    func aBalanceThatIsNotThisAccountsIsRefused(data: [Segment]) async throws {
        let (dialog, _) = try await open([DFx.orderStep(data: data)])
        let account = try await dialog.accounts()[0]
        #expect(await failure { () async throws(FinTSDialogError) in try await dialog.balance(of: account) } != nil)
    }

    @Test func statementsAreJoinedAcrossSegmentsAndContinuations() async throws {
        let first = Self.statement("0,", "1,", day: "1201", amount: "1,"), second = Self.statement("1,", "3,", day: "1202", amount: "2,")
        let third = Self.statement("3,", "6,", day: "1203", amount: "3,")
        let cut = third.index(third.startIndex, offsetBy: 60)
        let (dialog, rig) = try await open([
            DFx.orderStep(id: "HKKAZ", data: [Self.hikaz(first), Self.hikaz(second), Self.hikaz(String(third[..<cut]))],
                          codes: [Code("3040", "x", ["SNTLNEXT"])]),
            DFx.orderStep(id: "HKKAZ", data: [Self.hikaz(String(third[cut...]))])])
        let account = try await dialog.accounts()[0]
        let statements = try await dialog.statements(of: account, since: try FinTSDate(year: 2026, month: 12, day: 1))
        #expect(statements.flatMap(\.entries).map(\.amount) == [1, 2, 3])
        let sent = await rig.sent().compactMap { $0.segment("HKKAZ") }
        let head = [["1234567890", "SUB", "280", DFx.bankCode].map(Field.text), [.text("N")], [.text("20261201")]]
        #expect(sent.map(\.version) == [6, 6])
        #expect(sent[0].elements == head)
        #expect(sent[1].elements == head + [[.text("")], [.text("")], [.text("SNTLNEXT")]])
    }

    @Test func noStartDateAsksForEverythingAndNoEntriesIsAnEmptyList() async throws {
        let (dialog, rig) = try await open([DFx.orderStep(id: "HKKAZ", data: [], codes: [Code("3010")])])
        #expect(try await dialog.statements(of: try await dialog.accounts()[0], since: nil).isEmpty)
        #expect(await rig.sent().last?.segment("HKKAZ")?.elements.count == 2)
    }

    @Test func missingDataARepeatedContinuationAndBrokenStatementsAreErrors() async throws {
        let again = DFx.orderStep(id: "HKKAZ", data: [Self.hikaz("")], codes: [Code("3040", "x", ["SNTLNEXT"])])
        let cases: [([FakeBank.Step], FinTSDialogError)] = [
            ([DFx.orderStep(id: "HKKAZ", data: [])], .unexpectedResponse(.order, .missingOrderData)),
            ([again, again], .unexpectedResponse(.order, .invalidContinuation)),
            ([DFx.orderStep(id: "HKKAZ", data: [Self.hikaz("SNTL")])],
             .invalidStatements(.malformed(statement: 0, line: 1, tag: ":20:"))),
        ]
        for (steps, expected) in cases {
            let (dialog, _) = try await open(steps)
            let account = try await dialog.accounts()[0]
            #expect(await failure { () async throws(FinTSDialogError) in try await dialog.statements(of: account, since: nil) } == expected)
        }
    }

    @Test func anOrderTheBankDoesNotOfferIsNotSent() async throws {
        let rig = Rig([DFx.initStep(data: [Self.upd()])])
        let dialog = try #require(try await rig.open(try DFx.decoupledBPD()).value)
        let account = try await dialog.accounts()[0]
        #expect(await failure { () async throws(FinTSDialogError) in try await dialog.balance(of: account) } == .orderNotOffered(.balance))
        #expect(await rig.counts().total == 1)
    }
}
