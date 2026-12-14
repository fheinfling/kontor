// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

enum Byte {
    static let elementSeparator = UInt8(ascii: "+")
    static let componentSeparator = UInt8(ascii: ":")
    static let segmentTerminator = UInt8(ascii: "'")
    static let escape = UInt8(ascii: "?")
    static let binaryMarker = UInt8(ascii: "@")
    static let zero = UInt8(ascii: "0")
    static let nine = UInt8(ascii: "9")
    static let uppercaseA = UInt8(ascii: "A")
    static let uppercaseZ = UInt8(ascii: "Z")
    static let lineFeed = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")
    static let space = UInt8(ascii: " ")
    static let tilde = UInt8(ascii: "~")
    static let extendedTextRange: ClosedRange<UInt32> = 0xA1...0xFF
}

/// Component representation. Formals H.1, pp.139–142.
public enum Field: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case text(String)
    case binary(Data)
    public var description: String {
        switch self {
        case .text: "Field.text(<redacted>)"
        case .binary: "Field.binary(<redacted>)"
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Header and positional elements. Formals F, pp.131–132; H.1, pp.139–142.
public struct Segment: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var id: String
    public var number: Int
    public var version: Int
    public var reference: Int?
    public var elements: [[Field]]

    public init(id: String, number: Int, version: Int, reference: Int? = nil, elements: [[Field]]) {
        self.id = id
        self.number = number
        self.version = version
        self.reference = reference
        self.elements = elements
    }
    /// Element 2 is the first body element; component numbering starts at 1. Absent positions return nil.
    public func field(_ element: Int, _ component: Int = 1) -> Field? {
        guard element >= 2, component >= 1, element - 2 < elements.count else { return nil }
        let fields = elements[element - 2]
        return component - 1 < fields.count ? fields[component - 1] : nil
    }
    public var description: String {
        "Segment(\(validSegmentID(id) ? id : "<invalid>"):\(number):\(version), \(elements.count) elements)"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

func validSegmentID(_ id: String) -> Bool {
    let bytes = id.utf8
    // Formals A p.16; F p.131.
    guard (1...6).contains(bytes.count), let first = bytes.first,
          [UInt8(ascii: "H"), UInt8(ascii: "B"), UInt8(ascii: "D"),
           UInt8(ascii: "G"), UInt8(ascii: "V"), UInt8(ascii: "X")].contains(first) else { return false }
    return bytes.allSatisfy { (Byte.uppercaseA...Byte.uppercaseZ).contains($0) || (Byte.zero...Byte.nine).contains($0) }
}

func allowedScalar(_ value: UInt32) -> Bool {
    value == UInt32(Byte.lineFeed) || value == UInt32(Byte.carriageReturn)
        || (UInt32(Byte.space)...UInt32(Byte.tilde)).contains(value) || Byte.extendedTextRange.contains(value)
}
private func delimiter(_ byte: UInt8) -> Bool {
    byte == Byte.elementSeparator || byte == Byte.componentSeparator || byte == Byte.segmentTerminator
}
private func syntaxByte(_ byte: UInt8) -> Bool { delimiter(byte) || byte == Byte.escape || byte == Byte.binaryMarker }

/// Byte syntax and Latin-1 boundary. Formals H.1, pp.139–142; B.1, p.17; I.3, p.188.
public enum FinTSSyntax {
    /// Received text maps every byte to the same Latin-1 scalar. Typed readers remain strict by default.
    /// Serialization can throw `.unrepresentable` for received text outside the sendable repertoire.
    public static func parse(_ data: Data) throws(FinTSError) -> [Segment] {
        try parseLocated(data).segments
    }
    /// `fieldsUsed` continues a budget already spent, so nested payloads share one `FinTSLimit.fields`.
    static func parseLocated(_ data: Data, fieldsUsed: Int = 0) throws(FinTSError)
        -> (segments: [Segment], starts: [Int], fields: Int) {
        guard data.count <= FinTSLimit.messageBytes.value else { throw .limitExceeded(.messageBytes) }
        var lexer = Lexer(bytes: Array(data), fields: fieldsUsed)
        let segments = try lexer.parse()
        return (segments, lexer.starts, lexer.fields)
    }
    public static func serialize(_ segments: [Segment]) throws(FinTSError) -> Data {
        var writer = Writer()
        for (index, segment) in segments.enumerated() {
            guard index < FinTSLimit.segments.value else { throw .limitExceeded(.segments) }
            guard validSegmentID(segment.id), (1...999).contains(segment.number),
                  (0...999).contains(segment.version), segment.reference.map({ (1...999).contains($0) }) ?? true
            else { throw .invalidSegment(index: index) }
            try writer.countFields(segment.reference == nil ? 3 : 4)
            try writer.append("\(segment.id):\(segment.number):\(segment.version)".utf8)
            if let reference = segment.reference { try writer.append(":\(reference)".utf8) }
            for (elementIndex, element) in segment.elements.enumerated() {
                guard !element.isEmpty else { throw .invalidSegment(index: index) }
                try writer.append(Byte.elementSeparator)
                for (componentIndex, field) in element.enumerated() {
                    try writer.countFields(1)
                    if componentIndex > 0 { try writer.append(Byte.componentSeparator) }
                    let position = FieldPosition(segmentID: segment.id, segmentNumber: segment.number,
                                                 element: elementIndex + 2, component: componentIndex + 1)
                    try writer.append(field, at: position)
                }
            }
            try writer.append(Byte.segmentTerminator)
        }
        return writer.data
    }
}

private struct Lexer {
    let bytes: [UInt8]
    var fields: Int
    var index = 0
    var starts: [Int] = []
    init(bytes: [UInt8], fields: Int) { self.bytes = bytes; self.fields = fields }

    mutating func parse() throws(FinTSError) -> [Segment] {
        guard !bytes.isEmpty else { throw .syntax(.unexpectedEnd, offset: 0) }
        var segments: [Segment] = []
        while index < bytes.count {
            guard segments.count < FinTSLimit.segments.value else { throw .limitExceeded(.segments) }
            let start = index
            starts.append(start)
            let header = try element()
            let text = header.compactMap { if case .text(let value) = $0 { value } else { nil as String? } }
            guard (3...4).contains(text.count), text.count == header.count, validSegmentID(text[0]),
                  let number = headerNumber(text[1]), number > 0, let version = headerNumber(text[2])
            else { throw .syntax(.invalidSegmentHeader, offset: start) }
            var reference: Int?
            if text.count == 4, !text[3].isEmpty {
                guard let value = headerNumber(text[3]), value > 0 else { throw .syntax(.invalidSegmentHeader, offset: start) }
                reference = value
            }
            var elements: [[Field]] = []
            // element() leaves index at a checked '+' or apostrophe.
            while index < bytes.count, bytes[index] == Byte.elementSeparator {
                index += 1
                elements.append(try element())
            }
            segments.append(Segment(id: text[0], number: number, version: version,
                                    reference: reference, elements: elements))
            index += 1
        }
        return segments
    }

    private func headerNumber(_ text: String) -> Int? {
        let digits = text.utf8
        guard (1...3).contains(digits.count), let first = digits.first, first != Byte.zero || digits.count == 1,
              digits.allSatisfy({ (Byte.zero...Byte.nine).contains($0) }) else { return nil }
        return Int(text)
    }

    mutating func element() throws(FinTSError) -> [Field] {
        var result: [Field] = []
        while true {
            guard fields < FinTSLimit.fields.value else { throw .limitExceeded(.fields) }
            fields += 1
            result.append(try component())
            guard index < bytes.count else { throw .syntax(.unexpectedEnd, offset: index) }
            if bytes[index] != Byte.componentSeparator { return result }
            index += 1
        }
    }

    mutating func component() throws(FinTSError) -> Field {
        if index < bytes.count, bytes[index] == Byte.binaryMarker { return try binary() }
        var scalars: [Unicode.Scalar] = []
        while index < bytes.count {
            let byte = bytes[index]
            if delimiter(byte) { break }
            if byte == Byte.binaryMarker { throw .syntax(.misplacedBinary, offset: index) }
            if byte == Byte.escape {
                guard index + 1 < bytes.count, syntaxByte(bytes[index + 1])
                else { throw .syntax(.invalidEscape, offset: index) }
                index += 1
            }
            scalars.append(Unicode.Scalar(bytes[index]))
            index += 1
        }
        return .text(String(String.UnicodeScalarView(scalars)))
    }

    mutating func binary() throws(FinTSError) -> Field {
        let start = index
        index += 1
        var length = 0
        var digits = 0
        while index < bytes.count, bytes[index] != Byte.binaryMarker {
            let byte = bytes[index]
            guard (Byte.zero...Byte.nine).contains(byte), digits < 9
            else { throw .syntax(.invalidBinaryLength, offset: start) }
            // Nine digits bound this arithmetic below one billion, including on 32-bit platforms.
            length = length * 10 + Int(byte - Byte.zero)
            digits += 1
            index += 1
        }
        guard index < bytes.count else { throw .syntax(.unexpectedEnd, offset: index) }
        guard digits > 0 else { throw .syntax(.invalidBinaryLength, offset: start) }
        index += 1
        guard length <= bytes.count - index else { throw .syntax(.binaryLengthExceedsInput, offset: start) }
        let end = index + length
        let payload = Data(bytes[index..<end])
        index = end
        if index < bytes.count, !delimiter(bytes[index]) { throw .syntax(.misplacedBinary, offset: index) }
        return .binary(payload)
    }
}

private struct Writer {
    var data = Data()
    var fields = 0

    mutating func countFields(_ count: Int) throws(FinTSError) {
        guard count <= FinTSLimit.fields.value - fields else { throw .limitExceeded(.fields) }
        fields += count
    }
    mutating func append(_ byte: UInt8) throws(FinTSError) {
        guard data.count < FinTSLimit.messageBytes.value else { throw .limitExceeded(.messageBytes) }
        data.append(byte)
    }
    mutating func append(_ bytes: some Collection<UInt8>) throws(FinTSError) {
        guard bytes.count <= FinTSLimit.messageBytes.value - data.count else { throw .limitExceeded(.messageBytes) }
        data.append(contentsOf: bytes)
    }
    mutating func append(_ field: Field, at position: FieldPosition) throws(FinTSError) {
        switch field {
        case .text(let text):
            for scalar in text.unicodeScalars {
                guard allowedScalar(scalar.value) else { throw .unrepresentable(position) }
                let byte = UInt8(scalar.value)
                if syntaxByte(byte) { try append(Byte.escape) }
                try append(byte)
            }
        case .binary(let payload):
            try append("@\(payload.count)@".utf8)
            try append(payload)
        }
    }
}
