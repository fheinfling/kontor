// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// MT940 statements (DF C, p113–114; C.8, p191–230; page numbers are the DF file's page markers).
/// Text is verbatim Latin-1, including control characters: sanitise before storing or displaying it.
public enum MT940 {
    public enum Mark: Sendable, Equatable { case credit, debit, reversalCredit, reversalDebit }
    public struct Entry: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let valueDate: FinTSDate
        public let bookingDate: FinTSDate
        public let mark: Mark
        /// Signed: C +, D −, RC −, RD +.
        public let amount: Decimal
        /// `N` plus the three-character Buchungsschlüssel.
        public let transactionCode: String
        public let customerReference: String
        public let bankReference: String?
        public let gvc: String?
        public let bookingText: String?
        public let purpose: String?
        public let counterpartyName: String?
        public let counterpartyIBAN: String?
        public let counterpartyBIC: String?
        public let endToEndReference: String?
        public let mandateReference: String?
        public let creditorID: String?
        public var description: String { "Entry(<redacted>)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    public struct Statement: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let account: String
        public let currency: String
        /// Signed by the balance's C/D mark.
        public let opening: Decimal
        public let closing: Decimal
        public let closingDate: FinTSDate
        public let entries: [Entry]
        public var description: String { "Statement(<redacted>)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    /// Statement indexes are 0-based positions in the result; lines are 1-based. Empty input yields no statements.
    public static func parse(_ data: Data) throws(MT940Error) -> [Statement] {
        guard data.count <= maxBytes else { throw .tooLarge }
        let bytes = [UInt8](data)
        var parser = Parser(), number = 0, start = 0
        // DF p113: lines end with <CR><LF>; a bare <LF> is tolerated.
        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: lineFeed) ?? bytes.count
            number += 1
            try parser.consume(bytes[start..<(end > start && bytes[end - 1] == carriageReturn ? end - 1 : end)], number)
            start = end + 1
        }
        try parser.finish(number + 1)
        return parser.statements
    }
}

/// Descriptions hold fixed text, numbers and a tag from the fixed set only, never content.
public enum MT940Error: Error, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// `tag` is the field being read (`-` for the terminator); `line` is where that field or the offending line starts.
    case malformed(statement: Int, line: Int, tag: String)
    case balanceMismatch(statement: Int)
    case tooLarge
    public var description: String {
        switch self {
        case .malformed(let statement, let line, let tag):
            "MT940 malformed \(predecessors[tag] != nil ? tag : "<invalid>") in statement \(statement) at line \(line)"
        case .balanceMismatch(let statement): "MT940 balance mismatch in statement \(statement)"
        case .tooLarge: "MT940 input too large"
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

private let maxBytes = 64 * 1024 * 1024, maxEntries = 100_000 // Local policy.
private let lineFeed = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r"), colon = UInt8(ascii: ":")
private let dash = UInt8(ascii: "-"), slash = UInt8(ascii: "/"), question = UInt8(ascii: "?")
/// DF C.8.3, p215–219: the field that may precede each tag; "" opens a statement, "-" closes it.
private let predecessors: [String: Set<String>] = [
    ":20:": [""], ":21:": [":20:"], ":25:": [":20:", ":21:"], ":28C:": [":25:"],
    ":60F:": [":28C:"], ":60M:": [":28C:"],
    ":61:": [":60F:", ":60M:", ":61:", ":86:"], ":86:": [":61:", ":62F:", ":62M:", ":64:", ":65:"],
    ":62F:": [":60F:", ":60M:", ":61:", ":86:"], ":62M:": [":60F:", ":60M:", ":61:", ":86:"],
    ":64:": [":62F:", ":62M:"], ":65:": [":62F:", ":62M:", ":64:", ":65:"],
    "-": [":62F:", ":62M:", ":64:", ":65:", ":86:"],
]
private let tags = predecessors.keys.filter { $0 != "-" }
private let openOnly: Set = [":61:", ":62F:", ":62M:"]
/// DF p194, p217–218: `:61:` has at most one supplementary line; `:86:` has several lines.
private let continuations = [":61:": 1, ":86:": Int.max]
/// DF p196, p222–223.
private let subfieldKeys = Set([0, 10] + Array(20...34) + Array(60...63))
/// DF p222–223: every SEPA identifier; an unlisted one would be appended to the preceding value.
private let sepaIdentifiers = ["EREF+", "KREF+", "MREF+", "CRED+", "DEBT+", "COAM+", "OAMT+", "SVWZ+", "ABWA+", "ABWE+",
                               "IBAN+", "BIC+"]

private func isDigit(_ byte: UInt8) -> Bool { (Byte.zero...Byte.nine).contains(byte) }
private func isUpper(_ byte: UInt8) -> Bool { (Byte.uppercaseA...Byte.uppercaseZ).contains(byte) }
private func latin1<S: Sequence<UInt8>>(_ bytes: S) -> String {
    var utf8: [UInt8] = []
    for byte in bytes {
        if byte < 0x80 { utf8.append(byte) } else { utf8.append(0xC0 | byte >> 6); utf8.append(0x80 | byte & 0x3F) }
    }
    return String(decoding: utf8, as: UTF8.self)
}
private func text<S: Sequence<UInt8>>(_ bytes: S?) -> String? {
    guard let bytes else { return nil }
    let value = latin1(bytes); return value.isEmpty ? nil : value
}
private func number<C: Collection<UInt8>>(_ digits: C) -> Int? {
    guard !digits.isEmpty, digits.count <= 18, digits.allSatisfy(isDigit) else { return nil }
    return digits.reduce(0) { $0 * 10 + Int($1 - Byte.zero) }
}
/// DF p113: JJMMTT, JJ > 79 → 19JJ, else 20JJ (the prose rule; the formula below it inverts the comparison).
private func sixDigitDate<C: Collection<UInt8>>(_ digits: C) -> FinTSDate? {
    guard digits.count == 6, let value = number(digits) else { return nil }
    let year = value / 10000
    return try? FinTSDate(year: year > 79 ? 1900 + year : 2000 + year, month: value / 100 % 100, day: value % 100)
}
private func dayNumber(_ date: FinTSDate) -> Int {
    let year = date.month <= 2 ? date.year - 1 : date.year, shifted = (date.month + 9) % 12
    return year * 365 + year / 4 - year / 100 + year / 400 + (153 * shifted + 2) / 5 + date.day
}
/// No year in the booking date (DF p192, p217): the year that puts it closest to the entry's value date;
/// a tie or no valid candidate is rejected; a missing date is the value date. Never the closing date: a statement can
/// span a year or more.
private func bookingDate(_ monthDay: (month: Int, day: Int)?, valueDate anchor: FinTSDate) -> FinTSDate? {
    guard let monthDay else { return anchor }
    let candidates = (anchor.year - 1...anchor.year + 1).compactMap { try? FinTSDate(year: $0, month: monthDay.month, day: monthDay.day) }
    let ranked = candidates.map { ($0, abs(dayNumber($0) - dayNumber(anchor))) }
    guard let best = ranked.map(\.1).min(), ranked.filter({ $0.1 == best }).count == 1 else { return nil }
    return ranked.first { $0.1 == best }?.0
}

private struct Cursor {
    var rest: ArraySlice<UInt8>
    mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
        guard rest.count >= count else { return nil }
        defer { rest = rest.dropFirst(count) }
        return rest.prefix(count)
    }
    mutating func skip(_ literal: String) -> Bool {
        guard rest.starts(with: literal.utf8) else { return false }
        rest = rest.dropFirst(literal.utf8.count); return true
    }
    mutating func digits() -> ArraySlice<UInt8> {
        let run = rest.prefix(while: isDigit); rest = rest.dropFirst(run.count); return run
    }
    /// DF p112: `d`, at least one integer digit and a mandatory comma, at most 15 characters.
    mutating func amount() -> Decimal? {
        let whole = digits()
        guard !whole.isEmpty, skip(",") else { return nil }
        let fraction = digits()
        guard whole.count + fraction.count <= 14, let value = number(whole + fraction)
        else { return nil }
        return Decimal(sign: .plus, exponent: -fraction.count, significand: Decimal(value))
    }
    /// DF p216, p218: `C|D`, JJMMTT, currency, amount. Opening balances may carry `0` or `000000`.
    mutating func balance(zeroDate: Bool) -> (amount: Decimal, currency: String, date: FinTSDate?)? {
        let credit = skip("C")
        guard credit || skip("D") else { return nil }
        let digits = digits()
        let zero = zeroDate && (digits.elementsEqual("0".utf8) || digits.elementsEqual("000000".utf8))
        let date = sixDigitDate(digits)
        guard zero || date != nil, let currency = take(3), currency.allSatisfy(isUpper), let amount = amount(), rest.isEmpty
        else { return nil }
        return (credit ? amount : -amount, latin1(currency), date)
    }
}

private struct Details {
    var gvc: String?, bookingText: String?, purpose: String?, name: String?, iban: String?, bic: String?
    var endToEnd: String?, mandate: String?, creditor: String?
}
/// DF p196, p208, p222–223. Lines are already joined without a separator. Banks pass on what the payer typed, so a
/// `?` that starts no unused subfield and a repeated SEPA identifier are text of the field they stand in. Nothing is
/// dropped or refused: this is descriptive text only, and the balance check guards the amounts.
private func details(_ bytes: [UInt8]) -> Details {
    guard bytes.count >= 4, bytes[0..<3].allSatisfy(isDigit), bytes[3] == question else { return Details(purpose: text(bytes)) }
    var fields: [Int: [UInt8]] = [:], open: Int?, index = 3
    while index < bytes.count {
        if bytes[index] == question, index + 2 < bytes.count, let key = number(bytes[index + 1...index + 2]),
           subfieldKeys.contains(key), fields[key] == nil {
            fields[key] = []; open = key; index += 3
        } else {
            // Text before any subfield: not the structured form after all.
            guard let open else { return Details(purpose: text(bytes)) }
            fields[open]?.append(bytes[index]); index += 1
        }
    }
    let parts = (Array(20...29) + Array(60...63)).compactMap { fields[$0] }
    var sepa: [String: [UInt8]] = [:], current: String?
    for part in parts {
        if let identifier = sepaIdentifiers.first(where: { part.starts(with: $0.utf8) }),
           sepa[identifier] == nil {
            sepa[identifier] = Array(part.dropFirst(identifier.utf8.count)); current = identifier
        } else if let current { sepa[current]?.append(contentsOf: part) }
    }
    let name = fields[32] ?? [], purpose = sepa["SVWZ+"] ?? parts.flatMap { $0 }
    return Details(gvc: latin1(bytes[0..<3]), bookingText: text(fields[0]), purpose: text(purpose),
                   name: text(name + (fields[33] ?? [])), iban: text(fields[31]), bic: text(fields[30]),
                   endToEnd: text(sepa["EREF+"]), mandate: text(sepa["MREF+"]), creditor: text(sepa["CRED+"]))
}

private struct Pending {
    let line: Int, valueDate: FinTSDate, booking: (month: Int, day: Int)?, mark: MT940.Mark, amount: Decimal
    let code: String, reference: String, bankReference: String?
    var details = Details()
}

private struct Parser {
    var statements: [MT940.Statement] = [], entryCount = 0
    var last = "", closed = false, pending: [Pending] = []
    var field: (tag: String, line: Int, head: Int, content: [UInt8], spare: Int)?
    var account = "", currency = "", opening = Decimal(), closing = Decimal(), closingDate: FinTSDate?

    func malformed(_ line: Int, _ tag: String) -> MT940Error { .malformed(statement: statements.count, line: line, tag: tag) }

    mutating func consume(_ line: ArraySlice<UInt8>, _ number: Int) throws(MT940Error) {
        if line.isEmpty && last.isEmpty { return } // DF p113: leading <CR><LF>; blank lines between statements.
        // DF p113 forbids a leading colon or dash on a continuation line, but wrapped `:86:` text can have one.
        let inText = field?.tag == ":86:"
        let terminator = line.count == 1 && line.first == dash && (closed || !inText)
        let tagged = line.first == colon && (!inText || tags.contains { line.starts(with: $0.utf8) })
        guard tagged || terminator else {
            guard let spare = field?.spare, spare > 0, inText || line.first != dash else { throw malformed(number, field?.tag ?? ":20:") }
            field?.content.append(contentsOf: line); field?.spare -= 1
            return
        }
        try finishField()
        guard let tag = terminator ? "-" : tags.first(where: { line.starts(with: $0.utf8) })
        else { throw malformed(number, last.isEmpty ? ":20:" : last) }
        guard predecessors[tag]?.contains(last) == true, closed ? !openOnly.contains(tag) : tag != "-"
        else { throw malformed(number, tag) }
        if tag == "-" { return try close(number) }
        if tag == ":61:" { entryCount += 1; guard entryCount <= maxEntries else { throw .tooLarge } }
        closed = closed || tag.hasPrefix(":62")
        last = tag
        let content = Array(line.dropFirst(tag.utf8.count))
        field = (tag, number, content.count, content, continuations[tag] ?? 0)
    }

    mutating func finish(_ number: Int) throws(MT940Error) {
        try finishField()
        guard last.isEmpty else { throw malformed(number, "-") }
    }

    mutating func finishField() throws(MT940Error) {
        guard let current = field else { return }
        field = nil
        var valid = true, cursor = Cursor(rest: current.content[...])
        switch current.tag {
        case ":20:", ":21:": valid = !current.content.isEmpty
        case ":25:": account = latin1(current.content); valid = !current.content.isEmpty
        case ":28C:": // DF p216: statement number, optional "/" and sheet number.
            valid = !cursor.digits().isEmpty && (cursor.rest.isEmpty || (cursor.skip("/") && !cursor.digits().isEmpty && cursor.rest.isEmpty))
        case ":60F:", ":60M:":
            guard let balance = cursor.balance(zeroDate: true) else { valid = false; break }
            opening = balance.amount; currency = balance.currency
        case ":61:":
            guard let entry = entry(current.content[..<current.head], line: current.line) else { valid = false; break }
            pending.append(entry)
        case ":86:":
            guard !closed else { break } // DF p219: statement-level free text, not read.
            pending[pending.count - 1].details = details(current.content)
        case ":62F:", ":62M:":
            guard let balance = cursor.balance(zeroDate: false), balance.currency == currency else { valid = false; break }
            closing = balance.amount; closingDate = balance.date
        default: valid = cursor.balance(zeroDate: false)?.currency == currency // :64:, :65:
        }
        guard valid else { throw malformed(current.line, current.tag) }
    }

    /// DF p192–194, p217–218: value date, [booking MMTT], mark, [currency letter], amount, N, code, reference[//bank].
    func entry(_ bytes: ArraySlice<UInt8>, line: Int) -> Pending? {
        var cursor = Cursor(rest: bytes), booking: (month: Int, day: Int)?
        guard let valueDate = cursor.take(6).flatMap(sixDigitDate) else { return nil }
        if let first = cursor.rest.first, isDigit(first) {
            guard let value = cursor.take(4).flatMap(number), (1...12).contains(value / 100), (1...31).contains(value % 100)
            else { return nil }
            booking = (value / 100, value % 100)
        }
        let mark: MT940.Mark
        if cursor.skip("RC") { mark = .reversalCredit } else if cursor.skip("RD") { mark = .reversalDebit }
        else if cursor.skip("C") { mark = .credit } else if cursor.skip("D") { mark = .debit } else { return nil }
        if let letter = cursor.rest.first, isUpper(letter) {
            guard letter == currency.utf8.last else { return nil }
            cursor.rest = cursor.rest.dropFirst()
        }
        guard let amount = cursor.amount(), cursor.skip("N"), let code = cursor.take(3),
              code.allSatisfy({ isUpper($0) || isDigit($0) }) else { return nil }
        let rest = cursor.rest
        let split = rest.indices.first { rest[$0] == slash && $0 + 1 < rest.endIndex && rest[$0 + 1] == slash }
        let reference = split.map { rest[..<$0] } ?? rest, bankReference = split.map { rest[($0 + 2)...] }
        guard !reference.isEmpty, bankReference?.isEmpty != true else { return nil }
        let signed = mark == .credit || mark == .reversalDebit ? amount : -amount
        return Pending(line: line, valueDate: valueDate, booking: booking, mark: mark, amount: signed,
                       code: "N" + latin1(code), reference: latin1(reference), bankReference: bankReference.map(latin1))
    }

    mutating func close(_ number: Int) throws(MT940Error) {
        guard let closingDate else { throw malformed(number, "-") }
        var entries: [MT940.Entry] = []
        for item in pending {
            guard let booked = bookingDate(item.booking, valueDate: item.valueDate) else { throw malformed(item.line, ":61:") }
            let details = item.details
            entries.append(MT940.Entry(
                valueDate: item.valueDate, bookingDate: booked, mark: item.mark, amount: item.amount,
                transactionCode: item.code, customerReference: item.reference, bankReference: item.bankReference,
                gvc: details.gvc, bookingText: details.bookingText, purpose: details.purpose,
                counterpartyName: details.name, counterpartyIBAN: details.iban, counterpartyBIC: details.bic,
                endToEndReference: details.endToEnd, mandateReference: details.mandate, creditorID: details.creditor))
        }
        // Opening + signed entries must equal closing; the fail-closed guard on the sign table.
        guard entries.reduce(opening, { $0 + $1.amount }) == closing else { throw .balanceMismatch(statement: statements.count) }
        statements.append(MT940.Statement(account: account, currency: currency, opening: opening, closing: closing,
                                          closingDate: closingDate, entries: entries))
        last = ""; closed = false; pending = []; self.closingDate = nil
    }
}
