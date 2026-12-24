import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtemp, writeFile, rm } from 'node:fs/promises';
import { readFileSync, copyFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import pathModule from 'node:path';
import { NativeEngine } from '../server.mjs';
import { decodeWindow } from '../build/data.js';

// The engine behind the side panels, over the synthetic fixture and small made-up files: no real data, no network.
const fixture = process.env.REX_WEB_FIXTURE, reference = fixture?.replace(/\.bam$/, '.fa');
const skip = !fixture;
const engineFor = () => new NativeEngine(process.env.REX_ENGINE, { env: { ...process.env, REX_WEB_REFERENCE: reference } });
const decoded = async (engine, input) => { const { result } = await engine.request(input); return decodeWindow(result.buffer.slice(result.byteOffset, result.byteOffset + result.length), input.rows); };
const window = { method: 'window', path: fixture, rows: 2000, width: 1200, unmapped: false, rules: { filter: { hideDuplicates: false } } };
const scratch = async t => { const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-panels-')); t.after(() => rm(directory, { recursive: true, force: true })); return directory; };
const samtools = (...args) => execFileSync('samtools', args, { encoding: 'utf8' });
const has = name => { try { execFileSync('/usr/bin/which', [name], { stdio: 'ignore' }); return true; } catch { return false; } };

test('an SV caller’s VCF is joined into events by their mates, listed and drawn on its track', { skip }, async t => {
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  const vcf = pathModule.join(directory, 'made_up_sv.vcf');
  await writeFile(vcf, ['##fileformat=VCFv4.2', '##INFO=<ID=SVTYPE,Number=1,Type=String,Description="Type">', '##INFO=<ID=MATEID,Number=.,Type=String,Description="Mate">',
    '##contig=<ID=chr1,length=30000>', '#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO',
    'chr1\t2000\tdelo\tA\tA[chr1:3000[\t500\tPASS\tSVTYPE=DEL;MATEID=delh', 'chr1\t3000\tdelh\tT\t]chr1:2000]T\t500\tPASS\tSVTYPE=DEL;MATEID=delo',
    'chr1\t5000\tsgl\tG\tG.\t20\tlowQual\tSVTYPE=SGL', ''].join('\n'));
  const { result } = await engine.request({ method: 'structural-variants', path: vcf });
  assert.equal(result.structural, true); assert.equal(result.count, 2);
  const deletion = result.variants.find(variant => variant.kind === 'DEL');
  assert.equal(deletion.label, 'DEL 1,000 bp'); assert.equal(deletion.start.edge, 2000); assert.equal(deletion.end.edge, 2999);
  const drawn = (await engine.request({ method: 'track', path: vcf, contig: 'chr1', start: 0, end: 10000 })).result;
  assert.deepEqual(drawn.map(variant => [variant.kind, variant.pass, variant.structural]), [['DEL', true, deletion.key], ['BND', false, result.variants.find(variant => variant.id === 'sgl').key]]);
});

test('a table is staged with the layout its headings suggest, drawn as laid out, and its rows read back', { skip }, async t => {
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  const table = pathModule.join(directory, 'junctions.tsv'), bed = pathModule.join(directory, 'peaks.bed');
  await writeFile(table, 'chromosome\tposition\tname\tsupport\nchr1\t1500\tjA\t4\nchr1\t2500\tjB\t9\n');
  await writeFile(bed, 'chr1\t999\t1100\tpeak1\nchr2\t10\t20\tpeak2\n');
  const staged = (await engine.request({ method: 'table', path: table })).result;
  assert.deepEqual(staged.columns, ['chromosome', 'position', 'name', 'support']); assert.equal(staged.rows, 2);
  assert.deepEqual(staged.guess, { contig: 0, start: 1, end: null, label: 2, zeroBased: false });
  // Labelled by the support column, as a column picker can choose.
  const features = (await engine.request({ method: 'track', path: table, contig: 'chr1', start: 0, end: 5000, layout: { ...staged.guess, label: 3 } })).result;
  assert.deepEqual(features.map(feature => [feature.start, feature.label, feature.point]), [[1499, '4', true], [2499, '9', true]]);
  const row = (await engine.request({ method: 'feature-row', path: table, row: features[1].row })).result;
  assert.deepEqual(row, [['chromosome', 'chr1'], ['position', '2500'], ['name', 'jB'], ['support', '9']]);
  const peaks = (await engine.request({ method: 'track', path: bed, contig: 'chr1', start: 0, end: 5000 })).result;
  assert.deepEqual(peaks.map(feature => [feature.start, feature.end, feature.point]), [[999, 1100, false]]);
});

test('fusions are read, and the fragments reaching both breakends found once both halves hold them', { skip }, async t => {
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  const file = pathModule.join(directory, 'made_up.fusions.tsv');
  await writeFile(file, 'GeneNameUp\tGeneNameDown\tChrUp\tChrDown\tPosUp\tPosDown\tOrientUp\tOrientDown\tSplitFrags\tRealignedFrags\tDiscordantFrags\tTotalFragments\tFilter\n'
    + 'GENEA\tGENEB\tchr1\tchr1\t1500\t1800\t1\t-1\t4\t1\t2\t7\tPASS\n');
  const fusions = (await engine.request({ method: 'fusions', path: file })).result;
  assert.equal(fusions.length, 1); assert.equal(fusions[0].up.edge, 1500); assert.equal(fusions[0].down.edge, 1799); assert.equal(fusions[0].total, 7);
  const support = { method: 'fusion-support', path: fixture, sourceID: 'f', upContig: 'chr1', upEdge: 1500, downContig: 'chr1', downEdge: 1799 };
  assert.equal((await engine.request(support)).result, null, 'nothing is found before both halves hold their reads');
  await decoded(engine, { ...window, sourceID: 'f', pane: 'main', contig: 'chr1', start: 1000, end: 2000 });
  await decoded(engine, { ...window, sourceID: 'f', pane: 'compare', contig: 'chr1', start: 1300, end: 2300 });
  const found = (await engine.request(support)).result;
  const names = region => new Set(samtools('view', '-F', '4', fixture, region).trim().split('\n').map(line => line.split('\t')[0]));
  const left = names('chr1:1001-2000'), right = names('chr1:1301-2300');
  assert.equal(found.count, [...left].filter(name => right.has(name)).length);
  assert.equal(found.hashes.length, found.count); assert.ok(found.hashes.every(hash => /^[0-9a-f]{16}$/.test(hash)));
});

test('coverage comes from the index per chromosome, and over the view at the depths asked for', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const { bars } = (await engine.request({ method: 'coverage', path: fixture })).result;
  const indexed = Object.fromEntries(samtools('idxstats', fixture).trim().split('\n').map(line => line.split('\t')).map(([name, , mapped]) => [name, Number(mapped)]));
  for (const bar of bars.filter(bar => bar.kind === 'chromosome')) assert.equal(bar.reads, indexed[bar.name]);
  assert.equal(bars.at(-1).name, 'Unmapped');
  await decoded(engine, { ...window, sourceID: 'c', pane: 'main', contig: 'chr1', start: 1000, end: 4000 });
  const view = (await engine.request({ method: 'coverage-view', path: fixture, sourceID: 'c', pane: 'main', contig: 'chr1', start: 1500, end: 2500, thresholds: [1, 5], columns: 100 })).result;
  assert.deepEqual(view.depth.atLeast.map(([threshold]) => threshold), [1, 5]); assert.ok(view.depth.mean > 0); assert.equal(view.profile.length, 100);
  // A gene's span in view, from the same window, as the Coverage panel's gene card measures it.
  const gene = (await engine.request({ method: 'coverage-view', path: fixture, sourceID: 'c', pane: 'main', contig: 'chr1', start: 1500, end: 2500, thresholds: [1, 5], columns: 100, gene: [1800, 2100] })).result.gene;
  const alone = (await engine.request({ method: 'coverage-view', path: fixture, sourceID: 'c', pane: 'main', contig: 'chr1', start: 1800, end: 2100, thresholds: [1, 5], columns: 100 })).result.depth;
  assert.deepEqual(gene, alone); assert.equal(gene.bases, 300); assert.equal(view.gene, null, 'none without a gene asked for');
  const exons = (await engine.request({ method: 'exon-depths', path: fixture, contig: 'chr1', exons: [[1, 1501, 1600], [2, 20001, 20100]], atLeast: 5, rules: { filter: {} } })).result;
  assert.deepEqual(exons.map(exon => exon.rank), [1, 2]); assert.ok(exons[0].mean > 0 && exons[0].atLeast > 0 && exons[0].atLeast <= 1);
});

test('names are read for records picked by hash, place and flag', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const data = await decoded(engine, { ...window, sourceID: 'n', contig: 'chr1', start: 1000, end: 1500 }), c = data.columns;
  const picks = [0, 1, 2].map(i => [c.hash[i], c.start[i], c.flag[i], c.cigarHash[i]]);
  // One that is not there has no name, and the others keep their places.
  const names = (await engine.request({ method: 'names', path: fixture, contig: 'chr1', picks: [picks[0], ['0123456789abcdef', 1200, 0, 0], ...picks.slice(1)] })).result;
  assert.equal(names[1], null);
  for (const [at, [hash, position, flag, cigarHash]] of [[0, picks[0]], [2, picks[1]], [3, picks[2]]]) {
    const read = (await engine.request({ method: 'read', path: fixture, contig: 'chr1', position, hash, flag, cigarHash })).result;
    assert.equal(names[at].name, read.name);
    assert.deepEqual(names[at].mate, flag & 8 ? null : [read.mateContig, read.matePosition], 'and where its mate aligns');
  }
});

test('export writes the columns and tags chosen, replaces a file only when told, and never a source', { skip }, async t => {
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  const output = pathModule.join(directory, 'reads.tsv');
  const input = { method: 'export', path: fixture, contig: 'chr1', start: 1500, end: 1600, format: 'tsv', output, columns: ['read_name', 'position'], tags: ['NM'], rules: { filter: { hideDuplicates: false } }, protecting: [fixture] };
  const written = (await engine.request(input)).result;
  const lines = execFileSync('cat', [output], { encoding: 'utf8' }).trim().split('\n');
  assert.equal(lines[0], 'read_name\tposition\ttag_NM'); assert.equal(lines.length - 1, written.records); assert.ok(written.records > 0);
  await assert.rejects(engine.request(input), /already exists/);
  assert.equal((await engine.request({ ...input, replace: true })).result.records, written.records);
  // A source is never written over, whatever is said.
  await assert.rejects(engine.request({ ...input, format: 'bam', output: fixture.replace(/\.bam$/, ''), replace: true }));
  // Nor a file named as the original of a copy chosen in the browser, whose folder the page never learns.
  await assert.rejects(engine.request({ ...input, replace: true, protectingNames: ['reads.tsv'] }), /name of a file open here/);
  const preview = (await engine.request({ ...input, method: 'export-preview', rules: { filter: { hideDuplicates: true } }, output: pathModule.join(directory, 'reads.bam') })).result;
  assert.match(preview.samtools, /-F 0x400/); assert.equal(preview.header, 'read_name\tposition\ttag_NM');
  assert.ok((await engine.request({ ...input, method: 'export-tags' })).result.includes('NM'));
});

test('a slice takes several regions, each read with its mate', { skip }, async t => {
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  const output = pathModule.join(directory, 'slice.bam');
  const sliced = (await engine.request({ method: 'slice', path: fixture, contig: 'chr1', start: 0, end: 1, regions: 'chr1:1,001-1,200; chr2 1001 1200', output, protecting: [fixture] })).result;
  assert.ok(sliced.records > 0);
  const stats = Object.fromEntries(samtools('idxstats', output).trim().split('\n').map(line => line.split('\t')).map(([name, , mapped]) => [name, Number(mapped)]));
  assert.ok(stats.chr1 > 0 && stats.chr2 > 0);
});

test('realignment runs minimap2 over the reads picked and gives each piece a verdict', { skip: skip || !has('minimap2') }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const data = await decoded(engine, { ...window, sourceID: 'r', contig: 'chr1', start: 2000, end: 2200 }), c = data.columns;
  const picks = Array.from({ length: Math.min(20, c.start.length) }, (_, i) => ['chr1', c.hash[i], c.start[i], c.flag[i], c.cigarHash[i]]);
  const run = (await engine.request({ method: 'realign', bams: [{ path: fixture, picks }], tool: 'minimap2', references: [reference], sources: ['Full read'], minimumLength: 20,
    reporting: { allAlignments: false, xaHitLimit: 50, xaHitLimitLowScore: 200, maxSeedOccurrence: 500, minimumScore: 30, expandTags: true } })).result;
  assert.equal(run.failures.length, 0); assert.ok(run.outcomes.length > 0);
  assert.ok(run.outcomes.every(outcome => /^[0-9a-f]{16}$/.test(outcome.hash) && outcome.verdict));
  assert.ok(run.outcomes.some(outcome => outcome.verdict === 'Nearby'), 'reads realign where they sit');
});

test('the Fusions table shows each end\'s junction type as JUNC UP and JUNC DOWN, picked from as SV is, and a fusion\'s card names it', { skip }, async t => {
  const { fusionColumns, fusionEnd } = await import('../build/fusions.js');
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  const file = pathModule.join(directory, 'made_up.pass_fusions.tsv');
  await writeFile(file, 'GeneNameUp\tGeneNameDown\tChrUp\tChrDown\tPosUp\tPosDown\tOrientUp\tOrientDown\tJuncTypeUp\tJuncTypeDown\tSplitFrags\tRealignedFrags\tDiscordantFrags\tTotalFragments\tFilter\n'
    + 'GENEA\tGENEB\tchr1\tchr1\t1500\t1800\t1\t-1\tKNOWN\tCANONICAL\t4\t1\t2\t7\tPASS\n');
  const [fusion] = (await engine.request({ method: 'fusions', path: file })).result;
  const columns = fusionColumns(), column = key => columns.find(candidate => candidate.key === key);
  assert.deepEqual(columns.map(candidate => candidate.key).slice(6, 8), ['JUNC UP', 'JUNC DOWN'], 'after the counts, as the desktop has them');
  assert.equal(column('JUNC UP').value(fusion), 'KNOWN'); assert.equal(column('JUNC DOWN').value(fusion), 'CANONICAL');
  assert.ok(column('JUNC UP').showOnly && column('JUNC DOWN').showOnly);
  assert.match(fusionEnd('Up', fusion.up, 5), /junction KNOWN · orientation 1/, 'named, where KNOWN alone read as the fusion\'s known type');
});

test('an aligner index is picked by any of its files, listed in Settings with its size, and BWA alone runs with it', { skip: skip || !has('bwa') }, async t => {
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  // A made-up genome under a name of its own, indexed with bwa beside it.
  const genome = pathModule.join(directory, 'made_up_genome.fa');
  copyFileSync(reference, genome);
  execFileSync('samtools', ['faidx', genome]); execFileSync('bwa', ['index', genome], { stdio: 'ignore' });
  const picked = (await engine.request({ method: 'pick-index', file: genome + '.bwt' })).result;
  assert.deepEqual([picked.prefix, picked.tool, picked.name], [genome, 'bwa', 'made_up_genome.fa']);
  await assert.rejects(engine.request({ method: 'pick-index', file: reference }), /No whole bwa-mem2 or bwa index/);
  await engine.request({ method: 'configure', pickedIndexes: [picked] });
  const listed = (await engine.request({ method: 'aligner-indexes', references: [] })).result;
  const entry = listed.entries.find(candidate => candidate.prefix === genome);
  assert.equal(entry.place, 'picked in Settings'); assert.ok(entry.bytes > 0);
  const sequence = readFileSync(reference, 'utf8').split('\n')[1].slice(5000, 5100);
  const run = (await engine.request({ method: 'tars', route: 'bwa', name: 'made_up', sequence, references: [] })).result;
  assert.equal(run.aligner, 'bwa', 'bwa where only bwa\'s index is whole'); assert.equal(run.index.place, 'picked in Settings');
  assert.match(run.report, /chr1/);
});

test('the Read pane’s Realign card runs bwa at its Min score with a seed that short, and with Use mate pairs the read with its mate, the insert size from the pairs in view', { skip: skip || !has('bwa') }, async t => {
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  // The fixture's own genome under a name of its own, indexed with bwa beside it.
  const genome = pathModule.join(directory, 'made_up_genome.fa');
  copyFileSync(reference, genome);
  execFileSync('samtools', ['faidx', genome]); execFileSync('bwa', ['index', genome], { stdio: 'ignore' });
  const c = (await decoded(engine, { ...window, sourceID: 'realign-source', contig: 'chr1', start: 1000, end: 4000 })).columns;
  // A primary read of a proper pair.
  const i = [...c.flag.keys()].find(index => (c.flag[index] & 0x2) && !(c.flag[index] & 0x900));
  const read = { method: 'realign-read', path: fixture, sourceID: 'realign-source', contig: 'chr1', position: c.start[i], hash: c.hash[i], flag: c.flag[i],
    tool: 'bwa', reference: genome, piece: 'Full read', arguments: '', reporting: {} };
  const scored = (await engine.request({ ...read, minimumScore: 20 })).result;
  assert.match(scored.command, /-T 20/); assert.match(scored.command, /-k 15/, 'a seed five shorter than the score');
  assert.doesNotMatch((await engine.request(read)).result.command, /-k /, 'without a Min score, bwa seeds as its own');
  const paired = (await engine.request({ ...read, minimumScore: 20, withMate: true })).result;
  assert.match(paired.command, / -p /); assert.match(paired.command, /-I \d+,\d+/, 'the insert size from the proper pairs in view');
  assert.ok(paired.hits.length >= 1);
  await assert.rejects(engine.request({ ...read, piece: 'Left clip', withMate: true }), /choose Full read/);
  await assert.rejects(engine.request({ ...read, withMate: true, sourceID: 'no-such-view' }), /Too few proper pairs in view/);
  // minimap2 places a read alone, its scoring its own.
  if (has('minimap2')) assert.doesNotMatch((await engine.request({ ...read, tool: 'minimap2', reference, minimumScore: 20, withMate: true })).result.command, /-k 15| -p /);
});

test('the words a screenshot covers are a file’s name, a read group’s, and what looks like a sample ID, an address or a path', { skip: skip || !has('samtools') }, async t => {
  const directory = await scratch(t), engine = engineFor(); t.after(() => engine.close());
  const bam = pathModule.join(directory, 'reads_of_one.bam');
  await writeFile(bam + '.sam', `@SQ\tSN:chr1\tLN:30000\n@RG\tID:lane_of_one\tSM:someone\nr1\t0\tchr1\t101\t60\t4M\t*\t0\t0\tACGT\tIIII\tRG:Z:lane_of_one\n`);
  samtools('view', '-b', '-o', bam, bam + '.sam'); samtools('index', bam);
  const covered = ['lane_of_one', 'someone, exon 3', 'reads_of_one', 'made_up_calls', 'S1234567T', 'could not read gs://bucket/genome.fa', '/tmp/made_up/genome.fa'];
  const texts = ['exon 3', 'TP53', ...covered, 'DEL 1,200 bp', 'Loading features…'];
  const { result } = await engine.request({ method: 'cover', texts, bams: [{ path: bam }], paths: ['/data/made_up_calls.tsv'] });
  assert.deepEqual(texts.filter((_, i) => result[i]), covered);
});
