import Testing

@testable import kontor

@Test func scheduleRejectsUnknownFlags() throws {
    let allowed = KontorCLI.scheduleFlags
    try KontorCLI.expectFlags(["--off", "--require-egress"], allowed: allowed)
    try KontorCLI.expectFlags([], allowed: allowed)
    #expect(throws: CLIError.self) { try KontorCLI.expectFlags(["--require-egres"], allowed: allowed) }
    #expect(throws: CLIError.self) { try KontorCLI.expectFlags(["--of"], allowed: allowed) }
}
