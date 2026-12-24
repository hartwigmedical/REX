import test from 'node:test';
import assert from 'node:assert/strict';
import { readCardHTML, readCardBase, insertOf } from '../build/readcard.js';

// A made-up read: the first of a pair, reverse, soft clipped, with its mate to the right and four other alignments.
const read = {
  name: 'SYNTHETIC_000001', contig: 'chr1', position: 1000, end: 1095, flag: 83, mapq: 37, cigar: '5S95M', hash: '0000000000000001',
  sequence: 'ACGTA' + 'C'.repeat(95), qualities: [30, 30, 30, 30, 30, 12, ...Array(94).fill(35)], kinds: 'SSSSS' + '='.repeat(95),
  mateContig: 'chr1', matePosition: 1200, insertSize: 300, pairEnd: 'R1', leadingSoftClip: 5, trailingSoftClip: 0,
  words: ['paired', 'proper pair', 'reverse', 'first of pair'], tags: {}, flags: [], fasta: '',
  sam: 'SYNTHETIC_000001\t83\tchr1\t1001\t37\t5S95M\t=\t1201\t300\t*\t*\tNM:i:2\tSA:Z:chr2,1001,+,40M60S,20,0;\tXS:Z:' + 'T'.repeat(30) + '\tRG:Z:made_up',
  supplementary: [1, 2, 3, 4].map(at => ({ contig: 'chr2', position: at * 1000 + 1, strand: '+', cigar: '40M60S', mapq: 20 })),
};

test('the hover card says where a read is, how it aligned, its mate and other alignments, as the desktop card does', () => {
  const html = readCardHTML(read, undefined, 20);
  assert.match(html, /<div class="read-card-name" data-sensitive>SYNTHETIC_000001 R1<\/div>/);
  assert.match(html, /chr1:1,001–1,095 − · 95 bp/, 'from its first base to its last, counted from 1');
  assert.match(html, /<span>Kind<\/span><code>primary<\/code>/);
  assert.match(html, /<span>Clips<\/span><code>left 5, right 0<\/code>/);
  assert.match(html, /<code>83: paired, proper pair, reverse, first of pair<\/code>/);
  assert.match(html, /<span>Mate<\/span><code>chr1:1,201 \+ · R1F2<\/code>/, 'leftmost first: this read, R1, then its forward mate');
  assert.match(html, /<span>Kind<\/span><code>primary<\/code><\/div><div><span>Insert<\/span><code>300 bp<\/code>/, 'the insert has its own cell, beside MAPQ');
  assert.match(html, /chr2:1,001 \(\+\) <span class="cg-M">40M<\/span><span class="cg-S">60S<\/span> MAPQ 20\nchr2:2,001 .*\nchr2:3,001 .*\nand 1 more/, 'three, then how many more, each CIGAR in its operations\' colours');
  assert.match(html, /<code data-sensitive>NM 2 · XS T{24}… · RG made_up<\/code>/, 'in the record’s order, without SA, long values cut');
  assert.match(html, /<canvas class="quality-strip"/);
});

test('a read without a pair has no mate line, and one whose mate did not map says so', () => {
  assert.doesNotMatch(readCardHTML({ ...read, flag: 0 }, undefined, 20), /<span>Mate<\/span>/);
  assert.match(readCardHTML({ ...read, flag: 89 }, undefined, 20), /<span>Mate<\/span><code>unmapped<\/code>/);
});

test('the card heads with what is under the pointer: a base and its quality, a deletion, or the bases inserted', () => {
  assert.match(readCardBase(read, { kind: 'base', position: 1000, queryOffset: 5 }, 20), /<b>C<\/b><strong class="low">Q12<\/strong><\/div><div class="read-card-line"><span>Location<\/span><code>chr1:1,001<\/code>/, 'Q12 is under the low quality, and Location says where the base is');
  assert.match(readCardBase(read, { kind: 'base', position: 1001, queryOffset: 6 }, 20), /<strong>Q35<\/strong>/);
  assert.match(readCardBase(read, { kind: 'clipped', position: 999, queryOffset: 4 }, 20), /<b>A<\/b>.*Location.*chr1:1,000, clipped/);
  assert.match(readCardBase(read, { kind: 'deletion', position: 1050 }, 20), /<b>–<\/b><\/div>.*Location.*chr1:1,051, deleted/);
  assert.equal(readCardBase(read, { kind: 'skip', position: 1050 }, 20), '', 'nothing over a spliced gap');
  assert.equal(readCardBase(read, undefined, 20), '');
});

test('over an insertion the card gives each base its quality: one beside it, several each over its own, the first 8 and how many more', () => {
  const inserted = (offset, length, changes = {}) => readCardBase({ ...read, ...changes }, { kind: 'insertion', position: 1050, queryOffset: offset, length }, 20);
  assert.match(inserted(5, 1), /<b>C<\/b><strong class="low">Q12<\/strong><\/div>.*Location.*inserted after chr1:1,050/, 'one base as any base');
  const column = (base, quality, kind = '') => `<span><b>${base}</b><small${kind && ` class="${kind}"`}>${quality}</small></span>`, q = column('\u00a0', 'Q', 'dim');
  assert.ok(inserted(3, 3).includes(`<span class="read-card-inserted">${q}${column('T', 30)}${column('A', 30)}${column('C', 12, 'low')}</span></div>`), 'Q12 is under the low quality');
  assert.ok(inserted(0, 10).includes(`${column('C', 12, 'low')}${column('C', 35)}${column('C', 35)}<em>… 2 more</em></span></div>`));
  assert.ok(inserted(3, 3, { qualities: [30, 30, 30, 30, 255, 12] }).includes(`${column('T', 30)}${column('A', '–')}${column('C', 12, 'low')}`), '255 is a base with no quality');
  assert.match(inserted(0, 10, { qualities: Array(100).fill(255) }), /<b>ACGTACCC…<\/b><\/div>/, 'the letters alone when none has a quality');
});

test('the insert is the fragment\'s length by TLEN, its sign only saying which read of the pair is leftmost', () => {
  assert.equal(insertOf({ ...read, insertSize: 12345 }).value, '12,345 bp');
  assert.match(insertOf(read).help, /^TLEN 300: this read is leftmost\./);
  assert.deepEqual([insertOf({ ...read, insertSize: -300 })].map(({ value, help }) => [value, help.slice(0, 33)]), [['300 bp', 'TLEN -300: its mate is leftmost. ']]);
  assert.equal(insertOf({ ...read, insertSize: 0 }).value, 'not given');
  assert.equal(insertOf({ ...read, flag: 0 }), null, 'a single read');
  assert.equal(insertOf({ ...read, mateContig: null }), null, 'a mate with no place');
  assert.equal(insertOf({ ...read, flag: 83 | 2048 }), null, 'a supplementary measures from a piece of its read');
});

test('on an Ultima read the card gives a base\'s tp and t0 beside its Q, and a deletion\'s quality as its mark is drawn', () => {
  // A made-up Ultima read, 8M2D10M2I8M: Q40 but Q25 after the deletion and Q30 and Q12 inserted; t0 30 but 10 after the
  // deletion and 15 at the fourth base; tp +1 at the fourth base and -1 at the sixth.
  const qualities = Array(28).fill(40); qualities[8] = 25; qualities[18] = 30; qualities[19] = 12;
  const t0 = Array(28).fill('?'); t0[8] = '+'; t0[3] = '0';
  const tp = Array(28).fill(0); tp[3] = 1; tp[5] = -1;
  const ultima = { ...read, flag: 0, position: 1000, end: 1030, cigar: '8M2D10M2I8M', sequence: 'ACGT'.repeat(7), qualities, kinds: '', leadingSoftClip: 0,
    tags: { tp: 'c,' + tp.join(','), t0: t0.join('') } };
  assert.match(readCardBase(ultima, { kind: 'base', position: 1003, queryOffset: 3 }, 20),
    /<b>T<\/b><strong>Q40<\/strong><span class="read-card-named"><span>tp<\/span><strong>\+1<\/strong><\/span><span class="read-card-named"><span>t0<\/span><strong class="low">15<\/strong><\/span><\/div>/,
    't0 in the warning colour below Redux\'s weak line, 20');
  assert.match(readCardBase(ultima, { kind: 'base', position: 1005, queryOffset: 5 }, 20), /<span>tp<\/span><strong>−1<\/strong>.*<span>t0<\/span><strong>30<\/strong>/);
  assert.match(readCardBase(ultima, { kind: 'base', position: 1000, queryOffset: 0 }, 20), /<span>tp<\/span><strong>0<\/strong>/);
  assert.match(readCardBase(ultima, { kind: 'deletion', position: 1008 }, 20), /<b>–<\/b><strong class="low">Q10<\/strong><\/div>/, 'the base after it, the lower of Q25 and t0 10');
  assert.match(readCardBase(ultima, { kind: 'deletion', position: 1009 }, 20), /<strong class="low">Q10<\/strong>/);
  assert.match(readCardBase(ultima, { kind: 'insertion', position: 1020, queryOffset: 18, length: 2 }, 20), /<b>G<\/b><small>30<\/small><\/span><span><b>T<\/b><small class="low">12<\/small><\/span><\/span><\/div>/, 'each base its own, as on any read');
  // A base with no quality, 255, has none to give.
  assert.match(readCardBase({ ...ultima, qualities: Array(28).fill(255) }, { kind: 'base', position: 1000, queryOffset: 0 }, 20), /<b>A<\/b><span class="read-card-named">/);
  assert.match(readCardBase({ ...ultima, qualities: Array(28).fill(255) }, { kind: 'insertion', position: 1020, queryOffset: 18, length: 2 }, 20), /<b>GT<\/b><\/div>/);
  // A read without Ultima's tags keeps its card as it was.
  assert.match(readCardBase({ ...ultima, tags: {} }, { kind: 'deletion', position: 1008 }, 20), /<b>–<\/b><\/div>/);
  assert.match(readCardBase({ ...ultima, tags: {} }, { kind: 'base', position: 1003, queryOffset: 3 }, 20), /<strong>Q40<\/strong><\/div>/);
});

test('a supplementary names its mate as its read\'s, with no insert size, and a read whose mate is split goes to the mate\'s supplementary', async () => {
  const { readPanel } = await import('../build/readpane.js');
  const source = { id: 'made-up', kind: 'bam', label: 'made_up.bam', meta: { contigs: [] } };
  const mate = { ...read, name: read.name, flag: 163, contig: 'chr1', position: 1200, end: 1300, pairEnd: 'R2', supplementary: [{ contig: 'chr5', position: 5001, strand: '-', cigar: '30S70M', mapq: 50 }] };
  const piece = readPanel({ ...read, flag: 83 | 2048, source, mate }, false);
  assert.match(piece, /<h3>Mate of R1: R2/, 'SAM gives every record of a pair the other read\'s primary as its mate');
  assert.doesNotMatch(piece, /INSERT/, 'a piece of a read measures no fragment');
  assert.match(piece, /Rest of read \(4\)/);
  assert.match(readCardHTML({ ...read, flag: 83 | 2048 }, undefined, 20), /<span>Mate<\/span><code>chr1:1,201 \+<\/code>/, 'the card leaves out a supplementary\'s insert and orientation');
  const whole = readPanel({ ...read, supplementary: [], source, mate }, false);
  assert.match(whole, /<span>STRAND<\/span><code>reverse<\/code><\/div><div title="TLEN 300: this read is leftmost\.[^"]*"><span>INSERT<\/span><code>300 bp<\/code>/, 'beside MAPQ, as on the desktop');
  assert.match(whole, /data-action="next-supplementary" data-of="mate"[^>]*>Mate's supplementary<\/button>/);
  assert.match(whole, /<span>OPEN BESIDE<\/span><button class="chip" data-beside="[^"]*chr5[^"]*"[^>]*>Mate's supplementary<\/button>/);
  assert.match(readPanel({ ...read, source, mate }, false), /<span>OPEN BESIDE<\/span>.*>Supplementary<\/button>/, 'a read split itself opens its own supplementary beside it');
});
