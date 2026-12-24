import Foundation
import Testing
@testable import GBCore

@Test func aPairGoesToTheAlignerAsSequencedFirstOfPairFirst() {
    let second = TarsRun.Read(name: "pair", bases: "AACG", isReverse: true, isFirst: false)
    let first = TarsRun.Read(name: "pair", bases: "GGTA", isReverse: false, isFirst: true)
    #expect(TarsRun.fastq(second, mate: first) == "@pair\nGGTA\n+\nIIII\n@pair\nCGTT\n+\nIIII\n")
}

@Test @MainActor func aRunReadsAsTextAsTheDialogLaysItOut() {
    let result = TarsRun.Result(
        aligned: ["pair\t65\tchr2_tx\t4564133\t0\t151M\t=\t4573675\t0\t*\t*\tNM:i:1\tXA:Z:chr2_tx,-4578284,151M,1;"],
        lifted: ["pair\t65\tchr2\t29222344\t60\t3S65M108N83M\t=\t29223398\t0\t*\t*\tNH:i:1"],
        commands: ["bwa-mem2 mem -p -Y -T 19 -h 75 genome_tx.fa reads.fq"], elapsedSeconds: 9.2)
    let lines = result.report(readName: "pair").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    #expect(lines == [
        "bwa-mem2 + TARS  pair  9.2 s",
        "",
        "BWA-MEM2 · GENOME + TRANSCRIPTS",
        "  R1 primary        chr2_tx:4,564,133         151M                MAPQ 0",
        "      NM 1",
        "      XA  chr2_tx:4,578,284         -  151M        NM 1",
        "",
        "TARS · GENOME",
        "  R1 primary        chr2:29,222,344           3S65M108N83M        MAPQ 60",
        "      NH 1",
        "",
        "COMMANDS",
        "bwa-mem2 mem -p -Y -T 19 -h 75 genome_tx.fa reads.fq",
        "",
    ])
}

@Test @MainActor func bwaAloneReadsAsTextWithOnlyTheGenome() {
    let result = TarsRun.Result(aligned: ["read\t0\tchr1\t100\t60\t151M\t*\t0\t0\t*\t*\tNM:i:0"], lifted: [],
                                commands: ["bwa-mem2 mem -Y -T 30 -h 5 genome.fa reads.fq"], elapsedSeconds: 1.5,
                                route: .bwa)
    let lines = result.report(readName: "read").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    #expect(lines == [
        "bwa-mem2  read  1.5 s",
        "",
        "BWA-MEM2 · GENOME",
        "     primary        chr1:100                  151M                MAPQ 60",
        "      NM 0",
        "",
        "COMMANDS",
        "bwa-mem2 mem -Y -T 30 -h 5 genome.fa reads.fq",
        "",
    ])
}

@Test func bwaAloneTakesAGenomeOfTheBuildWithoutTranscripts() throws {
    try withFolder { folder in
        func fasta(_ name: String, _ index: String) throws -> String {
            let path = folder.appendingPathComponent(name).path
            try index.write(toFile: path + ".fai", atomically: true, encoding: .utf8)
            return path
        }
        let withTranscripts = try fasta("genome_tx.fa", "chr1\t248956422\t6\t60\t61\nENST0001_tx\t300\t1030\t60\t61\n")
        let v37 = try fasta("genome37.fa", "1\t249250621\t6\t60\t61\n")
        let v38 = try fasta("genome38.fa", "chr1\t248956422\t6\t60\t61\n")
        #expect(TarsRun.genome(among: [withTranscripts, v37, v38], build: .v38) == v38)
        #expect(TarsRun.genome(among: [withTranscripts, v37, v38], build: .v37) == v37)
        #expect(TarsRun.genome(among: [withTranscripts, v37], build: .v38) == nil)
    }
}

@Test func aMissingProgramSaysWhereToChooseIt() {
    do {
        _ = try TarsRun.executable("rex-no-such-program")
        Issue.record("a program that is nowhere was found")
    } catch {
        #expect("\(error)" == "rex-no-such-program is needed and was not found. Choose it in Settings, Pipeline indexes.")
    }
}

/// A folder of its own for as long as `body` runs.
private func withFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}

@Test func aReferencesTranscriptsAreTheTxContigsInItsIndex() throws {
    try withFolder { folder in
        let fasta = folder.appendingPathComponent("genome_tx.fa").path
        try "chr1\t1000\t6\t60\t61\nENST0001_tx\t300\t1030\t60\t61\nENST0002_tx\t90\t1400\t60\t61\n"
            .write(toFile: fasta + ".fai", atomically: true, encoding: .utf8)
        #expect(TarsRun.transcriptContigs(fasta, count: 3) == ["ENST0001_tx", "ENST0002_tx"])
    }
}

/// A sidecar as TARS reads one: a header naming its columns, then a row for
/// each piece of a transcript contig.
private func writeSidecar(_ folder: URL, _ name: String, contig: String,
                          columns: String = "ContigStart\tContigEnd") throws -> String {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appendingPathComponent(name).path
    try "ContigName\t\(columns)\tChromosome\n\(contig)\t0\t300\t1\n"
        .write(toFile: path, atomically: true, encoding: .utf8)
    return path
}

@Test func theSidecarIsTheOneMappingTheTranscriptsOfTheReferencesBuild() throws {
    try withFolder { folder in
        let fasta = folder.appendingPathComponent("genome_tx.fa").path
        try "chr1\t1000\t6\t60\t61\nENST0001_tx\t300\t1030\t60\t61\n"
            .write(toFile: fasta + ".fai", atomically: true, encoding: .utf8)
        let elsewhere = folder.appendingPathComponent("sidecars")
        let other = try writeSidecar(elsewhere, "other.38.contigs_mapping.tsv", contig: "ENST0009_tx")
        let v37 = try writeSidecar(elsewhere, "genome.37.contigs_mapping.tsv", contig: "ENST0001_tx")
        let v38 = try writeSidecar(elsewhere, "genome.38.contigs_mapping.tsv", contig: "ENST0001_tx")
        #expect(TarsRun.sidecar(for: fasta, among: [other, v37, v38], build: .v38) == v38)
        #expect(TarsRun.sidecar(for: fasta, among: [other, v37], build: .v38) == v37)
        #expect(TarsRun.sidecar(for: fasta, among: [other], build: .v38) == nil)
    }
}

/// GRCh37's transcript contigs are 11_tx and the like: a sidecar beside its
/// FASTA is taken before one elsewhere named for the build, one in the older
/// layout TARS cannot read is passed over, and GRCh38's chr11_tx is not 11_tx.
@Test func theSidecarBesideTheReferenceInTarsLayoutIsTaken() throws {
    try withFolder { folder in
        let reference = folder.appendingPathComponent("ref_genome/37")
        let elsewhere = folder.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: reference, withIntermediateDirectories: true)
        let fasta = reference.appendingPathComponent("genome.with_rna_contigs.fasta").path
        try "11\t1000\t4\t60\t61\n11_tx\t300\t1030\t60\t61\n"
            .write(toFile: fasta + ".fai", atomically: true, encoding: .utf8)
        func resolved(_ path: String?) -> String? { path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }

        _ = try writeSidecar(reference, "older.37.rna_contigs_mappings.tsv", contig: "11_tx", columns: "AltStart\tAltEnd")
        let grch38 = try writeSidecar(elsewhere, "splice.38.rna_contigs_mappings.tsv", contig: "chr11_tx")
        let named = try writeSidecar(elsewhere, "genome.37.contigs_mapping.tsv", contig: "11_tx")
        #expect(resolved(TarsRun.sidecar(for: fasta, among: [grch38, named], build: .v37)) == resolved(named))
        #expect(TarsRun.sidecar(for: fasta, among: [grch38], build: .v37) == nil)

        let beside = try writeSidecar(reference, "splice.rna_contigs_mappings.tsv", contig: "11_tx")
        #expect(resolved(TarsRun.sidecar(for: fasta, among: [grch38, named], build: .v37)) == resolved(beside))
    }
}

@Test func resourcesAreFoundBelowARootToADepth() throws {
    try withFolder { root in
        let near = root.appendingPathComponent("rna/38")
        let far = root.appendingPathComponent("a/b/c/d")
        for folder in [near, far] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "".write(to: folder.appendingPathComponent("genome.38.contigs_mapping.tsv"),
                         atomically: true, encoding: .utf8)
        }
        let found = ReferenceFiles.files(endingWith: [".contigs_mapping.tsv"], under: root.path, depth: 2)
        // The temporary folder is reached through a symbolic link.
        #expect(found.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                == [near.appendingPathComponent("genome.38.contigs_mapping.tsv").resolvingSymlinksInPath().path])
    }
}

/// Aligned with bwa, where only its index was whole, a result copied said
/// bwa-mem2 made it.
@Test @MainActor func aRunsTextNamesTheAlignerThatRan() {
    var result = TarsRun.Result(aligned: [], lifted: [], commands: [], elapsedSeconds: 1, route: .bwa)
    #expect(result.report(readName: "read").hasPrefix("bwa-mem2  read  1.0 s\n\nBWA-MEM2 · GENOME\n"))
    result.aligner = .bwa
    #expect(result.report(readName: "read").hasPrefix("bwa  read  1.0 s\n\nBWA-MEM · GENOME\n"))
}

@Test @MainActor func whatTarsLeavesOutIsSaid() {
    // bwa-mem2 wrote R2's primary and two supplementaries; TARS kept the primary.
    let aligned = [
        "pair\t97\tchr1\t121735759\t60\t148M\t=\t1\t0\t*\t*",
        "pair\t145\tchr6\t120679276\t0\t104S44M\t=\t1\t0\t*\t*",
        "pair\t2177\tchr17\t74668392\t0\t35S20M93S\t=\t1\t0\t*\t*",
        "pair\t2193\tchr12\t83866207\t0\t38S20M90S\t=\t1\t0\t*\t*",
    ]
    let result = TarsRun.Result(aligned: aligned, lifted: Array(aligned.prefix(2)), commands: [], elapsedSeconds: 1)
    #expect(result.notLifted == "R2's 2 supplementary alignments")
    #expect(result.report(readName: "pair").contains("  not in TARS's output: R2's 2 supplementary alignments\n"))
    #expect(TarsRun.Result(aligned: aligned, lifted: aligned, commands: [], elapsedSeconds: 1).notLifted == nil)
}

/// BWA alone takes an index picked of the BAM's build first, bwa-mem2's
/// before bwa's, and leaves out one of a genome with transcripts.
@Test func bwaAloneTakesAPickedIndexOfTheBuild() throws {
    try withFolder { folder in
        func index(_ name: String, tool: Realigner.Tool, chr1: Int, transcripts: Bool = false) throws -> RealignmentIndexStore.PickedIndex {
            let prefix = folder.appendingPathComponent(name).path
            for suffix in tool.indexSuffixes { FileManager.default.createFile(atPath: prefix + suffix, contents: Data([0])) }
            try ("3000 2 11\n0 chr1 (null)\n0 \(chr1) 0\n" + (transcripts ? "0 chr1_tx (null)\n0 10 0\n" : ""))
                .write(toFile: prefix + ".ann", atomically: true, encoding: .utf8)
            return RealignmentIndexStore.PickedIndex(prefix: prefix, tool: tool)
        }
        let bwa38 = try index("bwa38.fa", tool: .bwa, chr1: 248_956_422)
        let mem38 = try index("mem38.fa", tool: .bwaMem2, chr1: 248_956_422)
        let mem37 = try index("mem37.fa", tool: .bwaMem2, chr1: 249_250_621)
        let rna38 = try index("rna38.fa", tool: .bwaMem2, chr1: 248_956_422, transcripts: true)
        #expect(TarsRun.genomeIndex(references: [], build: .v38, picked: [bwa38, mem38])?.tool == .bwaMem2)
        #expect(TarsRun.genomeIndex(references: [], build: .v38, picked: [bwa38, mem37])?.index.prefix == bwa38.prefix)
        #expect(TarsRun.genomeIndex(references: [], build: .v38, picked: [rna38, mem37]) == nil)
    }
}
