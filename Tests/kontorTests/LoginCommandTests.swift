import Foundation
import KontorCore
import Testing
@testable import FinTSKit
@testable import KontorCLI

/// `fints login` with a scripted terminal, a scripted bank and an in-memory Keychain. Synthetic values only.
@Suite struct LoginCommandTests {
    private static let pin = "SNTLPIN1", user = "SNTLUSER1", product = "SNTLPRODUCT", system = "SNTLSYS1"
    private let url = URL(string: "https://fints.testbank.example/fints")!

    private final class Terminal: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String?]
        private(set) var questions: [(prompt: String, hidden: Bool)] = []
        private(set) var shown: [String] = []
        init(_ answers: [String?]) { self.answers = answers }
        var console: Console {
            Console(ask: { prompt, hidden in
                self.lock.withLock {
                    self.questions.append((prompt, hidden))
                    return self.answers.isEmpty ? nil : self.answers.removeFirst()
                }
            }, show: { line in self.lock.withLock { self.shown.append(line) } })
        }
    }

    /// Anonymous dialog, then a synchronisation approved in the app; `reject` answers the PIN with 9942.
    private actor Bank {
        let reject: Bool
        private(set) var personal = 0
        init(reject: Bool) { self.reject = reject }

        func receive(_ body: Data) throws -> Data {
            let request = try FinTSMessage(parsing: FinTSHTTPBody.decode(body))
            let isPersonal = request.encryptionHeader != nil
            func number(_ id: String) -> Int? { request.segments.first { $0.id == id }?.number }
            func seg(_ id: String, _ version: Int, to reference: Int? = nil, _ elements: [[String]]) -> Segment {
                Segment(id: id, number: 0, version: version, reference: reference, elements: elements.map { $0.map(Field.text) })
            }
            var segments: [Segment]
            if isPersonal { personal += 1 }
            if number("HKEND") != nil {
                segments = [seg("HIRMG", 2, [["0100", "", "Ende"]])]
            } else if !isPersonal {
                let method = ["921", "2", "TECH", "Decoupled", "", "TestApp", "", "", "", "32", "N", "2", "N", "0", "0",
                              "N", "N", "00", "0", "N", "", "30", "5", "2", "J", "J"]
                segments = [seg("HIRMG", 2, [["0010", "", "ok"]]),
                            seg("HIBPA", 3, [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"]]),
                            seg("HIPINS", 1, [["1"], ["1"], ["0"], ["5", "20", "6", "", "", "HKSAL", "J"]]),
                            seg("HITANS", 7, [["1"], ["1"], ["0"], ["N", "N", "1"] + method])]
            } else if reject {
                segments = [seg("HIRMG", 2, [["9942", "", "PIN falsch"]])]
            } else if number("HKSYN") != nil {
                segments = [seg("HIRMG", 2, [["0010", "", "ok"]]),
                            seg("HIRMS", 2, to: number("HKTAN"), [["0030", "", "x"], ["3955", "", "x"]]),
                            seg("HITAN", 7, to: number("HKTAN"), [["4"], [""], ["SNTLREF1"], ["Anmeldung freigeben"]])]
            } else {
                segments = [seg("HIRMG", 2, [["0010", "", "ok"]]),
                            seg("HITAN", 7, to: number("HKTAN"), [["S"], [""], ["SNTLREF1"]]),
                            seg("HISYN", 4, [[LoginCommandTests.system]])]
            }
            let dialog = isPersonal ? "SNTLDLG2" : "SNTLDLG1"
            let reply = FinTSMessage(dialogID: dialog, messageNumber: request.messageNumber,
                                     reference: MessageReference(dialogID: dialog, messageNumber: request.messageNumber),
                                     encryptionHeader: isPersonal ? seg("HNVSK", 3, [["PIN", "2"]]) : nil, segments: segments)
            return try FinTSHTTPBody.encode(reply.serialized())
        }
    }

    private func login(_ terminal: Terminal, _ store: RecordingSecretStore, _ bank: Bank) async throws {
        try await KontorCommandLine.login(bankCode: "12345678", url: url, method: nil, secrets: store,
                                          console: terminal.console, send: { try await bank.receive($0) }, sleep: { _ in })
    }
    private func store(_ extra: [String: Data] = [:]) -> RecordingSecretStore {
        RecordingSecretStore(extra.merging(["fints.product-id": Data(Self.product.utf8)]) { $1 })
    }

    @Test func signInStoresTheAccessAndNeverThePIN() async throws {
        let terminal = Terminal([Self.user, Self.pin]), store = store()
        try await login(terminal, store, Bank(reject: false))
        #expect(terminal.questions.map(\.hidden) == [false, true])
        let saved = try #require(try KontorCommandLine.storedLogins(store)["12345678"])
        #expect(saved.url == url)
        #expect(saved.access.systemID == Self.system)
        #expect(saved.access.userID == Self.user)
        let item = String(decoding: try #require(try store.get(KontorCommandLine.fintsLoginsKey)), as: UTF8.self)
        #expect(!item.contains(Self.pin))
        let output = (terminal.shown + terminal.questions.map(\.prompt)).joined()
        for secret in [Self.pin, Self.user, Self.product, Self.system, "SNTLREF1", "\u{1B}"] { #expect(!output.contains(secret)) }
        #expect(output.contains("fints.testbank.example"))
        #expect(output.contains("Anmeldung freigeben"))
    }

    @Test func anotherBanksSignInIsKept() async throws {
        let other = StoredLogin(url: url, access: FinTSAccess(bankCode: "87654321", userID: "u", customerID: "u",
                                                              securityFunction: 921, systemID: "s"))
        let store = store([KontorCommandLine.fintsLoginsKey: try JSONEncoder().encode(["87654321": other])])
        try await login(Terminal([Self.user, Self.pin]), store, Bank(reject: false))
        let logins = try KontorCommandLine.storedLogins(store)
        #expect(logins["87654321"] == other)
        #expect(logins.count == 2)
    }

    @Test func aSignInFinishedDuringTheApprovalIsKept() async throws {
        let other = StoredLogin(url: url, access: FinTSAccess(bankCode: "87654321", userID: "u", customerID: "u",
                                                              securityFunction: 921, systemID: "s"))
        let item = try JSONEncoder().encode(["87654321": other])
        let store = store(), bank = Bank(reject: false), terminal = Terminal([Self.user, Self.pin])
        try await KontorCommandLine.login(bankCode: "12345678", url: url, method: nil, secrets: store,
                                          console: terminal.console, send: { try await bank.receive($0) },
                                          sleep: { _ in try store.set(KontorCommandLine.fintsLoginsKey, item) })
        #expect(try KontorCommandLine.storedLogins(store).keys.sorted() == ["12345678", "87654321"])
    }

    @Test func aRejectedPINIsSentOnceAndStoresNothing() async throws {
        let store = store(), bank = Bank(reject: true)
        await #expect(throws: FinTSDialogError.authenticationFailed("9942")) {
            try await login(Terminal([Self.user, Self.pin]), store, bank)
        }
        #expect(await bank.personal == 1)
        #expect(try store.get(KontorCommandLine.fintsLoginsKey) == nil)
    }

    @Test(arguments: [[nil], ["SNTLUSER1", nil], ["SNTLUSER1", ""], [""]] as [[String?]])
    func noAnswerCancelsBeforeAnythingPersonalIsSent(answers: [String?]) async throws {
        let store = store(), bank = Bank(reject: false)
        await #expect(throws: FinTSDialogError.scaCancelled) { try await login(Terminal(answers), store, bank) }
        #expect(await bank.personal == 0)
        #expect(try store.get(KontorCommandLine.fintsLoginsKey) == nil)
    }

    @Test func anUnreadableItemStopsBeforeContactAndIsKept() async throws {
        let broken = Data("SNTL-broken".utf8)
        let store = store([KontorCommandLine.fintsLoginsKey: broken]), terminal = Terminal([Self.user, Self.pin])
        await #expect(throws: CLIError.self) {
            try await KontorCommandLine.login(bankCode: "12345678", url: url, method: nil, secrets: store,
                                              console: terminal.console,
                                              send: { _ in Issue.record("contacted the bank"); return Data() }, sleep: { _ in })
        }
        #expect(terminal.questions.isEmpty)
        #expect(try store.get(KontorCommandLine.fintsLoginsKey) == broken)
    }

    @Test func anUnlistedHostIsRefusedBeforeKeychainAndQuestions() async throws {
        let store = store(), terminal = Terminal([])
        await #expect(throws: HTTPSError.hostNotAllowed) {
            try await KontorCommandLine.fintsLogin(["12345678", url.absoluteString], secrets: store,
                                                   allowedHosts: { AllowedHosts(text: "") }, console: terminal.console)
        }
        #expect(store.reads.isEmpty)
        #expect(terminal.questions.isEmpty)
    }

    @Test(arguments: [[], ["12345678"], ["12345678", "https://fints.testbank.example/", "--method"],
                      ["12345678", "https://fints.testbank.example/", "--method", "x"],
                      ["12345678", "https://fints.testbank.example/", "SNTLPIN1", "1"]])
    func wrongArgumentsAreRefusedWithoutEcho(arguments: [String]) async {
        let terminal = Terminal([])
        do {
            try await KontorCommandLine.fintsLogin(arguments, secrets: store(), allowedHosts: { listed }, console: terminal.console)
            Issue.record("accepted")
        } catch { #expect("\(error)" == "expected fints login BLZ URL [--method NUMBER]") }
    }
}
