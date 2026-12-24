import { escape, icon } from './ui.js';

/**
 * The SV and Fusions panels' tables, as desktop REX's: a click on a heading sorts by it, again flips it; a double
 * click hides the column; its menu sorts, keeps only some values, keeps rows at least so large, or hides it.
 */
export interface Column<T> {
  key: string;
  width: number;
  /** Right-aligned, and filtered by At Least rather than Show Only. */
  numeric?: boolean;
  /** What the column sorts and filters by. */
  value: (row: T) => string | number;
  /** The cell's HTML, when it is not its value as text. */
  cell?: (row: T) => string;
  /** Show Only offers the commonest values. */
  showOnly?: boolean;
  atLeast?: number[];
  /** Counts and sizes start descending. */
  descendingFirst?: boolean;
  /** Takes the room the others leave, at least its width. */
  grows?: boolean;
}
export interface TableState { sortKey: string; descending: boolean; hidden: string[]; only: Record<string, string[]>; least: Record<string, number> }

export function tableState(sortKey: string, descending: boolean, hidden: string[] = []): TableState {
  return { sortKey, descending, hidden, only: {}, least: {} };
}

/** The rows the column filters keep: a Show Only column's ticked values, an At Least column's rows at or over it. */
export function filtered<T>(rows: T[], columns: Column<T>[], state: TableState): T[] {
  const only = Object.entries(state.only).filter(([, values]) => values.length), least = Object.entries(state.least);
  if (!only.length && !least.length) return rows;
  const by = new Map(columns.map(column => [column.key, column]));
  return rows.filter(row => only.every(([key, values]) => values.includes(String(by.get(key)?.value(row) ?? '')))
    && least.every(([key, minimum]) => Number(by.get(key)?.value(row) ?? 0) >= minimum));
}

/** In the order the table is sorted by, ties broken as `tie` says. */
export function sorted<T>(rows: T[], columns: Column<T>[], state: TableState, tie: (a: T, b: T) => number): T[] {
  const column = columns.find(candidate => candidate.key === state.sortKey) ?? columns[0];
  const direction = state.descending ? -1 : 1;
  return [...rows].sort((a, b) => {
    const x = column.value(a), y = column.value(b);
    const order = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), 'en', { numeric: true });
    return order ? order * direction : tie(a, b);
  });
}

/** A heading clicked: the same one flips, a new one starts as its kind does. */
export function sortBy<T>(state: TableState, column: Column<T>) {
  if (state.sortKey === column.key) state.descending = !state.descending;
  else { state.sortKey = column.key; state.descending = !!column.descendingFirst; }
}

/** How the order reads under the table: "highest QUAL first", "by CHR". */
export function orderSaid<T>(state: TableState, columns: Column<T>[]) {
  const column = columns.find(candidate => candidate.key === state.sortKey);
  if (!column) return '';
  return column.numeric ? `${state.descending ? 'highest' : 'lowest'} ${column.key} first` : `by ${column.key}${state.descending ? ', descending' : ''}`;
}

/** The commonest values a Show Only menu offers, at most thirty, the empty value as (none). */
export function commonest<T>(rows: T[], column: Column<T>, limit = 30): string[] {
  const counts = new Map<string, number>();
  for (const row of rows) { const value = String(column.value(row) ?? ''); counts.set(value, (counts.get(value) ?? 0) + 1); }
  return [...counts.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).slice(0, limit).map(([value]) => value);
}

type TableOptions<T> = { id: (row: T) => string; active?: (row: T) => boolean; tooltip?: (row: T) => string; dividers?: boolean; height?: number };
// Every row is listed, and only those in sight are built, as the desktop's lists of thousands build theirs: a VCF of
// 23,000 SVs built whole held the page. Each table's rows and scroll are kept here, by name, for its scroll to build from.
const ROW_HEIGHT = 21, BEYOND = 12;
const built = new Map<string, { rows: unknown[]; shown: Column<any>[]; options: TableOptions<any> }>(), scrolled = new Map<string, number>();
const reach = (top: number, height: number, count: number) =>
  [Math.max(0, Math.floor(top / ROW_HEIGHT) - BEYOND), Math.min(count, Math.ceil((top + height) / ROW_HEIGHT) + BEYOND)];
function rowsHTML<T>(name: string, rows: T[], shown: Column<T>[], options: TableOptions<T>, from: number, to: number) {
  let html = '';
  for (let index = from; index < to; index++) {
    const row = rows[index];
    html += `<div class="table-row${options.active?.(row) ? ' active' : ''}${index % 2 ? ' zebra' : ''}${options.dividers ? ' divided' : ''}" data-table-row="${name}" data-row-id="${escape(options.id(row))}"${options.tooltip ? ` title="${escape(options.tooltip(row))}"` : ''}>`
      + shown.map(column => `<span class="table-cell${column.numeric ? ' numeric' : ''}">${column.cell ? column.cell(row) : escape(column.value(row))}</span>`).join('') + '</div>';
  }
  return html;
}
/** Once a panel holding tables is built: each back where it was scrolled to, building the rows a scroll brings in. */
export function attachTables(root: HTMLElement) {
  for (const element of root.querySelectorAll<HTMLElement>('.data-table[data-rows]')) {
    const name = element.dataset.rows!;
    element.scrollTop = scrolled.get(name) ?? 0;
    element.onscroll = () => { scrolled.set(name, element.scrollTop); fillTable(element, name); };
    fillTable(element, name);
  }
}
function fillTable(element: HTMLElement, name: string) {
  const table = built.get(name), band = element.querySelector<HTMLElement>('.table-window');
  if (!table || !band) return;
  const [from, to] = reach(element.scrollTop, element.clientHeight, table.rows.length);
  if (band.dataset.from === String(from) && band.dataset.to === String(to)) return;
  Object.assign(band.dataset, { from: String(from), to: String(to) });
  band.style.transform = `translateY(${from * ROW_HEIGHT}px)`;
  band.innerHTML = rowsHTML(name, table.rows, table.shown, table.options, from, to);
}

/**
 * The table as HTML: headings pinned over rows that scroll both ways. `id` names each row for a click, `active` marks
 * the one opened, and `tooltip` says what a row is. attachTables, once it is in the page, builds the rows a scroll shows.
 */
export function tableHTML<T>(name: string, rows: T[], columns: Column<T>[], state: TableState, options: TableOptions<T>): string {
  const shown = columns.filter(column => !state.hidden.includes(column.key));
  const widths = shown.map(column => column.grows ? `minmax(${column.width}px, 1fr)` : `${column.width}px`).join(' ');
  const heading = shown.map(column => {
    const sortedHere = state.sortKey === column.key, filteredHere = (state.only[column.key]?.length ?? 0) > 0 || state.least[column.key] !== undefined;
    return `<button class="table-heading${column.numeric ? ' numeric' : ''}" data-table="${name}" data-column="${escape(column.key)}" title="Click to sort, right-click to sort, filter or hide">`
      + `<span>${escape(column.key)}</span>${sortedHere ? `<span class="sort-mark">${state.descending ? '▾' : '▴'}</span>` : ''}${filteredHere ? icon('filter') : ''}</button>`;
  }).join('');
  const height = options.height ?? Math.min(460, rows.length * ROW_HEIGHT + 2) + 22;
  built.set(name, { rows, shown, options });
  const [from, to] = reach(scrolled.get(name) ?? 0, height, rows.length);
  return `<div class="data-table" data-rows="${escape(name)}" style="--columns:${widths};max-height:${height}px"><div class="table-head">${heading}</div>`
    + `<div class="table-rows" style="height:${rows.length * ROW_HEIGHT}px"><div class="table-window" data-from="${from}" data-to="${to}" style="transform:translateY(${from * ROW_HEIGHT}px)">`
    + `${rowsHTML(name, rows, shown, options, from, to)}</div></div></div>`;
}
