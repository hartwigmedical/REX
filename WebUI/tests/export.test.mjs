import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { NativeEngine } from '../server.mjs';
import { decodeWindow } from '../build/data.js';

// What Export writes, asked for as its panel asks and checked with samtools: over the synthetic fixture, with no real
// data and no network.
const fixture = process.env.REX_WEB_FIXTURE, skip = !fixture;
const view = { contig: 'chr1', start: 1500, end: 2500 }, everything = { filter: { hideDuplicates: false } };
function engineFor(t) {
  const engine = new NativeEngine(process.env.REX_ENGINE, { env: { ...process.env, REX_WEB_REFERENCE: fixture.replace(/\.bam$/, '.fa') } });
  t.after(() => engine.close());
  return async input => (await engine.request(input)).result;
}
async function scratch(t) { const directory = await mkdtemp(path.join(tmpdir(), 'rex-web-export-')); t.after(() => rm(directory, { recursive: true, force: true })); return directory; }
/** A BAM's records as samtools prints them, in an order that is the same however they were written. */
const records = (...args) => execFileSync('samtools', ['view', ...args], { encoding: 'utf8', maxBuffer: 1 << 28 }).trim().split('\n').filter(Boolean).sort();
/** The window the page draws, asked for as it asks. */
async function drawn(ask, input) {
  const reply = await ask({ method: 'window', path: fixture, sourceID: 'drawn', rows: 2000, width: 1200, ...view, ...input });
  return decodeWindow(reply.buffer.slice(reply.byteOffset, reply.byteOffset + reply.length), 2000);
}

test('a view is exported as it is drawn: by every rule of the Filter panel, with the reads pinned to its top', { skip }, async t => {
  const ask = engineFor(t), output = path.join(await scratch(t), 'view.bam');
  const c = (await drawn(ask, { rules: everything })).columns;
  // A duplicate of MAPQ under 30 with no clip: every rule below hides it.
  const hidden = c.hash.find((hash, i) => c.flag[i] & 0x400 && c.mapq[i] < 30 && c.drawnFrom[i] === c.start[i] && c.drawnTo[i] === c.end[i]);
  assert.ok(hidden);
  const written = new Set();
  for (const filter of [{ hideDuplicates: true }, { hideDuplicates: true, requireSoftClip: true }, { hideDuplicates: true, minimumMappingQuality: 30 },
    { hideDuplicates: true, expression: 'cigar =~ "D"' }]) {
    for (const pinned of [[], [hidden]]) for (const unmapped of [true, false]) {
      const asked = { rules: { filter }, pinned, unmapped }, shown = await drawn(ask, asked);
      const { records: count } = await ask({ method: 'export', path: fixture, ...view, ...asked, format: 'bam', output, replace: true });
      assert.equal(count, shown.count, `${JSON.stringify(asked)}`);
      assert.equal(records(output).length, count);
      written.add(count);
    }
  }
  assert.ok(written.size > 6, 'the rules hide reads, and what is pinned and unmapped counts');
});

test('reads picked one by one are exported alone wherever they were seen, and with their mates in full', { skip }, async t => {
  const ask = engineFor(t), output = path.join(await scratch(t), 'picked.bam');
  const c = (await drawn(ask, { rules: everything })).columns;
  const save = input => ask({ method: 'export', path: fixture, ...view, rules: everything, format: 'bam', output, replace: true, ...input });
  // A read whose mate is in view beside it, both ends of it aligned.
  const at = c.hash.findIndex((hash, i) => (c.flag[i] & 0xf4f) === 0x43 && c.hash.filter(other => other === hash).length === 2);
  const record = [c.hash[at], c.start[at], c.flag[at], c.cigarHash[at]];
  assert.equal((await save({ records: [record] })).records, 1);
  assert.equal(Number(records(output)[0].split('\t')[1]), c.flag[at], 'the end picked, not its mate');
  assert.equal((await save({ hashes: [c.hash[at]] })).records, 2, 'With mates on, both');
  // Picked before a pan or a zoom, it is still written, from where it was seen.
  const elsewhere = { contig: 'chr2', start: 20_000, end: 20_100 };
  assert.equal((await save({ ...elsewhere, records: [record] })).records, 0);
  assert.equal((await save({ ...elsewhere, records: [record], places: [['chr1', c.start[at], c.start[at] + 1]] })).records, 1);
  // However wide the view has become since.
  assert.equal((await save({ contig: 'chr1', start: 0, end: 30_000, records: [record] })).records, 1);
  // A hidden read picked is written: only the panel's duplicates and MAPQ stand.
  assert.equal((await save({ records: [record], rules: { filter: { hideDuplicates: false, requireSoftClip: true } } })).records, 1);
  assert.equal((await save({ records: [record], rules: { filter: { minimumMappingQuality: 255 } } })).records, 0);
  // Nothing picked is nothing to write, never everything in view.
  for (const none of [{ records: [] }, { hashes: [] }, { names: [] }]) await assert.rejects(save(none), /No reads were given to export/);
});

test('the samtools line Export shows writes the reads Export writes', { skip }, async t => {
  const ask = engineFor(t), directory = await scratch(t), output = path.join(directory, 'mine.bam'), other = path.join(directory, 'theirs.bam');
  const names = ['SYNTHETIC_000100', 'SYNTHETIC_000101', 'SYNTHETIC_000200'];
  for (const asked of [{ rules: { filter: { hideDuplicates: true, requireSoftClip: true } }, unmapped: true }, { rules: { filter: { minimumMappingQuality: 20 } }, unmapped: false, supplementary: false },
    { rules: everything, names }]) {
    const input = { path: fixture, ...view, ...asked, format: 'bam', output };
    const { samtools, notes } = await ask({ method: 'export-preview', ...input });
    assert.deepEqual(notes, ['Copy this to apply the same selection to other BAMs.']);
    const written = await ask({ method: 'export', ...input, replace: true });
    // Run as it is copied, but into a file of its own: with names, from the list written beside the BAM.
    execFileSync('sh', ['-c', samtools.replaceAll(output, other)]);
    assert.deepEqual(records(other), records(output)); assert.ok(written.records > 0);
  }
  assert.equal(readFileSync(path.join(directory, 'mine.readnames.txt'), 'utf8'), names.join('\n') + '\n');
});

test('the samtools line has no signed URL’s signature, and where there can be none it says why', { skip }, async t => {
  const ask = engineFor(t), preview = input => ask({ method: 'export-preview', ...view, rules: everything, output: '/tmp/out.bam', ...input });
  const signed = await preview({ path: 'https://bucket.example.org/a%20b.bam?X-Goog-Credential=who&X-Goog-Signature=MADEUPSIGNATURE' });
  assert.doesNotMatch(JSON.stringify(signed), /MADEUPSIGNATURE|X-Goog/); assert.match(signed.samtools, /https:\/\/bucket\.example\.org\/a%20b\.bam/);
  assert.ok(signed.notes.some(note => /without its signature, which lets anyone read the file/.test(note)));
  const alone = await preview({ path: fixture, records: [['0123456789abcdef', 1500, 0, 0]] });
  assert.equal(alone.samtools, null); assert.deepEqual(alone.notes, ['No samtools line writes the same reads: samtools picks reads by name, with every record they have, not one by one.']);
  assert.ok((await preview({ path: fixture, pinned: ['0123456789abcdef'] })).notes.some(note => /pinned to the top are exported whatever Filter hides/.test(note)));
});

test('an export, or a slice, whose index or list of names could not be written says so', { skip }, async t => {
  const ask = engineFor(t), directory = await scratch(t), source = path.join(directory, 'long.bam'), output = path.join(directory, 'reads.bam');
  // Made up: a read further along its contig than a .bai can say, so the copy's index cannot be made; its own is a .csi.
  await writeFile(path.join(directory, 'long.sam'), `@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:600000000\nr1\t0\tchr1\t540000001\t60\t50M\t*\t0\t0\t${'ACGTA'.repeat(10)}\t${'I'.repeat(50)}\n`);
  execFileSync('samtools', ['view', '-b', '-o', source, path.join(directory, 'long.sam')]); execFileSync('samtools', ['index', '-c', source]);
  const there = { path: source, contig: 'chr1', start: 539_999_000, end: 540_001_000 };
  // A folder where the list of names would go, with a file in it, which nothing REX writes takes the place of.
  await mkdir(path.join(directory, 'reads.readnames.txt', 'kept'), { recursive: true });
  const written = await ask({ method: 'export', ...there, rules: everything, names: ['r1'], format: 'bam', output, replace: true });
  assert.equal(written.records, 1); assert.equal(records(output).length, 1, 'the BAM itself is whole');
  assert.equal(written.index, null); assert.ok(written.namesProblem);
  const slice = path.join(directory, 'slice.bam'), sliced = await ask({ method: 'slice', ...there, regions: 'chr1:539,999,001-540,001,000', output: slice });
  assert.equal(sliced.records, 1); assert.equal(sliced.index, null);
  // Where one can be made, it is said where it is.
  const whole = path.join(directory, 'whole.bam');
  assert.equal((await ask({ method: 'slice', path: fixture, ...view, regions: 'chr1:1,501-1,600', output: whole })).index, whole + '.bai');
});
