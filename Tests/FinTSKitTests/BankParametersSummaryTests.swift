// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import Testing
@testable import FinTSKit

/// Synthetic BPD fixtures for the public bank-parameter summary.
/// Layouts: Formals D.2 p.87 (HIBPA v3), I.5 p.187 (HIKOM v4); PIN/TAN B.5.2 pp.63-70 (HITANS v6/v7),
/// B.8.1 pp.74-76 (HIPINS v1), D pp.171-174 (method parameters v6/v7), pp.123, 142-143;
/// Messages C.2.1 pp.41-44 (HIKAZS), C.2.3 p.104 and D p.831 (HICAZS), C.10 pp.408-414 (HISPAS).
/// Group offsets below: the method groups of a HITANS segment start at element 5, component 4.
struct BankParametersSummaryTests {
    // MARK: helpers

    private func equal<T: Equatable>(_ actual: T, _ expected: T,
                                     sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = actual == expected
        #expect(matches, sourceLocation: sourceLocation)
    }
    private func check(sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
        do { try body() } catch { Issue.record("Unexpected error; contents withheld", sourceLocation: sourceLocation) }
    }
    private func seg(_ id: String, _ version: Int, _ number: Int, _ elements: [[String]]) -> Segment {
        Segment(id: id, number: number, version: version, elements: elements.map { $0.map(Field.text) })
    }
    private func position(_ id: String, _ number: Int, _ element: Int, _ component: Int) -> FieldPosition {
        FieldPosition(segmentID: id, segmentNumber: number, element: element, component: component)
    }
    private func parse(_ segments: [Segment]) throws -> BankParameters { try BankParameters(segments: segments) }
    private func failure(_ segments: [Segment]) -> FinTSError? {
        do { _ = try BankParameters(segments: segments); return nil } catch let error as FinTSError { return error } catch { return nil }
    }

    private let urnA = "urn:iso:std:iso:20022:tech:xsd:camt.052.001.08"
    private let outsideURN = "urn:iso:std:iso:20022:tech:xsd:pain.001.001.03"

    private func hibpa(limits: [String]? = ["1024", "60", "300"], version: Int = 3) -> Segment {
        var elements = [["7"], ["280", "12345678"], ["Testbank"], ["1"], ["1"], ["300"]]
        for value in limits ?? [] { elements.append([value]) }
        return seg("HIBPA", version, 2, elements)
    }
    /// One v6 method group: 21 components (fields 1...21).
    private func group6(_ sf: String, dk: String = "mobileTAN", name: String, process: String = "2",
                        mediumRequired: String = "0", activeMedia: String = "") -> [String] {
        [sf, process, "SNTL-TECH-\(sf)", dk, "", name,
         "6", "1", "SNTL-RETURN", "32", "N", "2", "N", "0", "0", "N", "N", "00",
         mediumRequired, "N", activeMedia]
    }
    /// One v7 method group: 26 components (fields 1...26). `decoupled` is fields 22...26.
    private func group7(_ sf: String, dk: String = "mobileTAN", name: String, process: String = "2",
                        mediumRequired: String = "0", activeMedia: String = "",
                        decoupled: [String] = ["", "", "", "", ""]) -> [String] {
        let decoupledMethod = dk == "Decoupled" || dk == "DecoupledPush"
        return [sf, process, "SNTL-TECH-\(sf)", dk, "", name,
                decoupledMethod ? "" : "6", decoupledMethod ? "" : "1", "SNTL-RETURN", "32", "N", "2", "N", "0", "0",
                "N", "N", "00", mediumRequired, "N", activeMedia] + decoupled
    }
    private func hitans(_ version: Int, _ number: Int = 8, groups: [[String]], truncateLastTo: Int? = nil) -> Segment {
        var components = ["N", "N", "1"]
        for (index, group) in groups.enumerated() {
            let last = index == groups.count - 1
            components += last && truncateLastTo != nil ? Array(group.prefix(truncateLastTo ?? group.count)) : group
        }
        return seg("HITANS", version, number, [["1"], ["1"], ["0"], components])
    }
    private var appMethod: [String] {
        group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "5", "2", "J", "J"])
    }
    private var smsMethod: [String] { group7("942", dk: "mobileTAN", name: "TestSMS") }

    private var pinsPairs: [String] {
        ["HKSAL", "N", "HKKAZ", "J", "HKCAZ", "J", "HKSPA", "N", "HKWPD", "J", "HKTAN", "J", "HKCCS", "J"]
    }
    private func hipins(_ pairs: [String]? = nil) -> Segment {
        seg("HIPINS", 1, 5, [["1"], ["1"], ["0"],
                             ["5", "20", "6", "SNTL-USER-LABEL", "SNTL-CUST-LABEL"] + (pairs ?? pinsPairs)])
    }
    private func hikom(_ entries: [[String]]? = nil, version: Int = 4) -> Segment {
        let defaults = [["2", "SNTL-TCP-ADDR"], ["3", "https://fints.testbank.example/fints", "", "MIM", "1"]]
        return seg("HIKOM", version, 3, [["280", "12345678"], ["1"]] + (entries ?? defaults))
    }
    private func header(_ id: String, _ version: Int, _ number: Int, _ parameters: [String]) -> Segment {
        seg(id, version, number, [["1"], ["1"], ["0"], parameters])
    }

    /// The full synthetic BPD, in an order that does not follow the spec (segment order is irrelevant, Formals F p.92).
    private func fullBPD() -> [Segment] {
        [
            header("HIWPDS", 6, 21, ["J"]),
            header("HISPAS", 3, 20, ["J", "J", "N", "N", "0"]),
            header("HISPAS", 1, 19, ["J", "N"]),
            header("HICAZS", 1, 18, ["365", "N", "J", urnA, "urn:example:SNTL-format"]),
            header("HIKAZS", 7, 17, ["365", "J", "N"]),
            header("HIKAZS", 6, 16, ["90", "J", "J"]),
            header("HISALS", 7, 15, ["N"]),
            header("HISALS", 7, 14, ["N"]), // duplicate version: deduplicated
            header("HISALS", 6, 13, ["N"]),
            header("HISALS", 5, 12, ["N"]),
            hitans(8, 11, groups: [group7("950", name: "Future")]), // unknown version
            hitans(7, 10, groups: [appMethod, smsMethod]),
            hitans(6, 9, groups: [group6("942", name: "OldSMS")]),
            hipins(),
            hikom(),
            seg("HIKIM", 2, 7, [["SNTL-HIKIM"]]),
            seg("HIUPA", 4, 6, [["SNTL-UPA"]]),
            seg("HIXYZS", 1, 5, [["SNTL-UNKNOWN"]]),
            hibpa()
        ]
    }

    // MARK: B1 full model

    @Test func fullModelIsReadFromAShuffledBankParameterSet() { check {
        let bank = try parse(fullBPD())
        equal(bank.bpdVersion, 7)
        equal(bank.bankCode, "12345678")
        equal(bank.bankName, "Testbank")
        equal(bank.fintsVersions, [300])
        equal(bank.limits.messageKiB, 1024)
        equal(bank.limits.minimumTimeout, 60)
        equal(bank.limits.maximumTimeout, 300)

        equal(bank.httpsAccess?.count, 1)
        equal(bank.httpsAccess?.first?.address, "https://fints.testbank.example/fints")
        equal(bank.httpsAccess?.first?.filter, "MIM")
        equal(bank.httpsAccess?.first?.filterVersion, 1)

        equal(bank.pinTan?.minimumPIN, 5)
        equal(bank.pinTan?.maximumPIN, 20)
        equal(bank.pinTan?.maximumTAN, 6)
        equal(bank.pinTan?.tanRequired, ["HKSAL": false, "HKKAZ": true, "HKCAZ": true,
                                         "HKSPA": false, "HKWPD": true, "HKTAN": true])

        equal(bank.transactions, ["HKSAL": [5, 6, 7], "HKKAZ": [6, 7], "HKCAZ": [1], "HKSPA": [1, 3], "HKWPD": [6]])
        equal(bank.statementParameters.keys.sorted(), ["HKCAZ", "HKKAZ"])
        equal(bank.statementParameters["HKKAZ"]?.storageDays, 365) // highest HIKAZS (v7) wins over v6
        equal(bank.statementParameters["HKKAZ"]?.entryCountAllowed, true)
        equal(bank.statementParameters["HKKAZ"]?.allAccountsAllowed, false)
        equal(bank.statementParameters["HKCAZ"]?.storageDays, 365)
        equal(bank.statementParameters["HKCAZ"]?.entryCountAllowed, false)
        equal(bank.statementParameters["HKCAZ"]?.allAccountsAllowed, true)
        equal(bank.nationalAccountAllowed, true) // highest HISPAS (v3) wins over v1
        equal(bank.camtFormats, [urnA])
        equal(bank.unparsed, ["HITANS 8"])
    } }

    @Test func tanMethodsComeFromTheHighestParsedVersionOnly() { check {
        let bank = try parse(fullBPD())
        equal(bank.tanMethods.map(\.securityFunction), [921, 942])
        equal(bank.tanMethods.map(\.hitansVersion), [7, 7])
        equal(bank.tanMethods.map(\.name), ["TestApp", "TestSMS"])
        equal(bank.tanMethods.map(\.dkMethod), [.decoupled, .mobileTAN])
        equal(bank.tanMethods.map(\.process), [2, 2])
        equal(bank.tanMethods.map(\.mediumRequired), [0, 0])
        equal(bank.method(921)?.name, "TestApp")
        equal(bank.method(942)?.name, "TestSMS") // v7's entry, not v6's "OldSMS"
        equal(bank.method(942)?.hitansVersion, 7)
        equal(bank.method(999) == nil, true)
    } }

    @Test func decoupledFieldsOfAVersionSevenMethodAreRead() { check {
        let bank = try parse(fullBPD())
        let app = bank.method(921)?.decoupled
        equal(app?.maximumStatusRequests, 30)
        equal(app?.firstWait, 5)
        equal(app?.nextWait, 2)
        equal(app?.manualConfirmation, true)
        equal(app?.automatedPolling, true)
        equal(bank.method(942)?.decoupled == nil, true)
    } }

    @Test func mediumFieldsAreReadFromFieldsNineteenAndTwentyOne() { check {
        let bank = try parse([hibpa(), hitans(7, groups: [
            group7("942", name: "TestSMS", mediumRequired: "2", activeMedia: "3"),
            group7("944", name: "NoMedia", mediumRequired: "1", activeMedia: "")
        ])])
        equal(bank.method(942)?.mediumRequired, 2)
        equal(bank.method(942)?.activeMedia, 3)
        equal(bank.method(944)?.mediumRequired, 1)
        equal(bank.method(944)?.activeMedia, nil)
    } }

    @Test func manualAndAutomatedFlagsAreOptionalForDecoupled() { check {
        let bank = try parse([hibpa(), hitans(7, groups: [
            // fields 25-26 empty (a non-final group keeps its full stride of 26)
            group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "5", "2", "", ""]),
            group7("922", dk: "Decoupled", name: "TestApp2", decoupled: ["10", "3", "1", "N", "N"])
        ])])
        equal(bank.method(921)?.decoupled?.maximumStatusRequests, 30)
        equal(bank.method(921)?.decoupled?.manualConfirmation, nil)
        equal(bank.method(921)?.decoupled?.automatedPolling, nil)
        equal(bank.method(922)?.decoupled?.manualConfirmation, false)
        equal(bank.method(922)?.decoupled?.automatedPolling, false)
    } }

    @Test func segmentOrderDoesNotChangeTheModel() { check {
        let ordered = try parse(fullBPD().reversed())
        let shuffled = try parse(fullBPD().sorted { $0.number < $1.number })
        equal(ordered, shuffled)
    } }

    // MARK: DK method mapping

    @Test func dkMethodIsMappedByExactMatch() { check {
        let table: [(String, BankParameters.DKMethod)] = [
            ("Decoupled", .decoupled), ("DecoupledPush", .decoupledPush), ("App", .app), ("mobileTAN", .mobileTAN),
            ("HHD", .hhd), ("HHDUC", .hhduc), ("HHDOPT1", .hhdopt1), ("decoupled", .other), ("mobiletan", .other),
            ("HHD1.4", .other), ("SNTL-DK-OTHER", .other), ("", .absent)
        ]
        // Version 6 carries the same field 4; there the decoupled fields do not exist.
        let groups = table.enumerated().map { group6(String(900 + $0.offset), dk: $0.element.0, name: "M\($0.offset)") }
        let bank = try parse([hibpa(), hitans(6, groups: groups)])
        equal(bank.tanMethods.count, table.count)
        for (index, entry) in table.enumerated() {
            equal(bank.method(900 + index)?.dkMethod, entry.1)
            equal(bank.method(900 + index)?.decoupled == nil, true)
        }
    } }

    @Test func decoupledPushNeedsNoDecoupledFields() { check {
        let bank = try parse([hibpa(), hitans(7, groups: [group7("930", dk: "DecoupledPush", name: "TestPush")])])
        equal(bank.method(930)?.dkMethod, .decoupledPush)
        equal(bank.method(930)?.decoupled == nil, true)
    } }

    // MARK: truncation, alignment

    @Test func truncatedLastGroupIsAccepted() { check {
        // After the name (field 6), and after field 21: optional trailing fields are absent.
        for keep in [6, 18, 20, 21] {
            let bank = try parse([hibpa(), hitans(7, groups: [appMethod, smsMethod], truncateLastTo: keep)])
            equal(bank.tanMethods.map(\.securityFunction), [921, 942])
            equal(bank.method(942)?.name, "TestSMS")
            equal(bank.method(942)?.activeMedia, nil)
            equal(bank.method(942)?.decoupled == nil, true)
        }
        let v6 = try parse([hibpa(), hitans(6, groups: [group6("942", name: "OldSMS"), group6("944", name: "Two")],
                                           truncateLastTo: 6)])
        equal(v6.tanMethods.map(\.securityFunction), [942, 944])
    } }

    @Test func secondGroupStartsAfterTheStride() { check {
        let v7 = try parse([hibpa(), hitans(7, groups: [smsMethod, group7("944", name: "Second")])])
        equal(v7.method(944)?.name, "Second")
        let v6 = try parse([hibpa(), hitans(6, groups: [group6("942", name: "First"), group6("944", name: "Second")])])
        equal(v6.method(944)?.name, "Second")
        equal(v6.tanMethods.map(\.hitansVersion), [6, 6])
    } }

    @Test func misalignedGroupIsAnInvalidValueAtItsProcessField() {
        // Second group of a v7 segment starts at component 4 + 26 = 30; its process field is component 31.
        let segments = [hibpa(), hitans(7, groups: [smsMethod, group7("944", name: "Second", process: "3")])]
        guard case .invalidValue(let at, _)? = failure(segments) else {
            Issue.record("Expected invalidValue"); return
        }
        equal(at, position("HITANS", 8, 5, 31))
        let first = [hibpa(), hitans(6, groups: [group6("942", name: "First", process: "0")])]
        guard case .invalidValue(let atFirst, _)? = failure(first) else {
            Issue.record("Expected invalidValue"); return
        }
        equal(atFirst, position("HITANS", 8, 5, 5))
    }

    @Test func securityFunctionOutsideNineHundredRangeIsInvalid() {
        for sf in ["123", "998", "89"] {
            let segments = [hibpa(), hitans(7, groups: [group7(sf, name: "Bad")])]
            equal(failure(segments), .invalidValue(position("HITANS", 8, 5, 4), .dig))
        }
        let letters = [hibpa(), hitans(7, groups: [group7("9x1", name: "Bad")])]
        equal(failure(letters), .invalidValue(position("HITANS", 8, 5, 4), .dig))
    }

    @Test func hitansWithoutAnyMethodIsMissingAtTheFirstGroup() {
        for version in [6, 7] {
            let segment = seg("HITANS", version, 8, [["1"], ["1"], ["0"], ["N", "N", "1"]])
            equal(failure([hibpa(), segment]), .missingValue(position("HITANS", 8, 5, 4)))
        }
    }

    @Test func methodNameIsRequired() {
        let noName = group7("942", name: "")
        equal(failure([hibpa(), hitans(7, groups: [noName])]), .missingValue(position("HITANS", 8, 5, 9)))
    }

    // MARK: decoupled errors (B4 plus)

    @Test func decoupledMissingFieldTwentyTwoIsMissingValueAtItsPosition() {
        // Group 0 base component is 4; field n sits at component 4 + n - 1, so field 22 is component 25.
        let empty = group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["", "5", "2", "J", "J"])
        equal(failure([hibpa(), hitans(7, groups: [empty])]), .missingValue(position("HITANS", 8, 5, 25)))
        let truncated = group7("921", dk: "Decoupled", name: "TestApp", decoupled: [])
        equal(failure([hibpa(), hitans(7, groups: [truncated])]), .missingValue(position("HITANS", 8, 5, 25)))
    }

    @Test func decoupledMissingFieldsTwentyThreeAndTwentyFourAreMissingValues() {
        let noFirst = group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "", "2", "J", "J"])
        equal(failure([hibpa(), hitans(7, groups: [noFirst])]), .missingValue(position("HITANS", 8, 5, 26)))
        let noNext = group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "5", "", "J", "J"])
        equal(failure([hibpa(), hitans(7, groups: [noNext])]), .missingValue(position("HITANS", 8, 5, 27)))
        let cut = group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "5"])
        equal(failure([hibpa(), hitans(7, groups: [cut])]), .missingValue(position("HITANS", 8, 5, 27)))
    }

    @Test func decoupledMissingFieldInASecondGroupIsPositionedInThatGroup() {
        // Second group base component: 4 + 26 = 30; field 22 is component 30 + 21 = 51.
        let broken = group7("921", dk: "Decoupled", name: "TestApp", decoupled: [])
        equal(failure([hibpa(), hitans(7, groups: [smsMethod, broken])]), .missingValue(position("HITANS", 8, 5, 51)))
    }

    @Test func nonNumericFieldNineteenIsInvalidValue() {
        // Group 0: field 19 is component 4 + 18 = 22.
        let bad = group7("942", name: "TestSMS", mediumRequired: "x")
        equal(failure([hibpa(), hitans(7, groups: [bad])]), .invalidValue(position("HITANS", 8, 5, 22), .num))
        let badDecoupled = group7("921", dk: "Decoupled", name: "TestApp", mediumRequired: "x",
                                  decoupled: ["30", "5", "2", "J", "J"])
        equal(failure([hibpa(), hitans(7, groups: [badDecoupled])]), .invalidValue(position("HITANS", 8, 5, 22), .num))
    }

    @Test func nonNumericDecoupledCountsAreInvalidValues() {
        let bad = group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["many", "5", "2", "J", "J"])
        equal(failure([hibpa(), hitans(7, groups: [bad])]), .invalidValue(position("HITANS", 8, 5, 25), .num))
        let badFlag = group7("921", dk: "Decoupled", name: "TestApp", decoupled: ["30", "5", "2", "maybe", "J"])
        equal(failure([hibpa(), hitans(7, groups: [badFlag])]), .invalidValue(position("HITANS", 8, 5, 28), .jn))
    }

    // MARK: unparsed (B3)

    @Test func unknownHitansAndHikomVersionsAreListedNotGuessed() { check {
        let bank = try parse([hibpa(), hitans(7, groups: [smsMethod]), hitans(8, 11, groups: [group7("950", name: "X")]),
                              hikom(version: 5), hikom()])
        equal(bank.unparsed, ["HIKOM 5", "HITANS 8"])
        equal(bank.tanMethods.map(\.securityFunction), [942]) // highest *parsed* version
        equal(bank.httpsAccess?.count, 1) // the known HIKOM v4 is still read
    } }

    @Test func onlyAnUnknownHitansVersionYieldsNoMethods() { check {
        let bank = try parse([hibpa(), hitans(8, groups: [group7("950", name: "X")])])
        equal(bank.unparsed, ["HITANS 8"])
        equal(bank.tanMethods.isEmpty, true)
    } }

    @Test func unknownStatementAndAccountVersionsAreListedAndKnownOnesStillRead() { check {
        let bank = try parse([
            hibpa(),
            header("HIKAZS", 7, 12, ["365", "J", "N"]), header("HIKAZS", 8, 13, ["1", "N", "N"]),
            header("HICAZS", 1, 14, ["365", "J", "N", urnA]), header("HICAZS", 2, 15, ["1", "N", "N", urnA]),
            header("HISPAS", 3, 16, ["J", "J"]), header("HISPAS", 4, 17, ["J", "N"])
        ])
        for entry in ["HIKAZS 8", "HICAZS 2", "HISPAS 4"] { equal(bank.unparsed.contains(entry), true) }
        equal(bank.statementParameters["HKKAZ"]?.storageDays, 365)
        equal(bank.statementParameters["HKCAZ"]?.storageDays, 365)
        equal(bank.nationalAccountAllowed, true)
    } }

    @Test func unknownSegmentIdentifiersAreIgnored() { check {
        let bank = try parse([hibpa(), seg("HIXYZS", 1, 5, [["SNTL-UNKNOWN"]]), seg("HIKIM", 2, 6, [["SNTL-HIKIM"]]),
                              seg("HIUPA", 4, 7, [["SNTL-UPA"]]), seg("HIUPD", 6, 8, [["SNTL-UPD"]])])
        equal(bank.unparsed.isEmpty, true)
        equal(bank.tanMethods.isEmpty, true)
    } }

    // MARK: minimal and partial sets (B2)

    @Test func hibpaOnlyYieldsEmptyOptionalParts() { check {
        let bank = try parse([hibpa(limits: nil)])
        equal(bank.limits.messageKiB, nil)
        equal(bank.limits.minimumTimeout, nil)
        equal(bank.limits.maximumTimeout, nil)
        equal(bank.httpsAccess == nil, true)
        equal(bank.pinTan == nil, true)
        equal(bank.tanMethods.isEmpty, true)
        equal(bank.transactions.isEmpty, true)
        equal(bank.statementParameters.isEmpty, true)
        equal(bank.nationalAccountAllowed, nil)
        equal(bank.camtFormats.isEmpty, true)
        equal(bank.unparsed.isEmpty, true)
        equal(bank.method(921) == nil, true)
    } }

    @Test func limitsAreEachOptional() { check {
        let onlySize = try parse([hibpa(limits: ["2048"])])
        equal(onlySize.limits.messageKiB, 2048)
        equal(onlySize.limits.minimumTimeout, nil)
        equal(onlySize.limits.maximumTimeout, nil)
        let sizeAndMinimum = try parse([hibpa(limits: ["2048", "30"])])
        equal(sizeAndMinimum.limits.minimumTimeout, 30)
        equal(sizeAndMinimum.limits.maximumTimeout, nil)
    } }

    @Test func nonNumericLimitIsAnInvalidValue() {
        guard case .invalidValue(let at, let format)? = failure([hibpa(limits: ["big", "60", "300"])]) else {
            Issue.record("Expected invalidValue"); return
        }
        equal(at, position("HIBPA", 2, 8, 1))
        equal(format, .num)
    }

    @Test func existingHIBPARulesAreUnchanged() {
        equal(failure([hibpa(version: 2)]), .unsupportedSegmentVersion(segmentID: "HIBPA", segmentNumber: 2))
        let noName = seg("HIBPA", 3, 2, [["7"], ["280", "12345678"], [""], ["1"], ["1"], ["300"]])
        equal(failure([noName]), .missingValue(position("HIBPA", 2, 4, 1)))
    }

    // MARK: HIKOM, HIPINS

    @Test func onlyHttpsEntriesOfHikomAreKept() { check {
        let bank = try parse([hibpa(), hikom([
            ["1", "SNTL-DFUE"], ["3", "https://fints.testbank.example/one"],
            ["2", "SNTL-TCP"], ["3", "https://fints.testbank.example/two", "", "UUE", "2"]
        ])])
        equal(bank.httpsAccess?.map(\.address), ["https://fints.testbank.example/one", "https://fints.testbank.example/two"])
        equal(bank.httpsAccess?.map(\.filter), [nil, "UUE"])
        equal(bank.httpsAccess?.map(\.filterVersion), [nil, 2])
    } }

    @Test func hikomWithoutAnHttpsEntryOffersNoHttpsAccess() { check {
        let bank = try parse([hibpa(), hikom([["2", "SNTL-TCP"]])])
        equal(bank.httpsAccess?.isEmpty ?? true, true)
    } }

    @Test func pinTanKeepsOnlyTheSixNamedTransactions() { check {
        let bank = try parse([hibpa(), hipins(pinsPairs + ["HKUEB", "J", "HKIDN", "N"])])
        equal(bank.pinTan?.tanRequired.keys.sorted(), ["HKCAZ", "HKKAZ", "HKSAL", "HKSPA", "HKTAN", "HKWPD"])
    } }

    @Test func pinTanLengthsAreOptionalAndPairsMayBeAbsent() { check {
        let segment = seg("HIPINS", 1, 5, [["1"], ["1"], ["0"], ["", "", ""]])
        let bank = try parse([hibpa(), segment])
        equal(bank.pinTan?.minimumPIN, nil)
        equal(bank.pinTan?.maximumPIN, nil)
        equal(bank.pinTan?.maximumTAN, nil)
        equal(bank.pinTan?.tanRequired.isEmpty, true)
    } }

    @Test func pinTanPairWithoutItsFlagIsMissingValue() {
        // Pairs start at component 6; a lone identifier at component 8 lacks its flag at component 9.
        let segment = hipins(["HKSAL", "N", "HKKAZ"])
        equal(failure([hibpa(), segment]), .missingValue(position("HIPINS", 5, 5, 9)))
    }

    @Test func pinTanFlagMustBeJOrN() {
        guard case .invalidValue(let at, let format)? = failure([hibpa(), hipins(["HKSAL", "X"])]) else {
            Issue.record("Expected invalidValue"); return
        }
        equal(at, position("HIPINS", 5, 5, 7))
        equal(format, .jn)
    }

    // MARK: statements, national form, camt

    @Test func camtFormatsKeepOnlyValuesMatchingThePatternInBpdOrder() { check {
        let matching = ["urn:iso:std:iso:20022:tech:xsd:camt.052.001.02", "urn:iso:std:iso:20022:tech:xsd:camt.053.001.08",
                        "urn:iso:std:iso:20022:tech:xsd:camt.054.001.08"]
        let rejected = ["urn:iso:std:iso:20022:tech:xsd:camt.052.002.08", "urn:iso:std:iso:20022:tech:xsd:camt.152.001.08",
                        "urn:iso:std:iso:20022:tech:xsd:camt.052.001.8", "URN:iso:std:iso:20022:tech:xsd:camt.052.001.08",
                        "urn:iso:std:iso:20022:tech:xsd:camt.052.001.08 ", " urn:iso:std:iso:20022:tech:xsd:camt.052.001.08",
                        "xurn:iso:std:iso:20022:tech:xsd:camt.052.001.08", "urn:iso:std:iso:20022:tech:xsd:camt.052.001.081",
                        outsideURN, "SNTL-NOT-A-URN"]
        let interleaved = [rejected[0], matching[0], rejected[1], matching[1], rejected[2], rejected[3], matching[2]]
            + Array(rejected.dropFirst(4))
        let bank = try parse([hibpa(), header("HICAZS", 1, 5, ["365", "J", "N"] + interleaved)])
        equal(bank.camtFormats, matching)
        for value in rejected { equal(bank.camtFormats.contains(value), false) }
    } }

    @Test func hicazsWithoutFormatsHasNoCamtFormats() { check {
        let bank = try parse([hibpa(), header("HICAZS", 1, 5, ["365", "J", "N"])])
        equal(bank.camtFormats.isEmpty, true)
        equal(bank.statementParameters["HKCAZ"]?.storageDays, 365)
    } }

    @Test func statementParametersTakeTheHighestVersionAndAreOptionalPerKey() { check {
        let onlySix = try parse([hibpa(), header("HIKAZS", 6, 5, ["90", "N", "J"])])
        equal(onlySix.statementParameters["HKKAZ"]?.storageDays, 90)
        equal(onlySix.statementParameters["HKKAZ"]?.entryCountAllowed, false)
        equal(onlySix.statementParameters["HKKAZ"]?.allAccountsAllowed, true)
        equal(onlySix.statementParameters["HKCAZ"] == nil, true)
        let both = try parse([hibpa(), header("HIKAZS", 7, 5, ["365", "J", "N"]), header("HIKAZS", 6, 6, ["90", "N", "J"])])
        equal(both.statementParameters["HKKAZ"]?.storageDays, 365)
        equal(both.transactions["HKKAZ"], [6, 7])
    } }

    @Test func nationalAccountFormIsReadFromTheHighestSepaListVersion() { check {
        let lowYes = try parse([hibpa(), header("HISPAS", 1, 5, ["J", "J"]), header("HISPAS", 3, 6, ["J", "N", "N", "N", "0"])])
        equal(lowYes.nationalAccountAllowed, false)
        let highYes = try parse([hibpa(), header("HISPAS", 2, 5, ["J", "N", "N", "N", "0"])])
        equal(highYes.nationalAccountAllowed, false)
        let middle = try parse([hibpa(), header("HISPAS", 2, 5, ["J", "J", "N", "N", "0"]), header("HISPAS", 1, 6, ["J", "N"])])
        equal(middle.nationalAccountAllowed, true)
    } }

    @Test func nonNumericStorageDaysIsAnInvalidValue() {
        guard case .invalidValue(let at, let format)? = failure([hibpa(), header("HIKAZS", 7, 5, ["many", "J", "N"])]) else {
            Issue.record("Expected invalidValue"); return
        }
        equal(at, position("HIKAZS", 5, 5, 1))
        equal(format, .num)
    }

    // MARK: transactions

    @Test func transactionVersionsAreSortedAndDeduplicated() { check {
        let bank = try parse([hibpa(), header("HISALS", 7, 5, ["N"]), header("HISALS", 5, 6, ["N"]),
                              header("HISALS", 7, 7, ["N"]), header("HISALS", 6, 8, ["N"]),
                              header("HIWPDS", 6, 9, ["J"]), header("HIWPDS", 5, 10, ["J"])])
        equal(bank.transactions["HKSAL"], [5, 6, 7])
        equal(bank.transactions["HKWPD"], [5, 6])
        equal(bank.transactions["HKKAZ"] == nil, true)
        equal(bank.transactions["HKTAN"] == nil, true)
    } }

    // MARK: lookup (contract note: method(_:) searches the methods in `tanMethods`)

    @Test func methodOnlyOfferedByALowerHitansVersionIsNotFound() { check {
        let bank = try parse([hibpa(), hitans(7, 10, groups: [smsMethod]),
                              hitans(6, 9, groups: [group6("910", name: "OnlyOld")])])
        equal(bank.method(910) == nil, true)
        equal(bank.method(942)?.name, "TestSMS")
    } }

    // MARK: redaction

    @Test func everyNewStructKeepsTheRedactedDescriptionPattern() { check {
        let bank = try parse(fullBPD())
        let access = try #require(bank.httpsAccess?.first)
        let pin = try #require(bank.pinTan)
        let method = try #require(bank.method(921))
        let decoupled = try #require(method.decoupled)
        let statements = try #require(bank.statementParameters["HKKAZ"])
        let values: [(Any, String)] = [(bank, "BankParameters"), (bank.limits, "Limits"), (access, "HTTPSAccess"),
                                       (pin, "PinTan"), (method, "TANMethod"), (decoupled, "Decoupled"),
                                       (statements, "StatementParameters")]
        for (value, name) in values {
            let described = String(describing: value), reflected = String(reflecting: value)
            var dumped = ""
            dump(value, to: &dumped)
            for text in [described, reflected] {
                equal(text.contains(name), true)
                equal(text.hasSuffix("(<redacted>)"), true)
            }
            equal(Mirror(reflecting: value).children.isEmpty, true)
            for text in [described, reflected, dumped] {
                for secret in ["SNTL", "fints.testbank.example", "TestApp", "Testbank", "12345678", "MIM"] {
                    equal(text.contains(secret), false)
                }
            }
        }
    } }
}
