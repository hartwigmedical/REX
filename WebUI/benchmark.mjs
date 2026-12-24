import { createHash } from 'node:crypto';
import { writeFile, readFile } from 'node:fs/promises';
import path from 'node:path';
import { createREXServer } from './server.mjs';
import { parseLocus, decodeWindow } from './build/data.js';

const args = process.argv.slice(2);
function option(name, fallback) { const i = args.indexOf('--' + name); return i < 0 ? fallback : args[i + 1]; }
const bam = option('bam'), regionText = option('locus'), output = option('out', 'web-benchmark.json');
if (!bam || !regionText) throw new Error('Usage: npm run benchmark -- --bam synthetic.bam --locus chr1:1001-4000 --out report.json [--baseline report.json] [--iterations 20] [--seed 104729]');
const iterations = Number(option('iterations', 20)), warmup = Number(option('warmup', 3)), seed = Number(option('seed', 104729));
if (!Number.isInteger(iterations) || iterations < 3 || iterations > 1000 || !Number.isInteger(warmup) || warmup < 0) throw new Error('Invalid iteration count');
const server = await createREXServer({ enginePath: option('engine') });
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const base = `http://127.0.0.1:${server.address().port}`;
const token = server.rexToken;
const transportTrace = [], nativeTraces = [];
async function request(input) {
  const started = performance.now();
  const response = await fetch(base + '/api/rpc', { method: 'POST', headers: { 'X-REX-Token': token, 'Content-Type': 'application/json' }, body: JSON.stringify(input) });
  if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error ?? response.statusText);
  const binary = response.headers.get('content-type') === 'application/octet-stream';
  const body = binary ? await response.arrayBuffer() : await response.text(), roundTripMs = performance.now() - started;
  transportTrace.push({ name: input.method, cat: 'REX HTTP', ph: 'X', ts: started * 1000, dur: roundTripMs * 1000, pid: 1, tid: 1 });
  return { result: binary ? decodeWindow(body, input.rows) : JSON.parse(body), engineMs: Number(response.headers.get('x-rex-engine-ms')),
    serverMs: Number(response.headers.get('x-rex-server-ms')), roundTripMs, responseBytes: binary ? body.byteLength : Buffer.byteLength(body) };
}
const hash = value => createHash('sha256').update(JSON.stringify(value, (key, item) => ArrayBuffer.isView(item) ? Array.from(item) : item)).digest('hex');
const quantile = (values, q) => [...values].sort((a, b) => a - b)[Math.min(values.length - 1, Math.ceil(values.length * q) - 1)];
try {
  const { result: metadata } = await request({ method: 'open', path: bam });
  const initial = parseLocus(regionText, metadata.contigs), contigLength = metadata.contigs.find(x => x.name === initial.contig).length;
  let rng = seed >>> 0;
  const workload = Array.from({ length: 5 }, (_, i) => {
    rng = (1664525 * rng + 1013904223) >>> 0;
    const width = initial.end - initial.start, shift = i === 0 ? 0 : Math.floor((rng / 2 ** 32 - 0.5) * width);
    const start = Math.max(0, Math.min(contigLength - width, initial.start + shift));
    return { ...initial, start, end: start + width };
  });
  const cases = [];
  for (const cache of [false, true]) for (const [index, region] of workload.entries()) {
    const input = { method: 'window', path: bam, sourceID: 'benchmark', ...region, cache, prefetch: false, rows: 240, width: 1200, unmapped: true };
    for (let i = 0; i < warmup; i++) await request(input);
    const profiled = await request({ ...input, profile: true }); nativeTraces.push(profiled.result.profile);
    const payload = result => ({ locus: result.locus, columns: result.columns, coverage: result.coverage, rows: result.rows, count: result.count });
    const expected = hash(payload(profiled.result));
    const measurements = [];
    for (let i = 0; i < iterations; i++) {
      const reply = await request(input);
      if (hash(payload(reply.result)) !== expected) throw new Error(`Nondeterministic output in ${cache ? 'cached' : 'rebuild'} case ${index}`);
      measurements.push({ nativeMs: reply.result.nativeMs, engineMs: reply.engineMs, serverMs: reply.serverMs, roundTripMs: reply.roundTripMs, bytes: reply.responseBytes });
    }
    const metrics = Object.fromEntries(['nativeMs', 'engineMs', 'serverMs', 'roundTripMs', 'bytes'].map(key => [key, { median: quantile(measurements.map(x => x[key]), 0.5), p95: quantile(measurements.map(x => x[key]), 0.95) }]));
    cases.push({ mode: cache ? 'cached' : 'rebuild', region, checksum: expected, count: profiled.result.count, metrics });
  }
  const report = { version: 1, seed, iterations, warmup, node: process.version, platform: `${process.platform}-${process.arch}`, workloadChecksum: hash(workload), cases };
  const regressions = [], baselinePath = option('baseline');
  if (baselinePath) {
    const baseline = JSON.parse(await readFile(baselinePath, 'utf8'));
    if (baseline.workloadChecksum !== report.workloadChecksum || baseline.cases.length !== cases.length) throw new Error('Baseline workload differs');
    const tolerance = Number(option('tolerance', 0.2)), minimumMs = Number(option('minimum-ms', 2));
    for (const [i, current] of cases.entries()) {
      const before = baseline.cases[i];
      if (before.checksum !== current.checksum) regressions.push(`Output changed in case ${i}`);
      for (const metric of ['nativeMs', 'engineMs', 'roundTripMs']) {
        const prior = before.metrics[metric].median, now = current.metrics[metric].median;
        if (now > prior * (1 + tolerance) && now - prior > minimumMs) regressions.push(`${current.mode} case ${i} ${metric}: ${prior.toFixed(2)} → ${now.toFixed(2)} ms`);
      }
    }
  }
  await writeFile(output, JSON.stringify({ ...report, regressions }, null, 2) + '\n', { mode: 0o600 });
  const frames = [], names = new Map(), profiles = [];
  for (const [requestIndex, trace] of nativeTraces.entries()) {
    const remap = trace.shared.frames.map(frame => { if (!names.has(frame.name)) { names.set(frame.name, frames.length); frames.push(frame); } return names.get(frame.name); });
    for (const [thread, profile] of trace.profiles.entries()) profiles.push({ ...profile, name: `request ${requestIndex} · thread ${thread}`, events: profile.events.map(event => ({ ...event, frame: remap[event.frame] })) });
  }
  await writeFile(output + '.native.speedscope.json', JSON.stringify({ $schema: 'https://www.speedscope.app/file-format-schema.json', name: 'REX Web native requests', shared: { frames }, profiles }), { mode: 0o600 });
  await writeFile(output + '.transport.trace.json', JSON.stringify({ traceEvents: transportTrace }), { mode: 0o600 });
  console.log(JSON.stringify({ report: path.resolve(output), cases: cases.length, deterministic: true, regressions }, null, 2));
  if (regressions.length) process.exitCode = 1;
} finally { server.closeAllConnections(); server.close(); }
