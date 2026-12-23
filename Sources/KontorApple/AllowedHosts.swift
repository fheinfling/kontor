import Foundation

/// The bank hosts kontor may contact: a local text file, one hostname per line, `#` for comments. It keeps a
/// mistyped or wrong URL from receiving a product ID or a PIN. It is a check in kontor's own code, so it cannot
/// contain a tampered kontor.
public struct AllowedHosts: Sendable {
    let hosts: Set<String>

    public static var path: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/kontor/allowed-hosts").path
    }

    /// A missing or unreadable file allows nothing.
    public static func load(path: String = path) -> AllowedHosts {
        AllowedHosts(text: (try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
    }

    init(text: String) {
        hosts = Set(text.split(whereSeparator: \.isNewline).map {
            $0.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces).lowercased()
        }.filter { !$0.isEmpty })
    }

    /// Exact match only: listing a domain does not allow its subdomains.
    func contains(_ url: URL) -> Bool {
        url.host.map { hosts.contains($0.lowercased()) } ?? false
    }
}
