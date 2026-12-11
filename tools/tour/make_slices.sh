#!/bin/zsh
# Rebuilds the two slices of GIAB HG002 the tours use, from the full BAM.
#
#   tools/tour/make_slices.sh [path/to/HG002.bam]
set -euo pipefail

here=${0:A:h}
root=${here:h:h}
full=${1:-$root/test_data/HG002_SV_V38.redux.bam}
out=$root/test_data
work=$(mktemp -d)
trap 'rm -rf $work' EXIT

# The chr1 repeat that most of HG002's multimapping reads fall into.
region=$out/multimap_chr1_121.7-122.2M.bam
samtools view -b -o $region $full chr1:121690000-122150000
samtools index $region

# Reads there whose XA alternatives reach another contig, and every place any
# of them could go, with full coverage around each so a ghost lands on a real
# pileup rather than on nothing.
samtools view $region | awk -v names=$work/names -v loci=$work/loci '
  { xa = ""
    for (i = 12; i <= NF; i++) if ($i ~ /^XA:Z:/) xa = substr($i, 6)
    if (xa == "") next
    n = split(xa, alt, ";"); other = 0
    for (j = 1; j < n; j++) { split(alt[j], f, ","); if (f[1] != $3) other = 1 }
    if (!other) next
    print $1 > names
    print $3, $4 > loci
    for (j = 1; j < n; j++) {
      split(alt[j], f, ","); p = f[2]; sub(/^[+-]/, "", p); print f[1], p > loci
    }
  }'

sort -k1,1 -k2,2n $work/loci | awk -v OFS="\t" '
  { s = $2 - 600; if (s < 0) s = 0; e = $2 + 600
    if ($1 == c && s <= end) { if (e > end) end = e; next }
    if (c != "") print c, start, end
    c = $1; start = s; end = e }
  END { if (c != "") print c, start, end }' > $work/regions.bed

samtools view -b -M -L $work/regions.bed $full | samtools sort -o $out/true_multimappers.bam
samtools index $out/true_multimappers.bam
print "$(samtools view -c $out/true_multimappers.bam) reads in true_multimappers.bam"
