#!/usr/bin/env bash
# Builds the synthetic test bench: one sorted, indexed BAM per scenario plus a
# manifest recording expected counts. Everything is fabricated, see synthbam.py.
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="${1:-test_data/bench}"
mkdir -p "$OUT"

# The reference comes from the environment or the second argument; there is no
# built in path, so this works on any machine.
REFERENCE="${2:-${REX_REFERENCE:-}}"
if [ -z "$REFERENCE" ]; then
    echo "error: no reference given. Set REX_REFERENCE or pass it as the second argument:" >&2
    echo "  ./tools/make_test_bench.sh test_data/bench /path/to/reference.fasta" >&2
    exit 1
fi
if [ ! -f "$REFERENCE.fai" ]; then
    echo "error: no .fai beside $REFERENCE. Run: samtools faidx $REFERENCE" >&2
    exit 1
fi
echo "  reference: $(basename "$REFERENCE")"

MANIFEST="$OUT/manifest.tsv"
printf 'scenario\tbam\trecords\tnotes\n' > "$MANIFEST"

for SCENARIO in $(python3 -c "import sys; sys.path.insert(0,'tools'); import synthbam; print(' '.join(sorted(synthbam.SCENARIOS)))"); do
    BAM="$OUT/$SCENARIO.bam"
    printf '  %-14s' "$SCENARIO"

    python3 tools/synthbam.py "$SCENARIO" --reference "$REFERENCE" \
        | samtools sort -o "$BAM" - 2>/dev/null
    samtools index "$BAM"

    RECORDS=$(samtools view -c "$BAM")
    NOTES=$(python3 tools/synthbam.py "$SCENARIO" --reference "$REFERENCE" --notes 2>&1 >/dev/null \
            | grep -v '^records=' | paste -sd';' -)
    printf '%s\t%s\t%s\t%s\n' "$SCENARIO" "$(basename "$BAM")" "$RECORDS" "$NOTES" >> "$MANIFEST"

    printf '%8s records  %s\n' "$RECORDS" "$(du -h "$BAM" | cut -f1)"
done

# One scenario is also written as CRAM, so the format stays covered.
if [ -f "$OUT/split_sv.bam" ]; then
    samtools view -C -T "$REFERENCE" -o "$OUT/split_sv.cram" "$OUT/split_sv.bam" 2>/dev/null
    samtools index "$OUT/split_sv.cram" 2>/dev/null
    printf '  %-14s %8s records  %s\n' "split_sv.cram" \
        "$(samtools view -c -T "$REFERENCE" "$OUT/split_sv.cram" 2>/dev/null)" \
        "$(du -h "$OUT/split_sv.cram" | cut -f1)"
fi

echo
echo "manifest: $MANIFEST"
