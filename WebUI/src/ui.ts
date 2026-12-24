/** Small helpers every panel's HTML shares. */
export const escape = (value: unknown) => String(value ?? '').replace(/[&<>"']/g, character => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[character] ?? character));
export const icon = (name: string) => `<svg class="icon" aria-hidden="true"><use href="/icons.svg#${name}"/></svg>`;
export const grouped = (value: number) => Math.round(value).toLocaleString('en-US');
export const counted = (count: number, noun: string) => `${grouped(count)} ${noun}${count === 1 ? '' : 's'}`;
/** Positions count from 1 or from 0, as Settings says; everything is held 0-based and only shown so. */
let coordinateOffset = 1;
export const setCoordinateBase = (base: string) => { coordinateOffset = base === '0-based' ? 0 : 1; };
export const shownNumber = (zeroBased: number) => zeroBased + coordinateOffset;
export const shown = (zeroBased: number) => grouped(zeroBased + coordinateOffset);
/** A label whose place at its end, chr:1,234, the engine wrote counting from 1, as a file does, counted as Settings says. */
export const placeShown = (label: string) => coordinateOffset ? label : label.replace(/:([\d,]+)$/, (_, position) => `:${shown(Number(position.replace(/,/g, '')) - 1)}`);
/**
 * What a search box for a place holds: a chromosome, bare of chr, and the least and most of the positions asked for, as
 * the page counts them, `null` where only the chromosome is given. A colon or a comma alone, on the way to a place, is
 * nothing yet; a place that is no number is `undefined`.
 */
export function placeSought(text: string): { chromosome: string; between: [number, number] | null | undefined } | null {
  const [named, range] = text.toLowerCase().replace(/,/g, '').split(/:(.*)/s).filter(Boolean);
  if (named === undefined) return null;
  const chromosome = named.replace(/^chr/, '');
  if (range === undefined) return { chromosome, between: null };
  const bounds = range.split('-').filter(Boolean).map(Number).filter(Number.isInteger);
  return { chromosome, between: !bounds.length ? undefined : bounds.length === 2 ? [bounds[0], bounds[1]] : [bounds[0] - 1000, bounds[0] + 1000] };
}
/** Whether a position a file writes counting from 1 is among those a search asks for. */
export const isBetween = (position: number, between: [number, number]) => between[0] <= shownNumber(position - 1) && shownNumber(position - 1) <= between[1];
export const bytes = (value: number) => value < 1024 ? `${value} B` : value < 1024 ** 2 ? `${(value / 1024).toFixed(2)} KB` : value < 1024 ** 3 ? `${(value / 1024 ** 2).toFixed(2)} MB` : `${(value / 1024 ** 3).toFixed(2)} GB`;
/** Where a BAM is, as its copy button gives it: a URL without its query, a signed URL's signature, which is a credential. */
export const locationOf = (path: string) => /^https?:\/\//i.test(path) ? path.replace(/\?[^#]*/, '') : path;
/** What the copy button beside a BAM's name copies, as its tooltip says, as the desktop's TrackGutter.copyHelp. */
export const copyPathHelp = (path: string) => /^(gs|s3):\/\//i.test(path) ? "Copy the BAM's bucket path"
  : /^https?:\/\//i.test(path) ? "Copy the BAM's URL, without the signature that lets anyone read it" : "Copy the BAM's path on this computer";
/** A caps header over a card, as desktop REX's panelCard. */
export const card = (title: string, body: string, extra = '') => `<div class="card-group"><h3>${escape(title)}${extra}</h3><div class="card">${body}</div></div>`;
/** A label and its value; a value that goes somewhere is a link in the chip colour. */
export const field = (name: string, value: unknown, sensitive = false, go?: string) => fieldHTML(name, escape(value), sensitive, go);
/** A label and a value already written as HTML, as a CIGAR in its operations' colours. */
export const fieldHTML = (name: string, html: string, sensitive = false, go?: string) =>
  `<div class="field-row"><span>${escape(name)}</span>${go ? `<button class="place" data-go="${escape(go)}"${sensitive ? ' data-sensitive' : ''}>${html}</button>` : `<code${sensitive ? ' data-sensitive' : ''}>${html}</code>`}</div>`;
/** A place to go to, as JSON on the button: 0-based start and end. */
export const goTo = (contig: string, start: number, end: number) => JSON.stringify({ contig, start, end });
