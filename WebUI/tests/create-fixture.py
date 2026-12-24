#!/usr/bin/env python3
"""Generate a deterministic, entirely synthetic BAM + FASTA for web regressions."""
import argparse
import hashlib
import json
from pathlib import Path
import random
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument('directory', type=Path)
parser.add_argument('--seed', type=int, default=104729)
parser.add_argument('--pairs', type=int, default=2500)
parser.add_argument('--span', type=int, default=0, help='Repeat positions within this many bases for a deep pileup')
args = parser.parse_args()
if args.pairs < 1 or args.span < 0 or (args.span == 0 and args.pairs > 4000) or args.span > 28000:
    parser.error('Use --span between 1 and 28000 for more than 4000 pairs')
args.directory.mkdir(parents=True, exist_ok=True)
rng = random.Random(args.seed)
reference = {contig: ''.join(rng.choice('ACGT') for _ in range(30000)) for contig in ['chr1', 'chr2']}
fasta = args.directory / 'synthetic.fa'
fasta.write_text(''.join(f'>{name}\n{bases}\n' for name, bases in reference.items()))
subprocess.run(['samtools', 'faidx', str(fasta)], check=True)
sam = args.directory / 'synthetic.sam'
rows = ['@HD\tVN:1.6\tSO:unsorted', '@SQ\tSN:chr1\tLN:30000', '@SQ\tSN:chr2\tLN:30000']
for i in range(args.pairs):
    pos = 1000 + (i * 7 % args.span if args.span else i * 7)
    name = f'SYNTHETIC_{i:06d}'
    cigar = '15S85M' if i % 13 == 0 else '60M5I35M' if i % 17 == 0 else '50M5D50M' if i % 19 == 0 else '100M'
    sequence = reference['chr1'][pos - 1:pos + 99]
    flag = 73 if i % 40 == 0 else 99
    if i % 23 == 0: flag |= 1024
    rows.append('\t'.join(map(str, [name, flag, 'chr1', pos, i % 61, cigar, '=', pos + 220, 320, sequence, 'I' * 100, 'NM:i:1'])))
    if i % 40 == 0:
        rows.append('\t'.join(map(str, [name, 133, 'chr1', pos, 0, '*', '=', pos, 0, 'N' * 100, '!' * 100])))
    else:
        rows.append('\t'.join(map(str, [name, 147, 'chr1', pos + 220, 60, '100M', '=', pos, -320, reference['chr1'][pos + 219:pos + 319], 'I' * 100])))
    if i % 101 == 0:
        rows.append('\t'.join(map(str, [name, 2145, 'chr2', pos, 50, '50S50M', 'chr1', pos + 220, 0, sequence, 'I' * 100])))
sam.write_text('\n'.join(rows) + '\n')
bam = args.directory / 'synthetic.bam'
subprocess.run(['samtools', 'sort', '--no-PG', '-o', str(bam), str(sam)], check=True)
subprocess.run(['samtools', 'index', str(bam)], check=True)
manifest = {'seed': args.seed, 'pairs': args.pairs, 'span': args.span, 'records': len(rows) - 3, 'samSHA256': hashlib.sha256(sam.read_bytes()).hexdigest(), 'locus': 'chr1:1001-4000'}
(args.directory / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
print(json.dumps({'bam': str(bam), 'reference': str(fasta), **manifest}))
