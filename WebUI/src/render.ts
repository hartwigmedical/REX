import type { Locus, RenderWindow, Feature, Settings } from './types.js';
import { MARK_IN_CLIP, MARK_MISMATCH, MARK_INSERTED, READ_SPAN_LIMIT, INSERTION_SPAN_LIMIT, INDEL_QUALITY_TOP, Scale, indelQualityFraction, isAligned, operations, recordAt, recordKey, type InsertionColumn } from './data.js';

/** Desktop REX's Theme, light and dark (RenderTheme.swift). */
export interface Theme {
  background: string; panel: string; grid: string; text: string; dim: string; chipFill: string; chipEdge: string; chipText: string;
  selection: string; coverage: string; guide: string; defaultRead: string; supplementary: string; insertion: string; deletion: string;
  skip: string; connector: string; smallInsert: string; largeInsert: string; orientationRL: string; orientationRR: string; orientationLL: string;
  groups: string[]; reference: Record<string, string>;
  highlight: string; feature: string; marker: string; chartBar: string; chartMuted: string; card: string; failing: string;
  /** An Ultima read's indel marks, as IGV colours an indel's quality: blue at Q0 to red at Q40 and above. */
  indelQualityLow: string; indelQualityHigh: string;
  /** Realignment verdicts, by the names BatchRealigner gives them. */
  verdicts: Record<string, string>;
}
export type ThemeMode = 'light' | 'dark' | 'matrix';
const verdictNames = ['Nearby', 'Ambiguous, MAPQ 0', 'Same contig, far', 'Same contig, very far', 'Other contig'];
const verdicts = (colours: string[]) => Object.fromEntries(verdictNames.map((name, index) => [name, colours[index]]));
export const themes: Record<ThemeMode, Theme> = {
  light: { background: '#ffffff', panel: '#f4f5f7', grid: '#d8dce2', text: '#1b2028', dim: '#67717e', chipFill: '#e0f1ea', chipEdge: '#a6d0be', chipText: '#1f664c',
    selection: '#007aff', coverage: '#afafaf', guide: '#5a6473', defaultRead: '#b9b9b9', supplementary: '#3182bd', insertion: '#7618dc', deletion: '#000000',
    skip: '#96b8c8', connector: '#c8c8c8', smallInsert: '#000096', largeInsert: '#c80000', orientationRL: '#009600', orientationRR: '#1432c8', orientationLL: '#009696',
    groups: ['#dc6e14', '#7846c8', '#c8283c', '#2882aa', '#288c50', '#828282'], reference: { A: '#007b00', C: '#005ad1', G: '#ab5b00', T: '#d10000', N: '#808080' },
    highlight: '#ffc800', feature: '#5c7896', marker: '#e8762e', chartBar: '#1a9463', chartMuted: '#4f5765', card: '#ffffff', failing: '#dc3232',
    indelQualityLow: '#0000ff', indelQualityHigh: '#ff0000',
    verdicts: verdicts(['#b9b9b9', '#969696', '#e6aa28', '#e66e1e', '#c81e50']) },
  dark: { background: '#181a1f', panel: '#202329', grid: '#3a3f48', text: '#dee4ee', dim: '#8c96a5', chipFill: '#223a32', chipEdge: '#406a5a', chipText: '#a0dec4',
    selection: '#4a9eff', coverage: '#6e7682', guide: '#a0aab9', defaultRead: '#787e8a', supplementary: '#56a0d6', insertion: '#a87cf8', deletion: '#d6dce6',
    skip: '#7692a2', connector: '#4c525c', smallInsert: '#5a78eb', largeInsert: '#e85858', orientationRL: '#46c346', orientationRR: '#5076eb', orientationLL: '#32bebe',
    groups: ['#f69646', '#aa82f5', '#f0646e', '#5ab4dc', '#5ac882', '#969ca8'], reference: { A: '#00c000', C: '#006eff', G: '#ff8700', T: '#ff0000', N: '#808080' },
    highlight: '#ffd633', feature: '#8caacd', marker: '#ff985c', chartBar: '#2ea673', chartMuted: '#6b7482', card: '#181a1f', failing: '#f05a5a',
    indelQualityLow: '#6080ff', indelQualityHigh: '#ff6060',
    verdicts: verdicts(['#787e8a', '#8c929e', '#eeb642', '#f08c46', '#f05a82']) },
  // A green phosphor terminal: black ground, green rule, the four bases kept apart rather than all going green.
  matrix: { background: '#000804', panel: '#03120a', grid: '#004422', text: '#00ff66', dim: '#009646', chipFill: '#002814', chipEdge: '#00783c', chipText: '#00ff66',
    selection: '#beff00', coverage: '#007038', guide: '#00ff66', defaultRead: '#005c2e', supplementary: '#00c8a0', insertion: '#8c78ff', deletion: '#00ff66',
    skip: '#008264', connector: '#004828', smallInsert: '#3cc8ff', largeInsert: '#ff5a3c', orientationRL: '#96ff3c', orientationRR: '#50b4ff', orientationLL: '#00e6c8',
    groups: ['#ffaa3c', '#aa82ff', '#ff5a64', '#3cc8e6', '#00e678', '#6e9678'], reference: { A: '#00c000', C: '#006eff', G: '#ff8700', T: '#ff0000', N: '#808080' },
    highlight: '#beff00', feature: '#00be78', marker: '#ffc800', chartBar: '#00dc6e', chartMuted: '#00783c', card: '#000e07', failing: '#ff5046',
    indelQualityLow: '#6080ff', indelQualityHigh: '#ff6060',
    verdicts: verdicts(['#005c2e', '#007846', '#f0c828', '#ffaa28', '#ff5a8c']) },
};
/** Strand and base colours, the same in both themes (ReadColours.swift). */
export const defaultColours: Record<string, string> = { forward: '#e0a6a6', reverse: '#ababe0', A: '#14b840', C: '#1f8cff', G: '#ffa11f', T: '#ff3d4d', N: '#808080' };
const chromosomes = [[80, 80, 255], [206, 61, 50], [116, 155, 88], [220, 200, 90], [70, 105, 131], [186, 99, 56], [93, 177, 221], [128, 34, 104], [90, 190, 90], [213, 149, 167],
  [146, 72, 34], [131, 123, 141], [199, 81, 39], [213, 143, 92], [122, 101, 165], [228, 175, 105], [59, 27, 83], [160, 190, 140], [97, 42, 121], [174, 31, 99], [220, 180, 80],
  [90, 101, 94], [204, 153, 0], [153, 204, 0]];
export const fonts = {
  system: '-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif',
  mono: 'ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace',
};
export const themeMode = (settings: Settings): ThemeMode => settings.themeMode === 'matrix' ? 'matrix' : settings.dark ? 'dark' : 'light';
export const theme = (settings: Settings) => themes[themeMode(settings)];
/** Positions shown from 1 or from 0, as Settings says; the ruler and centre label follow it. */
let offset = 1;
export const setRulerBase = (base: string) => { offset = base === '0-based' ? 0 : 1; };

type RGB = [number, number, number];
const rgbCache = new Map<string, RGB>();
function rgb(colour: string): RGB {
  let value = rgbCache.get(colour);
  if (!value) { value = [1, 3, 5].map(at => parseInt(colour.slice(at, at + 2), 16)) as RGB; rgbCache.set(colour, value); }
  return value;
}
const mix = (a: RGB, b: RGB, fraction: number): RGB => [0, 1, 2].map(i => Math.round(a[i] * (1 - fraction) + b[i] * fraction)) as RGB;
const css = ([r, g, b]: RGB, alpha = 1) => alpha >= 1 ? `rgb(${r},${g},${b})` : `rgba(${r},${g},${b},${+alpha.toFixed(3)})`;

/** Shade by's choices, as the desktop's: how sure a read's place is, whatever its colour, as IGV's Shade alignments by. */
export const SHADE_CHOICES = ['None', 'Mapping quality', 'Mapping quality, low stands out'];
/**
 * Where a read's MAPQ sits in the shading, 0 to 255, as the desktop's: 0 at or below the low end set under Shade by, MAPQ 0
 * among them, 255 from its high end, the read's own colour, in a straight gradient between, so two reads of different MAPQ
 * in the range never share a shade. With low standing out it runs the other way, as IGV's Mapping quality low does. A read
 * is always filled: MAPQ 0 drawn as an outline, as IGV draws it, read as a box.
 */
export function mappingQualityLevel(mapq: number, shade = { low: 0, high: 60 }, lowStandsOut = false) {
  const level = shade.high > shade.low ? Math.round(Math.min(1, Math.max(0, (mapq - shade.low) / (shade.high - shade.low))) * 255) : mapq >= shade.high ? 255 : 0;
  return lowStandsOut ? 255 - level : level;
}
/** How solid a read is at a level: a third at its palest, so it is still plainly there, and whole at 255. */
export const mappingQualityAlpha = (level: number) => 0.33 + 0.67 * Math.min(255, Math.max(0, level)) / 255;
/**
 * A read's colour at a level, as the desktop's: its own at 255, and below it paler, its hue kept, so MAPQ 0 is the palest
 * shade of the read's own colour; greyed to a fifth of its hue, it read as grey. Mixed with the background, not
 * see-through, as reads never overlap; `strength` is how solid the read is besides.
 */
export function mappingQualityShaded(colour: RGB, level: number, ground: RGB, strength = 1): RGB {
  if (level >= 255) return colour;
  const fraction = strength * mappingQualityAlpha(level);
  return [0, 1, 2].map(at => Math.round(ground[at] + (colour[at] - ground[at]) * fraction)) as RGB;
}
/** The colour a read of `colour` takes at a MAPQ, as Shade by draws it, for its strip. */
export const shadedAt = (colour: string, mapq: number, settings: Settings, ground: string) =>
  css(mappingQualityShaded(rgb(colour), mappingQualityLevel(mapq, settings.mapqShade, settings.shadeBy === 'Mapping quality, low stands out'), rgb(ground)));

/** Each read's realignment verdict by its name hash, while the pileup is coloured by them. */
let verdictsShown: Record<string, string> | undefined;
/**
 * A read's colour as desktop REX's colourFor picks it, before shading and fading: R1 and R2 alike, as a lighter R2 read as
 * a lower MAPQ, which is what a read's shade says.
 */
export function readColour(c: RenderWindow['columns'], i: number, settings: Settings, palette: Theme): RGB {
  if (c.colours[4 * i + 3]) return [c.colours[4 * i], c.colours[4 * i + 1], c.colours[4 * i + 2]];
  const flag = c.flag[i], colours = { ...defaultColours, ...settings.colours };
  let colour: RGB;
  switch (settings.colourBy) {
    // Every read, a supplementary too: drawn blue, it passed for a reverse read.
    case 'None': colour = rgb(palette.defaultRead); break;
    case 'Group': colour = rgb(c.group[i] !== 255 ? palette.groups[c.group[i] % palette.groups.length] : palette.defaultRead); break;
    // Both mates one colour, their fragment's, in the strand colours Strand uses.
    case 'Fragment strand': colour = rgb(reverseFragment(c, i) ? colours.reverse : colours.forward); break;
    case 'Insert size': colour = insertSizeColour(c, i, settings, palette) ?? rgb(palette.defaultRead); break;
    case 'Pair orientation': colour = orientationColour(c, i, palette) ?? rgb(palette.defaultRead); break;
    case 'Realignment verdict': { const verdict = verdictsShown?.[c.hash[i]]; colour = rgb(verdict ? palette.verdicts[verdict] ?? palette.defaultRead : palette.defaultRead); break; }
    default: colour = rgb(flag & 16 ? colours.reverse : colours.forward);
  }
  return colour;
}
/**
 * Whether a read's fragment lies on the reverse strand, as IGV's first-of-pair strand and desktop REX's Fragment strand:
 * R1's own strand, so R2 takes its mate's, or the other way to its own with its mate unplaced. An unpaired read is a
 * fragment of its own.
 */
export function reverseFragment(c: RenderWindow['columns'], i: number): boolean {
  const flag = c.flag[i];
  if (!(flag & 1) || flag & 64) return !!(flag & 16);
  return c.mateChromosome[i] !== 0 ? !!(flag & 32) : !(flag & 16);
}
/** None 0, small 1, large 2, same strand 3, or 100 and the mate's chromosome, as desktop REX's insertSizeKind. */
function insertKind(c: RenderWindow['columns'], i: number, settings: Settings): number {
  const mate = c.mateChromosome[i];
  if (!(c.flag[i] & 1) || mate === 0) return 0;
  if (mate !== 254) return mate === 255 ? 2 : 100 + mate;
  if (!!(c.flag[i] & 16) === !!(c.flag[i] & 32)) return 3;
  const size = Math.abs(c.insertSize[i]);
  return size === 0 ? 0 : size < (settings.insertSmall || 150) ? 1 : size > (settings.insertLarge || 1000) ? 2 : 0;
}
function insertSizeColour(c: RenderWindow['columns'], i: number, settings: Settings, palette: Theme): RGB | null {
  const kind = insertKind(c, i, settings);
  return kind === 1 ? rgb(palette.smallInsert) : kind === 2 ? rgb(palette.largeInsert) : kind === 3 ? rgb(palette.orientationLL)
    : kind > 100 ? chromosomes[Math.min(chromosomes.length, kind - 100) - 1] as RGB : null;
}
/** Expected 0, RR 1, LL 2, RL 3, from AlignmentWindow.PairFacing: inward 0, outward 1, same strand 2, elsewhere 3, unpaired 4. */
const orientationKind = (c: RenderWindow['columns'], i: number) => c.facing[i] === 1 ? 3 : c.facing[i] === 2 ? (c.flag[i] & 16 ? 1 : 2) : 0;
function orientationColour(c: RenderWindow['columns'], i: number, palette: Theme): RGB | null {
  const kind = orientationKind(c, i);
  return kind === 1 ? rgb(palette.orientationRR) : kind === 2 ? rgb(palette.orientationLL) : kind === 3 ? rgb(palette.orientationRL) : null;
}

export function surface(canvas: HTMLCanvasElement, width: number, height: number) {
  const ratio = window.devicePixelRatio || 1;
  if (canvas.width !== Math.round(width * ratio) || canvas.height !== Math.round(height * ratio)) {
    canvas.width = Math.round(width * ratio); canvas.height = Math.round(height * ratio);
  }
  canvas.style.width = width + 'px'; canvas.style.height = height + 'px';
  const context = canvas.getContext('2d')!; context.setTransform(ratio, 0, 0, ratio, 0, 0);
  context.clearRect(0, 0, width, height); words.delete(canvas); return context;
}
/** Words on a canvas that can name something of the person's own, a table's label or a path, and where they are. */
export interface Word { text: string; x: number; y: number; width: number; height: number }
const words = new WeakMap<HTMLCanvasElement, Word[]>();
export const wordsOn = (canvas: HTMLCanvasElement): Word[] => words.get(canvas) ?? [];
/** Draws such words and keeps their place, for a screenshot to cover those that could name a sample. */
export function write(ctx: CanvasRenderingContext2D, text: string, x: number, y: number) {
  ctx.fillText(text, x, y);
  const box = ctx.measureText(text), word = { text, x: x - box.actualBoundingBoxLeft, y: y - box.actualBoundingBoxAscent,
    width: box.actualBoundingBoxLeft + box.actualBoundingBoxRight, height: box.actualBoundingBoxAscent + box.actualBoundingBoxDescent };
  const held = words.get(ctx.canvas); held ? held.push(word) : words.set(ctx.canvas, [word]);
}

/** About eight ticks across, fewer where labels would run into each other, on 1, 2 or 5 times a power of ten. */
export function rulerTickStep(span: number, width: number, labelWidth = 60): number {
  const apart = width > 0 ? Math.ceil((labelWidth + 12) / width * span) : 1;
  const target = Math.max(1, Math.floor(span / 8), apart), magnitude = 10 ** Math.floor(Math.log10(target));
  for (const multiple of [1, 2, 5, 10]) if (target <= magnitude * multiple) return Math.max(1, magnitude * multiple);
  return Math.max(1, magnitude * 10);
}
export function drawRuler(canvas: HTMLCanvasElement, locus: Locus, width: number, palette: Theme, columns: InsertionColumn[] = []) {
  const height = 20, ctx = surface(canvas, width, height), span = locus.end - locus.start, sc = new Scale(locus, width, columns);
  ctx.fillStyle = palette.panel; ctx.fillRect(0, 0, width, height);
  ctx.font = `10px ${fonts.system}`; ctx.textBaseline = 'top';
  const step = rulerTickStep(span, width, ctx.measureText(locus.end.toLocaleString('en-US')).width);
  for (let tick = Math.floor(locus.start / step) * step; tick <= locus.end; tick += step) {
    const x = sc.x(tick);
    if (x < 0 || x > width) continue;
    ctx.fillStyle = palette.grid; ctx.fillRect(Math.round(x), height - 6, 1, 6);
    const label = (tick + offset).toLocaleString('en-US');
    if (x + ctx.measureText(label).width + 4 < width) { ctx.fillStyle = palette.dim; ctx.fillText(label, x + 3, 3); }
  }
  // The centre base, under the row above that names it, between two short lines at the foot, as a pinned base is boxed,
  // or one where bases are too narrow to box.
  const centre = locus.start + Math.floor(span / 2), left = sc.x(centre), right = sc.right(centre), ratio = window.devicePixelRatio || 1;
  const snap = (value: number) => Math.round(value * ratio) / ratio;
  ctx.fillStyle = palette.chipEdge;
  if (right - left >= 4) { ctx.fillRect(snap(left), height - 8, 1, 8); ctx.fillRect(snap(right) - 1, height - 8, 1, 8); }
  else ctx.fillRect(snap((left + right) / 2), height - 8, 1, 8);
}
/** The row above the ruler naming the centre base, the one sorting by base uses. */
export function drawCentre(canvas: HTMLCanvasElement, locus: Locus, width: number, palette: Theme, columns: InsertionColumn[] = []) {
  const height = 19, ctx = surface(canvas, width, height), span = locus.end - locus.start, sc = new Scale(locus, width, columns);
  ctx.fillStyle = palette.panel; ctx.fillRect(0, 0, width, height);
  const centre = locus.start + Math.floor(span / 2), x = (sc.x(centre) + sc.right(centre)) / 2, label = (centre + offset).toLocaleString('en-US');
  ctx.font = `600 10px ${fonts.system}`; ctx.textBaseline = 'top';
  const textWidth = ctx.measureText(label).width, box = { x: Math.round(x - textWidth / 2 - 5), y: 1, w: Math.round(textWidth + 10), h: 14 };
  ctx.beginPath(); ctx.roundRect(box.x + 0.5, box.y + 0.5, box.w - 1, box.h - 1, 4);
  ctx.fillStyle = palette.chipFill; ctx.fill(); ctx.strokeStyle = palette.chipEdge; ctx.lineWidth = 1; ctx.stroke();
  ctx.fillStyle = palette.chipText; ctx.fillText(label, box.x + 5, box.y + 2);
}

/** The depth track's height. */
export const COVERAGE_HEIGHT = 52;
/** An insertion mark's height, and the shortest depth track with marks, which keeps all of a shorter one for its bars. */
export const MARK_HEIGHT = 5, SHORTEST_WITH_MARKS = 32;
/**
 * What the foot of the depth track keeps clear under the marks, as the desktop's does for the edge that resizes its
 * track there, half of that edge's 10 points: kept here, where the track has no such edge, so the two look alike.
 */
export const MARK_CLEARANCE = 5;
/**
 * The strip along the foot of the depth track that holds the insertion marks, as the desktop's CoverageView.markStrip:
 * the clearance, a mark, a point apart and the line the bars stand on. Only while the view is narrow enough for marks
 * and the track tall enough to spare it; set by the view, not by whether a site is in it, so panning never moves the bars.
 */
export const markStrip = (trackHeight: number, span: number) =>
  span <= INSERTION_SPAN_LIMIT && trackHeight >= SHORTEST_WITH_MARKS ? MARK_CLEARANCE + MARK_HEIGHT + 2 : 0;

/** The deepest base under each column of pixels, or a bar a base when bases are wider than a pixel. */
export function drawCoverage(canvas: HTMLCanvasElement, data: RenderWindow | undefined, region: Locus, width: number, palette: Theme, colours: Record<string, string> = defaultColours,
  opened: InsertionColumn[] = []): number {
  const height = COVERAGE_HEIGHT, ctx = surface(canvas, width, height);
  ctx.fillStyle = palette.background; ctx.fillRect(0, 0, width, height);
  if (!data || data.locus.contig !== region.contig || !data.coverage.length) return 0;
  const bin = data.coverageBin, from = data.locus.start, values = data.coverage, sc = new Scale(region, width, opened);
  // A bar a base where bases are a pixel or wider, or columns open, each between that base's own edges as the reads draw
  // it, part way into the first after a pinch; else a bar a slice of the width. Each knows the bases it covers, so a base's
  // colours go on its own bar alone: from a slice's fractional start, a base's colours went on the bar before it too.
  const span = region.end - region.start, perBase = sc.columns.length > 0 || sc.cell >= 1;
  const columns = perBase ? span + (sc.shift > 0 ? 1 : 0) : Math.min(Math.ceil(width), Math.max(1, Math.ceil(span / bin)));
  const first = region.start + sc.shift, depth = new Float64Array(columns), x0 = new Float64Array(columns), x1 = new Float64Array(columns);
  const lows = new Float64Array(columns), highs = new Float64Array(columns);
  let peak = 0;
  for (let column = 0; column < columns; column++) {
    const a = perBase ? region.start + column : first + column * span / columns, b = perBase ? a + 1 : first + (column + 1) * span / columns;
    let most = 0;
    for (let at = Math.max(0, Math.floor((a - from) / bin)); at < values.length && from + at * bin < b; at++) most = Math.max(most, values[at]);
    depth[column] = most; peak = Math.max(peak, most); lows[column] = a; highs[column] = b;
    x0[column] = perBase ? sc.x(a) : (a - first) / sc.basesPerPixel;
    x1[column] = perBase ? sc.right(a) : (b - first) / sc.basesPerPixel;
  }
  ctx.fillStyle = palette.coverage;
  // The bars stand on a line above the insertion marks' strip, if any.
  const strip = markStrip(height, span), foot = height - strip;
  const usable = foot - 4, ratio = window.devicePixelRatio || 1;
  // Columns where a fifth of the call quality is another base than the reference's, split by their calls.
  // The engine lists them in order of position, five numbers each, so one walk along them serves every column.
  const list = data.alleles ?? [];
  let next = 0;
  for (let column = 0; column < columns; column++) {
    if (!depth[column]) continue;
    const h = Math.round(usable * depth[column] / Math.max(1, peak)), left = Math.round(x0[column] * ratio) / ratio, w = Math.max(1 / ratio, Math.round(x1[column] * ratio) / ratio - left);
    const from = Math.floor(lows[column]), to = Math.ceil(highs[column]);
    while (next + 4 < list.length && list[next] < from) next += 5;
    const split = next + 4 < list.length && list[next] < Math.max(to, from + 1) ? alleleIn(list, next, data, Math.max(to, from + 1)) : null;
    if (!split) { ctx.fillRect(left, foot - h, w, h); continue; }
    const total = split.counts.reduce((sum, count) => sum + count, 0);
    let top = foot;
    for (const kind of [split.own, ...[0, 1, 2, 3].filter(kind => kind !== split.own)]) {
      if (!split.counts[kind]) continue;
      const piece = h * split.counts[kind] / total;
      ctx.fillStyle = kind === split.own ? palette.coverage : colours['ACGT'[kind]] ?? defaultColours['ACGT'[kind]];
      ctx.fillRect(left, top - piece, w, piece); top -= piece;
    }
    ctx.fillStyle = palette.coverage;
  }
  if (strip > 0) { ctx.fillStyle = palette.grid; ctx.fillRect(0, foot, width, 1); }
  // A dark purple mark at each site where enough reads insert, as wide as its column where one is open, and a faint one
  // at every other site. The faint ones first, so a dark one beside one stays whole, and each kind as one shape, so
  // faint ones are no darker where they overlap than one alone.
  const marks = insertionMarks(data, region, sc, height);
  for (const faint of [true, false]) {
    ctx.beginPath();
    for (const mark of marks) if (mark.faint === faint) ctx.roundRect(mark.x0, mark.y0, mark.x1 - mark.x0, mark.y1 - mark.y0, 1.5);
    ctx.fillStyle = faint ? css(rgb(palette.insertion), 0.35) : mixHex(palette.insertion, '#000000', 0.35);
    ctx.fill();
  }
  return peak;
}
export interface InsertionMark { site: number; x0: number; x1: number; y0: number; y1: number; faint: boolean }
/**
 * The insertion marks in the strip along the foot of the depth track, for drawing and clicking: dark over each site
 * where enough reads insert and over any column open, as wide as the column, and faint over every other site, so a lone
 * read's insertion opens from here too. Only while the strip is there.
 */
export function insertionMarks(data: RenderWindow, region: Locus, sc: Scale, trackHeight = COVERAGE_HEIGHT): InsertionMark[] {
  if (!markStrip(trackHeight, region.end - region.start) || data.locus.contig !== region.contig) return [];
  const recurring = new Set<number>(), sites = new Set<number>(), open = new Set(sc.columns.map(column => column.position));
  const inView = (site: number) => region.start < site && site < region.end;
  const dark = data.insertions ?? [], other = data.otherInsertions ?? [];
  for (let at = 0; at + 1 < dark.length; at += 2) if (inView(dark[at])) { recurring.add(dark[at]); sites.add(dark[at]); }
  for (let at = 0; at + 1 < other.length; at += 2) if (inView(other[at])) sites.add(other[at]);
  for (const site of open) sites.add(site);
  const y0 = trackHeight - MARK_CLEARANCE - MARK_HEIGHT, y1 = y0 + MARK_HEIGHT;
  return [...sites].sort((a, b) => a - b).map(site => {
    if (!open.has(site)) { const x = sc.x(site); return { site, x0: x - 4.5, x1: x + 4.5, y0, y1, faint: !recurring.has(site) }; }
    const left = sc.right(site - 1); return { site, x0: left, x1: left + Math.max(4, sc.x(site) - left), y0, y1, faint: false };
  });
}
/**
 * The site a click at a point is for, as the desktop's CoverageView.insertionMark(at:among:): the dark mark it is on,
 * drawn as that is over the faint ones, or else the mark nearest it within a few points. By nearest alone, the ends of
 * an open column's long mark went to the faint mark of a site beside it.
 */
export function insertionMarkAt(x: number, y: number, marks: InsertionMark[]): number | null {
  const near = marks.filter(mark => x >= mark.x0 - 3 && x <= mark.x1 + 3 && y >= mark.y0 - 4 && y <= mark.y1 + 4);
  const on = near.filter(mark => !mark.faint && x >= mark.x0 && x <= mark.x1);
  const middle = (mark: InsertionMark) => Math.abs((mark.x0 + mark.x1) / 2 - x);
  return (on.length ? on : near).sort((a, b) => middle(a) - middle(b))[0]?.site ?? null;
}
/** Of the alleles listed from `first` on, before `to`, the column whose calls differ most from the reference. */
function alleleIn(list: number[], first: number, data: RenderWindow, to: number) {
  let best: { counts: number[]; own: number; share: number } | null = null;
  for (let at = first; at + 4 < list.length && list[at] < to; at += 5) {
    const position = list[at], counts = [list[at + 1], list[at + 2], list[at + 3], list[at + 4]];
    const own = 'ACGT'.indexOf((data.reference[position - data.locus.start] ?? 'N').toUpperCase()), total = counts[0] + counts[1] + counts[2] + counts[3];
    if (own < 0 || !total) continue;
    const share = (total - counts[own]) / total;
    if (!best || share > best.share) best = { counts, own, share };
  }
  return best;
}
const mixHex = (a: string, b: string, fraction: number) => css(mix(rgb(a), rgb(b), fraction));

/**
 * The reference row: a band saying to zoom in below two points a base, coloured cells from two, letters from six,
 * soft-masked bases fainter.
 */
const complements: Record<string, string> = { A: 'T', C: 'G', G: 'C', T: 'A', a: 't', c: 'g', g: 'c', t: 'a' };
/**
 * The baseline that sets a letter's middle on `centre`, from the glyphs' own height, as desktop REX centres its letters:
 * a capital on its cap height, a soft-masked base on its x-height. Canvas's middle line sits a capital low.
 */
const letterMiddles = new Map<string, number>();
function letterBaseline(ctx: CanvasRenderingContext2D, lower = false) {
  const key = `${ctx.font}|${lower}`;
  let half = letterMiddles.get(key);
  if (half === undefined) { const box = ctx.measureText(lower ? 'x' : 'H'); half = (box.actualBoundingBoxAscent - box.actualBoundingBoxDescent) / 2; letterMiddles.set(key, half); }
  const ratio = window.devicePixelRatio || 1;
  return (centre: number) => Math.round((centre + half!) * ratio) / ratio;
}

export function drawReference(canvas: HTMLCanvasElement, region: Locus, reference: { start: number; bases: string } | null, width: number, palette: Theme, note: string, minus = false,
  columns: InsertionColumn[] = [], missing = false) {
  if (reference && minus) reference = { start: reference.start, bases: [...reference.bases].map(base => complements[base] ?? base).join('') };
  const height = 20, ctx = surface(canvas, width, height), sc = new Scale(region, width, columns), scale = sc.cell;
  ctx.fillStyle = palette.background; ctx.fillRect(0, 0, width, height);
  const bases = reference && scale >= 2 ? reference : null;
  if (!bases || bases.start >= region.end || bases.start + bases.bases.length <= region.start) {
    ctx.fillStyle = palette.grid; ctx.fillRect(0, Math.round((height - 5) / 2), width, 5);
    ctx.font = `10px ${fonts.system}`; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
    // Why there is no reference comes first at any zoom, as desktop REX's reference note says it.
    const text = scale >= 2 || missing ? note : 'Zoom in to read bases', textWidth = ctx.measureText(text).width;
    ctx.fillStyle = palette.background; ctx.fillRect(width / 2 - textWidth / 2 - 6, 3, textWidth + 12, height - 6);
    ctx.fillStyle = palette.dim; write(ctx, text, width / 2, height / 2 + 0.5); ctx.textAlign = 'left'; return;
  }
  // Part way into its first base after a pinch, the view shows part of the base past its end too.
  const ratio = window.devicePixelRatio || 1, first = Math.max(region.start, bases.start), last = Math.min(region.end + (sc.shift > 0 ? 1 : 0), bases.start + bases.bases.length);
  if (scale < 6) {
    for (let p = first; p < last; p++) {
      const base = bases.bases[p - bases.start], upper = base.toUpperCase();
      ctx.globalAlpha = base === upper ? 0.72 : 0.34; ctx.fillStyle = palette.reference[upper] ?? palette.reference.N;
      const left = Math.round(sc.x(p) * ratio) / ratio, right = Math.round(sc.right(p) * ratio) / ratio;
      ctx.fillRect(left, 2, Math.max(1 / ratio, right - left), height - 4);
    }
    ctx.globalAlpha = 1; return;
  }
  const size = Math.floor(Math.min(13, 0.85 * scale / 0.6) * 2) / 2;
  ctx.font = `bold ${size}px ${fonts.mono}`; ctx.textAlign = 'center'; ctx.textBaseline = 'alphabetic';
  const capitals = letterBaseline(ctx)(height / 2), lower = letterBaseline(ctx, true)(height / 2);
  for (let p = first; p < last; p++) {
    const base = bases.bases[p - bases.start], upper = base.toUpperCase();
    ctx.globalAlpha = base === upper ? 1 : 0.55; ctx.fillStyle = palette.reference[upper] ?? palette.reference.N;
    ctx.fillText(base, (sc.x(p) + sc.right(p)) / 2, base === upper ? capitals : lower);
  }
  ctx.globalAlpha = 1; ctx.textAlign = 'left'; ctx.textBaseline = 'middle';
}

/** A plate over the reads, as desktop REX writes "Zoom in to see reads". */
export function drawMessage(ctx: CanvasRenderingContext2D, text: string, width: number, palette: Theme) {
  ctx.font = `500 12px ${fonts.system}`; ctx.textBaseline = 'middle';
  const w = ctx.measureText(text).width + 24, x = Math.round(width / 2 - w / 2);
  ctx.beginPath(); ctx.roundRect(x + 0.5, 14.5, w, 24, 8);
  ctx.globalAlpha = 0.94; ctx.fillStyle = palette.panel; ctx.fill(); ctx.globalAlpha = 1;
  ctx.strokeStyle = palette.grid; ctx.lineWidth = 1; ctx.stroke();
  ctx.fillStyle = palette.text; ctx.fillText(text, x + 12, 27);
}

/**
 * `focused` reads are highlighted, or all others dimmed, as `focusMode` says. `selected` holds name hashes, or with
 * `byRecord` each record's recordKey, as reads are selected one by one. `verdicts` colours by realignment.
 */
export interface ReadOptions {
  region: Locus; width: number; height: number; scrollTop: number; settings: Settings; selected: Set<string>; byRecord?: boolean; columns?: InsertionColumn[];
  focused?: Set<string>; focusMode?: 'normal' | 'highlight' | 'isolate'; verdicts?: Record<string, string>; onlyInteresting?: boolean;
  /** Where the first row starts, lower than TOP_INSET while a ghost has a row of its own above the pile. */
  top?: number;
  /** A candidate placement, 0-based and half open, drawn as a read with a dotted border; reads of its name are outlined dotted too. */
  ghost?: { start: number; end: number; reverse: boolean; hash: string };
}
/**
 * Over this many reads in a window, mismatches are drawn only once a base is a point wide or more, as desktop REX draws them;
 * a BAM's gutter line says so, where it went without a word.
 */
export const FAR_MISMATCH_READS = 200_000;
/** Rows start this far down, as on the desktop. */
export const TOP_INSET = 6;

/**
 * Reads as desktop REX's ReadsPicture draws them: each kind of mark gathered into one path a colour and filled in
 * its fixed order, so a frame is a few dozen fills however many reads it holds.
 */
export function drawReads(canvas: HTMLCanvasElement, data: RenderWindow | undefined, options: ReadOptions) {
  const { region, width, height, scrollTop, settings, selected, focused, verdicts, byRecord, ghost } = options, focusMode = options.focusMode ?? 'normal', inset = options.top ?? TOP_INSET;
  const focusing = !!focused?.size && focusMode !== 'normal', selectedNames = byRecord ? new Set([...selected].map(key => key.slice(0, key.indexOf(':')))) : selected;
  const palette = theme(settings), ctx = surface(canvas, width, height), highlight = palette.highlight;
  verdictsShown = verdicts;
  const byVerdict = settings.colourBy === 'Realignment verdict';
  ctx.fillStyle = palette.background; ctx.fillRect(0, 0, width, height);
  const span = region.end - region.start;
  if (span > READ_SPAN_LIMIT) {
    drawMessage(ctx, `Zoom in to see reads: this view is ${span.toLocaleString('en-US')} bp, reads show below ${READ_SPAN_LIMIT.toLocaleString('en-US')} bp`, width, palette);
    return;
  }
  if (!data || data.locus.contig !== region.contig) return;
  const c = data.columns, ratio = window.devicePixelRatio || 1, sc = new Scale(region, width, options.columns), scale = sc.cell, pixel = 1 / ratio;
  const opened = new Map(sc.columns.map(column => [column.position, column.width]));
  const rowHeight = settings.rowHeight, bar = Math.max(2, rowHeight - 3);
  // Plain arithmetic without columns: these run for every piece of every read. A pinch can leave the view part way into its first base.
  const start = region.start + sc.shift, cell = sc.cell, expanded = sc.columns.length > 0;
  const x = expanded ? (position: number) => sc.x(position) : (position: number) => (position - start) * cell;
  const right = expanded ? (position: number) => sc.right(position) : (position: number) => (position + 1 - start) * cell;
  const snap = (value: number) => Math.round(value * ratio) / ratio;
  const rect = (path: Path2D, from: number, to: number, y: number, h: number) => { const a = snap(from); path.rect(a, y, Math.max(pixel, snap(to) - a), h); };
  /** A rect, cut to a read's point where it reaches into one. */
  const pointedRect = (path: Path2D, from: number, to: number, y: number, h: number, point: Tip | null) => {
    if (!point) return rect(path, from, to, y, h);
    const a = snap(from); cutRect(path, a, Math.max(a + pixel, snap(to)), y, h, point);
  };
  const showBases = settings.bases !== 'none' && scale >= 1;
  const farMismatches = settings.bases !== 'none' && !showBases && data.count <= FAR_MISMATCH_READS;
  const letterSize = Math.min(15, Math.max(8, bar - 2));
  const showLetter = scale >= 6 && bar >= 9 && scale >= letterSize * 0.65;
  const background = rgb(palette.background), colours = { ...defaultColours, ...settings.colours };
  // A base's cell is tinted this strongly toward its colour; letters stand on it.
  const tint = Math.max(0.15, Math.min(0.8, settings.baseTint ?? 0.45));
  const clipHighlight = settings.clipHighlight ? rgb(settings.clipColour ?? '#ff1493') : null;
  // A clip's bases show at every zoom, however many reads there are, because a clip is usually the reason for looking: with
  // the other mismatches, they went once a base was narrower than a point among more than 200,000 reads.
  const drawsClipBases = settings.bases !== 'none' && !!data.referenceLength && settings.clipBases !== 'band';
  const shading = !!settings.shadeBy && settings.shadeBy !== 'None', lowStandsOut = settings.shadeBy === 'Mapping quality, low stands out';
  const pattern = textureFill(ctx, settings, themeMode(settings) !== 'light'), textured = pattern ? new Path2D() : null;

  const connector = new Path2D(), skip = new Path2D(), deletion = new Path2D(), insertion = new Path2D(), clipMarks = new Path2D(), gaps = new Path2D();
  const unmapped = new Path2D(), selection = new Path2D(), ghostTwin = new Path2D();
  const fills = new Map<string, Path2D>(), cells = new Map<string, Path2D>();
  const letters: [number, number, string, string][] = [];
  const path = (table: Map<string, Path2D>, colour: string) => { let shape = table.get(colour); if (!shape) table.set(colour, shape = new Path2D()); return shape; };
  const kinds = new Map<number, { fill: string; alpha: number }>();
  const shades = new Map<number, { call: string; tinted: string; letter: string; onCell: string }>();
  const firstRow = Math.floor((scrollTop - inset) / rowHeight) - 1, lastRow = Math.ceil((scrollTop + height) / rowHeight) + 1;
  // An Ultima read's insertions and deletions are marked by how sure the read is of them once a base is wide enough to place
  // a mark along, as the desktop's: a tick along a deletion, left at Q0 to right at Q40, and a bar up an insertion, bottom to
  // top, each blue at Q0 to red at Q40. The engine sends their qualities only for a page with such a read.
  const indelQualities = cell >= 3 && c.segmentQuality?.length ? c.segmentQuality : null;
  const indelMarks = new Map<number, Path2D>(), indelEdges = new Path2D();
  const pixelRect = (shape: Path2D, from: number, to: number, y: number, h: number) => { const a = snap(from); shape.rect(a, snap(y), Math.max(snap(to), a + pixel) - a, snap(h)); };
  const indelMark = (quality: number) => { const key = Math.min(INDEL_QUALITY_TOP, quality); let shape = indelMarks.get(key); if (!shape) indelMarks.set(key, shape = new Path2D()); return shape; };
  const markDeletion = (from: number, to: number, y: number, quality: number) => {
    const span = to - from, tick = Math.min(3, Math.max(1, span - 2)), at = from + 1 + Math.max(0, span - 2 - tick) * indelQualityFraction(quality);
    pixelRect(indelMark(quality), at, at + tick, y - 1, bar + 2);
  };
  const markInsertion = (at: number, y: number, quality: number) => {
    const wide = Math.min(8, Math.max(4, cell * 0.8)), tall = Math.max(2, Math.min(3.5, bar * 0.35));
    const top = y - 1 + (bar + 2 - tall) * (1 - indelQualityFraction(quality));
    // Edged in the background's colour, to stand apart from the I under it.
    pixelRect(indelEdges, at - wide / 2 - 1, at + wide / 2 + 1, top - 1, tall + 2);
    pixelRect(indelMark(quality), at - wide / 2, at + wide / 2, top, tall);
  };

  for (let i = 0; i < c.start.length; i++) {
    const row = c.row[i];
    if (row < firstRow || row > lastRow) continue;
    const y = Math.round(row * rowHeight + inset - scrollTop), flag = c.flag[i];
    if (settings.pairs && c.mateAhead[i] >= 0 && flag & 1 && !(flag & (4 | 256 | 2048))) {
      const from = x(c.end[i]), to = x(c.mateAhead[i]);
      if (to > from && to >= -20 && from <= width + 20) connector.rect(from, y + bar / 2 - 0.5, to - from, 1);
    }
    const reachLeft = x(settings.clips ? c.drawnFrom[i] : c.start[i]), reachRight = x(settings.clips ? c.drawnTo[i] : c.end[i]);
    if (reachRight < -20 || reachLeft > width + 20) continue;
    if (options.onlyInteresting) { const verdict = verdicts?.[c.hash[i]]; if (!verdict || verdict === 'Nearby') continue; }
    // Keyed by record only for a name something is picked of: a key a read, every frame, costs more than the read's drawing.
    const isSelected = selectedNames.has(c.hash[i]) && (!byRecord || selected.has(recordKey(recordAt(data, i))));
    if (flag & 4) {
      rect(unmapped, x(c.start[i]), x(c.end[i]), y, bar);
      if (isSelected) rect(selection, x(c.start[i]), x(c.end[i]), y, bar);
      continue;
    }
    // Worked out once for every read of a kind, not once a read.
    const level = shading ? mappingQualityLevel(c.mapq[i], settings.mapqShade, lowStandsOut) : 255;
    // Isolate dims every read but the focused ones; highlight warms the focused ones.
    const isFocused = focusing && focused!.has(c.hash[i]), dimmed = focusing && focusMode === 'isolate' && !isFocused, warmed = focusMode === 'highlight' && isFocused;
    // A colour rule's colour is the read's own, keyed by itself, as a colour expression can give every read another.
    const ruled = c.colours[4 * i + 3] ? c.colours[4 * i] << 16 | c.colours[4 * i + 1] << 8 | c.colours[4 * i + 2] : -1;
    const key = ((ruled >= 0 ? (1 << 24) + ruled : colourKind(c, i, settings)) * 256 + level) * 4 + (dimmed ? 2 : 0) + (warmed ? 1 : 0);
    let kind = kinds.get(key);
    if (!kind) {
      let base = readColour(c, i, settings, palette);
      // A read the last realignment did not reach is drawn faint, as on the desktop. A duplicate shown is drawn as any
      // read: drawn faint, it read as a lower MAPQ, which is what a read's shade says.
      const unjudged = byVerdict && !verdicts?.[c.hash[i]] ? 0.5 : 1, faded = dimmed ? 0.15 : 1;
      // Whatever coloured it, a colour rule too, a read's MAPQ shades it, as IGV shades an alignment once it is coloured:
      // mixed with the background rather than see-through.
      const shaded = level < 255;
      if (shaded) base = mappingQualityShaded(base, level, background, unjudged);
      if (warmed) base = mix(base, rgb(highlight), 0.45);
      // Its bases and clips fade with it.
      kind = { fill: css(base, (shaded ? 1 : unjudged) * faded), alpha: mappingQualityAlpha(level) * unjudged * faded };
      kinds.set(key, kind);
    }
    const bodyLeft = x(c.start[i]), bodyRight = right(c.end[i] - 1), pointsRight = !(flag & 16);
    // The end the read points to is cut to a point within its last aligned stretch, so the read keeps its length and its
    // colour, and a clip shown on that end carries the read on with none: a point jutting past the end covered the clip's
    // first bases and read as a thing apart from the read.
    const clippedAhead = settings.clips && (pointsRight ? c.drawnTo[i] > c.end[i] : c.drawnFrom[i] < c.start[i]);
    let pointed = -1;
    if (!clippedAhead) {
      const first = c.segmentOffsets[i], last = c.segmentOffsets[i + 1] - 1;
      for (let s = pointsRight ? last : first; pointsRight ? s >= first : s <= last; s += pointsRight ? -1 : 1) if (isAligned(c.segmentOperation[s])) { pointed = s; break; }
    }
    const point = pointed >= 0 ? readTip(snap(x(c.segmentStart[pointed])), snap(right(c.segmentEnd[pointed] - 1)), bar, pointsRight) : null;
    for (let s = c.segmentOffsets[i]; s < c.segmentOffsets[i + 1]; s++) {
      const operation = c.segmentOperation[s], x0 = x(c.segmentStart[s]), x1 = c.segmentEnd[s] > c.segmentStart[s] ? right(c.segmentEnd[s] - 1) : x0;
      if (x1 < -20 || x0 > width + 20) continue;
      const span = expanded && operation === operations.I ? opened.get(c.segmentStart[s]) : undefined;
      if (span !== undefined) {
        // An opened insertion: each base its letter alone, in its colour, or its colour where no letter fits; the rest blank.
        const left = right(c.segmentStart[s] - 1), cell = scale;
        let offset = 0;
        for (let k = c.markOffsets[i]; k < c.markOffsets[i + 1] && offset < Math.min(c.segmentLength[s], span); k++) {
          if (!(c.markKind[k] & MARK_INSERTED) || c.markPosition[k] !== c.segmentStart[s]) continue;
          const call = String.fromCharCode(c.markBase[k]), colour = css(rgb(colours[call] ?? colours.N), kind.alpha), a = left + offset * cell;
          if (showLetter) letters.push([a + cell / 2, y + bar / 2, call, colour]); else rect(path(cells, colour), a, a + cell, y, bar);
          offset++;
        }
        // Bases off: the inserted bases as the insertion's colour.
        if (!offset) rect(insertion, left, left + Math.min(c.segmentLength[s], span) * cell, y, bar);
        if (c.segmentLength[s] > span) rect(insertion, x0 - 1, x0 + 1, y, bar);
      } else if (operation === operations.I) {
        rect(insertion, x0 - 1, x0 + 1, y, bar);
        if (indelQualities && indelQualities[s] !== 255) markInsertion(x0, y, indelQualities[s]);
      } else if (operation === operations.N) rect(skip, x0, x1, y + bar / 2 - 1, 2);
      else if (operation === operations.D) {
        rect(deletion, x0, x1, y + bar / 2 - 0.5, 1);
        if (indelQualities && indelQualities[s] !== 255) markDeletion(x0, x1, y, indelQualities[s]);
      } else if (operation === operations.S) {
        if (!settings.clips) continue;
        // Highlighted clips: a strong band where their bases are not drawn, a faint one under mismatches alone.
        if (!clipHighlight) rect(settings.clipBases === 'band' ? path(fills, css(rgb(palette.dim), 0.45 * kind.alpha)) : path(fills, kind.fill), x0, x1, y, bar);
        else if (!drawsClipBases) rect(path(fills, css(clipHighlight, dimmed ? 0.14 : 0.42)), x0, x1, y, bar);
        else if (settings.clipBases === 'mismatches') rect(path(fills, css(clipHighlight, dimmed ? 0.07 : 0.2)), x0, x1, y, bar);
        if (isSelected) rect(selection, x0, x1, y, bar);
        // Blank where an insertion's column is open, as the read's aligned bases leave it: a clip inserts nothing there, and
        // its band ran on through the column.
        if (expanded) for (const column of sc.columns) if (c.segmentStart[s] < column.position && column.position < c.segmentEnd[s]) rect(gaps, right(column.position - 1), x(column.position), y, bar);
      } else if (isAligned(operation)) {
        const within = s === pointed ? point : null;
        pointedRect(path(fills, kind.fill), x0, x1, y, bar, within); if (textured) pointedRect(textured, x0, x1, y, bar, within);
        // Blank where a read inserts nothing at an opened column, as in IGV.
        if (expanded) for (const column of sc.columns) if (c.segmentStart[s] < column.position && column.position < c.segmentEnd[s]) rect(gaps, right(column.position - 1), x(column.position), y, bar);
      }
    }
    if (bodyRight > bodyLeft) {
      if (isSelected) outline(selection, bodyLeft, bodyRight, y, bar, point);
      if (ghost?.hash && c.hash[i] === ghost.hash) outline(ghostTwin, bodyLeft, bodyRight, y, bar, point);
    }
    // Hard clips, and soft clips while clips are hidden: two bars against the end.
    const leftClip = c.hardClips[i] & 1 || !settings.clips && c.drawnFrom[i] < c.start[i], rightClip = c.hardClips[i] & 2 || !settings.clips && c.drawnTo[i] > c.end[i];
    if (leftClip) { clipMarks.rect(bodyLeft - 2, y, 2, bar); clipMarks.rect(bodyLeft - 5, y + 2, 1, Math.max(2, bar - 4)); }
    if (rightClip) { clipMarks.rect(bodyRight, y, 2, bar); clipMarks.rect(bodyRight + 4, y + 2, 1, Math.max(2, bar - 4)); }
    if (!showBases && !farMismatches && !drawsClipBases) continue;
    for (let k = c.markOffsets[i]; k < c.markOffsets[i + 1]; k++) {
      const markKind = c.markKind[k], inClip = !!(markKind & MARK_IN_CLIP);
      if (markKind & MARK_INSERTED) continue;
      if (inClip ? !settings.clips || !drawsClipBases : !showBases && !farMismatches) continue;
      // Zoomed out, a mismatch alone shows, and in a clip every base where Clips says Every base.
      if (!showBases && !(markKind & MARK_MISMATCH) && !(inClip && settings.clipBases === 'all')) continue;
      const left = x(c.markPosition[k]), end = right(c.markPosition[k]);
      if (end < 0 || left > width) continue;
      // Shade by base quality: a tenth at Q5 and below, whole from Q20, as IGV's ramp.
      const quality = c.markQuality?.[k] ?? 255, step = !settings.shadeQuality || quality === 255 || quality >= 20 ? 15 : quality < 5 ? 0 : quality - 5;
      const alpha = kind.alpha * (step >= 15 ? 1 : 0.1 + 0.9 * step / 15);
      // Each base's colours worked out once a frame for each shade, not once a mark.
      const shade = c.markBase[k] * 4096 + Math.round(alpha * 4095);
      let paint = shades.get(shade);
      if (!paint) {
        const call = String.fromCharCode(c.markBase[k]), baseColour = rgb(colours[call] ?? colours.N);
        paint = { call, tinted: css(mix(baseColour, background, 1 - tint), alpha), letter: css(baseColour, alpha), onCell: css(rgb(settings.dark ? '#ffffff' : '#000000'), alpha) };
        shades.set(shade, paint);
      }
      // A base's cell is cut to the read's point where it reaches into one, so a base at the end keeps the read pointed.
      if (!showLetter || settings.mismatchStyle === 'colour') pointedRect(path(cells, paint.tinted), left, end, y, bar, point);
      else if (settings.mismatchStyle === 'letter') letters.push([(left + end) / 2, y + bar / 2, paint.call, paint.letter]);
      else { pointedRect(path(cells, paint.tinted), left, end, y, bar, point); letters.push([(left + end) / 2, y + bar / 2, paint.call, paint.onCell]); }
    }
  }

  ctx.fillStyle = palette.connector; ctx.fill(connector);
  ctx.fillStyle = palette.skip; ctx.fill(skip);
  ctx.fillStyle = palette.deletion; ctx.fill(deletion);
  for (const [colour, shape] of fills) { ctx.fillStyle = colour; ctx.fill(shape); }
  if (pattern && textured) { ctx.fillStyle = pattern; ctx.fill(textured); }
  ctx.lineWidth = 1;
  ctx.globalAlpha = 0.3; ctx.fillStyle = palette.defaultRead; ctx.fill(unmapped); ctx.globalAlpha = 0.6;
  ctx.setLineDash([3, 2]); ctx.strokeStyle = palette.dim; ctx.stroke(unmapped); ctx.setLineDash([]); ctx.globalAlpha = 1;
  ctx.fillStyle = palette.background; ctx.fill(gaps);
  for (const [colour, shape] of cells) { ctx.fillStyle = colour; ctx.fill(shape); }
  ctx.fillStyle = palette.insertion; ctx.fill(insertion);
  if (indelMarks.size) {
    ctx.fillStyle = palette.background; ctx.fill(indelEdges);
    const low = rgb(palette.indelQualityLow), high = rgb(palette.indelQualityHigh);
    for (const [quality, shape] of [...indelMarks].sort((a, b) => a[0] - b[0])) { ctx.fillStyle = css(mix(low, high, indelQualityFraction(quality))); ctx.fill(shape); }
  }
  ctx.fillStyle = palette.dim; ctx.fill(clipMarks);
  ctx.setLineDash([3, 2]); ctx.lineWidth = 1.5; ctx.strokeStyle = palette.selection; ctx.stroke(ghostTwin); ctx.setLineDash([]); ctx.lineWidth = 1;
  ctx.globalAlpha = 0.22; ctx.fillStyle = palette.selection; ctx.fill(selection); ctx.globalAlpha = 1;
  ctx.strokeStyle = palette.selection; ctx.stroke(selection);
  if (letters.length) {
    ctx.font = `bold ${letterSize}px ${fonts.mono}`; ctx.textAlign = 'center'; ctx.textBaseline = 'alphabetic';
    const capital = letterBaseline(ctx), lower = letterBaseline(ctx, true);
    for (const [lx, ly, call, colour] of letters) { ctx.fillStyle = colour; ctx.fillText(call, lx, call === call.toUpperCase() ? capital(ly) : lower(ly)); }
    ctx.textAlign = 'left'; ctx.textBaseline = 'middle';
  }
  // Groups named in the row above their first, in their colour.
  if (data.groups.length && rowHeight >= 8) {
    ctx.font = `600 ${Math.min(9, rowHeight - 2)}px ${fonts.system}`; ctx.textBaseline = 'top';
    data.groups.forEach((name, index) => {
      const first = data.groupRows?.[index] ?? -1; if (first < 0) return;
      const y = Math.round((first - 1) * rowHeight + inset - scrollTop);
      if (y < -rowHeight || y > height) return;
      ctx.fillStyle = palette.groups[index % palette.groups.length]; ctx.fillText(name, 8, y + 1);
    });
  }
  // Stretches downsampling thinned, marked along the top as IGV marks them.
  const thinned = data.thinned ?? [];
  if (thinned.length) {
    ctx.globalAlpha = 0.55; ctx.fillStyle = palette.text;
    for (let at = 0; at + 2 < thinned.length; at += 3) { const a = x(thinned[at]), b = x(thinned[at + 1]); if (b >= 0 && a <= width) ctx.fillRect(a, 1 - scrollTop, Math.max(1, b - a), 3); }
    ctx.globalAlpha = 1;
  }
  // The ghost: the shape, size and colour a read would have there, and a dotted border, as this placement is not in the file.
  if (ghost && ghost.end > data.locus.start && ghost.start < data.locus.end) {
    const shape = new Path2D(), top = 4 - scrollTop, tall = Math.max(4, rowHeight - 3);
    outline(shape, x(ghost.start), x(ghost.end), top, tall, readTip(x(ghost.start), x(ghost.end), tall, !ghost.reverse));
    ctx.fillStyle = ghost.reverse ? colours.reverse : colours.forward; ctx.fill(shape);
    ctx.setLineDash([3, 2]); ctx.lineWidth = 1.5; ctx.strokeStyle = palette.selection; ctx.stroke(shape); ctx.setLineDash([]); ctx.lineWidth = 1;
  }
}
/** What a read's colour turns on under the scheme in use, as one number. */
function colourKind(c: RenderWindow['columns'], i: number, settings: Settings): number {
  switch (settings.colourBy) {
    case 'Realignment verdict': return verdictNames.indexOf(verdictsShown?.[c.hash[i]] ?? '') + 1;
    case 'None': return 0;
    case 'Group': return c.group[i];
    case 'Fragment strand': return reverseFragment(c, i) ? 1 : 0;
    case 'Insert size': return insertKind(c, i, settings);
    case 'Pair orientation': return orientationKind(c, i);
    default: return c.flag[i] & 16 ? 1 : 0;
  }
}
/** A read's pointed end, as the desktop's: where the point starts, at the read's full height, and its apex, at the end of its alignment. */
export interface Tip { base: number; apex: number }
/**
 * The point at the end of an aligned stretch from `left` to `right`: as long as half the bar is high and never more than
 * half the stretch, so it reads as a direction rather than a ragged edge; null with no room.
 */
export function readTip(left: number, right: number, height: number, pointsRight: boolean): Tip | null {
  const length = Math.min(height * 0.55, (right - left) * 0.5);
  if (length < 2) return null;
  return pointsRight ? { base: right - length, apex: right } : { base: left + length, apex: left };
}
/**
 * A rect less whatever of it lies outside a read's point, where it reaches into one: the read's last aligned stretch is cut
 * to its point this way, and so is each base's cell there. Pieces are not closed: a fill closes each itself, and closePath
 * on a path of many pieces is slow in Chrome.
 */
export function cutRect(shape: Path2D, from: number, to: number, y: number, height: number, tip: Tip) {
  const low = Math.min(tip.base, tip.apex), high = Math.max(tip.base, tip.apex);
  if (to <= low || from >= high) { shape.rect(from, y, to - from, height); return; }
  // Short of the point, the whole rect.
  if (tip.apex > tip.base && from < tip.base) shape.rect(from, y, tip.base - from, height);
  else if (tip.apex < tip.base && to > tip.base) shape.rect(tip.base, y, to - tip.base, height);
  // Within it, as tall as the point is at each side.
  const a = Math.max(from, low), b = Math.min(to, high);
  if (b <= a) return;
  const half = (at: number) => height / 2 * Math.abs(tip.apex - at) / Math.abs(tip.apex - tip.base), middle = y + height / 2;
  shape.moveTo(a, middle - half(a)); shape.lineTo(b, middle - half(b)); shape.lineTo(b, middle + half(b)); shape.lineTo(a, middle + half(a));
}
/** The read's silhouette as one closed path, its point within it, for outlines. */
function outline(shape: Path2D, left: number, right: number, y: number, height: number, tip: Tip | null) {
  if (!tip) { shape.rect(left, y, right - left, height); return; }
  const bottom = y + height, middle = y + height / 2, back = tip.apex > tip.base ? left : right;
  // Closed by returning to the start rather than closePath, which is slow in Chrome on a path of many pieces.
  shape.moveTo(back, y); shape.lineTo(tip.base, y); shape.lineTo(tip.apex, middle); shape.lineTo(tip.base, bottom); shape.lineTo(back, bottom); shape.lineTo(back, y);
}

export function drawFeatures(canvas: HTMLCanvasElement, items: Feature[], locus: Locus, width: number, height: number, palette: Theme) {
  const ctx = surface(canvas, width, height), scale = width / (locus.end - locus.start);
  ctx.fillStyle = palette.background; ctx.fillRect(0, 0, width, height);
  ctx.font = `10px ${fonts.system}`; ctx.textBaseline = 'top';
  let row = 0;
  for (const item of items) {
    const x0 = Math.max(0, (item.start - locus.start) * scale), x1 = Math.min(width, (item.end - locus.start) * scale), y = 4 + (row++ % Math.max(1, Math.floor((height - 4) / 26))) * 26;
    ctx.fillStyle = palette.supplementary; ctx.fillRect(x0, y + 14, Math.max(2, x1 - x0), 8);
    ctx.fillStyle = palette.text; ctx.fillText(item.label.slice(0, 60), Math.max(2, x0), y + 1);
  }
}

/**
 * PowerPoint's pattern fills, eight rows of eight pixels with each row's left pixel in its top bit, as ReadTextures.swift
 * has them, drawn as ink over each read's colour: black over a light theme, white over a dark one.
 */
export const patterns: [string, number[]][] = [
  ['5%', [0x80, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00]], ['10%', [0x80, 0x00, 0x08, 0x00, 0x80, 0x00, 0x08, 0x00]], ['20%', [0x88, 0x00, 0x22, 0x00, 0x88, 0x00, 0x22, 0x00]],
  ['25%', [0x88, 0x22, 0x88, 0x22, 0x88, 0x22, 0x88, 0x22]], ['30%', [0xAA, 0x44, 0xAA, 0x11, 0xAA, 0x44, 0xAA, 0x11]], ['40%', [0xAA, 0x55, 0xAA, 0x44, 0xAA, 0x55, 0xAA, 0x11]],
  ['50%', [0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55]], ['60%', [0x55, 0xAA, 0x55, 0xBB, 0x55, 0xAA, 0x55, 0xEE]], ['70%', [0x55, 0xBB, 0x55, 0xEE, 0x55, 0xBB, 0x55, 0xEE]],
  ['75%', [0x77, 0xDD, 0x77, 0xDD, 0x77, 0xDD, 0x77, 0xDD]], ['80%', [0x77, 0xFF, 0xDD, 0xFF, 0x77, 0xFF, 0xDD, 0xFF]], ['90%', [0x7F, 0xFF, 0xF7, 0xFF, 0x7F, 0xFF, 0xF7, 0xFF]],
  ['Dark horizontal', [0xFF, 0xFF, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00]], ['Dark vertical', [0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0xCC]],
  ['Dark downward diagonal', [0xCC, 0x66, 0x33, 0x99, 0xCC, 0x66, 0x33, 0x99]], ['Dark upward diagonal', [0x33, 0x66, 0xCC, 0x99, 0x33, 0x66, 0xCC, 0x99]],
  ['Small checker board', [0xCC, 0xCC, 0x33, 0x33, 0xCC, 0xCC, 0x33, 0x33]], ['Trellis', [0xFF, 0x66, 0xFF, 0x99, 0xFF, 0x66, 0xFF, 0x99]],
  ['Light horizontal', [0xFF, 0x00, 0x00, 0x00, 0xFF, 0x00, 0x00, 0x00]], ['Light vertical', [0x88, 0x88, 0x88, 0x88, 0x88, 0x88, 0x88, 0x88]],
  ['Light downward diagonal', [0x88, 0x44, 0x22, 0x11, 0x88, 0x44, 0x22, 0x11]], ['Light upward diagonal', [0x11, 0x22, 0x44, 0x88, 0x11, 0x22, 0x44, 0x88]],
  ['Small grid', [0xFF, 0x88, 0x88, 0x88, 0xFF, 0x88, 0x88, 0x88]], ['Dotted diamond', [0x80, 0x00, 0x22, 0x00, 0x08, 0x00, 0x22, 0x00]],
  ['Wide downward diagonal', [0xC1, 0xE0, 0x70, 0x38, 0x1C, 0x0E, 0x07, 0x83]], ['Wide upward diagonal', [0x83, 0x07, 0x0E, 0x1C, 0x38, 0x70, 0xE0, 0xC1]],
  ['Dashed upward diagonal', [0x00, 0x00, 0x11, 0x22, 0x44, 0x88, 0x00, 0x00]], ['Dashed downward diagonal', [0x00, 0x00, 0x88, 0x44, 0x22, 0x11, 0x00, 0x00]],
  ['Narrow vertical', [0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA]], ['Narrow horizontal', [0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00]],
  ['Dashed vertical', [0x80, 0x80, 0x80, 0x80, 0x08, 0x08, 0x08, 0x08]], ['Dashed horizontal', [0xF0, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00, 0x00]],
  ['Large confetti', [0xC0, 0xC6, 0x06, 0x00, 0x30, 0x33, 0x03, 0x00]], ['Large grid', [0xFF, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80]],
  ['Horizontal brick', [0xFF, 0x80, 0x80, 0x80, 0xFF, 0x08, 0x08, 0x08]], ['Large checker board', [0xF0, 0xF0, 0xF0, 0xF0, 0x0F, 0x0F, 0x0F, 0x0F]],
  ['Small confetti', [0x80, 0x08, 0x40, 0x02, 0x10, 0x01, 0x20, 0x04]], ['Zig zag', [0x81, 0x42, 0x24, 0x18, 0x81, 0x42, 0x24, 0x18]],
  ['Solid diamond', [0x10, 0x38, 0x7C, 0xFE, 0x7C, 0x38, 0x10, 0x00]], ['Diagonal brick', [0x01, 0x02, 0x04, 0x08, 0x18, 0x24, 0x42, 0x81]],
  ['Outlined diamond', [0x82, 0x44, 0x28, 0x10, 0x28, 0x44, 0x82, 0x01]], ['Plaid', [0xAA, 0x55, 0xAA, 0x55, 0xF0, 0xF0, 0xF0, 0xF0]],
  ['Sphere', [0x77, 0x89, 0x8F, 0x8F, 0x77, 0x98, 0xF8, 0xF8]], ['Weave', [0x88, 0x54, 0x22, 0x45, 0x88, 0x14, 0x22, 0x51]],
  ['Dotted grid', [0xAA, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00]], ['Divot', [0x00, 0x10, 0x08, 0x10, 0x00, 0x01, 0x80, 0x01]],
  ['Shingle', [0x03, 0x84, 0x48, 0x30, 0x0C, 0x02, 0x01, 0x01]], ['Wave', [0x00, 0x60, 0x90, 0x09, 0x06, 0x00, 0x00, 0x00]],
];
/** An image added as a texture: its grey as ink, a byte a pixel, darkest the most, kept small. */
export interface InkTexture { id: string; name: string; width: number; height: number; ink: string }
const tiles = new Map<string, HTMLCanvasElement>();
/** A texture's tile: a pattern's pixel a point, at a fifth's ink; an image's pixel half a point, at up to three tenths. */
export function textureTile(name: string, dark: boolean, images: InkTexture[] = []): HTMLCanvasElement | null {
  const key = `${name}:${dark}`;
  if (tiles.has(key)) return tiles.get(key)!;
  const pattern = patterns.find(([candidate]) => candidate === name), image = name.startsWith('image:') ? images.find(texture => `image:${texture.id}` === name) : undefined;
  if (!pattern && !image) return null;
  const width = pattern ? 8 : image!.width, height = pattern ? 8 : image!.height, tile = document.createElement('canvas');
  tile.width = width; tile.height = height;
  const context = tile.getContext('2d')!, pixels = context.createImageData(width, height), ink = image ? Uint8Array.from(atob(image.ink), character => character.charCodeAt(0)) : null;
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    const alpha = pattern ? (pattern[1][y] & (0x80 >> x) ? 0.2 * 255 : 0) : ink![y * width + x] * 0.3, at = (y * width + x) * 4, shade = dark ? 255 : 0;
    pixels.data[at] = pixels.data[at + 1] = pixels.data[at + 2] = shade; pixels.data[at + 3] = Math.round(alpha);
  }
  context.putImageData(pixels, 0, 0);
  tiles.set(key, tile);
  return tile;
}
export function forgetTexture(name: string) { for (const key of [...tiles.keys()]) if (key.startsWith(name + ':')) tiles.delete(key); }
function textureFill(ctx: CanvasRenderingContext2D, settings: Settings, dark: boolean): CanvasPattern | null {
  if (!settings.texture || settings.texture === 'None') return null;
  const tile = textureTile(settings.texture, dark, settings.customTextures ?? []);
  if (!tile) return null;
  const pattern = ctx.createPattern(tile, 'repeat');
  // An image's pixel is half a point, a Retina screen's pixel.
  if (pattern && settings.texture.startsWith('image:')) pattern.setTransform(new DOMMatrix().scale(0.5));
  return pattern;
}
