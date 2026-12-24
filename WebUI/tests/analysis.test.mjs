import test from 'node:test';
import assert from 'node:assert/strict';
import { nameHash, namesIn, verdictOf, ranked, tally, isDisagreement, placesOf, placeMark, referenceSpan, distinctPlaces, contigsTouched } from '../build/analysis.js';

test('read names hash as GBCore’s NameHash, FNV-1a over their bytes', () => {
  // FNV-1a 64's published vectors.
  assert.equal(nameHash(''), 'cbf29ce484222325');
  assert.equal(nameHash('a'), 'af63dc4c8601ec8c');
  assert.equal(nameHash('foobar'), '85944171f73967e8');
  assert.deepEqual(namesIn('A_1\nB_2, C_3\t\r\nA_1'), ['A_1', 'B_2', 'C_3', 'A_1']);
});

const entry = (source, contig, position, mapq = 60, kind = 'primary', cigar = '100M') => ({ source, contig, position, mapq, cigar, reverse: false, kind, nm: 0 });
const row = (hash, ...entries) => ({ hash, name: hash, entries });

test('Multimap’s verdicts say how two BAMs placed each read, the worst first', () => {
  const sources = ['a', 'b'];
  const rows = [
    row('agree', entry('a', 'chr1', 1000), entry('b', 'chr1', 1004)),
    row('moved', entry('a', 'chr1', 1000), entry('b', 'chr1', 1500)),
    row('contig', entry('a', 'chr1', 1000), entry('b', 'chr2', 1000)),
    row('missing', entry('a', 'chr1', 1000)),
    row('split', entry('a', 'chr1', 1000), entry('a', 'chr5', 50, 20, 'supplementary'), entry('b', 'chr1', 1000)),
    row('mapq', entry('a', 'chr1', 1000, 60), entry('b', 'chr1', 1000, 12)),
    // An XA alternative is no record: it neither stands for a BAM's choice nor makes one missing.
    row('xa', entry('a', 'chr1', 1000), entry('b', 'chr1', 1000), entry('b', 'chr7', 9000, -1, 'XA')),
  ];
  const said = Object.fromEntries(rows.map(r => [r.hash, verdictOf(r, sources)]));
  assert.deepEqual(said, { agree: 'agree', moved: 'moved', contig: 'other contig', missing: 'missing', split: 'split differs', mapq: 'MAPQ only', xa: 'agree' });
  assert.deepEqual(ranked(rows, sources).map(r => r.row.hash).slice(0, 4), ['missing', 'contig', 'moved', 'split']);
  assert.equal(ranked(rows, sources).find(r => r.row.hash === 'moved').spread, 500);
  assert.deepEqual(tally(rows, sources), [['missing', 1], ['other contig', 1], ['moved', 1], ['split differs', 1], ['MAPQ only', 1], ['agree', 2]]);
  assert.ok(isDisagreement('MAPQ only') && !isDisagreement('agree') && !isDisagreement('ambiguous'));
});

test('with one BAM, Multimap ranks reads by how many places they could sit', () => {
  const unique = row('u', entry('a', 'chr1', 1000), entry('a', 'chr1', 1010, 0, 'secondary'));
  const ambiguous = row('m', entry('a', 'chr1', 1000), entry('a', 'chr3', 5000, -1, 'XA'));
  assert.equal(verdictOf(unique, ['a']), 'unique', 'within 50 bases is one place');
  assert.equal(verdictOf(ambiguous, ['a']), 'ambiguous');
  assert.equal(distinctPlaces(ambiguous), 2);
  const places = placesOf(row('p', entry('b', 'chr2', 700, 30, 'supplementary'), entry('a', 'chr1', 1004), entry('b', 'chr1', 1001)));
  assert.deepEqual(places.map(place => [place.first.contig, place.first.position, place.group.length]), [['chr1', 1001, 2], ['chr2', 700, 1]]);
  assert.equal(placeMark(places[1].group), '◆ supplementary MQ 30');
  assert.equal(placeMark([entry('a', 'chr3', 5, -1, 'XA')]), '◇ XA');
  assert.equal(referenceSpan('5S40M2I10M3D20M5H'), 73);
  assert.deepEqual(contigsTouched([{ entries: [{ contig: 'chr1' }, { contig: 'chr2' }] }, { entries: [{ contig: 'chr1' }] }]), ['chr1', 'chr2']);
});
