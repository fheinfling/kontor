import Foundation
import Testing

@testable import KontorApple
@testable import KontorCLI

@Suite struct AllowedHostsTests {
    private func allows(_ text: String, _ url: String) throws -> Bool {
        AllowedHosts(text: text).contains(try #require(URL(string: url)))
    }

    @Test func listedHostsMatchExactlyAndIgnoreCaseAndComments() throws {
        let list = "# my bank\r\n  FinTS.testbank.example  # comment\n\nother.example"
        #expect(try allows(list, "https://fints.TESTBANK.example/fints"))
        #expect(try allows(list, "https://other.example:443/"))
        for url in ["https://testbank.example/", "https://x.fints.testbank.example/", "https://fints.testbank.example.evil.example/",
                    "https://my/", "https://evil.example/fints.testbank.example"] {
            #expect(try !allows(list, url), "\(url)")
        }
    }

    @Test func anEmptyOrMissingListAllowsNothing() throws {
        #expect(try !allows("", "https://fints.testbank.example/"))
        let missing = AllowedHosts.load(path: "/dev/null/allowed-hosts")
        #expect(missing.hosts.isEmpty)
    }

    @Test func theListIsReadFromTheFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("allowed-hosts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try "fints.testbank.example\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(AllowedHosts.load(path: file.path).hosts == ["fints.testbank.example"])
    }

    @Test func theTransportRefusesAnUnlistedHost() throws {
        let url = try #require(URL(string: "https://fints.testbank.example/"))
        #expect(throws: HTTPSError.hostNotAllowed) { try HTTPSTransport(url: url, allowedHosts: AllowedHosts(text: "other.example")) }
    }
}

/// The list the transport tests share. No test reads the developer's own list.
let listed = AllowedHosts(text: "fints.testbank.example")
