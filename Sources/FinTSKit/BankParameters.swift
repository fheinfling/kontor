// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// Formals D.2, p.87; F, p.134. Only displayed HIBPA fields are read.
public struct BankParameters: Sendable, Equatable, CustomStringConvertible,
                              CustomDebugStringConvertible, CustomReflectable {
    public let bpdVersion: Int
    public let bankCode: String, bankName: String
    public let fintsVersions: [Int]
    init(segments: [Segment]) throws(FinTSError) {
        // AnonymousDialog requires exactly one HIBPA before calling this initializer.
        // Defensive only: segment 0 denotes an absent segment, not a position in a parsed message.
        guard let bank = segments.first(where: { $0.id == "HIBPA" }) else {
            throw .missingValue(FieldPosition(segmentID: "HIBPA", segmentNumber: 0, element: 2, component: 1))
        }
        guard bank.version == 3
        else { throw .unsupportedSegmentVersion(segmentID: bank.id, segmentNumber: bank.number) }
        bpdVersion = try required(bank.num(2), bank.position(2))
        bankCode = try required(bank.an(3, 2), bank.position(3, 2))
        bankName = try required(bank.an(4), bank.position(4))
        let count = bank.elements.count >= 6 ? bank.elements[5].count : 0
        guard count <= 9 else { throw .unexpectedField(bank.position(7, 10)) }
        var versions: [Int] = []
        for component in 1...max(1, count) {
            versions.append(try required(bank.num(7, component), bank.position(7, component)))
        }
        fintsVersions = versions
    }
    public var description: String { "BankParameters(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
private func required<T>(_ value: T?, _ position: FieldPosition) throws(FinTSError) -> T {
    guard let value else { throw .missingValue(position) }; return value
}
