import test from 'node:test';
import assert from 'node:assert/strict';
import { readViewLink } from '../build/link.js';

// A COMPAR difference opened in REX Web: its OLD and NEW BAMs, at the variant, with a line on it. Synthetic paths.
const old = 'gs://rex-test-bucket/run-old/CLAUDETESTSAMPLE1/alignments/dna/CLAUDETESTSAMPLE1.redux.bam';
const fresh = 'gs://rex-test-bucket/run-new/CLAUDETESTSAMPLE1/alignments/dna/CLAUDETESTSAMPLE1.redux.bam';
const view = { version: 1, tabs: [{ bams: [{ path: old, label: 'OLD' }, { path: fresh, label: 'NEW' }],
  locus: { contig: 'chr7', start: 140753235, end: 140753436 }, markers: [{ contig: 'chr7', position: 140753335 }] }] };
const link = session => Buffer.from(JSON.stringify(session)).toString('base64url');

test('a link opens its gs:// BAMs where it points, under their labels, with its line', () => {
  assert.deepEqual(readViewLink(link(view)), { version: 1, activeTab: 0, tabs: [{
    bams: [{ path: old, label: 'OLD' }, { path: fresh, label: 'NEW' }],
    locus: { contig: 'chr7', start: 140753235, end: 140753436 }, markers: [{ contig: 'chr7', position: 140753335 }] }] });
});

test('a link written as plain base64, padded or percent-encoded, reads the same', () => {
  const plain = Buffer.from(JSON.stringify(view)).toString('base64');
  assert.deepEqual(readViewLink(plain), readViewLink(link(view)));
  assert.deepEqual(readViewLink(encodeURIComponent(plain)), readViewLink(link(view)));
});

test('a split\'s other half and an index named apart come through', () => {
  const tab = readViewLink(link({ tabs: [{ bams: [{ path: old, index: `${old}.bai` }], locus: { contig: 'chr7', start: 100, end: 600 },
    compare: { contig: 'chr12', start: 200, end: 700 } }] })).tabs[0];
  assert.deepEqual(tab.bams, [{ path: old, index: `${old}.bai` }]);
  assert.deepEqual(tab.compare, { contig: 'chr12', start: 200, end: 700 });
});

test('a link opens gs:// objects only', () => {
  for (const path of ['/data/sample.bam', 'file:///data/sample.bam', 'https://storage.googleapis.com/bucket/sample.bam',
    'https://bucket.storage-download.googleapis.com/sample.bam?X-Goog-Signature=0', 's3://bucket/sample.bam',
    'gs://bucket/sample.bam?alt=media', 'gs://bucket/sample.bam#x', 'gs://Bucket/sample.bam', 'gs://bucket/', 'gs:///sample.bam', 42]) {
    assert.throws(() => readViewLink(link({ tabs: [{ bams: [{ path }] }] })), /gs:\/\/ files only/, String(path));
  }
  assert.throws(() => readViewLink(link({ tabs: [{ bams: [{ path: old, index: '/data/sample.bam.bai' }] }] })), /gs:\/\/ files only/);
});

test('a link carries nothing else a session may', () => {
  const tab = { ...view.tabs[0], variants: [{ path: '/data/calls.vcf' }], tables: [{ file: { path: '/data/rows.tsv' } }], fusions: { path: '/data/f.tsv' },
    reference: { path: '/data/ref.fa' }, display: { colourBy: 'none' }, rules: { filter: { minimumMappingQuality: 255 } }, selection: [{ name: 'read' }], panel: 'settings' };
  assert.deepEqual(Object.keys(readViewLink(link({ tabs: [tab] })).tabs[0]).sort(), ['bams', 'locus', 'markers']);
});

test('labels are plain short text, and a place that is not one is left out', () => {
  const tab = readViewLink(link({ tabs: [{ bams: [{ path: old, label: '  OLD\u0007 v6.0 ' + 'x'.repeat(60) }, { path: fresh, label: 7 }],
    locus: { contig: 'chr7', start: 10, end: 10 }, compare: { contig: 'chr 7', start: 1, end: 5 },
    markers: [{ contig: 'chr7', position: -1 }, { contig: 'chr7', position: 1.5 }, ...Array.from({ length: 30 }, (_, position) => ({ contig: 'chr7', position }))] }] })).tabs[0];
  assert.equal(tab.bams[0].label, ('OLD v6.0 ' + 'x'.repeat(60)).slice(0, 40));
  assert.equal(tab.bams[1].label, undefined);
  assert.equal(tab.locus, undefined);
  assert.equal(tab.compare, undefined);
  assert.equal(tab.markers.length, 20);
  assert.deepEqual(tab.markers[0], { contig: 'chr7', position: 0 });
});

test('a link that holds no view says why', () => {
  for (const payload of ['', '%', '!!!!', link('a string'), link({}), link({ tabs: [] }), link({ tabs: [{ bams: [] }] }),
    Buffer.from([0xff, 0xfe, 0x7b]).toString('base64url')]) {
    assert.throws(() => readViewLink(payload), /holds no REX view|names no BAM/, payload);
  }
  assert.throws(() => readViewLink(link({ tabs: [{ bams: Array.from({ length: 9 }, () => ({ path: old })) }] })), /at most 8/);
  assert.throws(() => readViewLink('A'.repeat(40_000)), /too long/);
});

test('a link names the COMPAR row it came from: its key, kind, and each field OLD and NEW', () => {
  const compar = { category: 'SOMATIC_VARIANT', mismatchType: 'VALUE', key: '7:140453136 A>T SNP', gene: 'BRAF', fields: [
    { name: 'Tier', old: 'HOTSPOT', new: 'HOTSPOT', differs: false },
    { name: 'AF', old: '0.11', new: '0.18', differs: true },
    { name: 'Qual', old: 'x', new: 'y', differs: false },
    { name: 'Reported', old: true, new: 'true' },
    { name: 'TumorReads', old: 12, new: '' }] };
  const row = readViewLink(link({ tabs: [{ ...view.tabs[0], compar }] })).tabs[0].compar;
  assert.deepEqual(row, { category: 'SOMATIC_VARIANT', mismatchType: 'VALUE', key: '7:140453136 A>T SNP', gene: 'BRAF', fields: [
    { name: 'Tier', old: 'HOTSPOT', new: 'HOTSPOT', differs: false },
    { name: 'AF', old: '0.11', new: '0.18', differs: true },
    { name: 'Qual', old: 'x', new: 'y', differs: false },
    { name: 'Reported', old: 'true', new: 'true', differs: false },
    { name: 'TumorReads', old: '12', new: '', differs: true }] }, 'COMPAR says what differs; without its word, OLD and NEW are compared');
  assert.equal(readViewLink(link(view)).tabs[0].compar, undefined, 'a link with no row has no card');
});

test('a COMPAR row is plain text, cut short, and needs a key', () => {
  const fields = Array.from({ length: 100 }, (_, i) => ({ name: `F${i}`, old: i ? 'v' : 'v'.repeat(400), new: { nested: true } }));
  const row = readViewLink(link({ tabs: [{ ...view.tabs[0], compar: { key: 'K\u0007ey', category: 7, fields: [...fields, { old: 'a' }] } }] })).tabs[0].compar;
  assert.equal(row.key, 'K ey');
  assert.equal(row.category, '7');
  assert.equal(row.fields.length, 80);
  assert.equal(row.fields[0].old.length, 300);
  assert.equal(row.fields[0].new, '');
  assert.equal(readViewLink(link({ tabs: [{ ...view.tabs[0], compar: { fields } }] })).tabs[0].compar, undefined);
});
