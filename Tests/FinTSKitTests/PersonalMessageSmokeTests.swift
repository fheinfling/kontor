// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Smoke tests for the personal message builders and the shared parse budget; synthetic Testbank values only.
struct PersonalMessageSmokeTests {
    private let pin = "SNTLPIN1", tan = "SNTLTAN1"
    // 2023-11-14 22:13:20 UTC is already the next day at UTC+2.
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func context(systemID: String? = "SYSID1", dialogID: String = "0", messageNumber: Int = 1,
                         medium: String? = nil) throws -> PersonalMessage.Context {
        PersonalMessage.Context(
            user: try FinTSUser(bankCode: "12345678", userID: "TESTUSER1", customerID: "TESTCUST1"),
            pin: try FinTSPIN(pin), security: try SecuritySetup(securityFunction: 921, tanMedium: medium),
            systemID: systemID, dialogID: dialogID, messageNumber: messageNumber, now: now,
            timeZone: try #require(TimeZone(secondsFromGMT: 7200)))
    }
    private func latin1(_ text: String) -> Data { Data(text.unicodeScalars.map { UInt8($0.value) }) }
    private func occurrences(_ needle: String, in data: Data) -> Int {
        let bytes = [UInt8](data), pattern = [UInt8](latin1(needle))
        return (0...(bytes.count - pattern.count)).filter { Array(bytes[$0..<$0 + pattern.count]) == pattern }.count
    }

    @Test func initializationIsByteExact() throws {
        let product = try FinTSProduct(id: "TESTPRODUCT", version: "1.0")
        let wire = try PersonalMessage.initialization(try context(), bpdVersion: 33, product: product,
                                                      synchronize: false).serialized()
        let inner = latin1("HNSHK:2:4+PIN:2+921+1+1+1+1::SYSID1+17000000000001+1:20231115:001320+1:999:1+6:10:16"
            + "+280:12345678:TESTUSER1:S:0:0'HKIDN:3:2+280:12345678+TESTCUST1+SYSID1+1'"
            + "HKVVB:4:3+33+0+0+TESTPRODUCT+1.0'HKTAN:5:7+4+HKIDN'HNSHA:6:2+1++SNTLPIN1'")
        var expected = latin1("HNHBK:1:3+000000000000+300+0+1'HNVSK:998:3+PIN:2+998+1+1::SYSID1"
            + "+1:20231115:001320+2:2:13:@8@") + Data(count: 8)
            + latin1(":5:1+280:12345678:TESTUSER1:V:0:0+0'HNVSD:999:1+@\(inner.count)@") + inner
            + latin1("'HNHBS:7:1+1'")
        expected.replaceSubrange(messageSizeField, with: paddedDigits(expected.count, width: messageSizeWidth).utf8)
        #expect(wire == expected)
        #expect(occurrences(pin, in: wire) == 1)
    }

    @Test func synchronizationSignsAsPartyZero() throws {
        let product = try FinTSProduct(id: "TESTPRODUCT", version: "1.0")
        let message = try PersonalMessage.initialization(try context(systemID: nil), bpdVersion: 0,
                                                         product: product, synchronize: true)
        #expect(message.segments.map(\.id) == ["HNSHK", "HKIDN", "HKVVB", "HKTAN", "HKSYN", "HNSHA"])
        #expect(message.segments[0].field(7, 3) == .text("0"))
        #expect(message.segments[1].field(4) == .text("0"))
    }

    @Test func tanTravelsOnlyWithProcessTwo() throws {
        let c = try context(dialogID: "DLG1", messageNumber: 2)
        let submit = try PersonalMessage.submitTAN(c, reference: "REF1", tan: try FinTSTAN(tan)).serialized()
        #expect(occurrences("HKTAN:3:7+2++++REF1+N'HNSHA:4:2+2++\(pin):\(tan)'", in: submit) == 1)
        let status = try PersonalMessage.status(c, reference: "REF1").serialized()
        #expect(occurrences("HKTAN:3:7+S++++REF1+N'HNSHA:4:2+2++\(pin)'", in: status) == 1)
        #expect(occurrences(tan, in: status) == 0)
    }

    @Test func mediumFillsElementTwelve() throws {
        let c = try context(dialogID: "DLG1", messageNumber: 2, medium: "PHONE1")
        let order = Segment(id: "HKSAL", number: 0, version: 7, elements: [[.text("J")]])
        let wire = try PersonalMessage.order(c, order, tanSegment: true).serialized()
        #expect(occurrences("HKTAN:4:7+4+HKSAL+++++++++PHONE1'", in: wire) == 1)
    }

    @Test func secretsStayOutOfDescriptions() throws {
        let c = try context()
        var dumped = ""
        dump(c, to: &dumped)
        for text in [String(describing: c), String(reflecting: c), dumped,
                     String(describing: try FinTSTAN(tan)), String(describing: c.user)] {
            #expect(![pin, tan, "TESTUSER1", "TESTCUST1", "SYSID1"].contains { text.contains($0) })
        }
        #expect(throws: FinTSDialogError.invalidPIN) { try FinTSPIN(" \(pin)") }
        #expect(throws: FinTSDialogError.invalidUser) {
            try FinTSUser(bankCode: "12345678", userID: "9999999999", customerID: "TESTCUST1")
        }
        #expect(throws: FinTSDialogError.invalidSecurityFunction) { try SecuritySetup(securityFunction: 998, tanMedium: nil) }
    }

    @Test func nestedPayloadSharesTheFieldBudget() throws {
        func wire(_ components: Int) throws -> Data {
            let big = Segment(id: "HKTST", number: 2, version: 1,
                              elements: [Array(repeating: .text("a"), count: components)])
            return try FinTSMessage(dialogID: "0", messageNumber: 1,
                                    encryptionHeader: Segment(id: "HNVSK", number: 998, version: 3, elements: [[.text("x")]]),
                                    segments: [big]).serialized()
        }
        // Outer: HNHBK 3+4, HNVSK 3+1, HNVSD 3+1, HNHBS 3+1. Inner: HKTST 3 + components.
        let components = FinTSLimit.fields.value - 19 - 3
        _ = try FinTSMessage(parsing: try wire(components))
        #expect(throws: FinTSError.limitExceeded(.fields)) { try FinTSMessage(parsing: try wire(components + 1)) }
    }
}
