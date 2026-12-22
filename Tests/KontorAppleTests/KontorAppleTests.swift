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

    // A later plain `kontor schedule` must not drop a variable the user added by hand.
    let edited: [String: Any] = ["EnvironmentVariables": ["KONTOR_DB": "/tmp/x.db"]]
    let again = plain.definition(intervalSeconds: 60, logDirectory: logs, previous: edited)
    #expect(again["EnvironmentVariables"] as? [String: String] == ["KONTOR_DB": "/tmp/x.db"])
}
