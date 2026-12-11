import Foundation
import Testing
@testable import GBCore

private func folder() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func everything(bam: String) -> Session {
    var rules = ReadRules()
    rules.filter.minimumMappingQuality = 20
    rules.filter.downsample = true
    rules.sortKey = .softClip
    rules.groupBy = .junction
    rules.tagRules = [ReadRules.TagRule(tag: "NM", condition: .atLeast, value: "3")]
    var tab = Session.Tab()
    tab.bams = [Session.File(path: bam), Session.File(path: "gs://bucket/reads.bam")]
    tab.reference = Session.File(path: "/refs/GRCh38.fasta")
    tab.locus = Locus(contig: "chr17", start: 7_668_000, end: 7_688_000)
    tab.compare = Locus(contig: "chr12", start: 1_000, end: 2_200)
    tab.compareSplit = 0.4
    tab.variants = [Session.File(path: "/calls/sv.vcf.gz")]
    tab.fusion = Session.Event(id: "12", contig: "chr21", position: 38_380_000)
    tab.markers = [Session.Marker(contig: "chr17", position: 7_675_088)]
    tab.tracks = ["coverage 0", "alignments 0", "coverage 1", "alignments 1", "variants 0", "sequence", "genes"]
    tab.heights = ["coverage 0": 80]
    tab.shares = ["alignments 0": 0.7, "alignments 1": 0.3]
    tab.display.colourBy = "insertSize"
    tab.display.pairs = true
    tab.rules = rules
    tab.highlighted = [Session.hex(NameHash.of("read1"))]
    tab.selection = [Session.Pick(name: "read1", locus: "chr17:7,675,000", bam: "reads.bam", position: 7_674_999, flag: 99)]
    tab.selected = tab.highlighted
    tab.read = Session.Read(bam: 0, name: "read1", position: 7_674_999, flag: 99)
    tab.panel = "coverage"
    tab.panelWidth = 400
    return Session(activeTab: 1, tabs: [tab, Session.Tab()])
}

@Test func aSessionReadsBackAsItWasWritten() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let bam = directory.appendingPathComponent("reads.bam").path
    let session = everything(bam: bam)
    let path = directory.appendingPathComponent("view.rexsession").path
    try session.write(to: path)
    var read = try Session.read(from: path)
    #expect(read.tabs.first?.bams.first?.relative == "reads.bam")
    // Places from the session's folder are the writer's own addition.
    for tab in read.tabs.indices {
        for file in read.tabs[tab].bams.indices { read.tabs[tab].bams[file].relative = nil }
        for file in read.tabs[tab].variants.indices { read.tabs[tab].variants[file].relative = nil }
        read.tabs[tab].reference?.relative = nil
    }
    #expect(read == session)
}

@Test func aSessionWritesEachChoiceByItsNameInTheCode() throws {
    var rules = ReadRules()
    rules.sortKey = .softClip
    rules.tagRules = [ReadRules.TagRule(condition: .notEquals)]
    let text = String(decoding: try JSONEncoder().encode(rules), as: UTF8.self)
    #expect(text.contains("\"softClip\""))
    #expect(text.contains("\"notEquals\""))
    #expect(!text.contains("Soft clip"))
    #expect(try JSONDecoder().decode(ReadRules.self, from: Data(text.utf8)) == rules)
}

@Test func aSessionKeepsWhatItCanReadAndDefaultsTheRest() throws {
    let text = """
    {"version": 7, "activeTab": "first", "someday": {"x": 1},
     "tabs": [{"bams": [{"path": "/data/a.bam"}, 5, {"index": "nameless"}],
               "display": {"colourBy": "strand", "pairs": "yes"},
               "rules": {"sortKey": "nonsense", "filter": {"minimumMappingQuality": 20, "hideDuplicates": "no"}},
               "markers": [{"contig": "chr1", "position": 10}, {"contig": "chr1"}],
               "locus": {"contig": "chr2", "start": 5}}]}
    """
    let session = try JSONDecoder().decode(Session.self, from: Data(text.utf8))
    #expect(session.version == 7)
    #expect(session.activeTab == 0)
    let tab = try #require(session.tabs.first)
    #expect(tab.bams.map(\.path) == ["/data/a.bam"])
    #expect(tab.display.colourBy == "strand")
    #expect(tab.display.pairs == nil)
    #expect(tab.rules.sortKey == .start)
    #expect(tab.rules.filter.minimumMappingQuality == 20)
    #expect(tab.rules.filter.hideDuplicates)
    #expect(tab.markers == [Session.Marker(contig: "chr1", position: 10)])
    #expect(tab.locus == nil)
}

@Test func aSessionMovedWithItsFilesStillFindsThem() throws {
    let first = try folder()
    let second = try folder()
    defer {
        try? FileManager.default.removeItem(at: first)
        try? FileManager.default.removeItem(at: second)
    }
    let manager = FileManager.default
    try manager.createDirectory(at: first.appendingPathComponent("reads"), withIntermediateDirectories: true)
    let bam = first.appendingPathComponent("reads/a.bam").path
    try Data("bam".utf8).write(to: URL(fileURLWithPath: bam))
    try Data("bai".utf8).write(to: URL(fileURLWithPath: bam + ".bai"))
    var tab = Session.Tab()
    tab.bams = [Session.File(path: bam, index: bam + ".bai")]
    try Session(tabs: [tab]).write(to: first.appendingPathComponent("view.rexsession").path)

    // The folder copied whole somewhere else, and the first gone.
    try manager.removeItem(at: second)
    try manager.copyItem(at: first, to: second)
    try manager.removeItem(at: first)
    let read = try Session.read(from: second.appendingPathComponent("view.rexsession").path)
    let located = try #require(read.tabs.first?.bams.first).located(from: second.path)
    #expect(located.path == second.appendingPathComponent("reads/a.bam").standardizedFileURL.path)
    // Its index was named where it no longer is, and is found beside it.
    #expect(located.index == nil)
}

@Test func aSignedUrlIsNeverKeptInASession() {
    #expect(!Session.canKeep("https://storage.googleapis.com/b/a.bam?X-Goog-Signature=abc"))
    #expect(Session.canKeep("https://s3.amazonaws.com/1000genomes/a.bam"))
    #expect(Session.canKeep("gs://bucket/a.bam"))
    #expect(Session.canKeep("/data/a.bam"))
}

@Test func aTableTrackFindsItsColumnsByHeading() {
    let layout = FeatureLayout(contig: 0, start: 1, end: 2, label: 3)
    let table = Session.Table(file: Session.File(path: "/t.tsv"), name: "calls", layout: layout,
                              columns: ["chromosome", "start", "end", "gene"])
    let moved = table.layout(over: ["gene", "end", "start", "chromosome", "score"])
    #expect(moved == FeatureLayout(contig: 3, start: 2, end: 1, label: 0))
    #expect(table.layout(over: ["chromosome", "start", "gene"]) == nil)
}

@Test func aSessionLocusOpensWhereItWas() {
    let locus = Locus(contig: "chr17", start: 7_668_000, end: 7_688_000)
    #expect(Locus.parse(locus.regionString, contigLength: { $0 == "chr17" ? 83_257_441 : nil }) == locus)
}

/// Saved as an .xml, a session reads back as it was written, every tab and
/// setting, as a .rexsession does.
@Test func aSessionSavedAsXMLReadsBackAsItWasWritten() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let session = everything(bam: directory.appendingPathComponent("reads.bam").path)
    let path = directory.appendingPathComponent("view.xml").path
    try session.write(to: path)
    var read = try Session.read(from: path)
    #expect(read.tabs.first?.bams.first?.relative == "reads.bam")
    for tab in read.tabs.indices {
        for file in read.tabs[tab].bams.indices { read.tabs[tab].bams[file].relative = nil }
        for file in read.tabs[tab].variants.indices { read.tabs[tab].variants[file].relative = nil }
        read.tabs[tab].reference?.relative = nil
    }
    #expect(read == session)
}

/// What IGV sees of a session REX saved: the tab in front's BAMs, CRAMs,
/// VCFs and BEDs, each by its name, a file beside the session by its place
/// from it; its place, a split as two loci; and its build as IGV's genome.
/// A table that is no BED and a fusions file, which IGV cannot read, are
/// left to REX's part.
@Test func igvOpensTheTabInFrontOfASessionREXSaved() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    var tab = Session.Tab()
    var tumour = Session.File(path: directory.appendingPathComponent("tumour.bam").path)
    tumour.name = "Tumor WGS"
    var germline = Session.File(path: "gs://bucket/germline.cram", index: "gs://bucket/germline.cram.crai")
    germline.name = "Germline & \"blood\" ]]> sample"
    tab.bams = [tumour, germline]
    tab.variants = [Session.File(path: "/calls/sv.vcf.gz")]
    tab.tables = [Session.Table(file: Session.File(path: "/beds/exons.bed"), name: "Exons",
                                layout: FeatureLayout(contig: 0, start: 1, end: 2, label: 3, zeroBased: true),
                                columns: ["chrom", "start", "end", "name"]),
                  Session.Table(file: Session.File(path: "/tables/genes.tsv"), name: "Genes",
                                layout: FeatureLayout(contig: 0, start: 1), columns: ["chromosome", "start"])]
    tab.fusions = Session.File(path: "/rna/sample.isf.pass_fusions.tsv")
    tab.locus = Locus(contig: "chr17", start: 7_668_000, end: 7_688_000)
    tab.compare = Locus(contig: "chr12", start: 1_000, end: 2_200)
    tab.build = 38
    let session = Session(activeTab: 0, tabs: [tab, Session.Tab()])
    let path = directory.appendingPathComponent("view.xml").path
    try session.write(to: path)

    let text = try String(contentsOfFile: path, encoding: .utf8)
    #expect(text.contains(#"<Resource path="tumour.bam" name="Tumor WGS" type="bam"/>"#))
    let igv = try IGVSession.read(from: path)
    #expect(igv.genome == "hg38")
    #expect(igv.locus == "chr17:7668001-7688000 chr12:1001-2200")
    #expect(igv.resources.map(\.path)
            == [directory.appendingPathComponent("tumour.bam").standardizedFileURL.path, "gs://bucket/germline.cram",
                "/calls/sv.vcf.gz", "/beds/exons.bed"])
    #expect(igv.resources.map(\.type) == ["bam", "cram", "vcf", "bed"])
    #expect(igv.resources.map(\.name) == ["Tumor WGS", "Germline & \"blood\" ]]> sample", nil, "Exons"])
    #expect(igv.resources[1].index == "gs://bucket/germline.cram.crai")
    #expect(igv.viewRequest.build == 38)
    // REX's part holds the rest, the name with ]]> in it too.
    let read = try Session.read(from: path)
    #expect(read.tabs.count == 2)
    #expect(read.tabs.first?.bams.last?.name == "Germline & \"blood\" ]]> sample")
    #expect(read.tabs.first?.fusions?.path == "/rna/sample.isf.pass_fusions.tsv")
    #expect(read.tabs.first?.tables.count == 2)
}

/// IGV's own session, as a portal hands out, is not taken for one REX saved:
/// it opens as IGV's.
@Test func igvsOwnSessionIsNotTakenForOneREXSaved() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("portal.xml").path
    try #"<Session genome="hg38" locus="chr1:1-100"><Resources><Resource path="a.bam"/></Resources></Session>"#
        .write(toFile: path, atomically: true, encoding: .utf8)
    #expect(try IGVSession.read(from: path).rex == nil)
    #expect(throws: IGVSession.Unreadable.self) { try Session.read(from: path) }
}

/// A GFF3 or GTF track's features by their names, counted from 1, and a seg
/// file's and a MAF's columns found by their headings.
@Test func gffSegAndMafTablesLayOutAsTracks() {
    let gff = FeatureTable.parse("""
    ##gff-version 3
    chr17\tensembl\tgene\t7661779\t7687538\t.\t-\t.\tID=gene:ENSG00000141510;Name=TP53
    chr17\tensembl\texon\t7687377\t7687538\t.\t-\t.\tParent=transcript:ENST00000269305
    """, path: "/genes.gff3")
    #expect(gff.rows.map(\.last) == ["TP53", "Parent=transcript:ENST00000269305"])
    let gffLayout = FeatureLayout.guess(for: gff)
    #expect(gffLayout?.contig == 0 && gffLayout?.start == 3 && gffLayout?.end == 4 && gffLayout?.label == 8)
    #expect(gffLayout?.zeroBased == false)
    let gtf = FeatureTable.parse("chr17\tHAVANA\tgene\t7661779\t7687538\t.\t-\t.\tgene_id \"ENSG00000141510\"; gene_name \"TP53\";\n",
                                 path: "/genes.gtf.gz")
    #expect(gtf.rows.first?.last == "TP53")
    let seg = FeatureTable.parse("ID\tchrom\tloc.start\tloc.end\tnum.mark\tseg.mean\nCLAUDETESTSAMPLE1\t17\t100\t900\t12\t-0.4\n",
                                 path: "/copy.seg")
    let segLayout = FeatureLayout.guess(for: seg)
    #expect(segLayout?.contig == 1 && segLayout?.start == 2 && segLayout?.end == 3 && segLayout?.label == 5)
    let maf = FeatureTable.parse("Hugo_Symbol\tChromosome\tStart_Position\tEnd_Position\nTP53\tchr17\t7675088\t7675088\n",
                                 path: "/calls.maf")
    let mafLayout = FeatureLayout.guess(for: maf)
    #expect(mafLayout?.contig == 1 && mafLayout?.start == 2 && mafLayout?.end == 3 && mafLayout?.label == 0)
}
