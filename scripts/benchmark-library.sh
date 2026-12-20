#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --target MyPinsCore
bin="$(swift build -c release --show-bin-path)"
output="$(mktemp -d)"
trap 'rm -f "$output/bench"; rmdir "$output"' EXIT
if [[ -f "$bin/MyPinsCore.o" ]]; then
  objects=("$bin/MyPinsCore.o")
else
  objects=("$bin"/MyPinsCore.build/*.swift.o)
fi
swiftc -O -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  -I "$bin" -I "$bin/Modules" scripts/benchmark-library.swift "${objects[@]}" -lsqlite3 -o "$output/bench"
"$output/bench" "$@"
