# test_data

Local-only. Ignored by git in full, this file aside, see `.gitignore`.

Holds the alignments REX is developed against. Nothing here is committed: the
files are large, and real alignments must not enter the repository.

Every BAM and CRAM keeps its index beside it. REX's read-name indexes do not
belong here: REX keeps its `.rni` files in
`~/Library/Application Support/REX/Name Indexes`, each named by a hash of its
BAM's path, and writes nothing beside a source.

## Layout

| Where | What | Used by |
|---|---|---|
| `HG002_SV_V38.redux.bam`, `.bai` | GIAB HG002 on V38, deduplicated by Redux | The tours, and `rex truthset` |
| `true_multimappers.bam`, `.bai` | A small V38 BAM of reads that align in more than one place | The tours and the README's GIFs |
| `bench/` | The synthetic test bench: a BAM for each scenario, `split_sv` as a CRAM too, and `manifest.tsv` | `rex bench test_data/bench` |
| `slices/` | Small slices of a pipeline BAM, from early development | Nothing in the repository |
| `synthetic/` | `unmapped_mates.bam`, `.bai`, its inserted sequence and a table of its reads, see below | Testing the unmapped-mate views by hand |

Any other folder keeps a set of files together, each with its index, such as a
VCF and its `.tbi`.

## HG002

HG002 is the Genome in a Bottle reference sample. It is public benchmark data,
not patient data, which is why it is the right fixture for this project.

Copy a BAM and its index into this folder from wherever your benchmarks live.
Nothing here is committed.

## Synthetic fixtures

`tools/make_test_bench.sh` builds `bench/`: one sorted, indexed BAM for each
scenario, against the V38 reference, with reads fabricated by
`tools/synthbam.py`.

`tools/make_synthetic_bam.sh` generates a small, fully synthetic BAM into
`scratch/` for the self test. It contains no real sequence or sample identifiers.

## Unmapped mates

`tools/make_unmapped_mates_bam.py` builds `synthetic/unmapped_mates.bam` and its
`.bai`: 2,169 fabricated reads on V38 around TP53, for testing REX's
unmapped-mate views by hand. On one allele, 600 bp of random sequence, X, is
inserted after chr17:7,675,000, the breakpoint B, and pairs that run into X lose
a mate to it. Beside the BAM, `unmapped_mates.insert.fa` holds X, to compare a
stacked sequence with, and `unmapped_mates.regions.tsv` lists each set of reads
with its count and region. The sample is `CLAUDETESTSAMPLE1`, and each read is
named for its set, as `ins_left_01`. To regenerate it, the same for the same
seed, from the repository root:

    python3 tools/make_unmapped_mates_bam.py

The reference is `$REX_REFERENCE`, else the V38 FASTA in
`~/Documents/hartwig/data/rna/ref_genome/38/`. `--reference`, `--out` and
`--seed`, 7 by default, change them. It overwrites only its own files.

Open `chr17:7,674,500-7,675,500` for B, or `chr17:7,670,000-7,680,000` for the
whole window, and find a read by typing its name in the read name box. The grey
card needs Filter → Show unmapped mates, which is off as REX starts.

| Prefix | Reads | Shows |
|---|---|---|
| `bg_` | Proper pairs at about 30x across the window | A normal sample around the rest |
| `ins_` | 25 pairs a side of B. The mapped read points at B; its mate, in X, is unmapped and stored at the mapped read's position, as BWA writes it | Click one: the Read pane shows its mate in the grey Unmapped mate card. Command-click several, then Selection → Inspect Unmapped Mates stacks their mates. Left mates hold the start of X, right mates its end. Each is stored as the reverse complement of a piece of X, the right ones through 0x10: tick Reverse complement to read X |
| `clip_` | 10 pairs a side with one read soft clipped exactly at B, the clipped bases from X | Clip and junction evidence at B |
| `tail_` | 4 pairs a side as `ins_`, but the mate is in the unplaced tail and the mapped read's RNEXT is `*` | The tail lookup: only reading the tail finds the mate. Stored as sequenced, without 0x10, the right ones read as X itself |
| `missing_` | 4 mapped reads flagged mate unmapped, 0x8, whose mate has no record. 1 and 2 point at their own position, 3 and 4 at the tail | No mate card. Inspect Unmapped Mates collects fewer mates than it expects |
| `lostmate_` | 3 reads whose mapped mate, at a position in the window, has no record | A mate lookup that finds nothing |
| `single_` | 2 unpaired, unmapped reads in the tail | Reads no lookup should take for a mate |
| `twomapped_` | 2 pairs mapped either side of B on the reference allele | The ordinary Mate card, against the grey one |

`samtools view synthetic/unmapped_mates.bam '*'` lists the tail: the 8 `tail_`
mates and the 2 `single_` reads.
