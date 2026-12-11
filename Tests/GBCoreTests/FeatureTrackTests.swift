import Foundation
import Testing
@testable import GBCore

private func table(_ text: String, path: String = "rows.tsv") -> FeatureTable {
    FeatureTable.parse(text, path: path)
}

@Test func junctionsArePointsWhicheverWayTheirContigIsNamed() throws {
    // As Esvee's prep writes its junctions: a place and a way it faces.
    let junctions = table("Chromosome\tPosition\tOrientation\tJunctionFrags\n1\t1000\t1\t5\nchr1\t2000\t-1\t3\n")
    // Nothing names a junction, so it is labelled by the way it faces.
    let layout = try #require(FeatureLayout.guess(for: junctions))
    #expect((layout.contig, layout.start, layout.end, layout.label) == (0, 1, nil, 2))
    let track = FeatureTrack(table: junctions, layout: layout)
    let found = track.features(in: Locus(contig: "chr1", start: 0, end: 3000))
    #expect(found.map { "\($0.start)-\($0.end) \($0.label)" } == ["999-1000 1", "1999-2000 -1"])
    #expect(found.allSatisfy { $0.isPoint })
    #expect(track.values(of: found[0]).map(\.value) == ["1", "1000", "1", "5"])
}

@Test func rangesCountFromOneTheirEndsIncluded() throws {
    let ranges = table("Gene\tChrom\tStart\tEnd\nGENEA\tchr2\t100\t10000\nGENEB\tchr2\tnot a number\t5\n")
    let layout = try #require(FeatureLayout.guess(for: ranges))
    #expect((layout.contig, layout.start, layout.end, layout.label) == (1, 2, 3, 0))
    let track = FeatureTrack(table: ranges, layout: layout)
    #expect(track.skipped == 1 && track.count == 1)
    // Found from the middle of a range that starts well before the view.
    let found = try #require(track.features(in: Locus(contig: "2", start: 5000, end: 5100)).first)
    #expect((found.start, found.end, found.label, found.isPoint) == (99, 10000, "GENEA", false))
}

@Test func aBedFileHasNoHeaderAndCountsFromZero() throws {
    let bed = table("chr1\t100\t200\tpeak1\n", path: "peaks.bed")
    #expect(bed.columns == ["column 1", "column 2", "column 3", "column 4"])
    let layout = try #require(FeatureLayout.guess(for: bed))
    let found = FeatureTrack(table: bed, layout: layout).features(in: Locus(contig: "chr1", start: 0, end: 1000))
    #expect(found.map { "\($0.start)-\($0.end) \($0.label)" } == ["100-200 peak1"])
}

@Test func bedDirectivesAndCommentsDoNotBecomeColumns() throws {
    let bed = table("# peaks\ntrack name=peaks\nbrowser position chr1:1-1000\nchr1\t100\t200\tpeak1\n# another comment\nchr1\t300\t400\tpeak2\n", path: "peaks.bed.gz")
    let layout = try #require(FeatureLayout.guess(for: bed))
    let track = FeatureTrack(table: bed, layout: layout)
    #expect(track.skipped == 0)
    #expect(track.features(in: Locus(contig: "chr1", start: 0, end: 1000)).map(\.label) == ["peak1", "peak2"])
}

@Test func invalidTableCoordinatesAreSkippedWithoutOverflow() {
    let rows = table("Chrom\tStart\tEnd\nchr1\t\(Int.min)\t100\nchr1\t0\t100\nchr1\t100\t\(Int.min)\nchr1\t100\t200\n")
    let track = FeatureTrack(table: rows, layout: FeatureLayout(contig: 0, start: 1, end: 2))
    #expect(track.skipped == 3)
    #expect(track.count == 1)
    #expect(track.first?.start == 99)
    let bed = table("chr1\t\(Int.max)\t\(Int.max)\n", path: "peaks.bed")
    let zeroBased = FeatureTrack(table: bed, layout: FeatureLayout(contig: 0, start: 1, end: 2, zeroBased: true))
    #expect(zeroBased.skipped == 1 && zeroBased.count == 0)
}

@Test func aHeadedCompressedBedKeepsZeroBasedCoordinates() throws {
    let bed = table("chrom\tchromStart\tchromEnd\tname\nchr1\t0\t10\tfirst\n", path: "https://example.org/peaks.bed.gz?token=abc")
    let layout = try #require(FeatureLayout.guess(for: bed))
    #expect(layout.zeroBased)
    let track = FeatureTrack(table: bed, layout: layout)
    #expect(track.first?.start == 0 && track.first?.end == 10)
}

@Test func quotedCSVFieldsKeepTheirColumnsAndEscapedQuotes() throws {
    let csv = table("\u{FEFF}Chrom,Start,End,Name,Note\r\nchr1,\"1,000\",2000,\"peak, \"\"one\"\"\",\r\n", path: "peaks.csv")
    #expect(csv.columns == ["Chrom", "Start", "End", "Name", "Note"])
    #expect(csv.rows == [["chr1", "1,000", "2000", "peak, \"one\"", ""]])
    let layout = try #require(FeatureLayout.guess(for: csv))
    let found = FeatureTrack(table: csv, layout: layout).features(in: Locus(contig: "chr1", start: 1500, end: 1600))
    #expect(found.map(\.label) == ["peak, \"one\""])
    #expect(found.first?.start == 999)
}

@Test func quotedCSVNewlinesStayInTheirRecord() {
    let csv = table("## metadata\nChrom,Start,Name\nchr1,10,\"first line\n## still the label\"\n\nchr2,20,last", path: "peaks.csv")
    #expect(csv.rows == [["chr1", "10", "first line\n## still the label"], ["chr2", "20", "last"]])
}

@Test func tsvQuotesAreLiteralAndEmptyFieldsAreKept() {
    let tsv = table("Chrom\tStart\tName\tNote\nchr1\t10\t\"peak\"\t\n")
    #expect(tsv.rows == [["chr1", "10", "\"peak\"", ""]])
}

@Test func aBinaryFileIsNotReadAsATable() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bam.bai").path
    try Data([0x42, 0x41, 0x49, 0x01, 0x19, 0x00, 0x00, 0x00]).write(to: URL(fileURLWithPath: path))
    defer { try? FileManager.default.removeItem(atPath: path) }
    #expect(throws: HtsError.self) { try FeatureTable.load(path) }
}
