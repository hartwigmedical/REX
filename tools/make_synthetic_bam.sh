#!/usr/bin/env bash
# Generates a fully synthetic, coordinate-sorted BAM for tests and benchmarks.
# No real sample data is involved: names are READ########, sequences are random.
set -euo pipefail

OUT="${1:-scratch/synthetic.bam}"
READS="${2:-20000}"
HEADER="$HOME/.claude/synthetic/CLAUDETESTSAMPLE1.header.sam"

mkdir -p "$(dirname "$OUT")"
SAM="${OUT%.bam}.sam"

python3 - "$HEADER" "$READS" > "$SAM" <<'PY'
import random, sys

header_path, n = sys.argv[1], int(sys.argv[2])
random.seed(42)

with open(header_path) as fh:
    header = [line.rstrip("\n") for line in fh if line.strip()]
print("\n".join(header))

contigs = []
for line in header:
    if line.startswith("@SQ"):
        fields = dict(f.split(":", 1) for f in line.split("\t")[1:])
        contigs.append((fields["SN"], int(fields["LN"])))

READ_LEN = 151
rows = []
for i in range(n):
    name = f"READ{i:08d}"
    chrom, length = random.choice(contigs)
    pos = random.randint(1, max(1, min(length, 2_000_000) - READ_LEN))
    seq = "".join(random.choice("ACGT") for _ in range(READ_LEN))
    qual = "I" * READ_LEN
    mate_pos = min(length - READ_LEN, pos + random.randint(150, 500))
    rows.append((chrom, pos, [name, "99", chrom, str(pos), "60", f"{READ_LEN}M",
                              "=", str(mate_pos), "300", seq, qual,
                              "RG:Z:CLAUDETESTSAMPLE1", "NM:i:0", "NH:i:1"]))
    rows.append((chrom, mate_pos, [name, "147", chrom, str(mate_pos), "60", f"{READ_LEN}M",
                                   "=", str(pos), "-300", seq, qual,
                                   "RG:Z:CLAUDETESTSAMPLE1", "NM:i:0", "NH:i:1"]))

    # Every 50th template gets a supplementary alignment with an SA tag, so the
    # M4 read-trace path has something to resolve without an index.
    if i % 50 == 0:
        alt_chrom, alt_length = random.choice(contigs)
        alt_pos = random.randint(1, max(1, min(alt_length, 2_000_000) - READ_LEN))
        rows[-2][2].append(f"SA:Z:{alt_chrom},{alt_pos},+,60S91M,60,0;")
        rows.append((alt_chrom, alt_pos, [name, "2145", alt_chrom, str(alt_pos), "60",
                                          "60S91M", "=", str(pos), "0", seq, qual,
                                          "RG:Z:CLAUDETESTSAMPLE1", "NM:i:0",
                                          f"SA:Z:{chrom},{pos},+,{READ_LEN}M,60,0;"]))

order = {name: i for i, (name, _) in enumerate(contigs)}
rows.sort(key=lambda r: (order[r[0]], r[1]))
for _, _, fields in rows:
    print("\t".join(fields))
PY

samtools view -b -o "$OUT" "$SAM"
samtools index "$OUT"
rm -f "$SAM"
echo "wrote $OUT ($(samtools view -c "$OUT") records)"
