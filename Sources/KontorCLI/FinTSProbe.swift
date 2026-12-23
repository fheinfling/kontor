// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import FinTSKit
import KontorApple
import KontorCore

extension KontorCommandLine {
    static let fintsProductIDKey = "fints.product-id"
    static let fintsProductVersion = "0.1" // Formals C.3.1.3, p.53.
    static func bankURL(_ text: String) throws(CLIError) -> URL {
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https"
        else { throw .usage("FinTS URL must use https") }
        guard let host = parts.host, !host.isEmpty else { throw .usage("FinTS URL requires a host") }
        guard parts.user == nil, parts.password == nil else { throw .usage("FinTS URL must not contain credentials") }
        guard parts.fragment == nil else { throw .usage("FinTS URL must not contain a fragment") }
        guard parts.port == nil || parts.port == 443 else { throw .usage("the FinTS URL must use port 443") }
        guard let url = parts.url else { throw .usage("invalid FinTS URL") }
        return url
    }
    /// The leading BLZ and URL of every fints command.
    static func bankArguments(_ arguments: [String]) throws(CLIError) -> (bankCode: String, url: URL) {
        do { try AnonymousDialog.validateBankCode(arguments[0]) }
        catch { throw .usage(error.description) }
        return (arguments[0], try bankURL(arguments[1]))
    }
    static func fintsProductID(_ secrets: any SecretStore) throws -> String {
        guard let productID = try secrets.getString(fintsProductIDKey) else {
            throw CLIError.failed(
                "no FinTS product ID in the Keychain (service com.franzheinfling.kontor, account fints.product-id); "
                    + "add it with: security add-generic-password -s com.franzheinfling.kontor -a fints.product-id -w"
            )
        }
        return productID
    }
    static func fintsProbe(_ arguments: [String], secrets: any SecretStore,
                           allowedHosts: () -> AllowedHosts) async throws {
        guard arguments.count == 2 else { throw CLIError.usage("expected fints probe BLZ URL") }
        let (bankCode, url) = try bankArguments(arguments)
        // Before the Keychain is read: a host that is not listed stops here.
        let transport = try HTTPSTransport(url: url, allowedHosts: allowedHosts())
        defer { transport.session.finishTasksAndInvalidate() }
        let productID = try fintsProductID(secrets)
        print(try await probe(bankCode: bankCode, url: url, productID: productID, send: transport.post))
    }
    /// Scrub even bank-controlled display fields and injected transport errors before output.
    static func probe(bankCode: String, url: URL, productID: String,
                      send: AnonymousDialog.Send) async throws(CLIError) -> String {
        func scrub(_ text: String) -> String {
            productID.isEmpty ? text : text.replacingOccurrences(of: productID, with: "<product-id>")
        }
        do {
            let result = try await AnonymousDialog.run(
                bankCode: bankCode, product: FinTSProduct(id: productID, version: fintsProductVersion), send: send
            )
            let bank = result.parameters
            let comparison = bank.bankCode == bankCode
                ? " (as requested)" : " (differs from the requested \(bankCode))"
            var lines = ["anonymous FinTS dialog with bank code \(bankCode) completed"]
            lines += line("bank", [bank.bankName]) + line("bank code", [bank.bankCode + comparison])
                + line("BPD version", [String(bank.bpdVersion)]) + line("FinTS", [list(bank.fintsVersions)])
                + parameterLines(bank, url: url)
            let feedback = [DialogStep.initialization, .end].map { step in
                (step == .initialization ? "init " : "end ")
                    + result.feedback.filter { $0.step == step }.map(\.description).joined(separator: ", ")
            }
            lines += line("feedback", [feedback.joined(separator: "; ")])
            return scrub(lines.joined(separator: "\n"))
        } catch { throw .failed(scrub(String(describing: error))) }
    }

    private static func line(_ label: String, _ values: [String]) -> [String] {
        values.enumerated().map { index, value in
            (index == 0 ? label + ":" : "").padding(toLength: 15, withPad: " ", startingAt: 0) + printable(value)
        }
    }
    private static func list(_ values: [Int]) -> String { values.map(String.init).joined(separator: ", ") }
    /// Step-3 design §2.3. Free text is limited to the bank name, method names (strict an) and camt URNs
    /// matching the pattern; the HIKOM address is only compared, never printed.
    static func parameterLines(_ bank: BankParameters, url: URL) -> [String] {
        let limits = bank.limits
        let timeouts = [limits.minimumTimeout, limits.maximumTimeout]
        func number(_ value: Int?) -> String { value.map(String.init) ?? "?" }
        func yes(_ value: Bool) -> String { value ? "yes" : "no" }
        func offered(_ id: String) -> String? {
            guard let versions = bank.transactions[id] else { return nil }
            var text = list(versions)
            if let required = bank.pinTan?.tanRequired[id] { text += "; TAN required: " + yes(required) }
            return text
        }
        // Formals p.126: 0 means the bank sets no message size limit.
        var limitParts = limits.messageKiB.map { [$0 == 0 ? "message size not limited" : "message \($0) KiB"] } ?? []
        if timeouts != [nil, nil] {
            limitParts.append("dialog timeout \(number(timeouts[0]))-\(number(timeouts[1])) s")
        }
        var lines = line("limits", [limitParts.isEmpty ? "not given" : limitParts.joined(separator: "; ")])
        var https = "not in the BPD"
        if let access = bank.httpsAccess, !access.isEmpty {
            https = "differs from the URL used"
            if let same = access.first(where: { $0.address == url.absoluteString }) {
                // Formals p.122: MIM and UUE are the only filter codes; anything else is not printed.
                let filter = same.filter.flatMap { ["MIM", "UUE"].contains($0) ? $0 : nil }
                https = "same URL as used"
                if let filter {
                    https += ", filter \(filter)"
                    if let version = same.filterVersion { https += " \(version)" }
                }
            }
        }
        lines += line("https access", [https])
        if let pin = bank.pinTan {
            lines += line("PIN/TAN", ["PIN \(number(pin.minimumPIN))-\(number(pin.maximumPIN)) characters, "
                                      + "TAN up to \(number(pin.maximumTAN))"])
        }
        if !bank.hitansVersions.isEmpty {
            let approval = bank.hitansVersions.contains(7)
                ? " (7 needed for app approval)" : " (no version 7: app approval unavailable)"
            lines += line("HKTAN", ["versions " + list(bank.hitansVersions) + approval])
            lines += line("TAN methods", bank.tanMethods.map { method -> String in
                let kind = method.dkMethod == .absent ? "" : method.dkMethod.rawValue + " "
                return "\(method.securityFunction) \(kind)\"\(method.name)\""
            })
            let decoupled = bank.tanMethods.compactMap { method -> String? in
                if method.dkMethod == .decoupledPush { return "\(method.securityFunction) is DecoupledPush only (not supported)" }
                guard let polling = method.decoupled else { return nil }
                var text = "\(method.securityFunction): up to \(polling.maximumStatusRequests) status requests, "
                    + "first after \(polling.firstWait) s, then every \(polling.nextWait) s"
                text += "; automatic polling: " + yes(polling.automatedPolling == true)
                if let medium = method.mediumRequired {
                    if medium == 2 {
                        text += "; medium name: required (2)"
                        if let active = method.activeMedia { text += ", \(active) active media" }
                    } else {
                        text += "; medium name: not required"
                    }
                }
                return text
            }
            lines += line("decoupled", decoupled.isEmpty ? ["none"] : decoupled)
        }
        lines += line("balances", offered("HKSAL").map { ["HKSAL " + $0] } ?? [])
        var statements: [String] = []
        if let versions = offered("HKKAZ") {
            let parameters = bank.statementParameters["HKKAZ"]
            var text = "HKKAZ (MT940) " + versions
            if let days = parameters?.storageDays { text += "; \(days) days" }
            if let parameters {
                text += "; all accounts: \(yes(parameters.allAccountsAllowed)); entry count: \(yes(parameters.entryCountAllowed))"
            }
            statements.append(text)
        }
        if let versions = offered("HKCAZ") {
            var text = "HKCAZ (camt) " + versions
            if let days = bank.statementParameters["HKCAZ"]?.storageDays { text += "; \(days) days" }
            if !bank.camtFormats.isEmpty { text += "; " + bank.camtFormats.joined(separator: ", ") }
            if bank.camtOtherFormats > 0 { text += "; other formats: \(bank.camtOtherFormats)" }
            statements.append(text)
        }
        lines += line("statements", statements)
        if let versions = offered("HKSPA") {
            var text = "HKSPA " + versions
            if let allowed = bank.nationalAccountAllowed {
                text += "; national account form: " + (allowed ? "allowed" : "not allowed")
            }
            lines += line("SEPA accounts", [text])
        }
        lines += line("depot", offered("HKWPD").map { ["HKWPD " + $0] } ?? [])
        lines += line("not parsed", bank.unparsed.isEmpty ? [] : [bank.unparsed.joined(separator: ", ")])
        return lines
    }
}
