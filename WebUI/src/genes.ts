import type { Locus } from './types.js';
import { Scale, type InsertionColumn } from './data.js';
import { surface, fonts, type Theme } from './render.js';
import { shown } from './ui.js';

/** A gene line as the engine sends it: a gene, and the transcript drawn for it, if its exons are in. Positions 1-based. */
export interface GeneInfo { id: string; name: string; contig: string; start: number; end: number; forward: boolean; band: string; driver: boolean; driverType: string; imgt: string | null }
export interface TranscriptInfo { name: string; refSeq: string; mane: string | null; biotype: string; start: number; end: number; forward: boolean;
  exons: [rank: number, start: number, end: number, codingStart: number, codingEnd: number][]; codons?: { number: number; positions: number[]; one: string; three: string }[] }
export interface GeneLine { row: number; gene: GeneInfo; transcript?: TranscriptInfo }
export interface GenesInView { loading: boolean; vdj: boolean; build: number; directory: string; drivers: number; lines: GeneLine[] }
export interface GenePlaceInfo { region?: 'upstream' | 'downstream' | 'exon' | 'intron'; number?: number; exonCount?: number; untranslated?: string; coding?: number; aminoAcid?: number; codon?: string; three?: string; one?: string;
  /** The codon as the reads change it, each change with how many calls carry it of how many, and what a change needs to show. */
  readCodons?: { codon: string; three: string; one: string; carried: number; calls: number }[]; codonReads?: number; codonShare?: number }

/** Desktop REX's gene rows (BottomTracks.swift): 30 points each, the model's axis 20 points down. */
export const GENE_ROW = 30;
export const driverColour = { light: '#b03060', dark: '#f06eaa' };
const exonColour = { light: '#e69696', dark: '#c68080' };
const span = (line: GeneLine) => line.transcript ? [line.transcript.start, line.transcript.end] : [line.gene.start, line.gene.end];

/** Where each line was drawn and named, for a click to find it. */
export interface GeneHit { index: number; row: number; x0: number; x1: number; label?: { x: number; y: number; w: number; h: number } }

/**
 * The lines in view, each on a row as Gene.rows(lines:) packs them: a gene's lines take the first rows free by their
 * starts for every one of them, so overlapping genes stack and the rest share. Packed again for every view, as on the desktop.
 */
export function packGenes(lines: GeneLine[], view: Locus): GeneLine[] {
  const shown = lines.filter(line => { const [start, end] = span(line); return start <= view.end && end > view.start; });
  const ends: number[] = [], packed: GeneLine[] = [];
  for (let first = 0; first < shown.length;) {
    let last = first;
    while (last + 1 < shown.length && shown[last + 1].gene.id === shown[first].gene.id) last++;
    let row = 0;
    const free = (at: number) => { for (let index = first; index <= last; index++) { const slot = at + index - first; if (slot < ends.length && ends[slot] >= span(shown[index])[0]) return false; } return true; };
    while (!free(row)) row++;
    for (let index = first; index <= last; index++) { const slot = row + index - first; ends[slot] = span(shown[index])[1]; packed.push({ ...shown[index], row: slot }); }
    first = last + 1;
  }
  return packed;
}

export function drawGenes(canvas: HTMLCanvasElement, lines: GeneLine[], view: Locus, width: number, height: number, palette: Theme, dark: boolean, message?: string,
  columns: InsertionColumn[] = []): GeneHit[] {
  const ctx = surface(canvas, width, height), sc = new Scale(view, width, columns), scale = sc.cell, ratio = window.devicePixelRatio || 1;
  ctx.fillStyle = palette.background; ctx.fillRect(0, 0, width, height);
  // Ensembl's positions run from 1.
  const x = (position: number) => sc.x(position - 1);
  const snap = (value: number) => Math.round(value * ratio) / ratio;
  if (!lines.length) {
    ctx.font = `10px ${fonts.system}`; ctx.fillStyle = palette.dim; ctx.textAlign = 'center'; ctx.textBaseline = 'top';
    ctx.fillText(message ?? 'No genes overlap this view', width / 2, 8); ctx.textAlign = 'left'; return [];
  }
  // Where the next line along each row starts, for a name to stop short of.
  const nextStart = new Array<number>(lines.length).fill(Infinity), rowNext = new Map<number, number>();
  for (let index = lines.length - 1; index >= 0; index--) {
    nextStart[index] = rowNext.get(lines[index].row) ?? Infinity;
    rowNext.set(lines[index].row, Math.max(x(span(lines[index])[0]), 0));
  }
  const nameEnds = new Map<number, number>(), hits: GeneHit[] = [], showsLetters = scale >= 6;
  for (const [index, line] of lines.entries()) {
    const top = line.row * GENE_ROW + 4, axis = top + 20;
    if (top > height) continue;
    const [first, last] = span(line), geneStart = x(first), geneEnd = x(last + 1);
    const clippedStart = Math.max(geneStart, 0), clippedEnd = Math.min(geneEnd, width);
    hits.push({ index, row: line.row, x0: geneStart, x1: geneEnd });
    if (clippedEnd > clippedStart) {
      ctx.globalAlpha = 0.5; ctx.fillStyle = palette.dim; ctx.fillRect(snap(clippedStart), axis - 0.75, Math.max(1 / ratio, snap(clippedEnd) - snap(clippedStart)), 1.5); ctx.globalAlpha = 1;
      // Direction arrows along the intron line.
      ctx.font = `bold 11px ${fonts.system}`; ctx.textBaseline = 'top'; ctx.globalAlpha = 0.8; ctx.fillStyle = palette.dim;
      for (let at = clippedStart + 16; at < clippedEnd - 8; at += 34) ctx.fillText(line.gene.forward ? '›' : '‹', at, axis - 8);
      ctx.globalAlpha = 1;
    }
    const clinical = line.transcript?.mane === 'MANE Plus Clinical', driver = line.gene.driver && !clinical;
    if (line.transcript) {
      // Exons: coding blocks tall, untranslated ones half height. IMGT gives a gene as one block, drawn as a coding one.
      ctx.fillStyle = line.gene.driver ? driverColour[dark ? 'dark' : 'light'] : exonColour[dark ? 'dark' : 'light'];
      for (const [, start, end, codingStart, codingEnd] of line.transcript.exons) {
        const x0 = x(start), x1 = x(end + 1);
        if (x1 < -2 || x0 > width + 2) continue;
        const coding = !!line.gene.imgt || codingStart > 0 && end >= codingStart && start <= codingEnd, h = coding ? 13 : 7;
        ctx.fillRect(snap(x0), axis - h / 2, Math.max(2, snap(x1) - snap(x0)), h);
      }
      if (showsLetters && line.transcript.codons) {
        ctx.font = `bold 9px ${fonts.mono}`; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
        for (const codon of line.transcript.codons) {
          const cells = codon.positions.map(position => [x(position), x(position + 1)]);
          if (codon.number % 2 === 0) { ctx.globalAlpha = 0.3; ctx.fillStyle = palette.background; for (const [a, b] of cells) ctx.fillRect(snap(a), axis - 6.5, snap(b) - snap(a), 13); ctx.globalAlpha = 1; }
          const [a, b] = cells[1]; ctx.fillStyle = '#ffffff'; ctx.fillText(codon.one, (a + b) / 2, axis + 0.5);
        }
        ctx.textAlign = 'left';
      }
    }
    // The name sits above the model, pinned into view for a gene off to the side, and drops the transcript to stop
    // short of the next gene along the row; where the last name covers the gene's start it goes further along, if it fits.
    const row = line.row, start = Math.max(clippedStart, 4), lastEnd = nameEnds.get(row) ?? -Infinity, left = Math.max(start, lastEnd + 6);
    if (left !== start && left >= clippedEnd) continue;
    const marker = driver ? (line.gene.driverType ? `★ ${line.gene.driverType} ` : '★ ') : '';
    const short = marker + line.gene.name + (clinical ? ' · Plus Clinical' : '');
    const full = marker + line.gene.name + (line.transcript ? ` · ${line.transcript.name}` : '') + (clinical ? ' · MANE Plus Clinical' : '');
    ctx.font = `${driver ? 'bold' : '500'} 10px ${fonts.system}`; ctx.textBaseline = 'top';
    const fullWidth = ctx.measureText(full).width, label = left + fullWidth + 6 <= nextStart[index] ? full : short, size = label === full ? fullWidth : ctx.measureText(label).width;
    if (left > start && left + size > clippedEnd) continue;
    const labelX = Math.min(left, Math.max(4, width - size - 4));
    if (labelX < lastEnd + 6) continue;
    ctx.globalAlpha = 0.85; ctx.fillStyle = palette.background; ctx.fillRect(labelX - 2, top - 1, size + 4, 13); ctx.globalAlpha = 1;
    ctx.fillStyle = clinical ? palette.dim : driver ? driverColour[dark ? 'dark' : 'light'] : palette.text; ctx.fillText(label, labelX, top);
    nameEnds.set(row, labelX + size);
    hits[hits.length - 1].label = { x: labelX - 2, y: top - 1, w: size + 4, h: 13 };
  }
  return hits;
}

/** The line under a point: on its row over its body, or on its name. */
export function geneAt(hits: GeneHit[], px: number, py: number): number | null {
  if (py < 4) return null;
  const row = Math.floor((py - 4) / GENE_ROW);
  return hits.find(hit => hit.row === row && hit.x0 - 3 <= px && px <= hit.x1 + 3)?.index
    ?? hits.find(hit => hit.label && px >= hit.label.x && px <= hit.label.x + hit.label.w && py >= hit.label.y && py <= hit.label.y + hit.label.h)?.index ?? null;
}

const html = (value: unknown) => String(value ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));
const length = (bases: number) => bases >= 1e6 ? `${(bases / 1e6).toFixed(1)} Mb` : bases >= 1e3 ? `${(bases / 1e3).toFixed(1)} kb` : `${bases} bp`;

/** The card a click on a gene opens, as GeneCard.swift lays it out. `position` is 1-based. */
export function geneCard(line: GeneLine, contig: string, position: number, build: number, place: GenePlaceInfo | null): string {
  const gene = line.gene, transcript = gene.imgt ? undefined : line.transcript, chromosome = contig.replace(/^chr/, '');
  const where = `${contig}:${gene.start.toLocaleString('en-US')}-${gene.end.toLocaleString('en-US')}`;
  const parts = transcript ? [transcript.name, transcript.refSeq, transcript.mane ?? '', transcript.biotype.replace(/_/g, ' '), `${transcript.exons.length} exon${transcript.exons.length === 1 ? '' : 's'}`].filter(Boolean) : [];
  let at = '';
  if (place?.region) {
    const region = place.region === 'intron' ? `intron ${place.number} of ${Math.max(0, (place.exonCount ?? 0) - 1)}`
      : place.region === 'exon' ? `exon ${place.number} of ${place.exonCount}${place.coding ? ', coding' : place.untranslated ? `, ${place.untranslated}` : ''}` : place.region;
    at = `<hr><div class="gene-at"><b>At ${shown(position - 1)}: ${html(region)}</b>`
      + (place.coding ? `<div class="mono">c.${place.coding} · p.${place.aminoAcid}${place.codon ? ` · ${html(place.codon)}${place.three ? ` → ${html(place.three)} (${html(place.one)})` : ''}` : ''}</div>` : '')
      // The codons the reads carry, another amino acid in the warning colour, and what a change needs to show, so a codon
      // with none listed is not taken for one every read agrees on.
      + (place.readCodons ?? []).map(change => `<div class="mono"><span${change.one === place.one ? '' : ' class="changed"'}>reads ${html(change.codon)} → ${html(change.three)} (${html(change.one)})</span><span class="muted"> · ${change.carried} of ${change.calls} calls</span></div>`).join('')
      + (place.codon && place.codonReads ? `<div class="mono muted">reads' changes show from ${place.codonReads} reads and ${Math.round((place.codonShare ?? 0.2) * 100)}% of the calls</div>` : '') + '</div>';
  }
  const link = gene.imgt ? `https://www.imgt.org/IMGT_GENE-DB/GENElect?query=2+${encodeURIComponent(gene.name)}&species=Homo+sapiens`
    : `https://${build === 37 ? 'grch37.ensembl.org' : 'www.ensembl.org'}/Homo_sapiens/Gene/Summary?g=${encodeURIComponent(gene.id)}`;
  return `<div class="card-head"><strong>${html(gene.name)}</strong>${gene.driver ? `<span class="driver-chip">${html(gene.driverType || 'Driver')}</span>` : ''}<span class="spacer"></span>${gene.band ? `<span class="muted">${html(chromosome + gene.band)}</span>` : ''}</div>`
    + `<div class="mono">${html(where)} · ${gene.forward ? 'forward' : 'reverse'} strand · ${length(gene.end - gene.start + 1)}</div>`
    + `<div class="mono muted">${html(gene.imgt ? `IMGT, ${gene.imgt}` : gene.id)}</div>`
    + (parts.length ? `<div class="mono muted">${parts.map(html).join(' · ')}</div>` : '') + at
    + `<hr><div class="button-row"><button class="small" data-gene-action="whole">Show the Whole Gene</button><button class="small" data-gene-action="copy">Copy</button><span class="spacer"></span><a href="${html(link)}" target="_blank" rel="noopener noreferrer">${gene.imgt ? 'IMGT' : 'Ensembl'}</a></div>`;
}
