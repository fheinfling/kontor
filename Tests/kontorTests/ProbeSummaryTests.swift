// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
import FinTSKit
import KontorApple
import KontorCore
@testable import KontorCLI

/// Full public bank-parameter summary of `fints probe` and the mandatory egress rule for `fints` commands.
/// Segment layouts as in FinTSKitTests/BankParametersSummaryTests: Formals D.2 p.87, I.5 p.187;
/// PIN/TAN B.5.2, B.8.1, D pp.171-174; Messages C.2.1, C.2.3, C.10. Synthetic Testbank values only.
private final class SummaryBundle: NSObject {}

struct ProbeSummaryTests {
    private let productID = "TESTPRODUCTID"
    private let endpoint = "https://fints.testbank.example/fints"
    private let urn = "urn:iso:std:iso:20022:tech:xsd:camt.052.001.08"
    private enum FixtureFailure: Error { case noReply }
    private actor Replies {
        let bodies: [Data]
        private(set) var requests = 0
        init(_ bodies: [Data]) { self.bodies = bodies }
        func send(_ body: Data) throws -> Data {
            requests += 1
            guard requests <= bodies.count else { throw FixtureFailure.noReply }
            return bodies[requests - 1]
        }
    }

    private func equal<T: Equatable>(_ actual: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }
    private func check(sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
        do { try await body() } catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }

    // MARK: fixture

    private func seg(_ id: String, _ version: Int, _ elements: [[String]], reference: Int? = nil) -> Segment {
        Segment(id: id, number: 2, version: version, reference: reference, elements: elements.map { $0.map(Field.text) })
    }
    private func header(_ id: String, _ version: Int, _ parameters: [String]) -> Segment {
        seg(id, version, [["1"], ["1"], ["0"], parameters])
    }
    private func group7(_ sf: String, dk: String, name: String, mediumRequired: String = "0", activeMedia: String = "",
                        decoupled: [String] = ["", "", "", "", ""], technicalID: String? = nil,
                        dkVersion: String = "") -> [String] {
        let decoupledMethod = dk == "Decoupled" || dk == "DecoupledPush"
        return [sf, "2", technicalID ?? "SNTL-TECH-\(sf)", dk, dkVersion, name,
                decoupledMethod ? "" : "6", decoupledMethod ? "" : "1", "SNTL-RETURN-TEXT", "32", "N", "2", "N", "0", "0",
                "N", "N", "00", mediumRequired, "N", activeMedia] + decoupled
    }
    private func group6(_ sf: String, dk: String, name: String) -> [String] {
        [sf, "2", "SNTL-TECH-\(sf)", dk, "", name, "6", "1", "SNTL-RETURN-TEXT", "32", "N", "2", "N", "0", "0", "N", "N",
         "00", "0", "N", ""]
    }
    private func hitans(_ version: Int, _ groups: [[String]]) -> Segment {
        header("HITANS", version, ["N", "N", "1"] + groups.flatMap { $0 })
    }
    private var appGroup: [String] {
        group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "5", "2", "J", "J"])
    }
    private var smsGroup: [String] { group7("942", dk: "mobileTAN", name: "TestSMS") }

    private func hibpa(limits: [String]? = ["1024", "60", "300"], name: String = "Testbank") -> Segment {
        seg("HIBPA", 3, [["7"], ["280", "12345678"], [name], ["1"], ["1"], ["300"]] + (limits ?? []).map { [$0] })
    }
    private func hikom(address: String? = nil) -> Segment {
        seg("HIKOM", 4, [["280", "12345678"], ["1"], ["2", "SNTL-TCP-ADDR"],
                         ["3", address ?? endpoint, "", "MIM", "1"]])
    }
    private func hipins(pairs: [String] = ["HKSAL", "N", "HKKAZ", "J", "HKCAZ", "J", "HKSPA", "N", "HKWPD", "J",
                                           "HKTAN", "J", "HKCCS", "J"]) -> Segment {
        seg("HIPINS", 1, [["1"], ["1"], ["0"], ["5", "20", "6", "SNTL-USER-LABEL", "SNTL-CUST-LABEL"] + pairs])
    }

    /// Everything of the golden output, in the order a bank might send it.
    private func goldenBPD() -> [Segment] {
        [
            hibpa(), hikom(), hipins(),
            hitans(6, [group6("942", dk: "mobileTAN", name: "TestSMS")]),
            hitans(7, [appGroup, smsGroup]),
            hitans(8, [group7("950", dk: "mobileTAN", name: "Future")]),
            header("HISALS", 5, ["N"]), header("HISALS", 6, ["N"]), header("HISALS", 7, ["N"]),
            header("HIKAZS", 6, ["90", "J", "J"]), header("HIKAZS", 7, ["365", "J", "N"]),
            header("HICAZS", 1, ["365", "J", "N", urn]),
            header("HISPAS", 1, ["J", "N"]), header("HISPAS", 3, ["J", "J", "N", "N", "0"]),
            header("HIWPDS", 6, ["J"])
        ]
    }
    private func replies(_ bpd: [Segment], feedbackText: String = "Synthetic feedback TESTPRODUCTID SNTL-FEEDBACK-TEXT") throws -> [Data] {
        let initSegments = [
            seg("HIRMG", 2, [["0010", "", feedbackText]]),
            seg("HIRMS", 2, [["3050", "", "SNTL-FEEDBACK-TEXT", "SNTL-FEEDBACK-PARAM"]], reference: 3),
            seg("HIRMS", 2, [["3076", "", "SNTL-FEEDBACK-TEXT"]], reference: 4)
        ] + bpd
        let exchanges = [(1, initSegments), (2, [seg("HIRMG", 2, [["0100", "", "SNTL-FEEDBACK-TEXT"]])])]
        return try exchanges.map { number, segments in
            try FinTSMessage(dialogID: "TESTDIALOG42", messageNumber: number,
                             reference: MessageReference(dialogID: "TESTDIALOG42", messageNumber: number),
                             segments: segments).serialized().base64EncodedData()
        }
    }
    /// Contract assumption: the renderer compares the HIKOM address with the URL used, so the probe takes it.
    private func run(_ bpd: [Segment], url: String? = nil, requested: String = "12345678",
                     feedbackText: String? = nil) async throws -> (output: String, requests: Int) {
        let bank = Replies(try feedbackText.map { try replies(bpd, feedbackText: $0) } ?? replies(bpd))
        let output = try await KontorCommandLine.probe(
            bankCode: requested, url: URL(string: url ?? endpoint)!, productID: productID, send: { try await bank.send($0) })
        return (output, await bank.requests)
    }
    private func lines(_ output: String) -> [String] { output.components(separatedBy: "\n") }
    private func line(_ output: String, startingWith label: String) -> String? {
        lines(output).first { $0.hasPrefix(label) }
    }

    private let golden = """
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
        """

    // MARK: golden

    @Test func goldenOutputMatchesExactly() async { await check {
        let result = try await run(goldenBPD())
        equal(result.output, golden)
        equal(result.requests, 2)
    } }

    @Test func goldenOutputDoesNotDependOnSegmentOrder() async { await check {
        let result = try await run(goldenBPD().reversed())
        equal(result.output, golden)
    } }

    // MARK: variants

    @Test func withoutHitansVersionSevenAppApprovalIsFlaggedUnavailable() async { await check {
        let bpd = [hibpa(), hikom(), hipins(), hitans(6, [group6("942", dk: "mobileTAN", name: "TestSMS")])]
        let output = try await run(bpd).output
        equal(line(output, startingWith: "HKTAN:"), "HKTAN:         versions 6 (no version 7: app approval unavailable)")
        equal(line(output, startingWith: "decoupled:"), "decoupled:     none")
        equal(output.contains("TAN methods:   942 mobileTAN \"TestSMS\""), true)
    } }

    @Test func noDecoupledMethodPrintsNone() async { await check {
        let bpd = [hibpa(), hikom(), hipins(), hitans(7, [smsGroup])]
        let output = try await run(bpd).output
        equal(line(output, startingWith: "decoupled:"), "decoupled:     none")
        equal(line(output, startingWith: "HKTAN:"), "HKTAN:         versions 7 (7 needed for app approval)")
    } }

    @Test func decoupledPushOnlyIsNotSupported() async { await check {
        let push = group7("930", dk: "DecoupledPush", name: "TestPush")
        let output = try await run([hibpa(), hikom(), hipins(), hitans(7, [push, smsGroup])]).output
        equal(line(output, startingWith: "decoupled:"), "decoupled:     930 is DecoupledPush only (not supported)")
        equal(output.contains("930 DecoupledPush \"TestPush\""), true)
    } }

    @Test func requiredMediumNameFlagsTheFollowUp() async { await check {
        let app = group7("921", dk: "Decoupled", name: "TestApp", mediumRequired: "2", activeMedia: "3",
                         decoupled: ["30", "5", "2", "J", "J"])
        let output = try await run([hibpa(), hikom(), hipins(), hitans(7, [app, smsGroup])]).output
        equal(line(output, startingWith: "decoupled:"),
              "decoupled:     921: up to 30 status requests, first after 5 s, then every 2 s; automatic polling: yes; "
                  + "medium name: required (2), 3 active media")
    } }

    @Test func automaticPollingNoIsPrinted() async { await check {
        let app = group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "5", "2", "J", "N"])
        let output = try await run([hibpa(), hikom(), hipins(), hitans(7, [app])]).output
        equal(line(output, startingWith: "decoupled:")?.contains("automatic polling: no") ?? false, true)
    } }

    @Test func missingLimitsPrintNotGiven() async { await check {
        let output = try await run(goldenBPD().map { $0.id == "HIBPA" ? hibpa(limits: nil) : $0 }).output
        equal(line(output, startingWith: "limits:"), "limits:        not given")
    } }

    @Test func httpsAccessDifferingFromTheUrlUsed() async { await check {
        let other = "https://fints.testbank.example/SNTL-OTHER-ADDRESS"
        let output = try await run(goldenBPD().map { $0.id == "HIKOM" ? hikom(address: other) : $0 }).output
        equal(line(output, startingWith: "https access:")?.hasPrefix("https access:  differs from the URL used"), true)
        equal(output.contains("SNTL-OTHER-ADDRESS"), false)
        equal(output.contains("same URL as used"), false)
    } }

    @Test func httpsAccessComparisonIsExactAndUsesTheUrlGiven() async { await check {
        let output = try await run(goldenBPD(), url: endpoint + "/").output
        equal(line(output, startingWith: "https access:")?.hasPrefix("https access:  differs from the URL used"), true)
    } }

    @Test func missingHikomPrintsNotInTheBpd() async { await check {
        let output = try await run(goldenBPD().filter { $0.id != "HIKOM" }).output
        equal(line(output, startingWith: "https access:"), "https access:  not in the BPD")
    } }

    @Test func bankCodeDifferingFromTheRequestIsDescribed() async { await check {
        let output = try await run(goldenBPD(), requested: "87654321").output
        equal(line(output, startingWith: "bank code:"),
              "bank code:     12345678 (differs from the requested 87654321)")
    } }

    @Test func methodsAreListedForTheHighestVersionOnly() async { await check {
        let bpd = [hibpa(), hikom(), hipins(),
                   hitans(6, [group6("910", dk: "mobileTAN", name: "SNTL-OLD-ONLY")]), hitans(7, [smsGroup])]
        let output = try await run(bpd).output
        equal(output.contains("SNTL-OLD-ONLY"), false)
        equal(output.contains("942 mobileTAN \"TestSMS\""), true)
    } }

    @Test func camtFormatsOutsideThePatternAreCountedNotPrinted() async { await check {
        let outside = "urn:example:SNTL-OUTSIDE-FORMAT"
        let bpd = goldenBPD().map { $0.id == "HICAZS" ? header("HICAZS", 1, ["365", "J", "N", urn, outside]) : $0 }
        let output = try await run(bpd).output
        equal(output.contains(outside), false)
        equal(output.contains(urn), true)
        equal(output.contains("other formats: 1"), true)
    } }

    @Test func partialBpdStillPrintsTheCoreLines() async { await check {
        let output = try await run([hibpa(limits: nil)]).output
        for label in ["bank:", "bank code:", "BPD version:", "FinTS:", "limits:", "https access:", "feedback:"] {
            equal(line(output, startingWith: label) != nil, true)
        }
        equal(line(output, startingWith: "limits:"), "limits:        not given")
        equal(line(output, startingWith: "https access:"), "https access:  not in the BPD")
        equal(output.contains("not parsed:"), false)
    } }

    @Test func labelsArePaddedToTheValueColumn() async { await check {
        for text in lines(try await run(goldenBPD()).output).dropFirst() {
            let columns = Array(text.prefix(16))
            equal(columns.count, 16)
            equal(columns[15] != " ", true) // the value starts at column 16
            if text.hasPrefix(" ") {
                equal(columns.prefix(15).allSatisfy { $0 == " " }, true)
            } else {
                let label = text.prefix { $0 != ":" }
                equal(text.dropFirst(label.count).prefix(15 - label.count) .allSatisfy { $0 == ":" || $0 == " " }, true)
            }
        }
    } }

    // MARK: sentinels and free text

    private func hidden(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for marker in [productID, "TESTDIALOG42", "SNTL-", "fints.testbank.example", "HNHBK:", "SE5IQks6", "testuser"] {
            equal(text.contains(marker), false, sourceLocation: sourceLocation)
        }
    }

    @Test func nothingNonPublicIsEverPrinted() async { await check {
        let noisy = goldenBPD() + [
            seg("HIKIM", 2, [["SNTL-HIKIM"]]), seg("HIUPA", 4, [["SNTL-UPA"]]), seg("HIUPD", 6, [["SNTL-UPD"]]),
            seg("HIXYZS", 1, [["SNTL-UNKNOWN"]])
        ]
        // The golden fixture carries HIKOM, HIPINS labels, technical IDs, return texts and feedback sentinels.
        let output = try await run(noisy).output
        hidden(output)
        equal(output, golden)
    } }

    @Test func methodWithAnUnlistedDKNameStaysOutOfTheOutput() async { await check {
        let odd = group7("960", dk: "SNTL-DK-OTHER", name: "OddMethod", technicalID: "SNTL-TECHNICAL", dkVersion: "SNTL-DKVER")
        let output = try await run([hibpa(), hikom(), hipins(), hitans(7, [odd, smsGroup])]).output
        hidden(output)
        equal(output.contains("960"), true)
    } }

    @Test func productIDInTheBankNameOrMethodNameIsScrubbed() async { await check {
        let named = group7("942", dk: "mobileTAN", name: "Method TESTPRODUCTID")
        let output = try await run([hibpa(name: "Testbank TESTPRODUCTID"), hikom(), hipins(), hitans(7, [named])]).output
        equal(output.contains("Testbank <product-id>"), true)
        equal(output.contains("Method <product-id>"), true)
        hidden(output)
    } }

    @Test func feedbackTextAndParametersAreNeverEchoed() async { await check {
        let output = try await run(goldenBPD(), feedbackText: "SNTL-FEEDBACK-TEXT with TESTPRODUCTID TESTDIALOG42").output
        hidden(output)
        equal(line(output, startingWith: "feedback:"),
              "feedback:      init 0010, 3050 (HKVVB), 3076 (HKTAN); end 0100")
    } }

    @Test func unreadableBpdErrorsNeverContainBankData() async { await check {
        let broken = hitans(7, [group7("921", dk: "Decoupled", name: "TestApp", decoupled: [])])
        let bank = Replies(try replies([hibpa(), hikom(), hipins(), broken]))
        do {
            _ = try await KontorCommandLine.probe(bankCode: "12345678", url: URL(string: endpoint)!, productID: productID,
                                                  send: { try await bank.send($0) })
            Issue.record("Expected failed probe")
        } catch let error as CLIError {
            guard case .failed(let text) = error else { Issue.record("Expected failed CLI error"); return }
            equal(text.isEmpty, false)
            for rendered in [text, String(describing: error), String(reflecting: error)] { hidden(rendered) }
        } catch { Issue.record("Wrong error type; contents withheld") }
        equal(await bank.requests, 2) // the dialog ended cleanly before the BPD was read
    } }
}

// MARK: egress

@Suite(.serialized)
struct FintsEgressTests {
    private let endpoint = "https://fints.testbank.example/"
    private let reason = "running with effective group 'staff', not 'kontor'; synthetic"
    private var unconfined: EgressConfinement.Status { .unconfined(reason: reason) }

    private func equal<T: Equatable>(_ actual: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }
    private func refusal(required: Bool = false, status: EgressConfinement.Status,
                         environment: [String: String]) -> String? {
        do {
            try KontorCommandLine.checkEgress(required: required, status: status, environment: environment)
            return nil
        } catch let error as CLIError {
            if case .usage(let text) = error { return text }
            return "wrong case"
        } catch { return "wrong type" }
    }

    @Test func requiredEgressRefusesWhenUnconfinedWhateverTheEnvironmentSays() {
        for environment in [[:], ["KONTOR_REQUIRE_EGRESS": "0"], ["KONTOR_REQUIRE_EGRESS": "1"]] {
            equal(refusal(required: true, status: unconfined, environment: environment),
                  "refusing to connect: \(reason)")
        }
    }

    @Test func environmentVariableRefusesWhenUnconfined() {
        equal(refusal(status: unconfined, environment: ["KONTOR_REQUIRE_EGRESS": "1"]), "refusing to connect: \(reason)")
    }

    @Test func notRequiredEgressOnlyWarnsWhenUnconfined() {
        equal(refusal(status: unconfined, environment: [:]), nil)
        equal(refusal(status: unconfined, environment: ["KONTOR_REQUIRE_EGRESS": "0"]), nil)
        equal(refusal(required: false, status: unconfined, environment: ["OTHER": "1"]), nil)
    }

    @Test func confinedProcessIsNeverRefused() {
        let confined = EgressConfinement.Status.confined(group: "kontor")
        for required in [true, false] {
            equal(refusal(required: required, status: confined, environment: ["KONTOR_REQUIRE_EGRESS": "1"]), nil)
        }
    }

    private struct LedgerNotOpened: Error {}
    private struct FakeConnector: Connector {
        let connectionID = "fake"
        let kind = ConnectionKind(rawValue: "test")
        func accounts() async throws -> [AccountRecord] { [] }
        func balances() async throws -> [BalanceRecord] { [] }
        func transactions(since: Date?) async throws -> [TransactionRecord] { [] }
    }

    @Test func syncStillOnlyWarnsWithoutTheEnvironmentVariable() async {
        // Skip when the runner itself demands confinement; then sync would refuse by design.
        guard ProcessInfo.processInfo.environment["KONTOR_REQUIRE_EGRESS"] != "1",
              case .unconfined = EgressConfinement.status() else { return }
        do {
            _ = try await KontorCommandLine.execute("sync", [], connectors: { [FakeConnector()] },
                                                    openLedger: { throw LedgerNotOpened() },
                                                    secrets: RecordingSecretStore(), environment: [:])
            Issue.record("Expected the ledger sentinel")
        } catch is LedgerNotOpened {
            // Passing the egress check (a warning only) reached the ledger.
        } catch { Issue.record("sync refused or failed before the ledger; contents withheld") }
    }

    @Test func probeRefusesInProcessWhenUnconfinedBeforeAnyKeychainOrNetworkUse() async {
        guard case .unconfined = EgressConfinement.status() else { return }
        do {
            _ = try await KontorCommandLine.execute("fints", ["probe", "12345678", endpoint], connectors: { [] },
                                                    openLedger: { throw LedgerNotOpened() },
                                                    secrets: RecordingSecretStore(), environment: [:])
            Issue.record("Expected refusal")
        } catch let error as CLIError {
            guard case .usage(let text) = error else { Issue.record("Expected usage error"); return }
            equal(text.hasPrefix("refusing to connect: "), true)
        } catch { Issue.record("Wrong error type; contents withheld") }
    }

    // MARK: processes

    private struct ProcessResult { let status: Int32; let output: String; let errors: String }
    private func command(_ arguments: [String], requireEgress: Bool) throws -> ProcessResult {
        let process = Process()
        process.executableURL = Bundle(for: SummaryBundle.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("kontor")
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["KONTOR_DB"] = "/dev/null/kontor.db"
        if requireEgress { environment["KONTOR_REQUIRE_EGRESS"] = "1" } else { environment.removeValue(forKey: "KONTOR_REQUIRE_EGRESS") }
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { process.terminate(); throw FixtureTimeout() }
        process.waitUntilExit()
        return ProcessResult(status: process.terminationStatus,
                             output: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                             errors: String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }
    private struct FixtureTimeout: Error {}

    @Test func unconfinedProbeWithoutTheEnvironmentVariableExitsOneAndRefuses() throws {
        guard case .unconfined = EgressConfinement.status() else { return }
        let result = try command(["fints", "probe", "12345678", endpoint], requireEgress: false)
        equal(result.status, 1)
        equal(result.output, "")
        equal(result.errors.hasPrefix("kontor: refusing to connect:"), true)
        equal(result.errors.lowercased().contains("keychain"), false)
        equal(result.errors.contains("TESTPRODUCTID"), false)
    }

    @Test func argumentErrorsStillComeBeforeTheEgressRefusal() throws {
        let result = try command(["fints", "probe", "1234", endpoint], requireEgress: false)
        equal(result.status, 1)
        equal(result.errors.contains("refusing to connect"), false)
    }

    @Test func usageStatesThatFintsCommandsAlwaysRequireTheAllowlist() throws {
        for arguments in [["fints"], [String]()] {
            let result = try command(arguments, requireEgress: false)
            equal(result.status, 2)
            equal(result.output.contains("fints commands always require the egress allowlist"), true)
            equal(result.output.contains("fints probe BLZ URL"), true)
        }
    }
}
