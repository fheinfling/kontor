// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Mutation-testing follow-ups for the personal message builders (PR 3b): context validation the builders
/// must do themselves, before any serializer check, plus system-ID, reference, BPD-version and time bounds.
/// All values are synthetic Testbank data.
private enum M3b {
    static let bank = "12345678"
    static let user = "TESTUSER1"
    static let customer = "TESTCUST1"
    static let pin = "SNTLPIN12345"
    static let tan = "SNTLTAN67890"
    static let system = "SNTLSYS0001"
    static let dialog = "SNTLDIALOG01"
    static let reference = "SNTLREF0001"
    // 2026-12-14 12:34:56 UTC
    static let now = Date(timeIntervalSince1970: 1_797_251_696)
    static let zone = TimeZone(identifier: "Europe/Berlin")!

    static func context(number: Int = 2, system: String? = M3b.system, dialog: String = M3b.dialog,
                        now: Date = M3b.now) throws -> PersonalMessage.Context {
        PersonalMessage.Context(
            user: try FinTSUser(bankCode: bank, userID: user, customerID: customer),
            pin: try FinTSPIN(pin),
            security: try SecuritySetup(securityFunction: 923, tanMedium: nil),
            systemID: system, dialogID: dialog, messageNumber: number, now: now, timeZone: zone)
    }
    static func initContext(system: String? = M3b.system, dialog: String = "0", number: Int = 1,
                            now: Date = M3b.now) throws -> PersonalMessage.Context {
        try context(number: number, system: system, dialog: dialog, now: now)
    }
    static func product() throws -> FinTSProduct { try FinTSProduct(id: "TESTPRODUCTID", version: "1.0") }
    static func order() -> Segment { Segment(id: "HKSAL", number: 0, version: 7, elements: [[.text("SNTLACCOUNT")], [.text("N")]]) }
    static func latin1(_ data: Data) -> String { String(data: data, encoding: .isoLatin1)! }

    /// Every open-dialog builder; the closures call the builder only, never `serialized()`.
    static func openDialogBuilders(_ c: PersonalMessage.Context) throws -> [(String, () throws -> FinTSMessage)] {
        let tan = try FinTSTAN(M3b.tan)
        return [
            ("order+HKTAN", { try PersonalMessage.order(c, order(), tanSegment: true) }),
            ("order", { try PersonalMessage.order(c, order(), tanSegment: false) }),
            ("status", { try PersonalMessage.status(c, reference: reference) }),
            ("submitTAN", { try PersonalMessage.submitTAN(c, reference: reference, tan: tan) }),
            ("end", { try PersonalMessage.end(c) })
        ]
    }
}

/// Expects the builder itself (not the serializer) to throw exactly `expected`.
private func builderRejects(_ expected: FinTSError, _ name: String, sourceLocation: SourceLocation = #_sourceLocation,
                            _ body: () throws -> FinTSMessage) {
    do {
        _ = try body()
        Issue.record(Comment(rawValue: "Builder accepted: \(name)"), sourceLocation: sourceLocation)
    } catch let error as FinTSError {
        #expect(error == expected, Comment(rawValue: name), sourceLocation: sourceLocation)
    } catch {
        Issue.record(Comment(rawValue: "Unexpected error type: \(name)"), sourceLocation: sourceLocation)
    }
}

struct Mutation3bPersonalMessageTests {
    // MARK: Header position (dialog ID / message number) checked by the builders

    @Test func initializationRequiresDialogZeroAndMessageOne() throws {
        let product = try M3b.product()
        for (dialog, number) in [(M3b.dialog, 1), ("0", 2), (M3b.dialog, 2), ("0", 9_999)] {
            builderRejects(.invalidMessage(.invalidHeader), "init dialog \(dialog == "0" ? "0" : "X") message \(number)") {
                try PersonalMessage.initialization(try M3b.initContext(dialog: dialog, number: number), bpdVersion: 1,
                                                   product: product, synchronize: false)
            }
        }
        _ = try PersonalMessage.initialization(try M3b.initContext(), bpdVersion: 1, product: product, synchronize: false)
    }

    @Test func openDialogBuildersRejectDialogZeroAndMessageOneBeforeSerializing() throws {
        // Dialog "0" and message 1 are valid header values for the serializer, so only the builder can refuse them.
        for (dialog, number) in [("0", 2), ("0", 9_999), (M3b.dialog, 1), (M3b.dialog, 0), (M3b.dialog, 10_000)] {
            for (name, build) in try M3b.openDialogBuilders(try M3b.context(number: number, dialog: dialog)) {
                builderRejects(.invalidMessage(.invalidHeader), "\(name) dialog \(dialog == "0" ? "0" : "X") message \(number)", build)
            }
        }
        for number in [2, 9_999] {
            for (_, build) in try M3b.openDialogBuilders(try M3b.context(number: number)) {
                _ = try build().serialized()
            }
        }
    }

    // MARK: HKVVB BPD version

    @Test func bpdVersionIsNum3() throws {
        let product = try M3b.product()
        for good in [0, 999] {
            let wire = try PersonalMessage.initialization(try M3b.initContext(), bpdVersion: good, product: product,
                                                          synchronize: false).serialized()
            #expect(M3b.latin1(wire).contains("HKVVB:4:3+\(good)+0+0+TESTPRODUCTID+1.0'"))
        }
        for bad in [-1, 1_000, Int.max] {
            builderRejects(.invalidArgument(.num), "bpd \(bad)") {
                try PersonalMessage.initialization(try M3b.initContext(), bpdVersion: bad, product: product, synchronize: false)
            }
        }
    }

    // MARK: HKTAN DE6 Auftragsreferenz (an..35, never "noref")

    @Test func referenceBoundsAreCheckedByTheBuilder() throws {
        let c = try M3b.context(number: 3)
        let tan = try FinTSTAN(M3b.tan)
        for good in ["R", String(repeating: "R", count: 34), String(repeating: "R", count: 35), "NOREF", "noref1", "SNTL REF"] {
            let status = try PersonalMessage.status(c, reference: good).serialized()
            #expect(M3b.latin1(status).contains("HKTAN:3:7+S++++\(good)+N'"))
            let submit = try PersonalMessage.submitTAN(c, reference: good, tan: tan).serialized()
            #expect(M3b.latin1(submit).contains("HKTAN:3:7+2++++\(good)+N'"))
        }
        // "A\nB" is valid serializer text, so a builder that skips the an check would put a line break on the wire.
        for bad in ["", String(repeating: "R", count: 36), "noref", "A\nB", "A\rB", " R", "R ", "R\u{3A9}"] {
            builderRejects(.invalidArgument(.an), "status reference") { try PersonalMessage.status(c, reference: bad) }
            builderRejects(.invalidArgument(.an), "submit reference") {
                try PersonalMessage.submitTAN(c, reference: bad, tan: tan)
            }
        }
    }

    // MARK: System ID / party

    @Test func initializationWithoutSynchronizeRequiresASystemID() throws {
        builderRejects(.invalidArgument(.an), "init without system ID") {
            try PersonalMessage.initialization(try M3b.initContext(system: nil), bpdVersion: 1, product: try M3b.product(),
                                               synchronize: false)
        }
    }

    @Test func systemIDIsAnIdentityOfAtMost30Characters() throws {
        let thirty = "S" + String(repeating: "7", count: 29)
        let initWire = try PersonalMessage.initialization(try M3b.initContext(system: thirty), bpdVersion: 1,
                                                          product: try M3b.product(), synchronize: false).serialized()
        let back = try FinTSMessage(parsing: initWire)
        #expect(try back.segments[0].an(7, 3) == thirty)
        #expect(try back.segments[1].an(4) == thirty)
        #expect(try back.encryptionHeader?.an(5, 3) == thirty)
        let endWire = try PersonalMessage.end(try M3b.context(system: thirty)).serialized()
        #expect(try FinTSMessage(parsing: endWire).segments[0].an(7, 3) == thirty)

        // "0" is the sync party, never a system ID; "" and line breaks are valid serializer text but not an id.
        for bad in ["0", "", "A\nB", "A\rB", thirty + "7", " S", "S ", "S\u{3A9}"] {
            builderRejects(.invalidArgument(.an), "init system ID") {
                try PersonalMessage.initialization(try M3b.initContext(system: bad), bpdVersion: 1,
                                                   product: try M3b.product(), synchronize: false)
            }
            for (name, build) in try M3b.openDialogBuilders(try M3b.context(system: bad)) {
                builderRejects(.invalidArgument(.an), "\(name) system ID", build)
            }
        }
    }

    @Test func synchronizationUsesPartyZeroEvenWhenASystemIDIsGiven() throws {
        let message = try PersonalMessage.initialization(try M3b.initContext(system: M3b.system), bpdVersion: 0,
                                                         product: try M3b.product(), synchronize: true)
        let wire = try message.serialized()
        let back = try FinTSMessage(parsing: wire)
        #expect(back.segments.map(\.id) == ["HNSHK", "HKIDN", "HKVVB", "HKTAN", "HKSYN", "HNSHA"])
        #expect(try back.segments[0].an(7, 3) == "0")
        #expect(try back.segments[1].an(4) == "0")
        #expect(try back.encryptionHeader?.an(5, 3) == "0")
        #expect(!M3b.latin1(wire).contains(M3b.system))
    }

    // MARK: Security reference range (num ..16, never negative)

    @Test func securityReferenceRejectsTimesBeforeTheEpoch() throws {
        for seconds in [-1.0, -0.5, -86_400.0] {
            let c = try M3b.context(now: Date(timeIntervalSince1970: seconds))
            builderRejects(.invalidArgument(.num), "secref at \(seconds)") { try PersonalMessage.end(c) }
        }
        // The epoch itself is the lowest accepted time: the reference is just the message number.
        let epoch = try PersonalMessage.end(try M3b.context(number: 7, now: Date(timeIntervalSince1970: 0.5)))
        let shk = try #require(try FinTSMessage(parsing: try epoch.serialized()).segments.first)
        #expect(try shk.an(8) == "7")
    }

    @Test func securityReferenceBeyondNum16IsRejectedAsNum() throws {
        // 10^12 seconds would give a 17-digit reference; the builder must refuse it as num, not leave it to the date.
        let c = try M3b.context(now: Date(timeIntervalSince1970: 1_000_000_000_000))
        builderRejects(.invalidArgument(.num), "secref 10^12 s") { try PersonalMessage.end(c) }
        let far = try M3b.context(now: Date(timeIntervalSince1970: 1e30))
        builderRejects(.invalidArgument(.num), "secref 1e30 s") { try PersonalMessage.end(far) }
    }
    // MARK: Built message equals what the bank parses

    @Test func builtSegmentsCarryTheirWireNumbers() throws {
        // The dialog layer maps bank feedback (which cites segment numbers) to the sent segments, so the
        // in-memory message must already carry the numbers the serializer writes: HNSHK 2, body, HNSHA last.
        let c = try M3b.context(number: 3)
        var messages = [
            try PersonalMessage.initialization(try M3b.initContext(system: nil), bpdVersion: 0, product: try M3b.product(),
                                               synchronize: true),
            try PersonalMessage.initialization(try M3b.initContext(), bpdVersion: 5, product: try M3b.product(),
                                               synchronize: false)
        ]
        messages += try M3b.openDialogBuilders(c).map { try $0.1() }
        for message in messages {
            #expect(message.segments.map(\.number) == Array(2..<(message.segments.count + 2)))
            #expect(try FinTSMessage(parsing: try message.serialized()) == message)
        }
    }

    // MARK: Redaction of the bank code

    @Test func userAndContextNeverShowTheBankCode() throws {
        // FinTSUser documents that no description, dump or mirror shows the bank code.
        let user = try FinTSUser(bankCode: "87654321", userID: M3b.user, customerID: M3b.customer)
        var c = try M3b.context()
        c.user = user
        for value in [user as Any, c as Any] {
            var dumped = ""
            dump(value, to: &dumped)
            for output in [String(describing: value), String(reflecting: value), dumped] {
                #expect(!output.contains("87654321"))
                #expect(!output.contains(M3b.user) && !output.contains(M3b.customer))
            }
        }
    }
}
