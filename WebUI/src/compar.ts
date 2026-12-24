import { card, escape } from './ui.js';
import type { ComparRow } from './link.js';

/**
 * The COMPAR row a link came from, as a card at the top of the Read panel: its key and gene, its category and
 * mismatch type, then each field's OLD and NEW values side by side, those COMPAR finds different in the warning colour.
 * A side without the field, as on an OLD_ONLY or NEW_ONLY row, shows a dash.
 */
export function comparCardHTML(row: ComparRow): string {
  const differing = row.fields.filter(field => field.differs).length;
  const fields = row.fields.map(field => {
    const mark = field.differs ? ' class="differs" title="COMPAR finds OLD and NEW different here"' : '';
    return `<span${mark}>${escape(field.name)}</span><code${mark}>${escape(field.old || '–')}</code><code${mark}>${escape(field.new || '–')}</code>`;
  }).join('');
  const kind = [row.category, row.mismatchType, differing ? `${differing} ${differing === 1 ? 'field differs' : 'fields differ'}` : '']
    .filter(Boolean).join(' · ');
  return card('COMPAR', `<div class="compar-key"><code>${escape(row.key)}</code>${row.gene ? `<span>${escape(row.gene)}</span>` : ''}</div>`
    + (kind ? `<div class="compar-kind">${escape(kind)}</div>` : '')
    + (fields ? `<div class="compar-fields"><span></span><b>OLD</b><b>NEW</b>${fields}</div>` : '<p class="dim small">No field values came with this row.</p>'));
}
