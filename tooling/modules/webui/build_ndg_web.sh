#!/bin/bash
# Build static x86_64 tooling/bin/ndg_web (RAM-only phone web interface + OTA server) and run its host self-test.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; OUT="$(cd "$HERE/../../bin" && pwd)/ndg_web"
mkdir -p "$(dirname "$OUT")"
gcc -O2 -Wall -Wextra -static -s -o "$OUT" "$HERE/ndg_web.c"
echo "built $OUT ($(stat -c %s "$OUT") bytes)"
sha256sum "$OUT"
"$OUT" --self-test