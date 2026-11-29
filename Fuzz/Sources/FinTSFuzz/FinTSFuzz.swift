// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
@testable import FinTSKit

private let maximumASCIIByte = UInt8(ascii: "\u{7F}")
private let slicePadding = UInt8(ascii: "\0")

private func unrepresentable(_ segments: [Segment], matching invalid: (String) -> Bool) -> FinTSError? {
    for segment in segments {
        for (elementIndex, fields) in segment.elements.enumerated() {
            for (componentIndex, field) in fields.enumerated() {
                if case .text(let text) = field, invalid(text) {
                    return .unrepresentable(segment.position(elementIndex + 2, componentIndex + 1))
                }
            }
        }
    }
    return nil
}

/// Lexical properties for Formals H.1, pp.139–142; I.3, p.188.
private func checkSyntax(_ input: Data) {
    let segments: [Segment]
    do {
        segments = try FinTSSyntax.parse(input)
    } catch {
        precondition(error.description.unicodeScalars.allSatisfy { $0.value <= UInt32(maximumASCIIByte) })
        switch error {
        case .syntax(_, let offset): precondition((0...input.count).contains(offset))
        case .unrepresentable, .invalidSegment, .invalidValue, .missingValue, .unexpectedField,
             .unsupportedSegmentVersion, .invalidMessage, .invalidArgument:
            preconditionFailure("Lexer returned a non-lexical error")
        case .limitExceeded: break
        }
        return
    }
    // Only text outside the sendable set permits failure; binary octets do not count.
    let expected = unrepresentable(segments, matching: { !isText($0) })
    do {
        let serialized = try FinTSSyntax.serialize(segments)
        precondition(expected == nil)
        let reparsed = try FinTSSyntax.parse(serialized)
        let fixpoint = try FinTSSyntax.serialize(reparsed)
        precondition(reparsed == segments)
        precondition(fixpoint == serialized)
        precondition(serialized.count <= input.count)
    } catch {
        precondition(error == expected, "FinTS lexical round trip failed")
    }
}

/// Framing and envelope properties: Formals B.5/B.8, pp.23–24, 41–42; HBCI B.5.4, p.46.
private func checkMessage(_ input: Data) {
    let message: FinTSMessage
    do { message = try FinTSMessage(parsing: input) } catch {
        precondition(error.description.unicodeScalars.allSatisfy { $0.value <= UInt32(maximumASCIIByte) })
        if case .syntax(_, let offset) = error { precondition((0...input.count).contains(offset)) }
        return
    }
    var expected: FinTSError?
    if boundarySpace(message.dialogID) || message.reference.map({ boundarySpace($0.dialogID) }) == true {
        expected = .invalidMessage(.invalidHeader)
    } else {
        // Body is encoded before the outer envelope; preserve that error precedence.
        let groups = [message.segments] + (message.encryptionHeader.map { [[$0]] } ?? [])
        for group in groups {
            // Each encoding pass checks all boundary spaces before serializing any text.
            expected = unrepresentable(group, matching: boundarySpace)
                ?? unrepresentable(group, matching: { !isText($0) })
            if expected != nil { break }
        }
    }
    do {
        let wire = try message.serialized()
        precondition(expected == nil)
        let reparsed = try FinTSMessage(parsing: wire)
        precondition(reparsed == message)
        let fixpoint = try reparsed.serialized()
        precondition(fixpoint == wire)
    } catch { precondition(error == expected, "FinTS message round trip failed") }
    do {
        for item in try message.feedback() {
            precondition(item.code.utf8.count == 4 && isDigits(item.code))
        }
    } catch { precondition(error.description.unicodeScalars.allSatisfy { $0.value <= UInt32(maximumASCIIByte) }) }
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzFinTS(_ data: UnsafePointer<UInt8>, _ size: Int) -> Int32 {
    var input = Data(bytes: data, count: size)
    // Formals H.1.4, p.141; HBCI B.5.4, p.46. Repair inner mutations before measuring the outer wire.
    if let encryption = input.range(of: Data("HNVSK:".utf8)),
       let header = input.range(of: Data("'HNVSD:999:1+@".utf8), in: encryption.upperBound..<input.endIndex),
       let trailer = input.range(of: Data("'HNHBS".utf8), options: .backwards, in: header.upperBound..<input.endIndex),
       let lengthEnd = input[header.upperBound..<trailer.lowerBound].firstIndex(of: Byte.binaryMarker),
       lengthEnd > header.upperBound,
       input[header.upperBound..<lengthEnd].allSatisfy({ (Byte.zero...Byte.nine).contains($0) }) {
        let payloadLength = trailer.lowerBound - lengthEnd - 1
        input.replaceSubrange(header.upperBound..<lengthEnd, with: String(payloadLength).utf8)
    }
    let referencePadding = input.starts(with: "HNHBK:1:3:+".utf8) ? 1 : 0
    let sizeField = (messageSizeField.lowerBound + referencePadding)..<(messageSizeField.upperBound + referencePadding)
    if input.count >= sizeField.upperBound, referencePadding == 1 || input.starts(with: "HNHBK:1:3+".utf8) {
        input.replaceSubrange(sizeField, with: paddedDigits(input.count, width: messageSizeWidth).utf8)
    }
    checkSyntax(input)
    checkMessage(input)
    var prefixed = Data([slicePadding])
    prefixed.append(input)
    checkSyntax(prefixed.dropFirst())
    checkMessage(prefixed.dropFirst())
    return 0
}
