// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
/// Formals B.4.2, p.22. Gregorian components, independent of system time settings.
public struct FinTSDate: Sendable, Hashable {
    public let year: Int, month: Int, day: Int
    public init(year: Int, month: Int, day: Int) throws(FinTSError) {
        guard (1000...9999).contains(year), (1...12).contains(month) else { throw .invalidArgument(.dat) }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...lengths[month - 1]).contains(day) else { throw .invalidArgument(.dat) }
        self.year = year; self.month = month; self.day = day
    }
}
/// Formals B.4.2, p.22. Components carry no time zone.
public struct FinTSTime: Sendable, Hashable {
    public let hour: Int, minute: Int, second: Int
    public init(hour: Int, minute: Int, second: Int) throws(FinTSError) {
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
        else { throw .invalidArgument(.tim) }
        self.hour = hour; self.minute = minute; self.second = second
    }
}
func paddedDigits(_ value: Int, width: Int) -> String {
    let digits = String(value)
    return String(repeating: "0", count: max(0, width - digits.count)) + digits
}
/// Formals B.4.2, p.22: num has at most 18 digits. Shared by the constructor and the reader.
let numRange = 0...999_999_999_999_999_999
func isDigits(_ text: String) -> Bool { !text.isEmpty && text.utf8.allSatisfy { (Byte.zero...Byte.nine).contains($0) } }
func isText(_ text: String) -> Bool { text.unicodeScalars.allSatisfy { allowedScalar($0.value) } }
func isAN(_ text: String) -> Bool { isText(text) && !text.utf8.contains { $0 == Byte.lineFeed || $0 == Byte.carriageReturn } }
func boundarySpace(_ text: String) -> Bool { text.utf8.first == Byte.space || text.utf8.last == Byte.space }

/// Constructors for Formals B.4, pp.21–22; monetary values are parse-only.
extension Field {
    public static func num(_ value: Int) throws(FinTSError) -> Field {
        guard numRange.contains(value) else { throw .invalidArgument(.num) }
        return .text(String(value))
    }
    public static func jn(_ value: Bool) -> Field { .text(value ? "J" : "N") }
    public static func date(_ value: FinTSDate) -> Field {
        .text(String(value.year) + paddedDigits(value.month, width: 2) + paddedDigits(value.day, width: 2))
    }
    public static func time(_ value: FinTSTime) -> Field {
        .text([value.hour, value.minute, value.second].map { paddedDigits($0, width: 2) }.joined())
    }
}
/// Typed access for Formals B.4, pp.21–22; I.3, p.188. Absent or empty text returns nil.
extension Segment {
    func position(_ element: Int, _ component: Int = 1) -> FieldPosition {
        FieldPosition(segmentID: id, segmentNumber: number, element: element, component: component)
    }
    func read<T>(_ element: Int, _ component: Int, _ format: FinTSFormat,
                 verbatim: Bool = false,
                 _ convert: (String) -> T?) throws(FinTSError) -> T? {
        guard let field = field(element, component), field != .text("") else { return nil }
        guard case .text(let text) = field,
              verbatim ? text.unicodeScalars.allSatisfy({ $0.value <= 0xFF }) : isText(text),
              let value = convert(text)
        else { throw .invalidValue(position(element, component), format) }
        return value
    }
    public func an(_ element: Int, _ component: Int = 1) throws(FinTSError) -> String? {
        try read(element, component, .an) { isAN($0) ? $0 : nil }
    }
    /// Returns received text verbatim, including NUL, C0, DEL and C1 characters (receive allowlist).
    /// Never use it for a field the client interprets or echoes back; use a strict typed reader instead.
    public func txt(_ element: Int, _ component: Int = 1) throws(FinTSError) -> String? {
        try read(element, component, .txt, verbatim: true) { $0 }
    }
    public func num(_ element: Int, _ component: Int = 1) throws(FinTSError) -> Int? {
        try read(element, component, .num) {
            guard isDigits($0), $0 == "0" || $0.utf8.first != Byte.zero, let value = Int($0), numRange.contains(value)
            else { return nil }
            return value
        }
    }
    public func dig(_ element: Int, _ component: Int = 1) throws(FinTSError) -> String? {
        try read(element, component, .dig) { isDigits($0) ? $0 : nil }
    }
    public func jn(_ element: Int, _ component: Int = 1) throws(FinTSError) -> Bool? {
        try read(element, component, .jn) { $0 == "J" ? true : ($0 == "N" ? false : nil) }
    }
    public func date(_ element: Int, _ component: Int = 1) throws(FinTSError) -> FinTSDate? {
        try read(element, component, .dat) {
            guard $0.utf8.count == 8, isDigits($0), let value = Int($0) else { return nil }
            return try? FinTSDate(year: value / 10000, month: value / 100 % 100, day: value % 100)
        }
    }
    public func time(_ element: Int, _ component: Int = 1) throws(FinTSError) -> FinTSTime? {
        try read(element, component, .tim) {
            guard $0.utf8.count == 6, isDigits($0), let value = Int($0) else { return nil }
            return try? FinTSTime(hour: value / 10000, minute: value / 100 % 100, second: value % 100)
        }
    }
    public func wrt(_ element: Int, _ component: Int = 1) throws(FinTSError) -> Decimal? {
        try read(element, component, .wrt) {
            guard $0.utf8.count <= 15 else { return nil }
            let parts = $0.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2, isDigits(String(parts[0])), parts[0] == "0" || parts[0].first != "0",
                  parts[1].isEmpty || isDigits(String(parts[1])) else { return nil }
            // At most 14 digits: accumulation cannot overflow UInt64.
            var value: UInt64 = 0
            for byte in (parts[0] + parts[1]).utf8 { value = value * 10 + UInt64(byte - Byte.zero) }
            return Decimal(sign: .plus, exponent: -parts[1].utf8.count, significand: Decimal(value))
        }
    }
    public func cur(_ element: Int, _ component: Int = 1) throws(FinTSError) -> String? {
        try read(element, component, .cur) { $0.utf8.count == 3 && $0.utf8.allSatisfy { (Byte.uppercaseA...Byte.uppercaseZ).contains($0) } ? $0 : nil }
    }
    public func bin(_ element: Int, _ component: Int = 1) throws(FinTSError) -> Data? {
        guard let field = field(element, component), field != .text("") else { return nil }
        guard case .binary(let data) = field else { throw .invalidValue(position(element, component), .bin) }
        return data
    }
}
