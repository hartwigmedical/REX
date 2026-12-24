import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { copyFileSync } from 'node:fs';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { NativeEngine } from '../server.mjs';
import { decodeWindow, indexOfRecord, recordAt, recordKey, sameRecord } from '../build/data.js';

// How the page names the reads it draws to the engine, one record or every one of a name: made-up reads, no network.
const fixture = process.env.REX_WEB_FIXTURE, reference = fixture?.replace(/\.bam$/, '.fa'), skip = !fixture;
const has = name => { try { execFileSync('/usr/bin/which', [name], { stdio: 'ignore' }); return true; } catch { return false; } };
function engineFor(t) {
  const engine = new NativeEngine(process.env.REX_ENGINE, { env: { ...process.env, REX_WEB_REFERENCE: reference } });
  t.after(() => engine.close());
  return async input => (await engine.request(input)).result;
}
async function scratch(t) { const directory = await mkdtemp(path.join(tmpdir(), 'rex-web-picks-')); t.after(() => rm(directory, { recursive: true, force: true })); return directory; }
const everything = { filter: { hideDuplicates: false } };
async function drawn(ask, input) {
  const reply = await ask({ method: 'window', sourceID: 'picks', pane: 'main', rows: 2000, width: 1200, rules: everything, ...input });
  return decodeWindow(reply.buffer.slice(reply.byteOffset, reply.byteOffset + reply.length), 2000);
}
/** A BAM of the lines given, over chr1 and chr2 of 30,000 bases as the fixture has them. */
async function made(directory, name, lines) {
  const sam = path.join(directory, name + '.sam'), bam = path.join(directory, name + '.bam');
  await writeFile(sam, ['@HD\tVN:1.6\tSO:unsorted', '@SQ\tSN:chr1\tLN:30000', '@SQ\tSN:chr2\tLN:30000', ...lines, ''].join('\n'));
  execFileSync('samtools', ['sort', '--no-PG', '-o', bam, sam], { stdio: 'ignore' }); execFileSync('samtools', ['index', bam]);
  return bam;
}
const bases = 'ACGT'.repeat(25), quality = 'I'.repeat(100);

test('two alignments of one read that start at one base with the same flags are opened, named and picked apart', { skip }, async t => {
  const ask = engineFor(t), bam = await made(await scratch(t), 'two', [`r1\t2048\tchr1\t1501\t60\t30M70S\t*\t0\t0\t${bases}\t${quality}`,
    `r1\t2048\tchr1\t1501\t60\t20M500N20M60S\t*\t0\t0\t${bases}\t${quality}`]);
  const data = await drawn(ask, { path: bam, contig: 'chr1', start: 1400, end: 2200 }), records = [0, 1].map(i => recordAt(data, i));
  assert.equal(data.count, 2); assert.notEqual(records[0].cigarHash, records[1].cigarHash);
  assert.ok(!sameRecord(records[0], records[1])); assert.notEqual(recordKey(records[0]), recordKey(records[1]));
  const cigars = [];
  for (const [at, record] of records.entries()) {
    const read = await ask({ method: 'read', path: bam, ...record });
    assert.equal(read.end, record.end, 'the one clicked'); cigars.push(read.cigar);
    assert.equal(indexOfRecord(data, record), at);
  }
  assert.deepEqual(cigars.sort(), ['20M500N20M60S', '30M70S']);
  // A session kept before CIGARs were has a record without one, which is either.
  assert.ok(sameRecord({ ...records[1], cigarHash: undefined }, records[0]));
  assert.ok(await ask({ method: 'read', path: bam, ...records[1], cigarHash: undefined }));
  const written = await ask({ method: 'export', path: bam, contig: 'chr1', start: 1400, end: 2200, rules: everything, format: 'bam', output: bam.replace('two', 'one'),
    records: [[records[1].hash, records[1].position, records[1].flag, records[1].cigarHash]] });
  assert.equal(written.records, 1);
});

test('a view’s reads are given to a batch whole, one record for each end of each, past the rows the page holds', { skip }, async t => {
  const ask = engineFor(t), view = { contig: 'chr1', start: 2000, end: 2600 };
  assert.equal(await ask({ method: 'view-picks', sourceID: 'picks', pane: 'main', ...view }), null, 'none before the view has reads');
  // Three rows of them alone on the page.
  const page = await drawn(ask, { path: fixture, ...view, rows: 3 });
  const { total, picks } = await ask({ method: 'view-picks', sourceID: 'picks', pane: 'main', ...view });
  const lines = execFileSync('samtools', ['view', fixture, 'chr1:2001-2600'], { encoding: 'utf8', maxBuffer: 1 << 28 }).trim().split('\n').map(line => line.split('\t'));
  const ends = new Set(lines.map(([name, flag]) => `${name} ${flag & 0xc0}`));
  assert.equal(total, ends.size); assert.equal(picks.length, total); assert.ok(total > page.columns.start.length);
  assert.equal(new Set(picks.map(([, hash, , flag]) => `${hash} ${flag & 0xc0}`)).size, total);
  // Every record of the reads named, for With mates turned off with them picked.
  const [, hash] = picks[0], { picks: named } = await ask({ method: 'view-picks', sourceID: 'picks', pane: 'main', hashes: [hash] });
  const whole = await drawn(ask, { path: fixture, ...view });
  assert.equal(named.length, whole.columns.hash.filter(other => other === hash).length); assert.ok(named.every(pick => pick[1] === hash));
  assert.equal((await ask({ method: 'view-picks', sourceID: 'picks', pane: 'main', hashes: [] })).total, 0);
});

test('a batch realigns the reads of every BAM open, a read two of them hold once, and says which end each is', { skip: skip || !has('minimap2') }, async t => {
  const ask = engineFor(t), directory = await scratch(t), copy = path.join(directory, 'copy.bam');
  copyFileSync(fixture, copy); copyFileSync(fixture + '.bai', copy + '.bai');
  const sequence = execFileSync('samtools', ['faidx', reference, 'chr2:5001-5100'], { encoding: 'utf8' }).split('\n').slice(1).join('');
  const third = await made(directory, 'third', [`ONLY_HERE\t0\tchr2\t5001\t60\t100M\t*\t0\t0\t${sequence}\t${quality}`]);
  const run = bams => ask({ method: 'realign', bams, tool: 'minimap2', references: [reference], sources: ['Full read'], minimumLength: 20, reporting: { minimumScore: 30 } });
  const ends = reply => new Set(reply.outcomes.map(outcome => `${outcome.name} ${outcome.mate}`));
  await drawn(ask, { path: fixture, contig: 'chr1', start: 3000, end: 3200 });
  const { picks } = await ask({ method: 'view-picks', sourceID: 'picks', pane: 'main', contig: 'chr1', start: 3000, end: 3200 });
  const one = await run([{ path: fixture, picks }]);
  assert.equal(one.reads, picks.length); assert.deepEqual([...new Set(one.outcomes.map(outcome => outcome.mate))].sort(), ['R1', 'R2']);
  await drawn(ask, { path: third, sourceID: 'third', contig: 'chr2', start: 4900, end: 5200 });
  const { picks: others } = await ask({ method: 'view-picks', sourceID: 'third', pane: 'main', contig: 'chr2', start: 4900, end: 5200 });
  const all = await run([{ path: fixture, picks }, { path: copy, picks }, { path: third, picks: others }]);
  assert.equal(all.reads, picks.length + 1, 'the copy’s are the first’s'); assert.equal(ends(all).size, ends(one).size + 1);
  assert.ok(all.outcomes.some(outcome => outcome.name === 'ONLY_HERE' && outcome.contig === 'chr2'));
  // Picked with its mates, a read is asked for by its name at each place, and each end goes.
  const [, hash, position] = picks.find(pick => pick[3] & 0x40 && picks.some(other => other[1] === pick[1] && other[3] & 0x80));
  const [, , mate] = picks.find(pick => pick[1] === hash && pick[3] & 0x80);
  const named = await run([{ path: fixture, picks: [['chr1', hash, position], ['chr1', hash, mate]] }]);
  assert.deepEqual([...new Set(named.outcomes.map(outcome => outcome.mate))].sort(), ['R1', 'R2']);
  // No more than 2,000 a batch, over all its BAMs.
  const many = await run([{ path: fixture, picks: Array(1990).fill(picks[0]) }, { path: third, picks: Array(20).fill(others[0]) }, { path: copy, picks: [picks[1]] }]);
  assert.deepEqual([...new Set(many.outcomes.map(outcome => outcome.name))].length, 2, 'the third’s first ten, and none of the last’s');
  await assert.rejects(run([]), /No reads to realign/);
});

test('a read a BAM holds with no place is found there by its name', { skip }, async t => {
  const ask = engineFor(t), bam = await made(await scratch(t), 'unplaced', [`placed\t0\tchr1\t1501\t60\t100M\t*\t0\t0\t${bases}\t${quality}`, `lost\t77\t*\t0\t0\t*\t*\t0\t0\t${bases}\t${quality}`]);
  const unaligned = name => ask({ method: 'unaligned', path: bam, name });
  assert.equal(await unaligned('lost'), true); assert.equal(await unaligned('placed'), false); assert.equal(await unaligned('nowhere'), false);
});
