import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import http from 'node:http';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { mkdtemp, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import pathModule from 'node:path';
import { NativeEngine } from '../server.mjs';
import { decodeWindow, hitRead, cursorPositionAt, MARK_IN_CLIP } from '../build/data.js';
import { readCardBase } from '../build/readcard.js';
import { readPointAt } from '../build/readpane.js';
import { drawReads } from '../build/render.js';

const fixture = process.env.REX_WEB_FIXTURE, reference = fixture?.replace(/\.bam$/, '.fa');
const skip = !fixture;
// The locked reference is the synthetic one here, so no test reaches the network.
const engineFor = (env = {}) => new NativeEngine(process.env.REX_ENGINE, { env: { ...process.env, REX_WEB_REFERENCE: reference, ...env } });
const decoded = async (engine, input) => { const { result } = await engine.request(input); return decodeWindow(result.buffer.slice(result.byteOffset, result.byteOffset + result.length), input.rows); };
const columns = data => JSON.stringify(data.columns, (key, value) => ArrayBuffer.isView(value) ? Array.from(value) : value);

test('a read of the view stopped as the engine reads it answers Stopped, and the next read of it is whole', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  // Idle, a stop for no request under way is taken and answers nothing: the next request is answered as ever.
  engine.start(); engine.child.stdin.write(JSON.stringify({ method: 'stop', target: 41, id: 999 }) + '\n');
  assert.equal((await engine.request({ method: 'capabilities' })).result.engine, 'GBCore');
  const input = { method: 'window', path: fixture, sourceID: 'stopped-source', contig: 'chr1', start: 1000, end: 4000, rows: 1000, width: 1200, unmapped: false, rules: { filter: { hideDuplicates: false } } };
  const stop = new AbortController(), stopped = engine.requestRaw(input, undefined, stop.signal);
  stop.abort();
  await assert.rejects(stopped, /^Error: Stopped$/);
  const whole = await decoded(engine, input);
  assert.equal(whole.count, Number(execFileSync('samtools', ['view', '-c', '-F', '4', fixture, 'chr1:1001-4000'], { encoding: 'utf8' }).trim()));
});

test('the region box read by the engine forgives slips with the colon and with spaces', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  for (const text of ['chr1:1001-2000', 'chr1;1001-2000', 'chr 1 : 1,001 - 2,000', 'chr1 1001 2000', 'chr1:1001:2000']) {
    assert.deepEqual((await engine.request({ method: 'locus', path: fixture, text })).result, { contig: 'chr1', start: 1000, end: 2000 }, JSON.stringify(text));
  }
  assert.equal((await engine.request({ method: 'locus', path: fixture, text: 'TP53' })).result, null, 'a gene is still left to the gene lookup');
});

test('every insertion site is sent for the faint marks of a view narrow enough for them, and only then', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const input = { method: 'window', path: fixture, sourceID: 'marks-source', contig: 'chr1', start: 1000, end: 4000, rows: 100, width: 1200, rules: {} };
  const wide = await decoded(engine, input), narrow = await decoded(engine, { ...input, insertionMarks: true });
  assert.equal(wide.otherInsertions, undefined);
  const sites = list => list.filter((_, at) => at % 2 === 0);
  // The two lists split every site between them by the cut-off, the dark ones the same as before.
  assert.deepEqual(narrow.insertions, wide.insertions);
  assert.ok(Array.isArray(narrow.otherInsertions) && narrow.otherInsertions.length > 0 && narrow.otherInsertions.length % 2 === 0);
  assert.equal(sites(narrow.otherInsertions).filter(site => sites(narrow.insertions).includes(site)).length, 0);
  const everySite = await decoded(engine, { ...input, insertionMarks: true, insertionReads: 1, insertionPercent: 0 });
  assert.deepEqual(sites(everySite.insertions), [...sites(narrow.insertions), ...sites(narrow.otherInsertions)].sort((a, b) => a - b));
});

test('windows match samtools counts, are repeatable, and give back the read they show', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const open = (await engine.request({ method: 'open', path: fixture })).result;
  assert.equal(open.contigs[0].name, 'chr1');
  assert.equal(open.reference, reference);
  const input = { method: 'window', path: fixture, sourceID: 'fixed-source', contig: 'chr1', start: 1000, end: 4000, rows: 1000, width: 1200, unmapped: false, rules: { filter: { hideDuplicates: false } } };
  const first = await decoded(engine, input), second = await decoded(engine, { ...input, profile: true });
  const digest = data => createHash('sha256').update(columns(data) + JSON.stringify([...data.coverage]) + data.rows).digest('hex');
  assert.equal(digest(first), digest(second));
  assert.ok(second.profile.profiles.length > 0);
  assert.equal(first.count, Number(execFileSync('samtools', ['view', '-c', '-F', '4', fixture, 'chr1:1001-4000'], { encoding: 'utf8' }).trim()));
  assert.equal(first.reference, readFileSync(reference, 'utf8').split('\n')[1].slice(1000, 4000));
  const c = first.columns;
  const read = (await engine.request({ method: 'read', path: fixture, contig: 'chr1', position: c.start[0], hash: c.hash[0], flag: c.flag[0] })).result;
  assert.match(read.name, /^SYNTHETIC_/); assert.equal(read.hash, c.hash[0]); assert.equal(read.position, c.start[0]);
  const filtered = await decoded(engine, { ...input, rules: { filter: { hideDuplicates: false, minimumMappingQuality: 50 } } });
  assert.ok(filtered.count < first.count && [...filtered.columns.mapq].every(value => value >= 50));
  const parsed = (await engine.request({ method: 'locus', path: fixture, text: '1:1,001-1,100' })).result;
  assert.deepEqual(parsed, { contig: 'chr1', start: 1000, end: 1100 });
  // Typed where positions are shown from 0, a region is read from 0, as desktop REX reads its region box.
  const fromZero = (await engine.request({ method: 'locus', path: fixture, text: '1:1,000-1,099', base: '0-based' })).result;
  assert.deepEqual(fromZero, { contig: 'chr1', start: 1000, end: 1100 });
});

test('sort and group take the menus’ titles', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const input = { method: 'window', path: fixture, contig: 'chr1', start: 1000, end: 4000, rows: 1000, width: 1200, unmapped: false, rules: { filter: { hideDuplicates: false } } };
  const rowsBy = async (sourceID, rules) => { const data = await decoded(engine, { ...input, sourceID, rules: { ...input.rules, ...rules } }); return { rows: [...data.columns.row], groups: data.groups, data }; };
  const start = await rowsBy('a', { sortKey: 'Start position' }), mapq = await rowsBy('b', { sortKey: 'Mapping quality', sortDescending: true });
  assert.notDeepEqual(start.rows, mapq.rows, 'sorting by MAPQ packs differently');
  const grouped = await rowsBy('c', { groupBy: 'Strand' });
  assert.deepEqual(grouped.groups, ['Forward', 'Reverse']);
});

test('a sort by base reads the soft-clipped bases drawn at the line, and sorts again as Clips shows or hides them', { skip }, async t => {
  const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-clip-sort-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const fasta = pathModule.join(directory, 'made-up.fa'), sam = pathModule.join(directory, 'made-up.sam'), bam = pathModule.join(directory, 'made-up.bam');
  await writeFile(fasta, `>chr1\n${'A'.repeat(400)}\n`); execFileSync('samtools', ['faidx', fasta]);
  // The desktop's own case: an aligned G at the line, a G clipped on the right, a C clipped on the left with an insertion
  // after its clip, and a read of the reference.
  const row = (name, position, cigar, bases) => [name, 0, 'chr1', position, 60, cigar, '*', 0, 0, bases, '*'].join('\t');
  await writeFile(sam, ['@HD\tVN:1.6\tSO:coordinate', '@SQ\tSN:chr1\tLN:400', row('REFERENCE', 1, '10M', 'AAAAAAAAAA'), row('ALIGNED', 1, '10M', 'AAAAAGAAAA'),
    row('CLIPPED_RIGHT', 1, '5M5S', 'AAAAAGAAAA'), row('CLIPPED_LEFT', 7, '3S1I6M', 'AACTAAAAAA')].join('\n') + '\n');
  execFileSync('samtools', ['view', '-b', '-o', bam, sam]); execFileSync('samtools', ['index', bam]);
  const engine = engineFor({ REX_WEB_REFERENCE: fasta }); t.after(() => engine.close());
  const { nameHash } = await import('../build/analysis.js');
  const names = new Map(['REFERENCE', 'ALIGNED', 'CLIPPED_RIGHT', 'CLIPPED_LEFT'].map(name => [nameHash(name), name]));
  // One view, asked for again as a change of Clips asks for it: the same source, pane and epoch.
  const order = async softClips => {
    const c = (await decoded(engine, { method: 'window', path: bam, sourceID: 'clip-sort', pane: 'main', contig: 'chr1', start: 0, end: 300, rows: 100, width: 1200, sortAt: 5,
      softClips, rules: { sortKey: 'Base at the line' } })).columns;
    return Array.from(c.hash, (hash, i) => [c.row[i], names.get(hash)]).sort((a, b) => a[0] - b[0]).map(([, name]) => name);
  };
  const shown = ['ALIGNED', 'CLIPPED_RIGHT', 'CLIPPED_LEFT', 'REFERENCE'];
  assert.deepEqual(await order(true), shown, 'a clipped base sorts as an aligned one does');
  assert.deepEqual(await order(false), ['ALIGNED', 'REFERENCE', 'CLIPPED_RIGHT', 'CLIPPED_LEFT'], 'hidden, a clip has nothing at the line');
  assert.deepEqual(await order(true), shown);
});

test('hover and click find the base drawn under the pointer, soft clips and all, and no clip while Clips is Hidden', { skip }, async t => {
  const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-clip-place-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const fasta = pathModule.join(directory, 'made-up.fa'), sam = pathModule.join(directory, 'made-up.sam'), bam = pathModule.join(directory, 'made-up.bam');
  await writeFile(fasta, `>chr1\n${'A'.repeat(400)}\n`); execFileSync('samtools', ['faidx', fasta]);
  // The desktop's own awkward reads, each aligned from 101: what lies outside a clip, or between it and the aligned bases.
  const reads = [['PLAIN', '12M', 'ACGTACGTACGT'], ['BOTH_ENDS', '3S10M2S', 'CGTACGTTGCAACGA'], ['HARD_OUTSIDE_SOFT', '2H3S10M4S1H', 'TTGACCATGCAGTCAAG'],
    ['INSERTION_AFTER_CLIP', '3S1I8M', 'GCATTACGGATC'], ['INSERTION_BEFORE_CLIP', '8M2I3S', 'ACGGTCAATGCGT'], ['DELETION_BEFORE_CLIP', '8M2D2M3S', 'TACGGATCCAGTA'],
    ['SPLICED', '2S5M20N5M3S', 'GATTCAGCATGCAAT']];
  await writeFile(sam, ['@HD\tVN:1.6\tSO:coordinate', '@SQ\tSN:chr1\tLN:400',
    ...reads.map(([name, cigar, bases]) => [name, 0, 'chr1', 101, 60, cigar, '*', 0, 0, bases, '*'].join('\t'))].join('\n') + '\n');
  execFileSync('samtools', ['view', '-b', '-o', bam, sam]); execFileSync('samtools', ['index', bam]);
  const engine = engineFor({ REX_WEB_REFERENCE: fasta }); t.after(() => engine.close());
  const { nameHash } = await import('../build/analysis.js'), byHash = new Map(reads.map(read => [nameHash(read[0]), read]));
  const data = await decoded(engine, { method: 'window', path: bam, sourceID: 'clip-place', contig: 'chr1', start: 0, end: 400, rows: 100, width: 1200, bases: 'all', clipBases: 'all', rules: {} });
  assert.equal(data.count, reads.length);
  // Ten points a base, so no pointer at a base's middle is near enough to an insertion's mark to find that instead.
  const view = { contig: 'chr1', start: 90, end: 140 }, width = 500, rowHeight = 13, c = data.columns;
  const priorWindow = globalThis.window, priorPath = globalThis.Path2D; t.after(() => { globalThis.window = priorWindow; globalThis.Path2D = priorPath; });
  globalThis.window = { devicePixelRatio: 1 }; globalThis.Path2D = class { rect() {} moveTo() {} lineTo() {} closePath() {} };
  for (const clips of [true, false]) {
    const drawn = new Map(), found = new Map();
    const context = new Proxy({}, { set: () => true, get: (_, key) => key === 'measureText' ? () => ({ width: 6, actualBoundingBoxAscent: 0, actualBoundingBoxDescent: 0 })
      : (...[letter, x, y]) => { if (key === 'fillText') drawn.set(`${Math.floor(y / rowHeight)}:${Math.floor(view.start + x / 10)}`, letter); } });
    drawReads({ width: 0, height: 0, style: {}, getContext: () => context }, data, { region: view, width, height: 200, scrollTop: 0, top: 0, selected: new Set(),
      settings: { rowHeight, bases: 'all', clips, clipBases: 'all', mismatchStyle: 'both', shadeBy: 'None', mapqShade: { low: 0, high: 60, top: 60 }, colourBy: 'Strand' } });
    // The pointer over the middle of every base of every row, as the page works out what is there.
    for (let row = 0; row < reads.length; row++) for (let x = 5; x < width; x += 10) {
      const position = cursorPositionAt(view, x, width), index = hitRead(data, position, row, clips);
      const point = index < 0 ? undefined : readPointAt(data, index, position, x, view, width);
      if (point?.queryOffset === undefined) continue;
      assert.equal(point.kind, position < c.start[index] || position >= c.end[index] ? 'clipped' : 'base');
      found.set(`${row}:${position}`, byHash.get(c.hash[index])[2][point.queryOffset]);
    }
    // Every base has a letter but the three inserted ones, and while they are hidden the clipped ones too.
    assert.equal(drawn.size, reads.reduce((sum, [, , bases]) => sum + bases.length, 0) - 3 - (clips ? 0 : 26));
    assert.deepEqual([...found].sort(), [...drawn].sort(), `Clips ${clips ? 'shown' : 'hidden'}`);
  }
});

test('a hard clip is marked on the side it is on, and records alike in everything take a row each and keep it', { skip }, async t => {
  const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-hard-clip-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const sam = pathModule.join(directory, 'made-up.sam'), bam = pathModule.join(directory, 'made-up.bam');
  const row = (name, cigar, length) => [name, 0, 'chr1', 101, 60, cigar, '*', 0, 0, 'A'.repeat(length), '*'].join('\t');
  await writeFile(sam, ['@HD\tVN:1.6\tSO:coordinate', '@SQ\tSN:chr1\tLN:400', row('LEFT', '5H10M', 10), row('RIGHT', '10M5H', 10), row('BOTH', '2H3S10M4S1H', 17),
    row('SOFT', '3S10M2S', 15), row('NEITHER', '10M', 10), ...Array(3).fill(row('ALIKE', '10M', 10))].join('\n') + '\n');
  execFileSync('samtools', ['view', '-b', '-o', bam, sam]); execFileSync('samtools', ['index', bam]);
  const engine = engineFor(); t.after(() => engine.close());
  const { nameHash } = await import('../build/analysis.js');
  const window = async start => (await decoded(engine, { method: 'window', path: bam, sourceID: 'hard-clips', contig: 'chr1', start, end: 300, rows: 100, width: 1200, cache: false, rules: {} })).columns;
  const first = await window(0), again = await window(50);
  assert.deepEqual(['LEFT', 'RIGHT', 'BOTH', 'SOFT', 'NEITHER'].map(name => first.hardClips[[...first.hash].indexOf(nameHash(name))]), [1, 2, 3, 0, 0]);
  assert.equal(new Set(first.row).size, 8, 'no two of the eight share a row');
  assert.deepEqual([...again.hash].map((hash, i) => [hash, again.row[i]]), [...first.hash].map((hash, i) => [hash, first.row[i]]), 'nor move as the view does');
});

test('the locked reference is used only for a BAM whose contigs agree with it', { skip }, async t => {
  const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-reference-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const wrong = pathModule.join(directory, 'wrong.fna');
  await writeFile(wrong, '>chr1\nA\n'); await writeFile(wrong + '.fai', 'chr1\t1\t6\t1\t2\n');
  const mismatched = engineFor({ REX_WEB_REFERENCE: wrong }); t.after(() => mismatched.close());
  const opened = (await mismatched.request({ method: 'open', path: fixture })).result;
  assert.equal(opened.reference, null);
  assert.equal(opened.referenceProblem, null);
  assert.match(opened.referenceMismatch, /^chr1 is [\d,]+ bp in this BAM and 1 bp in the reference, wrong\.fna, so its reads show without bases$/,
    'the page is told why, naming the contig whose length differs, to show as an error');
  // A reference with none of the BAM's contigs is said to be another build's.
  const elsewhere = pathModule.join(directory, 'elsewhere.fna');
  await writeFile(elsewhere, '>scaffold\nA\n'); await writeFile(elsewhere + '.fai', 'scaffold\t1\t10\t1\t2\n');
  const unrelated = engineFor({ REX_WEB_REFERENCE: elsewhere }); t.after(() => unrelated.close());
  assert.match((await unrelated.request({ method: 'open', path: fixture })).result.referenceMismatch,
    /^This BAM's contigs are not those of the reference, elsewhere\.fna, by name and length/);
  const window = await decoded(mismatched, { method: 'window', path: fixture, sourceID: 's', contig: 'chr1', start: 1000, end: 1100, rows: 100, width: 100, rules: {} });
  assert.equal(window.referenceLength, 0); assert.equal(window.marks, 0, 'no reference, no mismatches, as on the desktop');
  const engine = engineFor(); t.after(() => engine.close());
  const bases = (await engine.request({ method: 'reference', reference, contig: 'chr1', start: 1000, end: 1010 })).result.bases;
  assert.match(bases, /^[ACGT]{10}$/);
  assert.equal((await engine.request({ method: 'reference', reference, contig: '1', start: 1000, end: 1010 })).result.bases, bases);
});

test('a BAM the locked reference is not for gets HMF\'s reference of its own build', { skip }, async t => {
  const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-build-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  // Made up: GRCh37's chromosome 1 by its length, with no reads, and a FASTA whose .fai says it is that long
  const fasta = pathModule.join(directory, 'grch37.fa'), sam = pathModule.join(directory, 'grch37.sam'), bam = pathModule.join(directory, 'grch37.bam');
  await writeFile(fasta, '>1\nACGTACGTAC\n'); await writeFile(fasta + '.fai', '1\t249250621\t3\t10\t11\n2\t243199373\t3\t10\t11\n');
  await writeFile(sam, '@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:1\tLN:249250621\n');
  execFileSync('samtools', ['view', '-b', '-o', bam, sam]); execFileSync('samtools', ['index', bam]);
  const engine = engineFor({ REX_WEB_REFERENCE_37: fasta }); t.after(() => engine.close());
  const opened = (await engine.request({ method: 'open', path: bam })).result;
  assert.equal(opened.build, 37);
  assert.equal(opened.reference, fasta, 'not the locked one: GRCh37\'s');
  assert.equal(opened.referenceMismatch, null);
  assert.equal((await engine.request({ method: 'open', path: fixture })).result.reference, reference, 'a BAM the locked one is for keeps it');
  // One with GRCh37's chromosome 1 but a chromosome 2 longer than GRCh37's is told so of GRCh37's FASTA, the one tried.
  const longer = pathModule.join(directory, 'longer.sam'), longerBam = pathModule.join(directory, 'longer.bam');
  await writeFile(longer, '@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:1\tLN:249250621\n@SQ\tSN:2\tLN:300000000\n');
  execFileSync('samtools', ['view', '-b', '-o', longerBam, longer]); execFileSync('samtools', ['index', longerBam]);
  const mismatched = (await engine.request({ method: 'open', path: longerBam })).result;
  assert.equal(mismatched.reference, null);
  assert.equal(mismatched.referenceMismatch, '2 is 300,000,000 bp in this BAM and 243,199,373 bp in the reference, grch37.fa, so its reads show without bases');
});

test('the reference\'s base in a depth count is of the BAM\'s own reference, not the locked one', { skip }, async t => {
  const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-counts-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  // Made up: a read on GRCh37's chromosome 1, by its length, and a FASTA with the start of one, where the locked one has another base.
  const locked = readFileSync(reference, 'utf8').split('\n')[1], at = 1500, base = locked[at] === 'T' ? 'G' : 'T';
  const fasta = pathModule.join(directory, 'grch37.fa'), sam = pathModule.join(directory, 'grch37.sam'), bam = pathModule.join(directory, 'grch37.bam');
  await writeFile(fasta, `>1\n${base.repeat(300_000)}\n`); await writeFile(fasta + '.fai', '1\t249250621\t3\t249250621\t249250622\n');
  await writeFile(sam, `@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:1\tLN:249250621\nr1\t0\t1\t${at - 49}\t60\t100M\t*\t0\t0\t${'A'.repeat(100)}\t${'I'.repeat(100)}\n`);
  execFileSync('samtools', ['view', '-b', '-o', bam, sam]); execFileSync('samtools', ['index', bam]);
  const engine = engineFor({ REX_WEB_REFERENCE_37: fasta }); t.after(() => engine.close());
  const counted = async (path, contig) => {
    await engine.request({ method: 'window', path, sourceID: path, pane: 'main', contig, start: at - 100, end: at + 100, rows: 100, width: 200, rules: { filter: {} } });
    return (await engine.request({ method: 'counts', path, sourceID: path, pane: 'main', position: at })).result.reference;
  };
  assert.equal(await counted(bam, '1'), base); assert.equal(await counted(fixture, 'chr1'), locked[at].toUpperCase());
});

test('marked bases are the mismatches samtools records show against the reference, clips included', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const [from, to] = [1000, 4000], sequence = readFileSync(reference, 'utf8').split('\n')[1];
  const data = await decoded(engine, { method: 'window', path: fixture, sourceID: 'marks', contig: 'chr1', start: from, end: to, rows: 2000, width: 3000, unmapped: false,
    bases: 'mismatch', clipBases: 'mismatches', rules: { filter: { hideDuplicates: false } } });
  const c = data.columns, engineMarks = [];
  for (let k = 0; k < c.markPosition.length; k++) engineMarks.push(`${c.markPosition[k]}${String.fromCharCode(c.markBase[k])}${c.markKind[k] & MARK_IN_CLIP ? 'S' : ''}`);
  const expected = [];
  for (const line of execFileSync('samtools', ['view', '-F', '4', fixture, `chr1:${from + 1}-${to}`], { encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 }).trim().split('\n')) {
    const fields = line.split('\t'), cigar = [...fields[5].matchAll(/(\d+)([MIDNSHP=X])/g)].map(m => [Number(m[1]), m[2]]), seq = fields[9];
    let position = Number(fields[3]) - 1, query = 0;
    const mark = (at, base, clip) => { if (at >= from && at < to && base.toUpperCase() !== sequence[at].toUpperCase()) expected.push(`${at}${base}${clip ? 'S' : ''}`); };
    cigar.forEach(([length, op], index) => {
      if (op === 'S') { const start = index === 0 ? position - length : position; for (let i = 0; i < length; i++) mark(start + i, seq[query + i], true); query += length; }
      else if ('M=X'.includes(op)) { for (let i = 0; i < length; i++) mark(position + i, seq[query + i], false); position += length; query += length; }
      else if ('DN'.includes(op)) position += length;
      else if (op === 'I') query += length;
    });
  }
  assert.ok(expected.length > 0);
  assert.deepEqual(engineMarks.sort(), expected.sort());
});

test('reads keep their display rows across zooms, pans and row paging, including paired views', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  for (const pairs of [false, true]) {
    const input = { method: 'window', path: fixture, sourceID: `stable-${pairs}`, pane: 'main', contig: 'chr1', start: 1000, end: 4000, rows: 1000, width: 1000, pairs, unmapped: false, rules: { filter: { hideDuplicates: false } } };
    const known = new Map();
    const check = data => {
      const c = data.columns;
      for (let i = 0; i < c.start.length; i++) {
        const key = `${c.hash[i]}:${c.flag[i]}:${c.start[i]}:${c.end[i]}`;
        if (known.has(key)) assert.equal(c.row[i], known.get(key), key); else known.set(key, c.row[i]);
      }
      if (pairs) {
        const primary = new Map();
        for (let i = 0; i < c.start.length; i++) if (!(c.flag[i] & (256 | 2048))) {
          if (primary.has(c.hash[i])) assert.equal(c.row[i], primary.get(c.hash[i]));
          primary.set(c.hash[i], c.row[i]);
        }
      }
    };
    for (const [start, end] of [[1000, 4000], [2000, 2100], [500, 6000], [3000, 4000], [1000, 4000]]) check(await decoded(engine, { ...input, start, end }));
    // Clips hidden moves no row: only a sort by base goes by it.
    check(await decoded(engine, { ...input, start: 2000, end: 5000, softClips: false }));
    const wide = await decoded(engine, input), page = await decoded(engine, { ...input, rowFrom: 3, rows: 4 });
    check(page);
    assert.ok([...page.columns.row].every(row => row >= 3 && row < 7));
    assert.equal(columns(await decoded(engine, input)), columns(wide));
  }
});

test('Multimap, Trace, Aggregate and Homology answer as the desktop’s parked panels', { skip }, async t => {
  const { nameHash } = await import('../build/analysis.js');
  const engine = engineFor(); t.after(() => engine.close());
  const name = 'SYNTHETIC_000000', hash = nameHash(name);
  // Its primary on chr1 at 1,000, a duplicate, and a supplementary on chr2, as create-fixture.py writes them.
  const [read] = (await engine.request({ method: 'multimap', path: fixture, reads: [{ hash, places: [['chr1', 999], ['chr2', 999]] }], alternatives: true })).result;
  assert.equal(read.hash, hash, 'the page hashes a name as the engine does');
  assert.equal(read.name, name);
  assert.ok(read.entries.some(entry => entry.kind === 'primary' && entry.contig === 'chr1' && entry.position === 1000));
  assert.ok(read.entries.some(entry => entry.kind === 'supplementary' && entry.contig === 'chr2' && entry.position === 1000 && entry.cigar === '50S50M'));
  await decoded(engine, { method: 'window', path: fixture, sourceID: 'trace', pane: 'main', contig: 'chr1', start: 900, end: 1400, rows: 500, width: 500, rules: { filter: { hideDuplicates: false } } });
  const traced = rules => engine.request({ method: 'trace', path: fixture, sourceID: 'trace', pane: 'main', name, ...(rules ? { rules } : {}) }).then(reply => reply.result);
  const all = await traced(), filtered = await traced({ filter: { minimumMappingQuality: 1 } });
  assert.equal(all.hash, hash);
  assert.ok(filtered.hidden >= 1 && filtered.entries.length === all.entries.length - filtered.hidden, 'the MAPQ 0 primary is hidden by the Filter panel, and counted');
  assert.ok(!filtered.entries.some(entry => entry.kind === 'primary'));
  const view = { method: 'aggregate', path: fixture, contig: 'chr1', start: 1000, end: 4000, supplementary: true, secondary: true };
  const everything = (await engine.request(view)).result;
  assert.ok(everything.alignments > 0 && everything.reads <= everything.alignments);
  assert.equal(everything.primary + everything.secondary + everything.supplementary, everything.alignments);
  assert.equal(everything.forward + everything.reverse, everything.alignments);
  assert.equal(everything.duplicates, 0, 'duplicates are left out, as the desktop leaves them');
  assert.match(everything.mappingQuality, /^min \d+, median \d+, max \d+, mean [\d.]+$/);
  const one = (await engine.request({ ...view, hashes: [nameHash('SYNTHETIC_000001')] })).result;
  assert.equal(one.reads, 1);
  const homology = (await engine.request({ method: 'homology', path: fixture, contig: 'chr1', position: 999, hash, flag: 1097, window: 40 })).result;
  assert.deepEqual(homology, { junctions: 0, results: [] }, 'no SA tag, no junction');
});

test('Homology measures the bases a split read’s two sides share at its junction', { skip }, async t => {
  const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-homology-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  // Made up: chr2 from 600 repeats the three bases after chr1's breakpoint, then differs.
  const random = (length, seed) => { let x = seed; return Array.from({ length }, () => 'ACGT'[(x = (x * 1103515245 + 12345) & 0x7fffffff) % 4]).join(''); };
  const chr1 = random(2000, 7).split(''), chr2 = random(2000, 11).split('');
  const leftEnd = 449, rightStart = 599;
  for (let k = 0; k < 3; k++) chr2[rightStart + k] = chr1[leftEnd + 1 + k];
  chr2[rightStart + 3] = { A: 'C', C: 'G', G: 'T', T: 'A' }[chr1[leftEnd + 4]];
  const fasta = pathModule.join(directory, 'made-up.fa'), sam = pathModule.join(directory, 'made-up.sam'), bam = pathModule.join(directory, 'made-up.bam');
  await writeFile(fasta, `>chr1\n${chr1.join('')}\n>chr2\n${chr2.join('')}\n`);
  execFileSync('samtools', ['faidx', fasta]);
  const sequence = chr1.slice(400, 450).join('') + chr2.slice(rightStart, rightStart + 50).join('');
  await writeFile(sam, ['@HD\tVN:1.6\tSO:coordinate', '@SQ\tSN:chr1\tLN:2000', '@SQ\tSN:chr2\tLN:2000',
    ['MADE_UP_SPLIT', 0, 'chr1', 401, 60, '50M50S', '*', 0, 0, sequence, 'I'.repeat(100), 'SA:Z:chr2,600,+,50S50M,60,0;'].join('\t')].join('\n') + '\n');
  execFileSync('samtools', ['view', '-b', '-o', bam, sam]); execFileSync('samtools', ['index', bam]);
  const engine = engineFor({ REX_WEB_REFERENCE: fasta }); t.after(() => engine.close());
  const { result } = await engine.request({ method: 'homology', path: bam, contig: 'chr1', position: 400, name: 'MADE_UP_SPLIT', window: 40 });
  assert.equal(result.junctions, 1);
  const [junction] = result.results;
  assert.deepEqual([junction.leftContig, junction.leftEnd, junction.rightContig, junction.rightStart], ['chr1', leftEnd, 'chr2', rightStart]);
  assert.equal(junction.length, 3); assert.equal(junction.sequence, chr1.slice(leftEnd + 1, leftEnd + 4).join(''));
  assert.equal(junction.summary, '3 bp microhomology');
  assert.equal(junction.leftContext.slice(junction.leftOffset, junction.leftOffset + 3), junction.sequence);
});

test('an Ultima read’s insertions and deletions go to the page with their quality, as desktop REX marks them', { skip }, async t => {
  const directory = await mkdtemp(pathModule.join(tmpdir(), 'rex-web-ultima-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const fasta = pathModule.join(directory, 'made-up.fa'), sam = pathModule.join(directory, 'made-up.sam'), bam = pathModule.join(directory, 'made-up.bam');
  await writeFile(fasta, `>chr1\n${'ACGT'.repeat(500)}\n`);
  execFileSync('samtools', ['faidx', fasta]);
  // Made-up Ultima reads, twenty bases each: t0 30 at every base but 10 at offset 8, the base after the deletion, and the
  // inserted bases at Q20 and Q12. The last read has an indel and no Ultima tags.
  const sequence = 'ACGT'.repeat(5), t0 = '?'.repeat(8) + '+' + '?'.repeat(11), tags = `tp:B:c,${Array(20).fill(0).join(',')}\tt0:Z:${t0}`;
  const row = (name, flag, position, cigar, qualities, extra) => [name, flag, 'chr1', position, 60, cigar, '*', 0, 0, sequence, qualities, ...extra].join('\t');
  await writeFile(sam, ['@HD\tVN:1.6\tSO:coordinate', '@SQ\tSN:chr1\tLN:2000',
    row('MADE_UP_PLAIN', 0, 101, '20M', 'I'.repeat(20), [tags]), row('MADE_UP_DELETED', 0, 103, '8M2D12M', 'I'.repeat(20), [tags]),
    row('MADE_UP_INSERTED', 16, 105, '10M2I8M', 'I'.repeat(10) + '5-' + 'I'.repeat(8), [tags]), row('MADE_UP_OTHER', 0, 107, '8M2D12M', 'I'.repeat(20), [])].join('\n') + '\n');
  execFileSync('samtools', ['view', '-b', '-o', bam, sam]); execFileSync('samtools', ['index', bam]);
  const engine = engineFor({ REX_WEB_REFERENCE: fasta }); t.after(() => engine.close());
  const input = { method: 'window', path: bam, sourceID: 'ultima', pane: 'main', contig: 'chr1', start: 90, end: 140, rows: 100, width: 1200, unmapped: false, rules: {}, bases: 'mismatch' };
  const data = await decoded(engine, input), c = data.columns;
  assert.equal(data.indelQualities, data.segments, 'a quality for every segment, as a read of the page is an Ultima read with an indel');
  const marks = Array.from({ length: data.reads }, (_, i) => {
    const shown = [];
    for (let s = c.segmentOffsets[i]; s < c.segmentOffsets[i + 1]; s++) shown.push(String.fromCharCode(c.segmentOperation[s]) + c.segmentQuality[s]);
    return `${c.start[i] + 1} ${shown.join(' ')}`;
  }).sort();
  assert.deepEqual(marks, ['101 M255', '103 M255 D10 M255', '105 M255 I12 M255', '107 M255 D255 M255'],
    'a deletion by the base after it, the lower of Q40 and t0 10; an insertion by its least sure base; none on a read without Ultima tags');
  // With Bases off, no bases and no t0 are read, and nothing is sent.
  const off = await decoded(engine, { ...input, bases: 'none' });
  assert.equal(off.indelQualities, 0); assert.equal(off.columns.segmentQuality.length, 0);
  // Hover's card gives the deletion the same quality, from the read's tags as the engine sends them.
  const deleted = marks.findIndex(line => line.startsWith('103')), index = Array.from({ length: data.reads }, (_, i) => i).find(i => c.start[i] === 102);
  assert.ok(deleted >= 0);
  const read = (await engine.request({ method: 'read', path: bam, contig: 'chr1', position: c.start[index], hash: c.hash[index], flag: c.flag[index] })).result;
  assert.match(read.tags.tp, /^c,0,/, 'tp with its subtype first, as UltimaTags.perBase reads it');
  assert.equal(read.tags.t0, t0);
  assert.match(readCardBase(read, { kind: 'deletion', position: 110 }, 20), /<b>–<\/b><strong class="low">Q10<\/strong>/);
  assert.match(readCardBase(read, { kind: 'base', position: 102, queryOffset: 0 }, 20), /<strong>Q40<\/strong>.*<span>tp<\/span><strong>0<\/strong>.*<span>t0<\/span><strong>30<\/strong>/);
});

test('a window of reads with no Ultima tags sends no indel qualities', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const data = await decoded(engine, { method: 'window', path: fixture, sourceID: 'no-ultima', contig: 'chr1', start: 1000, end: 1400, rows: 1000, width: 1200, rules: {}, bases: 'mismatch' });
  assert.ok(data.reads > 0);
  assert.equal(data.indelQualities, 0); assert.equal(data.columns.segmentQuality.length, 0);
});

test('Load Genome replaces the reference only on a server that allows it', { skip }, async t => {
  const locked = engineFor(); t.after(() => locked.close());
  await assert.rejects(locked.request({ method: 'load-genome', reference }), /keeps to its reference and HMF's GRCh37 and GRCh38/);
  const allowed = engineFor({ REX_WEB_REFERENCE: '/nonexistent/reference.fa', REX_WEB_CUSTOM_GENOMES: '1' }); t.after(() => allowed.close());
  assert.equal((await allowed.request({ method: 'capabilities' })).result.customGenomes, true);
  assert.equal((await allowed.request({ method: 'open', path: fixture })).result.reference, null);
  await assert.rejects(allowed.request({ method: 'load-genome', reference: reference + '.missing' }), /A \.fai must sit beside it/);
  const loaded = (await allowed.request({ method: 'load-genome', reference })).result;
  assert.deepEqual(loaded, { reference, contigs: 2, build: null });
  assert.equal((await allowed.request({ method: 'open', path: fixture })).result.reference, reference);
  const window = await decoded(allowed, { method: 'window', path: fixture, sourceID: 'genome', contig: 'chr1', start: 1000, end: 1100, rows: 100, width: 100, rules: {} });
  assert.equal(window.reference, readFileSync(reference, 'utf8').split('\n')[1].slice(1000, 1100));
});

test('Load Genome from URL reads a FASTA by address, with its .fai at an address of its own, as a signed URL needs', { skip }, async t => {
  const bodies = { '/genome.fa': readFileSync(reference), '/indexes/genome.fa.fai': readFileSync(reference + '.fai') };
  const server = http.createServer((req, res) => {
    const body = bodies[new URL(req.url, 'http://localhost').pathname];
    if (!body) { res.writeHead(404); res.end(); return; }
    const range = /^bytes=(\d+)-(\d*)$/.exec(req.headers.range ?? '');
    const start = range ? Number(range[1]) : 0, end = range && range[2] ? Math.min(body.length - 1, Number(range[2])) : body.length - 1;
    res.setHeader('Accept-Ranges', 'bytes'); res.setHeader('Content-Length', end - start + 1);
    if (range) { res.statusCode = 206; res.setHeader('Content-Range', `bytes ${start}-${end}/${body.length}`); }
    res.end(body.subarray(start, end + 1));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const base = `http://127.0.0.1:${server.address().port}`, url = `${base}/genome.fa?signature=made-up`, index = `${base}/indexes/genome.fa.fai?signature=its-own`;
  const engine = engineFor({ REX_WEB_REFERENCE: '/nonexistent/reference.fa', REX_WEB_CUSTOM_GENOMES: '1' }); t.after(() => engine.close());
  assert.deepEqual((await engine.request({ method: 'load-genome', reference: url, referenceIndex: index })).result, { reference: url, contigs: 2, build: null });
  assert.equal((await engine.request({ method: 'open', path: fixture })).result.reference, url);
  const window = await decoded(engine, { method: 'window', path: fixture, sourceID: 'genome-url', contig: 'chr1', start: 1000, end: 1100, rows: 100, width: 100, rules: {} });
  assert.equal(window.reference, readFileSync(reference, 'utf8').split('\n')[1].slice(1000, 1100));
});

test('a wait says what the engine is doing as it does it, a step at a time between the request and its reply', { skip }, async t => {
  const bodies = { '/slow.fa': readFileSync(reference), '/slow.fa.fai': readFileSync(reference + '.fai') };
  const server = http.createServer((req, res) => {
    const body = bodies[new URL(req.url, 'http://localhost').pathname];
    if (!body) { res.writeHead(404); res.end(); return; }
    // The index arrives late, as over a slow network, so the engine says what it waits on.
    setTimeout(() => { res.writeHead(200, { 'Content-Length': body.length }); res.end(body); }, req.url.includes('.fai') ? 1200 : 0);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const base = `http://127.0.0.1:${server.address().port}`;
  const engine = engineFor({ REX_WEB_REFERENCE: '/nonexistent/reference.fa', REX_WEB_CUSTOM_GENOMES: '1' }); t.after(() => engine.close());
  const steps = [];
  const reply = await engine.requestRaw({ method: 'load-genome', reference: `${base}/slow.fa`, referenceIndex: `${base}/slow.fa.fai` }, line => steps.push(line));
  assert.equal(JSON.parse(reply.payload.toString('utf8')).contigs, 2);
  assert.ok(steps.some(line => line.startsWith('slow.fa: reading its .fai, the length of each contig')), steps.join(' | '));
  // A quick request says nothing: its reply comes first.
  const quick = [];
  await engine.requestRaw({ method: 'capabilities' }, line => quick.push(line));
  assert.deepEqual(quick, []);
});

test('the reads in view are counted by MAPQ, as Shade by\'s strip draws them, from the view\'s own window', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  await engine.request({ method: 'open', path: fixture });
  await engine.request({ method: 'window', path: fixture, sourceID: 'strip', pane: 'main', contig: 'chr1', start: 1000, end: 4000, rows: 1000, width: 1200, unmapped: false, rules: { filter: { hideDuplicates: false } } });
  const { result } = await engine.request({ method: 'in-view', path: fixture, sourceID: 'strip', pane: 'main', contig: 'chr1', start: 2000, end: 2500 });
  const mapqs = execFileSync('samtools', ['view', '-F', '4', fixture, 'chr1:2001-2500'], { encoding: 'utf8' }).trim().split('\n').map(line => Number(line.split('\t')[4]));
  assert.equal(result.mapq.length, 256);
  assert.equal(result.mapq.reduce((sum, count) => sum + count, 0), mapqs.length);
  assert.equal(result.mapq[60], mapqs.filter(mapq => mapq === 60).length);
  assert.equal((await engine.request({ method: 'in-view', path: fixture, sourceID: 'strip', pane: 'compare', contig: 'chr1', start: 2000, end: 2500 })).result, null, 'a half with no window has none');
  // The Filter panel's counts: every read over the view, shown or left out, by its kinds, against samtools.
  await engine.request({ method: 'window', path: fixture, sourceID: 'counts', pane: 'main', contig: 'chr1', start: 1000, end: 4000, rows: 1000, width: 1200, unmapped: false, rules: { filter: { hideDuplicates: true, minimumMappingQuality: 30 } } });
  const { counts } = (await engine.request({ method: 'in-view', path: fixture, sourceID: 'counts', pane: 'main', contig: 'chr1', start: 2000, end: 2500 })).result;
  const count = (...flags) => Number(execFileSync('samtools', ['view', '-c', ...flags, fixture, 'chr1:2001-2500'], { encoding: 'utf8' }).trim());
  assert.equal(counts.total, count(), 'every record over the view, the unmapped mates placed there among them');
  assert.equal(counts.duplicates, count('-f', '1024')); assert.equal(counts.unmappedMates, count('-f', '4'));
  assert.equal(counts.shown, count('-F', String(4 | 1024), '-q', '30'), 'shown: not a duplicate, mapped, MAPQ 30 or more');
  assert.equal(counts.mappingQualities.reduce((sum, n) => sum + n, 0), counts.total);
});

test('insertion sites go by the cut-off set under Insertions, 2 reads and 5% of the depth as REX starts', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const input = { method: 'window', path: fixture, sourceID: 'insertions', pane: 'main', contig: 'chr1', start: 1000, end: 2500, rows: 1000, width: 1200, unmapped: false, rules: { filter: { hideDuplicates: false } }, bases: 'mismatch' };
  const asStarts = await decoded(engine, input), loose = await decoded(engine, { ...input, insertionReads: 1, insertionPercent: 0 });
  assert.deepEqual(asStarts.insertions, [], 'one read inserting at a site is no site as REX starts');
  assert.ok(loose.insertions.length >= 2 && loose.insertions.every((value, at) => at % 2 || value > 1000), 'from one read, each site and its width');
});

test('a coverage column takes its bases\' colours from the share of its calls\' quality set as Depth, 20% as IGV\'s', { skip }, async t => {
  const engine = engineFor(); t.after(() => engine.close());
  const input = { method: 'window', path: fixture, sourceID: 'alleles', pane: 'main', contig: 'chr1', start: 1000, end: 4000, rows: 1000, width: 1200, unmapped: false, rules: { filter: { hideDuplicates: false } }, bases: 'mismatch' };
  const asStarts = await decoded(engine, input), lowered = await decoded(engine, { ...input, allelePercent: 1 });
  assert.ok(lowered.alleles.length > asStarts.alleles.length, 'a lower share colours the rarer changes too');
});
