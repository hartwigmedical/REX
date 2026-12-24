import test from 'node:test';
import assert from 'node:assert/strict';
import { comparCardHTML } from '../build/compar.js';

// The card a link from a COMPAR row brings to the top of the Read panel. Synthetic values.
const row = { category: 'SOMATIC_VARIANT', mismatchType: 'VALUE', key: '7:140453136 A>T SNP', gene: 'BRAF', fields: [
  { name: 'Tier', old: 'HOTSPOT', new: 'HOTSPOT', differs: false },
  { name: 'AF', old: '0.11', new: '0.18', differs: true },
  { name: 'Hgvs', old: 'p.Val600Glu', new: '', differs: true }] };

test('the card heads with the key and gene, says the kind and how many fields differ, then OLD and NEW side by side', () => {
  const html = comparCardHTML(row);
  assert.match(html, /<h3>COMPAR<\/h3>/);
  assert.match(html, /<code>7:140453136 A&gt;T SNP<\/code><span>BRAF<\/span>/);
  assert.match(html, /SOMATIC_VARIANT · VALUE · 2 fields differ/);
  assert.match(html, /<span><\/span><b>OLD<\/b><b>NEW<\/b><span>Tier<\/span><code>HOTSPOT<\/code><code>HOTSPOT<\/code>/);
  assert.match(html, /<span class="differs"[^>]*>AF<\/span><code class="differs"[^>]*>0\.11<\/code><code class="differs"[^>]*>0\.18<\/code>/);
  assert.match(html, /<code class="differs"[^>]*>–<\/code>/, 'a side without the field shows a dash');
});

test('the card escapes what it is given and says when no fields came', () => {
  const html = comparCardHTML({ category: '', mismatchType: '', key: '<img src=x>', fields: [{ name: '<b>', old: '"&"', new: 'x', differs: false }] });
  assert.doesNotMatch(html, /<img|<b>&/);
  assert.match(html, /&lt;img src=x&gt;/);
  assert.match(html, /&quot;&amp;&quot;/);
  assert.match(comparCardHTML({ ...row, fields: [] }), /No field values came with this row/);
});
