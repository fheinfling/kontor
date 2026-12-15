// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
private let feedbackEntryLimit = 99, firstExcessFeedbackElement = feedbackEntryLimit + 2 // Formals B.7, pp.32–33.
private let feedbackComponentLimit = 13, firstExcessFeedbackComponent = feedbackComponentLimit + 1 // Formals F, p.129.
private let feedbackCodeWidth = 4 // Formals F, pp.129–130.
/// Formals B.7, pp.32–36; F, pp.129–130. Text and positional parameters remain verbatim.
public struct Feedback: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum Scope: Sendable, Equatable { case message, segment(Int) }
    public enum Kind: Sendable, Equatable { case success, warning, error }
    public internal(set) var scope: Scope
    public internal(set) var code: String
    /// Lossless Latin-1 receive text. Client decisions use codes only, never text comparison.
    /// kontor prints codes only, never this bank-supplied free text. Before any future display,
    /// replace C0 (including NUL), DEL and C1 characters to prevent terminal injection.
    public internal(set) var text: String
    public internal(set) var referenceElement: String?
    /// Verbatim while uninterpreted. Before acting on or echoing a parameter, use a strict typed
    /// reader at its source position; malformed values must fail with `.invalidValue` before sending.
    public internal(set) var parameters: [String]
    /// The feedback element, component 1; parameter n is component n + 3 (Formals F, p.129).
    var source: FieldPosition
    public var kind: Kind { code.first == "0" ? .success : (code.first == "3" ? .warning : .error) }
    /// Parameter `index` (from 1) through a strict reader: `.dig` or `.an`, then `valid`; else `.invalidValue` at its
    /// own position. Absent or empty returns nil.
    func parameter(_ index: Int, _ format: FinTSFormat, _ valid: (String) -> Bool) throws(FinTSError) -> String? {
        guard parameters.indices.contains(index - 1), !parameters[index - 1].isEmpty else { return nil }
        let value = parameters[index - 1]
        guard format == .dig ? isDigits(value) : (format == .an && isAN(value)), valid(value) else {
            var position = source
            position.component = index + 3
            throw .invalidValue(position, format)
        }
        return value
    }
    public var description: String { "Feedback(\(code))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
extension FinTSMessage {
    /// Any thrown error on a bank response is fatal: stop and never resend the PIN.
    /// Any `.error` entry means failure regardless of other entries: stop, never resend the PIN.
    /// Order, duplicate references and class combinations are preserved. Text and parameters
    /// retain all Latin-1 bytes. Element references remain strict `an` values.
    public func feedback() throws(FinTSError) -> [Feedback] {
        guard segments.filter({ $0.id == "HIRMG" }).count == 1 else { throw .invalidMessage(.messageFeedbackCount) }
        var result: [Feedback] = []
        for segment in segments where segment.id == "HIRMG" || segment.id == "HIRMS" {
            guard segment.version == 2 else { throw .unsupportedSegmentVersion(segmentID: segment.id, segmentNumber: segment.number) }
            var scope = Feedback.Scope.message
            if segment.id == "HIRMS" {
                guard let reference = segment.reference else { throw .missingValue(segment.position(1, 4)) }
                scope = .segment(reference)
            }
            // Formals H.1.5, p.141.
            let elements = segment.elements[...].dropLast(segment.elements.reversed().prefix { $0 == [.text("")] }.count)
            guard !elements.isEmpty else { throw .missingValue(segment.position(2)) }
            guard elements.count <= feedbackEntryLimit else { throw .unexpectedField(segment.position(firstExcessFeedbackElement)) }
            for (elementIndex, fields) in elements.enumerated() {
                let element = elementIndex + 2
                guard fields.count <= feedbackComponentLimit else { throw .unexpectedField(segment.position(element, firstExcessFeedbackComponent)) }
                guard let code = try segment.dig(element) else { throw .missingValue(segment.position(element)) }
                guard code.utf8.count == feedbackCodeWidth else { throw .invalidValue(segment.position(element), .dig) }
                let reference = try segment.an(element, 2)
                guard let text = try segment.feedbackText(element, 3) else { throw .missingValue(segment.position(element, 3)) }
                var parameters: [String] = []
                for componentIndex in fields.indices.dropFirst(3) { parameters.append(try segment.feedbackText(element, componentIndex + 1) ?? "") }
                result.append(Feedback(scope: scope, code: code, text: text, referenceElement: reference,
                                       parameters: parameters, source: segment.position(element)))
            }
        }
        return result
    }
}
private extension Segment {
    func feedbackText(_ element: Int, _ component: Int) throws(FinTSError) -> String? {
        try read(element, component, .an, verbatim: true) { $0 }
    }
}
