import { escape, shown } from './ui.js';
import type { Column } from './tables.js';

/** One end of a fusion as Isofox writes it: 1-based; `edge` the junction, 0-based, as GBCore's. */
export interface FusionEnd { gene: string; chromosome: string; position: number; orientation: number; edge: number; junctionType: string; coverage: number; maxAnchor: number }
export interface Fusion {
  id: string; up: FusionEnd; down: FusionEnd; split: number; realigned: number; discordant: number; total: number;
  filter: string; knownType: string; svType: string; readId: string | null;
}

/** What a fusion made up in REX carries where a called one has its filter. */
export const FABRICATED = 'MADE';
export const isPassing = (fusion: Fusion) => fusion.filter === 'PASS';

/** A fusion made up by hand, as IsofoxFusion.fabricated: no counts of its own, and the SV its ends imply. */
export function fabricated(number: number, up: Omit<FusionEnd, 'edge' | 'junctionType' | 'coverage' | 'maxAnchor'>, down: Omit<FusionEnd, 'edge' | 'junctionType' | 'coverage' | 'maxAnchor'>): Fusion {
  const end = (given: typeof up): FusionEnd => ({ ...given, edge: given.orientation === 1 ? given.position : given.position - 1, junctionType: '', coverage: 0, maxAnchor: 0 });
  const [low, high] = up.position <= down.position ? [up, down] : [down, up];
  const svType = up.chromosome !== down.chromosome ? 'BND' : up.orientation === down.orientation ? 'INV' : low.orientation === 1 && high.orientation === -1 ? 'DEL' : 'DUP';
  return { id: `made-${number}`, up: end(up), down: end(down), split: 0, realigned: 0, discordant: 0, total: 0, filter: FABRICATED, knownType: '', svType, readId: null };
}

/** An end typed as chr:position, its commas allowed, or null. */
export function typedPlace(text: string): [string, number] | null {
  const cleaned = text.replace(/,/g, '').trim(), colon = cleaned.lastIndexOf(':');
  const position = Number(cleaned.slice(colon + 1));
  return colon > 0 && Number.isInteger(position) && position > 0 ? [cleaned.slice(0, colon), position] : null;
}

const bare = (name: string) => name.toLowerCase().replace(/^chr/, '');
/** Whether a fusion answers a search, as IsofoxFusion.matches: a chromosome, a place on one, or part of either gene's name. */
export function fusionMatches(fusion: Fusion, query: string): boolean {
  const text = query.trim().replace(/,/g, '');
  if (!text) return true;
  const [contig, range] = text.split(/:(.*)/s), on = [fusion.up, fusion.down].filter(end => bare(end.chromosome) === bare(contig));
  if (range !== undefined) {
    const bounds = range.split('-').map(Number).filter(Number.isFinite);
    if (!bounds.length) return false;
    const [low, high] = bounds.length === 2 ? [bounds[0], bounds[1]] : [bounds[0] - 1000, bounds[0] + 1000];
    return on.some(end => low <= end.position && end.position <= high);
  }
  const chromosome = bare(contig);
  if (/^\d+$/.test(chromosome) || ['x', 'y', 'm', 'mt'].includes(chromosome)) return on.length > 0;
  const lower = text.toLowerCase();
  return fusion.up.gene.toLowerCase().includes(lower) || fusion.down.gene.toLowerCase().includes(lower);
}

/** The Fusions panel's columns, as FusionPanel's: counts start descending, a count of 0 dimmed, TOTAL heavier. */
export function fusionColumns(): Column<Fusion>[] {
  const count = (key: string, value: (fusion: Fusion) => number, width = 34): Column<Fusion> => ({ key, width, numeric: true, descendingFirst: true, atLeast: [1, 2, 5, 10, 20, 50],
    value, cell: fusion => { const n = value(fusion); return key === 'TOTAL' ? `<b>${n}</b>` : n ? String(n) : `<span class="dim">0</span>`; } });
  return [
    { key: 'GENE UP', width: 64, grows: true, value: fusion => fusion.up.gene },
    { key: 'GENE DOWN', width: 64, grows: true, value: fusion => fusion.down.gene },
    count('TOTAL', fusion => fusion.total, 40), count('SPLIT', fusion => fusion.split), count('REALN', fusion => fusion.realigned), count('DISC', fusion => fusion.discordant),
    // Each end's junction as Isofox types it: KNOWN, CANONICAL or UNKNOWN.
    { key: 'JUNC UP', width: 64, value: fusion => fusion.up.junctionType, showOnly: true },
    { key: 'JUNC DOWN', width: 64, value: fusion => fusion.down.junctionType, showOnly: true },
    { key: 'SV', width: 34, value: fusion => fusion.svType, showOnly: true },
    { key: 'KNOWN', width: 72, value: fusion => fusion.knownType, showOnly: true },
    { key: 'FILTER', width: 64, value: fusion => fusion.filter, showOnly: true },
    { key: 'CHR UP', width: 58, value: fusion => fusion.up.chromosome, showOnly: true },
    { key: 'POS UP', width: 70, numeric: true, value: fusion => fusion.up.position, cell: fusion => shown(fusion.up.position - 1) },
    { key: 'CHR DOWN', width: 58, value: fusion => fusion.down.chromosome, showOnly: true },
    { key: 'POS DOWN', width: 70, numeric: true, value: fusion => fusion.down.position, cell: fusion => shown(fusion.down.position - 1) },
  ];
}

/** The gene, or where the breakend is when no gene is named. */
const named = (end: FusionEnd) => end.gene || `${end.chromosome}:${shown(end.position - 1)}`;
export const fusionTitle = (fusion: Fusion) => `${named(fusion.up)} → ${named(fusion.down)}`;

/** Each breakend as Isofox has it, with Isofox's allele frequency: (split + realigned) / coverage. */
export function fusionEnd(label: string, end: FusionEnd, supported: number): string {
  const frequency = end.coverage > 0 ? `AF ${(supported / end.coverage).toFixed(3)}` : 'AF -';
  // Named, where KNOWN alone read as the fusion's known type.
  const about = [end.junctionType ? `junction ${end.junctionType}` : '', `orientation ${end.orientation}`, `coverage ${end.coverage}`, frequency, `anchor ${end.maxAnchor}`].filter(Boolean).join(' · ');
  return `<div class="fusion-end"><span class="end-label">${label}</span><b>${escape(end.gene || 'no gene')}</b><code>${escape(end.chromosome)}:${shown(end.position - 1)}</code></div><div class="fusion-about">${escape(about)}</div>`;
}
