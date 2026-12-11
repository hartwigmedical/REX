#!/bin/bash
# Writes Resources/MANE.GRCh38.<version>.tsv: each MANE transcript's Ensembl ID
# and its status, Select or Plus Clinical, from NCBI's current MANE summary.
# build.sh packs it with the GRCh38 genes, which the gene track draws by it.
set -euo pipefail
cd "$(dirname "$0")/.."

base=https://ftp.ncbi.nlm.nih.gov/refseq/MANE/MANE_human/current
name=$(curl -fsS "$base/" | grep -o 'MANE\.GRCh38\.v[0-9.]*\.summary\.txt\.gz' | sed -n 1p)
version=${name#MANE.GRCh38.}
version=${version%.summary.txt.gz}
output="Resources/MANE.GRCh38.$version.tsv"

curl -fsS "$base/$name" | gzip -dc | awk -F'\t' '
    BEGIN { OFS = "\t"; print "transcript", "status" }
    NR > 1 { split($8, id, "."); print id[1], $10 }' > "$output.part"
mv "$output.part" "$output"
echo "$output: $(($(wc -l < "$output") - 1)) transcripts"
