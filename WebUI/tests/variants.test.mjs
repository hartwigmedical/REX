import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { gzipSync } from 'node:zlib';
import { NativeEngine } from '../server.mjs';
import { drawVariants, eventKept, eventKey, svColumns, svDetails, svMatches, variantCard, variantSummary, byQuality } from '../build/variants.js';
import { fusionColumns, fusionMatches } from '../build/fusions.js';
import { placeShown, placeSought, setCoordinateBase } from '../build/ui.js';
import { theme } from '../build/render.js';

// Variants, SVs and fusions as their tracks, cards, tables and search boxes have them: made-up files, no real data.
const skip = !process.env.REX_WEB_FIXTURE;
/** A made-up VCF read by the engine: its events, and what its track draws of chr1:1-10,000. */
async function opened(t, rows, header = [], { name = 'calls.vcf', written = text => text } = {}) {
  const directory = await mkdtemp(path.join(tmpdir(), 'rex-web-variants-')), file = path.join(directory, name);
  t.after(() => rm(directory, { recursive: true, force: true }));
  await writeFile(file, written(['##fileformat=VCFv4.2', '##contig=<ID=chr1,length=30000>', '##FILTER=<ID=LOW,Description="low">', ...header, '#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO', ...rows, ''].join('\n')));
  const engine = new NativeEngine(process.env.REX_ENGINE); t.after(() => engine.close());
  const events = (await engine.request({ method: 'structural-variants', path: file })).result;
  return { events, drawn: (await engine.request({ method: 'track', path: file, contig: 'chr1', start: 0, end: 10_000 })).result };
}
const structural = ['##INFO=<ID=SVTYPE,Number=1,Type=String,Description="Type">', '##INFO=<ID=END,Number=1,Type=Integer,Description="End">'];
/** A canvas that keeps the rects filled on it. */
function canvas() {
  const rects = [], context = new Proxy({}, { set: () => true, get: (_, key) => key === 'measureText' ? text => ({ width: String(text).length * 6 }) : key === 'fillRect' ? (...rect) => rects.push(rect) : () => {} });
  globalThis.window = { devicePixelRatio: 1 };
  return { rects, width: 0, height: 0, style: {}, getContext: () => context };
}

test('a deletion is drawn over the bases it deletes, and a card gives a call’s ID and QUAL as its record does', { skip }, async t => {
  const { drawn: [deletion, snv, huge] } = await opened(t, ['chr1\t1001\trs1\tATTT\tA\t50.7\tPASS\t.', 'chr1\t1101\t.\tA\tC\t.\tLOW\t.', 'chr1\t1201\t.\tA\tC\tinf\tPASS\t.']);
  // Written on the base before it, chr1:1,001, it deletes 1,002 to 1,004.
  assert.deepEqual([deletion.start, deletion.firstBase, deletion.end], [1000, 1001, 1004]);
  const [hit] = drawVariants(canvas(), [deletion], { contig: 'chr1', start: 1000, end: 1010 }, 1000, 40, theme({ dark: false }), 'light', null);
  assert.deepEqual([hit.x0 + 3, hit.x1 - 3], [100, 400], 'three bases of a hundred points, from the second in view');
  const card = variantCard(deletion, undefined);
  assert.match(card, />rs1</); assert.doesNotMatch(card, /ATTT>A|ATTT&gt;A/, 'its ID, and not the name REX keeps for it');
  assert.match(card, /QUAL 50/); assert.equal(variantSummary(deletion).split(' ').at(-2), 'rs1');
  assert.deepEqual([snv.quality, snv.qualityText], [null, null]);
  assert.match(variantCard(snv, undefined), /No QUAL/); assert.doesNotMatch(variantCard(snv, undefined), /QUAL 0|>\.</);
  assert.equal(huge.qualityText, 'inf'); assert.ok(huge.quality > 1e300, 'a QUAL past any number is above every other, not missing');
  assert.deepEqual([snv, deletion, huge].sort(byQuality), [huge, deletion, snv], 'and none is below every other');
});

test('SV events with no ID, or one ID between two, are told apart by where they are in their file', { skip }, async t => {
  const { events: { variants }, drawn } = await opened(t, ['chr1\t1501\t.\tN\t<DEL>\t.\tPASS\tSVTYPE=DEL;END=1800', 'chr1\t2501\t.\tN\t<DEL>\t40\tPASS\tSVTYPE=DEL;END=2800',
    'chr1\t3501\ttwice\tN\t<DUP>\t30\tPASS\tSVTYPE=DUP;END=3800', 'chr1\t4501\ttwice\tN\t<DUP>\t30\tPASS\tSVTYPE=DUP;END=4800'], structural);
  assert.equal(new Set(variants.map(eventKey)).size, 4);
  // Each mark on the track opens the event it was drawn for.
  assert.deepEqual(drawn.map(mark => variants.find(event => event.key === mark.structural).start.position), [1501, 2501, 3501, 4501]);
  assert.equal(new Set(drawn.map(mark => mark.id)).size, 4, 'and each is the one selected when clicked');
  // Two files' events of one place in each are not one event either.
  assert.notEqual(eventKey({ ...variants[0], file: '/a.vcf' }), eventKey({ ...variants[0], file: '/b.vcf' }));
  // A session finds its event again by its ID and its place.
  assert.equal(eventKept(variants, { id: '.', contig: 'chr1', position: 2501 }), variants[1]);
  assert.equal(eventKept(variants, { id: 'twice', contig: 'chr1', position: 4501 }), variants[3]);
  assert.equal(eventKept(variants, { id: 'twice', contig: 'chr1', position: 999 }), undefined); assert.equal(eventKept(variants, undefined), undefined);
  // One with no ID has no ID line, and one with no QUAL an empty cell rather than a 0.
  assert.doesNotMatch(svDetails(variants[0]), />ID</); assert.match(svDetails(variants[2]), />ID</);
  const quality = svColumns('light').find(column => column.key === 'QUAL');
  assert.equal(quality.cell(variants[0]), ''); assert.equal(quality.cell(variants[1]), '40'); assert.ok(quality.value(variants[0]) < quality.value(variants[1]));
});

test('a VCF that cannot be read to its end says how many of its records could', { skip }, async t => {
  const calls = Array.from({ length: 3000 }, (_, i) => `chr1\t${i * 9 + 1}\t.\tA\tC\t${i % 97}\tPASS\t.`);
  assert.equal((await opened(t, calls)).events.damagedAfter, null);
  const { events, drawn } = await opened(t, [...calls.slice(0, 2), 'chr1\tnowhere\t.\tA\tC\t30\tPASS\t.', ...calls.slice(3)]);
  assert.equal(events.damagedAfter, 2); assert.equal(drawn.length, 2);
  // An SV caller's, cut off as a copy that stopped part way is.
  const deletions = Array.from({ length: 3000 }, (_, i) => `chr1\t${i * 9 + 1}\td${i}\tN\t<DEL>\t${i % 97}\tPASS\tSVTYPE=DEL;END=${i * 9 + 60}`), zipped = { name: 'calls.vcf.gz', written: gzipSync };
  assert.equal((await opened(t, deletions, structural, zipped)).events.damagedAfter, null);
  const cut = (await opened(t, deletions, structural, { ...zipped, written: text => { const whole = gzipSync(text); return whole.subarray(0, whole.length >> 1); } })).events;
  assert.ok(cut.structural && cut.damagedAfter > 100 && cut.damagedAfter < 2900 && cut.variants.length === cut.damagedAfter, `${cut.damagedAfter} read, ${cut.variants.length} listed`);
});

test('a search for a place is nothing yet while only its colon or comma is typed, and finds as the page counts', t => {
  t.after(() => setCoordinateBase('1-based'));
  const end = (contig, position) => ({ contig, position, orientation: 1, edge: position });
  const event = { kind: 'DEL', start: end('chr1', 5000), end: end('chr2', 90_000) };
  const fusion = { up: { gene: 'GENEA', chromosome: 'chr1', position: 5000 }, down: { gene: 'GENEB', chromosome: 'chr2', position: 90_000 } };
  for (const matches of [text => svMatches(event, text), text => fusionMatches(fusion, text)]) {
    for (const nothing of ['', ' ', ':', ',', ' : ', ',,']) assert.equal(matches(nothing), true, JSON.stringify(nothing));
    for (const found of ['1:', 'chr1:', 'chr1', '1', 'CHR2', 'chr1:5,000', '1:4001', 'chr1:5000-', 'chr1:5000-5000', 'chr2:89,000-91,000']) assert.equal(matches(found), true, found);
    for (const missed of ['3', 'chr3:', 'chr1:7000', 'chr1:5001-6000', 'chr1:90000', 'chr1:x']) assert.equal(matches(missed), false, missed);
    // Counting from 0, the same base is 4,999.
    setCoordinateBase('0-based');
    assert.equal(matches('chr1:4999-4999'), true); assert.equal(matches('chr1:5000-5000'), false);
    setCoordinateBase('1-based');
  }
  assert.equal(svMatches(event, 'del'), true); assert.equal(fusionMatches(fusion, 'geneb'), true); assert.equal(fusionMatches(fusion, 'genec'), false);
  assert.equal(placeSought(':'), null); assert.deepEqual(placeSought('chr1:'), { chromosome: '1', between: null });
});

test('every place a card or a table gives is counted from 0 when Count from is 0', t => {
  t.after(() => setCoordinateBase('1-based'));
  const event = { key: 0, id: 'e', kind: 'DEL', start: { contig: 'chr1', position: 1501, orientation: 1, edge: 1501 }, end: { contig: 'chr1', position: 1800, orientation: -1, edge: 1799 },
    quality: 5, qualityText: '5', filter: 'PASS', homology: '', inserted: '', support: null, length: 299, label: 'DEL', fields: [] };
  const mark = { id: 'm', name: '.', contig: 'chr1', start: 1500, end: 1501, firstBase: 1500, label: 'BND chr2:1,234', kind: 'BND', interval: false, pass: true, filter: 'PASS', quality: 5, qualityText: '5',
    reference: 'A', alternate: 'A[chr2:1234[', mate: 'chr2:1,234', structural: null };
  const fusion = { up: { gene: 'GENEA', chromosome: 'chr1', position: 1501 }, down: { gene: 'GENEB', chromosome: 'chr2', position: 1800 } };
  const said = () => [svDetails(event), variantCard(mark, undefined), variantSummary(mark), ...svColumns('light').filter(column => /^POS/.test(column.key)).map(column => column.cell(event)),
    ...fusionColumns().filter(column => /POS|BREAK/.test(column.key)).map(column => column.cell(fusion))].join('\n');
  const fromOne = said(), one = ['1,501', '1,800', '1,234'], zero = ['1,500', '1,799', '1,233'];
  for (const place of one) assert.ok(fromOne.includes(place), place); for (const place of zero) assert.ok(!fromOne.includes(place), place);
  setCoordinateBase('0-based');
  const fromZero = said();
  for (const place of zero) assert.ok(fromZero.includes(place), place); for (const place of one) assert.ok(!fromZero.includes(place), place);
  assert.equal(placeShown('INS 12 bp'), 'INS 12 bp', 'a label with no place in it is left as it is');
});
