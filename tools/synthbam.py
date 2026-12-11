#!/usr/bin/env python3
"""Generates synthetic BAM scenarios against the real V38 reference.

Read names are fabricated (READ########) and the only sample identifier is the
synthetic CLAUDETESTSAMPLE1. Everything else is real: the header carries the
reference's full contig list, reads are placed in real gene loci, and their
sequence is taken from the reference itself. A read therefore matches the
reference exactly unless this script deliberately introduces a difference, which
is what makes mismatch rendering and variant display assertable.

Each scenario is deterministic for a fixed seed.
"""

import argparse
import os
import random
import sys

READ_LEN = 151

# No built in path: the reference comes from --reference or REX_REFERENCE.
DEFAULT_REFERENCE = os.environ.get("REX_REFERENCE", "")

# Real V38 gene loci. Reads are placed inside these so the fixtures sit on
# sequence a person would actually navigate to, and away from N-masked regions.
GENE_LOCI = [
    ("TP53",  "chr17",  7_668_402,   7_687_550),
    ("BRCA1", "chr17", 43_044_295,  43_170_245),
    ("EGFR",  "chr7",  55_019_017,  55_211_628),
    ("BRAF",  "chr7", 140_719_327, 140_924_928),
    ("KRAS",  "chr12", 25_205_246,  25_250_929),
    ("MYC",   "chr8", 127_735_434, 127_742_951),
    ("PTEN",  "chr10", 87_863_113,  87_971_930),
    ("TERT",  "chr5",   1_253_167,   1_295_047),
]

# The aligner scenarios move reads 40 kb, which does not fit inside a gene body,
# so they draw from wide windows known to be free of N-masking instead.
ALIGNER_REGIONS = [
    ("chr7",  55_000_000, 55_300_000),
    ("chr17", 43_000_000, 43_300_000),
    ("chr12", 25_100_000, 25_400_000),
    ("chr1",  27_100_000, 27_400_000),
]

GRCH37 = [("1", 249_250_621), ("2", 243_199_373), ("3", 198_022_430), ("4", 191_154_276),
          ("5", 180_915_260), ("6", 171_115_067), ("7", 159_138_663), ("8", 146_364_022),
          ("9", 141_213_431), ("10", 135_534_747), ("11", 135_006_516), ("12", 133_851_895),
          ("13", 115_169_878), ("14", 107_349_540), ("15", 102_531_392), ("16", 90_354_753),
          ("17", 81_195_210), ("18", 78_077_248), ("19", 59_128_983), ("20", 63_025_520),
          ("21", 48_129_895), ("22", 51_304_566), ("X", 155_270_560), ("Y", 59_373_566),
          ("MT", 16_569)]
GRCH37_WINDOW = ("17", 7_555_000, 7_600_000)
GRCH37_SHIFT = 96_682

FLAG_PAIRED = 0x1
FLAG_PROPER = 0x2
FLAG_UNMAP = 0x4
FLAG_MUNMAP = 0x8
FLAG_REVERSE = 0x10
FLAG_MREVERSE = 0x20
FLAG_READ1 = 0x40
FLAG_READ2 = 0x80
FLAG_SECONDARY = 0x100
FLAG_DUP = 0x400
FLAG_SUPPLEMENTARY = 0x800


class FastaIndex:
    """Random access to a FASTA through its .fai, without loading the genome."""

    def __init__(self, path):
        self.path = path
        self.records = {}
        self.order = []
        with open(path + ".fai") as handle:
            for line in handle:
                name, length, offset, linebases, linewidth = line.split()[:5]
                self.records[name] = (int(length), int(offset), int(linebases), int(linewidth))
                self.order.append((name, int(length)))
        self.handle = open(path, "rb")

    def length(self, contig):
        return self.records[contig][0]

    def fetch(self, contig, start, end):
        """Uppercased bases for a 0-based half-open interval."""
        length, offset, linebases, linewidth = self.records[contig]
        end = min(end, length)
        if start < 0 or start >= end:
            return ""
        first = offset + (start // linebases) * linewidth + (start % linebases)
        last = offset + ((end - 1) // linebases) * linewidth + ((end - 1) % linebases) + 1
        self.handle.seek(first)
        return self.handle.read(last - first).decode("ascii").replace("\n", "").upper()


class Grch37Genome:
    """GRCh37's contigs, N throughout but for TP53's window, whose bases are the V38 reference's."""

    def __init__(self, v38):
        self.v38 = v38
        self.order = GRCH37
        self.lengths = dict(GRCH37)

    def length(self, contig):
        return self.lengths[contig]

    def fetch(self, contig, start, end):
        name, first, last = GRCH37_WINDOW
        end = min(end, self.lengths[contig])
        if start < 0 or start >= end:
            return ""
        low, high = max(start, first), min(end, last)
        if contig != name or low >= high:
            return "N" * (end - start)
        bases = self.v38.fetch("chr17", low + GRCH37_SHIFT, high + GRCH37_SHIFT)
        return "N" * (low - start) + bases + "N" * (end - high)

    def write_hg19_fasta(self, path):
        """chr17 as hg19 names it and chrM at hg19's 16,571 bp, which a GRCh37 BAM's MT is not."""
        with open(path, "w") as out:
            for name, contig, length in (("chr17", "17", self.lengths["17"]), ("chrM", None, 16_571)):
                out.write(f">{name}\n")
                for start in range(0, length, 960_000):
                    end = min(length, start + 960_000)
                    chunk = self.fetch(contig, start, end) if contig else "N" * (end - start)
                    out.write("\n".join(chunk[i:i + 60] for i in range(0, len(chunk), 60)) + "\n")


def header_lines(reference, sample="CLAUDETESTSAMPLE1"):
    lines = ["@HD\tVN:1.6\tSO:coordinate"]
    lines += [f"@SQ\tSN:{name}\tLN:{length}" for name, length in reference.order]
    lines.append(f"@RG\tID:{sample}\tSM:{sample}\tLB:{sample}\tPL:ILLUMINA\tPU:unit1")
    lines.append("@PG\tID:synthbam\tPN:synthbam\tVN:2.0\tCL:tools/synthbam.py")
    return lines


def query_length(cigar):
    total, number = 0, ""
    for char in cigar:
        if char.isdigit():
            number += char
        else:
            if char in "MIS=X":
                total += int(number)
            number = ""
    return total


def reference_span(cigar):
    total, number = 0, ""
    for char in cigar:
        if char.isdigit():
            number += char
        else:
            if char in "MDN=X":
                total += int(number)
            number = ""
    return total


def clean_sequence(reference, contig, start, length):
    """Reference bases at a position, or None where the reference is masked."""
    bases = reference.fetch(contig, start - 1, start - 1 + length)
    if len(bases) < length or bases.count("N") > length // 10:
        return None
    return bases


def read_sequence(reference, contig, start, cigar, rng):
    """Sequence for a read, built to match the CIGAR's query length.

    Reference-consuming blocks take real reference bases; inserted and
    soft-clipped bases have no reference counterpart, so they are filled in
    randomly.
    """
    out = []
    position = start
    number = ""
    for char in cigar:
        if char.isdigit():
            number += char
            continue
        length = int(number)
        number = ""
        if char in "M=X":
            bases = clean_sequence(reference, contig, position, length)
            if bases is None:
                return None
            out.append(bases)
            position += length
        elif char in "DN":
            position += length
        elif char in "IS":
            out.append("".join(rng.choice("ACGT") for _ in range(length)))
    sequence = "".join(out)
    return sequence if len(sequence) == query_length(cigar) else None


def record(name, flag, contig, pos, mapq, cigar, seq,
           mate_contig="*", mate_pos=0, isize=0, tags=()):
    length = query_length(cigar)
    qual = "I" * length if length else "*"
    if not length:
        seq, qual = "*", "*"
    fields = [name, str(flag), contig, str(pos), str(mapq), cigar,
              mate_contig, str(mate_pos), str(isize), seq, qual,
              "RG:Z:CLAUDETESTSAMPLE1"]
    fields.extend(tags)
    return "\t".join(fields)


def pick_locus(rng, span):
    """A gene locus with room for a read of the given span."""
    for _ in range(20):
        _, contig, start, end = rng.choice(GENE_LOCI)
        if end - start > span + 1000:
            return contig, start, end
    return GENE_LOCI[0][1], GENE_LOCI[0][2], GENE_LOCI[0][3]


def pair(reference, rng, name, cigar=f"{READ_LEN}M", mapq=60, gap=300,
         contig=None, pos=None, tags1=(), tags2=()):
    """A proper FR pair whose sequence comes from the reference."""
    span = reference_span(cigar)
    for _ in range(30):
        if contig is None or pos is None:
            chosen, start, end = pick_locus(rng, span + gap + READ_LEN)
            at = rng.randint(start, end - span - gap - READ_LEN)
        else:
            chosen, at = contig, pos

        first = read_sequence(reference, chosen, at, cigar, rng)
        mate_at = at + gap
        second = read_sequence(reference, chosen, mate_at, f"{READ_LEN}M", rng)
        if first and second:
            isize = gap + READ_LEN
            return [
                record(name, FLAG_PAIRED | FLAG_PROPER | FLAG_READ1 | FLAG_MREVERSE,
                       chosen, at, mapq, cigar, first, "=", mate_at, isize, tags1),
                record(name, FLAG_PAIRED | FLAG_PROPER | FLAG_READ2 | FLAG_REVERSE,
                       chosen, mate_at, mapq, f"{READ_LEN}M", second, "=", at, -isize, tags2),
            ]
        if contig is not None and pos is not None:
            return []
    return []


# --- scenarios -------------------------------------------------------------

def scenario_baseline(reference, rng, n=5000):
    """Clean pairs spread across the gene loci. The sanity fixture."""
    rows = []
    for i in range(n):
        rows += pair(reference, rng, f"READ{i:08d}",
                     tags1=("NM:i:0", "NH:i:1"), tags2=("NM:i:0", "NH:i:1"))
    return rows, {"templates": n, "loci": ",".join(g[0] for g in GENE_LOCI)}


def scenario_split_sv(reference, rng, n=500):
    """Cross-locus supplementaries with reciprocal SA tags. The M4 trace path."""
    rows, supplementary = [], 0
    for i in range(n):
        name = f"READ{i:08d}"
        made = pair(reference, rng, name)
        if not made:
            continue
        primary = made[0].split("\t")
        contig, pos = primary[2], int(primary[3])

        alt_contig, alt_start, alt_end = pick_locus(rng, READ_LEN)
        alt_pos = rng.randint(alt_start, alt_end - READ_LEN)
        alt_seq = read_sequence(reference, alt_contig, alt_pos, "60S91M", rng)
        if not alt_seq:
            continue

        made[0] += f"\tNM:i:0\tSA:Z:{alt_contig},{alt_pos},+,60S91M,60,0;"
        made[1] += "\tNM:i:0"
        rows += made
        rows.append(record(name, FLAG_PAIRED | FLAG_READ1 | FLAG_SUPPLEMENTARY,
                           alt_contig, alt_pos, 60, "60S91M", alt_seq, "=", pos, 0,
                           ("NM:i:0", f"SA:Z:{contig},{pos},+,{READ_LEN}M,60,0;")))
        supplementary += 1
    return rows, {"templates": supplementary, "supplementary": supplementary}


def scenario_deep_pileup(reference, rng, n=20000):
    """One narrow window under heavy depth. The downsampler's target."""
    contig, start = "chr17", 7_675_000          # inside TP53
    rows = []
    for i in range(n):
        rows += pair(reference, rng, f"READ{i:08d}",
                     contig=contig, pos=start + rng.randint(0, 500),
                     tags1=("NM:i:0",), tags2=("NM:i:0",))
    return rows, {"templates": n, "locus": f"{contig}:{start}-{start + 500}", "gene": "TP53"}


def scenario_indels(reference, rng, n=2000):
    """Insertions, deletions and combinations. Reference-span maths."""
    cigars = ["50M10I91M", "60M20D91M", "40M5I30M5D76M", "10I141M", "141M10I",
              "70M1D80M", "75M25I51M"]
    rows = []
    for i in range(n):
        rows += pair(reference, rng, f"READ{i:08d}", cigar=cigars[i % len(cigars)],
                     tags1=("NM:i:10",), tags2=("NM:i:0",))
    return rows, {"templates": n, "cigars": ",".join(cigars)}


def scenario_softclip(reference, rng, n=2000):
    """Heavy clipping on either or both ends."""
    cigars = ["40S111M", "111M40S", "30S91M30S", "75S76M", "76M75S", "1S150M"]
    rows = []
    for i in range(n):
        rows += pair(reference, rng, f"READ{i:08d}", cigar=cigars[i % len(cigars)],
                     tags1=("NM:i:0",), tags2=("NM:i:0",))
    return rows, {"templates": n, "cigars": ",".join(cigars)}


def scenario_multimap(reference, rng, n=1000):
    """Primary plus two secondaries, and an XA tag listing alternative hits.

    Secondaries are absent from SA tags, so only the name index resolves them.
    XA is how bwa reports alternatives inline, so the two paths are exercised
    together: the multimap view has to merge both.
    """
    rows, secondary = [], 0
    for i in range(n):
        name = f"READ{i:08d}"
        made = pair(reference, rng, name, mapq=3,
                    tags1=("NM:i:0", "NH:i:3"), tags2=("NM:i:0", "NH:i:3"))
        if not made:
            continue
        pos = int(made[0].split("\t")[3])

        # Two alternative hits listed inline, as bwa writes them.
        alternatives = []
        for _ in range(2):
            xa_contig, xa_start, xa_end = pick_locus(rng, READ_LEN)
            xa_pos = rng.randint(xa_start, xa_end - READ_LEN)
            strand = rng.choice("+-")
            alternatives.append(f"{xa_contig},{strand}{xa_pos},{READ_LEN}M,{rng.randint(0, 4)}")
        made[0] += "\tXA:Z:" + ";".join(alternatives) + ";"
        rows += made
        for _ in range(2):
            alt_contig, alt_start, alt_end = pick_locus(rng, READ_LEN)
            alt_pos = rng.randint(alt_start, alt_end - READ_LEN)
            alt_seq = read_sequence(reference, alt_contig, alt_pos, f"{READ_LEN}M", rng)
            if not alt_seq:
                continue
            rows.append(record(name, FLAG_PAIRED | FLAG_READ1 | FLAG_SECONDARY,
                               alt_contig, alt_pos, 0, f"{READ_LEN}M", alt_seq,
                               "=", pos, 0, ("NM:i:2", "NH:i:3")))
            secondary += 1
    return rows, {"templates": n, "secondary": secondary,
                  "alignments_per_read": 3, "alternative_hits_per_read": 2}


def scenario_spliced(reference, rng, n=2000):
    """RNA N operators. Junction rendering and spliced layout."""
    cigars = ["80M5000N71M", "40M1200N111M", "100M300N51M",
              "60M800N40M2500N51M", "30M15000N121M"]
    rows = []
    for i in range(n):
        rows += pair(reference, rng, f"READ{i:08d}", cigar=cigars[i % len(cigars)],
                     gap=800, tags1=("NM:i:0", "NH:i:1"), tags2=("NM:i:0", "NH:i:1"))
    return rows, {"templates": n, "cigars": ",".join(cigars)}


# TP53's canonical transcript, ENST00000269305: its exons on V38, 1-based, in
# the order they lie on the genome.
TP53_EXONS = [(7_668_421, 7_669_690), (7_670_609, 7_670_715), (7_673_535, 7_673_608),
              (7_673_701, 7_673_837), (7_674_181, 7_674_290), (7_674_859, 7_674_971),
              (7_675_053, 7_675_236), (7_675_994, 7_676_272), (7_676_382, 7_676_403),
              (7_676_521, 7_676_622), (7_687_377, 7_687_490)]


def transcript_read(exons, offset, length):
    """Where a read `offset` bases into a spliced transcript lies on the genome:
    its 1-based start and its CIGAR, an N across each intron it crosses."""
    blocks = []
    for start, end in exons:
        size = end - start + 1
        if offset >= size:
            offset -= size
            continue
        take = min(size - offset, length)
        blocks.append((start + offset, take))
        length -= take
        offset = 0
        if length == 0:
            break
    if length > 0:
        return None
    cigar = f"{blocks[0][1]}M"
    for (before, taken), (start, take) in zip(blocks, blocks[1:]):
        cigar += f"{start - (before + taken)}N{take}M"
    return blocks[0][0], cigar


def scenario_transcripts(reference, rng, n=1500):
    """Pairs read off TP53's spliced transcript, a quarter of them skipping the
    exon at 7,673,701, so a sashimi plot has junctions of many reads and one
    of fewer."""
    rows = []
    skipping = TP53_EXONS[:3] + TP53_EXONS[4:]
    for i in range(n):
        exons = skipping if i % 4 == 0 else TP53_EXONS
        total = sum(end - start + 1 for start, end in exons)
        fragment = rng.randint(250, 450)
        offset = rng.randint(0, total - fragment)
        first = transcript_read(exons, offset, READ_LEN)
        second = transcript_read(exons, offset + fragment - READ_LEN, READ_LEN)
        if not first or not second:
            continue
        (at, cigar), (mate_at, mate_cigar) = first, second
        bases = read_sequence(reference, "chr17", at, cigar, rng)
        mate_bases = read_sequence(reference, "chr17", mate_at, mate_cigar, rng)
        if not bases or not mate_bases:
            continue
        name = f"READ{i:08d}"
        isize = mate_at + reference_span(mate_cigar) - at
        tags = ("NM:i:0", "NH:i:1")
        rows += [record(name, FLAG_PAIRED | FLAG_PROPER | FLAG_READ1 | FLAG_MREVERSE, "chr17", at, 60,
                        cigar, bases, "=", mate_at, isize, tags),
                 record(name, FLAG_PAIRED | FLAG_PROPER | FLAG_READ2 | FLAG_REVERSE, "chr17", mate_at, 60,
                        mate_cigar, mate_bases, "=", at, -isize, tags)]
    return rows, {"templates": n, "gene": "TP53", "skipped_exon": "7673701-7673837"}


def scenario_edge(reference, rng, n=500):
    """Boundaries a renderer gets wrong: contig start and end, MAPQ 0,
    duplicates, unmapped reads, half-mapped pairs, chrM."""
    rows = []
    counts = {"unmapped": 0, "mate_unmapped": 0, "mapq_zero": 0, "duplicate": 0,
              "at_contig_start": 0, "near_contig_end": 0, "on_chrM": 0}
    chrM_length = reference.length("chrM")

    for i in range(n):
        name = f"READ{i:08d}"
        kind = i % 7

        if kind == 0:
            made = pair(reference, rng, name, contig="chr1", pos=10_001)
            if made: counts["at_contig_start"] += 1
        elif kind == 1:
            end = reference.length("chr17")
            made = pair(reference, rng, name, contig="chr17", pos=end - 60_000)
            if made: counts["near_contig_end"] += 1
        elif kind == 2:
            made = pair(reference, rng, name, mapq=0)
            if made: counts["mapq_zero"] += 1
        elif kind == 3:
            made = pair(reference, rng, name, tags1=("NM:i:0",), tags2=("NM:i:0",))
            if made:
                for slot in (0, 1):
                    fields = made[slot].split("\t")
                    fields[1] = str(int(fields[1]) | FLAG_DUP)
                    made[slot] = "\t".join(fields)
                counts["duplicate"] += 1
        elif kind == 4:
            contig, start, end = pick_locus(rng, READ_LEN)
            pos = rng.randint(start, end - READ_LEN)
            seq = read_sequence(reference, contig, pos, f"{READ_LEN}M", rng)
            made = []
            if seq:
                made = [
                    record(name, FLAG_PAIRED | FLAG_READ1 | FLAG_MUNMAP, contig, pos,
                           60, f"{READ_LEN}M", seq, "=", pos, 0, ("NM:i:0",)),
                    record(name, FLAG_PAIRED | FLAG_READ2 | FLAG_UNMAP, contig, pos,
                           0, "*", seq, "=", pos, 0),
                ]
                counts["mate_unmapped"] += 1
                counts["unmapped"] += 1
        elif kind == 5:
            made = pair(reference, rng, name, contig="chrM",
                        pos=rng.randint(1, chrM_length - 600), gap=200)
            if made: counts["on_chrM"] += 1
        else:
            made = pair(reference, rng, name)
        rows += made

    notes = {"templates": n}
    notes.update(counts)
    return rows, notes


def scenario_pairs(reference, rng, n=3000):
    """Every pair orientation and insert-size class.

    The fixture for view-as-pairs, colour-by-insert-size and
    colour-by-pair-orientation. Each class is a distinct SV signature.
    """
    rows = []
    counts = {"normal_fr": 0, "large_insert": 0, "small_insert": 0,
              "orientation_rf": 0, "orientation_ff": 0, "orientation_rr": 0,
              "interchromosomal": 0}
    contig, start, end = "chr7", 55_019_017, 55_211_628     # EGFR

    for i in range(n):
        name = f"READ{i:08d}"
        pos = start + (i * 37) % (end - start - 20_000)
        kind = i % 8
        first = read_sequence(reference, contig, pos, f"{READ_LEN}M", rng)
        if not first:
            continue

        def emit(flag1, flag2, mate_contig, mate_pos, isize):
            second = read_sequence(reference, mate_contig, mate_pos, f"{READ_LEN}M", rng)
            if not second:
                return []
            return [
                record(name, flag1, contig, pos, 60, f"{READ_LEN}M", first,
                       "=" if mate_contig == contig else mate_contig, mate_pos, isize,
                       ("NM:i:0", f"HP:i:{1 + i % 2}", "PS:i:1000")),
                record(name, flag2, mate_contig, mate_pos, 60, f"{READ_LEN}M", second,
                       "=" if mate_contig == contig else contig, pos, -isize,
                       ("NM:i:0", f"HP:i:{1 + i % 2}", "PS:i:1000")),
            ]

        one = FLAG_PAIRED | FLAG_READ1
        two = FLAG_PAIRED | FLAG_READ2
        made = []

        if kind in (0, 1):
            made = emit(one | FLAG_PROPER | FLAG_MREVERSE, two | FLAG_PROPER | FLAG_REVERSE,
                        contig, pos + 300, 451)
            if made: counts["normal_fr"] += 1
        elif kind == 2:
            made = emit(one | FLAG_MREVERSE, two | FLAG_REVERSE, contig, pos + 9000, 9151)
            if made: counts["large_insert"] += 1
        elif kind == 3:
            made = emit(one | FLAG_MREVERSE, two | FLAG_REVERSE, contig, pos + 20, 171)
            if made: counts["small_insert"] += 1
        elif kind == 4:
            made = emit(one | FLAG_REVERSE, two | FLAG_MREVERSE, contig, pos + 400, 551)
            if made: counts["orientation_rf"] += 1
        elif kind == 5:
            made = emit(one, two, contig, pos + 400, 551)
            if made: counts["orientation_ff"] += 1
        elif kind == 6:
            made = emit(one | FLAG_REVERSE | FLAG_MREVERSE,
                        two | FLAG_REVERSE | FLAG_MREVERSE, contig, pos + 400, 551)
            if made: counts["orientation_rr"] += 1
        else:
            made = emit(one | FLAG_MREVERSE, two | FLAG_REVERSE,
                        "chr17", 7_670_000 + (i % 10_000), 0)
            if made: counts["interchromosomal"] += 1
        rows += made

    notes = {"templates": n, "gene": "EGFR", "tags": "HP,PS"}
    notes.update(counts)
    return rows, notes


def scenario_mismatches(reference, rng, n=4000):
    """Reads matching the reference exactly, apart from two seeded variant sites.

    Because every other base is real reference sequence, a mismatch tick that
    appears anywhere but these two positions is a rendering bug.
    """
    contig = "chr17"
    sites = [7_675_088, 7_675_210]              # inside TP53
    alt_fraction = 0.35

    # The alt allele is derived from the reference so it always differs.
    alleles = {}
    for site in sites:
        reference_base = reference.fetch(contig, site - 1, site)
        alleles[site] = next(base for base in "ACGT" if base != reference_base)

    rows = []
    alt_counts = {site: 0 for site in sites}
    reference_only = 0

    for i in range(n):
        name = f"READ{i:08d}"
        pos = rng.randint(sites[0] - 140, sites[0] + 60)
        bases = clean_sequence(reference, contig, pos, READ_LEN)
        if bases is None:
            continue
        bases = list(bases)

        mismatches = 0
        for site in sites:
            offset = site - pos
            if 0 <= offset < READ_LEN and rng.random() < alt_fraction:
                bases[offset] = alleles[site]
                mismatches += 1
                alt_counts[site] += 1
        if mismatches == 0:
            reference_only += 1

        mate_pos = pos + 300
        mate = clean_sequence(reference, contig, mate_pos, READ_LEN)
        if mate is None:
            continue
        rows.append(record(name, FLAG_PAIRED | FLAG_PROPER | FLAG_READ1 | FLAG_MREVERSE,
                           contig, pos, 60, f"{READ_LEN}M", "".join(bases),
                           "=", mate_pos, 451, (f"NM:i:{mismatches}",)))
        rows.append(record(name, FLAG_PAIRED | FLAG_PROPER | FLAG_READ2 | FLAG_REVERSE,
                           contig, mate_pos, 60, f"{READ_LEN}M", mate,
                           "=", pos, -451, ("NM:i:0",)))

    notes = {"templates": n, "gene": "TP53",
             "variant_sites": ",".join(
                 f"{contig}:{s}:{reference.fetch(contig, s - 1, s)}>{alleles[s]}" for s in sites),
             "reference_only_reads": reference_only}
    for site, count in alt_counts.items():
        notes[f"alt_reads_at_{site}"] = count
    return rows, notes


def scenario_aligner(reference, rng, variant, n=5000):
    """A matched pair of BAMs standing in for one sample through two aligners.

    Relative to A, B moves 10% of templates beyond 10 kb, zeroes MAPQ on another
    10%, omits 5%, and adds 5% that A never had. Those are the ground truth for
    the M5 set operations.
    """
    moved = dropped = missing = added = 0

    # A shared seed so the unchanged majority lands identically in both variants.
    shared = random.Random(20240917)
    layout = []
    for i in range(n):
        contig, start, end = shared.choice(ALIGNER_REGIONS)
        # Leave room for the 40 kb displacement without running past the window.
        layout.append((f"READ{i:08d}", contig, start, end,
                       shared.randint(start, end - 60_000), shared.random()))

    rows = []
    for name, contig, start, end, pos, roll in layout:
        if variant == "b" and roll < 0.05:
            missing += 1
            continue

        mapq, at = 60, pos
        if variant == "b" and 0.05 <= roll < 0.15:
            at = pos + 40_000
            moved += 1
        elif variant == "b" and 0.15 <= roll < 0.25:
            mapq = 0
            dropped += 1

        rows += pair(reference, rng, name, mapq=mapq, contig=contig, pos=at,
                     tags1=("NM:i:0", "NH:i:1"), tags2=("NM:i:0", "NH:i:1"))

    notes = {}
    if variant == "b":
        for i in range(n, n + n // 20):
            made = pair(reference, rng, f"READ{i:08d}", tags1=("NM:i:0",), tags2=("NM:i:0",))
            if made:
                rows += made
                added += 1
        notes.update(moved=moved, mapq_dropped=dropped, only_in_a=missing,
                     only_in_b=added, move_distance=40_000)
    notes["templates"] = n - missing + added
    return rows, notes


def scenario_grch37(reference, rng, n=1500):
    """Pairs over TP53 where GRCh37 has it, in a BAM whose header is GRCh37's."""
    contig, first, last = GRCH37_WINDOW
    rows = []
    for i in range(n):
        at = rng.randint(first + 1_000, last - 1_000 - 300 - READ_LEN)
        rows += pair(reference, rng, f"READ{i:08d}", contig=contig, pos=at,
                     tags1=("NM:i:0",), tags2=("NM:i:0",))
    return rows, {"templates": len(rows) // 2, "window": f"{contig}:{first + 1}-{last}"}


def scenario_ultima(reference, rng, n=400):
    """Single-end reads over TP53 carrying Ultima's per-base tp and t0, some with insertions; READ00000000 at
    chr17:7,673,001 holds 2 inserted bases after its 70th."""
    contig, start, end = "chr17", 7_670_000, 7_676_000
    rows = []
    for i in range(n):
        cigar = "70M2I79M" if i == 0 else rng.choice([f"{READ_LEN}M", "40M1I110M", "90M3I58M"])
        for _ in range(20):
            at = 7_673_001 if i == 0 else rng.randint(start, end - READ_LEN - 10)
            seq = read_sequence(reference, contig, at, cigar, rng)
            if seq:
                break
        else:
            continue
        tp = ",".join(str(rng.choice([0, 0, 0, 0, -1, 1])) for _ in seq)
        t0 = "".join(chr(33 + rng.choice([10, 20, 30, 40, 40, 40])) for _ in seq)
        fields = record(f"READ{i:08d}", FLAG_REVERSE if i % 2 else 0, contig, at, 60, cigar, seq,
                        tags=(f"tp:B:c,{tp}", f"t0:Z:{t0}")).split("\t")
        fields[10] = "".join(chr(33 + rng.choice([12, 25, 40, 40, 40])) for _ in seq)
        rows.append("\t".join(fields))
    return rows, {"reads": len(rows), "featured": "READ00000000 chr17:7673001 70M2I79M"}


def scenario_insertions(reference, rng, n=600):
    """Single-end reads over TP53 with insertions that recur where a column opens and one that does not.

    Before chr17:7,675,150 about half the reads insert TTAG, some of them only TT; before chr17:7,675,300 nearly
    every read inserts A, a few AA; READ00000000 alone inserts 6 bases before chr17:7,675,420, too few for a column.
    A few reads delete 6 bases across the first site.
    """
    contig, start, end = "chr17", 7_675_000, 7_675_450
    alleles = [(7_675_150, "TTAG", 0.45), (7_675_300, "A", 0.9)]
    rows = []
    for i in range(n):
        at = 7_675_380 if i == 0 else rng.randint(start, end)
        ops = []
        for site, inserted, share in alleles:
            if at < site < at + READ_LEN - 10 and rng.random() < share:
                if site == alleles[0][0] and rng.random() < 0.2:
                    inserted = inserted[:2]
                elif site == alleles[1][0] and rng.random() < 0.1:
                    inserted = inserted * 2
                ops.append((site, "I", inserted))
        if i == 0:
            ops.append((7_675_420, "I", "CCGTAA"))
        elif i % 25 == 0 and at < 7_675_146 and at + READ_LEN > 7_675_170:
            ops = [(7_675_147, "D", 6)]
        cigar, seq, position, left = [], [], at, READ_LEN
        for site, kind, what in sorted(ops):
            matched = site - position
            cigar.append(f"{matched}M")
            seq.append(clean_sequence(reference, contig, position, matched) or "")
            left -= matched
            if kind == "I":
                cigar.append(f"{len(what)}I")
                seq.append(what)
                left -= len(what)
                position = site
            else:
                cigar.append(f"{what}D")
                position = site + what
        cigar.append(f"{left}M")
        seq.append(clean_sequence(reference, contig, position, left) or "")
        sequence = "".join(seq)
        if len(sequence) != READ_LEN:
            continue
        rows.append(record(f"READ{i:08d}", FLAG_REVERSE if i % 2 else 0, contig, at, 60, "".join(cigar), sequence))
    return rows, {"reads": len(rows), "sites": "chr17:7675150:TTAG,chr17:7675300:A",
                  "featured": "READ00000000 chr17:7675420 6 bases alone"}


RUNS_FEATURED = [
    ("same_everywhere", 7_670_100),
    ("moved_40kb_in_b", 7_670_700),
    ("other_chromosome_in_b", 7_671_300),
    ("missing_from_b", 7_671_900),
    ("only_in_a", 7_672_500),
    ("only_in_b", 7_673_100),
    ("mapq0_in_b", 7_673_700),
    ("secondary_in_c", 7_674_300),
    ("split_in_c", 7_674_900),
    ("low_quality_bases", 7_675_500),
]

RUNS_MISMATCHES = [(20, 2), (45, 38), (70, 10), (95, 38), (120, 25), (140, 2)]


def illumina_qualities(rng, length):
    qualities = []
    for cycle in range(length):
        quality = 38 - max(0, cycle - 100) * 0.35 + rng.gauss(0, 1.5)
        if rng.random() < 0.02:
            quality -= rng.randint(10, 25)
        qualities.append(max(2, min(41, int(quality))))
    return qualities


def with_qualities(row, name):
    fields = row.split("\t")
    if fields[9] == "*":
        return row
    flag = int(fields[1])
    qualities = illumina_qualities(random.Random(f"{name}/{2 if flag & FLAG_READ2 else 1}"), READ_LEN)
    if "H" in fields[5]:
        qualities = qualities[READ_LEN - len(fields[9]):]
    if flag & FLAG_REVERSE:
        qualities.reverse()
    fields[10] = "".join(chr(q + 33) for q in qualities[:len(fields[9])])
    return "\t".join(fields)


def scenario_runs(reference, rng, run, background=200):
    shared = random.Random(20261009)
    rows = []
    for i in range(background):
        rows += pair(reference, rng, f"READ{i:08d}", contig="chr17",
                     pos=shared.randint(7_668_500, 7_687_000),
                     tags1=("NM:i:0", "NH:i:1"), tags2=("NM:i:0", "NH:i:1"))
    rows = [with_qualities(row, row.split("\t")[0]) for row in rows]

    def placed(name, contig, pos, mapq=60, tags1=("NM:i:0", "NH:i:1")):
        made = pair(reference, rng, name, mapq=mapq, contig=contig, pos=pos,
                    tags1=tags1, tags2=("NM:i:0", "NH:i:1"))
        if not made:
            sys.exit(f"{name}: the reference is masked at {contig}:{pos}")
        return made

    featured = []
    for name, pos in RUNS_FEATURED:
        contig = "chr17"
        if (name == "missing_from_b" and run == "b") or (name == "only_in_a" and run != "a") \
                or (name == "only_in_b" and run != "b"):
            continue
        if name == "moved_40kb_in_b" and run == "b":
            pos += 40_000
        if name == "other_chromosome_in_b" and run == "b":
            contig, pos = "chr7", 55_100_000
        featured.append(f"{name}@{contig}:{pos}")

        if name == "split_in_c" and run == "c":
            kept = clean_sequence(reference, "chr17", pos, 100)
            clipped = clean_sequence(reference, "chr7", 55_150_000, 51)
            mate_at = pos + 300
            mate = clean_sequence(reference, "chr17", mate_at, READ_LEN)
            if not (kept and clipped and mate):
                sys.exit(f"{name}: the reference is masked")
            isize = 300 + READ_LEN
            made = [
                record(name, FLAG_PAIRED | FLAG_PROPER | FLAG_READ1 | FLAG_MREVERSE, "chr17", pos, 60,
                       "100M51S", kept + clipped, "=", mate_at, isize,
                       ("NM:i:0", "SA:Z:chr7,55150000,+,100S51M,60,0;")),
                record(name, FLAG_PAIRED | FLAG_READ1 | FLAG_SUPPLEMENTARY | FLAG_MREVERSE, "chr7", 55_150_000, 60,
                       "100H51M", clipped, "chr17", mate_at, 0,
                       ("NM:i:0", f"SA:Z:chr17,{pos},+,100M51S,60,0;")),
                record(name, FLAG_PAIRED | FLAG_PROPER | FLAG_READ2 | FLAG_REVERSE, "chr17", mate_at, 60,
                       f"{READ_LEN}M", mate, "=", pos, -isize, ("NM:i:0",)),
            ]
            featured[-1] += "+chr7:55150000"
            rows += [with_qualities(row, name) for row in made]
            continue

        if name == "secondary_in_c" and run == "c":
            made = placed(name, contig, pos, tags1=("NM:i:0", "NH:i:2", "HI:i:1"))
            elsewhere = clean_sequence(reference, "chr12", 25_210_000, READ_LEN)
            if not elsewhere:
                sys.exit(f"{name}: the reference is masked at chr12:25210000")
            made.append(record(name, FLAG_PAIRED | FLAG_READ1 | FLAG_SECONDARY | FLAG_MREVERSE, "chr12", 25_210_000, 0,
                               f"{READ_LEN}M", elsewhere, "chr17", pos + 300, 0, ("NM:i:0", "NH:i:2", "HI:i:2")))
            featured[-1] += "+chr12:25210000"
            rows += [with_qualities(row, name) for row in made]
            continue

        made = placed(name, contig, pos, mapq=0 if name == "mapq0_in_b" and run == "b" else 60)
        made = [with_qualities(row, name) for row in made]
        if name == "low_quality_bases":
            fields = made[0].split("\t")
            bases, qualities = list(fields[9]), list(fields[10])
            for offset, quality in RUNS_MISMATCHES:
                bases[offset] = {"A": "C", "C": "G", "G": "T", "T": "A"}.get(bases[offset], "A")
                qualities[offset] = chr(quality + 33)
            fields[9], fields[10] = "".join(bases), "".join(qualities)
            fields[11:] = ["RG:Z:CLAUDETESTSAMPLE1", f"NM:i:{len(RUNS_MISMATCHES)}", "NH:i:1"]
            made[0] = "\t".join(fields)
        rows += made

    return rows, {"run": run, "featured": ",".join(featured), "background_templates": background}


SCENARIOS = {
    "baseline": (scenario_baseline, 11, "Clean pairs across real gene loci"),
    "split_sv": (scenario_split_sv, 12, "Cross-locus supplementaries with SA tags"),
    "deep_pileup": (scenario_deep_pileup, 13, "20k templates in 500 bp of TP53"),
    "indels": (scenario_indels, 14, "Insertions and deletions"),
    "softclip": (scenario_softclip, 15, "Heavy soft clipping"),
    "multimap": (scenario_multimap, 16, "Secondary alignments, index-only resolution"),
    "spliced": (scenario_spliced, 17, "RNA N operators and junctions"),
    "edge": (scenario_edge, 18, "Boundaries: contig start and end, MAPQ 0, dup, unmapped"),
    "pairs": (scenario_pairs, 21, "Every pair orientation and insert-size class, in EGFR"),
    "mismatches": (scenario_mismatches, 22, "Reference-exact reads with two seeded TP53 variants"),
    "aligner_a": (lambda ref, rng: scenario_aligner(ref, rng, "a"), 19, "Aligner A of a matched pair"),
    "aligner_b": (lambda ref, rng: scenario_aligner(ref, rng, "b"), 20, "Aligner B of a matched pair"),
    "runs_a": (lambda ref, rng: scenario_runs(ref, rng, "a"), 23, "Run A of three of the same reads, each named for how the runs differ"),
    "runs_b": (lambda ref, rng: scenario_runs(ref, rng, "b"), 24, "Run B of three of the same reads, each named for how the runs differ"),
    "runs_c": (lambda ref, rng: scenario_runs(ref, rng, "c"), 25, "Run C of three of the same reads, each named for how the runs differ"),
    "insertions": (scenario_insertions, 28, "Single-end reads over TP53 with recurring insertions, and one alone"),
    "ultima": (scenario_ultima, 27, "Single-end reads with Ultima's tp and t0, some with insertions"),
    "transcripts": (scenario_transcripts, 29, "Pairs read off TP53's spliced transcript, a quarter skipping an exon"),
    "grch37": (scenario_grch37, 26, "Pairs over TP53 in GRCh37, contigs named 1 to MT; --hg19-fasta writes its reference"),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scenario", choices=sorted(SCENARIOS))
    parser.add_argument("--reference", default=DEFAULT_REFERENCE,
                        help="reference FASTA, or set REX_REFERENCE")
    parser.add_argument("--notes", action="store_true",
                        help="write key=value notes to stderr instead of SAM to stdout")
    parser.add_argument("--hg19-fasta", metavar="PATH",
                        help="grch37 only: write the hg19-named FASTA its reads match, instead of SAM")
    args = parser.parse_args()

    if not os.path.exists(args.reference + ".fai"):
        sys.exit(f"no .fai beside {args.reference}, run: samtools faidx {args.reference}")

    reference = FastaIndex(args.reference)
    if args.scenario == "grch37":
        reference = Grch37Genome(reference)
        if args.hg19_fasta:
            reference.write_hg19_fasta(args.hg19_fasta)
            return
    builder, seed, description = SCENARIOS[args.scenario]
    rows, notes = builder(reference, random.Random(seed))

    if args.notes:
        print(f"description={description}", file=sys.stderr)
        print(f"records={len(rows)}", file=sys.stderr)
        print(f"reference={os.path.basename(args.reference)}", file=sys.stderr)
        for key, value in notes.items():
            print(f"{key}={value}", file=sys.stderr)
        return

    print("\n".join(header_lines(reference)))
    print("\n".join(rows))


if __name__ == "__main__":
    main()
