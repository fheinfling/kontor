// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import FinTSKit

/// PIN/TAN pp.16, 79. HTTP details are local policy: direct TLS 1.2+, no redirects or retries.
struct HTTPSTransport: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let url: URL
    let session: URLSession
    init(url: URL) throws(HTTPSError) { try self.init(url: url, configuration: .ephemeral) }
    init(url: URL, configuration: URLSessionConfiguration) throws(HTTPSError) {
        guard url.scheme?.lowercased() == "https" else { throw .invalidURL }
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        self.url = url
        session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }
    func post(_ body: Data) async throws(HTTPSError) -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("kontor/\(KontorCommandLine.fintsProductVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse else { throw HTTPSError.notHTTP }
            guard response.statusCode == 200 else { throw HTTPSError.status(response.statusCode) }
            guard response.expectedContentLength <= FinTSHTTPBody.maximumBytes else { throw HTTPSError.tooLarge }
            var result = Data()
            for try await byte in bytes {
                guard result.count < FinTSHTTPBody.maximumBytes else { throw HTTPSError.tooLarge }
                result.append(byte)
            }
            return result
        } catch let error as HTTPSError { throw error }
        catch let error as URLError { throw .network(error.code.rawValue) }
        catch { throw .network(URLError.unknown.rawValue) }
    }
    var description: String { "HTTPSTransport(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
enum HTTPSError: Error, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case invalidURL, network(Int), status(Int), notHTTP, tooLarge
    var description: String {
        switch self {
        case .invalidURL: return "FinTS transport requires an https URL"
        case .notHTTP: return "bank response is not HTTP"
        case .tooLarge: return "bank response larger than \(FinTSHTTPBody.maximumBytes) bytes"
        case .status(let code):
            return "bank server answered HTTP \(code)"
                + ((300...399).contains(code) ? "; kontor follows no redirects; check the URL" : "")
        case .network(let code):
            let hint = switch code {
            case -1001: "; timed out"
            case -1003: "; host not found"
            case -1004: "; cannot connect; if confined, check the host in /etc/pf.anchors/kontor.hosts"
            case -1206 ... -1200: "; TLS handshake or server certificate failed"
            default: ""
            }
            return "network error (URLError \(code))" + hint
        }
    }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}
