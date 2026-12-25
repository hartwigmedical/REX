// The genes of both genome builds from one setting, on tiny made-up gene tables.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { NativeEngine } from '../server.mjs';

const skip = !process.env.REX_ENGINE;
const starts = { 37: 1000, 38: 2000 }, types = { 37: 'ONCO', 38: 'TSG' };

/** Folders named 37 and 38 side by side, as REX carries its genes, each with a gene of its own place and driver type. */
async function genesFolder(t, builds = [37, 38]) {
  const root = await mkdtemp(path.join(tmpdir(), 'rex-genes-')); t.after(() => rm(root, { recursive: true, force: true }));
  for (const build of builds) {
    const folder = path.join(root, String(build)), start = starts[build]; await mkdir(folder);
    await writeFile(path.join(folder, 'ensembl_gene_data.csv'),
      `GeneId,GeneName,Chromosome,Strand,GeneStart,GeneEnd,KaryotypeBand,Synonyms\nENSG000000000${build},MADEUP1,1,1,${start},${start + 500},p1,\n`);
    await writeFile(path.join(folder, 'ensembl_trans_exon_data.csv'),
      'GeneId,CanonicalTranscriptId,Strand,TransId,TransName,BioType,TransStart,TransEnd,ExonRank,ExonStart,ExonEnd,ExonPhase,ExonEndPhase,CodingStart,CodingEnd,RefSeqId\n'
      + `ENSG000000000${build},1,1,1,ENST000000000${build},protein_coding,${start},${start + 500},1,${start},${start + 500},0,0,${start},${start + 500},\n`);
    await writeFile(path.join(folder, `DriverGenePanel.${build}.tsv`), `gene\tlikelihoodType\nMADEUP1\t${types[build]}\n`);
  }
  return root;
}
/** An engine set as a server sets it: by one build's folder and driver panel. No settings of desktop REX's are read. */
function engineNaming(t, root, build) {
  const engine = new NativeEngine(process.env.REX_ENGINE, { env: { ...process.env, REX_SETTINGS_PATH: path.join(root, 'none.json'), REX_RESOURCE_ROOT: '',
    REX_ENSEMBL_DIR: path.join(root, String(build)), REX_DRIVER_PANEL: path.join(root, String(build), `DriverGenePanel.${build}.tsv`) } });
  t.after(() => engine.close());
  return build => engine.request({ method: 'gene', build, name: 'MADEUP1' }).then(reply => reply.result);
}

for (const named of [37, 38]) test(`a server set to GRCh${named}'s genes has both builds' genes and driver panels, when the other's folder is beside it`, { skip }, async t => {
  const gene = engineNaming(t, await genesFolder(t), named);
  for (const build of [37, 38]) {
    const found = await gene(build);
    assert.equal(found.id, `ENSG000000000${build}`, `GRCh${build}'s own table`);
    assert.equal(found.driverType, types[build], `GRCh${build}'s own driver panel`);
  }
});

test('one build\'s genes never stand in for the other\'s', { skip }, async t => {
  const gene = engineNaming(t, await genesFolder(t, [37]), 37);
  assert.equal((await gene(37)).id, 'ENSG00000000037');
  await assert.rejects(gene(38), /No gene MADEUP1|No GRCh38 genes found/);
});
