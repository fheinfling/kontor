#!/usr/bin/env bash
# Linux only: the swift.org toolchain includes libFuzzer; Apple's does not.
set -euo pipefail
cd "$(dirname "$0")/.."

seconds="${1:-60}"
target="${2:-CSVFuzz}"
if (( $# > 2 )) || [[ ! "$seconds" =~ ^[1-9][0-9]{0,4}$ ]] || (( seconds > 86400 )) \
  || [[ "$target" != CSVFuzz && "$target" != FinTSFuzz ]]; then
  echo "usage: $0 [seconds: 1..86400] [CSVFuzz|FinTSFuzz] (defaults: 60 CSVFuzz)" >&2
  exit 2
fi
if [[ "$(uname -s)" != Linux ]]; then
  echo "Fuzzing needs the swift.org Linux toolchain; see Fuzz/README.md for Docker." >&2
  exit 2
fi

# Separate from the root .build (which may contain macOS or unsanitized objects).
build_args=(--package-path Fuzz --scratch-path Fuzz/.build -c debug --product "$target"
  -Xswiftc -sanitize=fuzzer,address -Xswiftc -parse-as-library)
swift build "${build_args[@]}"
bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
corpus="Fuzz/.build/corpus/$target"
artifacts="Fuzz/.build/artifacts/$target"
mkdir -p "$corpus" "$artifacts"
cp "Fuzz/Corpus/$target/"* "$corpus/"

# Keep mutations and reproducers out of the checked-in seeds. exec preserves failures.
exec "$bin_dir/$target" "$corpus" \
  -max_total_time="$seconds" -max_len=4096 -timeout=10 -rss_limit_mb=2048 \
  -artifact_prefix="$artifacts/" -print_final_stats=1
