import type { Locus } from './types.js';
import { Scale, type InsertionColumn } from './data.js';
import { surface, write, fonts, type Theme } from './render.js';
import { escape, grouped, field, shown, shownNumber, placeShown, placeSought, isBetween } from './ui.js';
import type { Column } from './tables.js';

/** One end of a structural variant, 1-based as the VCF writes it; `edge` is the junction, 0-based, as GBCore's. */
export interface Breakend { contig: string; position: number; orientation: number; edge: number }
/** A record's QUAL, null where it gives none, and as a card writes it. */
interface Quality { quality: number | null; qualityText: string | null }
/**
 * A structural variant as the engine reads an SV caller's VCF: its ends joined, its INFO kept in order. `key` is its place
 * among its file's, by which it is told from another: its ID may be `.`, or another event's too.
 */
export interface StructuralVariant extends Quality {
  key: number; file?: string; id: string; kind: string; start: Breakend; end: Breakend | null; filter: string; homology: string; inserted: string;
  support: number | null; length: number | null; label: string; fields: [string, string][];
}
/**
 * A VCF record as its track draws it. `id` is REX's own, for the one clicked, and `name` the record's; `firstBase` is where
 * its mark starts, past the base before a deletion; `structural` is the `key` of the event it is drawn for.
 */
export interface DrawnVariant extends Quality {
  id: string; name: string; contig: string; start: number; end: number; firstBase: number; label: string; kind: string; interval: boolean; pass: boolean; filter: string;
  reference: string; alternate: string; mate: string | null; structural: number | null; file?: string;
}
/** A VCF opened: an SV caller's, whose events the SV panel lists, or any other, drawn as a track. */
export interface VariantFile { path: string; structural: boolean; count: number; variants: StructuralVariant[] }
/** What tells an SV caller's event from every other open. */
export const eventKey = (variant: StructuralVariant) => `${variant.key} ${variant.file ?? ''}`;
/** The event a session kept: by its ID, and by where it starts, as an ID can be `.` or two events'. */
export const eventKept = (variants: StructuralVariant[], kept?: { id?: string; contig?: string; position?: number }) =>
  variants.find(variant => variant.id === kept?.id && variant.start.contig === kept.contig && variant.start.position === kept.position);

export const isPass = (filter: string) => filter === 'PASS' || filter === '.' || filter === '';
export const breakendPlace = (end: Breakend) => `${end.contig}:${shown(end.position - 1)}`;
export const qualitySaid = (variant: Quality) => variant.qualityText === null ? 'No QUAL' : `QUAL ${variant.qualityText}`;
/** A missing QUAL below every other. */
const qualityOf = (variant: Quality) => variant.quality ?? -Infinity;
/** Best quality first, as rows a table's own order leaves together are listed. */
export const byQuality = (a: Quality, b: Quality) => a.quality === b.quality ? 0 : qualityOf(b) > qualityOf(a) ? 1 : -1;
const bare = (contig: string) => contig.toLowerCase().replace(/^chr/, '');

/** Whether a search names it, as StructuralVariant.matches: a type, a chromosome, an end within a kilobase of chr:pos, or one in chr:start-end. */
export function svMatches(variant: StructuralVariant, text: string): boolean {
  const query = text.trim();
  if (!query) return true;
  if (query.toUpperCase() === variant.kind) return true;
  const sought = placeSought(query); if (!sought) return true;
  const { chromosome, between } = sought, ends = variant.end ? [variant.start, variant.end] : [variant.start];
  const here = ends.filter(end => bare(end.contig) === chromosome);
  return between === null ? here.length > 0 : !!between && here.some(end => isBetween(end.position, between));
}

/** Desktop REX's variant colours (RenderTheme.variant), light, dark and matrix. */
const variantColours: Record<string, Record<'light' | 'dark' | 'matrix', string>> = {
  SNV: { light: '#3c3c3c', dark: '#ced6e2', matrix: '#c8d2c8' },
  INS: { light: '#7618dc', dark: '#a87cf8', matrix: '#a078ff' },
  DEL: { light: '#c81e1e', dark: '#ee6054', matrix: '#ff5a46' },
  DUP: { light: '#1e6ec8', dark: '#58a2f0', matrix: '#50b4ff' },
  INV: { light: '#148c78', dark: '#34c4ac', matrix: '#00dcbe' },
  BND: { light: '#dc7800', dark: '#f6a83c', matrix: '#ffb43c' },
  OTHER: { light: '#828282', dark: '#8c94a0', matrix: '#788c78' },
};
/** A kind's colour; a single breakend's is a breakend's. */
export const variantColour = (kind: string, mode: 'light' | 'dark' | 'matrix') => (variantColours[kind === 'SGL' ? 'BND' : kind] ?? variantColours.OTHER)[mode];

/** The SV panel's columns, as StructuralVariantPanel's. */
export function svColumns(mode: 'light' | 'dark' | 'matrix'): Column<StructuralVariant>[] {
  const position = (end: Breakend | null) => end ? end.position : 0;
  return [
    { key: 'TYPE', width: 34, value: v => v.kind, showOnly: true, cell: v => `<b style="color:${variantColour(v.kind, mode)}">${escape(v.kind)}</b>` },
    { key: 'CHR', width: 52, value: v => v.start.contig, showOnly: true },
    { key: 'POS', width: 76, numeric: true, value: v => v.start.position, cell: v => shown(v.start.position - 1) },
    { key: 'LEN', width: 62, numeric: true, descendingFirst: true, atLeast: [50, 1000, 10000, 100000, 1000000], value: v => v.length ?? 0, cell: v => v.length === null ? '' : grouped(v.length) },
    { key: 'QUAL', width: 44, numeric: true, descendingFirst: true, atLeast: [1, 5, 10, 50, 100, 500], value: v => Math.trunc(qualityOf(v)), cell: v => escape(v.qualityText ?? '') },
    { key: 'VF', width: 34, numeric: true, descendingFirst: true, atLeast: [1, 5, 10, 50, 100, 500], value: v => v.support ?? 0, cell: v => v.support === null ? '' : grouped(v.support) },
    { key: 'CHR END', width: 52, value: v => v.end?.contig ?? '', showOnly: true },
    { key: 'POS END', width: 76, numeric: true, value: v => position(v.end), cell: v => v.end ? shown(v.end.position - 1) : '' },
    { key: 'FILTER', width: 80, grows: true, value: v => v.filter, showOnly: true, cell: v => `<span class="dim small">${escape(v.filter)}</span>` },
  ];
}

/** Both ends, which side of each the kept sequence lies, then what the caller says, every INFO field under a disclosure. */
export function svDetails(variant: StructuralVariant): string {
  const end = (label: string, breakend: Breakend) => `<div class="sv-end"><span>${label}</span><code>${escape(breakendPlace(breakend))}</code><small>${breakend.orientation === 1 ? 'keeps left ⟩' : '⟨ keeps right'}</small></div>`;
  const info = (key: string) => variant.fields.find(([name]) => name === key)?.[1];
  const inserted = variant.inserted.length > 40 ? `${variant.inserted.slice(0, 40)}…, ${variant.inserted.length} bp` : variant.inserted;
  return end('FROM', variant.start) + (variant.end ? end('TO', variant.end) : '')
    + (variant.id !== '.' ? field('ID', variant.id) : '') + (variant.length !== null ? field('Length', `${grouped(variant.length)} bp`) : '')
    + (variant.homology ? field('Homology', variant.homology) : '') + (variant.inserted ? field('Inserted', inserted) : '')
    + (variant.support !== null ? field('Support', `${variant.support} fragments`) : '')
    + (info('CIPOS') ? field('CIPOS', info('CIPOS')) : '') + (info('CIEND') ? field('CIEND', info('CIEND')) : '')
    + (variant.fields.length ? `<details class="info-fields"><summary>All INFO, ${variant.fields.length} fields</summary>${variant.fields.map(([key, value]) => field(key, value || 'set')).join('')}</details>` : '');
}

/** A variant on a line, as Copy puts it. */
export const variantSummary = (variant: DrawnVariant) =>
  [placeShown(variant.label), `${variant.contig}:${shownNumber(variant.start)}`, variant.name, variant.filter].filter(text => text && text !== '.').join(' ');

/** What clicking a variant says beside it, as VariantCard: a structural one in full with Open, any other its record. */
export function variantCard(variant: DrawnVariant, structural: StructuralVariant | undefined): string {
  const pass = isPass(variant.filter);
  const about = `<div class="variant-about"><code>${escape(variant.contig)}:${shown(variant.start)}</code>  <code>${escape(variant.reference)} &gt; ${escape(variant.alternate)}</code>`
    + (variant.name !== '.' ? `<br><code class="dim">${escape(variant.name)}</code>` : '') + (variant.mate ? `<br><span class="dim">Mate </span><code class="dim">${escape(placeShown(variant.mate))}</code>` : '') + '</div>';
  return `<div class="variant-card"><div class="variant-head"><strong>${escape(placeShown(variant.label))}</strong><span class="filter-capsule${pass ? ' pass' : ''}">${escape(pass ? 'PASS' : variant.filter)}</span><span class="spacer"></span><small class="dim">${escape(qualitySaid(variant))}</small></div>`
    + (structural ? svDetails(structural) : about)
    + `<hr><div class="button-row">${structural ? '<button class="small" data-variant-action="open" title="See both ends: in one view when they are near, else across the split">Open</button><button class="small" data-variant-action="panel">Show in SVs</button>' : ''}<button class="small" data-variant-action="copy">Copy the variant</button></div></div>`;
}

/** Where each variant was drawn, for a click to find; the last drawn is on top where lanes are shared. */
export interface VariantHit { variant: DrawnVariant; x0: number; x1: number; y0: number; y1: number }

/**
 * Variants as VariantTrackView draws them: spans for deletions, duplications and inversions, marks for the rest, each in
 * the first lane free of it, a breakend's lane kept free past its label; lanes as tall as a label wants while they fit,
 * thinner when not, shared only past that.
 */
export function drawVariants(canvas: HTMLCanvasElement, variants: DrawnVariant[], view: Locus, width: number, height: number, palette: Theme,
  mode: 'light' | 'dark' | 'matrix', selected: string | null, columns: InsertionColumn[] = [], none = 'No variants here'): VariantHit[] {
  const ctx = surface(canvas, width, height), sc = new Scale(view, width, columns);
  ctx.fillStyle = palette.background; ctx.fillRect(0, 0, width, height);
  if (!variants.length) {
    ctx.font = `10px ${fonts.system}`; ctx.fillStyle = palette.dim; ctx.textAlign = 'center'; ctx.textBaseline = 'top';
    ctx.fillText(none, width / 2, 6); ctx.textAlign = 'left'; return [];
  }
  ctx.font = `bold 8px ${fonts.system}`;
  const x = (position: number) => sc.x(position);
  const extent = (variant: DrawnVariant): [number, number] => { const x0 = x(variant.firstBase); return variant.interval ? [x0, Math.max(x(variant.end), x0 + 2)] : [x0 - 2, x0 + 3]; };
  const free: number[] = [];
  const lanes = variants.map(variant => {
    const [x0, mark] = extent(variant), x1 = variant.interval ? mark : mark + 3 + ctx.measureText(placeShown(variant.label)).width;
    let lane = free.findIndex(end => end < x0 - 2);
    if (lane < 0) { lane = free.length; free.push(x1); } else free[lane] = x1;
    return lane;
  });
  const room = height - 4, lane = Math.min(13, Math.max(5, room / Math.max(1, free.length))), fitting = Math.max(1, Math.floor(room / lane));
  const hits: VariantHit[] = [];
  ctx.textBaseline = 'top';
  variants.forEach((variant, index) => {
    const colour = variantColour(variant.kind, mode), [x0, x1] = extent(variant);
    const y = 2 + Math.min(lanes[index], fitting - 1) * lane, h = lane - 2;
    const left = Math.round(x0), right = Math.max(left + 1, Math.round(x1));
    if (variant.pass) { ctx.fillStyle = colour; ctx.fillRect(left, y, right - left, h); }
    else {
      ctx.globalAlpha = 0.35; ctx.fillStyle = colour; ctx.fillRect(left, y, right - left, h); ctx.globalAlpha = 1;
      ctx.strokeStyle = colour; ctx.lineWidth = 1; ctx.strokeRect(left + 0.5, y + 0.5, right - left - 1, h - 1);
    }
    if (variant.id === selected) { ctx.strokeStyle = palette.selection; ctx.lineWidth = 1.5; ctx.strokeRect(left - 1.5, y - 1.5, right - left + 3, h + 3); }
    // A label inside a span with room for it; a mark's beside it.
    if (lane >= 10) {
      const label = variant.interval ? variant.kind : placeShown(variant.label), size = ctx.measureText(label).width;
      if (variant.interval && right - left > size + 6) { ctx.fillStyle = palette.background; ctx.fillText(label, Math.max(left, 0) + 3, y); }
      else if (!variant.interval) { ctx.fillStyle = colour; ctx.fillText(label, right + 3, y); }
    }
    hits.push({ variant, x0: left - 3, x1: right + 3, y0: y - 1, y1: y + h + 1 });
  });
  return hits;
}

/** A feature of a table track, 0-based, its row's number in the table. */
export interface TableFeature { start: number; end: number; label: string; row: number; point: boolean }
export interface FeatureHit { feature: TableFeature; x0: number; x1: number; y0: number; y1: number }

/**
 * Features as FeatureTrackView draws them: labelled lanes while they hold every feature, else thin lanes with no
 * labels; a range a rounded bar, a point a tick with a head, the one clicked in the highlight colour.
 */
export function drawTableFeatures(canvas: HTMLCanvasElement, features: TableFeature[], view: Locus, width: number, height: number, palette: Theme,
  colours: { feature: string; highlight: string }, selected: number | null, columns: InsertionColumn[] = [], none = 'No features here'): FeatureHit[] {
  const ctx = surface(canvas, width, height), sc = new Scale(view, width, columns);
  ctx.fillStyle = palette.background; ctx.fillRect(0, 0, width, height);
  ctx.font = `9px ${fonts.system}`; ctx.textBaseline = 'top';
  if (!features.length) { ctx.fillStyle = palette.dim; ctx.textAlign = 'center'; ctx.fillText(none, width / 2, 6); ctx.textAlign = 'left'; return []; }
  const x = (position: number) => sc.x(position);
  const lanes = (laneHeight: number, labels: boolean) => {
    const count = Math.max(1, Math.floor((height - 4) / laneHeight)), free = new Array(count).fill(-Infinity), out: number[] = [];
    for (const feature of features) {
      const x0 = x(feature.start), x1 = Math.max(x(feature.end), x0 + 2), label = labels && feature.label ? ctx.measureText(feature.label).width + 4 : 0;
      const lane = free.findIndex(end => end < x0 - 2);
      if (lane < 0) { if (labels) return null; out.push(count - 1); continue; }
      free[lane] = Math.max(free[lane], x1 + label); out.push(lane);
    }
    return out;
  };
  const labelled = lanes(13, true), compact = !labelled, laneHeight = compact ? 5 : 13, placed = labelled ?? lanes(5, false)!;
  const hits: FeatureHit[] = [];
  features.forEach((feature, index) => {
    const x0 = x(feature.start), x1 = Math.max(x(feature.end), x0 + 2), y = 2 + placed[index] * laneHeight;
    ctx.fillStyle = feature.row === selected ? colours.highlight : colours.feature;
    let box: [number, number, number, number];
    if (compact) { ctx.fillRect(x0, y, x1 - x0, laneHeight - 1); box = [x0, y, x1, y + laneHeight - 1]; }
    else if (feature.point) {
      ctx.fillRect(x0 - 0.75, y, 1.5, laneHeight - 2); ctx.beginPath(); ctx.arc(x0, y + 2.5, 2.5, 0, Math.PI * 2); ctx.fill();
      box = [x0 - 3, y, x0 + 3, y + laneHeight - 2];
    } else { ctx.beginPath(); ctx.roundRect(x0, y + 2, x1 - x0, laneHeight - 6, 2); ctx.fill(); box = [x0, y + 2, x1, y + laneHeight - 4]; }
    if (!compact && feature.label) { ctx.fillStyle = palette.text; write(ctx, feature.label, feature.point ? x0 + 4 : x1 + 3, y - 0.5); }
    hits.push({ feature, x0: box[0] - 3, x1: box[2] + 3, y0: box[1] - 1, y1: box[3] + 1 });
  });
  return hits;
}
