import Foundation
import Testing
@testable import GBCore

/// A session as IGV desktop saves one: a tumour BAM in a bucket, a germline
/// CRAM behind signed URLs, an RNA BAM beside the session, a VCF, a BED and
/// a seg file, its tracks named, at a region.
private let saved = """
<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<!-- Saved by IGV -->
<Session genome="hg38" hasGeneTrack="true" hasSequenceTrack="true" locus="chr17:7,668,402-7,687,550" version="8">
    <Resources>
        <Resource path="gs://bucket/CLAUDETESTSAMPLE1T.bam" index="gs://bucket/CLAUDETESTSAMPLE1T.bam.bai" type="bam"/>
        <Resource name="Germline" path="https://storage.example.com/CLAUDETESTSAMPLE1R.cram?X-Goog-Signature=abc&amp;X-Goog-Expires=600"
                  index="https://storage.example.com/CLAUDETESTSAMPLE1R.cram.crai?X-Goog-Signature=def"/>
        <Resource path="rna/CLAUDETESTSAMPLE1RNA.bam"/>
        <Resource path="/data/CLAUDETESTSAMPLE1.purple.somatic.vcf.gz" index="/data/CLAUDETESTSAMPLE1.purple.somatic.vcf.gz.tbi"/>
        <Resource path="panel.bed"/>
        <Resource path="CLAUDETESTSAMPLE1.seg"/>
    </Resources>
    <Panel height="400" name="DataPanel" width="1200">
        <Track attributeKey="gs://bucket/CLAUDETESTSAMPLE1T.bam_coverage" clazz="org.broad.igv.sam.CoverageTrack"
               id="gs://bucket/CLAUDETESTSAMPLE1T.bam_coverage" name="Tumor WGS Coverage"/>
        <Track clazz="org.broad.igv.sam.AlignmentTrack" id="gs://bucket/CLAUDETESTSAMPLE1T.bam" name="Tumor WGS">
            <RenderOptions/>
        </Track>
        <Track clazz="org.broad.igv.sam.AlignmentTrack" id="rna/CLAUDETESTSAMPLE1RNA.bam" name="RNA"/>
    </Panel>
    <PanelLayout dividerFractions="0.6"/>
</Session>
"""

@Test func anIGVSessionNamesItsFilesWholeWithTheirTracksNames() throws {
    let session = try IGVSession.parse(Data(saved.utf8), folder: "/sessions/case")
    #expect(session.genome == "hg38")
    #expect(session.locus == "chr17:7,668,402-7,687,550")
    #expect(session.resources.map(\.path) == [
        "gs://bucket/CLAUDETESTSAMPLE1T.bam",
        "https://storage.example.com/CLAUDETESTSAMPLE1R.cram?X-Goog-Signature=abc&X-Goog-Expires=600",
        "/sessions/case/rna/CLAUDETESTSAMPLE1RNA.bam",
        "/data/CLAUDETESTSAMPLE1.purple.somatic.vcf.gz",
        "/sessions/case/panel.bed",
        "/sessions/case/CLAUDETESTSAMPLE1.seg",
    ])
    // The name the session gives, else its alignments' track's, never its coverage's.
    #expect(session.names == [
        "gs://bucket/CLAUDETESTSAMPLE1T.bam": "Tumor WGS",
        "https://storage.example.com/CLAUDETESTSAMPLE1R.cram?X-Goog-Signature=abc&X-Goog-Expires=600": "Germline",
        "/sessions/case/rna/CLAUDETESTSAMPLE1RNA.bam": "RNA",
    ])
}

@Test func anIGVSessionOpensAsREXViewOpensFiles() throws {
    let session = try IGVSession.parse(Data(saved.utf8), folder: "/sessions/case")
    let request = session.viewRequest
    #expect(request.files == [
        "gs://bucket/CLAUDETESTSAMPLE1T.bam",
        "https://storage.example.com/CLAUDETESTSAMPLE1R.cram?X-Goog-Signature=abc&X-Goog-Expires=600",
        "/sessions/case/rna/CLAUDETESTSAMPLE1RNA.bam",
        "/data/CLAUDETESTSAMPLE1.purple.somatic.vcf.gz",
    ])
    #expect(request.indexes["https://storage.example.com/CLAUDETESTSAMPLE1R.cram?X-Goog-Signature=abc&X-Goog-Expires=600"]
            == "https://storage.example.com/CLAUDETESTSAMPLE1R.cram.crai?X-Goog-Signature=def")
    #expect(request.indexes["/sessions/case/rna/CLAUDETESTSAMPLE1RNA.bam"] == nil)
    #expect(request.build == 38)
    #expect(request.reference == nil)
    #expect(request.locus == "chr17:7,668,402-7,687,550")
    #expect(session.featureTracks.map(\.path) == ["/sessions/case/panel.bed", "/sessions/case/CLAUDETESTSAMPLE1.seg"])
    #expect(session.skipped.isEmpty)
}

@Test func anOlderIGVSessionByURLOnGRCh37WithSeveralLoci() throws {
    let older = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Session genome="b37" locus="TP53 KRAS" version="3">
        <Resources>
            <Resource path="file:///data/CLAUDETESTSAMPLE2.bam"/>
            <Resource path="" />
            <Resource name="Genes" url="https://example.org/gene?q=$$"/>
        </Resources>
    </Session>
    """
    let session = try IGVSession.parse(Data(older.utf8), folder: "/sessions")
    // A url is the link IGV gives a track's features, never its file.
    #expect(session.resources.map(\.path) == ["/data/CLAUDETESTSAMPLE2.bam"])
    #expect(session.withoutPath == ["Genes"])
    #expect(session.viewRequest.build == 37)
    // IGV's loci side by side: the first, and the second beside it.
    #expect(session.viewRequest.locus == "TP53")
    #expect(session.viewRequest.compare == "KRAS")

    var whole = session
    whole.locus = "All"
    whole.genome = "/refs/Homo_sapiens.GRCh37.fasta"
    #expect(whole.viewRequest.locus == nil)
    #expect(whole.viewRequest.reference == "/refs/Homo_sapiens.GRCh37.fasta")
}

/// A portal's session, IGV's older <Global> kind, that gives a BAM's index
/// and its coverage behind signed URLs but no path for the BAM: it opens
/// nothing, and says which file it gave no path for, never the index's
/// signature.
@Test func aSessionThatGivesAFileNoPathSaysWhich() throws {
    let portal = """
    <?xml version="1.0" encoding="UTF-8" standalone="no"?>
    <Global name="IGV" genome="hg38" locus="MYC" version="3">
        <Resources>
            <Resource name="CLAUDETESTSAMPLE1" path=""
                      index="https://bucket.s3.amazonaws.com/CLAUDETESTSAMPLE1.bam.bai?X-Amz-Signature=abc&amp;x-id=GetObject"
                      coverage="https://bucket.s3.amazonaws.com/CLAUDETESTSAMPLE1.bam.tdf?X-Amz-Signature=def"/>
            <Resource path="" index="https://bucket.s3.amazonaws.com/CLAUDETESTSAMPLE2.bam.bai?X-Amz-Signature=ghi"/>
        </Resources>
    </Global>
    """
    let session = try IGVSession.parse(Data(portal.utf8), folder: "/Downloads")
    #expect(session.resources.isEmpty)
    #expect(session.viewRequest.files.isEmpty)
    #expect(session.withoutPath == ["CLAUDETESTSAMPLE1", "CLAUDETESTSAMPLE2.bam.bai"])
    #expect(session.genome == "hg38")
    #expect(session.viewRequest.locus == "MYC")
}

@Test func onlyXMLWithASessionAtItsRootIsAnIGVSession() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func file(_ name: String, _ text: String) throws -> String {
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
    #expect(IGVSession.isSession(path: try file("igv.xml", saved)))
    // IGV's older root, which a portal still writes.
    #expect(IGVSession.isSession(path: try file("global.xml", "<?xml version=\"1.0\"?>\n<Global genome=\"hg38\" version=\"3\"/>")))
    #expect(!IGVSession.isSession(path: try file("globals.xml", "<?xml version=\"1.0\"?><Globals/>")))
    #expect(!IGVSession.isSession(path: try file("other.xml", "<?xml version=\"1.0\"?><Sessions><Session/></Sessions>")))
    #expect(!IGVSession.isSession(path: try file("plist.xml", "<?xml version=\"1.0\"?><plist version=\"1.0\"/>")))
    #expect(throws: IGVSession.Unreadable.self) { try IGVSession.parse(Data("<plist/>".utf8), folder: "/") }
    #expect(throws: IGVSession.Unreadable.self) { try IGVSession.parse(Data("not xml at all".utf8), folder: "/") }
}

/// What an IGV session called a track outlives a REX session saved after it.
@Test func aTracksNameOutlivesASavedSession() throws {
    var bam = Session.File(path: "/data/CLAUDETESTSAMPLE1T.bam")
    bam.name = "Tumor WGS"
    var tab = Session.Tab()
    tab.bams = [bam, Session.File(path: "/data/CLAUDETESTSAMPLE1R.bam")]
    var session = Session()
    session.tabs = [tab]
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".rexsession")
    defer { try? FileManager.default.removeItem(at: file) }
    try session.write(to: file.path)
    #expect(try Session.read(from: file.path).tabs.first?.bams.map(\.name) == ["Tumor WGS", nil])
}


/// What an IGV desktop session asks of the reads, as REX draws them: its
/// first alignment track's display mode, colour, grouping and pairs, its two
/// loci side by side, its regions of interest as lines, its tables as
/// tracks, and what REX does not read or draw, said.
@Test func anIGVSessionsLookLociAndRegionsComeThrough() throws {
    let xml = """
    <Session genome="hg38" locus="chr17:7668402-7687550 chr12:25205246-25250929 chr7:55019017-55211628" version="8">
        <Resources>
            <Resource path="tumour.bam"/>
            <Resource path="genes.gff3"/>
            <Resource path="copy.seg"/>
            <Resource path="peaks.narrowPeak"/>
            <Resource path="signal.bw"/>
        </Resources>
        <Panel name="DataPanel">
            <Track clazz="org.broad.igv.sam.CoverageTrack" id="tumour.bam_coverage" name="tumour.bam Coverage"/>
            <Track clazz="org.broad.igv.sam.AlignmentTrack" displayMode="SQUISHED" id="tumour.bam" name="Tumour">
                <RenderOptions colorOption="READ_STRAND" groupByOption="STRAND" viewPairs="true"/>
            </Track>
            <Track clazz="org.broad.igv.sam.AlignmentTrack" displayMode="EXPANDED" id="other.bam" name="Other">
                <RenderOptions colorOption="TAG" colorByTag="HP"/>
            </Track>
        </Panel>
        <Regions>
            <Region chromosome="chr17" description="hotspot" end="7675089" start="7675088"/>
            <RegionOfInterest chromosome="chr17" end="7676272" start="7675993"/>
        </Regions>
    </Session>
    """
    let session = try IGVSession.parse(Data(xml.utf8), folder: "/cases/one")
    let request = session.viewRequest
    #expect(request.locus == "chr17:7668402-7687550")
    #expect(request.compare == "chr12:25205246-25250929")
    #expect(request.rowHeight == "squished")
    #expect(request.colourBy == "strand")
    #expect(request.groupBy == .strand)
    #expect(request.viewAsPairs == true)
    // A base long region a line on it; a longer one a line at each end.
    #expect(request.lines == ["chr17:7675089", "chr17:7675994", "chr17:7676272"])
    #expect(session.featureTracks.map(\.path) == ["/cases/one/genes.gff3", "/cases/one/copy.seg",
                                                   "/cases/one/peaks.narrowPeak"])
    #expect(session.skipped.map(\.path) == ["/cases/one/signal.bw"])
    #expect(session.notShown == ["loci past the second: chr7:55019017-55211628"])
}

/// An IGV session from before resources had paths: files as DataFiles, and
/// one saved on Windows, its relative paths written with backslashes.
@Test func olderAndWindowsIGVSessionsFindTheirFiles() throws {
    let old = """
    <Session genome="hg19" locus="chr1:1-1000" version="2">
        <Files>
            <DataFile name="data\\CLAUDETESTSAMPLE1.bam"/>
            <DataFile name="/data/CLAUDETESTSAMPLE2.bam"/>
        </Files>
    </Session>
    """
    let session = try IGVSession.parse(Data(old.utf8), folder: "/cases")
    #expect(session.resources.map(\.path) == ["/cases/data/CLAUDETESTSAMPLE1.bam", "/data/CLAUDETESTSAMPLE2.bam"])
    #expect(session.viewRequest.build == 37)
}

/// A damaged session, or one edited by hand, can hold any number: a region
/// whose numbers are no position is left out, where it crashed REX.
@Test func aRegionPastAnyGenomeIsLeftOut() throws {
    for number in ["1e30", "-1e30", "9223372036854775807", "-9223372036854775808", "\"9223372036854775807\"", "\"many\""] {
        let json = """
        {"locus": "TP53", "tracks": [], "roi": [{"features": [{"chr": "chr17", "start": \(number), "end": \(number)},
                                                             {"chr": "chr17", "start": 0, "end": \(number)},
                                                             {"chr": "chr17", "start": 99, "end": 100.0}]}]}
        """
        #expect(try IGVSession.parse(Data(json.utf8), folder: "/").viewRequest.lines == ["chr17:100"])
        let value = number.replacingOccurrences(of: "\"", with: "")
        let xml = """
        <Session genome="hg38"><Regions><Region chromosome="chr17" start="\(value)" end="\(value)"/>\
        <Region chromosome="chr17" start="99" end="100"/></Regions></Session>
        """
        #expect(try IGVSession.parse(Data(xml.utf8), folder: "/").viewRequest.lines == ["chr17:100"])
    }
}

/// IGV-Web's session: its reference, loci, tracks by URL with their look,
/// and its regions in a set; REX's own JSON is not taken for one.
@Test func anIGVWebSessionOpensAsIGVDesktopsDoes() throws {
    let json = """
    {"version": "2.16.0", "reference": {"id": "hg19"}, "locus": ["TP53", "chr12:25205246-25250929"],
     "tracks": [
       {"type": "sequence"},
       {"type": "alignment", "format": "bam", "url": "gs://bucket/CLAUDETESTSAMPLE1T.bam",
        "indexURL": "gs://bucket/CLAUDETESTSAMPLE1T.bam.bai", "name": "Tumour", "displayMode": "COLLAPSED",
        "colorBy": {"type": "tag", "tag": "HP"}, "groupBy": "strand", "viewAsPairs": false},
       {"type": "variant", "format": "vcf", "url": "calls.vcf.gz", "name": "Calls"},
       {"type": "annotation", "format": "bed", "url": "https://example.org/panel.bed", "name": "Panel"}],
     "roi": [{"name": "Hotspots", "features": [{"chr": "chr17", "start": 7675088, "end": 7675089}]}]}
    """
    let session = try IGVSession.parse(Data(json.utf8), folder: "/cases/web")
    #expect(session.genome == "hg19")
    #expect(session.resources.map(\.path) == ["gs://bucket/CLAUDETESTSAMPLE1T.bam", "/cases/web/calls.vcf.gz",
                                              "https://example.org/panel.bed"])
    #expect(session.names["gs://bucket/CLAUDETESTSAMPLE1T.bam"] == "Tumour")
    let request = session.viewRequest
    #expect(request.files == ["gs://bucket/CLAUDETESTSAMPLE1T.bam", "/cases/web/calls.vcf.gz"])
    #expect(request.indexes["gs://bucket/CLAUDETESTSAMPLE1T.bam"] == "gs://bucket/CLAUDETESTSAMPLE1T.bam.bai")
    #expect(request.locus == "TP53" && request.compare == "chr12:25205246-25250929")
    #expect(request.rowHeight == "collapsed" && request.groupBy == .strand && request.viewAsPairs == false)
    #expect(request.colourBy == nil)
    #expect(request.lines == ["chr17:7675089"])
    #expect(session.featureTracks.map(\.path) == ["https://example.org/panel.bed"])
    #expect(session.notShown == ["colour by tag HP"])

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let web = directory.appendingPathComponent("igv-session.json")
    try json.write(to: web, atomically: true, encoding: .utf8)
    #expect(IGVSession.isSession(path: web.path))
    #expect(throws: IGVSession.Unreadable.self) { try Session.read(from: web.path) }
    let rex = directory.appendingPathComponent("view.rexsession")
    try Session(tabs: [Session.Tab()]).write(to: rex.path)
    #expect(!IGVSession.isSession(path: rex.path))
}

/// A genome given as IGV's genome .json is read for its ID, or else its FASTA.
@Test func anIGVGenomeJSONGivesItsBuildOrItsFasta() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try #"{"id": "hg38", "fastaURL": "hg38.fa"}"#.write(to: directory.appendingPathComponent("hg38.json"),
                                                          atomically: true, encoding: .utf8)
    try #"{"id": "custom", "fastaURL": "refs/custom.fa"}"#.write(to: directory.appendingPathComponent("custom.json"),
                                                                 atomically: true, encoding: .utf8)
    let known = try IGVSession.parse(Data(#"<Session genome="hg38.json"/>"#.utf8), folder: directory.path)
    #expect(known.viewRequest.build == 38)
    let custom = try IGVSession.parse(Data(#"<Session genome="custom.json"/>"#.utf8), folder: directory.path)
    #expect(custom.viewRequest.reference == directory.appendingPathComponent("refs/custom.fa").standardizedFileURL.path)
}

/// A session REX saves draws its reads in IGV as REX drew them, as far as
/// IGV has the same, with its lines as regions of interest, and IGV's words
/// for them come back as REX's.
@Test func aSessionREXSavesCarriesItsLookAndLinesToIGV() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var tab = Session.Tab()
    var bam = Session.File(path: directory.appendingPathComponent("tumour.bam").path)
    bam.name = "Tumour"
    tab.bams = [bam]
    tab.locus = Locus(contig: "chr17", start: 7_668_401, end: 7_687_550)
    tab.build = 38
    tab.display.rowHeight = "4"
    tab.display.colourBy = "strand"
    tab.display.pairs = true
    tab.rules.groupBy = .pairOrientation
    tab.markers = [Session.Marker(contig: "chr17", position: 7_675_087)]
    tab.tables = [Session.Table(file: Session.File(path: directory.appendingPathComponent("copy.seg").path), name: "Copy number",
                                layout: FeatureLayout(contig: 1, start: 2, end: 3, label: 5),
                                columns: ["ID", "chrom", "loc.start", "loc.end", "num.mark", "seg.mean"])]
    let path = directory.appendingPathComponent("view.xml").path
    try Session(tabs: [tab]).write(to: path)
    let text = try String(contentsOfFile: path, encoding: .utf8)
    #expect(text.contains(#"<Track clazz="org.broad.igv.sam.AlignmentTrack" id="tumour.bam" name="Tumour" displayMode="SQUISHED">"#))
    #expect(text.contains(#"<RenderOptions colorOption="READ_STRAND" groupByOption="PAIR_ORIENTATION" viewPairs="true"/>"#))
    #expect(text.contains(#"<Region chromosome="chr17" start="7675087" end="7675088"/>"#))
    #expect(text.contains(#"<Resource path="copy.seg" name="Copy number"/>"#))
    let igv = try IGVSession.read(from: path)
    let request = igv.viewRequest
    #expect(request.rowHeight == "squished" && request.colourBy == "strand" && request.groupBy == .pairOrientation)
    #expect(request.viewAsPairs == true && request.lines == ["chr17:7675088"])
}

/// A session as IGV 2.16 saves and reads one: two loci side by side kept as
/// a gene list with no locus, each where its frame stood, in the numbers
/// Java writes; its regions as <Region>; and the older and odder ways IGV
/// still reads, a label for a name, a writer's type "local", elements in any
/// case, and a genome FASTA and a ~ path from where IGV finds them.
@Test func aSessionAsIGV216SavesAndReadsItOpensWhole() throws {
    let xml = """
    <?xml version="1.0" encoding="UTF-8" standalone="no"?>
    <Session genome="refs/GRCh38.fa" version="8">
        <Resources>
            <Resource path="tumour.bam" type="bam"/>
            <resource label="Normal" path="normal.bam" type="local"/>
            <Resource path="~/Library"/>
        </Resources>
        <Panel name="DataPanel">
            <DataTrack clazz="org.broad.igv.sam.AlignmentTrack" displayMode="COLLAPSED" id="tumour.bam" name="Tumour"/>
        </Panel>
        <Regions>
            <Region chromosome="chr17" description="hotspot" end="7675089" start="7675088"/>
        </Regions>
        <GeneList name="Loci">
    TP53
    KRAS
    <Frame chr="chr17" end="7687538.0" name="TP53" start="7661778.0"/>
            <Frame chr="chr12" end="2.5250929E7" name="KRAS" start="2.5205245E7"/>
        </GeneList>
    </Session>
    """
    let session = try IGVSession.parse(Data(xml.utf8), folder: "/cases/one")
    #expect(session.resources.map(\.path) == ["/cases/one/tumour.bam", "/cases/one/normal.bam",
                                              NSHomeDirectory() + "/Library"])
    #expect(session.resources.map(\.type) == ["bam", nil, nil])
    #expect(session.names == ["/cases/one/tumour.bam": "Tumour", "/cases/one/normal.bam": "Normal"])
    let request = session.viewRequest
    #expect(request.locus == "chr17:7661779-7687538")
    #expect(request.compare == "chr12:25205246-25250929")
    #expect(request.lines == ["chr17:7675089"])
    #expect(request.rowHeight == "collapsed")
    #expect(request.reference == "/cases/one/refs/GRCh38.fa")

    // A gene list without frames opens at the loci it names, and in place
    // of a locus, as IGV opens one.
    let listed = try IGVSession.parse(Data(#"<Session genome="hg38" locus="chr1:1-100"><GeneList name="Loci">TP53 KRAS</GeneList></Session>"#.utf8),
                                      folder: "/cases")
    #expect(listed.viewRequest.locus == "TP53" && listed.viewRequest.compare == "KRAS")
}

/// A session REX saves names every track IGV is to show in a panel, as IGV
/// 2.16 shows no other: the reference's bases and genes, a VCF beside the
/// reads, a BED with the genes. An index named apart is written whole, as
/// IGV takes an index's path as written, and a BEDPE as IGV's own kind.
@Test func aSessionREXSavesNamesEveryTrackForIGV() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let index = directory.appendingPathComponent("indexes/tumour.bam.bai").path
    var bam = Session.File(path: directory.appendingPathComponent("tumour.bam").path, index: index)
    bam.name = "Tumour"
    var tab = Session.Tab()
    tab.bams = [bam]
    tab.variants = [Session.File(path: directory.appendingPathComponent("calls.vcf.gz").path)]
    tab.tables = [Session.Table(file: Session.File(path: directory.appendingPathComponent("panel.bed").path), name: "Panel",
                                layout: FeatureLayout(contig: 0, start: 1, end: 2, label: 3), columns: ["chrom", "start", "end", "name"]),
                  Session.Table(file: Session.File(path: directory.appendingPathComponent("svs.bedpe").path), name: "SVs",
                                layout: FeatureLayout(contig: 0, start: 1, end: 2, label: 6),
                                columns: ["chrom1", "start1", "end1", "chrom2", "start2", "end2", "name"])]
    tab.locus = Locus(contig: "chr17", start: 7_668_401, end: 7_687_550)
    tab.build = 38
    let path = directory.appendingPathComponent("view.xml").path
    try Session(tabs: [tab]).write(to: path)
    let text = try String(contentsOfFile: path, encoding: .utf8)
    #expect(text.contains(#"<Resource path="tumour.bam" index="\#(index)" name="Tumour" type="bam"/>"#))
    #expect(text.contains(#"<Resource path="svs.bedpe" name="SVs"/>"#))
    let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    func at(_ line: String) -> Int? { lines.firstIndex(of: line) }
    let data = at(#"<Panel name="DataPanel">"#), features = at(#"<Panel name="FeaturePanel">"#)
    let vcf = at(#"<Track clazz="org.broad.igv.variant.VariantTrack" id="calls.vcf.gz"/>"#)
    let bedpe = at(#"<Track clazz="org.broad.igv.track.DataSourceTrack" id="svs.bedpe" name="SVs"/>"#)
    let sequence = at(#"<Track clazz="org.broad.igv.track.SequenceTrack" id="Reference sequence"/>"#)
    let genes = at(#"<Track clazz="org.broad.igv.track.FeatureTrack" id="hg38_genes"/>"#)
    let bed = at(#"<Track clazz="org.broad.igv.track.FeatureTrack" id="panel.bed" name="Panel"/>"#)
    #expect([data, vcf, bedpe, features, sequence, genes, bed].allSatisfy { $0 != nil })
    if let data, let vcf, let bedpe, let features, let sequence, let genes, let bed {
        #expect(data < vcf && vcf < bedpe && bedpe < features && features < sequence && sequence < genes && genes < bed)
    }
    #expect(try IGVSession.read(from: path).resources.first?.index == index)

    // A tab without reads leaves its tracks to IGV, with its genome's own.
    var variantsOnly = Session.Tab()
    variantsOnly.variants = tab.variants
    variantsOnly.build = 38
    try Session(tabs: [variantsOnly]).write(to: path)
    #expect(!(try String(contentsOfFile: path, encoding: .utf8)).contains("<Panel"))
}
