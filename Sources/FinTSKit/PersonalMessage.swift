// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// Personal PIN/TAN messages: HNSHK, the body and HNSHA inside the HNVSK/HNVSD envelope, which
/// `FinTSMessage.serialized()` numbers and wraps (Formals B.8, pp.41–42; PIN/TAN F.2, pp.234–237).
/// Field contents: HBCI B.5.1–B.5.3, pp.41–45, with the PIN/TAN rules of PIN/TAN B.9, pp.77–79, which govern.
/// Every builder sends the PIN; only `submitTAN` sends a TAN (PIN/TAN B.9.7, p.79; D, p.149).
enum PersonalMessage {
    /// `systemID` is nil only in the synchronisation dialog, whose messages identify party 0 (Formals C.8, p.74).
    struct Context: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        var user: FinTSUser
        var pin: FinTSPIN
        var security: SecuritySetup
        var systemID: String?
        var dialogID: String
        var messageNumber: Int
        var now: Date
        var timeZone: TimeZone
        /// HKTAN version: the HITANS version of the configured method. Processes 2 and 4 keep their positions in
        /// #6 and #7 (PIN/TAN B.5.1, pp.58–59; B.5.2, p.65); process S exists only in #7.
        var tanVersion = 7
        var description: String { "PersonalMessage.Context(<redacted>)" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    /// Dialog initialisation (Formals C.3, pp.49–54): HKTAN process 4 directly after HKVVB (PIN/TAN B.4.3.4,
    /// p.53). With `synchronize`, HKSYN mode 0 follows and system ID and party are 0 (Formals C.8, pp.74–76).
    static func initialization(_ c: Context, bpdVersion: Int, product: FinTSProduct,
                               synchronize: Bool) throws(FinTSError) -> FinTSMessage {
        guard c.dialogID == "0", c.messageNumber == 1 else { throw .invalidMessage(.invalidHeader) }
        guard (0...999).contains(bpdVersion) else { throw .invalidArgument(.num) }
        let party = try synchronize ? "0" : systemParty(c, required: true)
        var body = [
            Segment(id: "HKIDN", number: 0, version: 2, elements: [
                group("280", c.user.bankCode), group(c.user.customerID), group(party), group("1")
            ]),
            Segment(id: "HKVVB", number: 0, version: 3, elements: [
                group(String(bpdVersion)), group("0"), group("0"), group(product.id), group(product.version)
            ]),
            try tanRequest(c, for: "HKIDN")
        ]
        if synchronize { body.append(Segment(id: "HKSYN", number: 0, version: 3, elements: [group("0")])) }
        return try signed(c, party: party, body)
    }

    /// An order in an open dialog, optionally followed by HKTAN process 4 naming it (PIN/TAN B.5.2, pp.64–66).
    /// The dialog layer must not send orders in a synchronisation dialog (Formals C.8, p.75).
    static func order(_ c: Context, _ order: Segment, tanSegment: Bool) throws(FinTSError) -> FinTSMessage {
        try requireOpenDialog(c)
        let party = try systemParty(c, required: false)
        return try signed(c, party: party, tanSegment ? [order, try tanRequest(c, for: order.id)] : [order])
    }

    /// Decoupled status query, HKTAN process S (PIN/TAN B.4.3.4, p.54; B.5.2, p.65).
    static func status(_ c: Context, reference: String) throws(FinTSError) -> FinTSMessage {
        try tanFollowUp(c, process: "S", reference: reference, tan: nil)
    }

    /// TAN submission, HKTAN process 2; the TAN goes into HNSHA (PIN/TAN B.4.3.3, p.52; B.5.2, p.65).
    static func submitTAN(_ c: Context, reference: String, tan: FinTSTAN) throws(FinTSError) -> FinTSMessage {
        try tanFollowUp(c, process: "2", reference: reference, tan: tan)
    }

    /// Dialog end (Formals C.4, pp.61–62).
    static func end(_ c: Context) throws(FinTSError) -> FinTSMessage {
        try requireOpenDialog(c)
        let party = try systemParty(c, required: false)
        return try signed(c, party: party, [Segment(id: "HKEND", number: 0, version: 1, elements: [group(c.dialogID)])])
    }

    /// DE3–5 empty, DE6 Auftragsreferenz an..35, DE7 "Weitere TAN folgt" = N (PIN/TAN B.5.2, p.65).
    /// "noref" is the bank's filler for no reference (PIN/TAN B.4.3.3, pp.52–53) and is never echoed.
    private static func tanFollowUp(_ c: Context, process: String, reference: String,
                                    tan: FinTSTAN?) throws(FinTSError) -> FinTSMessage {
        try requireOpenDialog(c)
        guard isPlainAN(reference, maximum: 35), reference != "noref" else { throw .invalidArgument(.an) }
        guard process != "S" || c.tanVersion == 7 else { throw .invalidArgument(.num) }
        let party = try systemParty(c, required: false)
        let request = Segment(id: "HKTAN", number: 0, version: try tanVersion(c), elements: [
            group(process), group(""), group(""), group(""), group(reference), group("N")
        ])
        return try signed(c, party: party, [request], tan: tan)
    }

    /// HKTAN process 4: DE3 names the segment; DE12 carries the medium only when one is set,
    /// with DE4–11 empty (PIN/TAN B.5.1, pp.58–59; B.5.2, pp.65–66).
    private static func tanRequest(_ c: Context, for segmentID: String) throws(FinTSError) -> Segment {
        var elements = [group("4"), group(segmentID)]
        if let medium = c.security.tanMedium { elements += Array(repeating: group(""), count: 8) + [group(medium)] }
        return Segment(id: "HKTAN", number: 0, version: try tanVersion(c), elements: elements)
    }

    private static func tanVersion(_ c: Context) throws(FinTSError) -> Int {
        guard c.tanVersion == 6 || c.tanVersion == 7 else { throw .invalidArgument(.num) }
        return c.tanVersion
    }

    private static func requireOpenDialog(_ c: Context) throws(FinTSError) {
        guard c.dialogID != "0", (2...9999).contains(c.messageNumber) else { throw .invalidMessage(.invalidHeader) }
    }

    /// The system ID as an identity: id (an..30) and never 0 (Formals B.4.2, p.22; C.8, p.74).
    private static func systemParty(_ c: Context, required: Bool) throws(FinTSError) -> String {
        guard let systemID = c.systemID else {
            if required { throw .invalidArgument(.an) }
            return "0"
        }
        guard isPlainAN(systemID, maximum: 30), systemID != "0" else { throw .invalidArgument(.an) }
        return systemID
    }

    private static func signed(_ c: Context, party: String, _ body: [Segment],
                               tan: FinTSTAN? = nil) throws(FinTSError) -> FinTSMessage {
        let reference = try securityReference(c)
        let stamp = try timestamp(c)
        // Security profile PIN version 2 in every message of a two-step dialog (PIN/TAN B.9.1, p.78).
        let profile = group("PIN", "2")
        let details = group("1", "", party) // CID unset (PIN/TAN B.9.3, p.78; HBCI D, p.109).
        let control = group(String(c.messageNumber)) // an..14, never 0; equal in HNSHK and HNSHA (HBCI pp.41, 44).
        func key(_ type: String) -> [Field] { group("280", c.user.bankCode, c.user.userID, type, "0", "0") }
        // HBCI B.5.3, p.45; PIN/TAN B.9.8–B.9.9, p.79. The algorithm fillers 13 and 5 follow PIN/TAN, which
        // governs over the HBCI restrictions (HBCI D, p.113); no IV.
        let envelope = Segment(id: "HNVSK", number: 998, version: 3, elements: [
            profile, group("998"), group("1"), details, stamp,
            [.text("2"), .text("2"), .text("13"), .binary(Data(count: 8)), .text("5"), .text("1")],
            key("V"), group("0")
        ])
        // HBCI B.5.1, pp.41–43; PIN/TAN B.9.4–B.9.6, p.78: hash parameter unset, signature fillers 10 and 16.
        let header = Segment(id: "HNSHK", number: 0, version: 4, elements: [
            profile, group(String(c.security.securityFunction)), control, group("1"), group("1"), details,
            group(reference), stamp, group("1", "999", "1"), group("6", "10", "16"), key("S")
        ])
        // HBCI B.5.2, p.44; PIN/TAN B.9.7, p.79; D, p.117: validation result unset, then PIN[:TAN].
        let closure = Segment(id: "HNSHA", number: 0, version: 2, elements: [
            control, group(""), [.text(c.pin.text)] + (tan.map { [.text($0.text)] } ?? [])
        ])
        let segments = ([header] + body + [closure]).enumerated().map { index, original in
            var segment = original
            segment.number = index + 2
            return segment
        }
        return FinTSMessage(dialogID: c.dialogID, messageNumber: c.messageNumber,
                            encryptionHeader: envelope, segments: segments)
    }

    /// num ..16 (HBCI D, p.110): seconds since 1970 times 10 000 plus the message number, so it grows across
    /// messages and runs. PIN/TAN needs no signature IDs (PIN/TAN p.73), so no counter is stored.
    private static func securityReference(_ c: Context) throws(FinTSError) -> String {
        let seconds = c.now.timeIntervalSince1970.rounded(.down)
        guard seconds >= 0, seconds <= 999_999_999_999 else { throw .invalidArgument(.num) }
        return String(Int(seconds) * 10_000 + c.messageNumber)
    }

    /// Security date and time, identifier 1, in the sender's local time zone (HBCI D, p.108; Formals B.4.2, p.22).
    private static func timestamp(_ c: Context) throws(FinTSError) -> [Field] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = c.timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: c.now)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let hour = parts.hour, let minute = parts.minute, let second = parts.second
        else { throw .invalidArgument(.dat) }
        let date = try FinTSDate(year: year, month: month, day: day)
        let time = try FinTSTime(hour: hour, minute: minute, second: second)
        return [.text("1"), .date(date), .time(time)]
    }

    private static func group(_ values: String...) -> [Field] { values.map(Field.text) }
}
