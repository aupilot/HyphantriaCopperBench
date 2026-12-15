#!/usr/bin/env bash
# Copies Hyphantria source into Vendor/Hyphantria from a commit of the Hyphantria git
# repository, applies Vendor/Hyphantria/copperbench.patch, then deletes every declaration
# CopperBench does not reach (scripts/prune-vendor). It only reads the Hyphantria
# repository (git archive); uncommitted work there is never copied. Needs macOS with Xcode.
#
#   scripts/sync-hyphantria.sh <hyphantria-repo> <commit>               replace the copy, patched and trimmed
#   scripts/sync-hyphantria.sh <hyphantria-repo> <commit> --check       compare the copy with a fresh one
#   scripts/sync-hyphantria.sh <hyphantria-repo> <commit> --unpruned    replace the copy, patched, untrimmed
#   scripts/sync-hyphantria.sh <hyphantria-repo> <commit> --make-patch  rewrite the patch from a copy made with --unpruned
#
# Run it again with the same commit when CopperBench starts using more Hyphantria code.
# After a sync: swift build, swift test -c release, and update the commit in VENDOR.md.
set -euo pipefail

if [[ $# -lt 2 ]]; then sed -n '2,13p' "$0"; exit 2; fi
REPO="$1"; REV="$2"; MODE="${3:-sync}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/Vendor/Hyphantria"
PATCH="$VENDOR/copperbench.patch"
DIRS=(HyphantriaClipper HyphantriaCore HyphantriaSerialization)

COMMIT="$(git -C "$REPO" rev-parse --verify "$REV^{commit}")"
STAGE="$(mktemp -d "$ROOT/.vendor-staging.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# 1. The pristine files, laid out as SwiftPM targets.
git -C "$REPO" archive "$COMMIT" HyphantriaCore \
    HyphantriaSerialization/YAML.swift HyphantriaSerialization/YAMLCodable.swift \
    HyphantriaSerialization/ProjectCodec.swift HyphantriaSerialization/LibraryCodec.swift \
    Vendor/Clipper2 | tar -x -C "$STAGE"
P="$STAGE/pristine"
mkdir -p "$P/HyphantriaCore" "$P/HyphantriaSerialization" "$P/HyphantriaClipper/include" "$P/HyphantriaClipper/Clipper2"
cp "$STAGE"/HyphantriaCore/*.swift "$P/HyphantriaCore/"
rm "$P/HyphantriaCore/SilkText.swift"   # CoreText glyph outlines; not needed to score copper
cp "$STAGE"/HyphantriaSerialization/*.swift "$P/HyphantriaSerialization/"
cp "$STAGE/HyphantriaCore/GeometryC/PCBClipper.cpp" "$P/HyphantriaClipper/"
cp "$STAGE/HyphantriaCore/GeometryC/PCBClipper.h" "$P/HyphantriaClipper/include/"
cp -R "$STAGE/Vendor/Clipper2/src" "$STAGE/Vendor/Clipper2/include" "$STAGE/Vendor/Clipper2/LICENSE" \
      "$P/HyphantriaClipper/Clipper2/"
rm "$P/HyphantriaClipper/Clipper2/include/clipper2/clipper.export.h"   # the C export API; unused

if [[ "$MODE" == "--make-patch" ]]; then
    mkdir -p "$STAGE/a" "$STAGE/b"
    for d in "${DIRS[@]}"; do cp -R "$P/$d" "$STAGE/a/"; cp -R "$VENDOR/$d" "$STAGE/b/"; done
    # Timestamps are dropped so the same changes always give the same patch bytes.
    (cd "$STAGE" && diff -ruN a b | sed -E 's/^((---|\+\+\+) [^	]*)	.*/\1/' > "$PATCH") || true
    echo "Wrote $PATCH against $COMMIT"
    exit 0
fi

# 2. Apply CopperBench's changes.
(cd "$P" && patch -p1 --quiet < "$PATCH")

if [[ "$MODE" != "--unpruned" ]]; then
    # 3. Index CopperBench built against the full copy, then delete what it never reaches.
    W="$STAGE/work"
    mkdir -p "$W/Vendor/Hyphantria"
    cp -R "$ROOT/Package.swift" "$ROOT/Sources" "$ROOT/Tests" "$W/"
    for d in "${DIRS[@]}"; do cp -R "$P/$d" "$W/Vendor/Hyphantria/"; done
    echo "Indexing CopperBench against the full Hyphantria copy..."
    (cd "$W" && swift build --build-tests --build-system native --enable-index-store \
        --scratch-path "$STAGE/build" >"$STAGE/build.log" 2>&1) || { tail -30 "$STAGE/build.log"; exit 1; }
    TOOLCHAIN="$(dirname "$(dirname "$(xcrun -f swiftc)")")/lib"
    clang -O1 -o "$STAGE/dump-index" "$ROOT/scripts/prune-vendor/dump-index.c" \
        -L"$TOOLCHAIN" -lIndexStore -Wl,-rpath,"$TOOLCHAIN"
    "$STAGE/dump-index" "$(find "$STAGE/build" -type d -path '*/index/store' | head -1)" > "$STAGE/occ.tsv"
    python3 "$ROOT/scripts/prune-vendor/prune-decls.py" "$STAGE/occ.tsv" "$P" "$W/Vendor/Hyphantria"
    for d in "${DIRS[@]}"; do rm -rf "${P:?}/$d"; cp -R "$W/Vendor/Hyphantria/$d" "$P/$d"; done
fi

if [[ "$MODE" == "--check" ]]; then
    status=0
    for d in "${DIRS[@]}"; do diff -r "$P/$d" "$VENDOR/$d" || status=1; done
    if [[ $status -eq 0 ]]; then echo "Vendor/Hyphantria matches $COMMIT, patched and trimmed"; fi
    exit $status
fi

# 4. Replace the copy. VENDOR.md and the patch stay.
for d in "${DIRS[@]}"; do rm -rf "${VENDOR:?}/$d"; cp -R "$P/$d" "$VENDOR/$d"; done
echo "Copied Hyphantria $COMMIT into Vendor/Hyphantria, patched$([[ "$MODE" == "--unpruned" ]] || echo " and trimmed")."
echo "Now update the commit in Vendor/Hyphantria/VENDOR.md, then run swift build and swift test -c release."
