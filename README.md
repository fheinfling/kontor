# kontor

> [!CAUTION]
> **WORK IN PROGRESS – DO NOT USE.**
> This project is unfinished and not functional. No bank connectors are built yet, nothing here
> has been audited, and the design may change without notice. **Never enter real bank credentials,
> PINs or API keys into this software, and do not rely on it for any financial data.**
> It is published for transparency only.

A local store for every account, balance, holding and transaction, refreshed by its own connectors, using only routes each provider allows. Native Swift, Apple only for now, with a Foundation-only core so an iOS viewer or a Linux sync engine can come later.

Licensed for noncommercial use only: see [LICENSE.md](LICENSE.md).

## Rules
- **Zero package dependencies.** `Package.swift` declares none; CI fails otherwise.
- **`KontorCore` and future connectors import Foundation only.** CI builds the core on Linux.
- **Apple frameworks only in `KontorApple` and the shells.**
- **No payment code, anywhere.**
- **Secrets only in the Keychain**, through `SecretStore`.
- **Only listed hosts are contacted**, checked in kontor itself. See [Allowed hosts](#allowed-hosts).

## Layout
| Target | Imports | Contents |
|---|---|---|
| `KontorCore` | Foundation | models, ledger over the system SQLite, `Connector` and adapter protocols, sync engine, CSV |
| `FinTSKit` | Foundation | FinTS message parsing, anonymous dialog and public bank parameters; no networking |
| `KontorFinTS` | Foundation | signing in at a bank and syncing its accounts into the ledger, without any user interface |
| `KontorApple` | Security, CryptoKit, … | Keychain, field cipher, notifier, launch agent, the HTTPS connection and its allowed hosts |
| `KontorCLI` | all of the above | the command-line tool as a library: `KontorCommandLine.run(arguments:connectors:)` |
| `kontor` | `KontorCLI` | the executable; registers no connectors |

Provider-specific connectors are not part of this repository. A separate private package builds its own
`kontor` on the `KontorCLI` library and passes its connectors to `KontorCommandLine.run`; this repository
contains only open standards (FinTS).

## Use
```sh
swift build
swift test
.build/debug/kontor accounts
.build/debug/kontor sync
KONTOR_DB=/tmp/test.db .build/debug/kontor accounts
```
No connectors are built yet, so `sync` exits 0 without contacting anything.

CSV parser fuzzing runs with libFuzzer on Linux; see [Fuzz/README.md](Fuzz/README.md)
for the local Docker command and crash replay instructions.

The anonymous probe is `kontor fints probe 12345678 https://fints.testbank.example/` (synthetic example).
It sends the Keychain product ID to the URL given, whose host must be in the allowed-hosts list.
Complete the [first-contact checks](docs/fints-probe.md) before contacting a bank. The probe uses no customer login and stores no bank data.

## First sign-in at a bank
`kontor fints login 12345678 https://fints.testbank.example/` (synthetic example) asks for the login name and the PIN,
waits for the approval in the banking app if the bank wants one, and ends the dialog. It reads no accounts.

The PIN is typed at the terminal each time, is not shown, and is never stored; it cannot be passed as an argument or
piped in. The Keychain keeps the login name, the bank's URL, the TAN method and the system ID the bank issued (service
`com.franzheinfling.kontor`, account `fints.logins.v1`). **A rejected PIN is not sent again**, but every run counts as a
new attempt at the bank, which may lock the access after a few.

## Balances and transactions
`kontor fints sync` asks for the PIN, then stores the booked balance and the booked transactions of every account the
bank allows it to read, encrypted, in the local ledger. The first run fetches everything the bank keeps; later runs
only what is new, with 14 days of overlap. The bank may ask for more than one approval. A failed run is not retried.
Show the result with `kontor accounts` and `kontor transactions --account ID`.

Pending transactions and securities are not read.

## Allowed hosts
`kontor fints` contacts only hosts listed in `~/Library/Application Support/kontor/allowed-hosts`, one hostname
per line, exact match, `#` for comments. Without the file it contacts nothing. A connector in another package must
restrict itself in the same way: hosts fixed in its code, no redirects.

This stops a mistyped or wrong address from receiving a product ID or PIN. It is a check in kontor's own code, so
it cannot contain a kontor that has itself been tampered with, and nothing in the operating system backs it up.

## Install
No administrator rights are needed:

```sh
swift build -c release
mkdir -p ~/.local/bin && install -m 755 .build/release/kontor ~/.local/bin/kontor
~/.local/bin/kontor schedule
```
`kontor schedule` registers a launch agent that runs this binary every 4 hours and at login. Re-scheduling keeps any `EnvironmentVariables` already in the launch agent's plist.

Data lives in `~/Library/Application Support/kontor/kontor.db` (mode 0600). Account names,
providers and masked IBANs; balances; holding names, ISINs, quantities, prices and values;
transaction amounts, counterparties, purposes, categories and raw provider JSON; and activity
ISINs, quantities, prices, fees, taxes, amounts and raw provider JSON are encrypted per field
with AES-256-GCM. Account, transaction and activity external IDs have sealed originals and
keyed blind indexes for idempotent lookups. Stored fields use `v1:` plus base64 and authenticate
the table and column name. Money remains Decimal text inside the encrypted envelope.

The 32-byte master key is created once through `SecretStore` in the login Keychain, under
service `com.franzheinfling.kontor`, key `kontor.field-key.v1`. Encryption and blind indexes use
separate HKDF-derived subkeys. The key is not stored in the database or its backups. The
command-line build cannot use the data-protection Keychain (it needs a signed app with
entitlements; an ad-hoc-signed binary gets `errSecMissingEntitlement`), so the item lives in
the file-based login keychain: its access list names the kontor binary, but it is **not**
device-bound. A copy of the login keychain file plus its password exposes the key. The
`ThisDeviceOnly` accessibility class takes effect once a signed binary moves the item to the
data-protection Keychain, a known follow-up that must preserve the existing key. Losing the
Keychain item makes encrypted data unreadable. Processes that can obtain this key can decrypt
the data.

Residual plaintext metadata includes row IDs and relationships, connection IDs/kinds/status
and action messages, account kinds/currencies/flags, all dates (ISO 8601 UTC), activity types,
booked flags, sync runs (including counts and errors), and sync cursors. Blind indexes reveal
equality within a table; row counts, relationships and ciphertext lengths are also visible.
Connection identifiers, action messages and sync errors must not contain credentials or
financial details.

A database with the previous schema version is upgraded when it is opened; kontor first writes a copy beside it (`kontor.db.v5-backup`), which it never deletes. Its fields stay encrypted. Older versions must be deleted and synced again.
