import type { TraceEntry } from './types.js';
import { escape, shown, card, field } from './ui.js';
import { cigarHTML } from './cigar.js';

// The desktop's parked panels, Trace, Multimap, Homology and Aggregate, as AnalysisPanels.swift and Panels.swift have them.

/** FNV-1a over a read name's bytes, as GBCore's NameHash, in the 16 hexadecimal digits the engine sends hashes as. */
export function nameHash(name: string): string {
  let hash = 0xcbf29ce484222325n;
  for (const byte of new TextEncoder().encode(name)) hash = ((hash ^ BigInt(byte)) * 0x100000001b3n) & 0xffffffffffffffffn;
  return hash.toString(16).padStart(16, '0');
}

/** Names dropped or pasted in as text, one per line or comma or tab separated. */
export const namesIn = (text: string) => text.split(/[\r\n,\t]+/).map(name => name.trim()).filter(Boolean);

/** One alignment of a read in one BAM: a record's, or an XA tag's alternative, which has no MAPQ. Positions are 1-based. */
export interface MultimapEntry { source: string; contig: string; position: number; mapq: number; cigar: string; reverse: boolean; kind: string; nm: number | null }
export interface MultimapRow { hash: string; name: string; entries: MultimapEntry[] }

/** What the BAMs said about a read, relative to each other, the worst first. */
export const verdicts = ['missing', 'other contig', 'moved', 'split differs', 'MAPQ only', 'agree', 'ambiguous', 'unique'] as const;
export type Verdict = typeof verdicts[number];
/** Whether a verdict is something to look at rather than skip past. */
export const isDisagreement = (verdict: Verdict) => verdicts.indexOf(verdict) <= verdicts.indexOf('MAPQ only');
export const verdictColour: Record<Verdict, string> = { missing: 'red', 'other contig': 'red', moved: 'orange', 'split differs': 'yellow', 'MAPQ only': 'yellow',
  ambiguous: 'orange', agree: 'green', unique: 'green' };
/** Two aligners routinely differ by a base or two where a read is clipped, which is not a disagreement worth flagging. */
const sameLocusTolerance = 10;

const records = (row: MultimapRow) => row.entries.filter(entry => entry.kind !== 'XA');
/** The alignment a BAM actually chose for this read. */
export function primaryIn(row: MultimapRow, source: string) {
  const mine = records(row).filter(entry => entry.source === source);
  return mine.find(entry => entry.kind === 'primary') ?? mine[0];
}
export const supplementaryCount = (row: MultimapRow, source: string) => records(row).filter(entry => entry.source === source && entry.kind === 'supplementary').length;
const place = (entry: MultimapEntry) => `${entry.contig}:${Math.floor(entry.position / 50)}`;
/** Distinct places this read can sit, counting tag alternatives. */
export const distinctPlaces = (row: MultimapRow) => new Set(row.entries.map(place)).size;

export function verdictOf(row: MultimapRow, sources: string[]): Verdict {
  // With one BAM open there is nothing to compare against, so the question becomes how ambiguous the read is on its own.
  if (sources.length <= 1) return distinctPlaces(row) > 1 ? 'ambiguous' : 'unique';
  const found = sources.map(source => primaryIn(row, source));
  if (found.some(entry => !entry)) return 'missing';
  const primaries = found as MultimapEntry[];
  if (new Set(primaries.map(entry => entry.contig)).size > 1) return 'other contig';
  const positions = primaries.map(entry => entry.position);
  if (Math.max(...positions) - Math.min(...positions) > sameLocusTolerance) return 'moved';
  if (new Set(sources.map(source => supplementaryCount(row, source))).size > 1) return 'split differs';
  if (new Set(primaries.map(entry => entry.mapq)).size > 1) return 'MAPQ only';
  return 'agree';
}
/** How far the primaries sit apart, for sorting the worst first. */
export function spread(row: MultimapRow, sources: string[]) {
  const positions = sources.map(source => primaryIn(row, source)?.position).filter((position): position is number => position !== undefined);
  return positions.length ? Math.max(...positions) - Math.min(...positions) : 0;
}
export function ranked(rows: MultimapRow[], sources: string[]) {
  return rows.map(row => ({ row, verdict: verdictOf(row, sources), spread: spread(row, sources) }))
    .sort((a, b) => verdicts.indexOf(a.verdict) - verdicts.indexOf(b.verdict) || b.spread - a.spread);
}
/** The headline: how the reads broke down, before any row is read. */
export function tally(rows: MultimapRow[], sources: string[]): [Verdict, number][] {
  const counts = new Map<Verdict, number>();
  for (const row of rows) { const verdict = verdictOf(row, sources); counts.set(verdict, (counts.get(verdict) ?? 0) + 1); }
  return verdicts.filter(verdict => counts.has(verdict)).map(verdict => [verdict, counts.get(verdict)!]);
}
/** Every place a read can sit, listed once with what each BAM put there, location major. */
export function placesOf(row: MultimapRow) {
  const groups = new Map<string, MultimapEntry[]>();
  for (const entry of row.entries) { const key = place(entry); groups.set(key, [...(groups.get(key) ?? []), entry]); }
  return [...groups.values()].map(group => ({ first: group.reduce((low, entry) => entry.position < low.position ? entry : low), group }))
    .sort((a, b) => a.first.contig === b.first.contig ? a.first.position - b.first.position : a.first.contig < b.first.contig ? -1 : 1);
}
const kindSymbol: Record<string, string> = { primary: '●', supplementary: '◆', secondary: '○' };
/** What a BAM says about one place: the kind, and a MAPQ when it has one. */
export function placeMark(entries: MultimapEntry[]) {
  const best = entries.find(entry => entry.kind === 'primary') ?? entries[0];
  if (!best) return '–';
  return `${kindSymbol[best.kind] ?? '◇'} ${best.kind}${best.mapq >= 0 ? ` MQ ${best.mapq}` : ''}`;
}

/** A place a read could sit, drawn over the pileup without being in it: an XA alternative, which has no record there. */
export interface Ghost { name: string; contig: string; position: number; cigar: string; reverse: boolean; origin: string }
/** Bases a CIGAR consumes from the reference. */
export function referenceSpan(cigar: string) {
  let total = 0;
  for (const [, length, op] of cigar.matchAll(/(\d+)([MIDNSHP=X])/g)) if ('MDN=X'.includes(op)) total += Number(length);
  return Math.max(1, total);
}

/** Microhomology at one junction, as GBCore's HomologyResult. */
export interface HomologyResult { leftContig: string; leftEnd: number; rightContig: string; rightStart: number; length: number; sequence: string; summary: string;
  leftContext: string; rightContext: string; leftOffset: number; rightOffset: number }
/** Reference either side, the junction marked and the shared run tinted. */
export function contextLine(label: string, context: string, offset: number, length: number) {
  const before = context.slice(0, offset), shared = context.slice(offset, offset + length), after = context.slice(offset + length);
  return `<div class="homology-context"><small class="dim">${escape(label)}</small><code><span class="dim">${escape(before)}</span><span class="junction"></span>`
    + `${shared ? `<mark>${escape(shared)}</mark>` : ''}${escape(after)}</code></div>`;
}
export function homologyBlock(result: HomologyResult, copy: string) {
  return `<div class="homology-block"><div class="line"><strong class="mono">${escape(result.leftContig)}:${shown(result.leftEnd)}  to  ${escape(result.rightContig)}:${shown(result.rightStart)}</strong>`
    + `<span class="capsule${result.length > 0 ? ' orange' : ''}">${escape(result.summary)}</span></div>`
    + (result.length > 0 ? `<div class="line start"><small class="dim">Shared</small><code class="homology-shared">${escape(result.sequence)}</code>${copy}</div>` : '')
    + contextLine('Left', result.leftContext, result.leftOffset, result.length) + contextLine('Right', result.rightContext, result.rightOffset, result.length) + '</div>';
}

/** Desktop REX's ReadAggregate, its distributions as their summaries. */
export interface Aggregate { reads: number; alignments: number; primary: number; secondary: number; supplementary: number; duplicates: number; forward: number; reverse: number;
  mappingQuality: string | null; insertSize: string | null; softClipped: string | null; multiMapped: number; mostPerRead: number;
  contigs: [string, number][]; numericTags: [string, string][]; textTags: [string, string][] }
export function aggregateCards(aggregate: Aggregate) {
  return card('Counts', field('Reads', aggregate.reads) + field('Alignments', aggregate.alignments) + field('Primary', aggregate.primary) + field('Secondary', aggregate.secondary)
      + field('Supplementary', aggregate.supplementary) + field('Duplicates', aggregate.duplicates) + field('Forward', aggregate.forward) + field('Reverse', aggregate.reverse))
    + card('Distributions', (aggregate.mappingQuality ? field('MAPQ', aggregate.mappingQuality) : '') + (aggregate.insertSize ? field('Insert', aggregate.insertSize) : '')
      + (aggregate.softClipped ? field('Clipped', aggregate.softClipped) : ''))
    + card('Multimapping', field('Multi mapped', `${aggregate.multiMapped} of ${aggregate.reads}`) + field('Most per read', aggregate.mostPerRead)
      + aggregate.contigs.map(([contig, count]) => field(contig, count)).join(''))
    + (aggregate.numericTags.length ? card('Numeric tags', aggregate.numericTags.map(([tag, summary]) => field(tag, summary)).join('')) : '')
    // A text tag's values can name a sample, as RG's do: covered in a screenshot.
    + (aggregate.textTags.length ? card('Text tags', aggregate.textTags.map(([tag, summary]) => field(tag, summary, true)).join('')) : '');
}

/** One BAM's part of a trace: where the read aligned, what the Filter panel hides of it, and whether only the view was searched. */
export interface TraceSource { label: string; entries: TraceEntry[]; hidden: number; partial: boolean }
/** Each place on a line, a click going there, and what aligned there on a line below. */
export function traceRows(sourceID: string, entries: TraceEntry[], copy: (index: number) => string) {
  return entries.map((entry, index) => `<div class="trace-entry"><div class="line start"><button class="link mono" data-trace-go="${escape(sourceID)}:${index}">${escape(entry.contig)}:${shown(entry.start)}</button>${copy(index)}</div>`
    + `<small class="dim">${[entry.pairEnd ? `<b>${escape(entry.pairEnd)}</b>` : '', escape(entry.kind), entry.mapq >= 0 ? `MAPQ ${entry.mapq}` : '', cigarHTML(entry.cigar)].filter(Boolean).join('  ')}</small></div>`).join('');
}
/** Contigs a read's alignments touch, in the order first met. */
export const contigsTouched = (sources: TraceSource[]) => [...new Set(sources.flatMap(source => source.entries.map(entry => entry.contig)))];
export const traceLocus = (entry: TraceEntry, span: number) => {
  const centre = entry.start + Math.floor((entry.end - entry.start) / 2);
  return { contig: entry.contig, start: Math.max(0, centre - Math.floor(span / 2)), end: centre + Math.floor(span / 2) };
};
