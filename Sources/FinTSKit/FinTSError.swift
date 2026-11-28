// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.

/// Lexical failures; offsets are relative to the supplied input. Formals H.1, pp.139–142.
public enum FinTSError: Error, Sendable, Equatable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    case syntax(SyntaxViolation, offset: Int)
    case limitExceeded(FinTSLimit)
    case invalidSegment(index: Int)
    case unrepresentable(FieldPosition)
    case invalidValue(FieldPosition, FinTSFormat)
    case missingValue(FieldPosition)
    case unexpectedField(FieldPosition)
    case unsupportedSegmentVersion(segmentID: String, segmentNumber: Int)
    case invalidMessage(MessageViolation)
    case invalidArgument(FinTSFormat)

    public var description: String {
        switch self {
        case .syntax(let violation, let offset): "FinTS syntax error \(violation) at byte \(offset)"
        case .limitExceeded(let limit): "FinTS limit exceeded: \(limit)"
        case .invalidSegment(let index): "FinTS invalid segment at index \(index)"
        case .unrepresentable(let position): "FinTS unrepresentable field at \(position)"
        case .invalidValue(let position, let format): "FinTS invalid \(format) at \(position)"
        case .missingValue(let position): "FinTS missing value at \(position)"
        case .unexpectedField(let position): "FinTS unexpected field at \(position)"
        case .unsupportedSegmentVersion(let id, let number):
            "FinTS unsupported segment version at \(validSegmentID(id) ? id : "<invalid>"):\(number)"
        case .invalidMessage(let violation): "FinTS invalid message: \(violation)"
        case .invalidArgument(let format): "FinTS invalid argument: \(format)"
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public enum FinTSFormat: String, Sendable, Equatable { case an, txt, num, dig, jn, dat, tim, wrt, cur, bin }
public enum MessageViolation: Sendable, Equatable {
    case missingHeader, invalidHeader, unsupportedVersion, sizeMismatch,
         missingTrailer, invalidTrailer, messageNumberMismatch, invalidEnvelope,
         misplacedControlSegment, segmentNumbering, messageFeedbackCount
}

public enum SyntaxViolation: Sendable, Equatable {
    case unexpectedEnd, invalidEscape, invalidCharacter, invalidBinaryLength,
         binaryLengthExceedsInput, misplacedBinary, invalidSegmentHeader
}

/// Resource caps; the segment bound follows Formals F, p.132. Other caps are local policy.
public enum FinTSLimit: Sendable, Equatable {
    case messageBytes, segments, fields
    public var value: Int {
        switch self {
        case .messageBytes: 16_777_216
        case .segments: 999
        case .fields: 250_000
        }
    }
}

/// Coordinates use Formals H.1, p.139 numbering; element 1 is the header.
public struct FieldPosition: Sendable, Equatable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public var segmentID: String
    public var segmentNumber: Int
    public var element: Int
    public var component: Int

    public init(segmentID: String, segmentNumber: Int, element: Int, component: Int) {
        self.segmentID = segmentID
        self.segmentNumber = segmentNumber
        self.element = element
        self.component = component
    }
    public var description: String {
        "\(validSegmentID(segmentID) ? segmentID : "<invalid>"):\(segmentNumber) element \(element) component \(component)"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
