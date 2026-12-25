import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { parseLocus, displayLocus, panLocus, syntheticWindow, hitRead, baseAt, safeSession, alignmentIndexNames, cursorPositionAt, decodeWindow, ultimaPerBase, recordAt, recordKey, placeName, MARK_MISMATCH } from '../build/data.js';
import { drawReads, drawReference, drawRuler, drawCentre, defaultColours, readColour, rulerTickStep, themes, mappingQualityLevel, mappingQualityAlpha, mappingQualityShaded, readTip, cutRect } from '../build/render.js';
import { ZoomScale, Scale, READ_SPAN_LIMIT, forgiving } from '../build/data.js';
import { drawCoverage, insertionMarks, insertionMarkAt, markStrip } from '../build/render.js';
import { locationOf, copyPathHelp } from '../build/ui.js';

const locus = { contig: 'chr1', start: 1000, end: 3000 };
const digest = value => createHash('sha256').update(JSON.stringify(value, (key, item) => ArrayBuffer.isView(item) ? Array.from(item) : item)).digest('hex');
function recorder() {
  const commands = [];
  const context = new Proxy({}, { set(target, key, value) { commands.push(['set', key, value]); return true; }, get(target, key) { return key === 'measureText' ? text => ({ width: String(text).length * 6 }) : (...args) => commands.push([key, ...args]); } });
  globalThis.window = { devicePixelRatio: 1 };
  globalThis.Path2D = class { constructor() { this.parts = []; } rect(...args) { this.parts.push(['rect', ...args]); } moveTo(...args) { this.parts.push(['moveTo', ...args]); } lineTo(...args) { this.parts.push(['lineTo', ...args]); } };
  return { commands, canvas: { width: 0, height: 0, style: {}, getContext: () => context } };
}
const settings = { rowHeight: 13, bases: 'all', clips: true, clipBases: 'mismatches', mismatchStyle: 'both', pairs: false, dark: false, shadeBy: 'None', mapqShade: { low: 0, high: 60, top: 60 }, colourBy: 'Strand', colours: defaultColours };

test('the locus box reads regions as desktop REX does, in zero-based half-open coordinates', () => {
  const contigs = [{ name: 'chr1', length: 5000 }, { name: 'HLA-A*01:01:01:01', length: 3500 }];
  assert.deepEqual(parseLocus('chr1:1,001-3,000'), locus);
  assert.deepEqual(parseLocus('1:1001-3000', contigs), locus);
  assert.deepEqual(parseLocus('chr1:1001..3000', contigs), locus);
  assert.deepEqual(parseLocus('chr1:1001+2000', contigs), { contig: 'chr1', start: 1000, end: 3001 });
  assert.deepEqual(parseLocus('chr1:2000', contigs), { contig: 'chr1', start: 1749, end: 2250 }, 'a position opens 501 bases around it');
  assert.deepEqual(parseLocus('chr1', contigs), { contig: 'chr1', start: 0, end: 5000 }, 'a contig alone is all of it');
  assert.deepEqual(parseLocus('HLA-A*01:01:01:01:11-20', contigs), { contig: 'HLA-A*01:01:01:01', start: 10, end: 20 });
  assert.throws(() => parseLocus('chr1:0-100', contigs), /region such as/);
  assert.throws(() => parseLocus('chr2:1-100', contigs), /not in/);
  assert.deepEqual(panLocus({ contig: 'chr1', start: 0, end: 100 }, -200, 500), { contig: 'chr1', start: 0, end: 100 });
});

test('the region box forgives slips with the colon and with spaces once the text fails as written, as GBCore\'s Locus.parse', () => {
  const contigs = [{ name: 'chr1', length: 5000 }, { name: 'HLA-A*01:01:01:01', length: 3500 }], wanted = { contig: 'chr1', start: 99, end: 200 };
  for (const text of ['chr1 : 100-200', 'chr1 :100-200', 'chr1;100-200', 'chr 1:100-200', 'chr1 100 200', 'chr1: 100-200', 'chr1: 100 -200', 'chr1 100 - 200']) {
    assert.deepEqual(parseLocus(text, contigs), wanted, JSON.stringify(text));
  }
  // A contig whose name holds colons is still read whole.
  assert.deepEqual(parseLocus('HLA-A*01:01:01:01 : 100-200', contigs), { contig: 'HLA-A*01:01:01:01', start: 99, end: 200 });
  assert.equal(forgiving('chr 17 ; 7,668,000 - 7,688,000'), 'chr17:7,668,000 - 7,688,000');
  // What fails both ways says what it said as written.
  assert.throws(() => parseLocus('chr2;100-200', contigs), /Contig chr2;100-200 is not in this source/);
});

test('with positions shown from 0, the region box shows and reads them from 0, the end inclusive, as desktop REX does', () => {
  const contigs = [{ name: 'chr1', length: 5000 }];
  assert.equal(displayLocus(locus), 'chr1:1,001-3,000');
  assert.equal(displayLocus(locus, 0), 'chr1:1,000-2,999');
  assert.deepEqual(parseLocus(displayLocus(locus, 0), contigs, 0), locus, 'what the box shows reads back as the view');
  assert.deepEqual(parseLocus('chr1:0-0', contigs, 0), { contig: 'chr1', start: 0, end: 1 }, 'the first base is 0');
  assert.deepEqual(parseLocus('chr1:1000+2000', contigs, 0), { contig: 'chr1', start: 1000, end: 3001 });
  assert.deepEqual(parseLocus('chr1:2000', contigs, 0), { contig: 'chr1', start: 1750, end: 2251 });
  assert.throws(() => parseLocus('chr1:x-100', contigs, 0), /region such as/);
  assert.throws(() => parseLocus('chr1:5000-5001', contigs, 0), /past the end/, 'the last base of a 5,000 base contig is 4,999');
});

test('synthetic windows and their drawing commands are repeatable', () => {
  const a = syntheticWindow(locus), b = syntheticWindow(locus);
  assert.equal(digest(a), digest(b));
  assert.ok(a.columns.start instanceof Int32Array && a.columns.flag instanceof Uint16Array);
  const { commands, canvas } = recorder();
  drawReads(canvas, a, { region: locus, width: 1000, height: 350, scrollTop: 0, settings, selected: new Set() });
  const first = digest(commands); commands.length = 0;
  drawReads(canvas, a, { region: locus, width: 1000, height: 350, scrollTop: 0, settings, selected: new Set() });
  assert.equal(digest(commands), first);
  assert.ok(commands.filter(x => x[0] === 'fill').length >= 3);
});

test('hit testing follows clipping visibility and excludes the end coordinate', () => {
  const data = syntheticWindow(locus), c = data.columns;
  const i = c.drawnFrom.findIndex((value, index) => value < c.start[index]);
  assert.ok(i >= 0);
  assert.equal(hitRead(data, c.drawnFrom[i], c.row[i], true), i);
  assert.notEqual(hitRead(data, c.drawnFrom[i], c.row[i], false), i);
  assert.notEqual(hitRead(data, c.drawnTo[i], c.row[i], true), i);
  assert.equal(baseAt(data, i, c.drawnFrom[i]).clipped, true);
  assert.equal(baseAt(data, i, c.start[i]).clipped, false);
});

test('a binary window decodes in place, with name hashes as 16 hexadecimal digits', () => {
  // One read, chr1:101-110, 10M, with one marked base, laid out as WebWindowEncoder.swift writes it.
  const header = { version: 1, locus: { contig: 'chr1', start: 100, end: 120 }, count: 1, rows: 1, rowFrom: 0, omitted: 0, downsampled: 0, coverageBin: 1, nativeMs: 0, memoryBytes: 0,
    bases: 'mismatch', groups: [], reads: 1, segments: 1, marks: 1, coverageLength: 2, referenceLength: 3 };
  let json = JSON.stringify(header); while ((json.length + 4) % 4) json += ' ';
  const words = [], bytes = [];
  const int32 = (...values) => words.push(...values.map(v => ['i', v])), uint32 = (...values) => words.push(...values.map(v => ['u', v]));
  int32(100, 110, 0, 100, 110, -1, 0); uint32(0xffffffff, 0x00000001, 0xfffffff7); int32(0, 1, 0, 1, 100, 110, 0, 10, 105, 7, 9);
  const head = Buffer.alloc(4 + json.length); head.writeUInt32LE(json.length, 0); head.write(json, 4, 'latin1');
  const body = Buffer.alloc(words.length * 4); words.forEach(([kind, value], at) => kind === 'i' ? body.writeInt32LE(value, at * 4) : body.writeUInt32LE(value, at * 4));
  // Colours, flag, MAPQ, facing, mate chromosome, group and hard clips; the segment's operation; the mark's base, kind and quality; the reference.
  const tail = [[1, 2, 3, 255], [16, 0, 0, 0], [60, 0, 0, 0], [0, 0, 0, 0], [254, 0, 0, 0], [255, 0, 0, 0], [0, 0, 0, 0], [77, 0, 0, 0], [84, 0, 0, 0], [MARK_MISMATCH, 0, 0, 0], [30, 0, 0, 0], [65, 67, 71, 0]];
  for (const part of tail) bytes.push(...part);
  const buffer = Buffer.concat([head, body, Buffer.from(bytes)]);
  const data = decodeWindow(buffer.buffer.slice(buffer.byteOffset, buffer.byteOffset + buffer.length), 50);
  assert.deepEqual([...data.columns.start], [100]); assert.deepEqual([...data.columns.end], [110]);
  assert.deepEqual(data.columns.hash, ['ffffffff00000001']); assert.deepEqual([...data.columns.cigarHash], [0xfffffff7]);
  assert.equal(data.columns.flag[0], 16); assert.equal(data.columns.mapq[0], 60);
  assert.equal(String.fromCharCode(data.columns.segmentOperation[0]), 'M');
  assert.equal(data.columns.markPosition[0], 105); assert.equal(String.fromCharCode(data.columns.markBase[0]), 'T'); assert.equal(data.columns.markQuality[0], 30);
  assert.deepEqual([...data.coverage], [7, 9]); assert.equal(data.reference, 'ACG'); assert.equal(data.pageRows, 50);
  assert.deepEqual(baseAt(data, 0, 105), { base: 'T', clipped: false, queryOffset: 5 });
});

test('an Ultima read’s indel qualities follow the reference, one a segment, when the header says there are some', () => {
  // One read, chr1:101-110, 5M1D5M: no marks, no coverage and no reference, then the three segments' qualities.
  const header = { version: 1, locus: { contig: 'chr1', start: 100, end: 120 }, count: 1, rows: 1, rowFrom: 0, omitted: 0, downsampled: 0, coverageBin: 1, nativeMs: 0, memoryBytes: 0,
    bases: 'mismatch', groups: [], reads: 1, segments: 3, marks: 0, coverageLength: 0, referenceLength: 0, indelQualities: 3 };
  let json = JSON.stringify(header); while ((json.length + 4) % 4) json += ' ';
  const head = Buffer.alloc(4 + json.length); head.writeUInt32LE(json.length, 0); head.write(json, 4, 'latin1');
  const words = [100, 111, 0, 100, 111, -1, 0, 0, 1, 7, 0, 3, 0, 0, 100, 105, 106, 105, 106, 111, 0, -1, 5, 5, 0, 5];
  const body = Buffer.alloc(words.length * 4); words.forEach((value, at) => at >= 7 && at <= 9 ? body.writeUInt32LE(value, at * 4) : body.writeInt32LE(value, at * 4));
  // Colours, flag, MAPQ, facing, mate chromosome, group and hard clips; the segments' operations; their qualities.
  const tail = [[0, 0, 0, 0], [0, 0, 0, 0], [60, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [255, 0, 0, 0], [0, 0, 0, 0], [77, 68, 77, 0], [255, 17, 255, 0]].flat();
  const buffer = Buffer.concat([head, body, Buffer.from(tail)]);
  const data = decodeWindow(buffer.buffer.slice(buffer.byteOffset, buffer.byteOffset + buffer.length));
  assert.deepEqual([...data.columns.segmentOperation].map(code => String.fromCharCode(code)), ['M', 'D', 'M']);
  assert.deepEqual([...data.columns.segmentQuality], [255, 17, 255]);
});

/** Two reads at chr1:1,001-1,021, 10M1D10M in row 0 and 10M2I10M in row 1, their segments' indel qualities as given. */
function indelWindow(qualities) {
  const n = 2, codes = text => Uint8Array.from(text, letter => letter.charCodeAt(0));
  const columns = {
    start: Int32Array.from([1000, 1000]), end: Int32Array.from([1021, 1020]), row: Int32Array.from([0, 1]), drawnFrom: Int32Array.from([1000, 1000]), drawnTo: Int32Array.from([1021, 1020]),
    mateAhead: new Int32Array(n).fill(-1), insertSize: new Int32Array(n), hash: ['0000000000000001', '0000000000000002'], cigarHash: Uint32Array.from([1, 2]),
    segmentOffsets: Int32Array.from([0, 3, 6]), markOffsets: Int32Array.from([0, 0, 0]),
    segmentStart: Int32Array.from([1000, 1010, 1011, 1000, 1010, 1010]), segmentEnd: Int32Array.from([1010, 1011, 1021, 1010, 1010, 1020]),
    segmentQuery: Int32Array.from([0, -1, 10, 0, 10, 12]), segmentLength: Int32Array.from([10, 0, 10, 10, 2, 10]), segmentOperation: codes('MDMMIM'),
    markPosition: new Int32Array(0), markBase: new Uint8Array(0), markKind: new Uint8Array(0), markQuality: new Uint8Array(0), segmentQuality: Uint8Array.from(qualities),
    colours: new Uint8Array(4 * n), flag: new Uint16Array(n), mapq: Uint8Array.from([60, 60]), facing: new Uint8Array(n).fill(4), mateChromosome: new Uint8Array(n),
    group: new Uint8Array(n).fill(255), hardClips: new Uint8Array(n),
  };
  return { version: 1, locus: { contig: 'chr1', start: 990, end: 1030 }, count: n, rows: 2, rowFrom: 0, omitted: 0, downsampled: 0, coverageBin: 1, nativeMs: 0, memoryBytes: 0,
    bases: 'mismatch', groups: [], reads: n, segments: 6, marks: 0, coverageLength: 0, referenceLength: 0, indelQualities: qualities.length, columns, coverage: new Int32Array(0), reference: '', pageRows: 100 };
}
/** The rects filled in each colour, by colour. */
function filledRects(commands) {
  const rects = new Map(); let colour = '';
  for (const command of commands) {
    if (command[0] === 'set' && command[1] === 'fillStyle') colour = command[2];
    else if (command[0] === 'fill' && command[1]?.parts) rects.set(colour, [...(rects.get(colour) ?? []), ...command[1].parts.filter(part => part[0] === 'rect').map(part => part.slice(1))]);
  }
  return rects;
}

test('one of two alignments of a read that start at one base with the same flags is outlined alone when it is picked alone', () => {
  const data = indelWindow([255, 255, 255, 255, 255, 255]); data.columns.hash.fill('0000000000000001');
  const outlined = (...picked) => {
    const { commands, canvas } = recorder(); let colour = '', parts = 0;
    drawReads(canvas, data, { region: { contig: 'chr1', start: 990, end: 1030 }, width: 400, height: 200, scrollTop: 0, top: 0, settings, byRecord: true, selected: new Set(picked.map(i => recordKey(recordAt(data, i)))) });
    for (const [name, key, value] of commands) if (name === 'set' && key === 'fillStyle') colour = value; else if (name === 'fill' && key?.parts && colour === themes.light.selection) parts += key.parts.length;
    return parts;
  };
  assert.equal(outlined(), 0); assert.ok(outlined(0) > 0); assert.equal(outlined(0, 1), 2 * outlined(0)); assert.equal(outlined(1), outlined(0));
});

test('an Ultima read marks a deletion with a tick along it and an insertion with a bar up it, blue at Q0 to red at Q40', () => {
  const draw = (qualities, region = { contig: 'chr1', start: 990, end: 1030 }, options = {}) => {
    const { commands, canvas } = recorder();
    drawReads(canvas, indelWindow(qualities), { region, width: 400, height: 200, scrollTop: 0, top: 0, settings, selected: new Set(), ...options });
    return filledRects(commands);
  };
  // A base is 10 points wide and a bar 10 tall: the deletion's base runs from 200 to 210, the insertion is at 200.
  const marked = draw([255, 0, 255, 255, 40, 255]);
  assert.deepEqual(marked.get('rgb(0,0,255)'), [[201, -1, 3, 12]], 'Q0: a tick at the deletion\'s left, a point over and under the row');
  assert.deepEqual(marked.get('rgb(255,0,0)'), [[196, 12, 8, 4]], 'Q40: a bar 8 wide at the top of the insertion\'s row');
  assert.ok(marked.get('#ffffff').some(([x, , width]) => x === 195 && width === 10), 'the bar edged in the background\'s colour');
  const middle = draw([255, 20, 255, 255, 255, 255]);
  assert.deepEqual(middle.get('rgb(128,0,128)'), [[204, -1, 3, 12]], 'Q20 halfway along, halfway from blue to red');
  // None once a base is under 3 points wide, none on an indel without a quality, none on an insertion in an opened column.
  assert.equal(draw([255, 0, 255, 255, 40, 255], { contig: 'chr1', start: 990, end: 1390 }).get('rgb(0,0,255)'), undefined);
  assert.equal(draw([255, 255, 255, 255, 255, 255]).get('rgb(0,0,255)'), undefined);
  const opened = draw([255, 255, 255, 255, 40, 255], undefined, { columns: [{ position: 1010, width: 2 }] });
  assert.equal(opened.get('rgb(255,0,0)'), undefined);
  // In dark, from its own blue to its own red.
  const { commands, canvas } = recorder();
  drawReads(canvas, indelWindow([255, 0, 255, 255, 255, 255]), { region: { contig: 'chr1', start: 990, end: 1030 }, width: 400, height: 200, scrollTop: 0, top: 0, settings: { ...settings, dark: true }, selected: new Set() });
  assert.ok(filledRects(commands).has('rgb(96,128,255)'));
});

test('an Ultima read’s tp and t0 are read a base at a time, as desktop REX reads them', () => {
  assert.deepEqual(ultimaPerBase({ tp: 'c,0,1,-1', t0: '?+!' }), { ultima: true, tp: [0, 1, -1], t0: [30, 10, 0] }, 'tp after its subtype, t0 Phred+33');
  assert.deepEqual(ultimaPerBase({ t0: '5' }), { ultima: true, tp: [], t0: [20] });
  assert.deepEqual(ultimaPerBase({ NM: '1' }), { ultima: false, tp: [], t0: [] });
  assert.deepEqual(ultimaPerBase(undefined), { ultima: false, tp: [], t0: [] });
});

test('session export refuses credentials rather than writing signed URLs', () => {
  assert.throws(() => safeSession({ sources: [{ path: 'https://example.test/a.bam?signature=secret' }] }), /credentials/);
  assert.throws(() => safeSession({ sources: [], tracks: [{ path: 'https://example.test/a.vcf?token=secret' }] }), /credentials/);
  assert.deepEqual(safeSession({ sources: [{ path: '/data/a.bam' }] }), { sources: [{ path: '/data/a.bam' }] });
});

test('alignment indexes match both naming conventions and CSI', () => {
  assert.deepEqual(alignmentIndexNames('a.bam'), ['a.bam.bai', 'a.bai', 'a.bam.csi', 'a.csi']);
  assert.deepEqual(alignmentIndexNames('a.cram'), ['a.cram.crai', 'a.crai']);
});

test('the reference row shows letters from six pixels a base, cells from two, and a band below', () => {
  const { commands, canvas } = recorder(), palette = themes.light;
  drawReference(canvas, { contig: 'chr1', start: 0, end: 4 }, { start: 0, bases: 'ACGt' }, 100, palette, 'Reference not loaded');
  assert.deepEqual(commands.filter(x => x[0] === 'fillText').map(x => x[1]), ['A', 'C', 'G', 't']);
  commands.length = 0;
  drawReference(canvas, { contig: 'chr1', start: 0, end: 4 }, { start: 0, bases: 'ACGT' }, 12, palette, 'Reference not loaded');
  assert.equal(commands.filter(x => x[0] === 'fillText').length, 0);
  assert.equal(commands.filter(x => x[0] === 'fillRect').length, 5, 'background and a cell a base');
  commands.length = 0;
  drawReference(canvas, { contig: 'chr1', start: 0, end: 400 }, { start: 0, bases: 'A'.repeat(400) }, 100, palette, 'Reference not loaded');
  assert.deepEqual(commands.filter(x => x[0] === 'fillText').map(x => x[1]), ['Zoom in to read bases']);
});

test('cursor line follows the base under the pointer and stays within the region', () => {
  assert.equal(cursorPositionAt(locus, 0, 1000), 1000);
  assert.equal(cursorPositionAt(locus, 500, 1000), 2000);
  assert.equal(cursorPositionAt(locus, 1000, 1000), 2999);
  assert.equal(cursorPositionAt(locus, -10, 1000), 1000);
  assert.equal(cursorPositionAt(locus, 5, 0), null);
});

test('read colours follow desktop REX: strand, R1 and R2 alike, MAPQ, supplementary and tag rules', () => {
  const columns = flag => ({ colours: new Uint8Array(4), flag: Uint16Array.of(flag), mapq: Uint8Array.of(60), group: Uint8Array.of(255), facing: Uint8Array.of(0), mateChromosome: Uint8Array.of(254), insertSize: Int32Array.of(300) });
  const palette = themes.light, hex = rgb => '#' + rgb.map(v => v.toString(16).padStart(2, '0')).join('');
  assert.equal(hex(readColour(columns(65), 0, settings, palette)), defaultColours.forward);
  assert.equal(hex(readColour(columns(81), 0, settings, palette)), defaultColours.reverse);
  assert.equal(hex(readColour(columns(129), 0, settings, palette)), defaultColours.forward, 'R2 as R1: a lighter R2 read as a lower MAPQ');
  assert.equal(hex(readColour(columns(2048), 0, { ...settings, colourBy: 'None' }, palette)), palette.defaultRead, 'Colour by None draws a supplementary grey too');
  const ruled = columns(0); ruled.colours.set([10, 20, 30, 255]);
  assert.deepEqual(readColour(ruled, 0, settings, palette), [10, 20, 30]);
});

test('a read pales with its MAPQ toward the background, its hue kept, each MAPQ in the range a shade of its own', () => {
  assert.deepEqual([0, 30, 60, 255].map(mapq => mappingQualityLevel(mapq)), [0, 128, 255, 255], 'MAPQ 0 at the palest end, not a step of its own');
  assert.deepEqual([0, 1, 2, 3].map(mapq => mappingQualityLevel(mapq)), [0, 4, 9, 13], 'MAPQ 0, 1 and 2 three shades, where 15 steps drew them alike');
  assert.deepEqual([1, 15, 22, 30, 60].map(mapq => mappingQualityLevel(mapq, { low: 15, high: 30 })), [0, 0, 119, 255, 255]);
  assert.deepEqual([10, 20].map(mapq => mappingQualityLevel(mapq, { low: 20, high: 20 })), [0, 255]);
  assert.deepEqual([0, 60].map(mapq => mappingQualityLevel(mapq, { low: 0, high: 60 }, true)), [255, 0], 'with low standing out, MAPQ 0 is whole and 60 palest');
  assert.equal(mappingQualityAlpha(0), 0.33); assert.equal(mappingQualityAlpha(255), 1);
  const ground = [255, 255, 255], red = [200, 40, 40], palest = mappingQualityShaded(red, 0, ground), middle = mappingQualityShaded(red, 128, ground);
  const away = colour => colour.reduce((sum, value, at) => sum + Math.abs(value - ground[at]), 0);
  assert.deepEqual(mappingQualityShaded(red, 255, ground), red);
  assert.ok(away(palest) < away(middle) && away(middle) < away(red), 'paler toward the background as MAPQ falls');
  assert.deepEqual(palest, [237, 184, 184], 'MAPQ 0 is the palest shade of the read\'s own colour, mixed with the background alone, never greyed');
});

test('a colour rule\'s colour is shaded by MAPQ as any colour is', () => {
  const data = syntheticWindow(locus), { commands, canvas } = recorder();
  data.columns.colours.forEach((_, at) => { data.columns.colours[at] = [10, 20, 30, 255][at % 4]; });
  data.columns.mapq.fill(0);
  drawReads(canvas, data, { region: locus, width: 1000, height: 350, scrollTop: 0, settings: { ...settings, shadeBy: 'Mapping quality' }, selected: new Set() });
  const fills = commands.filter(command => command[0] === 'set' && command[1] === 'fillStyle').map(command => command[2]);
  assert.ok(!fills.includes('rgb(10,20,30)'), 'not drawn whole at MAPQ 0');
  assert.ok(fills.includes('rgb(174,177,181)'), 'drawn at its palest shade');
});

test('a read points the way it faces with a point within its last aligned bases, cut to it, and has none without room', () => {
  recorder();
  const parts = () => new Path2D();
  const tip = readTip(0, 100, 10, true);
  assert.deepEqual(tip, { base: 94.5, apex: 100 });
  assert.deepEqual(readTip(0, 100, 10, false), { base: 5.5, apex: 0 });
  assert.equal(readTip(0, 3, 10, true), null, 'no point on a stretch too short for one');
  const shape = parts(); cutRect(shape, 90, 100, 0, 10, tip);
  const xs = shape.parts.flatMap(part => part[0] === 'rect' ? [part[1], part[1] + part[3]] : [part[1]]);
  assert.ok(Math.max(...xs) <= 100, 'nothing past the read\'s end');
  assert.deepEqual(shape.parts[0], ['rect', 90, 0, 4.5, 10], 'whole up to the point');
  const before = parts(); cutRect(before, 10, 20, 0, 10, tip);
  assert.deepEqual(before.parts, [['rect', 10, 0, 10, 10]], 'a base short of the point keeps its whole cell');
});

test('a clip\'s bases show at every zoom, beyond 200,000 reads in view as below', () => {
  const fills = (count, bases = 'mismatch') => {
    const data = syntheticWindow(locus), { commands, canvas } = recorder(); data.count = count;
    drawReads(canvas, data, { region: locus, width: 1000, height: 350, scrollTop: 0, settings: { ...settings, bases }, selected: new Set() });
    return commands.filter(command => command[0] === 'fill').length;
  };
  assert.ok(fills(300_000) > fills(300_000, 'none'), 'over 200,000 reads, a zoomed-out clip still draws its bases');
});

test('shading by MAPQ draws no read as an outline', () => {
  const data = syntheticWindow(locus), strokes = shadeMapq => {
    const { commands, canvas } = recorder();
    drawReads(canvas, data, { region: locus, width: 1000, height: 350, scrollTop: 0, settings: { ...settings, shadeBy: shadeMapq ? 'Mapping quality' : 'None' }, selected: new Set() });
    return commands.filter(command => command[0] === 'stroke').length;
  };
  assert.ok(data.columns.mapq.includes(0), 'the synthetic window has MAPQ 0 reads');
  assert.equal(strokes(true), strokes(false));
});

test('a duplicate shown is drawn as any read, where it was drawn faint and read as a lower MAPQ', () => {
  const drawn = duplicates => {
    const data = syntheticWindow(locus), { commands, canvas } = recorder();
    if (duplicates) data.columns.flag.forEach((flag, i) => { data.columns.flag[i] = flag | 1024; });
    drawReads(canvas, data, { region: locus, width: 1000, height: 350, scrollTop: 0, settings: { ...settings, shadeBy: 'Mapping quality' }, selected: new Set() });
    return JSON.stringify(commands);
  };
  assert.equal(drawn(true), drawn(false));
});

test('the ruler frames the centre base between two short lines at its foot, one where bases are narrow, and no line runs under the centre chip', () => {
  const palette = themes.light, rects = (draw, colour) => {
    const { commands, canvas } = recorder(); draw(canvas);
    let fill = null; const found = [];
    for (const command of commands) { if (command[0] === 'set' && command[1] === 'fillStyle') fill = command[2]; if (command[0] === 'fillRect' && fill === colour) found.push(command.slice(1)); }
    return found;
  };
  assert.deepEqual(rects(canvas => drawRuler(canvas, { contig: 'chr1', start: 1000, end: 1040 }, 400, palette), palette.chipEdge), [[200, 12, 1, 8], [209, 12, 1, 8]]);
  assert.deepEqual(rects(canvas => drawRuler(canvas, { contig: 'chr1', start: 1000, end: 3000 }, 400, palette), palette.chipEdge), [[200, 12, 1, 8]]);
  assert.deepEqual(rects(canvas => drawCentre(canvas, { contig: 'chr1', start: 1000, end: 1040 }, 400, palette), palette.chipEdge), []);
});

test('ruler ticks fall on 1, 2 or 5 times a power of ten and never on part of a base', () => {
  for (const width of [200, 1000, 4000]) for (const span of [1, 2, 5, 20, 61, 100, 2000, 2000000]) {
    const step = rulerTickStep(span, width, 60);
    assert.ok(Number.isInteger(step) && step >= 1);
    assert.ok([1, 2, 5].includes(step / 10 ** Math.floor(Math.log10(step))));
  }
  assert.equal(rulerTickStep(61, 1700, 54), 10, 'as desktop REX labels a 61 bp view');
  assert.equal(rulerTickStep(1201, 1700, 54), 200);
});

test('a soft clip across a column opened for an insertion leaves it blank, as the read\'s aligned bases do', () => {
  const data = syntheticWindow(locus), c = data.columns, palette = themes.light;
  let site = -1;
  for (let s = 0; s < c.segmentStart.length && site < 0; s++) if (c.segmentOperation[s] === 'S'.charCodeAt(0) && c.segmentEnd[s] - c.segmentStart[s] >= 3) site = c.segmentStart[s] + 1;
  assert.ok(site > 0, 'the synthetic window has a clip three bases long');
  const gaps = clips => {
    const { commands, canvas } = recorder();
    drawReads(canvas, data, { region: locus, width: 1000, height: 350, scrollTop: 0, settings: { ...settings, clips }, selected: new Set(), columns: [{ position: site, width: 4 }] });
    const at = commands.findIndex((command, index) => command[0] === 'set' && command[1] === 'fillStyle' && command[2] === palette.background && commands[index + 1]?.[0] === 'fill');
    return commands[at + 1][1].parts.length;
  };
  assert.ok(gaps(true) > gaps(false), 'the clip is blank across the column');
});

test('Colour by Fragment strand gives both mates their fragment\'s strand, R1\'s, as IGV\'s first-of-pair strand', () => {
  const palette = themes.light, hex = rgb => '#' + rgb.map(v => v.toString(16).padStart(2, '0')).join('');
  const read = (flag, mateChromosome = 254) => ({ colours: new Uint8Array(4), flag: Uint16Array.of(flag), mapq: Uint8Array.of(60), group: Uint8Array.of(255), facing: Uint8Array.of(0), mateChromosome: Uint8Array.of(mateChromosome), insertSize: Int32Array.of(300) });
  const fragment = { ...settings, colourBy: 'Fragment strand' };
  assert.equal(hex(readColour(read(1 | 64 | 16), 0, fragment, palette)), defaultColours.reverse, 'R1 reverse: reverse');
  assert.equal(hex(readColour(read(1 | 128 | 32), 0, fragment, palette)), defaultColours.reverse, 'R2 forward with its mate, R1, reverse: reverse');
  assert.equal(hex(readColour(read(1 | 128 | 16), 0, fragment, palette)), defaultColours.forward, 'R2 reverse with R1 forward: forward');
  assert.equal(hex(readColour(read(1 | 128 | 8, 0), 0, fragment, palette)), defaultColours.reverse, 'R2 forward, mate unplaced: the other way to its own');
  assert.equal(hex(readColour(read(16, 0), 0, fragment, palette)), defaultColours.reverse, 'an unpaired read is a fragment of its own');
});

test('a coverage column\'s base colours sit on that base alone, between its own edges, after a pinch leaves the view part way into a base', async () => {
  const { drawCoverage } = await import('../build/render.js'), { setViewShift } = await import('../build/data.js');
  const palette = themes.light, region = { contig: 'chr1', start: 1000, end: 1040 }, site = 1020;
  const data = { locus: { contig: 'chr1', start: 900, end: 1140 }, coverage: new Int32Array(240).fill(30), coverageBin: 1, reference: 'C'.repeat(240), insertions: [],
    alleles: [site, 0, 6, 0, 24] };
  const coloured = shift => {
    setViewShift(region, shift);
    const { commands, canvas } = recorder();
    drawCoverage(canvas, data, region, 1400, palette);
    let fill = null; const rects = [];
    for (const command of commands) { if (command[0] === 'set' && command[1] === 'fillStyle') fill = command[2]; if (command[0] === 'fillRect' && fill === defaultColours.T) rects.push(command.slice(1)); }
    return rects;
  };
  const cell = 1400 / 40;
  for (const shift of [0, 0.3]) {
    const rects = coloured(shift);
    assert.equal(rects.length, 1, 'one bar takes the T, not the base before it too');
    assert.ok(Math.abs(rects[0][0] - (site - region.start - shift) * cell) < 1, 'from the base\'s own left edge');
    assert.ok(Math.abs(rects[0][2] - cell) < 1, 'as wide as the base');
  }
  setViewShift(region, 0);
});

test('the zoom slider runs from the whole chromosome to 40 bp, each tenfold the same distance along, as the desktop\'s', () => {
  const chr1 = new ZoomScale(248_956_422);
  assert.equal(chr1.position(248_956_422), 0); assert.equal(chr1.position(40), 1);
  assert.equal(chr1.width(0), 248_956_422); assert.equal(chr1.width(1), 40);
  assert.equal(chr1.position(1_000_000_000), 0); assert.equal(chr1.position(10), 1);
  for (const width of [40, 100, 1_000, 12_345, 150_000, 2_000_000, 248_956_422]) {
    const back = chr1.width(chr1.position(width));
    assert.ok(Math.abs(back - width) <= Math.max(1, Math.floor(width / 1_000)), `${width} came back ${back}`);
  }
  const marks = chr1.tenfolds, gaps = marks.slice(1).map((mark, index) => mark - marks[index]);
  assert.equal(marks.length, 7);
  assert.ok(gaps[0] < 0, 'narrower is further right');
  assert.ok(gaps.every(gap => Math.abs(gap - gaps[0]) < 1e-9));
  // Reads show right of their limit; on chrM, narrower than it, all along.
  assert.equal(chr1.readsFrom, chr1.position(READ_SPAN_LIMIT));
  assert.ok(chr1.position(100_000) > chr1.readsFrom && chr1.position(200_000) < chr1.readsFrom);
  const chrM = new ZoomScale(16_569);
  assert.equal(chrM.readsFrom, 0); assert.equal(chrM.width(0), 16_569);
  // The knob says the width in three figures at most.
  assert.deepEqual([40, 999, 2_000, 12_480, 150_000, 999_700, 1_254_000, 248_956_422].map(ZoomScale.label),
    ['40 bp', '999 bp', '2 kb', '12.5 kb', '150 kb', '1 Mb', '1.25 Mb', '249 Mb']);
});

test('the depth track\'s insertion marks sit in a strip under its bars, a lone read\'s faint and drawn first as one shape', () => {
  assert.equal(markStrip(52, 2_000), 12); assert.equal(markStrip(52, 2_001), 0); assert.equal(markStrip(31, 60), 0);
  // Over chr1:1-60, ten points a base, four deep: two reads inserting after chr1:15, one after chr1:13 and one after chr1:14.
  const region = { contig: 'chr1', start: 0, end: 60 };
  const data = { locus: region, coverage: new Int32Array(60).fill(4), coverageBin: 1, reference: 'A'.repeat(60), insertions: [15, 3], otherInsertions: [13, 1, 14, 1] };
  const { commands, canvas } = recorder();
  drawCoverage(canvas, data, region, 600, themes.light);
  const bars = commands.filter(command => command[0] === 'fillRect' && command[3] === 10);
  assert.equal(bars.length, 60);
  assert.ok(bars.every(([, , y, , height]) => y + height === 40), 'every bar stands on the line, 12 points up');
  assert.ok(commands.some(command => command[0] === 'fillRect' && command[2] === 40 && command[3] === 600 && command[4] === 1), 'the line, across the track');
  const shapes = [], marks = [];
  for (const command of commands) {
    if (command[0] === 'roundRect') marks.push(command.slice(1, 5));
    if (command[0] === 'set' && command[1] === 'fillStyle' && marks.length) shapes.push({ colour: command[2], marks: marks.splice(0) });
  }
  assert.deepEqual(shapes, [{ colour: 'rgba(118,24,220,0.35)', marks: [[125.5, 42, 9, 5], [135.5, 42, 9, 5]] }, { colour: 'rgb(77,16,143)', marks: [[145.5, 42, 9, 5]] }]);
  // Marks only while the strip is there, and a column open, dark, as wide as it.
  assert.deepEqual(insertionMarks(data, { contig: 'chr1', start: 0, end: 2_001 }, new Scale({ contig: 'chr1', start: 0, end: 2_001 }, 600, [])), []);
  const opened = insertionMarks(data, region, new Scale(region, 600, [{ position: 13, width: 2 }]));
  assert.deepEqual(opened.map(mark => [mark.site, mark.faint]), [[13, false], [14, true], [15, false]]);
});

test('a click on an open column\'s mark is for that column, even at its ends, where a faint mark beside it lies under it', () => {
  const column = { site: 15, x0: 30, x1: 90, y0: 50, y1: 55, faint: false }, beside = { site: 16, x0: 87.5, x1: 96.5, y0: 50, y1: 55, faint: true };
  assert.equal(insertionMarkAt(88, 52, [column, beside]), 15);
  assert.equal(insertionMarkAt(89, 57, [column, beside]), 15);
  assert.equal(insertionMarkAt(93, 52, [column, beside]), 16);
  assert.equal(insertionMarkAt(110, 52, [column, beside]), null);
});

test('the copy button beside a BAM\'s name copies where it is, a signed URL without its signature', () => {
  const bucket = 'gs://some-bucket/run/CLAUDETESTSAMPLE1.bam', local = '/Users/someone/data/CLAUDETESTSAMPLE1.bam';
  const signed = 'https://storage.googleapis.com/some-bucket/CLAUDETESTSAMPLE1.bam?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Signature=abc123';
  assert.equal(locationOf(bucket), bucket); assert.equal(copyPathHelp(bucket), 'Copy the BAM\'s bucket path');
  assert.equal(locationOf(local), local); assert.equal(copyPathHelp(local), 'Copy the BAM\'s path on this computer');
  assert.equal(locationOf(signed), 'https://storage.googleapis.com/some-bucket/CLAUDETESTSAMPLE1.bam');
  assert.match(copyPathHelp(signed), /^Copy the BAM's URL, without the signature/);
});

test('Settings, Google Cloud, Billing takes a Google Cloud project ID and nothing else, as the engine does', async () => {
  const { isProjectID } = await import('../build/data.js');
  for (const id of ['first-test-project', 'second-test-project-123', 'example.com:test-project']) assert.ok(isProjectID(id), id);
  // Nothing else may ride on a bucket's paths as their userProject.
  for (const text of ['', ' first-test-project', 'first test project', 'test-project&alt=json', 'test-project?x', 'a/b', '-test-project']) assert.ok(!isProjectID(text), text);
});

test('a drag along the zoom within 3 points of an end goes all the way there, the whole contig at the left, as the desktop\'s', async () => {
  const { ZoomScale, zoomTo } = await import('../build/data.js');
  const run = 196 - 48, snap = 3 / run;
  assert.equal(ZoomScale.held(0, snap), 0); assert.equal(ZoomScale.held(2 / run, snap), 0);
  assert.equal(ZoomScale.held(1 - 2 / run, snap), 1); assert.equal(ZoomScale.held(1, snap), 1);
  assert.equal(ZoomScale.held(4 / run, snap), 4 / run); assert.equal(ZoomScale.held(0.5, snap), 0.5);
  // From a view at 73 kb on a 172 kb contig, a point short of the left end is the whole contig, its width kept at the start.
  const contig = 172_000, scale = new ZoomScale(contig), view = { contig: 'chrUn', start: 72_950, end: 73_050 };
  assert.equal(scale.width(ZoomScale.held(1 / run, snap)), contig);
  assert.deepEqual(zoomTo(view, scale.width(ZoomScale.held(1 / run, snap)), undefined, contig), { contig: 'chrUn', start: 0, end: contig });
  assert.ok(scale.width(1 / run) < contig, 'unheld, the point short of the end is short of the whole contig');
});

test('a file is named after its regions as the desktop names a slice', () => {
  assert.equal(placeName('chr2:29,415,640-29,446,394'), 'chr2-29415640-29446394');
  assert.equal(placeName('chr2 42396490 42559688'), 'chr2-42396490-42559688');
  assert.equal(placeName('chr1:1-10; chr2:5-9\n\n chr3:7-8 ;'), 'chr1-1-10_chr2-5-9_chr3-7-8');
  assert.equal(placeName('1:1-2;2:1-2;3:1-2;4:1-2;5:1-2'), '1-1-2_2-1-2_3-1-2_4-1-2', 'the first four of a long list');
  assert.equal(placeName('  '), '');
});
