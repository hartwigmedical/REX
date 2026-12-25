import type { Locus, Contig, RenderWindow, Columns, WindowHeader, SourceSpec } from './types.js';

/** Reads are fetched for views up to this span, as desktop REX fetches them. */
export const READ_SPAN_LIMIT = 150_000;
/** The widest view the engine reads a track over at once. */
export const TRACK_SPAN_LIMIT = 2_000_000;
/** The narrowest view desktop REX zooms to. */
export const MINIMUM_SPAN = 40;
/** A base drawn on a read lies in a soft clip, and differs from the reference. */
export const MARK_IN_CLIP = 1, MARK_MISMATCH = 2;
/** An inserted base, at the site its insertion opens before, in the order the read has them; sent for Expand insertions. */
export const MARK_INSERTED = 4;

/**
 * The text with the slips people make around the colon and with spaces put right, as GBCore's Locus.forgiving: spaces
 * that are not plain ones, as text copied from a web page or a spreadsheet carries, a semicolon for the colon, spaces
 * around the colon, and a space inside "chr 17".
 */
export const forgiving = (text: string) => text.replace(/\s/g, ' ').replace(/;/g, ':').replace(/ *: */g, ':').replace(/^ *chr +/, 'chr');
/**
 * Desktop REX's locus box, for the synthetic demo and tests; open sources are parsed by the engine with the same
 * rules. A contig alone is all of it, a position a window of 501 bases around it, `+` a width. As GBCore's Locus.parse,
 * text is read as written and, only when that fails, again with its slips put right, so nothing that read before
 * reads differently.
 */
export function parseLocus(text: string, contigs: Contig[] = [], offset = 1): Locus {
  try {
    return parseAsWritten(text, contigs, offset);
  } catch (error) {
    const forgiven = forgiving(text);
    if (forgiven === text) throw error;
    try { return parseAsWritten(forgiven, contigs, offset); } catch { throw error; }
  }
}
function parseAsWritten(text: string, contigs: Contig[], offset: number): Locus {
  const value = text.trim().replace(/–/g, '-').replace(/(\d),(?=\d{3}(?!\d))/g, '$1').replace(/,/g, ' ').replace(/(\d)_(?=\d)/g, '$1');
  const resolve = (name: string) => {
    const bare = name.replace(/^chr/, '');
    return contigs.find(c => c.name === name) ?? contigs.find(c => c.name.replace(/^chr/, '') === bare) ?? (contigs.length ? undefined : { name, length: Number.MAX_SAFE_INTEGER });
  };
  // A contig whose name holds colons, as HLA alleles do, is matched before a colon is read as the separator.
  const whole = contigs.length ? resolve(value) : undefined;
  if (whole) return { contig: whole.name, start: 0, end: whole.length };
  const colon = value.lastIndexOf(':');
  const [name, rest] = colon > 0 ? [value.slice(0, colon), value.slice(colon + 1)] : [value.split(/\s+/)[0], value.split(/\s+/).slice(1).join(' ')];
  const contig = resolve(name);
  if (!contig) throw new Error(`Contig ${name} is not in this source`);
  const pieces = rest.replace(/\.\./g, '-').split(/[-+\s]+/).filter(Boolean);
  if (!pieces.length) {
    if (!Number.isSafeInteger(contig.length)) throw new Error('Enter a region such as chr17:7,668,000-7,678,000');
    return { contig: contig.name, start: 0, end: contig.length };
  }
  // Positions are counted from `offset`, 1 or 0, the end inclusive either way, as displayLocus writes them: text typed
  // where positions are shown from 0 is read from 0, as desktop REX reads it.
  const from = Number(pieces[0]), to = pieces.length > 1 ? Number(pieces[1]) : NaN, adds = pieces.length === 2 && (rest.includes('+') || to < from);
  if (!Number.isSafeInteger(from) || from < offset || pieces.length > 2 || (pieces.length === 2 && (!Number.isSafeInteger(to) || (adds ? to <= 0 : to < offset)))) {
    throw new Error('Enter a region such as chr17:7,668,000-7,678,000');
  }
  const last = pieces.length === 1 ? from + 250 : adds ? from + to : to;
  const start = pieces.length === 1 ? Math.max(0, from - offset - 250) : from - offset, end = last - offset + 1;
  if (start >= contig.length) throw new Error('Coordinates past the end of the contig');
  return { contig: contig.name, start, end: Math.min(contig.length, Math.max(start + 1, end)) };
}
export const formatLocus = (locus: Locus) => `${locus.contig}:${(locus.start + 1).toLocaleString('en-US')}-${locus.end.toLocaleString('en-US')}`;
/** A region as a person reads it, from the base positions are shown from, the end inclusive, as desktop REX's region box
 *  writes it; formatLocus stays counted from 1 for what the engine reads. */
export const displayLocus = (locus: Locus, offset = 1) =>
  `${locus.contig}:${(locus.start + offset).toLocaleString('en-US')}-${(locus.end - 1 + offset).toLocaleString('en-US')}`;
/** Regions as a file is named after them, the first four of a list, as desktop REX names a slice: chr2-29415640-29446394. */
export const placeName = (regions: string) => regions.split(/[\r\n;]/).map(text => text.replace(/,/g, '').split(/[:\s]+/).filter(Boolean).join('-')).filter(Boolean).slice(0, 4).join('_');
export const covers = (outer: Locus | undefined, inner: Locus) => !!outer && outer.contig === inner.contig && outer.start <= inner.start && inner.end <= outer.end;
/** Whether text could be a Google Cloud project ID, as the engine takes one for Billing: letters, digits and hyphens, and the dots and colon of an older domain-scoped one. */
export const isProjectID = (text: string) => /^[A-Za-z0-9][A-Za-z0-9.:_-]{0,99}$/.test(text);

/** Held inside the contig, its width kept where the contig allows. */
export function clampLocus(locus: Locus, length = Number.MAX_SAFE_INTEGER): Locus {
  const span = Math.min(length, Math.max(1, locus.end - locus.start));
  const start = Math.max(0, Math.min(length - span, locus.start));
  return { contig: locus.contig, start, end: start + span };
}
/** Desktop REX's zoom: about a base, which stays where it is, to no narrower than 40 bases. */
export function zoomLocus(locus: Locus, factor: number, anchor?: number, length = Number.MAX_SAFE_INTEGER): Locus {
  return zoomTo(locus, Math.trunc((locus.end - locus.start) * factor), anchor, length);
}
/** The same zoom, to a width in bases. */
export function zoomTo(locus: Locus, width: number, anchor = locus.start + Math.floor((locus.end - locus.start) / 2), length = Number.MAX_SAFE_INTEGER): Locus {
  const span = locus.end - locus.start, next = Math.max(MINIMUM_SPAN, width);
  const start = anchor - Math.trunc(next * (anchor - locus.start) / span);
  return clampLocus({ contig: locus.contig, start, end: start + next }, length);
}
export const panLocus = (locus: Locus, bases: number, length = Number.MAX_SAFE_INTEGER) => clampLocus({ ...locus, start: locus.start + bases, end: locus.end + bases }, length);

/**
 * Where a view's width sits on the toolbar's zoom, as the desktop's ZoomScale: the whole chromosome at the left and the
 * narrowest view at the right, as IGV lays out its zoom, each tenfold the same distance along, and every width between,
 * not IGV's steps of two.
 */
export class ZoomScale {
  private readonly top: number;
  private readonly bottom = Math.log(MINIMUM_SPAN);
  constructor(readonly widest: number) { this.top = Math.log(Math.max(widest, MINIMUM_SPAN + 1)); }
  /** From 0, the whole chromosome, to 1, the narrowest. */
  position(width: number) { return Math.min(1, Math.max(0, (this.top - Math.log(Math.max(1, width))) / (this.top - this.bottom))); }
  width(position: number) { return Math.round(Math.exp(this.top - Math.min(1, Math.max(0, position)) * (this.top - this.bottom))); }
  /**
   * A drag's place along the track, held at an end within `snap` of it, as the desktop's: the track's last point at the
   * wide end spans 5% of a 172 kb contig and 11% of chr1, so a drag let go a point short of the end, the knob looking
   * there, stopped at 95% of the contig.
   */
  static held(position: number, snap: number) { return position <= snap ? 0 : position >= 1 - snap ? 1 : position; }
  /** Where reads begin to show, zooming in: right of it, they do. */
  get readsFrom() { return this.position(READ_SPAN_LIMIT); }
  /** Each power of ten between the two ends, for a mark on the track. */
  get tenfolds() {
    const marks: number[] = [];
    for (let width = 100; width < this.widest; width *= 10) marks.push(this.position(width));
    return marks;
  }
  /** A width as the knob says it, in three figures at most: 640 bp, 2 kb, 12.5 kb, 1.25 Mb. */
  static label(width: number) {
    if (width < 1_000) return `${width} bp`;
    const [value, unit] = width < 999_500 ? [width / 1e3, 'kb'] : [width / 1e6, 'Mb'];
    return `${value >= 100 ? Math.round(value) : value >= 10 ? Math.round(value * 10) / 10 : Math.round(value * 100) / 100} ${unit}`;
  }
}
/** The interval fetched for a view: the view and a margin either side, so panning within it reads nothing new. */
export function fetchInterval(view: Locus, length = Number.MAX_SAFE_INTEGER): Locus {
  const margin = Math.min(Math.max(view.end - view.start, 2_000), 50_000);
  return { contig: view.contig, start: Math.max(0, view.start - margin), end: Math.min(length, view.end + margin) };
}

/**
 * A scroll as desktop REX takes it. A gesture keeps the way it set off in, across or up and down, until it pauses,
 * so a swipe that wanders never zooms; the part of a base each event moves is carried into the next.
 */
export class WheelGesture {
  private sideways: boolean | null = null; private last = -Infinity; private carried = 0;
  /** Bases to pan, or null for a scroll up or down, which scrolls the rows or zooms. */
  pan(event: { deltaX: number; deltaY: number; deltaMode: number; shiftKey: boolean }, basesPerPixel: number, now: number): number | null {
    if (now - this.last > 150) { this.sideways = null; this.carried = 0; }
    this.last = now;
    const unit = event.deltaMode === 1 ? 10 : event.deltaMode === 2 ? 100 : 1;
    // Shift turns a mouse wheel sideways, as it does in a scroll view.
    let across = event.deltaX * unit, up = event.deltaY * unit;
    if (event.shiftKey && !across) { across = up; up = 0; }
    if (this.sideways === null && (across || up)) this.sideways = Math.abs(across) > Math.abs(up);
    if (!this.sideways) return null;
    const bases = this.carried + across * basesPerPixel, whole = Math.trunc(bases);
    this.carried = bases - whole;
    return whole;
  }
}
/**
 * A pinch, or a zoom by the wheel, from where it began, as the desktop's ZoomGesture: the base under the pointer then, to
 * the part of a base, where the pointer was across the view, and the width come to so far. Each step is worked out from
 * these, not from the last step's whole bases: rounding every step down slid the view off the pointer a base at a time,
 * and a slow pinch near 40 bases stalled where each step rounded back to the width it had.
 */
export class ZoomGesture {
  readonly contig: string;
  private length: number;
  constructor(locus: Locus, readonly anchor: number, readonly fraction: number) { this.contig = locus.contig; this.length = locus.end - locus.start; }
  /** The view for the next step: whole bases, and how far into its first base it starts, so the anchor lands exactly where the pointer is. */
  step(factor: number): { locus: Locus; shift: number } {
    this.length = Math.max(MINIMUM_SPAN, this.length * factor);
    const bases = Math.round(this.length), start = this.anchor - this.fraction * bases, whole = Math.floor(start);
    return { locus: { contig: this.contig, start: whole, end: whole + bases }, shift: start - whole };
  }
}

/**
 * How far into its first base a view starts, where a pinch has left it part way in, as the desktop's ViewShift: a view
 * starts on a whole base, and rounding to one at each step of a pinch shook what was under the fingers by up to half a
 * base. Kept by the view's locus, so anywhere else starts on its base again, and every track of the view takes the same.
 */
const shifts: { key: string; shift: number }[] = [];
const shiftKey = (locus: Locus) => `${locus.contig}:${locus.start}:${locus.end}`;
export function setViewShift(locus: Locus, shift: number) {
  const key = shiftKey(locus), kept = shifts.findIndex(entry => entry.key === key);
  if (kept >= 0) shifts.splice(kept, 1);
  if (shift > 1e-9 && shift < 1) shifts.push({ key, shift });
  // Both halves of a split, and the one before each.
  if (shifts.length > 4) shifts.splice(0, shifts.length - 4);
}
export const viewShift = (locus: Locus) => shifts.length ? shifts.find(entry => entry.key === shiftKey(locus))?.shift ?? 0 : 0;

/** A trackpad's many small deltas and a wheel's few large ones zoom alike: by the delta, held to halving or doubling. */
export function wheelZoomFactor(event: { deltaY: number; deltaMode: number }, pinch = false): number {
  const step = pinch ? event.deltaY / 100 : event.deltaMode === 0 ? event.deltaY * 0.006 : event.deltaY * 0.12;
  return Math.min(2, Math.max(0.5, Math.exp(step)));
}

const hex = (value: number) => (value >>> 0).toString(16).padStart(8, '0');
/** The engine's binary window, its columns read in place. See WebWindowEncoder.swift for the layout. */
export function decodeWindow(buffer: ArrayBuffer, pageRows = 0): RenderWindow {
  const headerLength = new DataView(buffer).getUint32(0, true);
  const header: WindowHeader = JSON.parse(new TextDecoder().decode(new Uint8Array(buffer, 4, headerLength)));
  let offset = 4 + headerLength;
  const n = header.reads, m = header.segments, k = header.marks;
  const int32 = (count: number) => { const a = new Int32Array(buffer, offset, count); offset += count * 4; return a; };
  const uint32 = (count: number) => { const a = new Uint32Array(buffer, offset, count); offset += count * 4; return a; };
  const uint16 = (count: number) => { const a = new Uint16Array(buffer, offset, count); offset += Math.ceil(count * 2 / 4) * 4; return a; };
  const uint8 = (count: number) => { const a = new Uint8Array(buffer, offset, count); offset += Math.ceil(count / 4) * 4; return a; };
  const start = int32(n), end = int32(n), row = int32(n), drawnFrom = int32(n), drawnTo = int32(n), mateAhead = int32(n), insertSize = int32(n);
  const hashHigh = uint32(n), hashLow = uint32(n), cigarHash = uint32(n), segmentOffsets = int32(n + 1), markOffsets = int32(n + 1);
  const segmentStart = int32(m), segmentEnd = int32(m), segmentQuery = int32(m), segmentLength = int32(m);
  const markPosition = int32(k), coverage = int32(header.coverageLength), colours = uint8(4 * n), flag = uint16(n);
  const mapq = uint8(n), facing = uint8(n), mateChromosome = uint8(n), group = uint8(n), hardClips = uint8(n);
  const segmentOperation = uint8(m), markBase = uint8(k), markKind = uint8(k), markQuality = uint8(k);
  const reference = new TextDecoder('latin1').decode(uint8(header.referenceLength)), segmentQuality = uint8(header.indelQualities ?? 0);
  const hash = Array.from(hashHigh, (high, i) => hex(high) + hex(hashLow[i]));
  const columns: Columns = { start, end, row, drawnFrom, drawnTo, mateAhead, insertSize, hash, cigarHash, segmentOffsets, markOffsets, segmentStart, segmentEnd,
    segmentQuery, segmentLength, segmentOperation, markPosition, markBase, markKind, markQuality, segmentQuality, colours, flag, mapq, facing, mateChromosome, group, hardClips };
  return { ...header, columns, coverage, reference, pageRows };
}

const M = 77, S = 83, I = 73, D = 68, N = 78, EQ = 61, X = 88;
export const isAligned = (operation: number) => operation === M || operation === EQ || operation === X;
export const operations = { M, S, I, D, N, EQ, X };

/**
 * One record, told from its mate and its other alignments, which share its name, as GBCore's RecordKey: by name, place,
 * flags and CIGAR, as a read spliced two ways can align twice from one base with the same flags. `cigarHash` is 0, or
 * left out, where it is not known, and is then any.
 */
export interface RecordName { hash: string; position: number; flag: number; cigarHash?: number }
/** The record a window holds at an index, as the Read pane, a pick and an export name it to the engine. */
export function recordAt(data: RenderWindow, index: number) {
  const c = data.columns;
  return { contig: data.locus.contig, position: c.start[index], end: c.end[index], flag: c.flag[index], hash: c.hash[index], cigarHash: c.cigarHash[index] };
}
export const sameRecord = (a: RecordName, b: RecordName) => a.hash === b.hash && a.position === b.position && a.flag === b.flag
  && (!a.cigarHash || !b.cigarHash || a.cigarHash === b.cigarHash);
export const recordKey = (record: RecordName) => `${record.hash}:${record.flag}:${record.position}:${record.cigarHash ?? 0}`;
/** Where a window holds a record, -1 when it does not. */
export function indexOfRecord(data: RenderWindow, record: RecordName) {
  const c = data.columns;
  for (let i = 0; i < c.start.length; i++) if (c.hash[i] === record.hash && sameRecord(record, recordAt(data, i))) return i;
  return -1;
}

/** The read under a base and row, the last drawn winning, as it is drawn on top. */
export function hitRead(data: RenderWindow, position: number, row: number, clips: boolean): number {
  const c = data.columns;
  for (let i = c.start.length - 1; i >= 0; i--) {
    if (c.row[i] === row && position >= (clips ? c.drawnFrom[i] : c.start[i]) && position < (clips ? c.drawnTo[i] : c.end[i])) return i;
  }
  return -1;
}
/** Whether a base of a read lies in a soft clip, and the base drawn there, if any. */
export function baseAt(data: RenderWindow, index: number, position: number) {
  const c = data.columns;
  for (let s = c.segmentOffsets[index]; s < c.segmentOffsets[index + 1]; s++) {
    if (position >= c.segmentStart[s] && position < c.segmentEnd[s] && (isAligned(c.segmentOperation[s]) || c.segmentOperation[s] === S)) {
      let base = '';
      for (let k = c.markOffsets[index]; k < c.markOffsets[index + 1]; k++) if (c.markPosition[k] === position) base = String.fromCharCode(c.markBase[k]);
      return { base, clipped: c.segmentOperation[s] === S, queryOffset: c.segmentQuery[s] + position - c.segmentStart[s] };
    }
  }
  return null;
}

/**
 * An Ultima read's per-base tags, as UltimaTags.perBase reads them: tp's numbers after its subtype, and t0 a quality a base,
 * Phred+33, each by its offset as stored. A read with either is an Ultima read.
 */
export function ultimaPerBase(tags: Record<string, string> | undefined): { ultima: boolean; tp: number[]; t0: number[] } {
  const tp = tags?.tp?.split(',').slice(1).filter(value => /^[-+]?\d+$/.test(value)).map(Number) ?? [];
  const t0 = tags?.t0 === undefined ? [] : Array.from(tags.t0, character => character.charCodeAt(0) - 33);
  return { ultima: tags?.tp !== undefined || tags?.t0 !== undefined, tp, t0 };
}
/** Below this t0, Redux counts the homopolymer as weak, as UltimaTags.weakT0. */
export const WEAK_T0 = 20;
/** The top of the scale an Ultima read's indel marks are drawn on, as IndelQuality.top: blue at Q0, red here and above. */
export const INDEL_QUALITY_TOP = 40;
export const indelQualityFraction = (quality: number) => Math.min(1, Math.max(0, quality / INDEL_QUALITY_TOP));

/** A seeded synthetic window for the demo and tests, in the engine's columns. */
export function syntheticWindow(locus: Locus, rowFrom = 0, pageRows = 200): RenderWindow {
  let seed = 817;
  const random = () => ((seed = (seed * 1664525 + 1013904223) >>> 0) / 2 ** 32);
  const span = locus.end - locus.start, reference = Array.from({ length: span }, () => 'ACGT'[Math.floor(random() * 4)]).join('');
  const reads: { start: number; end: number; row: number; mapq: number; flag: number; left: number; right: number; marks: [number, string][] }[] = [];
  for (let row = 0; row < 65; row++) for (let offset = -0.2 + random() * 0.2; offset < 1.1; offset += 0.1 + random() * 0.3) {
    const start = Math.round(locus.start + offset * span), end = start + Math.max(1, Math.round(span * (0.08 + random() * 0.16)));
    const left = random() > 0.8 ? Math.max(1, Math.round(span * 0.015)) : 0, right = random() > 0.7 ? Math.max(1, Math.round(span * 0.02)) : 0;
    const marks: [number, string][] = [];
    for (let p = start - left; p < end + right; p++) if (random() < 0.01 || (p < start || p >= end) && random() < 0.6) marks.push([p, 'ACGT'[Math.floor(random() * 4)]]);
    const read = { start, end, row, mapq: Math.floor(random() * 61), flag: random() > 0.5 ? 16 : 0, left, right, marks };
    if (row >= rowFrom && row < rowFrom + pageRows) reads.push(read);
  }
  const segments: [number, number, number, number, number][] = [], segmentOffsets = [0], marks: [number, number, number][] = [], markOffsets = [0];
  for (const read of reads) {
    if (read.left) segments.push([read.start - read.left, read.start, 0, S, read.left]);
    segments.push([read.start, read.end, read.left, M, read.end - read.start]);
    if (read.right) segments.push([read.end, read.end + read.right, read.left + read.end - read.start, S, read.right]);
    segmentOffsets.push(segments.length);
    for (const [position, base] of read.marks) marks.push([position, base.charCodeAt(0), (position < read.start || position >= read.end ? MARK_IN_CLIP : 0) | MARK_MISMATCH]);
    markOffsets.push(marks.length);
  }
  const n = reads.length, field = (pick: (read: typeof reads[number]) => number) => Int32Array.from(reads, pick);
  const columns: Columns = {
    start: field(r => r.start), end: field(r => r.end), row: field(r => r.row), drawnFrom: field(r => r.start - r.left), drawnTo: field(r => r.end + r.right),
    mateAhead: new Int32Array(n).fill(-1), insertSize: new Int32Array(n), hash: reads.map((r, i) => hex(r.row) + hex(r.start + i)), cigarHash: new Uint32Array(n),
    segmentOffsets: Int32Array.from(segmentOffsets), markOffsets: Int32Array.from(markOffsets),
    segmentStart: Int32Array.from(segments, s => s[0]), segmentEnd: Int32Array.from(segments, s => s[1]), segmentQuery: Int32Array.from(segments, s => s[2]),
    segmentOperation: Uint8Array.from(segments, s => s[3]), segmentLength: Int32Array.from(segments, s => s[4]),
    markPosition: Int32Array.from(marks, k => k[0]), markBase: Uint8Array.from(marks, k => k[1]), markKind: Uint8Array.from(marks, k => k[2]), markQuality: new Uint8Array(marks.length).fill(255),
    colours: new Uint8Array(4 * n), flag: Uint16Array.from(reads, r => r.flag), mapq: Uint8Array.from(reads, r => r.mapq),
    facing: new Uint8Array(n).fill(4), mateChromosome: new Uint8Array(n), group: new Uint8Array(n).fill(255), hardClips: new Uint8Array(n),
  };
  const coverage = Int32Array.from({ length: Math.min(span, 600) }, (_, i) => Math.round(48 + Math.sin(i / 80) * 12 + random() * 8));
  return { version: 1, locus, count: 570, rows: 65, rowFrom, omitted: 0, downsampled: 0, coverageBin: span / coverage.length, nativeMs: 0, memoryBytes: 0, bases: 'mismatch',
    groups: [], reads: n, segments: segments.length, marks: marks.length, coverageLength: coverage.length, referenceLength: span, columns, coverage, reference, pageRows, demo: true };
}
export function safeSession<T extends { sources?: Partial<SourceSpec>[]; tracks?: { path: string }[] }>(session: T): T {
  const copy = structuredClone(session);
  for (const source of [...(copy.sources ?? []), ...(copy.tracks ?? [])]) {
    for (const key of ['path', 'index']) {
      if (source[key]?.startsWith('http') && new URL(source[key]).search) throw new Error('Signed URLs are credentials; remove them before saving this session');
    }
  }
  return copy;
}

/** Names accepted by htslib beside a coordinate-sorted alignment. */
export function alignmentIndexNames(name: string): string[] {
  return /\.cram$/i.test(name) ? [name + '.crai', name.replace(/\.cram$/i, '.crai')]
    : [name + '.bai', name.replace(/\.bam$/i, '.bai'), name + '.csi', name.replace(/\.bam$/i, '.csi')];
}

/** The base beneath a pointer, clamped to the bases displayed: one past the end shows too where a pinch left the view part way into its first. */
export function cursorPositionAt(locus: Locus, offset: number, width: number, columns: InsertionColumn[] = []): number | null {
  if (width <= 0 || !Number.isFinite(offset) || !Number.isFinite(width)) return null;
  const shift = viewShift(locus), last = shift > 0 ? locus.end : locus.end - 1;
  if (columns.length) return Math.max(locus.start, Math.min(last, new Scale(locus, width, columns).position(offset)));
  return Math.max(locus.start, Math.min(last, locus.start + Math.floor(offset / width * (locus.end - locus.start) + shift)));
}

/** Where an insertion column opens, before its base, and how many bases wide it is. */
export interface InsertionColumn { position: number; width: number }
/** Expand insertions opens columns only in a view this narrow, as on the desktop. */
export const INSERTION_SPAN_LIMIT = 2_000;
/**
 * A view's positions across its width, with any insertion columns opened in it, as desktop REX's Scale: a base is
 * from `x` to `right`, and a column takes its bases' room between the base before it and its own.
 */
export class Scale {
  readonly columns: InsertionColumn[];
  readonly basesPerPixel: number;
  /** Points a base takes. */
  readonly cell: number;
  private readonly before: number[];
  /** How far into its first base the view starts, after a pinch. */
  readonly shift: number;
  constructor(readonly view: Locus, readonly width: number, columns: InsertionColumn[] = []) {
    this.columns = columns.filter(column => column.position > view.start && column.position < view.end && column.width > 0).sort((a, b) => a.position - b.position);
    this.before = [0];
    for (const column of this.columns) this.before.push(this.before[this.before.length - 1] + column.width);
    this.basesPerPixel = (view.end - view.start + this.before[this.before.length - 1]) / Math.max(1, width);
    this.cell = 1 / this.basesPerPixel;
    this.shift = viewShift(view);
  }
  /** Columns at or before a position, which push it along. */
  private upTo(position: number) {
    let low = 0, high = this.columns.length;
    while (low < high) { const middle = (low + high) >> 1; if (this.columns[middle].position <= position) low = middle + 1; else high = middle; }
    return low;
  }
  // Called for every piece of every read drawn, so without columns it is two subtractions and one multiplication.
  x(position: number) { return this.columns.length ? (position - this.view.start + this.before[this.upTo(position)] - this.shift) * this.cell : (position - this.view.start - this.shift) * this.cell; }
  right(position: number) { return this.x(position) + this.cell; }
  /** The base under a point across; within a column, the base the column opens before. */
  position(x: number) { return Math.floor(this.exactPosition(x)); }
  /** The base under a point across, to the part of a base, for a pinch to keep where it is. */
  exactPosition(x: number) {
    const expanded = x * this.basesPerPixel + this.shift;
    let passed = 0;
    for (let index = 0; index < this.columns.length; index++) {
      const opens = this.columns[index].position - this.view.start + this.before[index];
      if (expanded < opens) break;
      if (expanded < opens + this.columns[index].width) return this.columns[index].position;
      passed = this.before[index + 1];
    }
    return this.view.start + expanded - passed;
  }
  /** The column under a point across, if any. */
  column(x: number) { return this.columns.find(column => this.right(column.position - 1) <= x && x < this.x(column.position)); }
}
