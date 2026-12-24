#!/usr/bin/env python3
"""Builds unmapped_mates.bam, a small synthetic V38 BAM for REX's unmapped-mate views.

Everything is fabricated. The sample is CLAUDETESTSAMPLE1 and every read is named
for its scenario plus a counter. Reads come from the real V38 reference around
TP53, chr17:7,670,000-7,680,000, or from X: 600 bp of random, seeded sequence
inserted after chr17:7,675,000, the breakpoint B, on one allele. X shares no
20-mer with the window on either strand, and a random 600-mer occurs nowhere in
the genome, so no read made from X could align. Reads are 151 bp, inserts
350 +/- 40, MAPQ 60 when mapped and 0 when not.

Scenarios, by read-name prefix. Left lies before B, right after it.

  bg_         1000 proper pairs across the window at about 30x, flags 99/147 and
              163/83, from the reference allele.
  ins_        25 pairs a side spanning B on the inserted allele. The mapped end
              lies on the reference within 300 bp of B and points at it: forward
              on the left, reverse on the right. Its mate falls wholly inside X
              and is unmapped. As BWA-MEM writes these, the mapped read has 0x8
              and RNEXT '=', PNEXT its own POS; the mate sits at that same POS
              with CIGAR '*', MAPQ 0 and 0x4, and takes 0x10 and 0x20 from the
              mapped read's strand: flags 73/133 and 137/69 on the left, 121/181
              and 185/117 on the right. R1 and R2 take turns as the mapped end.
              Left mates hold the start of X, right mates its end.
  clip_       10 proper pairs a side with one read crossing B, soft clipped at B,
              the clipped bases from X: reverse reads with a trailing clip on the
              left, as 100M51S, forward reads with a leading clip on the right, as
              51S100M. Their mates lie on the reference.
  tail_       4 pairs a side shaped as ins_, but with the unmapped mate in the
              unplaced tail: RNAME '*', POS 0, 0x1, 0x4 and 0x40 or 0x80, 0x20
              when the mapped read is reverse, RNEXT and PNEXT naming the mapped
              read. The mapped read has 0x8, RNEXT '*' and PNEXT 0.
  missing_    4 mapped reads with 0x8 and no mate record anywhere. missing_1 and
              missing_2 point at their own POS, as ins_ reads do; missing_3 and
              missing_4 have RNEXT '*', as tail_ reads do.
  lostmate_   3 reads of proper pairs whose mapped mate, which RNEXT and PNEXT
              place in the window, has no record.
  single_     2 unpaired, unmapped reads of random sequence in the tail, flag 4.
  twomapped_  2 proper pairs with both reads mapped beside B on the reference
              allele, for contrast with the half-mapped ones.

Orientation. Each read is made as sequenced, off the strand its end of the
fragment lies on, with quality falling towards its 3' end and a substitution at
about 0.2% of bases. It is then stored as SAM has it: SEQ reverse complemented
and QUAL reversed when 0x10 is set, for an unmapped read too. So every stored
ins_ mate is the reverse complement of a 151 bp piece of X, the left ones as
sequenced, the right ones through their 0x10. tail_ mates carry no 0x10 and are
stored as sequenced: the left ones read as X reverse complemented, the right ones
as X. Soft-clipped bases are stored on the reference strand, and read as X.

Writes into --out: unmapped_mates.bam and its .bai, unmapped_mates.insert.fa
holding X, and unmapped_mates.regions.tsv with each prefix, its record count, how
many of those lie in the unplaced tail and the region the rest span. Intermediate
files go to a temporary folder. It replaces only files it wrote itself and refuses
to touch any other. The same seed and reference give the same files.
"""

import argparse
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile

READ_LEN = 151
INSERT_MEAN, INSERT_SD = 350, 40
ERROR_RATE = 0.002

CONTIG = "chr17"
WINDOW_START, WINDOW_END = 7_670_000, 7_680_000     # 1-based and inclusive, around TP53
BREAKPOINT = 7_675_000                              # B: X lies between this base and the next
INSERT_LEN = 600

BACKGROUND_PAIRS = 1000                             # about 30x across the window
INSERTED_PAIRS = 25                                 # this and the next two, each side of B
CLIPPED_PAIRS = 10
TAIL_PAIRS = 4

SAMPLE = "CLAUDETESTSAMPLE1"
READ_GROUP = "synthetic"
PROGRAM = "make_unmapped_mates_bam"

# No built in path, as in synthbam.py: the reference comes from --reference or REX_REFERENCE.
DEFAULT_REFERENCE = os.environ.get("REX_REFERENCE", "")
DEFAULT_OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "test_data", "synthetic")

BAM = "unmapped_mates.bam"
INSERT_FASTA = "unmapped_mates.insert.fa"
REGIONS = "unmapped_mates.regions.tsv"
OUTPUTS = [BAM, BAM + ".bai", INSERT_FASTA, REGIONS]
INSERT_HEADER = f">synthetic_insert length={INSERT_LEN}"
REGIONS_HEADER = "prefix\trecords\tunplaced\tregion\tshows"

SCENARIOS = [
    ("bg_", "proper pairs across the window at about 30x"),
    ("ins_", "half-mapped pairs at B, the unmapped mate from X placed at its mapped read's POS"),
    ("clip_", "pairs with one read soft clipped at B, the clipped bases from X"),
    ("tail_", "half-mapped pairs at B, the unmapped mate from X in the unplaced tail"),
    ("missing_", "mapped reads with 0x8 set and no mate record anywhere"),
    ("lostmate_", "reads whose mapped mate has no record"),
    ("single_", "unpaired unmapped reads in the unplaced tail"),
    ("twomapped_", "proper pairs mapped beside B on the reference allele"),
]

FLAG_PAIRED = 0x1
FLAG_PROPER = 0x2
FLAG_UNMAP = 0x4
FLAG_MUNMAP = 0x8
FLAG_REVERSE = 0x10
FLAG_MREVERSE = 0x20
FLAG_READ1 = 0x40
FLAG_READ2 = 0x80

# The CIGARs made here hold only M and S.
CIGAR_OPERATION = re.compile(r"(\d+)([MS])")
COMPLEMENT = str.maketrans("ACGT", "TGCA")


def reverse_complement(bases):
    return bases.translate(COMPLEMENT)[::-1]


def run(*command):
    """Runs a samtools command and returns its output, or exits with its error."""
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"{' '.join(command[:2])} failed: {result.stderr.strip()}")
    return result.stdout


class Window:
    """The reference bases of the window, fetched once with samtools faidx."""

    def __init__(self, samtools, reference):
        fasta = run(samtools, "faidx", reference, f"{CONTIG}:{WINDOW_START}-{WINDOW_END}")
        self.sequence = "".join(fasta.splitlines()[1:]).upper()
        if len(self.sequence) != WINDOW_END - WINDOW_START + 1 or "N" in self.sequence:
            sys.exit(f"{CONTIG}:{WINDOW_START}-{WINDOW_END} is short or masked in {reference}")

    def bases(self, start, end):
        """Bases from start to end, 1-based and inclusive."""
        if start < WINDOW_START or end > WINDOW_END:
            raise ValueError(f"{CONTIG}:{start}-{end} lies outside the window")
        return self.sequence[start - WINDOW_START:end - WINDOW_START + 1]


class Record:
    """One alignment record. Positions are 1-based, 0 where there is none."""

    def __init__(self, name, flag, contig, pos, mapq, cigar, seq, qual):
        self.name, self.flag, self.contig, self.pos = name, flag, contig, pos
        self.mapq, self.cigar, self.seq, self.qual = mapq, cigar, seq, qual
        self.mate_contig, self.mate_pos, self.tlen = "*", 0, 0
        self.mate_cigar = None

    @property
    def end(self):
        """The last reference base an aligned read covers. An unmapped read has only its POS."""
        if self.flag & FLAG_UNMAP:
            return self.pos
        return self.pos + sum(int(length) for length, op in CIGAR_OPERATION.findall(self.cigar) if op == "M") - 1

    def sam(self, window):
        tags = [] if self.flag & FLAG_UNMAP else alignment_tags(self, window)
        if self.mate_cigar:
            tags.append(f"MC:Z:{self.mate_cigar}")
        tags.append(f"RG:Z:{READ_GROUP}")
        return "\t".join([self.name, str(self.flag), self.contig, str(self.pos), str(self.mapq), self.cigar,
                          self.mate_contig, str(self.mate_pos), str(self.tlen), self.seq, self.qual] + tags)


def alignment_tags(read, window):
    """NM and MD, as BWA writes them: mismatches over the aligned bases, soft clips left out."""
    md, run_length, mismatches = "", 0, 0
    offset, at = 0, read.pos
    for length, op in CIGAR_OPERATION.findall(read.cigar):
        length = int(length)
        if op == "M":
            for base, expected in zip(read.seq[offset:offset + length], window.bases(at, at + length - 1)):
                if base == expected:
                    run_length += 1
                else:
                    md += f"{run_length}{expected}"
                    run_length = 0
                    mismatches += 1
            at += length
        offset += length
    return [f"NM:i:{mismatches}", f"MD:Z:{md}{run_length}"]


def sequenced(rng, template):
    """`template` as a sequencer reports it, 5' to 3'. Qualities are binned, mostly F and I with the odd : and ,
    more of them towards the 3' end; about ERROR_RATE of bases are miscalled, each given a low quality."""
    bases, qualities = list(template), []
    for cycle, base in enumerate(bases):
        low = 0.01 + 0.05 * cycle / len(bases)
        roll = rng.random()
        qualities.append("," if roll < low / 3 else ":" if roll < low else "I" if roll < 0.3 else "F")
        if rng.random() < ERROR_RATE:
            bases[cycle] = rng.choice([other for other in "ACGT" if other != base])
            qualities[cycle] = rng.choice(",:")
    return "".join(bases), "".join(qualities)


def stored(read, reverse):
    """SEQ and QUAL as SAM stores a read: reverse complemented and reversed when 0x10 is set, mapped or not."""
    bases, qualities = read
    return (reverse_complement(bases), qualities[::-1]) if reverse else (bases, qualities)


def fragment_length(rng, low, high):
    """An insert size from 350 +/- 40, drawn again until it lies between low and high."""
    while True:
        size = round(rng.gauss(INSERT_MEAN, INSERT_SD))
        if low <= size <= high:
            return size


def foreign_insert(rng, window):
    """X: random bases sharing no 20-mer with the window on either strand, whose first and last bases differ from
    the reference bases beside B, so an aligner would clip exactly at B."""
    seen = set()
    for strand in (window.sequence, reverse_complement(window.sequence)):
        seen.update(strand[i:i + 20] for i in range(len(strand) - 19))
    while True:
        insert = "".join(rng.choice("ACGT") for _ in range(INSERT_LEN))
        if (insert[0] != window.bases(BREAKPOINT + 1, BREAKPOINT + 1)
                and insert[-1] != window.bases(BREAKPOINT, BREAKPOINT)
                and not any(insert[i:i + 20] in seen for i in range(INSERT_LEN - 19))):
            return insert


def on_reference(window, pos):
    """A whole read of reference from pos: its POS, CIGAR and bases."""
    return pos, f"{READ_LEN}M", window.bases(pos, pos + READ_LEN - 1)


def mapped_read(rng, name, flag, pos, cigar, top):
    """A mapped read whose bases are `top` on the forward strand, sequenced off the strand it maps to."""
    reverse = bool(flag & FLAG_REVERSE)
    seq, qual = stored(sequenced(rng, reverse_complement(top) if reverse else top), reverse)
    return Record(name, flag, CONTIG, pos, 60, cigar, seq, qual)


def proper_pair(rng, name, forward_is_r1, forward, reverse):
    """An FR proper pair. `forward` and `reverse` are each a POS, a CIGAR and bases on the forward strand. TLEN runs,
    as BWA counts it, from the forward read's first aligned base to the reverse read's last."""
    ends = (FLAG_READ1, FLAG_READ2) if forward_is_r1 else (FLAG_READ2, FLAG_READ1)
    first = mapped_read(rng, name, FLAG_PAIRED | FLAG_PROPER | FLAG_MREVERSE | ends[0], *forward)
    second = mapped_read(rng, name, FLAG_PAIRED | FLAG_PROPER | FLAG_REVERSE | ends[1], *reverse)
    length = second.end - first.pos + 1
    for read, mate, tlen in ((first, second, length), (second, first, -length)):
        read.mate_contig, read.mate_pos, read.tlen, read.mate_cigar = "=", mate.pos, tlen, mate.cigar
    return [first, second]


def half_mapped(rng, name, mapped_is_r1, reverse, pos, top, mate_top, in_tail):
    """A pair whose read at `pos` maps, forward or reverse, while its mate, made of `mate_top`, does not.

    The mate is sequenced off the other strand. Placed at its mapped read's POS, as BWA-MEM places it, the mate
    takes that read's 0x10, and both take its strand as 0x20. In the unplaced tail the mate has no 0x10, is stored
    as sequenced, and only it names the other."""
    mapped_end, mate_end = (FLAG_READ1, FLAG_READ2) if mapped_is_r1 else (FLAG_READ2, FLAG_READ1)
    mapped = mapped_read(rng, name, FLAG_PAIRED | FLAG_MUNMAP | mapped_end | (FLAG_REVERSE if reverse else 0),
                         pos, f"{READ_LEN}M", top)
    as_sequenced = sequenced(rng, mate_top if reverse else reverse_complement(mate_top))
    if in_tail:
        mate = Record(name, FLAG_PAIRED | FLAG_UNMAP | mate_end | (FLAG_MREVERSE if reverse else 0),
                      "*", 0, 0, "*", *as_sequenced)
        mate.mate_contig, mate.mate_pos = CONTIG, pos
    else:
        strand = FLAG_REVERSE | FLAG_MREVERSE if reverse else 0
        mapped.flag |= strand
        mate = Record(name, FLAG_PAIRED | FLAG_UNMAP | mate_end | strand, CONTIG, pos, 0, "*",
                      *stored(as_sequenced, reverse))
        for read in (mapped, mate):
            read.mate_contig, read.mate_pos = "=", pos
    return [mapped, mate]


def background(rng, window):
    """bg_: proper pairs from the reference allele, wholly inside the window."""
    reads = []
    for i in range(1, BACKGROUND_PAIRS + 1):
        size = fragment_length(rng, 200, 500)
        start = rng.randint(WINDOW_START, WINDOW_END - size + 1)
        reads += proper_pair(rng, f"bg_{i:04d}", i % 2 == 1, on_reference(window, start),
                             on_reference(window, start + size - READ_LEN))
    return reads


def half_mapped_pairs(rng, window, insert, prefix, pairs, in_tail):
    """ins_ and tail_: fragments of the inserted allele with one read wholly on the reference beside B and the
    other wholly in X. Left of B the mapped read is forward and its mate holds the start of X; right of B it is
    reverse and its mate holds the end of X."""
    reads = []
    for side in ("left", "right"):
        for k in range(1, pairs + 1):
            size = fragment_length(rng, 2 * READ_LEN + 8, 430)
            on_reference_bases = rng.randint(READ_LEN, size - READ_LEN)
            in_insert = size - on_reference_bases
            if side == "left":
                pos = BREAKPOINT - on_reference_bases + 1
                mate_top = insert[in_insert - READ_LEN:in_insert]
            else:
                pos = BREAKPOINT + on_reference_bases - READ_LEN + 1
                mate_top = insert[INSERT_LEN - in_insert:INSERT_LEN - in_insert + READ_LEN]
            reads += half_mapped(rng, f"{prefix}{side}_{k:02d}", k % 2 == 1, side == "right", pos,
                                 window.bases(pos, pos + READ_LEN - 1), mate_top, in_tail)
    return reads


def clipped_pairs(rng, window, insert):
    """clip_: one read of each pair crosses B and is soft clipped there, its clipped bases from X."""
    reads = []
    for k in range(1, CLIPPED_PAIRS + 1):
        clip = rng.randint(30, 100)
        matched = READ_LEN - clip
        size = fragment_length(rng, clip + READ_LEN, 480)
        start = BREAKPOINT - (size - clip) + 1
        crossing = BREAKPOINT - matched + 1
        reads += proper_pair(rng, f"clip_left_{k:02d}", k % 2 == 1, on_reference(window, start),
                             (crossing, f"{matched}M{clip}S", window.bases(crossing, BREAKPOINT) + insert[:clip]))
    for k in range(1, CLIPPED_PAIRS + 1):
        clip = rng.randint(30, 100)
        matched = READ_LEN - clip
        size = fragment_length(rng, clip + READ_LEN, 480)
        end = BREAKPOINT + size - clip
        reads += proper_pair(rng, f"clip_right_{k:02d}", k % 2 == 1,
                             (BREAKPOINT + 1, f"{clip}S{matched}M",
                              insert[-clip:] + window.bases(BREAKPOINT + 1, BREAKPOINT + matched)),
                             on_reference(window, end - READ_LEN + 1))
    return reads


def mateless(rng, window, insert):
    """missing_ and lostmate_: pairs made whole, then the mate's record left out."""
    reads = []
    for k, (offset, reverse, in_tail) in enumerate([(-450, False, False), (-400, True, False),
                                                     (-350, False, True), (-300, True, True)], 1):
        pos = BREAKPOINT + offset
        reads.append(half_mapped(rng, f"missing_{k}", k % 2 == 1, reverse, pos,
                                 window.bases(pos, pos + READ_LEN - 1), insert[:READ_LEN], in_tail)[0])
    for k, (forward_at, reverse_at, forward_is_r1, kept) in enumerate([(300, 500, True, 0), (340, 560, False, 0),
                                                                        (120, 380, False, 1)], 1):
        reads.append(proper_pair(rng, f"lostmate_{k}", forward_is_r1, on_reference(window, BREAKPOINT + forward_at),
                                 on_reference(window, BREAKPOINT + reverse_at))[kept])
    return reads


def singles(rng):
    """single_: unpaired reads of random sequence that did not align."""
    reads = []
    for k in (1, 2):
        seq, qual = sequenced(rng, "".join(rng.choice("ACGT") for _ in range(READ_LEN)))
        reads.append(Record(f"single_{k}", FLAG_UNMAP, "*", 0, 0, "*", seq, qual))
    return reads


def two_mapped(rng, window):
    """twomapped_: one pair whose reads meet at B, and one whose forward read runs through it."""
    return (proper_pair(rng, "twomapped_1", True, on_reference(window, BREAKPOINT - READ_LEN + 1),
                        on_reference(window, BREAKPOINT + 1))
            + proper_pair(rng, "twomapped_2", False, on_reference(window, BREAKPOINT - 100),
                          on_reference(window, BREAKPOINT + 100)))


def header_lines(contigs, seed, reference):
    """The reference's full contig list, so REX knows the build; the reference is named, not its local path."""
    return (["@HD\tVN:1.6\tSO:unsorted"]
            + [f"@SQ\tSN:{name}\tLN:{length}" for name, length in contigs]
            + [f"@RG\tID:{READ_GROUP}\tSM:{SAMPLE}\tPL:ILLUMINA",
               f"@PG\tID:{PROGRAM}\tPN:{PROGRAM}.py\tVN:1.0"
               f"\tCL:tools/{PROGRAM}.py --seed {seed} --reference {os.path.basename(reference)}",
               f"@CO\tSynthetic reads, no real sample: {INSERT_LEN} bp of random sequence inserted after "
               f"{CONTIG}:{BREAKPOINT}, for REX's unmapped-mate views."])


def summary(reads):
    """Each scenario's prefix, record count, records in the unplaced tail, the region the rest span and what it is."""
    rows = []
    for prefix, shows in SCENARIOS:
        mine = [read for read in reads if read.name.startswith(prefix)]
        placed = [read for read in mine if read.contig != "*"]
        region = f"{CONTIG}:{min(r.pos for r in placed)}-{max(r.end for r in placed)}" if placed else "*"
        rows.append((prefix, len(mine), len(mine) - len(placed), region, shows))
    return rows


def written_here(path, samtools):
    """True for a regular file this script wrote: a BAM whose header carries its @PG, that BAM's index, or a text
    file starting with the line this script starts it with."""
    if os.path.islink(path) or not os.path.isfile(path):
        return False
    if path.endswith(".bai"):
        return written_here(path[:-len(".bai")], samtools)
    if path.endswith(".bam"):
        header = subprocess.run([samtools, "view", "-H", "--no-PG", path], capture_output=True)
        lines = header.stdout.decode("ascii", errors="replace").splitlines()
        return header.returncode == 0 and any(line.startswith(f"@PG\tID:{PROGRAM}\t") for line in lines)
    first = INSERT_HEADER if path.endswith(".fa") else REGIONS_HEADER
    with open(path, errors="replace") as handle:
        return handle.readline().rstrip("\n") == first


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--reference", default=DEFAULT_REFERENCE,
                        help="V38 reference FASTA with its .fai, or set REX_REFERENCE")
    parser.add_argument("--out", default=DEFAULT_OUT, help="folder to write into (default: test_data/synthetic)")
    parser.add_argument("--seed", type=int, default=7, help="random seed (default: 7)")
    args = parser.parse_args()

    samtools = shutil.which("samtools") or "/opt/homebrew/bin/samtools"
    if not os.access(samtools, os.X_OK):
        sys.exit("samtools is neither on PATH nor at /opt/homebrew/bin/samtools")
    if not args.reference:
        sys.exit("no reference: give --reference, or set REX_REFERENCE")
    if not os.path.exists(args.reference + ".fai"):
        sys.exit(f"no .fai beside {args.reference}, run: samtools faidx {args.reference}")

    targets = [os.path.join(args.out, name) for name in OUTPUTS]
    foreign = [target for target in targets if os.path.lexists(target) and not written_here(target, samtools)]
    if foreign:
        sys.exit("refusing to overwrite files this script did not write:\n  " + "\n  ".join(foreign))

    with open(args.reference + ".fai") as handle:
        contigs = [line.split("\t")[:2] for line in handle if line.strip()]
    window = Window(samtools, args.reference)

    rng = random.Random(args.seed)
    insert = foreign_insert(rng, window)
    reads = (background(rng, window)
             + half_mapped_pairs(rng, window, insert, "ins_", INSERTED_PAIRS, in_tail=False)
             + clipped_pairs(rng, window, insert)
             + half_mapped_pairs(rng, window, insert, "tail_", TAIL_PAIRS, in_tail=True)
             + mateless(rng, window, insert)
             + singles(rng)
             + two_mapped(rng, window))
    rows = summary(reads)

    os.makedirs(args.out, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=f".{PROGRAM}.", dir=args.out) as scratch:
        sam = os.path.join(scratch, "unsorted.sam")
        with open(sam, "w") as out:
            out.write("\n".join(header_lines(contigs, args.seed, args.reference)
                                + [read.sam(window) for read in reads]) + "\n")
        # Sorting puts the unplaced reads last. No @PG of its own, which would carry this temporary path.
        run(samtools, "sort", "--no-PG", "-T", os.path.join(scratch, "sort"), "-o", os.path.join(scratch, BAM), sam)
        run(samtools, "index", os.path.join(scratch, BAM))
        with open(os.path.join(scratch, INSERT_FASTA), "w") as out:
            out.write("\n".join([INSERT_HEADER] + [insert[i:i + 60] for i in range(0, INSERT_LEN, 60)]) + "\n")
        with open(os.path.join(scratch, REGIONS), "w") as out:
            out.write("\n".join([REGIONS_HEADER] + ["\t".join(map(str, row)) for row in rows]) + "\n")
        for name in OUTPUTS:
            os.replace(os.path.join(scratch, name), os.path.join(args.out, name))

    print(f"reference  {os.path.basename(args.reference)}")
    print(f"wrote      {os.path.join(args.out, BAM)} and .bai, {INSERT_FASTA}, {REGIONS}")
    print()
    print(f"{'prefix':<12}{'records':>7}{'unplaced':>10}  {'region':<23}shows")
    for prefix, records, unplaced, region, shows in rows:
        print(f"{prefix:<12}{records:>7}{unplaced:>10}  {region:<23}{shows}")
    print(f"{'total':<12}{sum(row[1] for row in rows):>7}{sum(row[2] for row in rows):>10}")
    print()
    print(f"X, in {INSERT_FASTA}, lies after {CONTIG}:{BREAKPOINT:,}. Open {CONTIG}:7,674,500-7,675,500 for the "
          f"breakpoint, {CONTIG}:{WINDOW_START:,}-{WINDOW_END:,} for the whole window. tail_ mates and single_ reads "
          f"are in the unplaced tail: samtools view {BAM} '*'.")


if __name__ == "__main__":
    main()
