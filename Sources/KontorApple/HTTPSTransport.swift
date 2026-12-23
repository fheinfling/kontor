// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import FinTSKit

/// PIN/TAN pp.16, 79. HTTP details are local policy: listed hosts only, direct TLS 1.2+, no redirects or retries.
public struct HTTPSTransport: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let url: URL
    let session: URLSession
    public init(url: URL, allowedHosts: AllowedHosts) throws(HTTPSError) {
        try self.init(url: url, allowedHosts: allowedHosts, configuration: .ephemeral)
    }
    init(url: URL, allowedHosts: AllowedHosts, configuration: URLSessionConfiguration) throws(HTTPSError) {
        guard url.scheme?.lowercased() == "https" else { throw .invalidURL }
        guard allowedHosts.contains(url) else { throw .hostNotAllowed }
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
    /// Lets running requests finish, then releases the session.
    public func close() { session.finishTasksAndInvalidate() }
    public func post(_ body: Data) async throws(HTTPSError) -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("kontor/\(FinTSProduct.kontorVersion)", forHTTPHeaderField: "User-Agent")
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
    public var description: String { "HTTPSTransport(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
public enum HTTPSError: Error, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case invalidURL, hostNotAllowed, network(Int), status(Int), notHTTP, tooLarge
    public var description: String {
        switch self {
        case .invalidURL: return "FinTS transport requires an https URL"
        case .hostNotAllowed:
            return "refusing to connect: the URL's host is not in the allowed-hosts list; check it against the "
                + "bank's published address, then add it on its own line to \(AllowedHosts.path)"
        case .notHTTP: return "bank response is not HTTP"
        case .tooLarge: return "bank response larger than \(FinTSHTTPBody.maximumBytes) bytes"
        case .status(let code):
            return "bank server answered HTTP \(code)"
                + ((300...399).contains(code) ? "; kontor follows no redirects; check the URL" : "")
        case .network(let code):
            let hint = switch code {
            case -1001: "; timed out"
            case -1003: "; host not found"
            case -1004: "; cannot connect"
            case -1206 ... -1200: "; TLS handshake or server certificate failed"
            default: ""
            }
            return "network error (URLError \(code))" + hint
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
