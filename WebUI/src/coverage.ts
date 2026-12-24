import type { Locus } from './types.js';
import type { TranscriptInfo } from './genes.js';
import { surface, fonts, type Theme } from './render.js';
import { escape, grouped, shown } from './ui.js';

/** What the reads call at one base: A, C, G, T, N, a deletion over it and an insertion after it, forward and reverse apart. */
export interface BaseCounts { forward: number[]; reverse: number[]; reference: string | null }
const kinds = ['A', 'C', 'G', 'T', 'N', 'DEL', 'INS'];

/** CoveragePanel.rows: the depth and the share not the reference's base, then each kind, forward and reverse apart. */
export function countRows(counts: BaseCounts): [string, string][] {
  const count = (kind: number) => counts.forward[kind] + counts.reverse[kind];
  const depth = [0, 1, 2, 3, 4, 5].reduce((sum, kind) => sum + count(kind), 0), own = counts.reference ? kinds.slice(0, 4).indexOf(counts.reference) : -1;
  const share = (value: number) => depth > 0 ? `${Math.round(value / depth * 100)}%` : '0%';
  return [['Depth', `${depth}${own >= 0 ? `, ${share(depth - count(own))} not ${kinds[own]}` : ''}`],
    ...kinds.map((kind, index) => [index, kind] as const).filter(([index]) => index < 4 || count(index) > 0)
      .map(([index, kind]): [string, string] => [kind + (index === own ? ' (ref)' : ''), count(index) === 0 ? '0' : `${count(index)}   ${counts.forward[index]}+ ${counts.reverse[index]}−${index < 6 ? `   ${share(count(index))}` : ''}`])];
}
export const fieldRows = (rows: [string, string][]) => rows.map(([label, value]) => `<div class="field-row"><span>${escape(label)}</span><code>${escape(value)}</code></div>`).join('');

/** Depth over the view, as GBCore's CoverageSurvey.Depth: the share at each depth asked for, from 0 to 1. */
export interface Depth { bases: number; mean: number; median: number; atLeast: [number, number][] }
export function depthRows(depth: Depth, thresholds: number[]): [string, string][] {
  const share = new Map(depth.atLeast);
  return [['Depth', `${depth.mean.toFixed(1)}× mean, ${depth.median}× median`],
    ...thresholds.map((threshold): [string, string] => [`At ${threshold}× or more`, `${((share.get(threshold) ?? 0) * 100).toFixed(1)}% of bases`])];
}

/** One exon measured: 1-based, inclusive; `atLeast` its share of bases at the depth asked for. */
export interface ExonDepth { rank: number; start: number; end: number; mean: number; atLeast: number }
export function exonRows(exons: ExonDepth[], depth: number): string {
  return exons.map(exon => `<div class="exon-row"><button class="link" data-exon="${exon.rank}">Exon ${exon.rank}</button><code class="${exon.atLeast < 0.95 ? 'amber' : ''}">${exon.mean.toFixed(1)}×</code>`
    + `<code class="dim">${Math.round(exon.atLeast * 100)}% at ${depth}×</code><code class="dim">${grouped(exon.end - exon.start + 1)} bp</code></div>`).join('');
}

/** A junction as the window counts it: the intron, 0-based and half open, and the reads across it by strand. */
export type Junction = [start: number, end: number, forward: number, reverse: number];
export type SashimiStrand = 'Both' | '+' | '−';
export const junctionReads = (junction: Junction, strand: SashimiStrand) => strand === 'Both' ? junction[2] + junction[3] : strand === '+' ? junction[2] : junction[3];

/** One junction as the plot draws it: a curve, its thickness for its reads, and its count where that has room. */
export interface SashimiShape { from: [number, number]; control: [number, number]; to: [number, number]; width: number; label?: { text: string; x: number; y: number; width: number } }

/**
 * Where each junction goes, the most read first. With both ends in view, an arc rising from the coverage at each end,
 * as SashimiCard draws it, its count at the top. With one end past the edge, the arc rises from the end in view to
 * the edge it leaves by, its count there with an arrow, rather than running off the plot with its count out of sight.
 * One crossing the whole view has no end in it to draw from: it is in the list alone.
 */
export function sashimiShapes(view: Locus, depth: number[], junctions: [Junction, number][], width: number, measure: (text: string) => number, height = 132): SashimiShape[] {
  const baseline = height - 16, band = 52, deepest = Math.max(1, ...depth), column = width / Math.max(1, depth.length), span = Math.max(1, view.end - view.start);
  const x = (position: number) => (position - view.start) / span * width;
  const top = (position: number) => { const index = Math.floor(x(position) / column); return index >= 0 && index < depth.length ? baseline - depth[index] / deepest * band : baseline; };
  const inView = (at: number) => at >= 0 && at <= width;
  const most = Math.max(1, ...junctions.map(([, reads]) => reads)), labels: [number, number, number, number][] = [], shapes: SashimiShape[] = [];
  for (const [junction, reads] of [...junctions].sort((a, b) => b[1] - a[1])) {
    const x0 = x(junction[0]), x1 = x(junction[1]), left = inView(x0), right = inView(x1);
    if (!left && !right) continue;
    let shape: SashimiShape, text = String(reads), at: number, apex: number;
    if (left && right) {
      const y0 = top(junction[0] - 1), y1 = top(junction[1]);
      apex = Math.min(y0, y1) - Math.max(8, Math.min((x1 - x0) * 0.4, Math.min(y0, y1) - 14));
      shape = { from: [x0, y0], control: [(x0 + x1) / 2, 2 * apex - (y0 + y1) / 2], to: [x1, y1], width: 0.75 + 2.5 * reads / most };
      at = (x0 + x1) / 2;
    } else {
      const end = left ? x0 : x1, y = left ? top(junction[0] - 1) : top(junction[1]), edge = left ? width : 0;
      apex = y - Math.max(8, Math.min((x1 - x0) * 0.4, y - 14));
      shape = { from: [end, y], control: [end, apex], to: [edge, apex], width: 0.75 + 2.5 * reads / most };
      text = left ? `${reads} ›` : `‹ ${reads}`;
      const w = measure(text) + 4;
      at = left ? width - w / 2 : w / 2;
    }
    const w = measure(text) + 4, h = 11, box: [number, number, number, number] = [at - w / 2, apex - 1 - h / 2, at + w / 2, apex - 1 + h / 2];
    if (box[0] >= 0 && box[2] <= width && !labels.some(other => other[0] < box[2] && box[0] < other[2] && other[1] < box[3] && box[1] < other[3])) {
      labels.push(box);
      shape.label = { text, x: at, y: apex - 1, width: w };
    }
    shapes.push(shape);
  }
  return shapes;
}

/**
 * A sashimi plot as SashimiCard draws it: the coverage in 360 columns, each junction as sashimiShapes places it,
 * thicker for more reads, the most read first; under them the exons of the genes in view.
 */
export function drawSashimi(canvas: HTMLCanvasElement, view: Locus, depth: number[], junctions: [Junction, number][], exons: TranscriptInfo[], width: number,
  palette: Theme, colours: { forward: string; reverse: string }, strand: SashimiStrand) {
  const height = 132, ctx = surface(canvas, width, height), baseline = height - 16, band = 52;
  const deepest = Math.max(1, ...depth), column = width / Math.max(1, depth.length), span = Math.max(1, view.end - view.start);
  const x = (position: number) => (position - view.start) / span * width;
  ctx.fillStyle = palette.coverage;
  depth.forEach((value, index) => { if (value > 0) { const h = value / deepest * band; ctx.fillRect(index * column, baseline - h, column + 0.5, h); } });
  const arc = strand === 'Both' ? palette.text : strand === '+' ? colours.forward : colours.reverse;
  ctx.font = `600 9px ${fonts.mono}`; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
  for (const shape of sashimiShapes(view, depth, junctions, width, text => ctx.measureText(text).width, height)) {
    ctx.beginPath(); ctx.moveTo(...shape.from); ctx.quadraticCurveTo(...shape.control, ...shape.to);
    ctx.globalAlpha = strand === 'Both' ? 0.55 : 1; ctx.strokeStyle = arc; ctx.lineWidth = shape.width; ctx.stroke(); ctx.globalAlpha = 1;
    if (!shape.label) continue;
    const { text, x: cx, y: cy, width: w } = shape.label, h = 11;
    ctx.globalAlpha = 0.85; ctx.fillStyle = palette.background; ctx.beginPath(); ctx.roundRect(cx - w / 2, cy - h / 2, w, h, 2); ctx.fill(); ctx.globalAlpha = 1;
    ctx.fillStyle = palette.text; ctx.fillText(text, cx, cy + 0.5);
  }
  ctx.textAlign = 'left';
  const axis = height - 6;
  for (const transcript of exons) {
    if (transcript.end <= view.start || transcript.start > view.end) continue;
    ctx.fillStyle = palette.dim; ctx.fillRect(x(transcript.start - 1), axis - 0.5, x(transcript.end) - x(transcript.start - 1), 1);
    ctx.fillStyle = colours.forward;
    for (const [, start, end] of transcript.exons) ctx.fillRect(x(start - 1), axis - 4, Math.max(1, x(end) - x(start - 1)), 8);
  }
}

/** Each junction listed, the most read first, at most twenty: the intron's first and last base, its length and its reads. */
export function sashimiList(junctions: [Junction, number][], strand: SashimiStrand, listed = 20): string {
  const ordered = junctions.map((entry, index) => ({ entry, index })).sort((a, b) => b.entry[1] - a.entry[1]);
  return ordered.slice(0, listed).map(({ entry: [junction, reads], index }) => `<div class="junction-row"><button class="link" data-junction="${index}">${shown(junction[0])}–${shown(junction[1] - 1)}</button>`
    + `<small class="dim">${grouped(junction[1] - junction[0])} bp</small><code>${reads}</code>${strand === 'Both' ? `<small class="dim">${junction[2]}+ ${junction[3]}−</small>` : ''}</div>`).join('')
    + (ordered.length > listed ? `<p class="dim small">${ordered.length - listed} more with fewer reads, which the copy button takes too</p>` : '');
}

/** One bar of the chromosome chart, as CoverageSurvey.ChromosomeBar. */
export interface ChromosomeBar { name: string; kind: 'chromosome' | 'other' | 'unmapped'; reads: number; length: number; contigs: number }

/** A count as a person says it: 61.0 M, 12.5 K, 840. */
export const countText = (reads: number) => reads >= 1e6 ? `${(reads / 1e6).toFixed(1)} M` : reads >= 1e3 ? `${(reads / 1e3).toFixed(1)} K` : String(reads);

/** A count axis in reads, thousands or millions, to a round top in steps of 1, 2 or 5 of a power of ten. */
function countAxis(largest: number) {
  const [divisor, title] = largest >= 1e6 ? [1e6, 'millions of reads'] : largest >= 1e3 ? [1e3, 'thousands of reads'] : [1, 'reads'];
  const scaled = Math.max(1, largest / divisor), rough = scaled / 4, power = 10 ** Math.floor(Math.log10(rough));
  const step = [1, 2, 5, 10].map(multiple => multiple * power).find(value => value >= rough) ?? power * 10;
  const top = Math.ceil(scaled / step) * step, ticks: number[] = [];
  for (let tick = 0; tick <= top + step / 1e6; tick += step) ticks.push(tick);
  return { divisor, title, top, ticks, label: (tick: number) => Number.isInteger(tick) ? String(tick) : tick.toFixed(1) };
}

/** The chart's words: the whole file's totals, or what the hovered bar is. */
export function chartReadout(bars: ChromosomeBar[], hovered: string | null): string {
  const bar = bars.find(candidate => candidate.name === hovered);
  if (!bar) {
    const mapped = bars.filter(candidate => candidate.kind !== 'unmapped').reduce((sum, candidate) => sum + candidate.reads, 0);
    return `${countText(mapped)} reads mapped, ${countText(bars.find(candidate => candidate.kind === 'unmapped')?.reads ?? 0)} unmapped. Hover a bar for more.`;
  }
  if (bar.kind === 'chromosome') return `${bar.name}: ${countText(bar.reads)} reads. Click to go there.`;
  if (bar.kind === 'other') return `Other: ${countText(bar.reads)} reads on ${grouped(bar.contigs)} contigs: alts, decoys, unplaced scaffolds and HLA.`;
  return `Unmapped: ${countText(bar.reads)} reads that did not align.`;
}

/** Mapped reads per chromosome as bars, then Other and Unmapped in a neutral, over a count axis, as ChromosomeChart. */
export function chromosomeChart(bars: ChromosomeBar[], id: string): string {
  const axis = countAxis(Math.max(0, ...bars.map(bar => bar.reads))), at = (value: number) => axis.top > 0 ? Math.min(1, value / axis.top) * 100 : 0;
  return `<div class="chart" data-chart="${escape(id)}"><p class="chart-readout">${escape(chartReadout(bars, null))}</p><div class="chart-body"><div class="chart-labels">`
    + bars.map(bar => `<button class="chart-label" data-bar="${escape(bar.name)}" data-kind="${bar.kind}">${escape(bar.name)}</button>`).join('')
    + `</div><div class="chart-plot"><div class="chart-rows">${axis.ticks.map(tick => `<span class="chart-grid" style="left:${at(tick)}%"></span>`).join('')}`
    + bars.map(bar => `<div class="chart-row" data-bar="${escape(bar.name)}" data-kind="${bar.kind}">${bar.reads > 0 ? `<span class="chart-bar ${bar.kind}" style="width:max(1px, ${at(bar.reads / axis.divisor)}%)"></span>` : ''}</div>`).join('')
    + `</div><div class="chart-axis">${axis.ticks.map((tick, index) => `<span style="left:${at(tick)}%"${index === axis.ticks.length - 1 ? ' class="last"' : ''}>${axis.label(tick)}</span>`).join('')}</div><div class="chart-title">${axis.title}</div></div></div></div>`;
}
