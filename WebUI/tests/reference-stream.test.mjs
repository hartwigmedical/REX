import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { readFileSync } from 'node:fs';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import {NativeEngine} from '../server.mjs';

test('FASTA streams byte ranges using a separately located index', {skip:!process.env.REX_ENGINE}, async t => {
  const sequence = 'ACGT'.repeat(1_000_000), fasta = Buffer.from('>chrSynthetic\n' + sequence + '\n');
  const index = Buffer.from(`chrSynthetic\t${sequence.length}\t14\t${sequence.length}\t${sequence.length+1}\n`);
  let fastaBytes = 0; const ranges = [];
  const server = http.createServer((req,res) => {
    const body = req.url === '/genome.fa' ? fasta : req.url === '/indexes/genome.fai' ? index : null;
    if (!body) { res.writeHead(404); res.end(); return; }
    const range = /^bytes=(\d+)-(\d*)$/.exec(req.headers.range ?? '');
    const start = range ? Number(range[1]) : 0, end = range && range[2] ? Math.min(body.length-1, Number(range[2])) : body.length-1;
    res.setHeader('Accept-Ranges','bytes');
    res.setHeader('Content-Length', end-start+1);
    if (range) { res.statusCode=206; res.setHeader('Content-Range',`bytes ${start}-${end}/${body.length}`); }
    if (req.url === '/genome.fa') { ranges.push(req.headers.range); fastaBytes += end-start+1; }
    res.end(body.subarray(start,end+1));
  });
  await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const engine = new NativeEngine(process.env.REX_ENGINE); t.after(() => engine.close());
  const base=`http://127.0.0.1:${server.address().port}`;
  const input={method:'reference',reference:base+'/genome.fa',referenceIndex:base+'/indexes/genome.fai'};
  const contigs=(await engine.request(input)).result;
  assert.deepEqual(contigs,[{name:'chrSynthetic',length:sequence.length}]);
  const result=(await engine.request({...input,contig:'chrSynthetic',start:2_000_000,end:2_000_020})).result;
  assert.equal(result.bases, sequence.slice(2_000_000,2_000_020));
  assert.ok(ranges.some(range => range?.startsWith('bytes=')));
  assert.ok(ranges.some(range => Number(/^bytes=(\d+)/.exec(range ?? '')?.[1]) > 1_000_000), 'FASTA seeks directly to the requested interval');
});

const fixture = process.env.REX_WEB_FIXTURE;
/** The fixture's window over a region, as the page asks for it, from an engine whose reference is the one given. */
async function windows(t, reference, index) {
  const { decodeWindow } = await import('../build/data.js');
  const engine = new NativeEngine(process.env.REX_ENGINE, { env: { ...process.env, REX_WEB_REFERENCE: reference, ...(index ? { REX_WEB_REFERENCE_INDEX: index } : {}) } }); t.after(() => engine.close());
  assert.equal((await engine.request({ method: 'open', path: fixture })).result.reference, reference);
  return async (input = {}) => {
    const { result } = await engine.request({ method: 'window', path: fixture, sourceID: 'r', pane: 'main', contig: 'chr1', start: 1000, end: 4000, rows: 200, width: 1000, rules: { filter: {} }, ...input });
    return decodeWindow(result.buffer.slice(result.byteOffset, result.byteOffset + result.length), 200);
  };
}

test('bases a reference could not give are said not to come, and the next read of them has them', { skip: !fixture }, async t => {
  // The fixture's genome after another contig, long enough that opening the FASTA does not read as far as chr1.
  const before = 8_000_000, pad = `>pad\n${'A'.repeat(before)}\n`, index = readFileSync(fixture.replace(/\.bam$/, '.fa.fai'), 'utf8').trim().split('\n').map(line => line.split('\t'));
  const files = { '/genome.fa': Buffer.concat([Buffer.from(pad), readFileSync(fixture.replace(/\.bam$/, '.fa'))]),
    '/genome.fa.fai': Buffer.from([['pad', before, 5, before, before + 1], ...index.map(([name, length, offset, ...line]) => [name, length, Number(offset) + pad.length, ...line])].map(line => line.join('\t')).join('\n') + '\n') };
  let broken = false, refused = 0;
  const server = http.createServer((req, res) => {
    const body = files[req.url]; if (!body) { res.writeHead(404); res.end(); return; }
    if (broken && req.url === '/genome.fa') { refused++; res.writeHead(403); res.end(); return; }
    const range = /^bytes=(\d+)-(\d*)$/.exec(req.headers.range ?? ''), start = range ? Number(range[1]) : 0, end = range?.[2] ? Math.min(body.length - 1, Number(range[2])) : body.length - 1;
    res.writeHead(range ? 206 : 200, { 'Accept-Ranges': 'bytes', 'Content-Length': end - start + 1, ...(range ? { 'Content-Range': `bytes ${start}-${end}/${body.length}` } : {}) });
    res.end(body.subarray(start, end + 1));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const base = `http://127.0.0.1:${server.address().port}`, ask = await windows(t, base + '/genome.fa', base + '/genome.fa.fai');
  broken = true;
  const without = await ask();
  assert.ok(refused > 0 && without.count > 0, 'the reads are there all the same'); assert.equal(without.reference, '');
  assert.equal(without.referenceProblem, 'Could not read the reference\'s bases. Reload (⌘R) tries again');
  broken = false;
  const having = await ask(), local = await (await windows(t, fixture.replace(/\.bam$/, '.fa')))();
  assert.equal(having.referenceProblem, undefined); assert.equal(having.reference, local.reference); assert.ok(having.reference.length === 3000);
  assert.deepEqual(having.alleles, local.alleles, 'and the coverage is split by its mismatches again');
});

test('a contig the reference has not got is said to be missing from it', { skip: !fixture }, async t => {
  const directory = await mkdtemp(path.join(tmpdir(), 'rex-web-reference-')); t.after(() => rm(directory, { recursive: true, force: true }));
  // The first of the fixture's two contigs alone, which the BAM still agrees with: every length both have is the same.
  const fasta = path.join(directory, 'chr1.fa');
  await writeFile(fasta, readFileSync(fixture.replace(/\.bam$/, '.fa'), 'utf8').split('\n').slice(0, 2).join('\n') + '\n');
  await writeFile(fasta + '.fai', readFileSync(fixture.replace(/\.bam$/, '.fa.fai'), 'utf8').split('\n')[0] + '\n');
  const ask = await windows(t, fasta);
  assert.equal((await ask()).reference.length, 3000);
  const missing = await ask({ contig: 'chr2' });
  assert.equal(missing.reference, ''); assert.equal(missing.referenceProblem, 'The reference has no contig chr2');
  // Past the width bases are read over, none are asked for and nothing is wrong.
  assert.equal((await ask({ contig: 'chr2', start: 0, end: 30_000 })).referenceProblem ?? null, missing.referenceProblem);
});
