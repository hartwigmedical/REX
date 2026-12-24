import { escape } from './ui.js';

/**
 * Where a text holds CIGARs, as desktop REX's CigarPlace: all of it, as a read's or its MC tag's, or one field of each
 * alignment it lists, `;` between them and `,` between their fields, as SA's (3) and XA's (2).
 */
export type CigarPlace = 'whole' | number;
export const cigarPlace = (tag: string): CigarPlace | null => tag === 'MC' ? 'whole' : tag === 'SA' ? 3 : tag === 'XA' ? 2 : null;

/** The CIGAR operations a colour is picked for, and what each covers, as the desktop's. M stands for = too, and H for P. */
export const cigarOperations: [key: string, label: string, meaning: string][] = [
  ['M', 'M =', 'aligned'], ['X', 'X', 'mismatch'], ['I', 'I', 'insertion'], ['D', 'D', 'deletion'],
  ['N', 'N', 'skip'], ['S', 'S', 'soft clip'], ['H', 'H P', 'hard clip, padding'],
];
/** An operation's colour as the theme gives it, light, dark and Matrix, as desktop REX's Theme.defaultCigar. */
export const defaultCigar: Record<string, [light: string, dark: string, matrix: string]> = {
  M: ['#188c40', '#60d080', '#00e66e'], X: ['#d66e00', '#f4a442', '#ffaa3c'], I: ['#7618dc', '#a87cf8', '#8c78ff'],
  D: ['#cc2830', '#f66868', '#ff5a64'], N: ['#2874aa', '#6eaae1', '#00b4dc'], S: ['#ce1e82', '#f478be', '#ff78c8'],
  H: ['#67717e', '#8c96a5', '#009646'],
};
const operationOf = (letter: string) => letter === '=' ? 'M' : letter === 'P' ? 'H' : letter;

/** A CIGAR's elements, each a length and its operation in its colour, and anything that is not one, as `*`, plain. */
function elements(cigar: string): string {
  let out = '', digits = '';
  for (const character of cigar) {
    if (character >= '0' && character <= '9') { digits += character; continue; }
    out += digits && 'MIDNSHP=X'.includes(character) ? `<span class="cg-${operationOf(character)}">${digits}${character}</span>` : escape(digits + character);
    digits = '';
  }
  return out + escape(digits);
}

/** A text holding CIGARs as HTML, each CIGAR's elements in their operations' colours and the rest escaped, plain. */
export function cigarHTML(text: string, place: CigarPlace = 'whole'): string {
  if (place === 'whole') return elements(text);
  let out = '', field = 0, current = '';
  const flush = () => { out += field === place ? elements(current) : escape(current); current = ''; };
  for (const character of text) {
    if (character !== ',' && character !== ';') { current += character; continue; }
    flush(); out += character; field = character === ';' ? 0 : field + 1;
  }
  flush();
  return out;
}

/** A SAM line as HTML, its CIGAR column and its MC, SA and XA tags' CIGARs in colour, the rest as it is. */
export function samHTML(line: string): string {
  return line.split('\t').map((column, index) => {
    if (index === 5) return elements(column);
    const tag = index >= 11 ? /^([A-Za-z][A-Za-z0-9]):([A-Za-z]):(.*)$/s.exec(column) : null, place = tag && cigarPlace(tag[1]);
    return tag && place !== null ? `${escape(`${tag[1]}:${tag[2]}:`)}${cigarHTML(tag[3], place)}` : escape(column);
  }).join('\t');
}
