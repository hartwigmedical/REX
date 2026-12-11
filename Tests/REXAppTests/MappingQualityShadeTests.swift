import AppKit
import Testing
import GBCore
import CHTSlib
@testable import REXApp

/// Shade by, Mapping quality is what fades a read: shading by nothing, every
/// read is solid, where MAPQ below 20 used to fade either way.
@MainActor
@Test func shadingByMappingQualityIsWhatFadesARead() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sam = folder.appendingPathComponent("reads.sam")
    let bam = folder.appendingPathComponent("reads.bam").path
    let sequence = String(repeating: "A", count: 20)
    let records = [0, 10, 60].map { "mapq\($0)\t0\tchr1\t21\t\($0)\t20M\t*\t0\t0\t\(sequence)\t*" }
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
    let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 60))
    let read = Dictionary(uniqueKeysWithValues: (0..<window.count).map { (Int(window.mapq[$0]), $0) })

    /// How far each read's colour is from the background, 1 for its own
    /// colour: shaded reads are mixed with the background, not see-through.
    func strengths(shaded: Bool) -> [Int: CGFloat] {
        var settings = ViewSettings()
        settings.shadeBy = shaded ? .mappingQuality : .none
        let picture = ReadsPicture(data: window, shown: window.locus, settings: settings, reference: nil, ghost: nil,
                                   width: 600, backingScale: 1, inset: 4,
                                   letters: LetterMasks.cached(barHeight: 10, scale: 1))
        settings.shadeBy = .none
        let plain = ReadsPicture(data: window, shown: window.locus, settings: settings, reference: nil, ghost: nil,
                                 width: 600, backingScale: 1, inset: 4,
                                 letters: LetterMasks.cached(barHeight: 10, scale: 1))
        let ground = Theme.background.usingColorSpace(.sRGB)!
        func away(_ colour: NSColor) -> CGFloat {
            let c = colour.usingColorSpace(.sRGB)!
            return abs(c.redComponent - ground.redComponent) + abs(c.greenComponent - ground.greenComponent)
                + abs(c.blueComponent - ground.blueComponent)
        }
        return read.mapValues { away(picture.colourFor(window, $0)) / away(plain.colourFor(window, $0)) }
    }
    #expect(strengths(shaded: false) == [0: 1, 10: 1, 60: 1])
    let shaded = strengths(shaded: true)
    #expect(shaded[60] == 1)
    // MAPQ 0 the palest, filled as every read is: never an outline's faint fill.
    #expect(try #require(shaded[0]) >= 0.25)
    #expect(try #require(shaded[0]) < #require(shaded[10]) && #require(shaded[10]) < 1)
}

/// A read fades with its MAPQ, its hue kept, from its palest at or below the
/// low end of the range set under Shade by, the palest shade of its own
/// colour and never grey, to its strand's colour from the high end, and is
/// still plainly there at its palest. It is how REX starts.
@MainActor
@Test func shadingFollowsItsRangeAndKeepsItsHueAsItFades() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sam = folder.appendingPathComponent("reads.sam")
    let bam = folder.appendingPathComponent("reads.bam").path
    let sequence = String(repeating: "A", count: 20)
    let records = [1, 15, 30, 60].map { "mapq\($0)\t0\tchr1\t21\t\($0)\t20M\t*\t0\t0\t\(sequence)\t*" }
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
    let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 60))
    let read = Dictionary(uniqueKeysWithValues: (0..<window.count).map { (Int(window.mapq[$0]), $0) })

    var settings = ViewSettings()
    #expect(settings.colourBy == .strand && settings.shadeBy == .mappingQuality)
    func colours() -> [Int: NSColor] {
        let picture = ReadsPicture(data: window, shown: window.locus, settings: settings, reference: nil, ghost: nil,
                                   width: 600, backingScale: 1, inset: 4,
                                   letters: LetterMasks.cached(barHeight: 10, scale: 1))
        return read.mapValues { picture.colourFor(window, $0).usingColorSpace(.sRGB)! }
    }
    let full = try #require(colours()[60]), mid = try #require(colours()[30]), palest = try #require(colours()[1])
    // Drawn opaque, paler toward the background as MAPQ falls, the hue kept:
    // greyed to a fifth of its hue, MAPQ 0 read as grey.
    #expect([full, mid, palest].allSatisfy { $0.alphaComponent == 1 })
    let ground = Theme.background.usingColorSpace(.sRGB)!
    func away(_ c: NSColor) -> CGFloat {
        abs(c.redComponent - ground.redComponent) + abs(c.greenComponent - ground.greenComponent)
            + abs(c.blueComponent - ground.blueComponent)
    }
    #expect(away(palest) < away(mid) && away(mid) < away(full))
    #expect(abs(palest.hueComponent - full.hueComponent) < 0.001 && abs(mid.hueComponent - full.hueComponent) < 0.001)
    #expect(palest.saturationComponent > 0.05)

    settings.mappingQualityShade = MappingQualityShade(low: 15, high: 30)
    let ranged = colours()
    #expect(ranged[30] == ranged[60])
    #expect(ranged[15] == ranged[1])
}

/// Every MAPQ in the range has a shade of its own, a straight gradient: in
/// 15 steps, MAPQ 0, 1 and 2 were one colour, and 3 to 6 the next.
@MainActor
@Test func everyMappingQualityInTheRangeHasItsOwnShade() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sam = folder.appendingPathComponent("reads.sam")
    let bam = folder.appendingPathComponent("reads.bam").path
    let sequence = String(repeating: "A", count: 20)
    let records = (0...61).map { "mapq\($0)\t0\tchr1\t21\t\($0)\t20M\t*\t0\t0\t\(sequence)\t*" }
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
    let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 60))
    let read = Dictionary(uniqueKeysWithValues: (0..<window.count).map { (Int(window.mapq[$0]), $0) })
    let picture = ReadsPicture(data: window, shown: window.locus, settings: ViewSettings(), reference: nil, ghost: nil,
                               width: 600, backingScale: 1, inset: 4,
                               letters: LetterMasks.cached(barHeight: 10, scale: 1))
    func shade(_ mapq: Int) throws -> [Int] {
        let index = try #require(read[mapq])
        let colour = try #require(picture.colourFor(window, index).usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { Int(($0 * 100_000).rounded()) }
    }
    #expect(Set(try (0...60).map(shade)).count == 61)
    // From the top of the range, MAPQ 60 as BWA's go, a read is its own colour.
    #expect(try shade(61) == shade(60))
}

/// Reads at chr1:21, one a record, as a BAM in a folder of their own,
/// fetched as a window under these rules.
private func window(_ records: [String], rules: ReadRules = ReadRules()) throws -> AlignmentWindow {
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
    return try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 60),
                                     rules: rules)
}

/// A forward read of 20 A's at chr1:21 with this MAPQ.
private func record(mapq: Int) -> String {
    "mapq\(mapq)\t0\tchr1\t21\t\(mapq)\t20M\t*\t0\t0\t\(String(repeating: "A", count: 20))\t*"
}

/// Shade by is apart from Colour by, as IGV keeps them: a read placed with
/// doubt fades whatever coloured it, a colour rule too.
@MainActor
@Test func shadingFadesEveryColourAndEveryRule() throws {
    var rule = ReadRules.TagRule(tag: "")
    rule.whenExpression = "mapq >= 0"
    rule.colourExpression = "orange"
    var rules = ReadRules()
    rules.tagRules = [rule]
    for (ruled, data) in [(false, try window([record(mapq: 0), record(mapq: 60)])),
                          (true, try window([record(mapq: 0), record(mapq: 60)], rules: rules))] {
        let read = Dictionary(uniqueKeysWithValues: (0..<data.count).map { (Int(data.mapq[$0]), $0) })
        for colourBy in ViewSettings.ColourBy.allCases {
            var settings = ViewSettings()
            settings.colourBy = colourBy
            func colour(_ mapq: Int) throws -> NSColor {
                let picture = ReadsPicture(data: data, shown: data.locus, settings: settings, reference: nil, ghost: nil,
                                           width: 600, backingScale: 1, inset: 4,
                                           letters: LetterMasks.cached(barHeight: 10, scale: 1))
                return picture.colourFor(data, try #require(read[mapq]))
            }
            let shaded = try colour(0), whole = try colour(60)
            settings.shadeBy = .none
            #expect(try shaded != colour(0), "\(colourBy), ruled \(ruled)")
            #expect(try whole == colour(60), "\(colourBy), ruled \(ruled)")
        }
    }
}

/// R1 and R2 of one MAPQ take one colour, whatever colours them: R2 sat a
/// shade lighter, which read as a lower MAPQ.
@MainActor
@Test func firstAndSecondOfAPairTakeOneShade() throws {
    let sequence = String(repeating: "A", count: 20)
    // Both forward, as each says its mate is, so every Colour by takes them alike.
    let data = try window(["first\t65\tchr1\t21\t60\t20M\t=\t41\t40\t\(sequence)\t*",
                           "second\t129\tchr1\t21\t60\t20M\t=\t41\t40\t\(sequence)\t*"])
    let first = try #require((0..<data.count).first { data.isFirstInPair($0) })
    let second = try #require((0..<data.count).first { !data.isFirstInPair($0) })
    for colourBy in ViewSettings.ColourBy.allCases {
        var settings = ViewSettings()
        settings.colourBy = colourBy
        let picture = ReadsPicture(data: data, shown: data.locus, settings: settings, reference: nil, ghost: nil,
                                   width: 600, backingScale: 1, inset: 4,
                                   letters: LetterMasks.cached(barHeight: 10, scale: 1))
        #expect(picture.colourFor(data, first) == picture.colourFor(data, second), "\(colourBy)")
        #expect(picture.colourKind(data, first) == picture.colourKind(data, second), "\(colourBy)")
    }
}

/// Colour by Fragment strand gives both mates their fragment's strand, which
/// is R1's: a forward R1 and its reverse R2 forward, a reverse R1 and its
/// forward R2 reverse, and an R2 with its mate unplaced the other way to its own.
@MainActor
@Test func colourByFragmentStrandGivesBothMatesR1sStrand() throws {
    let sequence = String(repeating: "A", count: 20)
    let data = try window(["reverseR2\t163\tchr1\t11\t60\t20M\t=\t31\t40\t\(sequence)\t*",
                           "forwardR1\t99\tchr1\t21\t60\t20M\t=\t51\t50\t\(sequence)\t*",
                           "reverseR1\t83\tchr1\t31\t60\t20M\t=\t11\t-40\t\(sequence)\t*",
                           "loneR2\t137\tchr1\t41\t60\t20M\t*\t0\t0\t\(sequence)\t*",
                           "forwardR2\t147\tchr1\t51\t60\t20M\t=\t21\t-50\t\(sequence)\t*"])
    func read(at start: Int) throws -> Int { try #require((0..<data.count).first { Int(data.start[$0]) == start - 1 }) }
    var settings = ViewSettings()
    settings.colourBy = .fragmentStrand
    let picture = ReadsPicture(data: data, shown: data.locus, settings: settings, reference: nil, ghost: nil,
                               width: 600, backingScale: 1, inset: 4,
                               letters: LetterMasks.cached(barHeight: 10, scale: 1))
    let forward = picture.colourFor(data, try read(at: 21))
    let reverse = picture.colourFor(data, try read(at: 31))
    #expect(forward == settings.readColours.forward.nsColor)
    #expect(reverse == settings.readColours.reverse.nsColor)
    #expect(picture.colourFor(data, try read(at: 51)) == forward)
    #expect(picture.colourFor(data, try read(at: 11)) == reverse)
    #expect(picture.colourFor(data, try read(at: 41)) == reverse)
}

/// Colour by None draws every read grey, a supplementary too: drawn blue, it
/// passed for a reverse read.
@MainActor
@Test func colourByNoneDrawsEveryReadGrey() throws {
    let sequence = String(repeating: "A", count: 20)
    let data = try window(["read\t0\tchr1\t21\t60\t20M\t*\t0\t0\t\(sequence)\t*",
                           "piece\t2048\tchr1\t21\t60\t20M\t*\t0\t0\t\(sequence)\t*"])
    let read = try #require((0..<data.count).first { !data.isSupplementary($0) })
    let piece = try #require((0..<data.count).first { data.isSupplementary($0) })
    var settings = ViewSettings()
    settings.colourBy = .none
    let picture = ReadsPicture(data: data, shown: data.locus, settings: settings, reference: nil, ghost: nil,
                               width: 600, backingScale: 1, inset: 4,
                               letters: LetterMasks.cached(barHeight: 10, scale: 1))
    #expect(picture.colourFor(data, piece) == picture.colourFor(data, read))
    #expect(picture.colourKind(data, piece) == picture.colourKind(data, read))
}

/// A duplicate shown is drawn as any read of its MAPQ: drawn faint, it read
/// as a lower MAPQ.
@MainActor
@Test func aDuplicateIsDrawnAsAnyRead() throws {
    var rules = ReadRules()
    rules.filter.hideDuplicates = false
    /// The colour at the middle of the one read, drawn on white.
    func drawn(flag: Int) throws -> NSColor? {
        let data = try window(["read\t\(flag)\tchr1\t21\t60\t20M\t*\t0\t0\t\(String(repeating: "A", count: 20))\t*"],
                              rules: rules)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 30,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        CGRect(x: 0, y: 0, width: 600, height: 30).fill()
        let picture = ReadsPicture(data: data, shown: data.locus, settings: ViewSettings(), reference: nil, ghost: nil,
                                   width: 600, backingScale: 1, inset: 4,
                                   letters: LetterMasks.cached(barHeight: 10, scale: 1))
        #expect(picture.draw(in: CGRect(x: 0, y: 0, width: 600, height: 30)))
        // The read runs from 200 to 400 points; down its middle, past the white.
        return (0..<30).compactMap { bitmap.colorAt(x: 300, y: $0) }
            .first { $0.redComponent + $0.greenComponent + $0.blueComponent < 2.98 }
    }
    let read = try #require(try drawn(flag: 0))
    #expect(try drawn(flag: 1024) == read)
}

/// Low standing out, the shading runs the other way, as IGV's Mapping
/// quality low: the reads placed with least certainty whole.
@MainActor
@Test func lowStandingOutTurnsTheShadingRound() throws {
    let data = try window([record(mapq: 0), record(mapq: 30), record(mapq: 60)])
    let read = Dictionary(uniqueKeysWithValues: (0..<data.count).map { (Int(data.mapq[$0]), $0) })
    var settings = ViewSettings()
    func colour(_ mapq: Int) throws -> NSColor {
        let picture = ReadsPicture(data: data, shown: data.locus, settings: settings, reference: nil, ghost: nil,
                                   width: 600, backingScale: 1, inset: 4,
                                   letters: LetterMasks.cached(barHeight: 10, scale: 1))
        return picture.colourFor(data, try #require(read[mapq]))
    }
    let whole = try colour(60), palest = try colour(0)
    settings.shadeBy = .mappingQualityLow
    #expect(try colour(0) == whole)
    #expect(try colour(60) == palest)
    #expect(try colour(30) != whole && colour(30) != palest)
}

/// A range kept before the strip had an end of its own keeps its ends, and
/// an end set for the strip brings the range within it.
@Test func aRangeKeepsItsEndsWithinTheStrip() throws {
    let kept = try JSONDecoder().decode(MappingQualityShade.self, from: Data(#"{"low":5,"high":40}"#.utf8))
    #expect(kept == MappingQualityShade(low: 5, high: 40, top: 60))
    let star = try JSONDecoder().decode(MappingQualityShade.self, from: Data(#"{"low":0,"high":255}"#.utf8))
    #expect(star.top == 255)
    #expect(MappingQualityShade(top: 30, keeping: MappingQualityShade(low: 10, high: 60))
        == MappingQualityShade(low: 10, high: 30, top: 30))
    #expect(MappingQualityShade(top: 30, keeping: MappingQualityShade(low: 40, high: 60))
        == MappingQualityShade(low: 29, high: 30, top: 30))
}
