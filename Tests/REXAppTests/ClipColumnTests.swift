import AppKit
import Testing
import GBCore
import CHTSlib
@testable import REXApp

/// A soft clip across a column opened for an insertion leaves the column
/// blank, as the read's aligned bases do: its band ran on through it.
@MainActor
@Test func aClipAcrossAnOpenColumnLeavesItBlank() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sam = folder.appendingPathComponent("reads.sam")
    let bam = folder.appendingPathComponent("reads.bam").path
    // Aligned over 20 to 29, from 0, and clipped over 30 to 39.
    let record = "read\t0\tchr1\t21\t60\t10M10S\t*\t0\t0\t\(String(repeating: "C", count: 20))\t*"
    try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:100\n" + record + "\n").write(to: sam, atomically: true, encoding: .utf8)
    let input = try #require(hts_open(sam.path, "r"))
    defer { hts_close(input) }
    let header = try #require(sam_hdr_read(input))
    defer { sam_hdr_destroy(header) }
    let read = try #require(bam_init1())
    defer { bam_destroy1(read) }
    let output = try #require(hts_open(bam, "wb"))
    #expect(sam_hdr_write(output, header) >= 0)
    while sam_read1(input, header, read) >= 0 { #expect(sam_write1(output, header, read) >= 0) }
    #expect(hts_close(output) == 0)
    #expect(sam_index_build(bam, 0) == 0)
    let shown = Locus(contig: "chr1", start: 0, end: 60)
    let data = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: shown)

    let columns = [InsertionColumn(position: 35, width: 3)]
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 30,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.white.setFill()
    CGRect(x: 0, y: 0, width: 600, height: 30).fill()
    var picture = ReadsPicture(data: data, shown: shown, settings: ViewSettings(),
                               reference: Array(repeating: UInt8(ascii: "C"), count: shown.length), ghost: nil,
                               width: 600, backingScale: 1, inset: 4, letters: LetterMasks.cached(barHeight: 10, scale: 1))
    picture.columns = columns
    #expect(picture.draw(in: CGRect(x: 0, y: 0, width: 600, height: 30)))

    /// Pixels down a column that are not the white the read is drawn on.
    func filled(_ x: CGFloat) -> Int {
        (0..<30).filter { y in
            bitmap.colorAt(x: Int(x), y: y).map { $0.redComponent + $0.greenComponent + $0.blueComponent < 2.98 } ?? false
        }.count
    }
    let scale = Scale(locus: shown, width: 600, columns: columns)
    #expect(filled((scale.right(34) + scale.x(35)) / 2) == 0)
    // The clip either side of the column is drawn.
    #expect(filled((scale.x(32) + scale.right(32)) / 2) > 0)
    #expect(filled((scale.x(37) + scale.right(37)) / 2) > 0)
}

/// The cut-off for marking and opening an insertion keeps to at least one
/// read and a share of the depth from 0 to 100%.
@Test func theInsertionCutoffKeepsWithinItsBounds() {
    #expect(InsertionCutoff() == InsertionCutoff(reads: 2, percent: 5))
    #expect(InsertionCutoff(reads: 0, percent: 150).clamped == InsertionCutoff(reads: 1, percent: 100))
    #expect(InsertionCutoff(reads: 3, percent: -1).clamped == InsertionCutoff(reads: 3, percent: 0))
    #expect(ViewSettings().insertionCutoff == InsertionCutoff())
}
