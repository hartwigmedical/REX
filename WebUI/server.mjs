import http from 'node:http';
import { spawn, execFile } from 'node:child_process';
import { randomBytes, timingSafeEqual } from 'node:crypto';
import { createReadStream, createWriteStream, existsSync, rmSync } from 'node:fs';
import { stat, mkdtemp, mkdir, chmod } from 'node:fs/promises';
import { pipeline } from 'node:stream/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.dirname(fileURLToPath(import.meta.url));
const methods = new Set(['capabilities', 'open', 'close', 'locus', 'unmapped-mates', 'coverage-view', 'structural-variants', 'fusions', 'fusion-support', 'counts', 'read-names', 'gene', 'gene-suggestions', 'gene-card', 'window', 'read', 'mate', 'trace', 'nameindex', 'coverage', 'reference',
  'track', 'close-track', 'table', 'feature-row', 'genes', 'align', 'build-index', 'tars', 'slice', 'export', 'export-preview', 'export-tags', 'realign', 'realign-read', 'tag-rules', 'cover', 'realign-references', 'exon-depths', 'names', 'name-indexes', 'delete-name-indexes', 'configure', 'reveal', 'load-genome', 'multimap', 'homology', 'aggregate', 'credentials', 'in-view', 'pick-index', 'aligner-indexes', 'delete-aligner-index', 'view-picks', 'unaligned']);
const jobs = new Set(['align', 'build-index', 'tars', 'slice', 'export', 'export-tags', 'nameindex', 'realign', 'realign-read', 'exon-depths', 'multimap', 'aggregate', 'unaligned']);
/** Methods both engines take: the background one runs jobs under what they set, and reads a BAM through readers of its own. */
const shared = new Set(['configure', 'load-genome', 'credentials', 'close']);
/** What writes a file of the person's choosing, refused over any file a page has open. */
const writers = new Set(['slice', 'export']);
/** Pages whose open files are kept in mind at most, so one that never says it went cannot add to them for ever. */
const keptPages = 500;
/** Each request under way by the page's name for it, with its session and the step its engine last said it is on. */
const waits = new Map();
/** What a shared server never passes to an engine, which refuses them too. */
const hostedRefused = new Set(['reveal', 'build-index', 'delete-name-indexes', 'pick-index', 'aligner-indexes', 'delete-aligner-index']);
/** What a shared server keeps from its engines' environment: credentials of its own, which no session may read with. */
const withoutOwnCredentials = env => Object.fromEntries(Object.entries(env).filter(([key]) =>
  !/^(GOOGLE_APPLICATION_CREDENTIALS|GCS_OAUTH_TOKEN|CLOUDSDK_|AWS_|HTS_AUTH_LOCATION)/.test(key)));

/** One `rex web-engine` process. Each reply is a JSON header line, then `bytes` bytes of JSON or binary columns. */
export class NativeEngine {
  constructor(executable, { env = process.env } = {}) { this.environment = { ...env }; this.executable = executable; this.queue = []; this.nextID = 0; this.closed = false; }
  start() {
    if (this.child) return;
    if (!existsSync(this.executable)) throw new Error('Build the engine first: swift build -c release --product rex');
    const child = this.child = spawn(this.executable, ['web-engine'], { stdio: ['pipe', 'pipe', 'pipe'], shell: false, env: this.environment });
    this.lastError = ''; this.chunks = []; this.length = 0; this.header = null;
    child.stderr.on('data', chunk => { this.lastError = (this.lastError + chunk.toString()).slice(-2000); });
    child.stdout.on('data', chunk => this.receive(chunk));
    child.once('error', error => { if (this.child === child) this.child = null; this.fail(error); });
    child.once('exit', () => { this.child = null; this.fail(new Error('REX engine exited; restart the web server')); });
  }
  /** Chunks are joined once a reply is whole, so a large window is copied once. */
  receive(chunk) {
    this.chunks.push(chunk); this.length += chunk.length;
    for (;;) {
      if (!this.header) {
        const joined = this.chunks.length === 1 ? this.chunks[0] : Buffer.concat(this.chunks, this.length);
        const newline = joined.indexOf(10);
        if (newline < 0) { this.chunks = [joined]; return; }
        const rest = joined.subarray(newline + 1);
        this.chunks = rest.length ? [rest] : []; this.length = rest.length;
        try { this.header = JSON.parse(joined.subarray(0, newline).toString('utf8')); } catch { this.fail(new Error('Invalid engine response')); continue; }
      }
      const size = this.header.bytes ?? 0;
      if (this.length < size) return;
      const joined = this.chunks.length === 1 ? this.chunks[0] : Buffer.concat(this.chunks, this.length);
      const payload = joined.subarray(0, size), rest = joined.subarray(size);
      this.chunks = rest.length ? [rest] : []; this.length = rest.length;
      const header = this.header; this.header = null;
      // What the request under way is doing, said between its start and its reply, for the page to show while it waits.
      if (header.progress !== undefined) { if (this.active && this.active.id === header.id) this.active.onProgress?.(header.progress); continue; }
      // The engine answers one request at a time, so a reply without an id, to a request it could not read,
      // is the active one's; a reply to nothing in flight is dropped rather than failing every queued request.
      if (header.id !== null && this.active?.id !== header.id) continue;
      if (!this.active) continue;
      const item = this.active; this.active = null;
      header.error ? item.reject(new Error(header.error)) : item.resolve({ type: header.type, payload, engineMs: header.engineMs });
      this.pump();
      if (!this.length) return;
    }
  }
  /**
   * The reply as it came: `type` json or binary, and its bytes; each step the engine says it is on goes to `onProgress`.
   * A window `signal` aborts, as when its page stops waiting for it, is taken from the queue, or stopped where the engine
   * is reading it.
   */
  requestRaw(input, onProgress, signal) {
    return new Promise((resolve, reject) => {
      if (this.closed) return reject(new Error('Engine is closed'));
      const item = { id: ++this.nextID, input, resolve, reject, onProgress };
      // Panning can replace an unstarted window, so stale work cannot pile up.
      if (input.method === 'window') {
        const key = `${input.sourceID ?? input.path}:${input.pane ?? 'main'}`;
        const replaced = this.queue.findIndex(x => x.key === key);
        if (replaced >= 0) this.queue.splice(replaced, 1)[0].reject(new Error('Superseded window'));
        item.key = key;
        if (signal?.aborted) return reject(new Error('Stopped'));
        signal?.addEventListener('abort', () => this.stop(item), { once: true });
      }
      this.queue.push(item); this.pump();
    });
  }
  /**
   * A request no longer wanted: out of the queue, or, under way, a stop line, which the engine takes while it reads and
   * answers with the request's own error. The line has an id of its own, so an engine that knows no stop answers it
   * with an error nothing waits for.
   */
  stop(item) {
    const waiting = this.queue.indexOf(item);
    if (waiting >= 0) { this.queue.splice(waiting, 1); item.reject(new Error('Stopped')); return; }
    if (this.active === item && this.child) this.child.stdin.write(JSON.stringify({ method: 'stop', target: item.id, id: ++this.nextID }) + '\n', () => {});
  }
  /** The reply with JSON parsed; binary columns stay a Buffer. */
  async request(input) {
    const reply = await this.requestRaw(input);
    return { result: reply.type === 'binary' ? reply.payload : JSON.parse(reply.payload.toString('utf8')), engineMs: reply.engineMs };
  }
  pump() {
    if (this.active || !this.queue.length || this.closed) return;
    try { this.start(); } catch (error) { return this.fail(error); }
    const item = this.active = this.queue.shift();
    this.child.stdin.write(JSON.stringify({ ...item.input, id: item.id }) + '\n', error => { if (error) this.fail(error); });
  }
  fail(error) {
    if (this.active) this.active.reject(error);
    this.active = null; this.header = null; this.chunks = []; this.length = 0;
    for (const item of this.queue.splice(0)) item.reject(error);
  }
  /** Ending its input lets the engine finish and remove its token files; it is killed only if it does not. */
  close() {
    this.closed = true; this.fail(new Error('Engine stopped'));
    const child = this.child; if (!child) return;
    child.stdin.end();
    setTimeout(() => { if (child.exitCode === null) child.kill('SIGTERM'); }, 1500).unref();
  }
}

function json(res, status, value) {
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
  res.end(JSON.stringify(value));
}
/** The random id a browser's held Google token is kept under, from its cookie. */
const browserOf = req => /(?:^|;\s*)rex-browser=([A-Za-z0-9_-]{20,})/.exec(String(req.headers.cookie ?? ''))?.[1] ?? null;
const same = (value, token) => { const a = Buffer.from(String(value ?? '')), b = Buffer.from(token); return a.length === b.length && timingSafeEqual(a, b); };
async function readJSON(req) {
  const parts = []; let size = 0;
  for await (const part of req) {
    size += part.length;
    if (size > 1024 * 1024) throw new Error('Request exceeds 1 MiB');
    parts.push(part);
  }
  return JSON.parse(Buffer.concat(parts).toString('utf8'));
}

/**
 * Keeps what a page has open in mind: its files, each with its index and, for a BAM, the id the page asks for it under, and
 * the names of the originals of copies chosen in the browser. A page that has gone has its files let go in both engines,
 * the readers of one another page has open kept. `turn` counts what a page says, so an older word that comes late, as its
 * last one may pass others on the way, is not taken. Whether the word was taken.
 */
export function keepHolds(engines, { page, turn = 0, left = false, files = [], names = [] }) {
  const { holds } = engines, known = holds.get(page), text = value => typeof value === 'string' && value ? value : undefined;
  if (known && known.turn >= turn) return false;
  const kept = left || !Array.isArray(files) ? [] : files.filter(file => text(file?.path)).map(file => ({ path: file.path, index: text(file.index), id: text(file.id) }));
  holds.delete(page); holds.set(page, { turn, files: kept, names: left || !Array.isArray(names) ? [] : names.filter(text) });
  if (left) for (const file of known?.files ?? []) {
    const openElsewhere = [...holds.values()].some(hold => hold.files.some(other => other.path === file.path));
    const letGo = file.id ? { method: 'close', path: file.path, ...(file.index ? { index: file.index } : {}), sourceID: file.id, openElsewhere } : openElsewhere ? null : { method: 'close-track', path: file.path };
    // A BAM is read by both engines, each through readers of its own; a track by the first alone.
    if (letGo) for (const engine of file.id ? [engines.interactive, engines.background] : [engines.interactive]) engine.requestRaw(letGo).catch(() => {});
  }
  // Pages that have gone, or have nothing open, are forgotten first: forgetting one that is open would leave its files unguarded.
  while (holds.size > keptPages) holds.delete([...holds].find(([, hold]) => !hold.files.length)?.[0] ?? holds.keys().next().value);
  return true;
}

/** Release numbers compared part by part, a pre-release before its release: 0.3.10 after 0.3.9, 1.0-beta.2 before 1.0. */
export function compareVersions(a, b) {
  const split = value => { const [main, pre] = String(value).replace(/^v/i, '').split('-', 2); return { parts: main.split('.').map(part => Number.parseInt(part, 10) || 0), pre }; };
  const x = split(a), y = split(b);
  for (let i = 0; i < Math.max(x.parts.length, y.parts.length); i++) { const d = (x.parts[i] ?? 0) - (y.parts[i] ?? 0); if (d) return Math.sign(d); }
  if (x.pre === y.pre) return 0;
  if (!x.pre) return 1;
  if (!y.pre) return -1;
  return x.pre.localeCompare(y.pre, 'en', { numeric: true });
}

/** The newest release a Sparkle appcast lists: its version, the archive to download and its notes. */
export function newestRelease(xml) {
  const tag = (item, name) => item.match(new RegExp(`<${name}[^>]*>([^<]*)</${name}>`))?.[1]?.trim();
  const attribute = (element, name) => element?.match(new RegExp(`\\b${name}="([^"]*)"`))?.[1];
  const items = [...String(xml).matchAll(/<item\b[\s\S]*?<\/item>/g)].map(([item]) => {
    const enclosure = item.match(/<enclosure\b[^>]*>/)?.[0];
    return { version: tag(item, 'sparkle:shortVersionString') ?? tag(item, 'sparkle:version') ?? attribute(enclosure, 'sparkle:shortVersionString') ?? attribute(enclosure, 'sparkle:version') ?? tag(item, 'title'),
      download: attribute(enclosure, 'url') ?? null, notes: tag(item, 'sparkle:releaseNotesLink') ?? null };
  }).filter(item => item.version);
  return items.sort((a, b) => compareVersions(b.version, a.version))[0] ?? null;
}

/**
 * The page is served to anyone on this machine, but the engine only to a page that sends `server.rexToken`, which the
 * server prints in its address and the macOS wrapper reads. The page keeps it for its own origin, port included, and
 * sends it as a header, so another local user cannot read files through the engine, and a second server on another
 * port neither replaces it nor receives it.
 *
 * A shared server, `hosted`, serves many people with no login, which holds because it grants nobody anything: each
 * person's session has engines of its own that read buckets only with the Google token that person gives, https only
 * from Google's storage, and the server's own disk only under `allow`, folders of shared resources such as a reference,
 * never patient data. A session is an unguessable token the page asks for and keeps per tab; it has its own folder for
 * exports and read-name indexes, and ends after `idleMinutes` without a request, its engines, token and folder with it.
 */
export async function createREXServer({ enginePath = process.env.REX_ENGINE ?? path.resolve(root, '../.build/release/rex'),
  customGenomes = process.env.REX_WEB_CUSTOM_GENOMES === '1', updateFeed = process.env.REX_UPDATE_FEED ?? '', version = process.env.REX_VERSION ?? '',
  hosted = false, allowedHosts = [], allow = [], maxSessions = 40, idleMinutes = 30, engineThreads = 'all',
  engineFactory = (executable, env) => new NativeEngine(executable, { env }) } = {}) {
  if (hosted && !allowedHosts.length) throw new Error('A shared server needs the host names people reach it by: --allowed-host');
  const token = randomBytes(32).toString('hex');
  const engineEnvironment = (extra = {}) => ({ ...(hosted ? withoutOwnCredentials(process.env) : process.env),
    REX_WEB_CUSTOM_GENOMES: customGenomes || hosted ? '1' : '0', ...extra });
  // On a shared server every session has engines of its own; these two serve only a server on one person's Mac.
  const interactive = hosted ? null : engineFactory(enginePath, engineEnvironment()), background = hosted ? null : engineFactory(enginePath, engineEnvironment());
  // What each page has open, by the page's own name: here for the pages of one person's Mac, and in each session of a shared
  // server for its own, so nothing one person opens is known to another.
  const local = { interactive, background, holds: new Map() };
  const sessions = new Map(), scratchRoot = hosted ? await mkdtemp(path.join(tmpdir(), 'rex-hosted-')) : null;
  // A Google token a tunnel script shares: by the one-time code it opens REX with, for two minutes; then, once a page has
  // traded the code, as held for that browser, by its cookie's random id, for under an hour, which a token lasts. Every
  // session that browser opens takes it, so a link's tab reads its BAMs without a paste. A script that asks
  // to renew it gets a secret of its own, by which it hands over a fresh token before each runs out, for as long as its
  // window is open, and the browser's open sessions take the fresh one too. In memory alone, and never logged.
  const claims = new Map(), browsers = new Map();
  let opening = 0;
  if (scratchRoot) await chmod(scratchRoot, 0o700);
  const openSession = async () => {
    const folder = await mkdtemp(path.join(scratchRoot, 's-'));
    await mkdir(path.join(folder, 'tmp'), { mode: 0o700 });
    const env = { REX_WEB_HOSTED: '1', REX_WEB_SCRATCH: folder, TMPDIR: path.join(folder, 'tmp'), REX_WEB_ALLOW: allow.join(':'),
      REX_NATIVE_THREADS: String(engineThreads) };
    const session = { token: randomBytes(32).toString('hex'), folder, seen: Date.now(), browser: null, holds: new Map(),
      interactive: engineFactory(enginePath, engineEnvironment(env)), background: engineFactory(enginePath, engineEnvironment(env)) };
    sessions.set(session.token, session);
    return session;
  };
  const closeSession = session => {
    sessions.delete(session.token); session.interactive.close(); session.background.close();
    // After the engines have had their moment to remove their own token files.
    setTimeout(() => rmSync(session.folder, { recursive: true, force: true }), 2000).unref();
  };
  const reap = () => {
    const now = Date.now();
    for (const session of sessions.values()) if (now - session.seen > idleMinutes * 60_000) closeSession(session);
    for (const [code, claim] of claims) if (claim.expires <= now) claims.delete(code);
    // A renewed hold outlasts each token in it by a day, so a renewal that comes late, after a Mac has slept the night,
    // still finds it.
    for (const [id, held] of browsers) if (held.until <= now) browsers.delete(id);
  };
  const reaper = hosted ? setInterval(reap, 60_000) : null;
  reaper?.unref();
  // This copy's release, as build.sh names one: the newest v tag behind it.
  if (!version) version = await new Promise(resolve => execFile('git', ['describe', '--tags', '--abbrev=0', '--match', 'v[0-9]*'], { cwd: root, timeout: 5000 },
    (error, stdout) => resolve(error ? '' : stdout.trim().replace(/^v/, ''))));
  const uploadRoot = await mkdtemp(path.join(tmpdir(), 'rex-web-'));
  await chmod(uploadRoot, 0o700);
  const publicRoot = path.resolve(root, 'public'), buildRoot = path.resolve(root, 'build');
  const server = http.createServer(async (req, res) => {
    try {
      const host = req.headers.host ?? '';
      if (hosted ? !allowedHosts.includes(host.replace(/:\d+$/, '').toLowerCase()) : !/^(127\.0\.0\.1|localhost):\d+$/.test(host)) {
        return json(res, 403, { error: hosted ? 'Unknown host' : 'Local connections only' });
      }
      const url = new URL(req.url, `http://${host}`);
      res.setHeader('X-Content-Type-Options', 'nosniff');
      res.setHeader('Referrer-Policy', 'no-referrer');
      res.setHeader('Content-Security-Policy', "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; frame-ancestors 'none'; base-uri 'none'");
      if (url.pathname.startsWith('/api/')) {
        const origin = req.headers.origin;
        // Behind https, a shared server's page comes from an https origin; what matters is that it is this host.
        const foreign = origin && (hosted ? (() => { try { return new URL(origin).host !== host; } catch { return true; } })() : origin !== `http://${host}`);
        if (foreign) return json(res, 403, { error: 'Origin rejected' });
        if (hosted && req.method !== 'POST') return json(res, 405, { error: 'Use POST' });
        if (hosted && url.pathname === '/api/session') {
          reap();
          // Counted with those still being opened: requests that arrive together would all find room before any had taken it.
          if (sessions.size + opening >= maxSessions) return json(res, 503, { error: `This REX server is full, with ${sessions.size} sessions open: try again in a few minutes` });
          opening++;
          try { return json(res, 200, { token: (await openSession()).token, idleMinutes }); } finally { opening--; }
        }
        // A tunnel script's Share step: the token gcloud printed, kept under a one-time code for the page it opens to trade.
        if (hosted && url.pathname === '/api/token-claim') {
          const asked = await readJSON(req), accessToken = typeof asked?.accessToken === 'string' ? asked.accessToken.trim() : '';
          if (!/^[A-Za-z0-9._~+/=-]{20,4096}$/.test(accessToken)) return json(res, 400, { error: 'Send an access token, as gcloud auth print-access-token prints it' });
          reap();
          if (claims.size >= 200) return json(res, 503, { error: 'Too many tokens are waiting to be taken: try again in two minutes' });
          const code = randomBytes(24).toString('base64url'), renew = asked.renews === true ? randomBytes(32).toString('base64url') : null;
          claims.set(code, { accessToken, renew, expires: Date.now() + 120_000 });
          return json(res, 200, { code, seconds: 120, ...(renew ? { renew } : {}) });
        }
        // The same script, before the token runs out: a fresh one for the browser that traded its code, by the secret its
        // claim gave, which that browser's open sessions take as well.
        if (hosted && url.pathname === '/api/token-renew') {
          const asked = await readJSON(req), accessToken = typeof asked?.accessToken === 'string' ? asked.accessToken.trim() : '', now = Date.now();
          if (!/^[A-Za-z0-9._~+/=-]{20,4096}$/.test(accessToken)) return json(res, 400, { error: 'Send an access token, as gcloud prints it' });
          const [id, held] = [...browsers].find(([, value]) => value.renew && same(asked.renew, value.renew)) ?? [];
          if (!held || held.until <= now) return json(res, 410, { error: 'REX holds no token of yours to renew: share it again' });
          Object.assign(held, { accessToken, at: now, expires: now + 55 * 60_000, until: now + 24 * 3600_000 });
          const open = [...sessions.values()].filter(session => session.browser === id);
          await Promise.all(open.flatMap(session => [session.interactive, session.background])
            .map(engine => engine.requestRaw({ method: 'credentials', accessToken }).catch(() => {})));
          return json(res, 200, { renewed: true, until: held.until });
        }
        const session = hosted ? sessions.get(String(req.headers['x-rex-token'] ?? '')) : null;
        if (hosted ? !session : !same(req.headers['x-rex-token'], token)) {
          return json(res, 401, hosted ? { error: 'This session has ended: reload the page to start another', ended: true } : { error: 'Open REX at the address the server printed' });
        }
        if (req.method !== 'POST') return json(res, 405, { error: 'Use POST' });
        if (session) session.seen = Date.now();
        const engines = session ?? local;
        // The token held for this browser, given to this session's engines: a claim's code traded for it first, when the
        // page brings one; or let go, with its cookie, when the person forgets their token.
        if (session && url.pathname === '/api/browser-token') {
          const asked = await readJSON(req) ?? {}, now = Date.now();
          let id = browserOf(req), claimed = false;
          if (asked.forget) {
            if (id) browsers.delete(id);
            res.setHeader('Set-Cookie', 'rex-browser=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0');
            return json(res, 200, { given: false });
          }
          if (typeof asked.claim === 'string') {
            const claim = claims.get(asked.claim); claims.delete(asked.claim);
            if (claim && claim.expires > now) {
              if (!id || !browsers.has(id)) id = randomBytes(32).toString('base64url');
              const expires = now + 55 * 60_000, until = claim.renew ? now + 24 * 3600_000 : expires;
              browsers.set(id, { accessToken: claim.accessToken, renew: claim.renew, at: now, expires, until });
              // Renewals go on for as long as the script's window is open: the cookie carries the id alone, which nothing
              // is held under once they stop, so it may outlast any window.
              res.setHeader('Set-Cookie', `rex-browser=${id}; Path=/; HttpOnly; SameSite=Strict; Max-Age=${claim.renew ? 30 * 86_400 : 55 * 60}`);
              claimed = true;
            }
          }
          const held = id ? browsers.get(id) : undefined;
          if (!held || held.expires <= now) return json(res, 200, { given: false, claimed });
          session.browser = id;
          await Promise.all([session.interactive, session.background].map(engine => engine.requestRaw({ method: 'credentials', accessToken: held.accessToken })));
          return json(res, 200, { given: true, claimed, at: held.at, ...(held.renew ? { renews: true } : {}) });
        }
        if (url.pathname === '/api/upload') {
          if (hosted) return json(res, 403, { error: 'A shared REX server opens files by gs:// or https address; it takes no uploads' });
          const batch = url.searchParams.get('batch'), name = url.searchParams.get('name');
          if (!/^[a-zA-Z0-9-]{1,80}$/.test(batch ?? '') || !name || name !== path.basename(name) || name === '.' || name === '..') {
            return json(res, 400, { error: 'Invalid upload name' });
          }
          const directory = path.join(uploadRoot, batch);
          await mkdir(directory, { recursive: true, mode: 0o700 });
          const destination = path.join(directory, name);
          await pipeline(req, createWriteStream(destination, { flags: 'wx', mode: 0o600 }));
          return json(res, 200, { path: destination });
        }
        if (url.pathname === '/api/info') return json(res, 200, { version: version || null, updates: !hosted && !!updateFeed, customGenomes: customGenomes || hosted, hosted });
        if (hosted && url.pathname === '/api/download') {
          // An export, handed over once and then gone: what a session writes does not wait on a shared server.
          const name = path.basename(String((await readJSON(req))?.name ?? '')), file = path.join(session.folder, 'exports', name);
          if (!name || name === '.' || name === '..' || !existsSync(file)) return json(res, 404, { error: 'That export is not here any more' });
          res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': (await stat(file)).size, 'Cache-Control': 'no-store',
            'Content-Disposition': `attachment; filename="${name.replace(/[^\w.-]/g, '_')}"` });
          // Gone from the folder as soon as it is open to send, so a download cut short leaves nothing behind either.
          const sending = createReadStream(file);
          sending.once('open', () => rmSync(file, { force: true }));
          await pipeline(sending, res);
          return;
        }
        if (url.pathname === '/api/updates') {
          if (hosted) return json(res, 404, { error: 'A shared REX server does not check for updates' });
          // Check for Updates, as desktop REX's Sparkle checks: the release feed this server was started with, and nothing else.
          if (!updateFeed) return json(res, 400, { error: 'This copy names no update feed: start the server with REX_UPDATE_FEED set' });
          const feed = new URL(updateFeed);
          if (feed.protocol !== 'https:' && !(feed.protocol === 'http:' && ['127.0.0.1', 'localhost'].includes(feed.hostname))) return json(res, 400, { error: 'The update feed must be an https address' });
          const reply = await fetch(feed, { signal: AbortSignal.timeout(10_000), headers: { Accept: 'application/rss+xml, application/xml, text/xml' } });
          if (!reply.ok) return json(res, 502, { error: `The update feed answered ${reply.status}` });
          const text = await reply.text();
          if (text.length > 2 * 1024 * 1024) return json(res, 502, { error: 'The update feed is too large to be one' });
          const newest = newestRelease(text);
          if (!newest) return json(res, 502, { error: 'The update feed lists no release' });
          return json(res, 200, { current: version || null, newest: newest.version, newer: !version || compareVersions(newest.version, version) > 0, download: newest.download, notes: newest.notes });
        }
        // The step each request the page names is on, for the page to say what REX is doing while it waits.
        if (url.pathname === '/api/waits') {
          const asked = await readJSON(req), lines = {};
          for (const key of Array.isArray(asked?.keys) ? asked.keys.slice(0, 64) : []) {
            const wait = waits.get(key);
            if (wait && wait.session === session && wait.line) lines[key] = wait.line;
          }
          return json(res, 200, lines);
        }
        // The files a page has open, said each time they change, and that it has gone, when it is closed: no page knows another's.
        if (url.pathname === '/api/holds') {
          const asked = await readJSON(req);
          if (typeof asked?.page !== 'string' || !/^[A-Za-z0-9-]{1,64}$/.test(asked.page)) return json(res, 400, { error: 'Say which page has them open' });
          return json(res, 200, { held: keepHolds(engines, asked) });
        }
        if (url.pathname !== '/api/rpc') return json(res, 404, { error: 'Unknown endpoint' });
        const input = await readJSON(req);
        if (!input || !methods.has(input.method)) return json(res, 400, { error: 'Unknown engine method' });
        if (hosted && hostedRefused.has(input.method)) return json(res, 403, { error: 'A shared REX server does not do that' });
        // A page knows its own files alone, so what the others have open is added here.
        if (writers.has(input.method)) {
          const open = [...engines.holds.values()], given = list => Array.isArray(list) ? list : [];
          input.protecting = [...new Set([...given(input.protecting), ...open.flatMap(hold => hold.files.flatMap(file => [file.path, file.index]))])].filter(path => typeof path === 'string');
          input.protectingNames = [...new Set([...given(input.protectingNames), ...open.flatMap(hold => hold.names)])];
        }
        const started = performance.now();
        // The page's name for the request, under which its steps wait to be asked for: its session's alone.
        const wait = typeof input.wait === 'string' && /^[A-Za-z0-9-]{1,64}$/.test(input.wait) ? input.wait : null; delete input.wait;
        // Settings, a loaded genome and a Google token reach both engines: the background one runs the aligners they
        // choose and the jobs that read buckets, and takes them once any job under way there is done, without the page
        // waiting on it.
        if (shared.has(input.method)) engines.background.requestRaw(input).catch(() => {});
        // A token the person gives a session, or takes back, is theirs: no renewal of the browser's replaces it.
        if (session && input.method === 'credentials') session.browser = null;
        if (wait) waits.set(wait, { session, line: '' });
        // A page that stops waiting, as it does for a read of a view it has zoomed past or been told to stop, stops it.
        const gone = new AbortController();
        res.once('close', () => { if (!res.writableFinished) gone.abort(); });
        // Passed on as the engine wrote it: the server never parses a reply.
        const reply = await (jobs.has(input.method) ? engines.background : engines.interactive)
          .requestRaw(input, wait ? line => { const known = waits.get(wait); if (known) known.line = line; } : undefined, gone.signal)
          .finally(() => { if (wait) waits.delete(wait); });
        if (gone.signal.aborted) return;
        res.writeHead(200, { 'Content-Type': reply.type === 'binary' ? 'application/octet-stream' : 'application/json',
          'Content-Length': reply.payload.length, 'Cache-Control': 'no-store',
          'X-REX-Engine-Ms': Number(reply.engineMs).toFixed(3), 'X-REX-Server-Ms': (performance.now() - started).toFixed(3) });
        return res.end(reply.payload);
      }
      if (req.method !== 'GET' && req.method !== 'HEAD') return json(res, 405, { error: 'Use GET' });
      let requested;
      try { requested = decodeURIComponent(url.pathname); } catch { return json(res, 400, { error: 'Invalid path' }); }
      const assetRoot = /\.js(\.map)?$/.test(requested) ? buildRoot : publicRoot;
      const file = path.resolve(assetRoot, '.' + (requested === '/' ? '/index.html' : requested));
      if (!file.startsWith(assetRoot + path.sep)) return json(res, 403, { error: 'Invalid path' });
      let info;
      try { info = await stat(file); } catch { return json(res, 404, { error: 'Not found' }); }
      if (!info.isFile()) return json(res, 404, { error: 'Not found' });
      const mime = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.map': 'application/json' }[path.extname(file)] ?? 'application/octet-stream';
      res.writeHead(200, { 'Content-Type': mime, 'Content-Length': info.size, 'Cache-Control': 'no-cache' });
      if (req.method === 'HEAD') return res.end();
      createReadStream(file).pipe(res);
    } catch (error) {
      if (!res.headersSent) json(res, 400, { error: error.message }); else res.destroy();
    }
  });
  server.rexToken = hosted ? null : token;
  server.rexSessions = sessions;
  // Uploaded copies and sessions' exports may hold sensitive data: removed when the server closes, and by
  // `rexCleanup` on any exit.
  server.rexCleanup = () => {
    rmSync(uploadRoot, { recursive: true, force: true });
    if (scratchRoot) rmSync(scratchRoot, { recursive: true, force: true });
  };
  server.on('close', () => {
    interactive?.close(); background?.close();
    if (reaper) clearInterval(reaper);
    for (const session of [...sessions.values()]) { sessions.delete(session.token); session.interactive.close(); session.background.close(); }
    rmSync(uploadRoot, { recursive: true, force: true });
    // After the engines have had their moment to remove their own token files.
    if (scratchRoot) setTimeout(() => rmSync(scratchRoot, { recursive: true, force: true }), 2000).unref();
  });
  return server;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const valueAfter = flag => { const at = process.argv.indexOf(flag); return at < 0 ? undefined : process.argv[at + 1]; };
  const valuesAfter = flag => process.argv.flatMap((value, at) => process.argv[at - 1] === flag ? [value] : []);
  const port = Number(valueAfter('--port') ?? process.env.PORT ?? 5173);
  // A shared server: --hosted, the host names people reach it by, --allowed-host, any folders of shared resources a
  // session may read, --allow, and where it listens, --bind, behind the https that carries people's tokens.
  const hosted = process.argv.includes('--hosted'), bind = valueAfter('--bind') ?? '127.0.0.1';
  const server = await createREXServer({ enginePath: valueAfter('--engine') ?? process.env.REX_ENGINE,
    ...(process.argv.includes('--custom-genomes') ? { customGenomes: true } : {}), ...(valueAfter('--update-feed') ? { updateFeed: valueAfter('--update-feed') } : {}),
    hosted, allowedHosts: valuesAfter('--allowed-host').map(name => name.toLowerCase()), allow: valuesAfter('--allow').map(folder => path.resolve(folder)),
    ...(valueAfter('--max-sessions') ? { maxSessions: Number(valueAfter('--max-sessions')) } : {}),
    ...(valueAfter('--idle-minutes') ? { idleMinutes: Number(valueAfter('--idle-minutes')) } : {}),
    ...(valueAfter('--engine-threads') ? { engineThreads: valueAfter('--engine-threads') } : {}) });
  const ready = () => console.log(JSON.stringify(hosted ? { ready: true, hosted: true, url: `http://${bind}:${server.address().port}/` }
    : { ready: true, url: `http://127.0.0.1:${server.address().port}/?token=${server.rexToken}` }));
  // The macOS wrapper asks for one port, so its settings stay with one origin, and takes any other when that is in use.
  server.once('error', error => {
    if (error.code !== 'EADDRINUSE' || !process.argv.includes('--any-port-if-busy')) throw error;
    server.removeListener('listening', ready);
    server.listen(0, bind, ready);
  });
  server.listen(port, bind, ready);
  process.on('exit', () => server.rexCleanup());
  const stop = () => { server.closeAllConnections(); server.close(); setTimeout(() => process.exit(0), 1500).unref(); };
  process.on('SIGINT', stop); process.on('SIGTERM', stop);
}
