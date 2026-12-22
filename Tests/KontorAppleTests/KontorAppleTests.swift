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

@Test func egressStatusNamesTheEffectiveGroup() {
    switch EgressConfinement.status() {
    case .confined(let group):
        #expect(group == EgressConfinement.groupName)
    case .unconfined(let reason):
        #expect(reason.contains(EgressConfinement.groupName))
    }
}

@Test func theKontorGroupAloneIsNotConfinement() {
    guard case .unconfined(let reason) = EgressConfinement.status(group: "kontor", forbiddenConnectionIsBlocked: { false })
    else { Issue.record("an unfiltered process counted as confined"); return }
    #expect(reason.contains("not blocked"))
    #expect(EgressConfinement.status(group: "kontor", forbiddenConnectionIsBlocked: { true }) == .confined(group: "kontor"))
}

@Test func anotherGroupIsUnconfinedWithoutTestingTheFilter() {
    let status = EgressConfinement.status(group: "staff", forbiddenConnectionIsBlocked: {
        Issue.record("the filter test ran for a process pf does not match")
        return true
    })
    guard case .unconfined(let reason) = status else { Issue.record("staff counted as confined"); return }
    #expect(reason.contains("'staff'"))
}

/// The test runner is not in the kontor group, so pf lets its connection through and the live test must say so.
@Test func liveFilterTestReportsAnUnfilteredProcess() {
    #expect(!EgressConfinement.forbiddenConnectionIsBlocked())
}
