import test from 'node:test';
import assert from 'node:assert/strict';
import { sashimiShapes } from '../build/coverage.js';

test('a sashimi junction with an end past the edge rises to that edge with its count there, and one crossing the view is listed alone', () => {
  // Made up: a 1 kb view 400 pixels wide, an exon's coverage in the middle, and junctions in, out and across it.
  const view = { contig: 'chr1', start: 1000, end: 2000 }, width = 400, measure = text => text.length * 6;
  const depth = Array.from({ length: 360 }, (_, index) => index >= 108 && index < 144 ? 30 : 1);
  const shapes = sashimiShapes(view, depth, [[[1400, 1600, 3, 2], 5], [[100, 1300, 20, 15], 35], [[1400, 2600, 15, 14], 29], [[0, 5000, 1, 0], 1]], width, measure);
  assert.equal(shapes.length, 3, 'the junction across the whole view has no end in it to draw from');
  const [entering, leaving, inside] = shapes;
  assert.deepEqual([entering.to[0], entering.label.text], [0, '‹ 35'], 'the most read leaves by the left edge with its count there');
  assert.deepEqual([leaving.to[0], leaving.label.text], [width, '29 ›']);
  assert.equal(inside.label.text, '5'); assert.equal(inside.from[0], 160); assert.equal(inside.to[0], 240);
  for (const shape of shapes) {
    const { x, width: w } = shape.label;
    assert.ok(x - w / 2 >= 0 && x + w / 2 <= width, `${shape.label.text} sits inside the plot`);
    // The curve's highest point, not its control point, which can lie above the plot.
    const highest = Math.min(...Array.from({ length: 51 }, (_, step) => { const t = step / 50; return (1 - t) ** 2 * shape.from[1] + 2 * (1 - t) * t * shape.control[1] + t ** 2 * shape.to[1]; }));
    assert.ok(highest >= 0, `${shape.label.text} stays below the top`);
  }
});
