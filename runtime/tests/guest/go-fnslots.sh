#!/bin/bash
# Preserve guest PCs in Go-image static function pointer slots: JIT and --interp.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-"$root/build/go-fnslots"}
hao=${HAO:-"$root/build/hao"}
mkdir -p "$out"
xcrun clang -arch arm64 -O2 -Wall -Wextra \
    "$root/tests/guest/go-fnslots.c" -o "$out/go-fnslots"
codesign -f -s - "$out/go-fnslots" 2>/dev/null
if [[ "$(uname -m)" == "arm64" ]]; then
    "$out/go-fnslots" > "$out/native"
fi
for mode in jit interp; do
    command=("$hao")
    if [[ $mode == interp ]]; then command+=(--interp); fi
    HAO_NO_AOT=1 "${command[@]}" "$out/go-fnslots" > "$out/$mode"
    grep -qx 'OK: go-fnslots passed' "$out/$mode"
done
