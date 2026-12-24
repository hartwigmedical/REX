import test from 'node:test';
import assert from 'node:assert/strict';
import { cigarHTML, cigarPlace, samHTML } from '../build/cigar.js';

test('a CIGAR, wherever it is written, has each element in its operation\'s colour, = as M and P as H', () => {
  assert.equal(cigarHTML('5S95M'), '<span class="cg-S">5S</span><span class="cg-M">95M</span>');
  assert.equal(cigarHTML('2=1X1I1D3N1H1P'), '<span class="cg-M">2=</span><span class="cg-X">1X</span><span class="cg-I">1I</span><span class="cg-D">1D</span><span class="cg-N">3N</span><span class="cg-H">1H</span><span class="cg-H">1P</span>');
  assert.equal(cigarHTML('*'), '*', 'no CIGAR stays as it is');
  assert.equal(cigarHTML('<b>12'), '&lt;b&gt;12', 'anything else escaped');
});

test('SA\'s and XA\'s CIGARs are coloured in their own field, MC\'s as a whole, and a SAM line\'s in its column and those tags', () => {
  assert.equal(cigarPlace('SA'), 3); assert.equal(cigarPlace('XA'), 2); assert.equal(cigarPlace('MC'), 'whole'); assert.equal(cigarPlace('NM'), null);
  assert.equal(cigarHTML('chr2,1001,+,40M60S,20,0;', 3), 'chr2,1001,+,<span class="cg-M">40M</span><span class="cg-S">60S</span>,20,0;');
  assert.equal(cigarHTML('chr5,+500,30M,1;chr6,-90,30M,2;', 2), 'chr5,+500,<span class="cg-M">30M</span>,1;chr6,-90,<span class="cg-M">30M</span>,2;');
  const line = samHTML('READ\t83\tchr1\t1001\t37\t5S95M\t=\t1201\t300\t*\t*\tNM:i:2\tMC:Z:100M\tSA:Z:chr2,1001,+,40M60S,20,0;');
  assert.match(line, /^READ\t83\tchr1\t1001\t37\t<span class="cg-S">5S<\/span><span class="cg-M">95M<\/span>\t=/);
  assert.match(line, /NM:i:2\tMC:Z:<span class="cg-M">100M<\/span>\tSA:Z:chr2,1001,\+,<span class="cg-M">40M<\/span><span class="cg-S">60S<\/span>,20,0;$/);
});
