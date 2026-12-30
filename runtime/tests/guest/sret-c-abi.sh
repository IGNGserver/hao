#!/bin/bash
# Struct-return C ABI interposition for _mstats and _CTFontGetMatrix: JIT and --interp.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-"$root/build/sret-c-abi"}
hao=${HAO:-"$root/build/hao"}
mkdir -p "$out"
xcrun clang -arch arm64 -O2 -Wall -Wextra -framework CoreText -framework CoreFoundation \
    "$root/tests/guest/sret-c-abi.m" -o "$out/sret-c-abi"
codesign -f -s - "$out/sret-c-abi" 2>/dev/null
if [[ "$(uname -m)" == "arm64" ]]; then
    "$out/sret-c-abi" > "$out/native"
fi
for mode in jit interp; do
    command=("$hao")
    if [[ $mode == interp ]]; then command+=(--interp); fi
    HAO_NO_AOT=1 "${command[@]}" "$out/sret-c-abi" > "$out/$mode"
    grep -qx 'OK: sret-c-abi passed' "$out/$mode"
done
