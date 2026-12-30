#!/bin/bash
# Atomic signal pc+register writeback (outside guest execution + Go pushCall pattern): JIT and --interp.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${OUT:-"$root/build/sig-atomic-pc"}
hao=${HAO:-"$root/build/hao"}
mkdir -p "$out"
xcrun clang -arch arm64 -O2 -Wall -Wextra \
    "$root/tests/guest/sig-atomic-pc.c" -o "$out/sig-atomic-pc"
codesign -f -s - "$out/sig-atomic-pc" 2>/dev/null
if [[ "$(uname -m)" == "arm64" ]]; then
    "$out/sig-atomic-pc" > "$out/native"
fi
for mode in jit interp; do
    command=("$hao")
    if [[ $mode == interp ]]; then command+=(--interp); fi
    HAO_NO_AOT=1 "${command[@]}" "$out/sig-atomic-pc" > "$out/$mode"
    grep -qx 'OK: sig-atomic-pc passed' "$out/$mode"
done
