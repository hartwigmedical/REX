import test from 'node:test';
import assert from 'node:assert/strict';
import { NativeEngine } from '../server.mjs';
import { tagExpression, whenOf, ruleSummary } from '../build/rules.js';

const fixture = process.env.REX_WEB_FIXTURE, reference = fixture?.replace(/\.bam$/, '.fa');
const skip = !fixture;
const rule = (fields) => ({ tag: '', condition: 'present', value: '', upperValue: '', red: 1, green: 0.5, blue: 0, enabled: true, whenExpression: '', colourExpression: '', ...fields });

test('a rule saved with a tag and a sign shows as the expression the engine reads it as', () => {
  // The engine's own cases, ExpressionTests' aRuleSavedWithATagAndASignReadsAsItsExpression.
  assert.deepEqual([rule({ tag: 'NM' }), rule({ tag: 'NM', condition: 'absent' }), rule({ tag: 'NM', condition: 'atLeast', value: '3' }),
    rule({ tag: 'RG', condition: 'notEquals', value: 'groupA' }), rule({ tag: 'AS', condition: 'between', value: '100', upperValue: '140' }),
    rule({ tag: 'RG', condition: 'equals', value: '1' })].map(tagExpression),
  ['[NM]', '![NM]', '[NM] >= 3', '[RG] != "groupA"', '[AS] >= 100 && [AS] <= 140', '[RG] == 1 || [RG] == "1"']);
  assert.equal(tagExpression(rule({ tag: 'NM', condition: 'notEquals', value: '3' })), '[NM] != 3 && [NM] != "3"', 'a read group named 3 is told from a number too');
  assert.equal(tagExpression(rule({ tag: '' })), '', 'a rule with no tag picks nothing');
  assert.equal(whenOf(rule({ tag: 'NM', whenExpression: 'mapq < 30' })), 'mapq < 30', 'an expression beats the tag it hides');
  assert.equal(ruleSummary(rule({ whenExpression: ' NM > 3 ', colourExpression: 'orange' })), 'NM > 3 | orange');
  assert.equal(ruleSummary(rule({ tag: 'NM', condition: 'lessThan', value: '2' })), '[NM] < 2');
});

test('the engine says what is wrong with a rule, and the colour a written colour stands for', { skip }, async t => {
  const engine = new NativeEngine(process.env.REX_ENGINE, { env: { ...process.env, REX_WEB_REFERENCE: reference } }); t.after(() => engine.close());
  const rules = [rule({ whenExpression: 'NM', colourExpression: 'orange' }), rule({ whenExpression: 'NM', colourExpression: '#ff8000' }),
    rule({ whenExpression: 'NM', colourExpression: 'heat(scale(NM, 0, 8))' }), rule({ whenExpression: 'NM >' }), rule({ whenExpression: 'NM', colourExpression: 'mapq' })];
  const { result } = await engine.request({ method: 'tag-rules', rules });
  assert.deepEqual(result.swatches, ['#ff9500', '#ff8000', null, null, null]);
  assert.deepEqual(result.problems.slice(0, 3), [null, null, null]);
  assert.match(result.problems[3], /^when: /);
  assert.match(result.problems[4], /^colour: mapq is not a colour/);
});
