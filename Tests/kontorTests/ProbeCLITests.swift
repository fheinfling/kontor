// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
import FinTSKit
@testable import KontorCLI

/// Protocol fixtures: Formals pp.23–24, 63–66, 87, 115, 128; PIN/TAN pp.45–46, 64–66.
/// URL, egress, output and transport assertions are the probe's application policy.
@Suite(.serialized)
struct ProbeCLITests {
    private let productID = "TESTPRODUCTID"
    private let endpoint = "https://fints.testbank.example/"
    private final class TestBundle: NSObject {}
    private enum FixtureError: Error { case unexpectedRequest, invalidURL, processTimeout }
    private struct EchoError: Error, CustomStringConvertible {
        var description: String { "Fixture failure TESTPRODUCTID" }
    }
    private actor Bank {
        let replies: [Data]
        private(set) var count = 0
        init(_ replies: [Data]) { self.replies = replies }
        func send(_ body: Data) throws -> Data {
            let index = count
            count += 1
            guard replies.indices.contains(index) else { throw FixtureError.unexpectedRequest }
            return replies[index]
        }
    }
    private func check(sourceLocation: SourceLocation = #_sourceLocation,
                       _ action: () async throws -> Void) async {
        do { try await action() }
        catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }
    private func equal<T: Equatable>(_ actual: T, _ expected: T,
                                     sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }
    private func hidden(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for marker in [productID, "TESTDIALOG42", "testuser", "FIXTURE-ECHO", "HNHBK:", "SE5IQks6"] {
            equal(text.contains(marker), false, sourceLocation: sourceLocation)
        }
    }
    private func url(_ value: String? = nil) throws -> URL {
        guard let result = URL(string: value ?? endpoint) else { throw FixtureError.invalidURL }
        return result
    }
    // ASCII-only fixture; compute every HNHBK size without the production serializer.
    private func reply(_ body: String, count: Int, number: Int) -> Data {
        let prefix = "HNHBK:1:3+"
        let tail = "+300+TESTDIALOG42+\(number)+TESTDIALOG42:\(number)'" + body + "HNHBS:\(count + 2):1+\(number)'"
        let size = String(prefix.utf8.count + 12 + tail.utf8.count)
        return Data((prefix + String(repeating: "0", count: 12 - size.count) + size + tail).utf8).base64EncodedData()
    }
    private func successfulBank(name: String = "Testbank") -> Bank {
        Bank([
            reply("HIRMG:2:2+0010::FIXTURE-ECHO TESTPRODUCTID'"
                  + "HIRMS:3:2:3+3050::FIXTURE-ECHO TESTPRODUCTID'"
                  + "HIRMS:4:2:4+3076::FIXTURE-ECHO TESTPRODUCTID'"
                  + "HIBPA:5:3:3+7+280:12345678+\(name)+1+1+300'", count: 4, number: 1),
            reply("HIRMG:2:2+0100::FIXTURE-ECHO TESTPRODUCTID'", count: 1, number: 2)
        ])
    }

    @Test func validatesURLsWithoutNormalizingTheEndpoint() async { await check {
        for value in [endpoint, "https://fints.testbank.example:443/fints",
                      "https://fints.testbank.example/fints/path?mode=probe&value=a%2Bb"] {
            equal(try KontorCommandLine.bankURL(value).absoluteString, value)
        }
        for value in ["http://fints.testbank.example/", "ftp://fints.testbank.example/", "https:///x",
                      "https://testuser:testuser@fints.testbank.example/", endpoint + "#fragment",
                      "https://fints.testbank.example:7000/", "fints.testbank.example"] {
            do {
                _ = try KontorCommandLine.bankURL(value)
                Issue.record("Expected URL usage error")
            } catch let error as CLIError {
                guard case .usage(let text) = error else { Issue.record("Expected URL usage error"); continue }
                equal(text.isEmpty, false)
                // Usage diagnostics may echo the user's argument; product IDs never enter real arguments.
            } catch { Issue.record("Wrong URL error type; contents withheld") }
        }
    } }

    @Test func shortHIBPASummaryHasExactOutputAndNoFeedbackText() async { await check {
        let bank = successfulBank()
        let result = try await KontorCommandLine.probe(bankCode: "12345678", url: url(), productID: productID,
                                               send: { try await bank.send($0) })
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
        equal(result, expected)
        hidden(result)
        equal(await bank.count, 2)
    } }

    @Test func echoedProductIDIsScrubbedFromEveryOccurrenceInSummary() async { await check {
        let bank = successfulBank(name: "Testbank TESTPRODUCTID TESTPRODUCTID")
        let result = try await KontorCommandLine.probe(bankCode: "12345678", url: url(), productID: productID,
                                               send: { try await bank.send($0) })
        equal(result.contains("Testbank <product-id> <product-id>"), true)
        hidden(result)
        equal(await bank.count, 2)
    } }

    @Test func everyProbeErrorIsScrubbedBeforeBecomingCLIError() async { await check {
        for scenario in 0..<3 {
            let bank = Bank([scenario == 0 ? Data("HNHBK:TESTPRODUCTID".utf8)
                             : reply("HIRMG:2:2+9800::FIXTURE-ECHO TESTPRODUCTID'", count: 1, number: 1)])
            do {
                _ = try await KontorCommandLine.probe(bankCode: "12345678", url: url(), productID: productID, send: {
                    if scenario == 2 { throw EchoError() }
                    return try await bank.send($0)
                })
                Issue.record("Expected failed probe")
            } catch let error as CLIError {
                guard case .failed(let text) = error else { Issue.record("Expected failed CLI error"); continue }
                equal(text.isEmpty, false)
                var dumped = ""
                dump(error, to: &dumped)
                for rendered in [text, String(describing: error), String(reflecting: error), dumped] { hidden(rendered) }
                if scenario == 2 { equal(text.contains("<product-id>"), true) }
            } catch { Issue.record("Wrong probe error type; contents withheld") }
            equal(await bank.count, scenario == 2 ? 0 : 1)
        }
    } }

    @Test func controlByteRefusalReportsCodesWithoutSendingEnd() async { await check {
        let prefix = "HNHBK:1:3+"
        let tail = "+300+unbekannt+1'HIRMG:2:2+9800::Synthetic stop"
            + "+9078::FIXTURE-ECHO\u{13} TESTPRODUCTID+3079::Synthetic note'HNHBS:3:1+1'"
        let size = String(prefix.utf8.count + 12 + tail.utf8.count)
        let wire = Data((prefix + String(repeating: "0", count: 12 - size.count) + size + tail).utf8)
        let bank = Bank([wire.base64EncodedData()])
        do {
            _ = try await KontorCommandLine.probe(bankCode: "12345678", url: url(), productID: productID, send: {
                let request = try FinTSMessage(parsing: FinTSHTTPBody.decode($0))
                equal(request.segments.map(\.id), ["HKIDN", "HKVVB", "HKTAN"])
                return try await bank.send($0)
            })
            Issue.record("Expected failed probe")
        } catch let error as CLIError {
            // KontorCommandLine.run maps this failure to exit status 1.
            guard case .failed(let text) = error else { Issue.record("Expected failed CLI error"); return }
            equal(text, "bank rejected dialog initialization: 9800, 9078, 3079")
            hidden(text)
            equal(text.contains("\u{13}"), false)
        } catch { Issue.record("Wrong probe error type; contents withheld") }
        equal(await bank.count, 1)
    } }

    @Test func compiledProductVersionFitsTheProtocolLimit() async { await check {
        _ = try FinTSProduct(id: "TESTPRODUCTID" + String(repeating: "X", count: 12),
                             version: KontorCommandLine.fintsProductVersion)
        equal(KontorCommandLine.fintsProductVersion, "0.1")
        equal(KontorCommandLine.fintsProductIDKey, "fints.product-id")
    } }

    private struct ProcessResult {
        let status: Int32
        let output: String
        let errors: String
    }
    private func command(_ arguments: [String], requireEgress: Bool = true) throws -> ProcessResult {
        let process = Process()
        process.executableURL = Bundle(for: TestBundle.self).bundleURL.deletingLastPathComponent().appendingPathComponent("kontor")
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["KONTOR_REQUIRE_EGRESS"] = requireEgress ? "1" : nil
        environment["KONTOR_DB"] = "/dev/null/kontor.db"
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning {
            process.terminate()
            throw FixtureError.processTimeout
        }
        process.waitUntilExit()
        return ProcessResult(status: process.terminationStatus,
                             output: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                             errors: String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    @Test func missingOrUnknownSubcommandPrintsUsageAndExitsTwo() async { await check {
        for arguments in [["fints"], ["fints", "unknown"]] {
            let result = try command(arguments)
            equal(result.status, 2)
            equal(result.output.contains("fints probe BLZ URL"), true)
            equal(result.output.contains("KONTOR_REQUIRE_EGRESS=1"), true)
            equal(result.errors, "")
            hidden(result.output)
        }
    } }

    @Test func wrongArgumentCountAndFlagsFailBeforeEgress() async { await check {
        for arguments in [[], ["12345678"], ["12345678", endpoint, "extra"], ["12345678", endpoint, "--probe"]] {
            let result = try command(["fints", "probe"] + arguments)
            equal(result.status, 1)
            equal(result.output, "")
            equal(result.errors.hasPrefix("kontor: "), true)
            equal(result.errors.contains("refusing to connect"), false)
            equal(result.errors.lowercased().contains("keychain"), false)
            hidden(result.errors)
        }
    } }

    @Test func invalidBankCodeFailsBeforeEgress() async { await check {
        let result = try command(["fints", "probe", "1234", endpoint])
        equal(result.status, 1)
        equal(result.output, "")
        equal(result.errors.lowercased().contains("bank code"), true)
        equal(result.errors.contains("8"), true)
        equal(result.errors.contains("refusing to connect"), false)
        hidden(result.errors)
    } }

    @Test func badURLIsRejectedBeforeEgress() async { await check {
        let result = try command(["fints", "probe", "12345678", "http://fints.testbank.example/"])
        equal(result.status, 1)
        equal(result.output, "")
        equal(result.errors.lowercased().contains("https"), true)
        equal(result.errors.contains("refusing to connect"), false)
        hidden(result.errors)
    } }

    @Test func strictEgressRefusesBeforeKeychainOrNetwork() async { await check {
        // A confined binary would not exercise refusal. Fail the precondition rather than contact anything.
        let confinement = try command(["egress"])
        let unconfined = confinement.status == 1 && confinement.output.hasPrefix("unconfined:")
        equal(unconfined, true)
        guard unconfined else { return }
        // fints commands require the allowlist whatever the environment says.
        for requireEgress in [true, false] {
            let result = try command(["fints", "probe", "12345678", endpoint], requireEgress: requireEgress)
            equal(result.status, 1)
            equal(result.output, "")
            equal(result.errors.hasPrefix("kontor: refusing to connect:"), true)
            equal(result.errors.lowercased().contains("keychain"), false)
            hidden(result.errors)
        }
    } }
}

// Foundation calls URLProtocol synchronously on its own queues. All shared mutable state is locked;
// these unchecked conformances bridge that Foundation callback boundary, not unsynchronized test state.
private final class ProbeProtocolState: @unchecked Sendable {
    enum Scenario: Sendable {
        case success, status(Int), notHTTP, declaredTooLarge, stream(Int), redirect(Int, crossHost: Bool), network(Int), unknownError
    }
    private let lock = NSLock()
    private var scenario: Scenario = .success
    private var requests: [URLRequest] = []
    func reset(_ next: Scenario) { lock.withLock { scenario = next; requests = [] } }
    func receive(_ request: URLRequest) -> Scenario {
        lock.withLock { requests.append(request); return scenario }
    }
    func captured() -> [URLRequest] { lock.withLock { requests } }
}

private final class ProbeURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = ProbeProtocolState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let scenario = Self.state.receive(request)
        guard let client, let url = request.url else { return }
        switch scenario {
        case .network(let code):
            client.urlProtocol(self, didFailWithError: URLError(URLError.Code(rawValue: code), userInfo: [
                NSLocalizedDescriptionKey: "TESTPRODUCTID", NSURLErrorFailingURLStringErrorKey: url.absoluteString
            ]))
            return
        case .unknownError:
            client.urlProtocol(self, didFailWithError: NSError(domain: "TESTPRODUCTID", code: 42,
                                                             userInfo: [NSLocalizedDescriptionKey: "TESTPRODUCTID"]))
            return
        case .notHTTP:
            client.urlProtocol(self, didReceive: URLResponse(url: url, mimeType: "text/plain", expectedContentLength: 0,
                                                           textEncodingName: nil), cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
            return
        default: break
        }
        let status: Int
        var headers = ["Content-Type": "text/plain"]
        switch scenario {
        case .status(let code): status = code
        case .redirect(let code, _): status = url.path == "/redirected" ? 200 : code
        default: status = 200
        }
        switch scenario {
        case .declaredTooLarge, .status:
            headers["Content-Length"] = String(FinTSHTTPBody.maximumBytes + 1)
        default: break
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        if case .redirect(_, let crossHost) = scenario, url.path != "/redirected" {
            let destination = URL(string: crossHost ? "https://redirect.fints.testbank.example/redirected"
                                                   : "https://fints.testbank.example/redirected")
            if let destination {
                client.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
            }
            // Supply the original response as well: it is consumed when the delegate refuses.
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
            return
        }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        switch scenario {
        case .stream(let count):
            var remaining = count
            let chunk = Data(repeating: 0x41, count: 65_536)
            while remaining > 0 {
                let amount = min(remaining, chunk.count)
                client.urlProtocol(self, didLoad: Data(chunk.prefix(amount)))
                remaining -= amount
            }
        case .success:
            client.urlProtocol(self, didLoad: Data("AA==".utf8))
        default: break
        }
        client.urlProtocolDidFinishLoading(self)
    }
}

extension ProbeCLITests {
    // Review change 3 specifies a configurable initializer but omits its argument label.
    // Contract used here: init(url: URL, configuration: URLSessionConfiguration) throws.
    private func transport(_ scenario: ProbeProtocolState.Scenario, endpoint: String? = nil) throws -> HTTPSTransport {
        ProbeURLProtocol.state.reset(scenario)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProbeURLProtocol.self]
        configuration.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "fints.testbank.example", "HTTPPort": 443]
        return try HTTPSTransport(url: url(endpoint), configuration: configuration)
    }
    private func transportFailure(_ transport: HTTPSTransport, expected: HTTPSError,
                                  sourceLocation: SourceLocation = #_sourceLocation) async {
        do {
            _ = try await transport.post(Data("AA==".utf8))
            Issue.record("Expected HTTPS transport failure", sourceLocation: sourceLocation)
        } catch {
            equal(error, expected, sourceLocation: sourceLocation)
            var dumped = ""
            dump(error, to: &dumped)
            for rendered in [String(describing: error), String(reflecting: error), dumped] {
                hidden(rendered, sourceLocation: sourceLocation)
                equal(rendered.contains("fints.testbank.example"), false, sourceLocation: sourceLocation)
            }
        }
        equal(ProbeURLProtocol.state.captured().count, 1, sourceLocation: sourceLocation)
    }

    @Test func transportPostsExactBodyAndUsesAFixedUserAgent() async { await check {
        let address = "https://fints.testbank.example/fints?mode=probe&value=a%2Bb"
        let client = try transport(.success, endpoint: address)
        defer { client.session.finishTasksAndInvalidate() }
        let body = Data("AA==".utf8)
        equal(try await client.post(body), body)
        equal(try await client.post(body), body)
        let requests = ProbeURLProtocol.state.captured()
        equal(requests.count, 2)
        for request in requests {
            equal(request.url?.absoluteString, address)
            equal(request.httpMethod, "POST")
            equal(request.value(forHTTPHeaderField: "Content-Type"), "text/plain")
            // URLSession can turn httpBody into a stream before delivering a request to URLProtocol.
            var observed = request.httpBody
            if observed == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 16)
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count >= 0 { observed = Data(buffer.prefix(count)) }
            }
            equal(observed, body)
            let agent = request.value(forHTTPHeaderField: "User-Agent") ?? ""
            equal(agent.isEmpty, false)
            for marker in ["CFNetwork", "Darwin", "Mac OS", productID] { equal(agent.contains(marker), false) }
        }
        equal(requests.first?.value(forHTTPHeaderField: "User-Agent"), requests.last?.value(forHTTPHeaderField: "User-Agent"))
    } }

    @Test func transportConfigurationIsEphemeralDirectAndBounded() async { await check {
        for client in [try transport(.success), try HTTPSTransport(url: url())] {
            defer { client.session.finishTasksAndInvalidate() }
            let configuration = client.session.configuration
            equal(configuration.identifier, nil)
            equal(configuration.urlCache == nil, true)
            equal(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
            equal(configuration.waitsForConnectivity, false)
            equal(configuration.timeoutIntervalForRequest, 30)
            equal(configuration.timeoutIntervalForResource, 60)
            equal(configuration.tlsMinimumSupportedProtocolVersion, .TLSv12)
            equal(configuration.connectionProxyDictionary?.isEmpty, true)
        }
    } }

    @Test func transportItselfRejectsNonHTTPS() async { await check {
        // Review change 1 does not prescribe an error case; only refusal and redaction are pinned.
        for address in ["http://fints.testbank.example/", "ftp://fints.testbank.example/"] {
            for configurable in [false, true] {
                ProbeURLProtocol.state.reset(.success)
                do {
                    let configuration = URLSessionConfiguration.ephemeral
                    configuration.protocolClasses = [ProbeURLProtocol.self]
                    let client: HTTPSTransport
                    if configurable { client = try HTTPSTransport(url: url(address), configuration: configuration) }
                    else { client = try HTTPSTransport(url: url(address)) }
                    client.session.finishTasksAndInvalidate()
                    Issue.record("Transport initializer accepted non-HTTPS URL")
                } catch {
                    var dumped = ""
                    dump(error, to: &dumped)
                    for rendered in [String(describing: error), String(reflecting: error), dumped] {
                        hidden(rendered)
                        equal(rendered.contains(address), false)
                    }
                }
                equal(ProbeURLProtocol.state.captured().count, 0)
            }
        }
    } }

    @Test func HTTPStatusesWinOverOversizedContentLengthAndAreNotRetried() async { await check {
        for status in [201, 204, 301, 302, 307, 308, 400, 403, 415, 500, 503] {
            let client = try transport(.status(status))
            defer { client.session.finishTasksAndInvalidate() }
            await transportFailure(client, expected: .status(status))
        }
    } }

    @Test func nonHTTPResponsesFailClosed() async { await check {
        let client = try transport(.notHTTP)
        defer { client.session.finishTasksAndInvalidate() }
        await transportFailure(client, expected: .notHTTP)
    } }

    @Test func excessiveDeclaredLengthIsRefusedEvenWithNoBody() async { await check {
        let client = try transport(.declaredTooLarge)
        defer { client.session.finishTasksAndInvalidate() }
        await transportFailure(client, expected: .tooLarge)
    } }

    @Test func streamingCapDoesNotDependOnContentLength() async { await check {
        let client = try transport(.stream(FinTSHTTPBody.maximumBytes + 1))
        defer { client.session.finishTasksAndInvalidate() }
        await transportFailure(client, expected: .tooLarge)
    } }

    @Test func exactlyTheStreamingCapIsAccepted() async { await check {
        let client = try transport(.stream(FinTSHTTPBody.maximumBytes))
        defer { client.session.finishTasksAndInvalidate() }
        equal(try await client.post(Data("AA==".utf8)).count, FinTSHTTPBody.maximumBytes)
        equal(ProbeURLProtocol.state.captured().count, 1)
    } }

    @Test func transportErrorsExposeOnlyNumericCodes() async { await check {
        for code in [-1001, -1003, -1004, -1200, -1202, -999] {
            let client = try transport(.network(code))
            defer { client.session.finishTasksAndInvalidate() }
            await transportFailure(client, expected: .network(code))
        }
        let client = try transport(.unknownError)
        defer { client.session.finishTasksAndInvalidate() }
        await transportFailure(client, expected: .network(URLError.unknown.rawValue))
    } }

    @Test func redirectsAreRefusedOnBothTheSameAndOtherHosts() async { await check {
        // A stub cannot establish TLS or prove the OS timeout behavior; those remain live checks.
        for status in [301, 302, 303, 307, 308] {
            for crossHost in [false, true] {
                let client = try transport(.redirect(status, crossHost: crossHost))
                defer { client.session.finishTasksAndInvalidate() }
                await transportFailure(client, expected: .status(status))
            }
        }
    } }
}

extension ProbeCLITests {
    @Test func transportDescriptionsDoNotExposeTheEndpoint() async { await check {
        let client = try transport(.success, endpoint: "https://fints.testbank.example/?echo=TESTPRODUCTID")
        defer { client.session.finishTasksAndInvalidate() }
        var dumped = ""
        dump(client, to: &dumped)
        for rendered in [String(describing: client), String(reflecting: client), dumped] {
            hidden(rendered)
            equal(rendered.contains("fints.testbank.example"), false)
        }
    } }
}
