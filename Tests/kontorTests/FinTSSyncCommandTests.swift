import Foundation
import KontorCore
import Testing
@testable import FinTSKit
@testable import KontorApple
@testable import KontorCLI
@testable import KontorFinTS

/// `fints sync` from the PIN question to the stored rows, with a scripted bank. Synthetic values only.
@Suite struct FinTSSyncCommandTests {
    private static let pin = "SNTLPIN1", user = "SNTLUSER1", bankCode = "12345678"
    /// 2026-12-23, the day after the scripted booking.
    private static let now = Date(timeIntervalSince1970: 1_797_984_000)
    private static let url = URL(string: "https://fints.testbank.example/fints")!
    private static let login = StoredLogin(url: url, access: FinTSAccess(
        bankCode: bankCode, userID: user, customerID: user, securityFunction: 921, systemID: "SNTLSYS1"))

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.withLock { stored.append(line) } }
        var lines: [String] { lock.withLock { stored } }
    }

    /// Two accounts: a current account with one booking, and a depot that allows neither order.
    private actor Bank {
        let refuseStatements: Bool
        private(set) var orders: [Segment] = []
        private(set) var ends = 0
        init(refuseStatements: Bool = false) { self.refuseStatements = refuseStatements }

        func receive(_ body: Data) throws -> Data {
            let request = try FinTSMessage(parsing: FinTSHTTPBody.decode(body))
            let isPersonal = request.encryptionHeader != nil
            func number(_ id: String) -> Int? { request.segments.first { $0.id == id }?.number }
            func seg(_ id: String, _ version: Int, to reference: Int? = nil, _ elements: [[String]]) -> Segment {
                Segment(id: id, number: 0, version: version, reference: reference, elements: elements.map { $0.map(Field.text) })
            }
            let ok = seg("HIRMG", 2, [["0010", "", "ok"]]), account = ["1234567890", "", "280", "12345678"]
            let exempt = seg("HITAN", 7, to: number("HKTAN"), [["4"], [""], ["noref"], ["nochallenge"]])
            orders += request.segments.filter { ["HKSAL", "HKKAZ"].contains($0.id) }
            var segments: [Segment]
            if number("HKEND") != nil {
                if isPersonal { ends += 1 }
                segments = [seg("HIRMG", 2, [["0100", "", "Ende"]])]
            } else if !isPersonal {
                let method = ["921", "2", "TECH", "Decoupled", "", "TestApp", "", "", "", "32", "N", "2", "N", "0", "0",
                              "N", "N", "00", "0", "N", "", "30", "5", "2", "J", "J"]
                segments = [ok, seg("HIBPA", 3, [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"]]),
                            seg("HIPINS", 1, [["1"], ["1"], ["0"], ["5", "20", "6", "", "", "HKSAL", "J", "HKKAZ", "J"]]),
                            seg("HISALS", 6, [["1"], ["1"], ["0"]]),
                            seg("HIKAZS", 6, [["1"], ["1"], ["0"], ["360", "N", "N"]]),
                            seg("HITANS", 7, [["1"], ["1"], ["0"], ["N", "N", "1"] + method])]
            } else if number("HKSAL") != nil {
                segments = [ok, exempt, seg("HISAL", 6, to: number("HKSAL"), [
                    account, ["SNTL Giro"], ["EUR"], ["C", "95,80", "EUR", "20261223"]])]
            } else if number("HKKAZ") != nil {
                if refuseStatements { segments = [seg("HIRMG", 2, [["9050", "", "SNTL-BANKTEXT"]])] } else {
                    let text = [":20:SNTL", ":25:12345678/1234567890", ":28C:1", ":60F:C261201EUR100,",
                                ":61:2612221222D4,20NDDTNONREF", ":86:105?20SVWZ+SNTL Kauf?32SNTL Shop",
                                ":62F:C261222EUR95,80", "-", ""].joined(separator: "\r\n")
                    segments = [ok, exempt, Segment(id: "HIKAZ", number: 0, version: 6, reference: number("HKKAZ"),
                                                    elements: [[.binary(Data(text.utf8))]])]
                }
            } else {
                func upd(_ number: String, _ type: String, _ orders: [[String]]) -> Segment {
                    seg("HIUPD", 6, [[number, "", "280", "12345678"], ["DE00123456781234567890"], ["C"], [type], ["EUR"],
                                     ["SNTL Owner"], [""], ["SNTL Konto"], [""]] + orders)
                }
                segments = [ok, exempt, upd("1234567890", "1", [["HKSAL", "1"], ["HKKAZ", "1"]]), upd("99", "30", [["HKWPD", "1"]])]
            }
            let dialog = isPersonal ? "SNTLDLG2" : "SNTLDLG1"
            let reply = FinTSMessage(dialogID: dialog, messageNumber: request.messageNumber,
                                     reference: MessageReference(dialogID: dialog, messageNumber: request.messageNumber),
                                     encryptionHeader: isPersonal ? seg("HNVSK", 3, [["PIN", "2"]]) : nil, segments: segments)
            return try FinTSHTTPBody.encode(reply.serialized())
        }
    }

    private func sync(_ bank: Bank, _ ledger: Ledger, _ log: Log = Log(), pin: String? = FinTSSyncCommandTests.pin,
                      now: Date = FinTSSyncCommandTests.now) async throws -> Int32 {
        try await KontorCommandLine.sync(
            Self.login, secrets: RecordingSecretStore(["fints.product-id": Data("SNTLPRODUCT".utf8)]), ledger: ledger,
            console: Console(ask: { prompt, hidden in log.add("\(hidden ? "hidden" : "echo"): \(prompt)"); return pin },
                             show: { log.add($0) }), now: now,
            send: { try await bank.receive($0) }, sleep: { _ in })
    }

    @Test func aSecondSyncAddsABalanceButNoDuplicateTransaction() async throws {
        let bank = Bank(), ledger = try Ledger(path: ":memory:", cipher: TestFieldCipher()), log = Log()
        #expect(try await sync(bank, ledger, log) == 0)
        #expect(try await sync(bank, ledger) == 0)
        let accounts = try await ledger.accounts()
        #expect(accounts.map(\.name) == ["SNTL Konto …7890", "SNTL Konto …99"])
        #expect(accounts.map(\.kind) == [.current, .depot] && accounts.map(\.provider) == ["Testbank", "Testbank"])
        #expect(accounts.map(\.balance) == [Decimal(string: "95.8"), nil])
        #expect(try await ledger.balanceHistory(accountID: accounts[0].id).count == 2)
        let transactions = try await ledger.transactions(accountID: accounts[0].id)
        #expect(transactions.map(\.purpose) == ["SNTL Kauf"] && transactions[0].amount == Decimal(string: "-4.2"))
        #expect(transactions[0].counterparty == "SNTL Shop")
        // First everything, then only the 14 days before the newest booking (22 December).
        let requests = await bank.orders.filter { $0.id == "HKKAZ" }
        #expect(requests.map { $0.field(4) } == [nil, .text("20261208")])
        #expect(await bank.ends == 2)
        #expect(log.lines.filter { $0.hasPrefix("hidden") }.count == 1 && !log.lines.contains { $0.hasPrefix("echo") })
        for secret in [Self.pin, Self.user, "SNTL Kauf", "95"] { #expect(!log.lines.joined().contains(secret)) }
    }

    /// The bank keeps 360 days: a start date before that is left out rather than sent.
    @Test(arguments: [(359, "20261208"), (360, nil)] as [(Double, String?)])
    func aGapLongerThanTheBankKeepsAsksForEverything(days: Double, expected: String?) async throws {
        let bank = Bank(), ledger = try Ledger(path: ":memory:", cipher: TestFieldCipher())
        _ = try await sync(bank, ledger)
        let start = Date(timeIntervalSince1970: 1_796_688_000) // 2026-12-08, 14 days before the booking
        _ = try await sync(bank, ledger, now: start.addingTimeInterval(days * 86_400))
        #expect(await bank.orders.last { $0.id == "HKKAZ" }?.field(4) == expected.map(Field.text))
    }

    /// The connection ID is stored in plaintext, so it must not name the bank.
    @Test func theConnectionIDDoesNotNameTheBank() async throws {
        let ledger = try Ledger(path: ":memory:", cipher: TestFieldCipher())
        _ = try await sync(Bank(), ledger)
        let id = try #require(try await ledger.recentSyncRuns().first?.connectionID)
        #expect(id.hasPrefix("fints-") && !id.contains(Self.bankCode))
    }

    @Test func aRefusedOrderFailsTheRunWithoutRetryOrBankText() async throws {
        let bank = Bank(refuseStatements: true), ledger = try Ledger(path: ":memory:", cipher: TestFieldCipher())
        await #expect(throws: CLIError.self) { try await sync(bank, ledger) }
        #expect(await bank.orders.map(\.id) == ["HKSAL", "HKKAZ"])
        #expect(await bank.ends == 1)
        let run = try #require(try await ledger.recentSyncRuns().first)
        #expect(run.ok == false && run.error?.contains("9050") == true && run.error?.contains("SNTL") == false)
    }

    @Test(arguments: [nil, ""] as [String?])
    func noPINCancelsBeforeAnythingPersonalIsSent(pin: String?) async throws {
        let bank = Bank(), ledger = try Ledger(path: ":memory:", cipher: TestFieldCipher())
        await #expect(throws: FinTSDialogError.scaCancelled) { try await sync(bank, ledger, pin: pin) }
        #expect(await bank.ends == 0)
        #expect(try await ledger.recentSyncRuns().isEmpty)
    }

    @Test func theStoredHostIsCheckedAndTheBankChosenBeforeAnyQuestion() async throws {
        func run(_ arguments: [String], _ logins: [String: StoredLogin], hosts: String = "fints.testbank.example") async throws {
            let store = RecordingSecretStore([FinTSBanks.loginsKey: try JSONEncoder().encode(logins)])
            _ = try await KontorCommandLine.fintsSync(
                arguments, secrets: store, allowedHosts: { AllowedHosts(text: hosts) },
                openLedger: { throw CLIError.failed("ledger") },
                console: Console(ask: { _, _ in Issue.record("asked"); return nil }, show: { _ in }))
        }
        let one = [Self.bankCode: Self.login], two = one.merging(["87654321": Self.login]) { $1 }
        await #expect(throws: HTTPSError.hostNotAllowed) { try await run([], one, hosts: "") }
        for (arguments, logins, expected) in [([], one, "ledger"), ([Self.bankCode], two, "ledger"), ([], two, "several banks"),
                                              ([], [:], "no bank sign-in"), (["11111111"], one, "no sign-in stored")] {
            do { try await run(arguments, logins); Issue.record("accepted") } catch { #expect("\(error)".contains(expected)) }
        }
    }
}
