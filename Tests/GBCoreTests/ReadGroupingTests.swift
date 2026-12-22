import Testing
@testable import GBCore

private func line(_ name: String, flag: Int = 0, at position: Int, mapq: Int = 60, cigar: String,
                  mate: String = "*", matePosition: Int = 0, bases: String? = nil) -> String {
    let length = cigar.split(whereSeparator: \.isLetter).map { Int($0) ?? 0 }
        .enumerated().reduce(0) { total, part in
            let kinds = cigar.filter(\.isLetter).map(String.init)
            return total + (["M", "I", "S", "=", "X"].contains(kinds[part.offset]) ? part.element : 0)
        }
    return "\(name)\t\(flag)\tchr1\t\(position)\t\(mapq)\t\(cigar)\t\(mate)\t\(matePosition)\t0\t"
        + (bases ?? String(repeating: "A", count: length)) + "\t*"
}

private func window(_ records: [String], rules: ReadRules, at sortLine: Int, reference: UInt8? = nil,
                    softClipsShown: Bool = true,
                    junctions: [Int] = [], junction: ReadRules.JunctionContext = .init()) throws -> AlignmentWindow {
    var built: AlignmentWindow?
    try withBam(records) { bam in
        built = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 400),
                                          rules: rules, sortAt: sortLine, sortReference: reference,
                                          softClipsShown: softClipsShown, junctions: junctions, junction: junction)
    }
    return try #require(built)
}

private func rows(_ window: AlignmentWindow, _ names: [String], _ records: [String]) -> [String: Int32] {
    // Records come back in file order, which is the order they were given.
    Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, window.row[$0.offset]) })
}

@Test func aSortPutsTheRowsInOrderOfTheReadEachHasAtTheLine() throws {
    // Packed by start, one to a row; sorted by MAPQ at the line, highest first.
    let records = [line("low", at: 51, mapq: 10, cigar: "60M"), line("high", at: 61, mapq: 60, cigar: "60M"),
                   line("middle", at: 71, mapq: 30, cigar: "60M")]
    var rules = ReadRules()
    rules.sortKey = .mappingQuality
    rules.sortDescending = true
    let placed = rows(try window(records, rules: rules, at: 100), ["low", "high", "middle"], records)
    #expect(placed == ["high": 0, "middle": 1, "low": 2])
}

@Test func readsAreGroupedByWhatTheySayOfAJunction() throws {
    let records = [
        line("clipped", at: 11, cigar: "5S40M"),
        line("right", at: 71, cigar: "30M20S"),
        line("spans", at: 71, cigar: "60M"),
        line("discordant", flag: 1, at: 81, cigar: "20M", mate: "=", matePosition: 900),
        line("left", at: 101, cigar: "20S30M"),
        line("other", at: 301, cigar: "20M"),
    ]
    var rules = ReadRules()
    rules.groupBy = .junction
    let grouped = try window(records, rules: rules, at: 100)
    #expect(grouped.groups.map(\.name) == ["Split, clipped right", "Split, clipped left", "Clipped elsewhere",
                                           "Discordant pair", "Spans the junction", "Other"])
    #expect(grouped.groups.allSatisfy { $0.reads == 1 })
    #expect(Array(grouped.groupOf) == [3, 0, 5, 4, 1, 6])
    // Each block sits below its own name's row, in the order of the names.
    #expect(grouped.groups.map(\.firstRow) == [1, 3, 5, 7, 9, 11])
}

@Test func aShortDeletionsReadsAreToldByBothItsJunctions() throws {
    // A deletion of 100 to 140: reads split at its first end, at its second,
    // and read whole across it.
    let records = [
        line("before", at: 71, cigar: "30M20S"),
        line("whole", at: 81, cigar: "20M40D20M"),
        line("after", at: 141, cigar: "20S30M"),
    ]
    var rules = ReadRules()
    rules.groupBy = .junction
    let grouped = try window(records, rules: rules, at: 100, junctions: [100, 140])
    #expect(Array(grouped.groupOf) == [0, 2, 1])
    #expect(grouped.groups.map(\.name) == ["Split, clipped right", "Split, clipped left", "Gapped across it"])
}

@Test func readsAreGroupedByTheSideTheyAreClippedOn() throws {
    let records = [line("both", at: 11, cigar: "5S20M5S"), line("left", at: 51, cigar: "5S20M"),
                   line("right", at: 91, cigar: "20M5S"), line("neither", at: 131, cigar: "20M")]
    var rules = ReadRules()
    rules.groupBy = .clips
    let grouped = try window(records, rules: rules, at: 100)
    #expect(Array(grouped.groupOf) == [2, 0, 1, 3])
    #expect(grouped.groups.map(\.name) == ["Clipped left", "Clipped right", "Clipped both sides", "Not clipped"])
}

@Test func aSortByBaseAtTheLinePutsARowsCallInOrder() throws {
    let records = [line("g", at: 1, cigar: "10M", bases: "AAAAAGAAAA"), line("c", at: 1, cigar: "10M", bases: "AAAAACAAAA"),
                   line("a", at: 1, cigar: "10M", bases: "AAAAAAAAAA")]
    var rules = ReadRules()
    rules.sortKey = .base
    let placed = rows(try window(records, rules: rules, at: 5), ["g", "c", "a"], records)
    #expect(placed == ["a": 0, "c": 1, "g": 2])
}

/// As IGV sorts: a call other than the reference first, the commonest of them
/// first, then a deletion, then the reference.
@Test func aSortByBaseWithTheReferencePutsItsCallsLast() throws {
    let records = [line("ref1", at: 1, cigar: "10M", bases: "AAAAAAAAAA"),
                   line("alt1", at: 1, cigar: "10M", bases: "AAAAAGAAAA"),
                   line("other", at: 1, cigar: "10M", bases: "AAAAACAAAA"),
                   line("deleted", at: 1, cigar: "5M2D5M"),
                   line("alt2", at: 1, cigar: "10M", bases: "AAAAAGAAAA"),
                   line("ref2", at: 1, cigar: "10M", bases: "AAAAAAAAAA")]
    var rules = ReadRules()
    rules.sortKey = .base
    let names = ["ref1", "alt1", "other", "deleted", "alt2", "ref2"]
    let placed = rows(try window(records, rules: rules, at: 5, reference: UInt8(ascii: "A")), names, records)
    #expect(placed == ["alt1": 0, "alt2": 1, "other": 2, "deleted": 3, "ref1": 4, "ref2": 5])
    // Without the reference the rarest call comes first, which still puts a
    // variant's reads above the rest.
    let unknown = rows(try window(records, rules: rules, at: 5), names, records)
    #expect(unknown == ["other": 0, "ref1": 1, "ref2": 2, "alt1": 3, "alt2": 4, "deleted": 5])
}

/// A soft clip's bases sort where they are drawn, before the alignment's start
/// or after its end, as an aligned call does; hidden, they are not there.
@Test func aSortByBaseReadsTheSoftClippedBasesDrawnAtTheLine() throws {
    let records = [line("ref", at: 1, cigar: "10M", bases: "AAAAAAAAAA"),
                   line("alt", at: 1, cigar: "10M", bases: "AAAAAGAAAA"),
                   line("clippedRight", at: 1, cigar: "5M5S", bases: "AAAAAGAAAA"),
                   line("clippedLeft", at: 7, cigar: "3S1I6M", bases: "AACTAAAAAA")]
    var rules = ReadRules()
    rules.sortKey = .base
    let names = ["ref", "alt", "clippedRight", "clippedLeft"]
    let placed = rows(try window(records, rules: rules, at: 5, reference: UInt8(ascii: "A")), names, records)
    #expect(placed == ["alt": 0, "clippedRight": 1, "clippedLeft": 2, "ref": 3])
    let hidden = rows(try window(records, rules: rules, at: 5, reference: UInt8(ascii: "A"), softClipsShown: false),
                      names, records)
    #expect(hidden == ["alt": 0, "ref": 1, "clippedRight": 2, "clippedLeft": 3])
}

@Test func aSortByStrandOrClipGoesByTheReadAtTheLine() throws {
    let records = [line("reverse", flag: 16, at: 51, cigar: "60M"), line("short", at: 61, cigar: "5S55M"),
                   line("long", at: 71, cigar: "20S40M")]
    var rules = ReadRules()
    rules.sortKey = .strand
    // Forward first, and the two in the order they are drawn from: long's
    // clip reaches further left than short's.
    #expect(rows(try window(records, rules: rules, at: 100), ["reverse", "short", "long"], records)
            == ["long": 0, "short": 1, "reverse": 2])
    rules.sortKey = .softClip
    #expect(rows(try window(records, rules: rules, at: 100), ["reverse", "short", "long"], records)
            == ["long": 0, "short": 1, "reverse": 2])
}

/// Sorted by fragment strand, the reads of forward fragments come first: an
/// R1 by its own strand, an R2 by its mate's, or the other way to its own with
/// its mate unplaced.
@Test func aSortByFragmentStrandGoesByEachPairsR1() throws {
    let records = [line("r2MateReverse", flag: 161, at: 51, cigar: "60M", mate: "=", matePosition: 300),
                   line("r2Unplaced", flag: 137, at: 56, cigar: "60M"),
                   line("r1Reverse", flag: 81, at: 61, cigar: "60M"),
                   line("r2MateForward", flag: 145, at: 71, cigar: "60M", mate: "=", matePosition: 10),
                   line("single", at: 81, cigar: "60M")]
    var rules = ReadRules()
    rules.sortKey = .fragmentStrand
    let names = ["r2MateReverse", "r2Unplaced", "r1Reverse", "r2MateForward", "single"]
    #expect(rows(try window(records, rules: rules, at: 100), names, records)
            == ["r2MateForward": 0, "single": 1, "r2MateReverse": 2, "r2Unplaced": 3, "r1Reverse": 4])
}

@Test func anOpenedSVsWindowAndOtherEndShapeItsJunctionEvidence() throws {
    let records = [
        // Pairs not properly paired, one mate at the SV's other end, one far off.
        line("across", flag: 1, at: 41, cigar: "20M", mate: "=", matePosition: 300),
        line("elsewhere", flag: 1, at: 51, cigar: "20M", mate: "=", matePosition: 2_400),
        // Clipped five bases from the line: at it only once the tolerance widens.
        line("near", at: 71, cigar: "25M20S"),
    ]
    var rules = ReadRules()
    rules.groupBy = .junction
    let plain = try window(records, rules: rules, at: 100, junctions: [100])
    // Both "Discordant pair" on the flags alone, then "Clipped elsewhere".
    #expect(Array(plain.groupOf) == [4, 4, 3])
    let context = ReadRules.JunctionContext(tolerance: 6, partners: [100: .init(contig: "chr1", position: 301)])
    let opened = try window(records, rules: rules, at: 100, junctions: [100], junction: context)
    // The pair with its mate at the other end; the other, improper somewhere
    // else, falls through to "Other"; and "Split, clipped right".
    #expect(Array(opened.groupOf) == [4, 6, 0])
}

@Test func rowsSortByATagTypedInNumbersFirstThenTextThenNone() throws {
    let lines = [
        "a\t0\tchr1\t101\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*\tXN:i:7",
        "b\t0\tchr1\t102\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*\tXN:i:2",
        "c\t0\tchr1\t103\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
        "d\t0\tchr1\t104\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*\tXN:Z:beta",
        "e\t0\tchr1\t105\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*\tXN:Z:alpha",
    ]
    try withBam(lines) { bam in
        for engine in [ReadEngine.htslib, .native] {
            var rules = ReadRules()
            rules.sortKey = .tag
            rules.sortTag = "XN"
            let window = try AlignmentWindow.fetch(reader: BamReader(path: bam, engine: engine),
                                                   locus: Locus(contig: "chr1", start: 0, end: 300), rules: rules, sortAt: 107)
            let byRow = (0..<window.count).sorted { window.row[$0] < window.row[$1] }.map { window.nameHash[$0] }
            #expect(byRow == ["b", "a", "e", "d", "c"].map(NameHash.of), "\(engine)")
        }
    }
}
