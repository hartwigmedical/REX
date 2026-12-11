import AppKit
import Testing
import GBCore
import CHTSlib
@testable import REXApp

/// The depth histogram's lines: the tallest column in view at the top, and
/// round depths below it a label apart, on the track as REX starts, 52
/// points, 48 of them bars.
@Test func depthLinesMarkTheTopAndRoundDepthsALabelApart() {
    #expect(CoverageView.referenceDepths(peak: 30, height: 48, apart: 14) == [10, 20, 30])
    #expect(CoverageView.referenceDepths(peak: 61, height: 48, apart: 14) == [20, 40, 61])
    // 20 would put the lines 11 points apart.
    #expect(CoverageView.referenceDepths(peak: 87, height: 48, apart: 14) == [50, 87])
    // 40 would sit 6 points under the top.
    #expect(CoverageView.referenceDepths(peak: 46, height: 48, apart: 14) == [20, 46])
    #expect(CoverageView.referenceDepths(peak: 1, height: 48, apart: 14) == [1])
    #expect(CoverageView.referenceDepths(peak: 12_000, height: 48, apart: 14) == [5_000, 12_000])
    // A track too short for more than the top, and a view with no reads.
    #expect(CoverageView.referenceDepths(peak: 30, height: 12, apart: 14) == [30])
    #expect(CoverageView.referenceDepths(peak: 0, height: 48, apart: 14) == [])
}

/// Lines cross the track at the top and at round depths, over the bars and
/// past them: 30 reads over chr1:21-40, shown over chr1:1-60, ten points a
/// base, on a track 100 points tall, 84 of them bars over the insertion
/// marks' strip, so a line every 10×.
@MainActor
@Test func depthLinesCrossTheTrack() throws {
    let records = (0..<30).map { "r\($0)\t0\tchr1\t21\t60\t20M\t*\t0\t0\t\(String(repeating: "A", count: 20))\t*" }
    let data = try window(records)

    // 30× at the top of the bars, row 4, and 20× two thirds of the way up, row 32.
    let image = try draw(data, height: 100)
    for row in [4, 32] {
        // Past the reads, a dash every 6 points, 3 wide.
        #expect((480..<540).filter { pixel(image, $0, row) != pixel(image, $0, 50) }.count == 30)
        // Over the 30× bars, a dash and then the bar's own colour.
        #expect(pixel(image, 300, row) != pixel(image, 300, row + 1))
        #expect(pixel(image, 303, row) == pixel(image, 303, row + 1))
    }
    // Nothing between the lines.
    #expect((480..<540).allSatisfy { pixel(image, $0, 50) == pixel(image, $0, 49) })

    // The shortest track keeps the top's line alone.
    let short = try draw(data, height: 16)
    #expect((480..<540).filter { pixel(short, $0, 4) != pixel(short, $0, 10) }.count == 30)
    #expect((0..<16).filter { $0 != 4 }.allSatisfy { y in (480..<540).allSatisfy { pixel(short, $0, y) == pixel(short, 480, 10) } })
}

/// A site where one read inserts has a mark too, fainter than one where
/// enough reads insert, so a click opens it from the histogram: over
/// chr1:1-60, ten points a base, a read inserting after chr1:13 alone and
/// two after chr1:15, of four.
@MainActor
@Test func aLoneReadsInsertionHasAFainterMark() throws {
    let data = try window([
        "a\t0\tchr1\t11\t60\t5M2I5M\t*\t0\t0\tAAAAACCAAAAA\t*",
        "b\t0\tchr1\t11\t60\t5M3I5M\t*\t0\t0\tAAAAACCCAAAAA\t*",
        "c\t0\tchr1\t11\t60\t3M1I7M\t*\t0\t0\tAAACAAAAAAA\t*",
        "d\t0\tchr1\t11\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
    ])
    let view = CoverageView(frame: NSRect(x: 0, y: 0, width: 600, height: 60))
    view.window_ = data
    view.viewLocus = Locus(contig: "chr1", start: 0, end: 60)
    #expect(view.tourPoint(forInsertionAfter: 13)?.x == 130)
    #expect(view.tourPoint(forInsertionAfter: 15)?.x == 150)

    // The marks sit in the strip under the bars, rows 50 to 54: the lone
    // one's lighter than the other, and both apart from the strip between.
    let image = try draw(data, height: 60)
    let lone = pixel(image, 130, 52), recurring = pixel(image, 150, 52), strip = pixel(image, 140, 52)
    #expect(lone != strip && recurring != strip)
    #expect(lone[0..<3].reduce(0, +) > recurring[0..<3].reduce(0, +))

    // With the cut-off at one read, both are dark.
    view.insertionCutoff = InsertionCutoff(reads: 1, percent: 0)
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 60,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(pixel(bitmap, 130, 52) == pixel(bitmap, 150, 52))
}

/// Faint marks that overlap are no darker where they do than one alone:
/// over chr1:1-60 at two points a base, a read inserting after chr1:13 and
/// another after chr1:15, of four, their marks 9 points wide and 4 apart.
@MainActor
@Test func overlappingFaintMarksAreNoDarkerThanOne() throws {
    let data = try window([
        "a\t0\tchr1\t11\t60\t3M1I7M\t*\t0\t0\tAAACAAAAAAA\t*",
        "b\t0\tchr1\t11\t60\t5M1I5M\t*\t0\t0\tAAAAACAAAAA\t*",
        "c\t0\tchr1\t11\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
        "d\t0\tchr1\t11\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
    ])
    // 13's mark alone at x 24, both at x 28, and the strip past them at x 38.
    let image = try draw(data, width: 120, height: 60)
    #expect(pixel(image, 24, 52) != pixel(image, 38, 52))
    #expect(pixel(image, 28, 52) == pixel(image, 24, 52))
}

/// The marks have a strip of their own under the bars, clear of the edge
/// between tracks, while the view is narrow enough for them and the track
/// tall enough to spare it: set by the view alone, so panning never moves
/// the bars.
@Test func insertionMarksHaveAStripUnderTheBars() {
    #expect(CoverageView.markStrip(trackHeight: 52, span: 2_000, uiScale: 1) == 12)
    #expect(CoverageView.markStrip(trackHeight: 52, span: 2_001, uiScale: 1) == 0)
    #expect(CoverageView.markStrip(trackHeight: 31, span: 60, uiScale: 1) == 0)
    // At 130% the edge takes 6.5 points.
    #expect(CoverageView.markStrip(trackHeight: 52, span: 60, uiScale: 1.3) == 14)
}

/// Drawn, on a track 60 points tall: the bars stand on a line at row 48, a
/// mark under it at rows 50 to 54, and the foot left clear, where the edge
/// between tracks resizes them. A track too short for the strip has its
/// bars to its foot and no mark: two reads inserting after chr1:15.
@MainActor
@Test func theBarsStandOnALineOverTheMarks() throws {
    // At 100%, whatever Interface size the person running the tests has set.
    Theme.uiScale = 1
    let data = try window([
        "a\t0\tchr1\t11\t60\t5M2I5M\t*\t0\t0\tAAAAACCAAAAA\t*",
        "b\t0\tchr1\t11\t60\t5M2I5M\t*\t0\t0\tAAAAACCAAAAA\t*",
    ])
    let image = try draw(data, height: 60)
    let background = pixel(image, 500, 30)
    // chr1:13, at x 125: its bar to row 47, the line at 48, apart at 49.
    #expect(pixel(image, 125, 47) != background)
    #expect(pixel(image, 125, 48) != pixel(image, 125, 47) && pixel(image, 125, 48) != background)
    #expect(pixel(image, 125, 49) == background)
    // The line runs on past the reads.
    #expect(pixel(image, 500, 48) == pixel(image, 125, 48))
    // The mark at x 150, and the foot under it clear.
    #expect(pixel(image, 150, 52) != background)
    #expect((55..<60).allSatisfy { pixel(image, 150, $0) == background })

    let short = try draw(data, height: 24)
    #expect(pixel(short, 125, 23) == pixel(short, 125, 20))
    #expect(pixel(short, 150, 21) == pixel(short, 125, 21))
}

/// A click on an open column's mark is for that column, even at its ends,
/// where the faint mark of a site beside it lies under it: at two points a
/// base, a column 30 bases wide after chr1:15 and a lone read's insertion
/// a base on, where the track places their marks.
@Test func aClickOnAnOpenColumnsMarkIsForThatColumn() {
    let column = (site: 15, rect: NSRect(x: 30, y: 50, width: 60, height: 5), faint: false)
    let beside = (site: 16, rect: NSRect(x: 87.5, y: 50, width: 9, height: 5), faint: true)
    // On the column's mark at its end, and just under it.
    #expect(CoverageView.insertionMark(at: NSPoint(x: 88, y: 52), among: [column, beside]) == 15)
    #expect(CoverageView.insertionMark(at: NSPoint(x: 89, y: 57), among: [column, beside]) == 15)
    // Past it, on the faint mark, and on neither.
    #expect(CoverageView.insertionMark(at: NSPoint(x: 93, y: 52), among: [column, beside]) == 16)
    #expect(CoverageView.insertionMark(at: NSPoint(x: 110, y: 52), among: [column, beside]) == nil)
}

/// The coverage track over chr1:1-60, 600 points wide unless said, on a
/// bitmap a pixel a point.
@MainActor
private func draw(_ data: AlignmentWindow, width: Int = 600, height: Int) throws -> NSBitmapImageRep {
    let view = CoverageView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    view.window_ = data
    view.viewLocus = Locus(contig: "chr1", start: 0, end: 60)
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

private func pixel(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
    var values = [Int](repeating: 0, count: 4)
    image.getPixel(&values, atX: x, y: y)
    return values
}

/// Reads on chr1, one a record, as a BAM in a folder of their own, fetched
/// as a window over chr1:1-60.
private func window(_ records: [String]) throws -> AlignmentWindow {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sam = folder.appendingPathComponent("reads.sam")
    let bam = folder.appendingPathComponent("reads.bam").path
    try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:100\n" + records.joined(separator: "\n") + "\n")
        .write(to: sam, atomically: true, encoding: .utf8)
    let input = try #require(hts_open(sam.path, "r"))
    defer { hts_close(input) }
    let header = try #require(sam_hdr_read(input))
    defer { sam_hdr_destroy(header) }
    let record = try #require(bam_init1())
    defer { bam_destroy1(record) }
    let output = try #require(hts_open(bam, "wb"))
    #expect(sam_hdr_write(output, header) >= 0)
    while sam_read1(input, header, record) >= 0 { #expect(sam_write1(output, header, record) >= 0) }
    #expect(hts_close(output) == 0)
    #expect(sam_index_build(bam, 0) == 0)
    return try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 60))
}
