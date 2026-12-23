// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import KontorApple
@testable import KontorCLI

private final class ProbeProtocolState: @unchecked Sendable {
    enum Response: Sendable {
        case success
        case redirect
    }
    private let lock = NSLock()
    private var response = Response.success
    private var requests: [URLRequest] = []

    func reset(_ response: Response) { lock.withLock { self.response = response; requests = [] } }
    func record(_ request: URLRequest) -> Response { lock.withLock { requests.append(request); return response } }
    func recorded() -> [URLRequest] { lock.withLock { requests } }
}

private final class ProbeURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = ProbeProtocolState()
    // Claim every request, including unexpected redirects: the tests cannot reach the network.
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let plan = Self.state.record(request)
        switch plan {
        case .success:
            respond(url, status: 200, body: Data())
        case .redirect:
            if url.path == "/redirect-target" {
                respond(url, status: 200, body: Data("unexpected redirect".utf8))
            } else if let destination = URL(string: "https://fints.testbank.example/redirect-target"),
                      let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                                     headerFields: ["Location": destination.absoluteString]) {
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    private func respond(_ url: URL, status: Int, body: Data) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Local HTTP assumptions; TLS requirement: Security PIN/TAN, pp.16, 79; Formals, p.192.
@Suite(.serialized)
struct HTTPSTransportTests {
    private enum FixtureFailure: Error { case invalidURL }
    private let address = "https://fints.testbank.example/"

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
    private func transport(_ response: ProbeProtocolState.Response) throws -> HTTPSTransport {
        ProbeURLProtocol.state.reset(response)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProbeURLProtocol.self]
        guard let url = URL(string: address) else { throw FixtureFailure.invalidURL }
        return try HTTPSTransport(url: url, allowedHosts: listed, configuration: configuration)
    }
    private func fails(_ expected: HTTPSError, sourceLocation: SourceLocation = #_sourceLocation,
                       _ body: () async throws -> Data) async {
        do {
            _ = try await body()
            Issue.record("Expected transport failure", sourceLocation: sourceLocation)
        } catch let error as HTTPSError {
            equal(error, expected, sourceLocation: sourceLocation)
            var dumped = ""
            dump(error, to: &dumped)
            let redacted = [String(describing: error), String(reflecting: error), dumped].allSatisfy {
                !$0.contains(address)
            }
            #expect(redacted, sourceLocation: sourceLocation)
        } catch { Issue.record("Unexpected error type; contents withheld", sourceLocation: sourceLocation) }
    }

    @Test func requestPinsUserAgentLanguageAndEncoding() async {
        await check {
            let connection = try transport(.success)
            defer { connection.session.finishTasksAndInvalidate() }
            _ = try await connection.post(Data())
            let request = ProbeURLProtocol.state.recorded().first
            equal(request?.value(forHTTPHeaderField: "User-Agent"), "kontor/0.1")
            equal(request?.value(forHTTPHeaderField: "Accept-Language"), "en")
            equal(request?.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
        }
    }

    @Test func sessionNeitherStoresNorSendsCookies() async {
        await check {
            let connection = try transport(.success)
            defer { connection.session.finishTasksAndInvalidate() }
            let configuration = connection.session.configuration
            equal(configuration.httpCookieStorage == nil, true)
            equal(configuration.httpShouldSetCookies, false)
        }
    }

    @Test func fileURLFailsWithInvalidURL() async {
        await check {
            guard let url = URL(string: "file:///tmp/testbank") else { throw FixtureFailure.invalidURL }
            do {
                let connection = try HTTPSTransport(url: url, allowedHosts: listed)
                connection.session.finishTasksAndInvalidate()
                Issue.record("Expected scheme rejection")
            } catch let error as HTTPSError { equal(error, .invalidURL) }
            catch { Issue.record("Unexpected error type; contents withheld") }
        }
    }

    @Test func redirectCallbackCannotCreateAnotherRequest() async {
        await check {
            let connection = try transport(.redirect)
            defer { connection.session.finishTasksAndInvalidate() }
            await fails(.status(302)) { try await connection.post(Data()) }
            equal(ProbeURLProtocol.state.recorded().count, 1)
            // Control: this same stub follows the redirect without the transport's delegate.
            ProbeURLProtocol.state.reset(.redirect)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ProbeURLProtocol.self]
            let control = URLSession(configuration: configuration)
            defer { control.finishTasksAndInvalidate() }
            guard let url = URL(string: address) else { throw FixtureFailure.invalidURL }
            let (_, response) = try await control.data(from: url)
            equal((response as? HTTPURLResponse)?.statusCode, 200)
            equal(ProbeURLProtocol.state.recorded().count, 2)
        }
    }
}
