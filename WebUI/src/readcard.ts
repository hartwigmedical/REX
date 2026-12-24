import type { ReadDetail, ReadPoint } from './types.js';
import { escape, grouped, shown } from './ui.js';
import { cigarHTML, cigarPlace } from './cigar.js';
import { ultimaPerBase, WEAK_T0 } from './data.js';

/**
 * Hover's card, as desktop REX's ReadCard and IGV's popup: the read the pointer rests on, beside the pointer. What a
 * click opens in the Read pane, in brief: where it is, MAPQ, strand and CIGAR, its clips and flags, its mate, its other
 * alignments, its tags, the base under the pointer, and its bases and qualities, drawn in its canvas once it is placed.
 */
export function readCardHTML(read: ReadDetail, point: ReadPoint | undefined, lowQuality: number): string {
  const reverse = !!(read.flag & 16), kind = read.flag & 2048 ? 'supplementary' : read.flag & 256 ? 'secondary' : 'primary';
  const mate = mateOf(read), others = read.supplementary ?? [], tags = orderedTags(read).filter(([key]) => key !== 'SA'), insert = insertOf(read);
  return `<div class="read-card-name" data-sensitive>${escape(read.name)}${read.pairEnd ? ` ${escape(read.pairEnd)}` : ''}</div>`
    + `<div class="read-card-under">${readCardBase(read, point, lowQuality)}</div>`
    + line('Place', `${read.contig}:${shown(read.position)}–${shown(read.end - 1)} ${reverse ? '−' : '+'} · ${grouped(read.end - read.position)} bp`)
    + `<div class="read-card-cells">${cell('MAPQ', read.mapq)}${cell('Strand', reverse ? 'reverse' : 'forward')}${cell('Kind', kind)}${insert ? cell('Insert', insert.value) : ''}</div>`
    + lineHTML('CIGAR', cigarHTML(read.cigar))
    + (read.leadingSoftClip || read.trailingSoftClip ? line('Clips', `left ${read.leadingSoftClip ?? 0}, right ${read.trailingSoftClip ?? 0}`) : '')
    + line('Flags', `${read.flag}: ${(read.words ?? []).join(', ')}`)
    + (mate ? line('Mate', mate) : '')
    + (others.length ? lineHTML('Others', others.slice(0, 3).map(hit => `${escape(`${hit.contig}:${shown(hit.position - 1)} (${hit.strand})`)} ${cigarHTML(hit.cigar)} MAPQ ${hit.mapq}`).join('\n')
      + (others.length > 3 ? `\nand ${others.length - 3} more` : '')) : '')
    // A read group can name a sample, so the tags are covered in a screenshot as the read's name is.
    + (tags.length ? lineHTML('Tags', tags.map(([key, value]) => { const shortened = value.length > 24 ? value.slice(0, 24) + '…' : value, place = cigarPlace(key); return `${escape(key)} ${place === null ? escape(shortened) : cigarHTML(shortened, place)}`; }).join(' · '), true) : '')
    + (read.qualities?.length ? '<canvas class="quality-strip" height="34"></canvas>' : '');
}

/**
 * What is under the pointer, large, its quality beside it in the warning colour below the low quality Settings sets:
 * a base, a deletion as –, or the bases inserted; then where, as a value of its own, Location, as IGV's popup gives it.
 * On any read, one base inserted has its quality beside it and several stand each over its own. On an Ultima read, a
 * base's tp and t0 follow its quality, t0 in the warning colour below Redux's weak line, and a deletion has its quality
 * as its mark is drawn. Nothing over a spliced gap, as on the desktop.
 */
export function readCardBase(read: ReadDetail, point: ReadPoint | undefined, lowQuality: number): string {
  const bases = read.sequence ?? '', offset = point?.queryOffset ?? -1, { ultima, tp, t0 } = ultimaPerBase(read.tags);
  // 255 is a base with no quality.
  const qualityAt = (at: number) => { const value = read.qualities?.[at]; return value === undefined || value === 255 ? undefined : value; };
  let call: string, quality: number | undefined, place: string, flow = '', columns = '';
  if (point?.kind === 'base' || point?.kind === 'clipped') {
    if (offset < 0 || offset >= bases.length) return '';
    call = bases[offset]; quality = qualityAt(offset);
    place = `${read.contig}:${shown(point.position)}${point.kind === 'clipped' ? ', clipped' : ''}`;
    if (tp[offset] !== undefined) flow += named('tp', tp[offset] > 0 ? `+${tp[offset]}` : tp[offset] < 0 ? `−${-tp[offset]}` : '0', false);
    if (t0[offset] !== undefined) flow += named('t0', String(t0[offset]), t0[offset] < WEAK_T0);
  } else if (point?.kind === 'deletion') {
    call = '–'; place = `${read.contig}:${shown(point.position)}, deleted`;
    // The read's base after the deletion gives its quality: the lower of its quality and its t0.
    const next = ultima ? alignedAfter(read, point.position) : undefined;
    if (next !== undefined) quality = lowest([qualityAt(next), t0[next] === undefined ? undefined : Math.max(0, t0[next])]);
  } else if (point?.kind === 'insertion') {
    if (offset < 0 || offset >= bases.length) return '';
    const inserted = bases.slice(offset, offset + (point.length ?? 0)), each = Array.from(inserted, (_, at) => qualityAt(offset + at));
    call = inserted.length > 8 ? inserted.slice(0, 8) + '…' : inserted; place = `inserted after ${read.contig}:${shown(point.position - 1)}`;
    // One base has its quality beside it, as a base has; several stand each over its own; letters alone with none.
    if (inserted.length > 1 && each.some(value => value !== undefined)) columns = insertedColumns(inserted, each, lowQuality);
    else if (inserted.length === 1) quality = each[0];
  } else return '';
  return `<div class="read-card-base">${columns || `<b>${escape(call)}</b>`}${quality !== undefined ? `<strong${quality < lowQuality ? ' class="low"' : ''}>Q${quality}</strong>` : ''}${flow}</div>` + line('Location', place);
}

/**
 * Several bases inserted, the first 8, each over its quality, a small Q starting the line of numbers and a number in
 * the warning colour below the low quality, "–" for one with none; then how many more there are than are shown.
 */
function insertedColumns(inserted: string, qualities: (number | undefined)[], lowQuality: number): string {
  const count = Math.min(inserted.length, 8);
  const column = (base: string, value: string, kind: string) => `<span><b>${escape(base)}</b><small${kind ? ` class="${kind}"` : ''}>${escape(value)}</small></span>`;
  return `<span class="read-card-inserted">${column(' ', 'Q', 'dim')}`
    + Array.from(inserted.slice(0, count), (base, at) => column(base, qualities[at] === undefined ? '–' : String(qualities[at]), (qualities[at] ?? lowQuality) < lowQuality ? 'low' : '')).join('')
    + (inserted.length > count ? `<em>… ${inserted.length - count} more</em>` : '') + '</span>';
}

/**
 * SAM's TLEN as what it measures, for the Read pane and Hover's card: the fragment's length, its sign only saying which
 * of the pair sits leftmost. None for a single read, one whose mate has no place, and a supplementary, whose TLEN, where
 * an aligner sets one, measures from a piece of the read rather than the fragment, so is left to the primary.
 */
export function insertOf(read: Pick<ReadDetail, 'flag' | 'mateContig' | 'insertSize'>): { value: string; help: string } | null {
  if (!(read.flag & 1) || !read.mateContig || read.flag & 2048) return null;
  const size = read.insertSize ?? 0;
  if (!size) return { value: 'not given', help: 'TLEN is 0: the mate is unmapped or on another chromosome' };
  return { value: `${grouped(Math.abs(size))} bp`, help: `TLEN ${size}: ${size > 0 ? 'this read' : 'its mate'} is leftmost. `
    + 'Its sign only says which read of the pair is leftmost, + for the leftmost and − for the other, as IGV shows it.' };
}

/** A value in the base row with its name before it, small and dim. */
const named = (name: string, value: string, weak: boolean) => `<span class="read-card-named"><span>${escape(name)}</span><strong${weak ? ' class="low"' : ''}>${escape(value)}</strong></span>`;
const lowest = (values: (number | undefined)[]) => { const known = values.filter((value): value is number => value !== undefined); return known.length ? Math.min(...known) : undefined; };

/** The read's first aligned base past a place on the reference, by its offset as stored, as the desktop finds the base after a deletion. */
function alignedAfter(read: ReadDetail, position: number): number | undefined {
  let reference = read.position, query = 0;
  for (const [, digits, operation] of (read.cigar ?? '').matchAll(/(\d+)([MIDNSHP=X])/g)) {
    const length = Number(digits);
    if ('M=X'.includes(operation)) {
      if (reference + length - 1 > position) return query + Math.max(0, position + 1 - reference);
      reference += length; query += length;
    } else if (operation === 'I' || operation === 'S') query += length;
    else if (operation === 'D' || operation === 'N') reference += length;
  }
  return undefined;
}

/**
 * Its mate's place and strand, and the pair's orientation as IGV writes it, F1R2: each read's strand and number,
 * leftmost first. The insert has its own cell, beside MAPQ.
 */
function mateOf(read: ReadDetail): string | null {
  if (!(read.flag & 1)) return null;
  const position = read.matePosition ?? -1;
  if (!read.mateContig || position < 0 || read.flag & 8) return 'unmapped';
  const mateReverse = !!(read.flag & 32), first = !!(read.flag & 64);
  let text = `${read.mateContig}:${shown(position)} ${mateReverse ? '−' : '+'}`;
  // A supplementary is a piece of its read: the pair's orientation is its primary's, not worked out from the piece.
  if (read.flag & 2048) return text;
  if (read.mateContig === read.contig) {
    const own = (read.flag & 16 ? 'R' : 'F') + (first ? '1' : '2'), other = (mateReverse ? 'R' : 'F') + (first ? '2' : '1');
    text += ' · ' + (read.position <= position ? own + other : other + own);
  }
  return text;
}

/** The tags in the record's own order, as its SAM line has them, each value without its type, as the engine reads them. */
function orderedTags(read: ReadDetail): [string, string][] {
  const fromLine = (read.sam ?? '').split('\t').slice(11).map(column => column.split(':')).filter(parts => parts.length >= 3)
    .map(([key, , ...value]) => [key, value.join(':')] as [string, string]);
  return fromLine.length ? fromLine : Object.entries(read.tags ?? {});
}

const line = (label: string, value: string, sensitive = false) => lineHTML(label, escape(value), sensitive);
const lineHTML = (label: string, html: string, sensitive = false) =>
  `<div class="read-card-line"><span>${escape(label)}</span><code${sensitive ? ' data-sensitive' : ''}>${html}</code></div>`;
const cell = (label: string, value: unknown) => `<div><span>${escape(label)}</span><code>${escape(value)}</code></div>`;
