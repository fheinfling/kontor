// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// Formals F, pp.119, 121–122; PIN/TAN p.16. HTTPS base64 is a transport assumption.
public enum FinTSHTTPBody {
    public static let maximumBytes = 2 * FinTSLimit.messageBytes.value
    public static func encode(_ message: Data) -> Data { message.base64EncodedData() }
    public static func decode(_ body: Data) throws(FinTSDialogError) -> Data {
        guard body.count <= maximumBytes else { throw .bodyTooLarge }
        guard !body.starts(with: "HNHBK:".utf8) else { throw .bodyIsRawFinTS }
        let stripped = body.filter { ![0x20, 0x09, 0x0D, 0x0A].contains($0) }
        guard !stripped.isEmpty, let decoded = Data(base64Encoded: stripped),
              decoded.base64EncodedData() == stripped else { throw .bodyNotBase64 }
        var trimmed = decoded
        while trimmed.last == 0x0D || trimmed.last == 0x0A { trimmed.removeLast() }
        return trimmed.last == Byte.segmentTerminator ? trimmed : decoded
    }
}
