// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Personal PIN/TAN message layout. Security HBCI B.5, pp.41-46, 97, 106-113; PIN/TAN pp.51-54, 64-66, 73,
/// 78-79, 117, 143, 149, 234-237; Formals pp.22, 41-42, 49-54, 61-62, 74-76.
/// Expected bytes are assembled here from the layout tables with `FinTSSyntax.serialize` and a hand-made
/// envelope, never through the builders under test. All values are synthetic.
private enum Fx {
    static let bank = "12345678"
    static let user = "TESTUSER1"
    static let customer = "TESTCUST1"
    static let pin = "SNTLPIN12345"
    static let tan = "SNTLTAN67890"
    static let system = "SNTLSYS0001"
    static let dialog = "SNTLDIALOG01"
    static let reference = "SNTLREF0001"
    static let medium = "SNTLMEDIUM 1"
    static let function = "923"
    static let secrets = [user, customer, pin, tan, system, dialog, reference, medium]
    static let product = "TESTPRODUCTID"
    static let productVersion = "1.0"
}

/// One instant, written out by hand for each zone. Seconds are the Unix time of that instant.
struct Stamp: Sendable, CustomTestStringConvertible {
    let zone: String, seconds: Int, dat: String, tim: String
    var testDescription: String { zone + " " + dat + " " + tim }
    var date: Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
    var timeZone: TimeZone { TimeZone(identifier: zone)! }
    // 2026-12-14 12:34:56 UTC
    static let berlin = Stamp(zone: "Europe/Berlin", seconds: 1_797_251_696, dat: "20261214", tim: "133456")
    static let utc = Stamp(zone: "UTC", seconds: 1_797_251_696, dat: "20261214", tim: "123456")
    static let losAngeles = Stamp(zone: "America/Los_Angeles", seconds: 1_797_251_696, dat: "20261214", tim: "043456")
    // 2026-07-01 22:30:05 UTC: summer time, and the local date is already the next day.
    static let berlinSummerNextDay = Stamp(zone: "Europe/Berlin", seconds: 1_782_945_005, dat: "20260702", tim: "003005")
    // 2026-12-14 23:30:00 UTC
    static let berlinMidnight = Stamp(zone: "Europe/Berlin", seconds: 1_797_291_000, dat: "20261215", tim: "003000")
    static let all = [berlin, utc, losAngeles, berlinSummerNextDay, berlinMidnight]
}

private func T(_ parts: String...) -> [Field] { parts.map { .text($0) } }
private func blank(_ count: Int) -> [[Field]] { Array(repeating: T(""), count: count) }
private func segment(_ id: String, _ version: Int, _ elements: [[Field]]) -> Segment {
    Segment(id: id, number: 1, version: version, elements: elements)
}
private func twelve(_ value: Int) -> String {
    let digits = String(value)
    return String(repeating: "0", count: 12 - digits.count) + digits
}
private func text(_ data: Data) -> String { String(data: data, encoding: .isoLatin1)! }
private func occurrences(of needle: String, in data: Data) -> Int {
    text(data).components(separatedBy: needle).count - 1
}

// MARK: Independent expected-byte construction

private func envelope(dialog: String, number: Int, header: Segment, payload: Data, innerCount: Int) -> [Segment] {
    var encryption = header
    encryption.number = 998
    return [
        Segment(id: "HNHBK", number: 1, version: 3,
                elements: [T(twelve(0)), T("300"), T(dialog), T(String(number))]),
        encryption,
        Segment(id: "HNVSD", number: 999, version: 1, elements: [[.binary(payload)]]),
        Segment(id: "HNHBS", number: innerCount + 2, version: 1, elements: [T(String(number))])
    ]
}
private func wire(dialog: String, number: Int, header: Segment, inner: [Segment]) throws -> Data {
    var numbered: [Segment] = []
    for (index, original) in inner.enumerated() {
        var copy = original
        copy.number = index + 2
        numbered.append(copy)
    }
    let payload = try FinTSSyntax.serialize(numbered)
    var outer = envelope(dialog: dialog, number: number, header: header, payload: payload, innerCount: inner.count)
    let measured = try FinTSSyntax.serialize(outer).count
    outer[0].elements[0] = T(twelve(measured))
    return try FinTSSyntax.serialize(outer)
}

private func hnvsk(party: String, user: String = Fx.user, stamp: Stamp) -> Segment {
    segment("HNVSK", 3, [
        T("PIN", "2"), T("998"), T("1"), T("1", "", party), T("1", stamp.dat, stamp.tim),
        [.text("2"), .text("2"), .text("13"), .binary(Data(repeating: 0, count: 8)), .text("5"), .text("1")],
        T("280", Fx.bank, user, "V", "0", "0"), T("0")
    ])
}
private func hnshk(number: Int, party: String, function: String, stamp: Stamp) -> Segment {
    segment("HNSHK", 4, [
        T("PIN", "2"), T(function), T(String(number)), T("1"), T("1"), T("1", "", party),
        T(String(stamp.seconds * 10_000 + number)), T("1", stamp.dat, stamp.tim), T("1", "999", "1"),
        T("6", "10", "16"), T("280", Fx.bank, Fx.user, "S", "0", "0")
    ])
}
private func hnsha(number: Int, pin: String = Fx.pin, tan: String? = nil) -> Segment {
    segment("HNSHA", 2, [T(String(number)), T(""), tan.map { T(pin, $0) } ?? T(pin)])
}
private func hkidn(system: String?) -> Segment {
    segment("HKIDN", 2, [T("280", Fx.bank), T(Fx.customer), T(system ?? "0"), T("1")])
}
private func hkvvb(bpd: Int) -> Segment {
    segment("HKVVB", 3, [T(String(bpd)), T("0"), T("0"), T(Fx.product), T(Fx.productVersion)])
}
private func hktanStart(_ id: String, medium: String? = nil) -> Segment {
    segment("HKTAN", 7, [T("4"), T(id)] + (medium.map { blank(8) + [T($0)] } ?? []))
}
private func hktanReference(_ process: String, reference: String = Fx.reference) -> Segment {
    segment("HKTAN", 7, [T(process)] + blank(3) + [T(reference), T("N")])
}
private let hksyn = segment("HKSYN", 3, [T("0")])
private func hkend(dialog: String = Fx.dialog) -> Segment { segment("HKEND", 1, [T(dialog)]) }
private func order() -> Segment { segment("HKSAL", 7, [T("SNTLACCOUNT"), T("N")]) }

private struct Expectation {
    var dialog = Fx.dialog
    var number = 2
    var party = Fx.system
    var function = Fx.function
    var stamp = Stamp.berlin
    var tan: String?
    var pin = Fx.pin
    var user = Fx.user
    func bytes(_ body: [Segment]) throws -> Data {
        try wire(dialog: dialog, number: number, header: hnvsk(party: party, user: user, stamp: stamp),
                 inner: [hnshk(number: number, party: party, function: function, stamp: stamp)] + body
                    + [hnsha(number: number, pin: pin, tan: tan)])
    }
}

// MARK: Context construction

private func context(number: Int = 2, system: String? = Fx.system, dialog: String = Fx.dialog,
                     function: Int = 923, medium: String? = nil, stamp: Stamp = .berlin,
                     now: Date? = nil, pin: String = Fx.pin) throws -> PersonalMessage.Context {
    PersonalMessage.Context(
        user: try FinTSUser(bankCode: Fx.bank, userID: Fx.user, customerID: Fx.customer),
        pin: try FinTSPIN(pin),
        security: try SecuritySetup(securityFunction: function, tanMedium: medium),
        systemID: system, dialogID: dialog, messageNumber: number,
        now: now ?? stamp.date, timeZone: stamp.timeZone)
}
private func product() throws -> FinTSProduct { try FinTSProduct(id: Fx.product, version: Fx.productVersion) }

private func rejects<T>(_ expected: FinTSDialogError, sourceLocation: SourceLocation = #_sourceLocation,
                        _ body: () throws -> T) {
    do {
        _ = try body()
        Issue.record("Expected rejection", sourceLocation: sourceLocation)
    } catch let error as FinTSDialogError {
        #expect(error == expected, sourceLocation: sourceLocation)
    } catch {
        Issue.record("Unexpected error type", sourceLocation: sourceLocation)
    }
}
private func assertQuiet(_ value: Any, sourceLocation: SourceLocation = #_sourceLocation) {
    var dumped = ""
    dump(value, to: &dumped)
    for output in [String(describing: value), String(reflecting: value), dumped] {
        for secret in Fx.secrets {
            #expect(!output.contains(secret), sourceLocation: sourceLocation)
        }
    }
    #expect(Mirror(reflecting: value).children.isEmpty, sourceLocation: sourceLocation)
}

private func parsed(_ message: FinTSMessage) throws -> FinTSMessage {
    try FinTSMessage(parsing: try message.serialized())
}

// MARK: - Byte-exact messages

struct PersonalMessageWireTests {
    @Test func initializationWithoutSynchronizeIsByteExact() throws {
        let message = try PersonalMessage.initialization(
            try context(number: 1, dialog: "0"), bpdVersion: 7, product: product(), synchronize: false)
        let expected = try Expectation(dialog: "0", number: 1).bytes([
            hkidn(system: Fx.system), hkvvb(bpd: 7), hktanStart("HKIDN")
        ])
        #expect(try text(message.serialized()) == text(expected))
        #expect(message.dialogID == "0")
        #expect(message.messageNumber == 1)
    }

    @Test func initializationWithSynchronizeIsByteExact() throws {
        let message = try PersonalMessage.initialization(
            try context(number: 1, system: nil, dialog: "0"), bpdVersion: 0, product: product(), synchronize: true)
        let expected = try Expectation(dialog: "0", number: 1, party: "0").bytes([
            hkidn(system: nil), hkvvb(bpd: 0), hktanStart("HKIDN"), hksyn
        ])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func initializationWithMediumCarriesItInDE12Only() throws {
        let message = try PersonalMessage.initialization(
            try context(number: 1, dialog: "0", medium: Fx.medium), bpdVersion: 7, product: product(),
            synchronize: false)
        let expected = try Expectation(dialog: "0", number: 1).bytes([
            hkidn(system: Fx.system), hkvvb(bpd: 7), hktanStart("HKIDN", medium: Fx.medium)
        ])
        let wire = try message.serialized()
        #expect(text(wire) == text(expected))
        #expect(occurrences(of: Fx.medium, in: wire) == 1)
        let plain = try PersonalMessage.initialization(
            try context(number: 1, dialog: "0"), bpdVersion: 7, product: product(), synchronize: false)
        #expect(occurrences(of: Fx.medium, in: try plain.serialized()) == 0)
    }

    @Test func orderWithTANSegmentIsByteExact() throws {
        let message = try PersonalMessage.order(try context(number: 3), order(), tanSegment: true)
        let expected = try Expectation(number: 3).bytes([order(), hktanStart("HKSAL")])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func orderWithTANSegmentAndMediumIsByteExact() throws {
        let message = try PersonalMessage.order(try context(number: 3, medium: Fx.medium), order(), tanSegment: true)
        let expected = try Expectation(number: 3).bytes([order(), hktanStart("HKSAL", medium: Fx.medium)])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func orderWithoutTANSegmentIsByteExactAndCarriesNoMedium() throws {
        let message = try PersonalMessage.order(try context(number: 3, medium: Fx.medium), order(), tanSegment: false)
        let expected = try Expectation(number: 3).bytes([order()])
        let wire = try message.serialized()
        #expect(text(wire) == text(expected))
        #expect(occurrences(of: "HKTAN", in: wire) == 0)
        #expect(occurrences(of: Fx.medium, in: wire) == 0)
    }

    @Test func orderSegmentNumberIsAssignedByTheEnvelope() throws {
        var odd = order()
        odd.number = 77
        let message = try PersonalMessage.order(try context(number: 3), odd, tanSegment: true)
        let expected = try Expectation(number: 3).bytes([order(), hktanStart("HKSAL")])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func statusIsByteExact() throws {
        let message = try PersonalMessage.status(try context(number: 4), reference: Fx.reference)
        let expected = try Expectation(number: 4).bytes([hktanReference("S")])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func statusNeverCarriesTheMedium() throws {
        let message = try PersonalMessage.status(try context(number: 4, medium: Fx.medium), reference: Fx.reference)
        let expected = try Expectation(number: 4).bytes([hktanReference("S")])
        let wire = try message.serialized()
        #expect(text(wire) == text(expected))
        #expect(occurrences(of: Fx.medium, in: wire) == 0)
    }

    @Test func submitTANIsByteExactWithPINAndTANInHNSHA() throws {
        let tan = try FinTSTAN(Fx.tan)
        let message = try PersonalMessage.submitTAN(try context(number: 5), reference: Fx.reference, tan: tan)
        let expected = try Expectation(number: 5, tan: Fx.tan).bytes([hktanReference("2")])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func submitTANNeverCarriesTheMedium() throws {
        let tan = try FinTSTAN(Fx.tan)
        let message = try PersonalMessage.submitTAN(
            try context(number: 5, medium: Fx.medium), reference: Fx.reference, tan: tan)
        let expected = try Expectation(number: 5, tan: Fx.tan).bytes([hktanReference("2")])
        let wire = try message.serialized()
        #expect(text(wire) == text(expected))
        #expect(occurrences(of: Fx.medium, in: wire) == 0)
    }

    @Test func endIsByteExact() throws {
        let message = try PersonalMessage.end(try context(number: 6))
        let expected = try Expectation(number: 6).bytes([hkend()])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func endUsesTheSystemIDAsPartyWhenGiven() throws {
        // A sync dialog's HKEND follows an init that carried party 0. After HISYN the caller passes the
        // context it likes; with a system ID present the builders use it as the party.
        let message = try PersonalMessage.end(try context(number: 2, system: Fx.system))
        let expected = try Expectation(number: 2, party: Fx.system).bytes([hkend()])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func securityFunctionBoundariesLandInHNSHK() throws {
        for function in [900, 997] {
            let message = try PersonalMessage.end(try context(function: function))
            let expected = try Expectation(function: String(function)).bytes([hkend()])
            #expect(try text(message.serialized()) == text(expected))
        }
    }

    @Test func specialCharactersInPINAreEscapedByTheSerializer() throws {
        let pin = "SNTL+:'?@9"
        let message = try PersonalMessage.end(try context(pin: pin))
        let expected = try Expectation(pin: pin).bytes([hkend()])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func buildingTwiceGivesIdenticalBytes() throws {
        let c = try context(number: 3)
        let first = try PersonalMessage.order(c, order(), tanSegment: true).serialized()
        let second = try PersonalMessage.order(c, order(), tanSegment: true).serialized()
        #expect(first == second)
    }

    @Test func envelopeParsesBackWithHNVSKAndInnerSegmentOrder() throws {
        let c = try context(number: 3)
        let back = try parsed(PersonalMessage.order(c, order(), tanSegment: true))
        #expect(back.encryptionHeader?.id == "HNVSK")
        #expect(back.encryptionHeader?.version == 3)
        #expect(back.segments.map(\.id) == ["HNSHK", "HKSAL", "HKTAN", "HNSHA"])
        #expect(back.dialogID == Fx.dialog)
        #expect(back.messageNumber == 3)
    }

    // MARK: Time zone

    @Test(arguments: Stamp.all) func dateAndTimeAreInTheInjectedZone(stamp: Stamp) throws {
        let message = try PersonalMessage.end(try context(stamp: stamp))
        let expected = try Expectation(stamp: stamp).bytes([hkend()])
        #expect(try text(message.serialized()) == text(expected))
    }

    @Test func fractionalSecondsAreTruncatedForDateTimeAndSecref() throws {
        // Reading: "unixSeconds(now)" is the whole seconds (floor), and the time of day drops the fraction.
        let stamp = Stamp.berlin
        let fractional = stamp.date.addingTimeInterval(0.75)
        let message = try PersonalMessage.end(try context(stamp: stamp, now: fractional))
        let expected = try Expectation(stamp: stamp).bytes([hkend()])
        #expect(try text(message.serialized()) == text(expected))
    }

    // MARK: Control reference, security reference, party

    @Test func controlReferenceMatchesInHNSHKAndHNSHAForEveryBuilder() throws {
        let tan = try FinTSTAN(Fx.tan)
        // ADJUDICATION 2: the init is always dialog 0 / message 1; every later message has the bank's dialog ID and 2...9999.
        for number in [1, 2, 17, 9_999] {
            let c = try context(number: number)
            let messages = number == 1 ? [
                try PersonalMessage.initialization(try context(number: 1, dialog: "0"), bpdVersion: 1, product: product(),
                                                   synchronize: false)
            ] : [
                try PersonalMessage.order(c, order(), tanSegment: true),
                try PersonalMessage.status(c, reference: Fx.reference),
                try PersonalMessage.submitTAN(c, reference: Fx.reference, tan: tan),
                try PersonalMessage.end(c)
            ]
            for message in messages {
                let back = try parsed(message)
                let shk = try #require(back.segments.first)
                let sha = try #require(back.segments.last)
                #expect(shk.id == "HNSHK" && sha.id == "HNSHA")
                #expect(try shk.an(4) == String(number))
                #expect(try sha.an(2) == String(number))
                #expect(String(number) != "0")
            }
        }
    }

    private func secref(_ shk: Segment) throws -> Int {
        let raw = try shk.an(8)
        return try #require(raw.flatMap { Int($0) })
    }

    @Test func securityReferenceIsStrictlyIncreasingAcrossMessagesAndRuns() throws {
        var previous = 0
        for number in 2...6 {
            let message = try PersonalMessage.end(try context(number: number))
            let shk = try #require(try parsed(message).segments.first)
            let value = try secref(shk)
            #expect(value == Stamp.berlin.seconds * 10_000 + number)
            #expect(value > previous)
            previous = value
        }
        // A later run (one second on) restarting at a low message number still exceeds the earlier run's highest value.
        let high = try PersonalMessage.end(try context(number: 9_999))
        let later = try PersonalMessage.end(try context(number: 2, now: Stamp.berlin.date.addingTimeInterval(1)))
        let highValue = try secref(#require(parsed(high).segments.first))
        let laterValue = try secref(#require(parsed(later).segments.first))
        #expect(laterValue > highValue)
        #expect(String(highValue).count <= 16)
    }

    @Test func partyIsZeroWithSynchronizeAndTheSystemIDOtherwise() throws {
        let sync = try parsed(PersonalMessage.initialization(
            try context(number: 1, system: nil, dialog: "0"), bpdVersion: 0, product: product(), synchronize: true))
        let shkSync = try #require(sync.segments.first)
        #expect(try shkSync.an(7, 3) == "0")
        #expect(try sync.encryptionHeader?.an(5, 3) == "0")
        #expect(try sync.segments[1].an(4) == "0")
        #expect(sync.segments.last?.id == "HNSHA")
        #expect(sync.segments.map(\.id) == ["HNSHK", "HKIDN", "HKVVB", "HKTAN", "HKSYN", "HNSHA"])

        let normal = try parsed(PersonalMessage.initialization(
            try context(number: 1, dialog: "0"), bpdVersion: 0, product: product(), synchronize: false))
        #expect(try normal.segments[0].an(7, 3) == Fx.system)
        #expect(try normal.encryptionHeader?.an(5, 3) == Fx.system)
        #expect(try normal.segments[1].an(4) == Fx.system)
        #expect(normal.segments.map(\.id) == ["HNSHK", "HKIDN", "HKVVB", "HKTAN", "HNSHA"])

        let ordinary = try parsed(PersonalMessage.end(try context(number: 2)))
        #expect(try ordinary.segments[0].an(7, 3) == Fx.system)
        #expect(try ordinary.encryptionHeader?.an(5, 3) == Fx.system)
    }

    // MARK: PIN and TAN placement

    private func allMessages(number: Int = 3) throws -> [(name: String, wire: Data)] {
        let c = try context(number: number, medium: Fx.medium)
        let tan = try FinTSTAN(Fx.tan)
        return [
            ("init", try PersonalMessage.initialization(try context(number: 1, dialog: "0", medium: Fx.medium), bpdVersion: 1,
                                                        product: product(), synchronize: false).serialized()),
            ("order", try PersonalMessage.order(c, order(), tanSegment: true).serialized()),
            ("status", try PersonalMessage.status(c, reference: Fx.reference).serialized()),
            ("submit", try PersonalMessage.submitTAN(c, reference: Fx.reference, tan: tan).serialized()),
            ("end", try PersonalMessage.end(c).serialized())
        ]
    }

    @Test func pinAppearsExactlyOnceInEveryMessage() throws {
        for (name, wire) in try allMessages() {
            #expect(occurrences(of: Fx.pin, in: wire) == 1, Comment(rawValue: name))
        }
    }

    @Test func pinIsOnlyInHNSHA() throws {
        for (name, wire) in try allMessages() {
            let back = try FinTSMessage(parsing: wire)
            let sha = try #require(back.segments.last)
            #expect(try sha.an(4, 1) == Fx.pin, Comment(rawValue: name))
            let others = try FinTSSyntax.serialize(Array(back.segments.dropLast()) + [back.encryptionHeader!])
            #expect(occurrences(of: Fx.pin, in: others) == 0, Comment(rawValue: name))
        }
    }

    @Test func tanAppearsOnlyInSubmitTANsHNSHA() throws {
        for (name, wire) in try allMessages() {
            let count = occurrences(of: Fx.tan, in: wire)
            #expect(count == (name == "submit" ? 1 : 0), Comment(rawValue: name))
            let sha = try #require(try FinTSMessage(parsing: wire).segments.last)
            if name == "submit" {
                #expect(try sha.an(4, 2) == Fx.tan)
                #expect(sha.elements[2].count == 2)
            } else {
                #expect(sha.elements[2].count == 1, Comment(rawValue: name))
                #expect(sha.field(4, 2) == nil, Comment(rawValue: name))
            }
        }
    }

    @Test func hnshaLeavesTheValidationResultEmptyInEveryMessage() throws {
        for (name, wire) in try allMessages() {
            let sha = try #require(try FinTSMessage(parsing: wire).segments.last)
            #expect(sha.version == 2, Comment(rawValue: name))
            #expect(sha.field(3) == .text(""), Comment(rawValue: name))
        }
    }

    // MARK: Redaction

    @Test func typesAndContextAreRedacted() throws {
        let user = try FinTSUser(bankCode: Fx.bank, userID: Fx.user, customerID: Fx.customer)
        assertQuiet(user)
        assertQuiet(try FinTSPIN(Fx.pin))
        assertQuiet(try FinTSTAN(Fx.tan))
        assertQuiet(try SecuritySetup(securityFunction: 923, tanMedium: Fx.medium))
        assertQuiet(try context(medium: Fx.medium))
    }

    @Test func builtMessagesAndBuilderErrorsAreRedacted() throws {
        let c = try context(medium: Fx.medium)
        let tan = try FinTSTAN(Fx.tan)
        let messages = [
            try PersonalMessage.initialization(try context(number: 1, system: nil, dialog: "0", medium: Fx.medium),
                                               bpdVersion: 1, product: product(), synchronize: true),
            try PersonalMessage.order(c, order(), tanSegment: true),
            try PersonalMessage.status(c, reference: Fx.reference),
            try PersonalMessage.submitTAN(c, reference: Fx.reference, tan: tan),
            try PersonalMessage.end(c)
        ]
        for message in messages { assertQuiet(message) }
    }

    @Test func dialogErrorsAreFixedSentencesWithoutValues() {
        let errors: [FinTSDialogError] = [.invalidBankCode, .invalidUser, .invalidPIN, .invalidTAN, .invalidSecurityFunction]
        for error in errors {
            assertQuiet(error)
            #expect(!String(describing: error).isEmpty)
        }
        #expect(Set(errors.map { String(describing: $0) }).count == errors.count)
    }

    @Test func rejectedInputDoesNotEchoIntoTheError() {
        let pin = "SNTLPIN\u{3A9}"
        do { _ = try FinTSPIN(pin); Issue.record("Expected rejection") } catch {
            assertQuiet(error)
            #expect(!String(describing: error).contains("SNTLPIN"))
        }
        do { _ = try FinTSUser(bankCode: Fx.bank, userID: " TESTUSER1", customerID: Fx.customer); Issue.record("Expected rejection") } catch {
            assertQuiet(error)
        }
        do { _ = try FinTSTAN("SNTLTAN\u{3A9}"); Issue.record("Expected rejection") } catch {
            assertQuiet(error)
            #expect(!String(describing: error).contains("SNTLTAN"))
        }
    }

    @Test func invalidContextValuesFailWithoutLeaking() throws {
        // Either the builder or the serializer must reject; no error may carry a value.
        let tan = try FinTSTAN(Fx.tan)
        let attempts: [(String, () throws -> Data)] = [
            ("reference outside Latin-1", { try PersonalMessage.status(try context(), reference: "SNTLREF\u{3A9}").serialized() }),
            ("reference with boundary space", { try PersonalMessage.status(try context(), reference: "SNTLREF0001 ").serialized() }),
            ("TAN submit reference outside Latin-1",
             { try PersonalMessage.submitTAN(try context(), reference: "SNTLREF\u{3A9}", tan: tan).serialized() }),
            ("message number zero", { try PersonalMessage.end(try context(number: 0)).serialized() }),
            ("message number 10000", { try PersonalMessage.end(try context(number: 10_000)).serialized() }),
            ("dialog ID with boundary space", { try PersonalMessage.end(try context(dialog: "SNTLDIALOG01 ")).serialized() }),
            ("empty dialog ID", { try PersonalMessage.end(try context(dialog: "")).serialized() })
        ]
        for (name, attempt) in attempts {
            do {
                _ = try attempt()
                Issue.record(Comment(rawValue: "Expected rejection: \(name)"))
            } catch {
                assertQuiet(error)
            }
        }
    }
}

// MARK: - Validation

struct PersonalMessageValidationTests {
    private func user(_ bank: String = Fx.bank, _ id: String = Fx.user, _ customer: String = Fx.customer) throws(FinTSDialogError) -> FinTSUser {
        try FinTSUser(bankCode: bank, userID: id, customerID: customer)
    }

    @Test func validUserIsAcceptedAndEquatable() throws {
        let first = try user()
        let second = try user()
        #expect(first == second)
        let other = try user(Fx.bank, "TESTUSER2")
        #expect(first != other)
    }

    @Test(arguments: ["", "1234567", "123456789", "1234567A", "1234567 ", " 1234567", "１２３４５６７８", "1234567\u{0663}", "12345-78"])
    func badBankCodesAreRejected(_ code: String) {
        rejects(.invalidBankCode) { try user(code) }
    }

    @Test(arguments: [
        "", " TESTUSER1", "TESTUSER1 ", " ", String(repeating: "A", count: 31), "A\nB", "A\rB", "A\u{0}B", "A\u{7F}B",
        "A\u{80}B", "A\u{A0}B", "A\u{3A9}B", "A\u{1F600}B", "9999999999"
    ])
    func badUserIDsAreRejected(_ id: String) {
        rejects(.invalidUser) { try user(Fx.bank, id) }
    }

    @Test(arguments: [
        "", " TESTCUST1", "TESTCUST1 ", String(repeating: "B", count: 31), "A\nB", "A\u{3A9}B", "9999999999"
    ])
    func badCustomerIDsAreRejected(_ id: String) {
        rejects(.invalidUser) { try user(Fx.bank, Fx.user, id) }
    }

    @Test(arguments: [
        "A", String(repeating: "A", count: 30), String(repeating: "\u{E9}", count: 30), "TEST USER", "A+B:C'D?E@F",
        "99999999990", "999999999", "09999999999"
    ])
    func goodUserAndCustomerIDsAreAccepted(_ id: String) throws {
        _ = try user(Fx.bank, id, id)
    }

    @Test func lengthIsCountedInScalarsNotBytes() throws {
        _ = try user(Fx.bank, String(repeating: "\u{E9}", count: 30), Fx.customer)
        rejects(.invalidUser) { try user(Fx.bank, String(repeating: "\u{E9}", count: 31), Fx.customer) }
    }

    @Test func goodPINs() throws {
        for pin in ["A", String(repeating: "A", count: 99), "SNTL PIN", "SNTL+:'?@x", "9999999999", String(repeating: "\u{FF}", count: 99)] {
            _ = try FinTSPIN(pin)
        }
    }

    @Test(arguments: [
        "", String(repeating: "A", count: 100), " A", "A ", " ", "A\nB", "A\rB", "A\u{0}B", "A\u{3A9}", "A\u{A0}"
    ])
    func badPINs(_ pin: String) {
        rejects(.invalidPIN) { try FinTSPIN(pin) }
    }

    @Test func goodTANs() throws {
        for tan in ["1", String(repeating: "7", count: 99), "123 456", "SNTL+:'?@x", String(repeating: "\u{FF}", count: 99)] {
            _ = try FinTSTAN(tan)
        }
    }

    @Test(arguments: [
        "", String(repeating: "7", count: 100), " 1", "1 ", " ", "1\n2", "1\r2", "1\u{0}2", "12\u{3A9}", "1\u{A0}"
    ])
    func badTANs(_ tan: String) {
        rejects(.invalidTAN) { try FinTSTAN(tan) }
    }

    @Test(arguments: [900, 901, 923, 996, 997])
    func goodSecurityFunctions(_ function: Int) throws {
        _ = try SecuritySetup(securityFunction: function, tanMedium: nil)
    }

    @Test(arguments: [Int.min, -1, 0, 1, 100, 899, 998, 999, 1_000, 9_999, Int.max])
    func badSecurityFunctions(_ function: Int) {
        rejects(.invalidSecurityFunction) { try SecuritySetup(securityFunction: function, tanMedium: nil) }
    }

    @Test func securitySetupEquatable() throws {
        #expect(try SecuritySetup(securityFunction: 923, tanMedium: "M") == SecuritySetup(securityFunction: 923, tanMedium: "M"))
        #expect(try SecuritySetup(securityFunction: 923, tanMedium: "M") != SecuritySetup(securityFunction: 923, tanMedium: nil))
        #expect(try SecuritySetup(securityFunction: 923, tanMedium: nil) != SecuritySetup(securityFunction: 924, tanMedium: nil))
    }

    @Test func goodMedia() throws {
        for medium in ["M", String(repeating: "M", count: 32), "Testmedium 1", "A+B:C", String(repeating: "\u{E9}", count: 32)] {
            _ = try SecuritySetup(securityFunction: 923, tanMedium: medium)
        }
    }

    @Test(arguments: [
        String(repeating: "M", count: 33), " M", "M ", " ", "M\nN", "M\u{3A9}", "M\u{0}"
    ])
    func badMedia(_ medium: String) {
        rejects(.invalidSecurityFunction) { try SecuritySetup(securityFunction: 923, tanMedium: medium) }
    }

    @Test func emptyMediumIsRejected() {
        // Reading: an..32 has a minimum length of one, and a present-but-empty medium would put an empty DE12 on the wire.
        rejects(.invalidSecurityFunction) { try SecuritySetup(securityFunction: 923, tanMedium: "") }
    }

    @Test func badFunctionWithBadMediumIsStillInvalidSecurityFunction() {
        // An out-of-range function with a bad medium is still .invalidSecurityFunction (the only case that exists).
        rejects(.invalidSecurityFunction) { try SecuritySetup(securityFunction: 899, tanMedium: " ") }
    }
}

// MARK: - Shared nested parse budget

struct PersonalMessageBudgetTests {
    private func fieldCount(_ segments: [Segment]) -> Int {
        segments.reduce(0) { total, segment in
            total + (segment.reference == nil ? 3 : 4) + segment.elements.reduce(0) { $0 + $1.count }
        }
    }
    /// A single inner segment carrying exactly the components needed to reach `total` fields for the whole message.
    private func enveloped(totalFields total: Int) throws -> Data {
        let header = hnvsk(party: Fx.system, stamp: .berlin)
        let outer = envelope(dialog: Fx.dialog, number: 1, header: header, payload: Data(), innerCount: 1)
        let innerFields = total - fieldCount(outer)
        let inner = Segment(id: "HKTST", number: 2, version: 1,
                            elements: [Array(repeating: .text(""), count: innerFields - 3)])
        let payload = try FinTSSyntax.serialize([inner])
        var full = envelope(dialog: Fx.dialog, number: 1, header: header, payload: payload, innerCount: 1)
        #expect(fieldCount(full) + innerFields == total) // the payload counts once, as the binary field
        let measured = try FinTSSyntax.serialize(full).count
        full[0].elements[0] = T(twelve(measured))
        return try FinTSSyntax.serialize(full)
    }
    private func plain(totalFields total: Int) throws -> Data {
        let head = Segment(id: "HNHBK", number: 1, version: 3, elements: [T(twelve(0)), T("300"), T(Fx.dialog), T("1")])
        let trailer = Segment(id: "HNHBS", number: 3, version: 1, elements: [T("1")])
        let body = Segment(id: "HKTST", number: 2, version: 1,
                           elements: [Array(repeating: .text(""), count: total - fieldCount([head, trailer]) - 3)])
        var all = [head, body, trailer]
        let measured = try FinTSSyntax.serialize(all).count
        all[0].elements[0] = T(twelve(measured))
        return try FinTSSyntax.serialize(all)
    }

    @Test func outerPlusInnerFieldsAtTheLimitParse() throws {
        let data = try enveloped(totalFields: FinTSLimit.fields.value)
        let message = try FinTSMessage(parsing: data)
        #expect(message.segments.count == 1)
        #expect(message.encryptionHeader != nil)
    }

    @Test func outerPlusInnerFieldsOneOverTheLimitAreRejected() throws {
        let data = try enveloped(totalFields: FinTSLimit.fields.value + 1)
        #expect(throws: FinTSError.limitExceeded(.fields)) { try FinTSMessage(parsing: data) }
    }

    @Test func innerFieldsAloneBelowTheLimitStillFailWhenTheOuterPartPushesOver() throws {
        // The inner payload has fewer than the limit, so a per-parse budget would accept it.
        let data = try enveloped(totalFields: FinTSLimit.fields.value + 20)
        #expect(throws: FinTSError.limitExceeded(.fields)) { try FinTSMessage(parsing: data) }
    }

    @Test func unwrappedMessageBudgetIsUnchanged() throws {
        let atLimit = try plain(totalFields: FinTSLimit.fields.value)
        _ = try FinTSMessage(parsing: atLimit)
        // The serializer itself refuses more than the limit, so add one component to the at-limit bytes by hand.
        var raw = text(atLimit)
        let trailerStart = try #require(raw.range(of: "'HNHBS"))
        raw.insert(":", at: trailerStart.lowerBound)
        raw.replaceSubrange(raw.index(raw.startIndex, offsetBy: 10)..<raw.index(raw.startIndex, offsetBy: 22),
                            with: twelve(raw.count))
        let over = try #require(raw.data(using: .isoLatin1))
        #expect(throws: FinTSError.limitExceeded(.fields)) { try FinTSMessage(parsing: over) }
    }

    @Test func smallEnvelopedMessageStillParses() throws {
        let data = try enveloped(totalFields: 100)
        #expect(try FinTSMessage(parsing: data).segments.count == 1)
    }
}
