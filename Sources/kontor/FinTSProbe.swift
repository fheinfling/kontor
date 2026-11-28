// Written from the FinTS 3.0 specification (see doc comments); not derived from any other FinTS implementation.
import Foundation
import FinTSKit
import KontorApple
import KontorCore

extension KontorCLI {
    static let fintsProductIDKey = "fints.product-id"
    static let fintsProductVersion = "0.1" // Formals C.3.1.3, p.53.
    static func bankURL(_ text: String) throws(CLIError) -> URL {
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https"
        else { throw .usage("FinTS URL must use https") }
        guard let host = parts.host, !host.isEmpty else { throw .usage("FinTS URL requires a host") }
        guard parts.user == nil, parts.password == nil else { throw .usage("FinTS URL must not contain credentials") }
        guard parts.fragment == nil else { throw .usage("FinTS URL must not contain a fragment") }
        guard parts.port == nil || parts.port == 443 else { throw .usage("the egress allowlist only passes port 443") }
        guard let url = parts.url else { throw .usage("invalid FinTS URL") }
        return url
    }
    static func fintsProbe(_ arguments: [String]) async throws {
        guard arguments.count == 2 else { throw CLIError.usage("expected fints probe BLZ URL") }
        let bankCode = arguments[0]
        do { try AnonymousDialog.validateBankCode(bankCode) }
        catch { throw CLIError.usage(error.description) }
        let url = try bankURL(arguments[1])
        try checkEgress()
        guard let productID = try KeychainSecretStore().getString(fintsProductIDKey) else {
            throw CLIError.failed(
                "no FinTS product ID in the Keychain (service com.franzheinfling.kontor, account fints.product-id); "
                    + "add it with: security add-generic-password -s com.franzheinfling.kontor -a fints.product-id -w"
            )
        }
        let transport = try HTTPSTransport(url: url)
        defer { transport.session.finishTasksAndInvalidate() }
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
            func line(_ label: String, _ value: String) -> String {
                (label + ":").padding(toLength: 15, withPad: " ", startingAt: 0) + value
            }
            let comparison = bank.bankCode == bankCode
                ? " (as requested)" : " (differs from the requested \(bankCode))"
            var lines = [
                "anonymous FinTS dialog with bank code \(bankCode) completed",
                line("bank", bank.bankName),
                line("bank code", bank.bankCode + comparison),
                line("BPD version", String(bank.bpdVersion)),
                line("FinTS", bank.fintsVersions.map(String.init).joined(separator: ", "))
            ]
            let feedback = [DialogStep.initialization, .end].map { step in
                (step == .initialization ? "init " : "end ")
                    + result.feedback.filter { $0.step == step }.map(\.description).joined(separator: ", ")
            }
            lines.append(line("feedback", feedback.joined(separator: "; ")))
            return scrub(lines.joined(separator: "\n"))
        } catch { throw .failed(scrub(String(describing: error))) }
    }
}
