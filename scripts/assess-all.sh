#!/usr/bin/env bash
# Assesses every board listed in a file (one .pcbd path per line, # comments allowed) into a folder.
#   scripts/assess-all.sh <list> <out-dir> [assess options...]
# Intent files go into <out-dir> too, never beside the boards, unless the options say otherwise.
set -euo pipefail
LIST="${1:?usage: scripts/assess-all.sh <list> <out-dir> [assess options...]}"; OUT="${2:?missing out-dir}"; shift 2
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT"
while IFS= read -r board; do
    [[ -z "$board" || "$board" == \#* ]] && continue
    name="$(basename "$board" .pcbd)"
    intent=(--intent "$OUT/$name.copperbench-intent.json")
    for arg in "$@"; do [[ "$arg" == --intent || "$arg" == --no-intent-file ]] && intent=(); done
    "$ROOT/.build/release/copperbench" "$board" --out "$OUT/$name.json" --quiet "${intent[@]+"${intent[@]}"}" "$@"
done < "$LIST"
