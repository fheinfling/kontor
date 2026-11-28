import Foundation
import Testing

@testable import KontorApple

@Test func schedulerErrorDescriptionsDoNotRecurse() {
    let launchctl = SchedulerError.launchctl(status: 113, command: "bootout")
    #expect("\(launchctl)" == "launchctl bootout failed with status 113")
    let missing = SchedulerError.executableNotFound("/nowhere/kontor")
    #expect("\(missing)".contains("/nowhere/kontor"))
}

@Test func currentExecutableResolvesToAnAbsoluteExistingFile() throws {
    let url = try LaunchAgentScheduler.resolveCurrentExecutable()
    #expect(url.path.hasPrefix("/"))
    #expect(FileManager.default.isExecutableFile(atPath: url.path))
}

@Test func registerRefusesAMissingExecutable() {
    let scheduler = LaunchAgentScheduler(label: "test.kontor.never", executable: URL(fileURLWithPath: "kontor"))
    #expect(throws: SchedulerError.self) {
        try scheduler.register(intervalSeconds: 60)
    }
}

@Test func launchAgentDefinitionKeepsEnvironmentAcrossReschedules() throws {
    let logs = URL(fileURLWithPath: "/tmp/kontor-logs")
    let executable = URL(fileURLWithPath: "/usr/local/bin/kontor")
    let plain = LaunchAgentScheduler(label: "test.kontor.never", executable: executable)
    #expect(plain.definition(intervalSeconds: 60, logDirectory: logs, previous: nil)["EnvironmentVariables"] == nil)

    let strict = LaunchAgentScheduler(
        label: "test.kontor.never", executable: executable, environment: ["KONTOR_REQUIRE_EGRESS": "1"]
    )
    let first = strict.definition(intervalSeconds: 60, logDirectory: logs, previous: nil)
    #expect(first["EnvironmentVariables"] as? [String: String] == ["KONTOR_REQUIRE_EGRESS": "1"])

    // A later plain `kontor schedule` must not drop the variable, nor one the user added by hand.
    var edited = first
    edited["EnvironmentVariables"] = ["KONTOR_REQUIRE_EGRESS": "1", "KONTOR_DB": "/tmp/x.db"]
    let again = plain.definition(intervalSeconds: 60, logDirectory: logs, previous: edited)
    #expect(again["EnvironmentVariables"] as? [String: String] == ["KONTOR_REQUIRE_EGRESS": "1", "KONTOR_DB": "/tmp/x.db"])
}

@Test func egressStatusNamesTheEffectiveGroup() {
    switch EgressConfinement.status() {
    case .confined(let group):
        #expect(group == EgressConfinement.groupName)
    case .unconfined(let reason):
        #expect(reason.contains(EgressConfinement.groupName))
    }
}
