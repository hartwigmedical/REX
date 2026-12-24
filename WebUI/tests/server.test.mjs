import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFileSync, readFileSync, renameSync } from 'node:fs';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { createREXServer, NativeEngine } from '../server.mjs';

const fixture = process.env.REX_WEB_FIXTURE;
/** A server, and a way to ask it things as a page does. */
async function serving(t, options) {
  const server = await createREXServer(options);
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  return (where, body) => fetch(`http://127.0.0.1:${server.address().port}${where}`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-REX-Token': server.rexToken }, body: JSON.stringify(body) });
}
/** One whose two engines write down what reaches them. */
async function recording(t) {
  const calls = []; let made = 0;
  const post = await serving(t, { engineFactory: () => { const engine = ['interactive', 'background'][made++];
    return { requestRaw: async ({ method, ...input }) => { calls.push([engine, method, input]); return { type: 'json', payload: Buffer.from('{}'), engineMs: 0 }; }, close() {} }; } });
  return { post, reached: () => calls.splice(0) };
}

test('the engine answers only a page that sends the printed token, from this origin, for known methods', async t => {
  const calls = [];
  const server = await createREXServer({ engineFactory: () => ({ requestRaw: async input => { calls.push(input); return { type: input.method === 'window' ? 'binary' : 'json', payload: Buffer.from(input.method === 'window' ? [1, 2, 3, 4] : '{"ok":true}'), engineMs: 1 }; }, close() {} }) });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const base = `http://127.0.0.1:${server.address().port}`, token = server.rexToken;
  const post = (body, headers = {}) => fetch(base + '/api/rpc', { method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify(body) });
  assert.equal((await post({ method: 'capabilities' })).status, 401);
  assert.equal((await post({ method: 'capabilities' }, { 'X-REX-Token': 'wrong' })).status, 401);
  const home = await fetch(base + '/?token=' + token);
  assert.equal(home.status, 200); assert.equal(home.headers.get('set-cookie'), null, 'the token is the page’s to keep, not a cookie every port on the host would share');
  assert.equal((await post({ method: 'capabilities' }, { 'X-REX-Token': token, origin: 'https://unrelated.test' })).status, 403);
  assert.equal((await post({ method: 'run-shell' }, { 'X-REX-Token': token })).status, 400);
  const reply = await post({ method: 'capabilities' }, { 'X-REX-Token': token, origin: base });
  assert.equal(reply.status, 200); assert.deepEqual(await reply.json(), { ok: true }); assert.equal(reply.headers.get('x-rex-engine-ms'), '1.000');
  const window = await post({ method: 'window' }, { 'X-REX-Token': token });
  assert.equal(window.headers.get('content-type'), 'application/octet-stream'); assert.deepEqual([...new Uint8Array(await window.arrayBuffer())], [1, 2, 3, 4]);
  assert.equal(calls.length, 2);
  assert.equal((await fetch(base + '/app.js')).status, 200);
  const upload = await fetch(base + '/api/upload?batch=unit-test&name=..%2Foutside.bam', { method: 'POST', headers: { 'X-REX-Token': token }, body: 'not a BAM' });
  assert.equal(upload.status, 400);
});

test('no id is used twice in the page, where the code would find another control than the one it means', () => {
  const ids = [...readFileSync(new URL('../public/index.html', import.meta.url), 'utf8').matchAll(/\sid="([^"]+)"/g)].map(match => match[1]);
  assert.ok(ids.length > 100); assert.deepEqual(ids.filter((id, at) => ids.indexOf(id) !== at), []);
});

test('engine replies are framed by their byte counts however the output is chunked', () => {
  for (const size of [1, 7, 1 << 20]) {
    const engine = new NativeEngine('/nonexistent'), settled = [], ids = [1, 2, 3];
    Object.assign(engine, { chunks: [], length: 0, header: null, pump() {} });
    const next = () => { const id = ids.shift(); engine.active = id === undefined ? null : { id, resolve: reply => { settled.push([id, reply.type, [...reply.payload]]); next(); }, reject: error => { settled.push([id, 'error', error.message]); next(); } }; };
    next();
    const reply = (id, type, payload) => Buffer.concat([Buffer.from(JSON.stringify({ id, type, bytes: payload.length, engineMs: 1 }) + '\n'), payload]);
    // A binary payload holds newlines of its own, which must not be read as the end of a header.
    const stream = Buffer.concat([reply(1, 'json', Buffer.from('{}')), Buffer.from(JSON.stringify({ id: 2, error: 'nope' }) + '\n'), reply(3, 'binary', Buffer.from([10, 0, 10]))]);
    for (let at = 0; at < stream.length; at += size) engine.receive(stream.subarray(at, at + size));
    assert.deepEqual(settled, [[1, 'json', [123, 125]], [2, 'error', 'nope'], [3, 'binary', [10, 0, 10]]], `chunks of ${size}`);
  }
});

test('a reply to a request the engine could not read answers the request in flight, so the queue moves on', () => {
  const engine = new NativeEngine('/nonexistent'), settled = [];
  Object.assign(engine, { chunks: [], length: 0, header: null, pump() {} });
  engine.active = { id: 5, resolve: () => settled.push('resolved'), reject: error => settled.push(error.message) };
  engine.receive(Buffer.from(JSON.stringify({ id: null, error: 'Expected a JSON object' }) + '\n'));
  assert.deepEqual(settled, ['Expected a JSON object']);
  assert.equal(engine.active, null);
});

test('Check for Updates reads the newest release from the feed the server was given, and nothing without one', async t => {
  const { compareVersions, newestRelease } = await import('../server.mjs');
  assert.ok(compareVersions('0.3.10', '0.3.9') > 0 && compareVersions('v1.0', '1.0.0') === 0 && compareVersions('1.0-beta.2', '1.0') < 0 && compareVersions('1.0-beta.10', '1.0-beta.9') > 0);
  const appcast = `<?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel><title>REX</title>
    <item><title>0.3.4</title><sparkle:version>0.3.4</sparkle:version><enclosure url="https://example.test/REX-PROD-0.3.4.zip" length="1" type="application/octet-stream"/></item>
    <item><title>0.3.10</title><sparkle:releaseNotesLink>https://example.test/notes</sparkle:releaseNotesLink><enclosure url="https://example.test/REX-PROD-0.3.10.zip" sparkle:shortVersionString="0.3.10" length="1" type="application/octet-stream"/></item>
  </channel></rss>`;
  assert.deepEqual(newestRelease(appcast), { version: '0.3.10', download: 'https://example.test/REX-PROD-0.3.10.zip', notes: 'https://example.test/notes' });
  const { createServer } = await import('node:http');
  const feed = createServer((req, res) => { res.writeHead(200, { 'Content-Type': 'application/rss+xml' }); res.end(appcast); });
  await new Promise(resolve => feed.listen(0, '127.0.0.1', resolve));
  t.after(() => feed.close());
  const engineFactory = () => ({ requestRaw: async () => ({ type: 'json', payload: Buffer.from('{}'), engineMs: 0 }), close() {} });
  const start = async options => {
    const server = await createREXServer({ engineFactory, ...options });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    t.after(() => { server.closeAllConnections(); server.close(); });
    return (path, token = server.rexToken) => fetch(`http://127.0.0.1:${server.address().port}${path}`, { method: 'POST', headers: { 'X-REX-Token': token } });
  };
  const none = await start({ version: '0.3.4', updateFeed: '' });
  assert.deepEqual(await (await none('/api/info')).json(), { version: '0.3.4', updates: false, customGenomes: false, hosted: false });
  assert.equal((await none('/api/info', 'wrong')).status, 401);
  assert.equal((await none('/api/updates')).status, 400, 'no feed, no check, as a desktop build without one');
  const behind = await start({ version: '0.3.4', updateFeed: `http://127.0.0.1:${feed.address().port}/appcast.xml`, customGenomes: true });
  assert.deepEqual(await (await behind('/api/info')).json(), { version: '0.3.4', updates: true, customGenomes: true, hosted: false });
  assert.deepEqual(await (await behind('/api/updates')).json(), { current: '0.3.4', newest: '0.3.10', newer: true, download: 'https://example.test/REX-PROD-0.3.10.zip', notes: 'https://example.test/notes' });
  const current = await start({ version: '0.3.10', updateFeed: `http://127.0.0.1:${feed.address().port}/appcast.xml` });
  assert.equal((await (await current('/api/updates')).json()).newer, false);
  const plain = await start({ version: '0.3.4', updateFeed: 'http://example.test/appcast.xml' });
  assert.equal((await plain('/api/updates')).status, 400, 'a feed elsewhere must be https');
});

test('a window no longer wanted leaves the queue, or is stopped where the engine is reading it', async () => {
  const engine = new NativeEngine('/nonexistent'), written = [];
  Object.assign(engine, { chunks: [], length: 0, header: null, child: { stdin: { write: (line, done) => { written.push(JSON.parse(line)); done?.(); } } } });
  const first = new AbortController(), second = new AbortController();
  const reading = engine.requestRaw({ method: 'window', sourceID: 'a', pane: 'main' }, undefined, first.signal);
  const waiting = engine.requestRaw({ method: 'window', sourceID: 'b', pane: 'main' }, undefined, second.signal);
  assert.equal(written.length, 1, 'the engine reads one request at a time');
  second.abort();
  await assert.rejects(waiting, /^Error: Stopped$/);
  first.abort();
  // A line of its own, under an id no request has, naming the read to stop.
  assert.deepEqual(written[1], { method: 'stop', target: written[0].id, id: 3 });
  engine.receive(Buffer.from(JSON.stringify({ id: written[0].id, error: 'Stopped' }) + '\n'));
  await assert.rejects(reading, /^Error: Stopped$/);
  assert.equal(written.length, 2, 'the window taken from the queue never reached the engine');
});

test('a page that stops waiting for a window stops it', async t => {
  const stopped = [];
  let asked;
  const server = await createREXServer({ engineFactory: () => ({ requestRaw: (input, onProgress, signal) => new Promise((resolve, reject) => {
    asked?.(); signal?.addEventListener('abort', () => { stopped.push(input.method); reject(new Error('Stopped')); });
  }), close() {} }) });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const page = new AbortController(), reached = new Promise(resolve => { asked = resolve; });
  const reply = fetch(`http://127.0.0.1:${server.address().port}/api/rpc`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-REX-Token': server.rexToken },
    body: JSON.stringify({ method: 'window' }), signal: page.signal });
  await reached;
  page.abort();
  await assert.rejects(reply, { name: 'AbortError' });
  for (let tries = 0; tries < 50 && !stopped.length; tries++) await new Promise(resolve => setTimeout(resolve, 10));
  assert.deepEqual(stopped, ['window']);
});

test('what one page has open, an export or a slice asked for by another may not land on', async t => {
  const { post, reached } = await recording(t);
  await post('/api/holds', { page: 'one', turn: 1, files: [{ path: '/data/a.bam', index: '/other/a.bai', id: 's1' }, { path: '/data/calls.vcf' }], names: ['original.bam'] });
  for (const method of ['export', 'slice']) {
    await post('/api/rpc', { method, path: '/data/b.bam', output: '/data/a.bam', protecting: ['/data/b.bam', '/data/calls.vcf'], protectingNames: ['own.bam'] });
    assert.deepEqual(reached(), [['background', method, { path: '/data/b.bam', output: '/data/a.bam', protecting: ['/data/b.bam', '/data/calls.vcf', '/data/a.bam', '/other/a.bai'], protectingNames: ['own.bam', 'original.bam'] }]]);
  }
  await post('/api/rpc', { method: 'open', path: '/data/b.bam' });
  assert.deepEqual(reached(), [['interactive', 'open', { path: '/data/b.bam' }]], 'what writes nothing is passed on as it is');
  // Closed there, it is nobody's.
  await post('/api/holds', { page: 'one', turn: 2, files: [] });
  await post('/api/rpc', { method: 'export', path: '/data/b.bam', output: '/data/a.bam' });
  assert.deepEqual(reached()[0][2], { path: '/data/b.bam', output: '/data/a.bam', protecting: [], protectingNames: [] });
  assert.equal((await post('/api/holds', { files: [] })).status, 400, 'a page says which it is');
});

test('a page that is closed lets go of its files in both engines, and of none that another page has open', async t => {
  const { post, reached } = await recording(t), held = async body => (await (await post('/api/holds', body)).json()).held;
  await held({ page: 'one', turn: 1, files: [{ path: '/data/a.bam', id: 's1' }, { path: '/data/b.bam', index: '/other/b.bai', id: 's2' }, { path: '/data/calls.vcf' }, { path: '/data/shared.bed' }] });
  await held({ page: 'two', turn: 1, files: [{ path: '/data/a.bam', id: 's9' }, { path: '/data/shared.bed' }] });
  assert.deepEqual(reached(), [], 'opening is no reason to close');
  assert.equal(await held({ page: 'one', turn: 5, left: true }), true);
  const both = input => ['interactive', 'background'].map(engine => [engine, 'close', input]);
  // Its views of the BAM go; the BAM's readers stay for the page that has it too.
  assert.deepEqual(reached(), [...both({ path: '/data/a.bam', sourceID: 's1', openElsewhere: true }), ...both({ path: '/data/b.bam', index: '/other/b.bai', sourceID: 's2', openElsewhere: false }),
    ['interactive', 'close-track', { path: '/data/calls.vcf' }]]);
  // Its last word can pass one it said before, which then opens nothing again.
  assert.equal(await held({ page: 'one', turn: 4, files: [{ path: '/data/a.bam', id: 's1' }, { path: '/data/b.bam', id: 's2' }] }), false);
  await post('/api/rpc', { method: 'export', path: '/data/c.bam', output: '/data/b.bam' });
  assert.deepEqual(reached()[0][2].protecting, ['/data/a.bam', '/data/shared.bed']);
});

const digest = file => createHash('sha256').update(readFileSync(file)).digest('hex');
/** The fixture under a name of its own, with its index. */
const copied = (from, to) => { copyFileSync(from, to); copyFileSync(from + '.bai', to + '.bai'); return to; };
async function scratch(t) { const directory = await mkdtemp(path.join(tmpdir(), 'rex-web-server-')); t.after(() => rm(directory, { recursive: true, force: true })); return directory; }

test('a BAM open in one tab is not written over from another, its index neither, whatever is said', { skip: !fixture }, async t => {
  const directory = await scratch(t), a = copied(fixture, path.join(directory, 'a.bam')), b = copied(fixture, path.join(directory, 'b.bam'));
  const post = await serving(t, { enginePath: process.env.REX_ENGINE }), before = [digest(a), digest(a + '.bai')];
  await post('/api/holds', { page: 'one', turn: 1, files: [{ path: a, id: 's1' }] });
  for (const input of [{ method: 'export', format: 'bam', output: a }, { method: 'export', format: 'tsv', output: a + '.bai' }, { method: 'slice', regions: 'chr1:1,001-1,200', output: a }]) {
    const reply = await post('/api/rpc', { path: b, contig: 'chr1', start: 1000, end: 2000, rules: { filter: {} }, replace: true, ...input });
    assert.match((await reply.json()).error, /never writes over|open here/); assert.deepEqual([digest(a), digest(a + '.bai')], before);
  }
  // With that tab closed, the same export goes through.
  await post('/api/holds', { page: 'one', turn: 2, left: true });
  assert.ok((await (await post('/api/rpc', { method: 'export', format: 'bam', output: a, path: b, contig: 'chr1', start: 1000, end: 2000, rules: { filter: {} }, replace: true })).json()).records > 0);
  assert.notEqual(digest(a), before[0]);
});

test('Reload has a BAM that was replaced read anew by what runs in the background, as by the view', { skip: !fixture }, async t => {
  const directory = await scratch(t), bam = path.join(directory, 'rerun.bam'), fewer = path.join(directory, 'fewer.bam');
  execFileSync('samtools', ['view', '-b', '-s', '7.2', '-o', fewer, fixture]); execFileSync('samtools', ['index', fewer]);
  const post = await serving(t, { enginePath: process.env.REX_ENGINE }), ask = async input => (await post('/api/rpc', { path: bam, ...input })).json();
  const depth = async () => (await ask({ method: 'exon-depths', contig: 'chr1', exons: [[1, 2001, 3000]], atLeast: 5, rules: { filter: { hideDuplicates: false } } }))[0].mean;
  copied(fewer, bam);
  const before = await depth();
  // Another run's BAM put in its place, whole at once, as a job that made it again does.
  const fresh = copied(fixture, path.join(directory, 'fresh.bam')); renameSync(fresh + '.bai', bam + '.bai'); renameSync(fresh, bam);
  assert.equal(await depth(), before, 'read as it was until Reload');
  await ask({ method: 'close', sourceID: 's1' });
  const after = await depth();
  assert.ok(after > 3 * before, `${before} before, ${after} after`);
});
