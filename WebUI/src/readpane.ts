import type { InspectedRead, ReadDetail, ReadPoint, RenderWindow, Locus } from './types.js';
import { escape, icon, grouped, card, field, fieldHTML, goTo, shown } from './ui.js';
import { cigarHTML, cigarPlace, samHTML } from './cigar.js';
import { insertOf } from './readcard.js';
import { isAligned, operations, Scale, ultimaPerBase, WEAK_T0, type InsertionColumn } from './data.js';
import { defaultColours, fonts, themes, type ThemeMode } from './render.js';

/**
 * What a click on a read landed on, as desktop REX's readPoint: an insertion when within two points of its mark,
 * else the base, clipped base, deletion or skip under it.
 */
export function readPointAt(data: RenderWindow, index: number, position: number, x: number, view: Locus, width: number, columns: InsertionColumn[] = []): ReadPoint | undefined {
  const c = data.columns, sc = new Scale(view, width, columns);
  for (let s = c.segmentOffsets[index]; s < c.segmentOffsets[index + 1]; s++) {
    // Within an opened column, or within two points of a closed one's mark.
    const site = c.segmentStart[s], open = sc.columns.some(column => column.position === site);
    if (c.segmentOperation[s] === operations.I && (open ? sc.right(site - 1) <= x && x < sc.x(site) : Math.abs(sc.x(site) - x) <= 2)) {
      return { kind: 'insertion', position: c.segmentStart[s], queryOffset: c.segmentQuery[s], length: c.segmentLength[s] };
    }
  }
  for (let s = c.segmentOffsets[index]; s < c.segmentOffsets[index + 1]; s++) {
    if (position < c.segmentStart[s] || position >= c.segmentEnd[s]) continue;
    const operation = c.segmentOperation[s], queryOffset = c.segmentQuery[s] + position - c.segmentStart[s];
    if (operation === operations.S) return { kind: 'clipped', position, queryOffset };
    if (isAligned(operation)) return { kind: 'base', position, queryOffset };
    if (operation === operations.D) return { kind: 'deletion', position };
    if (operation === operations.N) return { kind: 'skip', position };
  }
  return undefined;
}

const strandOf = (flag: number) => flag & 16 ? 'reverse' : 'forward';
const clipped = (read: { leadingSoftClip?: number; trailingSoftClip?: number }) => `${read.leadingSoftClip ?? 0} left, ${read.trailingSoftClip ?? 0} right`;
/** An Ultima read's per-base flow tags at a base: tp, and t0 as a number. */
function ultima(read: InspectedRead, offset: number) {
  const { tp, t0 } = ultimaPerBase(read.tags);
  return [tp[offset] !== undefined ? `tp ${tp[offset]}` : '', t0[offset] !== undefined ? `t0 ${t0[offset]}` : ''].filter(Boolean).join(' · ');
}

/** The card for what was clicked: the base and its quality, or an insertion's bases each with theirs. */
function pointCard(read: InspectedRead): string {
  const point = read.point; if (!point) return '';
  const place = `${read.contig}:${shown(point.position)}`, quality = (offset: number) => read.qualities?.[offset];
  if (point.kind === 'insertion') {
    const bases = (read.sequence ?? '').slice(point.queryOffset!, point.queryOffset! + point.length!);
    return card(`${point.length} bp inserted after ${read.contig}:${shown(point.position - 1)}`, [...bases].map((base, at) =>
      field(`Base ${at + 1}`, `${base}${quality(point.queryOffset! + at) !== undefined ? `, quality ${quality(point.queryOffset! + at)}` : ''}`)).join('') || '<p class="muted">Reading the bases…</p>');
  }
  if (point.kind === 'deletion' || point.kind === 'skip') return card(`${point.kind === 'deletion' ? 'Deleted' : 'Spliced over'}, at ${place}`, '<p class="muted">The read has no base here.</p>');
  const offset = point.queryOffset!, base = read.sequence?.[offset], extra = ultima(read, offset);
  return card(point.kind === 'clipped' ? `Soft clipped, at ${place}` : `At ${place}`,
    base ? field('Base', `${base}${quality(offset) !== undefined ? `, quality ${quality(offset)}` : ''}${extra ? ` · ${extra}` : ''}`) : '<p class="muted">Reading the base…</p>');
}

function mateCard(read: InspectedRead): string {
  if (!(read.flag & 1)) return '';
  // Where it is read from, as the desktop's wait on it says.
  const at = read.mateContig && (read.matePosition ?? -1) >= 0 && !(read.flag & 8) ? ` at ${escape(read.mateContig)}:${shown(read.matePosition!)}` : '';
  if (read.mateLoading) return card('Mate', `<p class="muted">Reading the mate${at}…</p>`);
  const mate = read.mate;
  if (mate === 'unmapped' || mate && mate.flag & 4) {
    const record = mate === 'unmapped' ? null : mate;
    return card('Unmapped mate', record ? `<div class="sequence-text unmapped" data-sensitive>${escape(record.sequenced ?? record.sequence)}</div>`
      + `<div class="button-row"><button class="small" data-copy-mate="sequenced">Copy as Sequenced</button><button class="small" data-copy-mate="stored">As Stored</button><button class="small" data-copy-mate="fasta">FASTA</button>${record.fastq ? '<button class="small" data-copy-mate="fastq">FASTQ</button>' : ''}</div>`
      : '<p class="muted">Its mate did not map, and was not found among the unplaced reads.</p>');
  }
  // A supplementary is a piece of its read, so its mate is named as the read's: SAM gives every record of a pair the other
  // read's primary as its mate.
  const title = read.flag & 2048 && read.pairEnd ? `Mate of ${read.pairEnd}: ${read.pairEnd === 'R1' ? 'R2' : 'R1'}` : 'Mate';
  if (!mate) return read.mateContig ? card(title, field('Position', `${read.mateContig}:${shown(read.matePosition ?? 0)}`, false, goTo(read.mateContig, Math.max(0, (read.matePosition ?? 0) - 300), (read.matePosition ?? 0) + 700))) : '';
  return card(title, field('Position', `${mate.contig}:${shown(mate.position)}`, false, goTo(mate.contig, Math.max(0, mate.position - 300), mate.end + 300))
    + field('End', shown(mate.end - 1)) + field('Span', `${grouped(mate.end - mate.position)} bp`) + field('MAPQ', mate.mapq) + field('Strand', strandOf(mate.flag))
    + fieldHTML('CIGAR', cigarHTML(mate.cigar)) + field('Clipped', clipped(mate)) + (mate.tags?.AS ? field('AS', mate.tags.AS.replace(/^i:/, '')) : '') + (mate.tags?.NM ? field('NM', mate.tags.NM.replace(/^i:/, '')) : ''));
}

function otherAlignments(read: InspectedRead): string {
  const rows = [
    ...(read.supplementary ?? []).map(hit => fieldHTML('Supplementary', `${escape(`${hit.contig}:${shown(hit.position - 1)} ${hit.strand}`)} ${cigarHTML(hit.cigar)} · MAPQ ${hit.mapq}`, false, goTo(hit.contig, Math.max(0, hit.position - 301), hit.position + 700))),
    ...(read.alternatives ?? []).map(hit => fieldHTML('Alternative', `${escape(`${hit.contig}:${shown(hit.position - 1)} ${hit.strand}`)} ${cigarHTML(hit.cigar)} · NM ${escape(hit.nm)}`, false, goTo(hit.contig, Math.max(0, hit.position - 301), hit.position + 700))),
  ];
  return rows.length ? card('Other alignments', rows.join('')) : '';
}

function otherBams(read: InspectedRead): string {
  return (read.others ?? []).map(other => card(`In ${other.label}`, other.problem ? `<p class="muted">${escape(other.problem)}</p>` : !other.entries ? '<p class="muted">Looking…</p>'
    : other.entries.length ? other.entries.map(entry => fieldHTML(entry.kind, `${escape(`${entry.contig}:${shown(entry.start)}`)} ${cigarHTML(entry.cigar)} · MAPQ ${entry.mapq}`, false, goTo(entry.contig, Math.max(0, entry.start - 300), entry.end + 300))).join('')
    : '<p class="muted">Not in this BAM.</p>')).join('');
}

/** A BAM by its name, a link's OLD or NEW with its own file name beside it. */
const sourceTitle = (source: InspectedRead['source']) => { const file = source.path?.split('?')[0].split('/').pop() ?? ''; return file && file !== source.label ? `${source.label} · ${file}` : source.label; };
/** The Read pane, in desktop REX's order. `bam` names its BAM where another of the same name is open. */
export function readPanel(read: InspectedRead, loading: boolean, bam = sourceTitle(read.source)): string {
  const flag = read.flag, kinds = [flag & 2048 && 'SUPPLEMENTARY', flag & 256 && 'SECONDARY', flag & 1024 && 'DUPLICATE', flag & 4 && 'UNMAPPED'].filter(Boolean);
  const supplementary = read.supplementary ?? [], placed = (hit: { contig: string; position: number }) => escape(goTo(hit.contig, Math.max(0, hit.position - 301), hit.position + 700));
  // The mate's own record when the mate is split and this read is not, as the other read of a fusion's junction read is:
  // the mate's SA tag says where the rest of it aligns.
  const mateRecord = read.mate && read.mate !== 'unmapped' ? read.mate : null, splitMate = !supplementary.length && mateRecord?.supplementary?.length ? mateRecord : null;
  const mateSupplementary = splitMate?.supplementary ?? [];
  const sequence = read.sequence ?? '', kindsOf = read.kinds ?? '', insert = insertOf(read);
  const counts = { lc: read.leadingSoftClip ?? 0, rc: read.trailingSoftClip ?? 0, aligned: [...kindsOf].filter(kind => '=XM'.includes(kind)).length };
  return `<div class="card-group${loading ? ' loading-panel' : ''}"><div class="read-name" data-sensitive>${escape(read.name ?? 'Reading the alignment…')}${read.pairEnd ? `<span class="muted"> ${escape(read.pairEnd)}</span>` : ''}</div><div class="read-file">${icon('doc')}<span data-sensitive>${escape(bam)}</span></div>${kinds.length ? `<span class="kind-chip">${kinds.join(' · ')}</span>` : ''}</div>`
    + `<div class="card"><div class="mapping"><div><span>MAPQ</span><code>${escape(read.mapq ?? '…')}</code></div><div><span>STRAND</span><code>${strandOf(flag)}</code></div>${insert ? `<div title="${escape(insert.help)}"><span>INSERT</span><code>${insert.value}</code></div>` : ''}</div><div class="mapping"><div><span>CIGAR</span><code>${read.cigar ? cigarHTML(read.cigar) : '…'}</code></div></div></div>`
    + (flag & 1 ? `<div class="button-row"><span>MATE</span><button class="chip on" data-action="mate" title="${flag & 2048 ? 'Jump to the mate of the read this is a piece of, the pair pinned to the top rows' : 'Jump to the mate, the pair pinned to the top rows'}">Go to Mate</button>`
      + `<button class="chip" data-action="split-mate" title="Show the mate's locus in the right half, the pair pinned to the top rows">Open Mate Beside</button></div>` : '')
    // A fusion puts the two halves of one observation where they cannot share a view: this opens the partner beside the read
    // rather than jumping away from it. A supplementary's SA lists the rest of the read, its primary first.
    + (supplementary.length ? `<div class="button-row"><span>OPEN BESIDE</span><button class="chip" data-beside="${placed(supplementary[0])}" title="${flag & 2048 ? 'Show the primary alignment\'s locus in the right half' : 'Show the supplementary\'s locus in the right half'}">${flag & 2048 ? 'Primary' : 'Supplementary'}</button></div>`
      : splitMate ? `<div class="button-row"><span>OPEN BESIDE</span><button class="chip" data-beside="${placed(mateSupplementary[0])}" title="Show the locus of the mate's supplementary alignment in the right half">Mate's supplementary</button></div>` : '')
    // Named as the row above is: these move the view there, those open it beside.
    + (splitMate ? `<div class="button-row"><span>GO TO</span><button class="chip" data-action="next-supplementary" data-of="mate" title="This read has no SA tag; its mate's lists where the rest of the mate aligns. Jump to the mate's supplementary alignment">Mate's supplementary${mateSupplementary.length > 1 ? ` (${mateSupplementary.length})` : ''}</button></div>`
      : supplementary.length ? `<div class="button-row"><span>GO TO</span><button class="chip" data-action="next-supplementary" title="${flag & 2048 ? 'Jump through the rest of the read, its primary alignment first' : 'Jump to a supplementary alignment'}">${flag & 2048
        ? (supplementary.length > 1 ? `Rest of read (${supplementary.length})` : 'Primary') : `Supplementary${supplementary.length > 1 ? ` (${supplementary.length})` : ''}`}</button></div>` : '')
    // BWA alone, as DNA is aligned, is a button of its own: most reads want only that, and it sat behind BWA + TARS's.
    + `<div class="button-row"><span>REALIGN</span><button class="chip" data-action="bwa-read"${read.sequence ? '' : ' disabled'} title="Align the read with bwa-mem2 -Y against the genome, as the DNA pipeline does">BWA…</button>`
    + `<button class="chip" data-action="tars-read"${read.sequence ? '' : ' disabled'} title="Align the read with bwa-mem2 against the genome with transcripts, then lift it to the genome with TARS, as the RNA pipeline does">BWA + TARS…</button></div>`
    + pointCard(read)
    + card('Alignment', field('Position', `${read.contig}:${shown(read.position)}`) + field('End', shown(read.end - 1)) + field('Span', `${grouped(read.end - read.position)} bp`)
      + (read.cigar ? field('Clipped', clipped(read as ReadDetail)) : '')
      // A tag holding CIGARs, MC, SA or XA, has them in their operations' colours.
      + Object.entries(read.tags ?? {}).filter(([key]) => !['tp', 't0'].includes(key)).map(([key, value]) => { const place = cigarPlace(key); return place === null ? field(key, value, key === 'RG') : fieldHTML(key, cigarHTML(value, place)); }).join(''))
    + card('Flags', field('Value', `${flag} · 0x${flag.toString(16)}`) + `<div class="flag-chips">${(read.words ?? read.flags ?? []).map(name => `<span>${escape(name)}</span>`).join('')}</div>`)
    + mateCard(read) + otherAlignments(read) + otherBams(read)
    + card('Sequence', `<div class="line"><span class="muted">${grouped(sequence.length)} bp</span><span class="muted">LC ${counts.lc} · RC ${counts.rc} · Aligned ${counts.aligned}</span></div>`
      + (read.qualities?.length ? '<canvas class="quality-strip" height="34"></canvas>' : '')
      + `<div class="sequence-text" data-sensitive>${escape(sequence)}</div><div class="button-row"><button class="small" data-action="copy-fasta">Copy FASTA</button><button class="small" data-action="copy-sequenced">Copy as Sequenced</button><button class="small" data-action="copy-sam">Copy SAM</button></div>`)
    + (read.sam ? card('SAM record', `<div class="sequence-text" data-sensitive>${samHTML(read.sam)}</div>`) : '')
    + '<div id="trace-results"></div>';
}

/**
 * Each base's quality as a bar, in the order the sequencer read them, as QualityStrip.swift: red under the low
 * quality Settings gives, orange under Q30, faint where clipped, purple where inserted, with a dot in the base's
 * colour over each that differs, and a dashed line at the low quality. An Ultima read's t0 is a lane of its own under
 * them, base for base, each bar as tall as its t0 to 40: red below Redux's weak line, orange below 30, grey above,
 * fainter where clipped, with a dashed line at the weak line; the lanes are named Q and t0 at their left.
 */
export function drawQualityStrip(canvas: HTMLCanvasElement, read: Pick<InspectedRead, 'qualities' | 'kinds' | 'flag' | 'sequence' | 'tags'>, mode: ThemeMode, low = 20) {
  const qualities = read.qualities ?? [], kinds = read.kinds ?? '', n = qualities.length; if (!n) return;
  const t0 = ultimaPerBase(read.tags).t0, lanes = t0.length > 0;
  const laneHeight = 34, t0Top = laneHeight + 3, t0Height = 20, height = lanes ? t0Top + t0Height : laneHeight;
  const width = canvas.clientWidth || 300, ratio = window.devicePixelRatio || 1;
  canvas.width = Math.round(width * ratio); canvas.height = height * ratio; canvas.style.height = height + 'px';
  const ctx = canvas.getContext('2d')!; ctx.setTransform(ratio, 0, 0, ratio, 0, 0); ctx.clearRect(0, 0, width, height);
  // With two lanes their names take the strip's left.
  const left = lanes ? 16 : 0, palette = themes[mode], top = Math.max(1, ...qualities), headroom = 8, usable = laneHeight - headroom, cell = (width - left) / n;
  const barWidth = Math.max(1, cell - (cell > 3 ? 1 : 0));
  const dashed = (y: number) => {
    ctx.strokeStyle = palette.dim; ctx.globalAlpha = 0.5; ctx.lineWidth = 0.6; ctx.setLineDash([2, 2]);
    ctx.beginPath(); ctx.moveTo(left, y); ctx.lineTo(width, y); ctx.stroke(); ctx.setLineDash([]); ctx.globalAlpha = 1;
  };
  dashed(Math.round(headroom + usable - Math.max(1.5, usable * Math.min(1, low / top))) + 0.5);
  for (let cycle = 0; cycle < n; cycle++) {
    const offset = read.flag & 16 ? n - 1 - cycle : cycle, quality = qualities[offset], kind = kinds[offset];
    const bar = Math.max(1.5, usable * Math.min(1, quality / top)), y = headroom + usable - bar, x = left + cycle * cell;
    ctx.fillStyle = kind === 'I' ? palette.insertion : quality < low ? '#ff3b30' : quality < 30 ? '#ff9500' : palette.dim;
    ctx.globalAlpha = kind === 'I' ? 1 : kind === 'S' ? 0.35 : 0.8;
    ctx.fillRect(x, y, barWidth, bar);
    ctx.globalAlpha = 1;
    if (kind === 'X') { ctx.fillStyle = defaultColours[read.sequence?.[offset] ?? 'N'] ?? defaultColours.N; ctx.beginPath(); ctx.arc(x + cell / 2, y - 4, 2.4, 0, Math.PI * 2); ctx.fill(); }
  }
  if (!lanes) return;
  ctx.fillStyle = palette.dim; ctx.font = `9px ${fonts.mono}`; ctx.textAlign = 'left'; ctx.textBaseline = 'middle';
  ctx.fillText('Q', 0, laneHeight / 2); ctx.fillText('t0', 0, t0Top + t0Height / 2);
  const t0Bar = (value: number) => Math.max(1, t0Height * Math.min(1, value / 40)), floor = t0Top + t0Height;
  dashed(Math.round(floor - t0Bar(WEAK_T0)) + 0.5);
  for (let cycle = 0; cycle < n; cycle++) {
    const offset = read.flag & 16 ? n - 1 - cycle : cycle, value = t0[offset];
    if (value === undefined) continue;
    const bar = t0Bar(value);
    ctx.fillStyle = value < WEAK_T0 ? '#ff3b30' : value < 30 ? '#ff9500' : palette.dim;
    ctx.globalAlpha = kinds[offset] === 'S' ? 0.35 : 0.8;
    ctx.fillRect(left + cycle * cell, floor - bar, barWidth, bar);
  }
  ctx.globalAlpha = 1;
}
