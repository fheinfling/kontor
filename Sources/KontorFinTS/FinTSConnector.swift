import Foundation
import FinTSKit
import KontorCore

public extension ConnectionKind {
    static let fints = ConnectionKind(rawValue: "fints")
}

/// Reads accounts, booked balances and booked transactions through one open dialog. The caller signs in first, as
/// that needs the user, and ends the dialog afterwards. No securities: depots are listed without holdings.
public struct FinTSConnector: Connector {
    public let connectionID: String
    public let kind = ConnectionKind.fints
    private let dialog: PersonalDialog
    private let now: Date

    public init(connectionID: String, dialog: PersonalDialog, now: Date = Date()) {
        self.connectionID = connectionID; self.dialog = dialog; self.now = now
    }

    public func accounts() async throws -> [AccountRecord] {
        let accounts = try await reading { try await dialog.accounts() }
        guard !accounts.isEmpty else { throw ConnectorError.unavailable("the bank listed no accounts") }
        return accounts.map { account in
            AccountRecord(
                externalID: Self.externalID(account), provider: Self.clean(dialog.bankName) ?? "",
                kind: Self.kind(account.type),
                name: "\(Self.clean(account.productName) ?? "Account") …\(account.number.suffix(4))",
                ibanMasked: account.iban.map { "\($0.prefix(4))…\($0.suffix(4))" },
                // Not every bank states the currency; German accounts are in euros unless they say otherwise.
                currency: account.currency ?? "EUR"
            )
        }
    }

    public func balances() async throws -> [BalanceRecord] {
        try await reading {
            var records: [BalanceRecord] = []
            for account in try await dialog.accounts() where account.allows(.balance) {
                let balance = try await dialog.balance(of: account)
                records.append(BalanceRecord(accountExternalID: Self.externalID(account), at: now,
                                             amount: balance.amount, currency: balance.currency))
            }
            return records
        }
    }

    public func transactions(since: Date?) async throws -> [TransactionRecord] {
        let start = try since.flatMap(startDate)
        return try await reading {
            var records: [TransactionRecord] = []
            for account in try await dialog.accounts() where account.allows(.statements) {
                records += Self.records(try await dialog.statements(of: account, since: start),
                                        account: Self.externalID(account))
            }
            return records
        }
    }

    /// nil, meaning everything the bank keeps, once `since` is older than that.
    private func startDate(_ since: Date) throws -> FinTSDate? {
        if let days = dialog.statementDays, now.timeIntervalSince(since) >= Double(days) * 86_400 { return nil }
        let parts = Self.utc.dateComponents([.year, .month, .day], from: since)
        return try FinTSDate(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    /// MT940 has no transaction ID. The ID is the booking day, the amount and a running number among equal ones.
    /// The bank always sends whole days (Messages p.40), so a repeated fetch numbers the same set again; text the
    /// bank changes later updates the row instead of duplicating it.
    static func records(_ statements: [MT940.Statement], account: String) -> [TransactionRecord] {
        var seen: [String: Int] = [:]
        return statements.flatMap { statement in
            statement.entries.map { entry in
                let key = "\(day(entry.bookingDate))|\(entry.amount)|\(statement.currency)"
                seen[key, default: 0] += 1
                return TransactionRecord(
                    accountExternalID: account, externalID: "\(key)|\(seen[key, default: 1])",
                    bookedAt: midnight(entry.bookingDate), valueAt: midnight(entry.valueDate),
                    amount: entry.amount, currency: statement.currency,
                    counterparty: clean(entry.counterpartyName), purpose: clean(entry.purpose) ?? clean(entry.bookingText),
                    raw: raw(entry)
                )
            }
        }
    }

    /// What the ledger has no column for; the bank forgets it after its storage period.
    private static func raw(_ entry: MT940.Entry) -> String? {
        let fields = [
            "transactionCode": entry.transactionCode, "customerReference": entry.customerReference,
            "bankReference": entry.bankReference, "gvc": entry.gvc, "bookingText": entry.bookingText,
            "counterpartyIBAN": entry.counterpartyIBAN, "counterpartyBIC": entry.counterpartyBIC,
            "endToEndReference": entry.endToEndReference, "mandateReference": entry.mandateReference,
            "creditorID": entry.creditorID,
        ].compactMapValues { $0 }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(fields)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func externalID(_ account: FinTSAccount) -> String {
        [account.country, account.bankCode, account.number, account.subaccount ?? ""].joined(separator: "/")
    }

    private static func kind(_ type: Int?) -> AccountKind {
        switch type {
        case .some(1...9): .current
        case .some(10...29): .savings
        case .some(30...39), .some(60...69): .depot
        case .some(50...59): .creditCard
        default: .other
        }
    }

    /// Bank text is verbatim and may hold control characters; nil when nothing is left.
    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let spaced = String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0.properties.generalCategory == .control ? " " : $0
        })).trimmingCharacters(in: .whitespaces)
        return spaced.isEmpty ? nil : spaced
    }

    /// Booking days are stored as midnight UTC, whatever the time zone of the Mac.
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    private static func midnight(_ date: FinTSDate) -> Date {
        utc.date(from: DateComponents(year: date.year, month: date.month, day: date.day)) ?? .distantPast
    }
    private static func day(_ date: FinTSDate) -> String { midnight(date).formatted(.iso8601.year().month().day()) }

    /// `FinTSDialogError` texts hold codes and positions, never content, so they may be stored with the run.
    private func reading<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as FinTSDialogError {
            throw ConnectorError.unavailable(error.description)
        }
    }
}
