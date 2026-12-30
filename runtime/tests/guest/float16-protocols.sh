#!/bin/bash
# Swift.Float16 protocol conformances (FloatingPoint hierarchy): JIT and --interp.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-"$root/build/float16-protocols"}
hao=${HAO:-"$root/build/hao"}
mkdir -p "$out"
xcrun swiftc -O -target arm64-apple-macos14.0 "$root/tests/guest/float16-protocols.swift" -o "$out/float16-protocols"
codesign -f -s - "$out/float16-protocols" 2>/dev/null
if [[ "$(uname -m)" == "arm64" ]]; then
    "$out/float16-protocols" > "$out/native"
fi
for mode in jit interp; do
    command=("$hao")
    if [[ $mode == interp ]]; then command+=(--interp); fi
    HAO_NO_AOT=1 "${command[@]}" "$out/float16-protocols" > "$out/$mode"
    grep -qx 'OK: float16-protocols passed' "$out/$mode"
done
