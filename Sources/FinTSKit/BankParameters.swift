// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// Formals D.2, p.87; F, p.134. Only displayed fields are read; positions are cited per section below.
/// Unknown versions of a read segment are listed in `unparsed`, never guessed; other segment IDs are ignored (F p.91).
public struct BankParameters: Sendable, Equatable, CustomStringConvertible,
                              CustomDebugStringConvertible, CustomReflectable {
    /// HIBPA v3 DE8–DE10: Formals p.87, pp.126–127.
    public struct Limits: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let messageKiB: Int?, minimumTimeout: Int?, maximumTimeout: Int?
        public var description: String { "Limits(<redacted>)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    /// HIKOM v4 communication parameters with service 3: Formals p.88, p.122, p.195.
    public struct HTTPSAccess: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let address: String, filter: String?, filterVersion: Int?
        public var description: String { "HTTPSAccess(<redacted>)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    /// HIPINS v1 DE5: PIN/TAN B.8.1, pp.74–76. Label texts are never read.
    public struct PinTan: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let minimumPIN: Int?, maximumPIN: Int?, maximumTAN: Int?
        public let tanRequired: [String: Bool]
        public var description: String { "PinTan(<redacted>)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    /// PIN/TAN p.123; matched exactly, other values are `.other`.
    public enum DKMethod: String, Sendable, Equatable {
        case decoupled = "Decoupled", decoupledPush = "DecoupledPush", app = "App", mobileTAN = "mobileTAN",
             hhd = "HHD", hhduc = "HHDUC", hhdopt1 = "HHDOPT1", other = "other", absent = ""
    }
    /// HITANS v7 group fields 22–26: PIN/TAN pp.173–175.
    public struct Decoupled: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let maximumStatusRequests: Int, firstWait: Int, nextWait: Int
        public let manualConfirmation: Bool?, automatedPolling: Bool?
        public var description: String { "Decoupled(<redacted>)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    /// HITANS v6/v7 method groups: PIN/TAN p.69, pp.142–143, pp.173–175.
    public struct TANMethod: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let hitansVersion: Int, securityFunction: Int, process: Int
        public let dkMethod: DKMethod, name: String
        public let mediumRequired: Int?, activeMedia: Int?
        /// Only for HITANS v7 methods whose DK method is `.decoupled`.
        public let decoupled: Decoupled?
        public var description: String { "TANMethod(<redacted>)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    /// HIKAZS v6/v7 and HICAZS v1 DE5.1–5.3: Messages p.41, p.44, p.104, p.831.
    public struct StatementParameters: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
                                       CustomReflectable {
        public let storageDays: Int?, entryCountAllowed: Bool, allAccountsAllowed: Bool
        public var description: String { "StatementParameters(<redacted>)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    public let bpdVersion: Int
    public let bankCode: String, bankName: String
    public let fintsVersions: [Int]
    public let limits: Limits
    /// nil: no HIKOM v4.
    public let httpsAccess: [HTTPSAccess]?
    /// nil: no HIPINS v1, so no PIN/TAN (PIN/TAN p.74).
    public let pinTan: PinTan?
    /// Methods of the highest HITANS version present, in BPD order.
    public let tanMethods: [TANMethod]
    /// Every HITANS version read, ascending.
    public let hitansVersions: [Int]
    /// HKSAL, HKKAZ, HKCAZ, HKSPA, HKWPD → offered versions, ascending and deduplicated.
    public let transactions: [String: [Int]]
    /// "HKKAZ" from the highest HIKAZS version, "HKCAZ" from HICAZS v1.
    public let statementParameters: [String: StatementParameters]
    /// HISPAS DE5.2 of the highest version: Messages pp.408–414, p.857.
    public let nationalAccountAllowed: Bool?
    /// HICAZS v1 DE5 from component 4 that match the camt URN pattern (Messages p.104, pp.831–832).
    public let camtFormats: [String]
    /// HICAZS v1 formats outside that pattern; counted, never kept.
    public let camtOtherFormats: Int
    public let unparsed: [String]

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
        limits = Limits(messageKiB: try bank.num(8), minimumTimeout: try bank.num(9), maximumTimeout: try bank.num(10))

        let read = segments.filter { knownVersions[$0.id]?.contains($0.version) ?? false }
        unparsed = Set(segments.filter { segment in knownVersions[segment.id].map { !$0.contains(segment.version) } ?? false }
            .map { "\($0.id) \($0.version)" }).sorted()
        func highest(_ id: String) -> Segment? { read.filter { $0.id == id }.max { $0.version < $1.version } }
        httpsAccess = try highest("HIKOM").map(Self.https)
        pinTan = try highest("HIPINS").map(Self.pinTan)
        hitansVersions = Set(read.filter { $0.id == "HITANS" }.map(\.version)).sorted()
        var methods: [TANMethod] = []
        for segment in read where segment.id == "HITANS" && segment.version == hitansVersions.last {
            methods += try Self.methods(segment)
        }
        tanMethods = methods
        var transactions: [String: [Int]] = [:]
        for (parameter, transaction) in transactionSegments {
            let offered = Set(read.filter { $0.id == parameter }.map(\.version)).sorted()
            if !offered.isEmpty { transactions[transaction] = offered }
        }
        self.transactions = transactions
        var statements: [String: StatementParameters] = [:]
        statements["HKKAZ"] = try highest("HIKAZS").map(Self.statement)
        var camt: [String] = [], other = 0
        if let segment = highest("HICAZS") {
            statements["HKCAZ"] = try Self.statement(segment)
            for component in stride(from: 4, through: segment.elements.count >= 4 ? segment.elements[3].count : 0, by: 1) {
                guard let format = try segment.an(5, component) else { continue }
                if format.wholeMatch(of: /urn:iso:std:iso:20022:tech:xsd:camt\.0[0-9]{2}\.001\.[0-9]{2}/) != nil {
                    camt.append(format)
                } else { other += 1 }
            }
        }
        statementParameters = statements
        camtFormats = camt
        camtOtherFormats = other
        nationalAccountAllowed = try highest("HISPAS").map { (segment) throws(FinTSError) in
            try required(segment.jn(5, 2), segment.position(5, 2))
        }
    }

    /// The method with this security function, or nil.
    public func method(_ securityFunction: Int) -> TANMethod? {
        tanMethods.first { $0.securityFunction == securityFunction }
    }
    public var description: String { "BankParameters(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// HIWPDS is read by header only (Messages p.211), so every version counts.
private let knownVersions: [String: ClosedRange<Int>] = [
    "HIKOM": 4...4, "HIPINS": 1...1, "HITANS": 6...7, "HISALS": 5...8,
    "HIKAZS": 6...7, "HICAZS": 1...1, "HISPAS": 1...3, "HIWPDS": 1...999,
]
private let transactionSegments = [
    "HISALS": "HKSAL", "HIKAZS": "HKKAZ", "HICAZS": "HKCAZ", "HISPAS": "HKSPA", "HIWPDS": "HKWPD",
]
private let pinTanTransactions: Set = ["HKSAL", "HKKAZ", "HKCAZ", "HKSPA", "HKWPD", "HKTAN"]

private extension BankParameters {
    /// Formals p.195: DE4 onwards; p.122: .1 service, .2 address, .4 filter, .5 filter version.
    static func https(_ segment: Segment) throws(FinTSError) -> [HTTPSAccess] {
        var access: [HTTPSAccess] = []
        for element in stride(from: 4, through: segment.elements.count + 1, by: 1) {
            guard try required(segment.num(element), segment.position(element)) == 3 else { continue }
            access.append(HTTPSAccess(address: try required(segment.an(element, 2), segment.position(element, 2)),
                                      filter: try segment.an(element, 4), filterVersion: try segment.num(element, 5)))
        }
        return access
    }
    /// PIN/TAN p.76: DE5 .1–.3 lengths, .4/.5 labels (skipped), then pairs of segment ID and TAN-required flag.
    static func pinTan(_ segment: Segment) throws(FinTSError) -> PinTan {
        var tanRequired: [String: Bool] = [:]
        for component in stride(from: 6, through: segment.elements.count >= 4 ? segment.elements[3].count : 0, by: 2) {
            let id = try required(segment.an(5, component), segment.position(5, component))
            let flag = try required(segment.jn(5, component + 1), segment.position(5, component + 1))
            if pinTanTransactions.contains(id) { tanRequired[id] = flag }
        }
        return PinTan(minimumPIN: try segment.num(5, 1), maximumPIN: try segment.num(5, 2),
                      maximumTAN: try segment.num(5, 3), tanRequired: tanRequired)
    }
    /// PIN/TAN pp.142–143: method groups start at DE5 component 4; stride 21 (v6) or 26 (v7, pp.173–174).
    /// The last group may be truncated (Formals H.1, p.141). A failed alignment check throws, never guesses.
    static func methods(_ segment: Segment) throws(FinTSError) -> [TANMethod] {
        let size = segment.version == 7 ? 26 : 21
        let count = segment.elements.count >= 4 ? segment.elements[3].count : 0
        var methods: [TANMethod] = []
        for base in stride(from: 4, through: max(4, count), by: size) {
            func at(_ offset: Int) -> FieldPosition { segment.position(5, base + offset) }
            func num(_ offset: Int) throws(FinTSError) -> Int? { try segment.num(5, base + offset) }
            let function = try required(segment.dig(5, base), at(0))
            guard function.utf8.count == 3, let securityFunction = Int(function), (900...997).contains(securityFunction)
            else { throw .invalidValue(at(0), .dig) }
            let process = try required(segment.dig(5, base + 1), at(1))
            guard process == "1" || process == "2" else { throw .invalidValue(at(1), .dig) }
            let dkMethod = try segment.an(5, base + 3).map { DKMethod(rawValue: $0) ?? .other } ?? .absent
            let name = try required(segment.an(5, base + 5), at(5))
            // PIN/TAN pp.172–174: fields 19 and 21 (TAN medium) sit at the same positions in #6 and #7.
            let mediumRequired = try num(18), activeMedia = try num(20)
            var decoupled: Decoupled?
            if segment.version == 7 {
                // PIN/TAN p.174: fields 22–24 are mandatory for Decoupled.
                if dkMethod == .decoupled {
                    decoupled = Decoupled(maximumStatusRequests: try required(num(21), at(21)),
                                          firstWait: try required(num(22), at(22)), nextWait: try required(num(23), at(23)),
                                          manualConfirmation: try segment.jn(5, base + 24),
                                          automatedPolling: try segment.jn(5, base + 25))
                }
            }
            methods.append(TANMethod(hitansVersion: segment.version, securityFunction: securityFunction,
                                     process: process == "1" ? 1 : 2, dkMethod: dkMethod, name: name,
                                     mediumRequired: mediumRequired, activeMedia: activeMedia, decoupled: decoupled))
        }
        return methods
    }
    static func statement(_ segment: Segment) throws(FinTSError) -> StatementParameters {
        StatementParameters(storageDays: try segment.num(5, 1),
                            entryCountAllowed: try required(segment.jn(5, 2), segment.position(5, 2)),
                            allAccountsAllowed: try required(segment.jn(5, 3), segment.position(5, 3)))
    }
}
private func required<T>(_ value: T?, _ position: FieldPosition) throws(FinTSError) -> T {
    guard let value else { throw .missingValue(position) }; return value
}
