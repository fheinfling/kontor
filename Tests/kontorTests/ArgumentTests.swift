import Testing

@testable import KontorCLI

@Test func scheduleRejectsUnknownFlags() throws {
    let allowed = KontorCommandLine.scheduleFlags
    try KontorCommandLine.expectFlags(["--off"], allowed: allowed)
    try KontorCommandLine.expectFlags([], allowed: allowed)
    #expect(throws: CLIError.self) { try KontorCommandLine.expectFlags(["--require-egress"], allowed: allowed) }
    #expect(throws: CLIError.self) { try KontorCommandLine.expectFlags(["--of"], allowed: allowed) }
}
