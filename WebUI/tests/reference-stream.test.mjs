import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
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
