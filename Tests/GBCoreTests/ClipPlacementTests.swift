import Testing
@testable import GBCore

// Reads whose soft clips have caught features out. Every feature that reads a
// base at a position must find the one the drawing puts there: a feature that
// places clips its own way fails here, as Sort by base once did.
private let awkward: [(name: String, cigar: String, bases: String)] = [
    ("plain", "12M", "ACGTACGTACGT"),
    ("bothEnds", "3S10M2S", "CGTACGTTGCAACGA"),
    ("hardOutsideSoft", "2H3S10M4S1H", "TTGACCATGCAGTCAAG"),
    ("insertionAfterClip", "3S1I8M", "GCATTACGGATC"),
    ("insertionBeforeClip", "8M2I3S", "ACGGTCAATGCGT"),
    ("deletionBeforeClip", "8M2D2M3S", "TACGGATCCAGTA"),
    ("spliced", "2S5M20N5M3S", "GATTCAGCATGCAAT"),
]

/// Each at 1-based 101, so its alignment starts at 0-based 100.
private func awkwardWindow() throws -> AlignmentWindow {
    var built: AlignmentWindow?
    try withBam(awkward.map { "\($0.name)\t0\tchr1\t101\t60\t\($0.cigar)\t*\t0\t0\t\($0.bases)\t*" }) { bam in
        built = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 400))
    }
    let window = try #require(built)
    try #require(window.count == awkward.count)
    return window
}

private enum Drawn: Equatable {
    case base(queryOffset: Int, clipped: Bool), deletion, skip, nothing
}

/// What the drawing puts at a position: the segment over it, as it is drawn.
private func drawn(_ window: AlignmentWindow, _ i: Int, at position: Int, clips: Bool) -> Drawn {
    for segment in window.segments(i, includeSoftClips: clips)
    where segment.operation != .insertion && segment.referenceStart <= position && position < segment.referenceEnd {
        switch segment.operation {
        case .match, .equal, .diff, .softClip:
            return .base(queryOffset: segment.queryStart + position - segment.referenceStart,
                         clipped: segment.operation == .softClip)
        case .deletion: return .deletion
        case .referenceSkip: return .skip
        default: return .nothing
        }
    }
    return .nothing
}

@Test func everyFeatureReadsTheBaseTheDrawingPutsAtAPosition() throws {
    let window = try awkwardWindow()
    for i in 0..<window.count {
        let name = awkward[i].name
        for clips in [true, false] {
            for position in Int(window.drawnStart(i)) - 2..<Int(window.drawnEnd(i)) + 2 {
                let expected = drawn(window, i, at: position, clips: clips)
                let point = window.point(i, at: position, softClips: clips)
                let rank = window.baseRank(i, at: position, clips: clips)
                switch expected {
                case let .base(offset, clipped):
                    #expect(point == .base(position: position, queryOffset: offset, clipped: clipped),
                            "\(name) at \(position), clips \(clips)")
                    let call = Array("ACGT".utf8).firstIndex(of: window.base(i, queryOffset: offset)) ?? 4
                    #expect(rank == Double(call), "\(name) at \(position), clips \(clips)")
                case .deletion:
                    #expect(point == .deletion(position: position), "\(name) at \(position), clips \(clips)")
                    #expect(rank == 5, "\(name) at \(position), clips \(clips)")
                case .skip:
                    #expect(point == nil, "\(name) at \(position), clips \(clips)")
                    #expect(rank == 6, "\(name) at \(position), clips \(clips)")
                case .nothing:
                    #expect(point == nil, "\(name) at \(position), clips \(clips)")
                    #expect(rank == 7, "\(name) at \(position), clips \(clips)")
                }
            }
        }
        // The span rows are packed by is the span the read is drawn over, clips and all.
        let placed = window.segments(i, includeSoftClips: true)
        #expect(window.drawnStart(i) == Int32(placed.map(\.referenceStart).min() ?? 0), "\(name)")
        #expect(window.drawnEnd(i) == Int32(placed.map(\.referenceEnd).max() ?? 0), "\(name)")
        #expect(window.drawnFrom[i] == window.drawnStart(i) && window.drawnTo[i] == window.drawnEnd(i), "\(name)")
    }
}

@Test func clippedBasesSitBesideTheAlignmentTheyWereClippedFrom() throws {
    let window = try awkwardWindow()
    func index(_ name: String) throws -> Int { try #require(awkward.firstIndex { $0.name == name }) }
    // A hard clip outside a soft one takes no place: the soft clip still leads.
    let hard = try index("hardOutsideSoft")
    #expect(window.drawnStart(hard) == 97 && window.drawnEnd(hard) == 114)
    #expect(window.point(hard, at: 97) == .base(position: 97, queryOffset: 0, clipped: true))
    #expect(window.point(hard, at: 113) == .base(position: 113, queryOffset: 16, clipped: true))
    // An insertion after a clip leaves the clip before the alignment.
    let after = try index("insertionAfterClip")
    #expect(window.point(after, at: 99) == .base(position: 99, queryOffset: 2, clipped: true))
    #expect(window.point(after, at: 100) == .base(position: 100, queryOffset: 4, clipped: false))
    // An insertion or a deletion before a clip leaves it trailing, from where the alignment ends.
    let before = try index("insertionBeforeClip")
    #expect(window.point(before, at: 108) == .base(position: 108, queryOffset: 10, clipped: true))
    let deletion = try index("deletionBeforeClip")
    #expect(window.point(deletion, at: 109) == .deletion(position: 109))
    #expect(window.point(deletion, at: 112) == .base(position: 112, queryOffset: 10, clipped: true))
    // A splice between leaves both clips at their own ends.
    let spliced = try index("spliced")
    #expect(window.point(spliced, at: 98) == .base(position: 98, queryOffset: 0, clipped: true))
    #expect(window.point(spliced, at: 110) == nil && window.baseRank(spliced, at: 110) == 6)
    #expect(window.point(spliced, at: 132) == .base(position: 132, queryOffset: 14, clipped: true))
    // Hidden, a clip has nothing at its place.
    #expect(window.point(hard, at: 97, softClips: false) == nil)
    // Clipped bases are never counted: every read is clipped at 97 to 99, and none at 100.
    let counts = try #require(window.alleleCounts())
    #expect((97...99).allSatisfy { (counts.counts(at: $0) ?? [0]).allSatisfy { $0 == 0 } })
    #expect((counts.counts(at: 100) ?? []).reduce(0, +) > 0)
    #expect(window.baseCounts(at: 98)?.depth == 0)
}
