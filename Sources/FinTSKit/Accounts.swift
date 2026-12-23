// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation

/// One account the bank lists for the signed-in user: HIUPD #6 (Formals E.3, pp.88–89).
public struct FinTSAccount: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum Order: String, Sendable { case balance = "HKSAL", statements = "HKKAZ" }
    /// Kontoverbindung `ktv` (Messages B.3.1, p.32), echoed in orders exactly as received.
    public let number: String, subaccount: String?, country: String, bankCode: String
    public let iban: String?
    /// Kontoart: 1–9 current, 10–19 savings, 20–29 term deposit, 30–39 depot, 40–49 loan, 50–59 credit card,
    /// 60–69 fund depot, 70–99 other (Formals F, p.114).
    public let type: Int?
    public let currency: String?, productName: String?
    let orders: Set<String>

    /// Only what the bank lists for the account. An unlisted order is not tried, even where the bank leaves its
    /// availability open (UPD-Verwendung 1, Formals p.136): a refusal would end the dialog.
    public func allows(_ order: Order) -> Bool { orders.contains(order.rawValue) }
    public var description: String { "FinTSAccount(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    /// nil for the entry that lists orders without an account (Formals E.3, p.88).
    init?(_ segment: Segment) throws(FinTSError) {
        guard segment.version == 6
        else { throw .unsupportedSegmentVersion(segmentID: segment.id, segmentNumber: segment.number) }
        func id(_ component: Int) throws(FinTSError) -> String? {
            guard let value = try segment.an(2, component) else { return nil }
            guard isPlainAN(value, maximum: 30) else { throw .invalidValue(segment.position(2, component), .an) }
            return value
        }
        guard let number = try id(1) else { return nil }
        guard let country = try id(3) else { throw .missingValue(segment.position(2, 3)) }
        guard let bankCode = try id(4) else { throw .missingValue(segment.position(2, 4)) }
        self.number = number; self.country = country; self.bankCode = bankCode
        subaccount = try id(2)
        iban = try segment.an(3)
        type = try segment.num(5)
        currency = try segment.cur(6)
        productName = try segment.txt(9)
        var orders: Set<String> = []
        for element in stride(from: 11, through: segment.elements.count + 1, by: 1) {
            // The JSON extension (DE12) follows the repeated DE11 and is not an order ID, so it matches nothing.
            if let order = try segment.txt(element).flatMap(Order.init(rawValue:)) { orders.insert(order.rawValue) }
        }
        self.orders = orders
    }

    var reference: [Field] { [number, subaccount ?? "", country, bankCode].map(Field.text) }
}

public struct FinTSBalance: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// The booked balance; negative when overdrawn.
    public let amount: Decimal
    public let currency: String
    public var description: String { "FinTSBalance(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The read orders, in segment version 6: it takes the national account reference the UPD carry, so no IBAN/BIC
/// lookup (HKSPA) is needed.
extension PersonalDialog {
    /// A reply that never stops continuing is refused after this many parts. Local policy.
    static let maximumParts = 100

    public nonisolated var bankName: String { parameters.bankName }
    /// How many days of statements the bank keeps (HIKAZS, Messages p.41); nil if it does not say.
    public nonisolated var statementDays: Int? { parameters.statementParameters["HKKAZ"]?.storageDays }

    public func accounts() throws(FinTSDialogError) -> [FinTSAccount] {
        var accounts: [FinTSAccount] = []
        do throws(FinTSError) {
            for segment in initializationSegments where segment.id == "HIUPD" {
                if let account = try FinTSAccount(segment) { accounts.append(account) }
            }
        } catch { throw .invalidResponse(.initialization, error) }
        return accounts
    }

    /// HKSAL/HISAL #6 (Messages C.2.1.2.1, pp.45–47): the booked balance, DE5 `sdo` (B.4, p.35).
    public func balance(of account: FinTSAccount) async throws(FinTSDialogError) -> FinTSBalance {
        let reply = try await read(.balance, [account.reference, [.jn(false)]])
        let replies = reply.segments.filter { $0.id == "HISAL" }
        guard replies.count == 1, reply.continuation == nil else { throw .unexpectedResponse(.order, .missingOrderData) }
        let hisal = replies[0]
        do throws(FinTSError) {
            guard hisal.version == 6
            else { throw .unsupportedSegmentVersion(segmentID: hisal.id, segmentNumber: hisal.number) }
            guard try hisal.an(2) == account.number else { throw .invalidValue(hisal.position(2), .an) }
            let sign = try hisal.an(5, 1)
            guard sign == "C" || sign == "D" else { throw .invalidValue(hisal.position(5, 1), .an) }
            guard let amount = try hisal.wrt(5, 2) else { throw .missingValue(hisal.position(5, 2)) }
            guard let currency = try hisal.cur(5, 3) else { throw .missingValue(hisal.position(5, 3)) }
            return FinTSBalance(amount: sign == "C" ? amount : -amount, currency: currency)
        } catch { throw .invalidResponse(.order, error) }
    }

    /// Booked entries from `since` (inclusive, always whole days) or everything the bank keeps: HKKAZ/HIKAZ #6
    /// (Messages C.2.1.1.1.1, pp.38–41; Formals B.6.3, pp.28–29). Pending entries (MT942) are not read.
    public func statements(of account: FinTSAccount, since: FinTSDate?) async throws(FinTSDialogError) -> [MT940.Statement] {
        var booked = Data(), continuation: String?
        for _ in 1...Self.maximumParts {
            var elements: [[Field]] = [account.reference, [.jn(false)]]
            if since != nil || continuation != nil { elements.append([since.map(Field.date) ?? .text("")]) }
            if let continuation { elements += [[.text("")], [.text("")], [.text(continuation)]] }
            let reply = try await read(.statements, elements)
            let parts = reply.segments.filter { $0.id == "HIKAZ" }
            // 3010: no entries. Anything else without data must not pass for an empty account.
            guard !parts.isEmpty || reply.codes.contains(where: { $0.code == "3010" })
            else { throw .unexpectedResponse(.order, .missingOrderData) }
            do throws(FinTSError) {
                for part in parts {
                    guard part.version == 6
                    else { throw .unsupportedSegmentVersion(segmentID: part.id, segmentNumber: part.number) }
                    guard let data = try part.bin(2) else { throw .missingValue(part.position(2)) }
                    // A part may end anywhere, even inside a line. Only a finished statement whose last line
                    // break is missing needs one, or the next statement would continue its terminator line.
                    if booked.suffix(2) == Data("\n-".utf8) { booked.append(contentsOf: "\r\n".utf8) }
                    booked.append(data)
                }
            } catch { throw .invalidResponse(.order, error) }
            guard let next = reply.continuation else {
                do { return try MT940.parse(booked) } catch { throw .invalidStatements(error) }
            }
            guard next != continuation else { throw .unexpectedResponse(.order, .invalidContinuation) }
            continuation = next
        }
        throw .unexpectedResponse(.order, .invalidContinuation)
    }

    private func read(_ kind: FinTSAccount.Order, _ elements: [[Field]]) async throws(FinTSDialogError) -> OrderReply {
        guard parameters.transactions[kind.rawValue]?.contains(6) == true else { throw .orderNotOffered(kind) }
        return try await order(Segment(id: kind.rawValue, number: 0, version: 6, elements: elements))
    }
}
