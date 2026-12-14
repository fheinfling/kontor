import Foundation
import KontorApple
import KontorCore

/// The `kontor` command line. A package that builds its own `kontor` executable calls `run` with its connectors.
public enum KontorCommandLine {
    static let usage = """
        usage: kontor <command> [options]

          accounts [--all]        list accounts with their latest balance
          balances --account ID   balance history for one account
          holdings --account ID   latest holdings for one depot
          sync [connection ...]   run all connectors, or the named ones
          fints probe BLZ URL     anonymous FinTS dialog: fetch the bank's public parameters and print a summary
          runs                    recent sync runs
          schedule [--off]        register (or remove) the launch agent, every 4 hours
            [--require-egress]    and set KONTOR_REQUIRE_EGRESS=1 in its environment (kept on re-schedule)
          egress                  is this process confined by the egress allowlist?
          db-path                 print the database path

        environment:
          KONTOR_DB=<path>          overrides the database path
          KONTOR_REQUIRE_EGRESS=1   refuse to sync unless the egress allowlist applies to this process

        The FinTS product ID is sent to the URL given; a mistyped host receives it.
        fints commands always require the egress allowlist, with the bank host in it.
        """

    /// Runs one invocation and returns its exit status. `arguments` excludes the program name. `sync` calls
    /// `connectors` with the Keychain store, in which each connector looks up its own secrets.
    public static func run(
        arguments: [String], connectors: sending (any SecretStore) -> [any Connector]
    ) async -> Int32 {
        let secrets = KeychainSecretStore()
        return await run(arguments: arguments, connectors: { connectors(secrets) },
                         openLedger: { try Ledger(path: databasePath, cipher: AppleFieldCipher(secrets: secrets)) },
                         secrets: secrets, environment: ProcessInfo.processInfo.environment)
    }

    /// `secrets` and `environment` are passed in (never read globally below this point), so in-process tests can
    /// never reach the real Keychain or depend on the runner's environment.
    static func run(arguments: [String], connectors: () -> [any Connector], openLedger: () throws -> Ledger,
                    secrets: any SecretStore, environment: [String: String]) async -> Int32 {
        guard let command = arguments.first else {
            print(usage)
            return 2
        }
        do {
            return try await execute(
                command, Array(arguments.dropFirst()), connectors: connectors, openLedger: openLedger,
                secrets: secrets, environment: environment
            )
        } catch {
            fputs("kontor: \(error)\n", stderr)
            return 1
        }
    }

    static func execute(_ command: String, _ arguments: [String], connectors: () -> [any Connector],
                        openLedger: () throws -> Ledger, secrets: any SecretStore,
                        environment: [String: String]) async throws -> Int32 {
        switch command {
        case "fints":
            guard arguments.first == "probe" else { print(usage); return 2 }
            try await fintsProbe(Array(arguments.dropFirst()), secrets: secrets, environment: environment)
        case "db-path":
            print(databasePath)
        case "egress":
            switch EgressConfinement.status() {
            case .confined(let group):
                print("confined: effective group '\(group)', the pf allowlist applies")
            case .unconfined(let reason):
                print("unconfined: \(reason)")
                return 1
            }
        case "accounts":
            let ledger = try openLedger()
            let accounts = try await ledger.accounts(includeHidden: arguments.contains("--all"))
            if accounts.isEmpty {
                print("no accounts yet. run `kontor sync` once a connector is configured.")
                return 0
            }
            printTable(
                ["ID", "PROVIDER", "KIND", "NAME", "BALANCE", "CCY", "AS OF"],
                accounts.map {
                    [
                        "\($0.id)", $0.provider, $0.kind.rawValue, $0.name,
                        $0.balance.map { "\($0)" } ?? "-", $0.currency,
                        $0.balanceAt.map { $0.formatted(date: .numeric, time: .shortened) } ?? "-",
                    ]
                }
            )
        case "balances":
            let id = try requiredInt64(arguments, "--account")
            let ledger = try openLedger()
            let history = try await ledger.balanceHistory(accountID: id)
            printTable(["AT", "AMOUNT", "CCY"], history.map { [$0.at.formatted(.iso8601), "\($0.amount)", $0.currency] })
        case "holdings":
            let id = try requiredInt64(arguments, "--account")
            let ledger = try openLedger()
            let holdings = try await ledger.latestHoldings(accountID: id)
            printTable(
                ["ISIN", "NAME", "QTY", "PRICE", "VALUE", "CCY"],
                holdings.map {
                    [$0.isin ?? "-", $0.name, "\($0.quantity)", $0.price.map { "\($0)" } ?? "-",
                     $0.value.map { "\($0)" } ?? "-", $0.currency]
                }
            )
        case "sync":
            var selected = connectors()
            // Connectors sharing a connection ID would share cursors and accounts and silently lose history.
            // The message names no ID, since IDs may name providers.
            guard Set(selected.map(\.connectionID)).count == selected.count else {
                throw CLIError.failed("refusing to sync: two connectors share a connection ID")
            }
            guard !selected.isEmpty else {
                print("no connectors are built yet.")
                return 0
            }
            if !arguments.isEmpty {
                selected = selected.filter { arguments.contains($0.connectionID) }
            }
            if selected.isEmpty {
                print("no connectors configured.")
                return 0
            }
            try checkEgress(environment: environment)
            let ledger = try openLedger()
            let engine = SyncEngine(ledger: ledger, notifier: OSAScriptNotifier())
            for result in await engine.sync(selected) {
                let status = result.ok ? "ok" : "FAILED"
                print("\(result.connectionID): \(status), \(result.accounts) accounts, \(result.rows) rows\(result.message.map { ", \($0)" } ?? "")")
            }
        case "runs":
            let ledger = try openLedger()
            let runs = try await ledger.recentSyncRuns()
            printTable(
                ["STARTED", "CONNECTION", "OK", "ACCOUNTS", "ROWS", "ERROR"],
                runs.map {
                    [$0.started.formatted(.iso8601), $0.connectionID, $0.ok.map { $0 ? "yes" : "no" } ?? "-",
                     "\($0.accounts)", "\($0.rows)", $0.error ?? ""]
                }
            )
        case "schedule":
            try expectFlags(arguments, allowed: scheduleFlags)
            let environment = arguments.contains("--require-egress") ? ["KONTOR_REQUIRE_EGRESS": "1"] : [:]
            let scheduler = LaunchAgentScheduler(
                executable: try LaunchAgentScheduler.resolveCurrentExecutable(), environment: environment
            )
            if arguments.contains("--off") {
                try scheduler.unregister()
                print("launch agent removed")
            } else {
                try scheduler.register(intervalSeconds: 4 * 3600)
                print("launch agent registered: every 4 hours and at login, running \(scheduler.executable.path)")
            }
        case "help", "--help", "-h":
            print(usage)
        default:
            print(usage)
            return 2
        }
        return 0
    }

    /// Warns when the egress allowlist does not cover this process; refuses when `required`
    /// (every fints command) or with KONTOR_REQUIRE_EGRESS=1.
    static func checkEgress(required: Bool = false, status: EgressConfinement.Status = EgressConfinement.status(),
                            environment: [String: String]) throws {
        guard case .unconfined(let reason) = status else { return }
        if required || environment["KONTOR_REQUIRE_EGRESS"] == "1" {
            throw CLIError.usage("refusing to connect: \(reason)")
        }
        fputs("kontor: warning: \(reason)\n", stderr)
    }

    static var databasePath: String {
        if let override = ProcessInfo.processInfo.environment["KONTOR_DB"], !override.isEmpty {
            return override
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/kontor/kontor.db").path
    }

    static func requiredInt64(_ arguments: [String], _ flag: String) throws -> Int64 {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count,
              let value = Int64(arguments[index + 1])
        else { throw CLIError.usage("\(flag) <number> is required") }
        return value
    }

    static let scheduleFlags: Set = ["--off", "--require-egress"]

    /// Rejects anything but the given flags, so a mistyped option can't silently run the default behavior.
    static func expectFlags(_ arguments: [String], allowed: Set<String>) throws {
        if let unknown = arguments.first(where: { !allowed.contains($0) }) {
            throw CLIError.usage("unknown option \(unknown); expected \(allowed.sorted().joined(separator: ", "))")
        }
    }

    static func printTable(_ headers: [String], _ rows: [[String]]) {
        let all = [headers] + rows
        let widths = headers.indices.map { column in all.map { $0[column].count }.max() ?? 0 }
        for row in all {
            print(row.enumerated().map { $0.element.padding(toLength: widths[$0.offset], withPad: " ", startingAt: 0) }
                .joined(separator: "  "))
        }
    }
}

enum CLIError: Error, CustomStringConvertible {
    case usage(String)
    case failed(String)
    var description: String {
        switch self {
        case .usage(let m), .failed(let m): return m
        }
    }
}
