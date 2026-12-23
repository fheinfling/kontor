@AGENTS.md

<!-- Keep this file short: only what Claude can't work out from the code.
     Replace the placeholders, delete what doesn't apply. -->

## Verify your work
- Fast checks: `code_quality/scripts/quality_gate.sh fast` (also runs automatically when you finish a turn)
- Full gate: `code_quality/scripts/quality_gate.sh full`
- Single test: `swift test --filter <testFunctionName>` (Swift Testing; for example `swift test --filter upsertAccountsIsIdempotent`)
- Linux build of the core: `.github/workflows/ci.yml` does it in CI; locally, `docker run --rm -v "$PWD":/src -w /src swift:6.1 sh -c 'apt-get update -qq && apt-get install -y -qq libsqlite3-dev pkg-config && swift test'`
- Review loop before PR: `code_quality/scripts/review_loop.sh --intent "<task>"`

## Where the code misleads
- `Package.swift` wraps `KontorApple`, `KontorCLI` and the `kontor` executable in `#if canImport(Darwin)`. On Linux those targets don't exist; that is deliberate, so the core's Linux build is a tripwire against Apple imports. `KontorCLI` is gated only because it depends on `KontorApple`; it imports no Apple framework itself.
- `OSAScriptNotifier` and `LaunchAgentScheduler` are command-line stand-ins for `UserNotifications` and `SMAppService`, which need an app bundle. There is no GUI in this repo (owner decision); don't extend them.
- `Database` is not thread-safe and is not `Sendable`. Only the `Ledger` actor owns one. Don't hand it out.

## Decisions not visible in the code
- Zero package dependencies, ever. `scripts/check-no-dependencies.sh` enforces it. Apple frameworks are allowed only in `Sources/KontorApple` and `Sources/kontor`; `KontorCLI` reaches them through `KontorApple` adapters.
- No payment code, ever. When FinTSKit is added, it implements read segments only. kontor reads accounts; it never moves money.
- Secrets live only in the Keychain, through `SecretStore`. When connectors are added, they receive the store, not the secret, and look up their own key at run time.
- Amounts are `Decimal`, stored as text. Dates are ISO 8601 strings in UTC. Both choices are so SQLite never rounds money or shifts a booking day.
- Field encryption is mandatory at the ledger boundary, including the CLI; the requested security fix has no plaintext opt-out. Core callers inject a `FieldCipher`; Linux implementations must provide authenticated encryption, never the test fake.
- The field master key lives only behind `SecretStore` as `kontor.field-key.v1` (Keychain service `com.franzheinfling.kontor`). The CLI has no entitlements, so this is the file-based login keychain and is not device-bound; `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` only takes effect once a signed binary switches to the data-protection Keychain (a known follow-up; preserve the existing key when it does). Atomic create-if-absent prevents concurrent first-use CLI processes from choosing different keys. Separate HKDF subkeys isolate AES-GCM encryption and HMAC blind indexes. Key loss means data loss; a database backup alone cannot recover it.
- Names/providers/IBANs, all monetary and holding details, transaction counterparties/purposes/categories, raw provider JSON and external IDs are encrypted. External ID blind indexes preserve equality and upsert identity. Table/column associated data prevents swapping columns, but does not prevent replay within the same column or authenticate row relationships.
- Residual plaintext: row IDs/relationships; connection IDs/kinds/status/action messages; account kinds/currencies/flags; all dates; activity types; booked flags; sync runs/counts/errors; and cursors. Blind-index equality, row counts and ciphertext lengths remain visible. Do not put credentials or financial details in connection identifiers or operational messages/errors.
- Until the first release, the schema is a single create script. A schema change edits it and bumps `user_version`; older files are refused, never misread. Real migrations return with the first release.
- The `v1:` prefix is reserved for envelopes; invalid envelopes fail closed. Retain the key for retained encrypted copies.
- Every record has a stable `externalID`; the ledger upserts on it so a re-run never duplicates. Some providers change amounts after booking, so `SyncEngine` re-fetches a 14-day overlap.
- Provider-specific connectors live outside this public repo, in a private package that builds its own `kontor` on `KontorCLI` and registers them through `KontorCommandLine.run(arguments:connectors:)`. Its executable target must not be named `kontor` (SwiftPM target names are unique across the package graph); give the target another name and declare `.executable(name: "kontor", targets: [<that target>])`. This repo contains only open standards (FinTS) and registers no connectors.
- When connectors are added, their errors must be `ConnectorError` cases; any other error is recorded only by type and code, because run errors are stored in plaintext. `needsUserAction` is the one that reaches the user as a notification (a bank's app approval, a broker's CSV export, an expired consent).
- No system changes on the owner's Mac (owner decision, 2026-12-22): no `pf`, setgid binary, group or root daemon. kontor limits itself instead: `HTTPSTransport` refuses any host missing from the local `allowed-hosts` file, before the Keychain is read, and connectors compile in their hosts and refuse redirects. The accepted trade-off is that this cannot contain tampered code.
- The plan and the reasoning behind the connector choices are kept outside this repo. python-fints may be kept under `reference/` as a test oracle, never built into the product.
- The bank PIN is typed fresh for every use and never stored (owner decision, 2026-12-23), so a bank sync cannot run unattended. `FinTSLogin` (FinTSKit) holds the sign-in without any terminal code, because a separate Mac app is meant to reuse it.
- `fints sync` is separate from `sync` because it needs the user; `sync` and the launch agent never contact a bank. `FinTSBanks` (KontorFinTS) holds sign-in and sync, and `HTTPSTransport`/`AllowedHosts` (KontorApple) the connection, so the Mac app runs the same code; `KontorCLI` only asks and prints.
- MT940 has no transaction ID: `FinTSConnector` numbers equal amounts within a booking day. This relies on banks always sending whole days, so never narrow a fetch below a day. Depots are not marked `isPortfolio`, or the ledger would record them as empty.
- Which bank the owner uses must not be recognisable from this repo, its commits or its PRs: no bank name, code, URL, login name or fetched data, also not in tests or examples.
- License: PolyForm Noncommercial 1.0.0 (`LICENSE.md`). When FinTSKit is added, it must not be a port of python-fints: python-fints is LGPL, and an LGPL-derived part could not carry the noncommercial restriction. Write FinTSKit from the FinTS 3.0 specification; python-fints may be run as a test oracle, never copied or translated.
- Flags: none. The CLI is the only surface (no GUI in this repo) and the revert is `git revert`; after a schema change, delete the database and sync again.
