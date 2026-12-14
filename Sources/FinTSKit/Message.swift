// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

let messageSizeField = 10..<22, messageSizeWidth = messageSizeField.count // Formals B.5, p.23; F, p.128.
private let messageBodyLimit = 997, envelopedBodyLimit = 995 // Formals B.8, p.41; F, p.132.
private let encryptionHeaderNumber = 998, encryptedDataNumber = 999 // Formals B.8, p.41; HBCI B.5.3–B.5.4, pp.45–46.
private let messageNumbers = 1...9999 // Formals F, p.128.
private let dialogIDLength = 1...30 // Formals B.4.2, p.22.
private let maximumMessageVersion = 999 // Formals B.5, p.23.
/// Formals F, pp.115–116. Reference matching belongs to the dialog layer.
public struct MessageReference: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var dialogID: String
    public var messageNumber: Int
    public init(dialogID: String, messageNumber: Int) { self.dialogID = dialogID; self.messageNumber = messageNumber }
    public var description: String { "MessageReference(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
private func isValidDialogID(_ text: String) -> Bool { dialogIDLength.contains(text.unicodeScalars.count) && isAN(text) }
private func isControlSegment(_ segment: Segment) -> Bool { ["HNHBK", "HNHBS", "HNVSK", "HNVSD"].contains(segment.id) }

/// Framing: Formals B.5, pp.23–24; B.8, pp.41–42; F, p.128.
/// Envelope: Security HBCI B.5.3–B.5.4, pp.45–46; PIN/TAN B.9.10, p.79.
/// HNVSK contents remain opaque until the dialog layer; no cryptography is performed here.
public struct FinTSMessage: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var dialogID: String
    public var messageNumber: Int
    public var reference: MessageReference?
    public var encryptionHeader: Segment?
    public var segments: [Segment]
    public init(dialogID: String, messageNumber: Int, reference: MessageReference? = nil,
                encryptionHeader: Segment? = nil, segments: [Segment]) {
        self.dialogID = dialogID; self.messageNumber = messageNumber; self.reference = reference
        self.encryptionHeader = encryptionHeader; self.segments = segments
    }
    /// Any thrown error on a bank response is fatal: stop and never resend the PIN.
    /// After parsing, inspect feedback(); any `.error` entry also means stop, never resend the PIN.
    public init(parsing data: Data) throws(FinTSError) {
        guard data.count <= FinTSLimit.messageBytes.value else { throw .limitExceeded(.messageBytes) }
        guard data.starts(with: "HNHBK:1:".utf8) else { throw .invalidMessage(.missingHeader) }
        let (outer, starts, outerFields) = try FinTSSyntax.parseLocated(data)
        guard let first = outer.first else { throw .invalidMessage(.missingHeader) }
        let header = try Self.header(first)
        guard header.version == 300 else { throw .invalidMessage(.unsupportedVersion) }
        guard header.size == data.count else { throw .invalidMessage(.sizeMismatch) }
        guard outer.count >= 2, let trailer = outer.last, trailer.id == "HNHBS"
        else { throw .invalidMessage(.missingTrailer) }
        guard trailer.version == 1, trailer.reference == nil, trailer.elements.count == 1,
              trailer.elements[0].count == 1, let number = try? trailer.num(2), messageNumbers.contains(number)
        else { throw .invalidMessage(.invalidTrailer) }
        guard number == header.number else { throw .invalidMessage(.messageNumberMismatch) }
        var body = Array(outer.dropFirst().dropLast())
        var encryption: Segment?
        if outer[1].id == "HNVSK" {
            guard outer.count == 4, outer[1].number == encryptionHeaderNumber, outer[1].version == 3, outer[1].reference == nil,
                  outer[2].id == "HNVSD", outer[2].number == encryptedDataNumber, outer[2].version == 1, outer[2].reference == nil,
                  outer[2].elements.count == 1, outer[2].elements[0].count == 1,
                  case .binary(let payload) = outer[2].elements[0][0], !payload.isEmpty
            else { throw .invalidMessage(.invalidEnvelope) }
            // The lexer measured the trailer start; only HNVSD's terminator follows its payload.
            let payloadStart = starts[3] - 1 - payload.count
            // The payload continues the outer field count, so nesting cannot reset the cap.
            do { body = try FinTSSyntax.parseLocated(payload, fieldsUsed: outerFields).segments } catch {
                if case .syntax(let violation, let offset) = error { throw .syntax(violation, offset: payloadStart + offset) }
                throw error
            }
            encryption = outer[1]
        }
        guard !body.contains(where: isControlSegment) else { throw .invalidMessage(.misplacedControlSegment) }
        guard body.enumerated().allSatisfy({ $0.element.number == $0.offset + 2 }),
              trailer.number == body.count + 2, encryption == nil || trailer.number <= envelopedBodyLimit + 2
        else { throw .invalidMessage(.segmentNumbering) }
        self.init(dialogID: header.dialog, messageNumber: header.number, reference: header.reference,
                  encryptionHeader: encryption, segments: body)
    }
    private static func header(_ segment: Segment) throws(FinTSError)
        -> (size: Int, version: Int, dialog: String, number: Int, reference: MessageReference?) {
        do {
            guard segment.version == 3, segment.reference == nil, (4...5).contains(segment.elements.count),
                  segment.elements.prefix(4).allSatisfy({ $0.count == 1 }),
                  let size = try segment.dig(2), size.utf8.count == messageSizeWidth, let count = Int(size),
                  let version = try segment.num(3), version <= maximumMessageVersion,
                  let dialog = try segment.an(4), isValidDialogID(dialog),
                  let number = try segment.num(5), messageNumbers.contains(number)
            else { throw FinTSError.invalidMessage(.invalidHeader) }
            var reference: MessageReference?
            if segment.elements.count == 5 && segment.elements[4] != [.text("")] {
                guard segment.elements[4].count == 2, let id = try segment.an(6), isValidDialogID(id),
                      let ref = try segment.num(6, 2), messageNumbers.contains(ref)
                else { throw FinTSError.invalidMessage(.invalidHeader) }
                reference = MessageReference(dialogID: id, messageNumber: ref)
            }
            return (count, version, dialog, number, reference)
        } catch { throw .invalidMessage(.invalidHeader) }
    }
    /// Assigns segment numbers and measures wrapped Latin-1 bytes. Boundary spaces are rejected, never trimmed.
    public func serialized() throws(FinTSError) -> Data {
        guard isValidDialogID(dialogID), !boundarySpace(dialogID), messageNumbers.contains(messageNumber),
              reference.map({ isValidDialogID($0.dialogID) && !boundarySpace($0.dialogID)
                  && messageNumbers.contains($0.messageNumber) }) ?? true
        else { throw .invalidMessage(.invalidHeader) }
        guard !segments.contains(where: isControlSegment) else { throw .invalidMessage(.misplacedControlSegment) }
        if let encryptionHeader {
            guard encryptionHeader.id == "HNVSK", encryptionHeader.version == 3, !segments.isEmpty
            else { throw .invalidMessage(.invalidEnvelope) }
        }
        guard segments.count <= (encryptionHeader == nil ? messageBodyLimit : envelopedBodyLimit) else { throw .limitExceeded(.segments) }
        var body = segments.enumerated().map { index, original in
            var segment = original
            segment.number = index + 2
            return segment
        }
        let trailer = Segment(id: "HNHBS", number: segments.count + 2, version: 1, elements: [[.text(String(messageNumber))]])
        if var encryption = encryptionHeader {
            let payload = try Self.encode(body)
            encryption.number = encryptionHeaderNumber; encryption.reference = nil
            body = [encryption, Segment(id: "HNVSD", number: encryptedDataNumber, version: 1, elements: [[.binary(payload)]])]
        }
        var fields: [[Field]] = [[.text(paddedDigits(0, width: messageSizeWidth))], [.text("300")], [.text(dialogID)], [.text(String(messageNumber))]]
        if let reference { fields.append([.text(reference.dialogID), .text(String(reference.messageNumber))]) }
        let header = Segment(id: "HNHBK", number: 1, version: 3, elements: fields)
        var wire = try Self.encode([header] + body + [trailer])
        wire.replaceSubrange(messageSizeField, with: paddedDigits(wire.count, width: messageSizeWidth).utf8)
        return wire
    }
    private static func encode(_ segments: [Segment]) throws(FinTSError) -> Data {
        // Formals B.4.1, p.21. The lexical serializer still supports receive-side fixpoints.
        for segment in segments {
            for (elementIndex, fields) in segment.elements.enumerated() {
                for (componentIndex, field) in fields.enumerated() {
                    if case .text(let text) = field, boundarySpace(text) { throw .unrepresentable(segment.position(elementIndex + 2, componentIndex + 1)) }
                }
            }
        }
        return try FinTSSyntax.serialize(segments)
    }
    public var description: String { "FinTSMessage(\(segments.count) segments, encrypted: \(encryptionHeader != nil))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
