import AppKit
import Testing
import GBCore
import CHTSlib
@testable import REXApp

/// How many pixels down a column a path fills, drawn on clear.
@MainActor
private func filledRows(x: Int, _ build: (ReadPath) -> Void) -> Int {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 10, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let path = ReadPath()
    build(path)
    NSColor.black.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
    return (0..<10).filter { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0 }.count
}

/// A read's point is within the read: nothing past its end, narrowing to it,
/// and a base's cell there is cut to it too.
@MainActor
@Test func aReadsPointIsWithinTheRead() {
    let read = NSRect(x: 10, y: 0, width: 40, height: 10)
    let right = ReadsPicture.tip(left: 10, right: 50, height: 10, pointsRight: true)
    let left = ReadsPicture.tip(left: 10, right: 50, height: 10, pointsRight: false)
    #expect(filledRows(x: 30) { $0.appendRect(read, within: right) } == 10)
    #expect(filledRows(x: 48) { $0.appendRect(read, within: right) } < 5)
    #expect(filledRows(x: 51) { $0.appendRect(read, within: right) } == 0)
    #expect(filledRows(x: 11) { $0.appendRect(read, within: left) } < 5)
    #expect(filledRows(x: 8) { $0.appendRect(read, within: left) } == 0)
    let cell = NSRect(x: 45, y: 0, width: 5, height: 10)
    #expect(filledRows(x: 48) { $0.appendRect(cell, within: right) } < 5)
    #expect(filledRows(x: 48) { $0.appendRect(cell, within: nil) } == 10)
}

@Suite(.serialized) @MainActor
struct ReadEndTests {
    /// One read at chr1:21, its bases C as the reference's are.
    private func window(_ cigar: String, reverse: Bool) throws -> AlignmentWindow {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sam = folder.appendingPathComponent("reads.sam")
        let bam = folder.appendingPathComponent("reads.bam").path
        let record = "read\t\(reverse ? 16 : 0)\tchr1\t21\t60\t\(cigar)\t*\t0\t0\t\(String(repeating: "C", count: 30))\t*"
        try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:2000\n" + record + "\n")
            .write(to: sam, atomically: true, encoding: .utf8)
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
        return try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 60))
    }

    /// The reads drawn over `shown` on white, 600 points wide.
    private func draw(_ window: AlignmentWindow, _ settings: ViewSettings,
                      shown: Locus = Locus(contig: "chr1", start: 0, end: 60)) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 30,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        let rect = CGRect(x: 0, y: 0, width: 600, height: 30)
        rect.fill()
        let picture = ReadsPicture(data: window, shown: shown, settings: settings,
            reference: Array(repeating: UInt8(ascii: "C"), count: shown.length), ghost: nil,
            width: 600, backingScale: 1, inset: 4,
            letters: LetterMasks.cached(barHeight: max(2, settings.rowHeight.points - 3), scale: 1))
        #expect(picture.draw(in: rect))
        return bitmap
    }

    private func column(_ image: NSBitmapImageRep, x: Int) -> [NSColor?] {
        (0..<image.pixelsHigh).map { image.colorAt(x: x, y: $0) }
    }

    /// Pixels down a column that are not the white the reads are drawn on.
    private func filled(_ image: NSBitmapImageRep, x: Int) -> Int {
        column(image, x: x).filter { $0?.usingColorSpace(.deviceRGB).map { $0.redComponent + $0.greenComponent
            + $0.blueComponent < 2.98 } ?? false }.count
    }

    /// A read points to its end only where no clip shown there carries it on:
    /// the aligned part runs from 200 to 400 points, 10 a base.
    @Test func aClipShownOnTheEndAReadPointsToLeavesItSquare() throws {
        var settings = ViewSettings()
        settings.baseDisplay = .off
        let forwardClipped = try window("20M10S", reverse: false)
        #expect(filled(try draw(forwardClipped, settings), x: 399) == 10)
        settings.showSoftClips = false
        #expect(filled(try draw(forwardClipped, settings), x: 399) < 5)
        settings.showSoftClips = true
        #expect(filled(try draw(try window("10S20M", reverse: false), settings), x: 399) < 5)
        #expect(filled(try draw(try window("10S20M", reverse: true), settings), x: 200) == 10)
        #expect(filled(try draw(try window("20M10S", reverse: true), settings), x: 200) < 5)
    }

    /// Every base of a clip shows with Every base however far out, two bases
    /// a point here, where those matching the reference went.
    @Test func everyBaseOfAClipShowsZoomedOut() throws {
        let reads = try window("10S20M", reverse: false)
        let far = Locus(contig: "chr1", start: 0, end: 1200)
        var settings = ViewSettings()
        settings.clipDetail = .all
        let every = try draw(reads, settings, shown: far)
        settings.clipDetail = .mismatches
        let mismatches = try draw(reads, settings, shown: far)
        #expect(column(every, x: 7) != column(mismatches, x: 7))
        #expect(column(every, x: 15) == column(mismatches, x: 15))
    }
}
