# CSV and FinTS fuzzing (Linux)

`CSVFuzz` uses the swift.org toolchain's libFuzzer and AddressSanitizer to exercise
KontorCore's delimiter detection, parsing, and table conversion. It accepts arbitrary
bytes: valid UTF-8 is decoded strictly; invalid UTF-8 is decoded with replacement
characters. Each input is tried with comma, semicolon, and tab delimiters. Assertions
check nonempty record arrays, BOM handling, empty-row removal, header keys, padding,
and duplicate-header last-column behavior. Malformed CSV is intentionally accepted.

`FinTSFuzz` exercises FinTSKit's lexical parser and serializer with arbitrary bytes
and nonzero-index Data slices. Parsed sendable text must survive serialization and
reparsing, reach a byte-exact serialization fixpoint, and never grow the input.
Received text outside the sendable set must fail serialization with exactly the
corresponding `unrepresentable` error; binary payloads do not trigger this exception. Rejected inputs
must report ASCII errors with bounded offsets. Message properties cover envelope
unwrapping, serialization fixpoints, and four-digit feedback codes. Before checking
properties, inputs starting with `HNHBK:1:3+` have their size field patched to the
actual byte count. Received boundary spaces must cause the precise send-side error.

The separate Swift package references only the local root package, whose package
dependency list remains empty. Normal root `swift build` / `swift test` are unchanged.
Its manifest uses tools version 5.4 to avoid SwiftPM's newer executable-entry-point
renaming, allowing libFuzzer to provide `main`; the compiler is still Swift 6.1.
Each harness and its library are built with coverage instrumentation and ASan.
Apple's toolchain does not supply libFuzzer; on macOS use Docker:

```sh
docker run --rm -v "$PWD":/src -w /src swift:6.1 bash -c \
  'apt-get update -qq && apt-get install -y -qq libsqlite3-dev pkg-config >/dev/null && ./scripts/fuzz.sh 60'

# Use the same container setup with ./scripts/fuzz.sh 60 FinTSFuzz for FinTS.
```

On Linux with Swift 6.1 and SQLite development headers installed, run
`./scripts/fuzz.sh [seconds] [CSVFuzz|FinTSFuzz]` (defaults: 60, CSVFuzz; seconds range
1–86400). The fuzzing budget excludes
compilation; libFuzzer checks it between inputs, with a 10-second per-input timeout.
Inputs are limited to 4096 bytes to keep CI fast. CI runs each harness for 60 seconds
on pushes and pull requests. Seeds live in `Fuzz/Corpus/<target>/` and are synthetic.
CSV seeds include empty input, a BOM/semicolon export, multiline quoted text, and
uneven/duplicate columns. FinTS seeds include T-S7 escapes, T-S15 binary syntax,
Latin-1, empty components, empty binary, an invalid escape, and T-M1–T-M5/T-ENV-OK
messages. T-ENV-OK has a structural HNVSK placeholder (Security HBCI p.45), never a
send template; step 3 validates its content. Unit tests cover the
FinTS byte, segment, and field limits beyond the fuzz input cap.

Build output, the growing working corpus, and failure artifacts live in ignored
`Fuzz/.build/`, with corpus and artifact subdirectories per target. Failures exit
nonzero; libFuzzer prints the reproducer path. Replay
one in the same Linux environment using the built binary:

```sh
"$(swift build --package-path Fuzz --scratch-path Fuzz/.build --show-bin-path)/CSVFuzz" \
  Fuzz/.build/artifacts/CSVFuzz/crash-<hash>
```

For FinTS, replace both occurrences of `CSVFuzz` above with `FinTSFuzz`.
To remove only FinTS fuzzing, remove its executable target, source, corpus directory,
CI step, and target choice in `scripts/fuzz.sh`; keep the CSV harness and seeds.

No application behavior or storage changes. To remove fuzzing, undo every piece
together: `Fuzz/`, `scripts/fuzz.sh`, the `fuzz` job in `.github/workflows/ci.yml`,
the link in `README.md`, the `Fuzz/Corpus/** binary` line in `.gitattributes`, and the
`Fuzz/Package.swift` check in `scripts/check-no-dependencies.sh` (it fails without
`Fuzz/`, which would block the full quality gate).
