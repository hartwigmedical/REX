import AppKit
import Testing
import GBCore
import CHTSlib
@testable import REXApp

@Suite(.serialized) @MainActor
struct ClipSelectionTests {
    private func withClippedReads(_ body: (AlignmentWindow) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sam = folder.appendingPathComponent("reads.sam")
        let bam = folder.appendingPathComponent("reads.bam").path
        let sequence = String(repeating: "A", count: 40)
        let records = [0, 16].map { "read\($0)\t\($0)\tchr1\t21\t60\t10S20M10S\t*\t0\t0\t\(sequence)\t*" }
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
        let reader = try BamReader(path: bam)
        try body(AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 0, end: 60)))
    }

    private func draw(_ window: AlignmentWindow, settings: ViewSettings) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 60,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        let rect = CGRect(x: 0, y: 0, width: 600, height: 60)
        rect.fill()
        let picture = ReadsPicture(data: window, shown: window.locus, settings: settings,
            reference: Array(repeating: UInt8(ascii: "C"), count: 60), ghost: nil,
            width: 600, backingScale: 1, inset: 4,
            letters: LetterMasks.cached(barHeight: max(2, settings.rowHeight.points - 3), scale: 1))
        #expect(picture.draw(in: rect))
        return bitmap
    }

    private func column(_ image: NSBitmapImageRep, x: Int) -> [NSColor?] {
        (0..<image.pixelsHigh).map { image.colorAt(x: x, y: $0) }
    }

    @Test func selectingEitherStrandIncludesBothVisibleClipsInEveryClipStyle() throws {
        try withClippedReads { window in
            for style in ViewSettings.ClipDetail.allCases {
                for byName in [false, true] {
                    var settings = ViewSettings()
                    settings.clipDetail = style
                    settings.baseDisplay = .all
                    settings.selectionGrabsMates = byName
                    let before = try draw(window, settings: settings)
                    if byName { settings.selected = Set(window.nameHash) }
                    else { settings.selectedRecords = Set((0..<window.count).map { window.recordKey($0) }) }
                    let selected = try draw(window, settings: settings)
                    for x in [150, 300, 450] { #expect(column(before, x: x) != column(selected, x: x)) }
                    #expect(column(before, x: 50) == column(selected, x: 50))
                }
            }
        }
    }

    @Test func hiddenClipsStayOutsideTheSelection() throws {
        try withClippedReads { window in
            var settings = ViewSettings()
            settings.showSoftClips = false
            let before = try draw(window, settings: settings)
            settings.selectionGrabsMates = true
            settings.selected = Set(window.nameHash)
            let selected = try draw(window, settings: settings)
            for x in [150, 450] { #expect(column(before, x: x) == column(selected, x: x)) }
            #expect(column(before, x: 300) != column(selected, x: 300))
        }
    }
}
