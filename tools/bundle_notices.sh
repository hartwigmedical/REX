#!/usr/bin/env bash
# Run from the repository root, after SwiftPM and the native build finish.
set -euo pipefail
source tools/native_versions.sh
work="$1/.work"
resources="$2"
hmftools="$3"
commit="$4"
out="$resources/Licenses"
mkdir -p "$out"

notice() {
    if [ ! -s "$1" ]; then
        echo "error: missing notice $1. Restore the dependency sources before packaging." >&2
        exit 1
    fi
    cp "$1" "$out/$2.txt"
}

notice LICENSE REX
notice "$work/htslib-$HTSLIB/LICENSE" htslib
notice "$work/htslib-$HTSLIB/htscodecs/LICENSE.md" htscodecs
notice "$work/libdeflate-$LIBDEFLATE/COPYING" libdeflate
notice "$work/xz-$XZ/COPYING.0BSD" liblzma
notice "$work/bwa-$BWA/COPYING" bwa
notice "$work/bwa-mem2-$BWA_MEM2/LICENSE" bwa-mem2
notice "$work/bwa-mem2-$BWA_MEM2/ext/safestringlib/LICENSE" safestringlib
notice "$work/bwa-mem2-$BWA_MEM2/ext/safestringlib/LICENSE&COPYING.txt" safestringlib-copying
notice "$work/minimap2-$MINIMAP2/LICENSE.txt" minimap2
sed -n '/The MIT license:/,/^\*\//p' "$work/minimap2-$MINIMAP2/sse2neon/emmintrin.h" > "$out/minimap2-sse2neon.txt"
grep -q 'Permission is hereby granted' "$out/minimap2-sse2neon.txt"

for package in SwiftTerm swift-perception xctest-dynamic-overlay; do
    notice ".build/checkouts/$package/LICENSE" "$package"
done
notice .build/artifacts/sparkle/Sparkle/LICENSE Sparkle
if [ -f "$resources/tars.jar" ] || compgen -G "$resources/Genes/*/cytobands.tsv" >/dev/null ||
    compgen -G "$resources/Genes/*/igtcr_gene.tsv" >/dev/null; then
    notice "$hmftools/LICENSE" hmftools
fi

# BWA is a separate GPL program. Ship its exact source, the compatibility
# header with its MIT notice and the build recipe, even on a cached build.
src="$out/BWA-source"
mkdir -p "$src"
(
    cd "$work"
    printf '%s  %s\n' "$BWA_SHA" "bwa-$BWA.tar.gz" "$SSE2NEON_SHA" sse2neon.h | shasum -a 256 -c --status -
)
cp "$work/bwa-$BWA.tar.gz" "$work/sse2neon.h" tools/build_deps.sh tools/native_versions.sh "$src/"
cp Package.resolved "$out/"
cp docs/distribution.md "$out/"
printf 'REX build %s\nhttps://github.com/hartwigmedical/REX\n' "$commit" > "$out/Source.txt"
if [ -f "$resources/tars.jar" ]; then
    shasum -a 256 < "$resources/tars.jar" | awk '{ print $1 "  tars.jar" }' >> "$out/Source.txt"
fi
