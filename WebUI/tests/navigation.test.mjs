import test from 'node:test';
import assert from 'node:assert/strict';
import { zoomLocus, panLocus, clampLocus, fetchInterval, covers, WheelGesture, wheelZoomFactor, ZoomGesture, setViewShift, Scale, cursorPositionAt } from '../build/data.js';

const locus = { contig: 'chr1', start: 1000, end: 2000 };
test('zoom keeps the base under the pointer where it is, to no narrower than 40 bases, inside the contig', () => {
  assert.deepEqual(zoomLocus(locus, 0.5, 1200), { contig: 'chr1', start: 1100, end: 1600 });
  assert.deepEqual(zoomLocus(locus, 0.5), { contig: 'chr1', start: 1250, end: 1750 }, 'about the centre without a pointer');
  assert.equal(zoomLocus(locus, 0.00001).end - zoomLocus(locus, 0.00001).start, 40);
  assert.deepEqual(zoomLocus(locus, 10, 1500, 2500), { contig: 'chr1', start: 0, end: 2500 });
  assert.deepEqual(panLocus(locus, 1000, 2500), { contig: 'chr1', start: 1500, end: 2500 });
  assert.deepEqual(clampLocus({ contig: 'chr1', start: -50, end: 50 }, 2500), { contig: 'chr1', start: 0, end: 100 });
});

test('a view is fetched with a margin of its own width, between 2 and 50 kb, either side', () => {
  assert.deepEqual(fetchInterval({ contig: 'chr1', start: 10_000, end: 10_200 }), { contig: 'chr1', start: 8_000, end: 12_200 });
  assert.deepEqual(fetchInterval({ contig: 'chr1', start: 100_000, end: 120_000 }), { contig: 'chr1', start: 80_000, end: 140_000 });
  assert.deepEqual(fetchInterval({ contig: 'chr1', start: 100_000, end: 250_000 }, 260_000), { contig: 'chr1', start: 50_000, end: 260_000 });
  const fetched = fetchInterval(locus);
  assert.ok(covers(fetched, panLocus(locus, 900)), 'a pan inside the margin needs nothing new');
  assert.ok(!covers(fetched, panLocus(locus, 2500)));
  assert.ok(!covers(fetched, { ...locus, contig: 'chr2' }));
});

test('a swipe keeps the way it set off in, carries part bases, and vertical scrolls are left alone', () => {
  const wheel = new WheelGesture(), event = { deltaX: 0, deltaY: 0, deltaMode: 0, shiftKey: false };
  assert.equal(wheel.pan({ ...event, deltaX: 10, deltaY: 2 }, 0.25, 0), 2);
  assert.equal(wheel.pan({ ...event, deltaX: 3, deltaY: 9 }, 0.25, 20), 1, 'the 0.5 left over and 0.75 make one base, still sideways');
  assert.equal(wheel.pan({ ...event, deltaY: 40 }, 1, 400), null, 'after a pause, a new gesture that goes up and down');
  assert.equal(wheel.pan({ ...event, deltaY: 30, shiftKey: true }, 1, 1000), 30, 'shift turns a wheel sideways');
  assert.equal(wheel.pan({ ...event, deltaX: 3, deltaMode: 1 }, 1, 2000), 30, 'a line is ten points, as on the desktop');
});

test('wheel and pinch zoom by the size of the delta, held to halving or doubling', () => {
  assert.ok(wheelZoomFactor({ deltaY: 10, deltaMode: 0 }) > 1);
  assert.ok(wheelZoomFactor({ deltaY: -10, deltaMode: 0 }) < 1);
  assert.equal(wheelZoomFactor({ deltaY: 5000, deltaMode: 0 }), 2);
  assert.equal(wheelZoomFactor({ deltaY: -5000, deltaMode: 0 }), 0.5);
  assert.ok(Math.abs(wheelZoomFactor({ deltaY: 1, deltaMode: 1 }) - Math.exp(0.12)) < 1e-9);
  assert.ok(Math.abs(wheelZoomFactor({ deltaY: -10, deltaMode: 0 }, true) - Math.exp(-0.1)) < 1e-9);
});

test('a pinch keeps the base under the fingers exactly where it is, the view part way into its first base', () => {
  // The desktop's own case, ZoomGestureTests' aPinchKeepsTheBaseUnderTheFingersWhereItIs.
  const start = { contig: 'chr1', start: 1_000_000, end: 1_002_000 }, fraction = 0.3, anchor = start.start + fraction * 2000 + 0.4;
  const gesture = new ZoomGesture(start, anchor, fraction);
  let drift = 0, view = start;
  for (const factor of [...Array(100).fill(0.97), ...Array(100).fill(1 / 0.97)]) {
    const step = gesture.step(factor); view = step.locus;
    drift = Math.max(drift, Math.abs(view.start + step.shift + fraction * (view.end - view.start) - anchor));
    assert.ok(step.shift >= 0 && step.shift < 1);
  }
  assert.ok(drift < 1e-6, 'rounded to a whole base at each step, it shook');
  assert.ok(view.end - view.start >= 40);
  assert.ok(Math.abs(view.end - view.start - 2000) <= 1 && Math.abs(view.start - start.start) <= 1, 'back where it began, give or take a base');
});

test('a slow pinch at the narrowest still zooms out, where each step rounded back to the width it had', () => {
  const gesture = new ZoomGesture({ contig: 'chr1', start: 0, end: 41 }, 20.5, 0.5);
  for (let i = 0; i < 5; i++) gesture.step(0.99);
  let view;
  for (let i = 0; i < 20; i++) view = gesture.step(1.01).locus;
  assert.ok(view.end - view.start > 41);
});

test('a view a pinch left part way into a base draws and reads every position from there, and nowhere else does', () => {
  const view = { contig: 'chr1', start: 100, end: 140 };
  setViewShift(view, 0.25);
  const sc = new Scale(view, 400);
  assert.equal(sc.x(100), -2.5); assert.equal(sc.x(101), 7.5);
  assert.equal(sc.position(0), 100); assert.equal(sc.position(8), 101); assert.equal(sc.exactPosition(5), 100.75);
  assert.equal(cursorPositionAt(view, 399, 400), 140, 'the base past the end shows in part');
  assert.equal(new Scale({ ...view, start: 101, end: 141 }, 400).shift, 0, 'anywhere else starts on its base');
  setViewShift(view, 0);
  assert.equal(new Scale(view, 400).x(100), 0);
  assert.equal(cursorPositionAt(view, 399, 400), 139);
});
