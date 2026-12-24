import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { existsSync } from 'node:fs';
import { mkdir, mkdtemp, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { createREXServer } from '../server.mjs';

// A shared server, with no login: sessions of their own, told apart by tokens, each with its own engines and folder.
// No real data and no network: stand-in engines first, then the synthetic fixture.
const fixture = process.env.REX_WEB_FIXTURE, engine = process.env.REX_ENGINE;

async function listening(options) {
  const server = await createREXServer({ hosted: true, allowedHosts: ['127.0.0.1'], ...options });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  return { server, base: `http://127.0.0.1:${server.address().port}`, stop: () => { server.closeAllConnections(); server.close(); } };
}
const post = (base, where, body = {}, headers = {}) => fetch(base + where, { method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify(body) });
const session = async base => (await (await post(base, '/api/session')).json()).token;
const rpc = (base, token, body) => post(base, '/api/rpc', body, { 'X-REX-Token': token });
const errorOf = async reply => (await reply.json()).error;
/** A request with a Host header of its own choosing, which fetch does not send. */
const withHost = (base, host) => new Promise((resolve, reject) => {
  const request = http.request(base + '/api/session', { method: 'POST', headers: { host } }, response => { response.resume(); resolve(response.statusCode); });
  request.on('error', reject); request.end();
});

test('a shared server gives each person a session of their own and grants nothing of its own', async t => {
  await assert.rejects(createREXServer({ hosted: true }), /host names/, 'it is told the names people reach it by');
  const made = [], calls = [];
  process.env.GOOGLE_APPLICATION_CREDENTIALS = '/the/servers/own/key.json';
  t.after(() => { delete process.env.GOOGLE_APPLICATION_CREDENTIALS; });
  const { server, base, stop } = await listening({ maxSessions: 3, engineFactory: (executable, env) => {
    const engine = { env, closed: false, close() { this.closed = true; },
      requestRaw: async input => { calls.push({ scratch: env.REX_WEB_SCRATCH, method: input.method }); return { type: 'json', payload: Buffer.from('{"ok":true}'), engineMs: 1 }; } };
    made.push(engine); return engine;
  } });
  t.after(stop);
  assert.equal(server.rexToken, null, 'no address with a token is printed');
  const a = await session(base), b = await session(base);
  assert.match(a, /^[0-9a-f]{64}$/); assert.notEqual(a, b);
  assert.equal(made.length, 4, 'two engines a session');
  for (const one of made) {
    assert.equal(one.env.REX_WEB_HOSTED, '1'); assert.equal(one.env.REX_NATIVE_THREADS, 'all');
    assert.equal(one.env.GOOGLE_APPLICATION_CREDENTIALS, undefined, 'the server’s own credentials never reach an engine');
  }
  assert.notEqual(made[0].env.REX_WEB_SCRATCH, made[2].env.REX_WEB_SCRATCH, 'each session has its own folder');
  // Each session's requests go to its own engines, and only a live session's token is taken.
  assert.equal((await rpc(base, a, { method: 'capabilities' })).status, 200);
  assert.equal((await rpc(base, b, { method: 'capabilities' })).status, 200);
  assert.deepEqual(calls.map(call => call.scratch), [made[0].env.REX_WEB_SCRATCH, made[2].env.REX_WEB_SCRATCH]);
  const unknown = await rpc(base, 'f'.repeat(64), { method: 'capabilities' });
  assert.equal(unknown.status, 401); assert.equal((await unknown.json()).ended, true);
  // What a shared server never does, whoever asks.
  assert.equal((await rpc(base, a, { method: 'reveal', path: '/' })).status, 403);
  assert.equal((await post(base, '/api/upload?batch=x&name=a.bam', {}, { 'X-REX-Token': a })).status, 403);
  assert.equal((await post(base, '/api/updates', {}, { 'X-REX-Token': a })).status, 404);
  assert.equal((await post(base, '/api/info', {}, { 'X-REX-Token': a }).then(reply => reply.json())).hosted, true);
  assert.equal(await withHost(base, 'elsewhere.test'), 403, 'only the host names it was given');
  assert.equal((await post(base, '/api/session', {}, { origin: 'https://elsewhere.test' })).status, 403);
  // An export is handed over once, and then it is gone.
  const folder = [...server.rexSessions.values()].find(one => one.token === a).folder;
  await mkdir(path.join(folder, 'exports'), { recursive: true }); await writeFile(path.join(folder, 'exports', 'slice.bam'), 'synthetic');
  const handed = await post(base, '/api/download', { name: '../exports/slice.bam' }, { 'X-REX-Token': a });
  assert.equal(handed.status, 200); assert.equal(await handed.text(), 'synthetic');
  assert.equal(existsSync(path.join(folder, 'exports', 'slice.bam')), false);
  assert.equal((await post(base, '/api/download', { name: 'slice.bam' }, { 'X-REX-Token': b })).status, 404, 'nor is it another session’s');
  // Full, then room again once a session has gone idle; requests that arrive together get no more room than one at a time.
  const together = await Promise.all(Array.from({ length: 10 }, () => post(base, '/api/session')));
  assert.deepEqual(together.map(reply => reply.status).sort(), [200, ...Array(9).fill(503)]);
  const full = await post(base, '/api/session');
  assert.equal(full.status, 503); assert.match(await errorOf(full), /full/);
  for (const one of server.rexSessions.values()) one.seen = 0;
  assert.equal((await post(base, '/api/session')).status, 200);
  assert.equal(made.slice(0, 6).every(one => one.closed), true, 'an idle session’s engines are stopped');
  assert.equal((await rpc(base, a, { method: 'capabilities' })).status, 401);
});

test('what one person has open on a shared server is known to their own session alone', async t => {
  const calls = [];
  const { base, stop } = await listening({ engineFactory: (executable, env) => ({ close() {}, requestRaw: async input => { calls.push([env.REX_WEB_SCRATCH, input]); return { type: 'json', payload: Buffer.from('{}'), engineMs: 0 }; } }) });
  t.after(stop);
  const a = await session(base), b = await session(base), holds = (token, body) => post(base, '/api/holds', { page: 'page', turn: 1, ...body }, { 'X-REX-Token': token });
  await holds(a, { files: [{ path: 'gs://bucket-a/theirs.bam', id: 's1' }], names: ['theirs.bam'] });
  await rpc(base, b, { method: 'export', path: 'gs://bucket-b/own.bam', output: 'out.bam' });
  assert.deepEqual([calls[0][1].protecting, calls[0][1].protectingNames], [[], []]);
  await rpc(base, a, { method: 'export', path: 'gs://bucket-b/own.bam', output: 'out.bam' });
  assert.deepEqual([calls[1][1].protecting, calls[1][1].protectingNames], [['gs://bucket-a/theirs.bam'], ['theirs.bam']]);
  // Nor does one person's page closing let go of the other's files.
  await holds(b, { turn: 2, left: true }); assert.equal(calls.length, 2);
  await holds(a, { turn: 2, left: true }); assert.deepEqual(calls.slice(2).map(([scratch, input]) => [scratch, input.method]), [[calls[1][0], 'close'], [calls[1][0], 'close']]);
  assert.equal((await holds('f'.repeat(64), { files: [] })).status, 401);
});

test('a shared server’s engines read only what the person gives, and twenty sessions work at once', { skip: !fixture || !engine }, async t => {
  const allowed = path.dirname(fixture), outside = await mkdtemp(path.join(tmpdir(), 'rex-outside-'));
  await writeFile(path.join(outside, 'elsewhere.bam'), 'not a BAM');
  t.after(() => rm(outside, { recursive: true, force: true }));
  // The server's reference, as an operator gives it: the fixture's own, so nothing reaches the network.
  const previous = process.env.REX_WEB_REFERENCE; process.env.REX_WEB_REFERENCE = fixture.replace(/\.bam$/, '.fa');
  t.after(() => { if (previous === undefined) delete process.env.REX_WEB_REFERENCE; else process.env.REX_WEB_REFERENCE = previous; });
  const { base, stop } = await listening({ enginePath: engine, allow: [allowed], engineThreads: 2, maxSessions: 30 });
  t.after(stop);
  const a = await session(base);
  const opened = await rpc(base, a, { method: 'open', path: fixture });
  assert.equal(opened.status, 200, await opened.clone().text());
  const refused = async (body, pattern) => {
    const reply = await rpc(base, a, body);
    assert.equal(reply.status, 400); assert.match(await errorOf(reply), pattern);
  };
  await refused({ method: 'open', path: path.join(outside, 'elsewhere.bam') }, /only in the folders it allows/);
  await refused({ method: 'open', path: `${allowed}/../${path.basename(outside)}/elsewhere.bam` }, /only in the folders it allows/);
  await refused({ method: 'open', path: 'http://169.254.169.254/computeMetadata/v1/x.bam' }, /gs:\/\/ addresses/);
  await refused({ method: 'open', path: 'https://intranet.example/x.bam' }, /gs:\/\/ addresses/);
  await refused({ method: 'open', path: 's3://rex-hosted-test-bucket/sample.bam' }, /gs:\/\/ addresses/);
  // A bucket opens with the person's own token or not at all: never gcloud's, which here would be the server's own login.
  await refused({ method: 'open', path: 'gs://rex-hosted-test-bucket/sample.bam' }, /No Google access token/);
  const given = await rpc(base, a, { method: 'credentials', accessToken: 'a-synthetic-token' });
  assert.equal(given.status, 200); assert.deepEqual(await given.json(), { given: true });
  // Programs are the server's: a page cannot choose what runs.
  const before = await (await rpc(base, a, { method: 'capabilities' })).json();
  await rpc(base, a, { method: 'configure', executables: { bwa: '/bin/echo' } });
  assert.deepEqual((await (await rpc(base, a, { method: 'capabilities' })).json()).executables, before.executables);
  // An export goes to the session's folder whatever name or folder is asked for, and comes down once.
  const written = await rpc(base, a, { method: 'slice', path: fixture, contig: 'chr1', start: 1000, end: 2000, regions: '', output: '/etc/rex-should-not-be-here.bam' });
  assert.equal(written.status, 200, await written.clone().text());
  const output = (await written.json()).output;
  assert.ok(!output.startsWith('/etc/') && output.endsWith('/rex-should-not-be-here.bam'));
  const bam = await post(base, '/api/download', { name: path.basename(output) }, { 'X-REX-Token': a });
  assert.equal(bam.status, 200); assert.deepEqual([...new Uint8Array(await bam.arrayBuffer()).slice(0, 2)], [0x1f, 0x8b], 'a BGZF BAM');
  // Twenty people at once, each with their own engines, opening and drawing a window.
  const tokens = await Promise.all(Array.from({ length: 20 }, () => session(base)));
  const started = performance.now();
  const replies = await Promise.all(tokens.map(async (token, index) => {
    const open = await rpc(base, token, { method: 'open', path: fixture });
    const window = await rpc(base, token, { method: 'window', path: fixture, sourceID: `s${index}`, pane: 'main', contig: 'chr1', start: 1000 + index * 50, end: 4000 + index * 50, width: 1200, rowFrom: 0, rows: 200 });
    return [open.status, window.status, window.headers.get('content-type')];
  }));
  assert.deepEqual(replies, tokens.map(() => [200, 200, 'application/octet-stream']));
  t.diagnostic(`twenty sessions opened the fixture and drew a window in ${Math.round(performance.now() - started)} ms`);
});

test('a tunnel script shares a Google token under a one-time code, held for the browser that trades it', async t => {
  const given = [];
  const { base, stop } = await listening({ engineFactory: (executable, env) => ({ env, close() {},
    requestRaw: async input => {
      if (input.method === 'credentials') given.push(input.accessToken);
      return { type: 'json', payload: Buffer.from('{"given":true}'), engineMs: 1 };
    } }) });
  t.after(stop);
  const made = 'ya29.made-up-token-for-this-test-only';
  assert.equal((await post(base, '/api/token-claim', { accessToken: 'not a token' })).status, 400);
  const { code } = await (await post(base, '/api/token-claim', { accessToken: made })).json();
  assert.match(code, /^[A-Za-z0-9_-]{20,}$/);
  const trade = (token, body, cookie) => post(base, '/api/browser-token', body, { 'X-REX-Token': token, ...(cookie ? { Cookie: cookie } : {}) });
  assert.equal((await trade('no-such-session', { claim: code })).status, 401, 'only a session trades it');
  const traded = await trade(await session(base), { claim: code }), setCookie = traded.headers.get('set-cookie') ?? '';
  const cookie = setCookie.split(';')[0], reply = await traded.json();
  assert.match(cookie, /^rex-browser=[A-Za-z0-9_-]{40,}$/, 'the cookie holds a random id, not the token');
  assert.match(setCookie, /HttpOnly/); assert.match(setCookie, /SameSite=Strict/);
  assert.equal(reply.given, true); assert.equal(reply.claimed, true);
  assert.deepEqual(given, [made, made], 'both of the session\'s engines take it');
  assert.deepEqual(await (await trade(await session(base), { claim: code })).json(), { given: false, claimed: false }, 'a code is good once');
  const again = await (await trade(await session(base), {}, cookie)).json();
  assert.equal(again.given, true, 'another session in the same browser takes it'); assert.equal(again.claimed, false);
  assert.equal(given.length, 4);
  assert.equal((await (await trade(await session(base), {})).json()).given, false, 'a browser without the cookie gets nothing');
  const forgot = await trade(await session(base), { forget: true }, cookie);
  assert.match(forgot.headers.get('set-cookie') ?? '', /Max-Age=0/);
  assert.equal((await (await trade(await session(base), {}, cookie)).json()).given, false, 'forgotten for the browser');
});

test('a tunnel script that asks to renew the token hands over fresh ones for as long as it goes on, which the browser’s sessions take', async t => {
  t.mock.timers.enable({ apis: ['Date'], now: Date.now() });
  const given = [];
  const { base, stop } = await listening({ idleMinutes: 24 * 60, engineFactory: (executable, env) => ({ env, close() {},
    requestRaw: async input => {
      if (input.method === 'credentials') given.push(input.accessToken);
      return { type: 'json', payload: Buffer.from('{"given":true}'), engineMs: 1 };
    } }) });
  t.after(stop);
  const made = 'ya29.made-up-token-for-this-test-only', fresh = 'ya29.made-up-fresh-token-for-this-test-only';
  const trade = (token, body, cookie) => post(base, '/api/browser-token', body, { 'X-REX-Token': token, ...(cookie ? { Cookie: cookie } : {}) });
  const renewal = (renew, accessToken = fresh) => post(base, '/api/token-renew', { renew, accessToken });
  assert.equal((await (await post(base, '/api/token-claim', { accessToken: made })).json()).renew, undefined, 'only a script that asks gets a secret');
  const { code, renew } = await (await post(base, '/api/token-claim', { accessToken: made, renews: true })).json();
  assert.match(renew, /^[A-Za-z0-9_-]{40,}$/);
  assert.equal((await renewal(renew)).status, 410, 'nothing to renew before a browser trades the code');
  const first = await session(base), traded = await trade(first, { claim: code }), setCookie = traded.headers.get('set-cookie') ?? '';
  const cookie = setCookie.split(';')[0], reply = await traded.json();
  assert.match(setCookie, /Max-Age=2592000\b/, 'the browser keeps its id for as long as the renewals may go on');
  assert.equal(reply.renews, true);
  given.length = 0;
  assert.equal((await renewal('not-the-secret')).status, 410);
  assert.equal((await renewal(renew, 'not a token')).status, 400);
  t.mock.timers.tick(45 * 60_000);
  assert.equal((await renewal(renew)).status, 200);
  assert.deepEqual(given, [fresh, fresh], 'the open session’s engines take the fresh token');
  given.length = 0;
  t.mock.timers.tick(54 * 60_000);
  const later = await session(base);
  assert.equal((await (await trade(later, {}, cookie)).json()).given, true, 'held for 55 minutes from the renewal, not from the trade');
  assert.deepEqual(given, [fresh, fresh]);
  await rpc(base, first, { method: 'credentials', accessToken: 'ya29.made-up-pasted-token-for-this-test' });
  given.length = 0;
  t.mock.timers.tick(14 * 3600_000);
  assert.equal((await (await trade(await session(base), {}, cookie)).json()).given, false, 'a token not renewed in time is not given');
  given.length = 0;
  assert.equal((await renewal(renew)).status, 200, 'a renewal that comes late, after a Mac has slept the night, still finds the hold');
  assert.deepEqual(given, [fresh, fresh], 'a session given a token of its own keeps it: only the later one takes the fresh token');
  t.mock.timers.tick(5 * 3600_000);
  assert.equal((await renewal(renew)).status, 200, 'the renewals go on past eight hours from the trade');
  t.mock.timers.tick(24 * 3600_000);
  assert.equal((await renewal(renew)).status, 410, 'a day without a renewal ends them');
  const { code: again, renew: secret } = await (await post(base, '/api/token-claim', { accessToken: made, renews: true })).json();
  const held = (await trade(await session(base), { claim: again })).headers.get('set-cookie').split(';')[0];
  await trade(await session(base), { forget: true }, held);
  assert.equal((await renewal(secret)).status, 410, 'Forget ends them too');
});
