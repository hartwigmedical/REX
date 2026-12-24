import type { Locus } from './types.js';

/**
 * A view another page links to, such as a difference COMPAR found: this page's address with `#view=` and a REX session of
 * one tab, as a .rexsession file holds it, its JSON in base64url. The tab gives BAMs by gs:// address, each with an
 * optional label such as OLD or NEW, where the view stands, a split's other half and lines pinned on bases.
 *
 * A link opens gs:// objects only, which the session's engines read with the person's own token, and carries nothing
 * else a session may: no local paths, tracks, tables, selections, panels or settings. Beside a session's own, the tab may
 * name the COMPAR row it came from, `compar`: its key, category and mismatch type, and each field's OLD and NEW
 * values, with whether COMPAR finds them different.
 */
export interface LinkedBam { path: string; index?: string; label?: string }
export interface ComparField { name: string; old: string; new: string; differs: boolean }
export interface ComparRow { category: string; mismatchType: string; key: string; gene?: string; fields: ComparField[] }
export interface LinkedTab { bams: LinkedBam[]; locus?: Locus; compare?: Locus; markers: { contig: string; position: number }[]; compar?: ComparRow }
export interface ViewLink { version: 1; activeTab: 0; tabs: [LinkedTab] }

/** A link for a handful of BAMs and one row's fields is a few kilobytes. */
const LONGEST = 32 * 1024;
const MOST_BAMS = 8, MOST_MARKERS = 20, LONGEST_LABEL = 40, MOST_FIELDS = 80, LONGEST_NAME = 60, LONGEST_VALUE = 300;

/** A bucket and an object in it, with nothing a query or fragment could carry. */
const isCloudObject = (value: unknown): value is string =>
  typeof value === 'string' && /^gs:\/\/[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]\/[^\s?#]+$/.test(value);

/** Counted from 0 with the end left out, as BED counts and a session writes. */
function placeOf(value: any): Locus | undefined {
  if (typeof value?.contig !== 'string' || !/^\S{1,100}$/.test(value.contig)) return undefined;
  const { start, end } = value;
  return Number.isInteger(start) && Number.isInteger(end) && start >= 0 && end > start ? { contig: value.contig, start, end } : undefined;
}

function labelOf(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined;
  return value.replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, LONGEST_LABEL) || undefined;
}

/** Plain text on one line, cut short: a number or a yes or no reads as its text. */
function textOf(value: unknown, longest: number): string | undefined {
  if (typeof value !== 'string' && typeof value !== 'number' && typeof value !== 'boolean') return undefined;
  return String(value).replace(/[\u0000-\u001f\u007f]/g, ' ').trim().slice(0, longest);
}

/** The COMPAR row a link names, or none when it has no key. A field without its own `differs` differs when its
 *  OLD and NEW read differently. */
function comparOf(value: any): ComparRow | undefined {
  const key = textOf(value?.key, 200);
  if (!key) return undefined;
  const fields = (Array.isArray(value.fields) ? value.fields : []).flatMap((field: any) => {
    const name = textOf(field?.name, LONGEST_NAME), old = textOf(field?.old, LONGEST_VALUE) ?? '', fresh = textOf(field?.new, LONGEST_VALUE) ?? '';
    return name ? [{ name, old, new: fresh, differs: typeof field.differs === 'boolean' ? field.differs : old !== fresh }] : [];
  }).slice(0, MOST_FIELDS);
  const gene = textOf(value.gene, LONGEST_NAME);
  return { category: textOf(value.category, LONGEST_NAME) ?? '', mismatchType: textOf(value.mismatchType, LONGEST_NAME) ?? '', key, ...(gene ? { gene } : {}), fields };
}

/** The view a link's payload holds, or an error that says why it opens nothing. */
export function readViewLink(payload: string): ViewLink {
  if (payload.length > LONGEST) throw new Error('This link is too long to be a REX view');
  let session: any;
  try {
    // base64url, as WebUI/README.md gives it; plain base64, padded or percent-encoded, reads the same.
    const base64 = decodeURIComponent(payload).replace(/-/g, '+').replace(/_/g, '/');
    const binary = atob(base64 + '='.repeat((4 - base64.length % 4) % 4));
    session = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Uint8Array.from(binary, character => character.charCodeAt(0))));
  } catch {
    throw new Error('This link holds no REX view');
  }
  const tab = Array.isArray(session?.tabs) ? session.tabs[0] : undefined;
  const bams: any[] = Array.isArray(tab?.bams) ? tab.bams : [];
  if (!bams.length) throw new Error('This link names no BAM to open');
  if (bams.length > MOST_BAMS) throw new Error(`A link opens at most ${MOST_BAMS} BAMs`);
  if (!bams.every(bam => isCloudObject(bam?.path) && (bam.index === undefined || isCloudObject(bam.index)))) {
    throw new Error('A link opens gs:// files only');
  }
  const markers = (Array.isArray(tab.markers) ? tab.markers : [])
    .filter((marker: any) => typeof marker?.contig === 'string' && /^\S{1,100}$/.test(marker.contig) && Number.isInteger(marker.position) && marker.position >= 0)
    .slice(0, MOST_MARKERS).map((marker: any) => ({ contig: marker.contig, position: marker.position }));
  const locus = placeOf(tab.locus), compare = placeOf(tab.compare), compar = comparOf(tab.compar);
  return { version: 1, activeTab: 0, tabs: [{
    bams: bams.map(bam => {
      const label = labelOf(bam.label);
      return { path: bam.path, ...(bam.index ? { index: bam.index } : {}), ...(label ? { label } : {}) };
    }),
    ...(locus ? { locus } : {}), ...(compare ? { compare } : {}), markers, ...(compar ? { compar } : {}),
  }] };
}
