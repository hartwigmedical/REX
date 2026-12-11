import Foundation
import Testing
@testable import GBCore

private func bases(_ count: Int, _ base: Character = "A") -> String { String(repeating: base, count: count) }

/// A proper pair's read with a 200 bp fragment, one with a 500 bp fragment,
/// one whose mate is on chr2, a single 30 bp read, and a clipped split read.
private let reads = [
    "whole\t99\tchr1\t101\t60\t50M\t=\t251\t200\t\(bases(50))\t*\tNM:i:0",
    "long\t99\tchr1\t111\t60\t50M\t=\t561\t500\t\(bases(50))\t*\tNM:i:1",
    "away\t97\tchr1\t121\t60\t50M\tchr2\t100\t0\t\(bases(50))\t*",
    "single\t0\tchr1\t131\t60\t30M\t*\t0\t0\t\(bases(30))\t*",
    "clipped\t0\tchr1\t141\t60\t10S40M\t*\t0\t0\t\(bases(50))\t*\tSA:Z:chr2,100,+,40M10S,60,0;",
]

/// A forward read sequenced as CCCA…ACGT, a reverse one sequenced as
/// CCCA…TTAA and so stored as TTAA…TGGG, and one of A's alone.
private let motifReads = [
    "fwd\t0\tchr1\t101\t60\t20M\t*\t0\t0\tCCCA\(bases(12, "T"))ACGT\t*",
    "rev\t16\tchr1\t111\t60\t20M\t*\t0\t0\tTTAA\(bases(12, "C"))TGGG\t*",
    "plain\t0\tchr1\t121\t60\t20M\t*\t0\t0\t\(bases(20))\t*",
]

/// The reads a filter keeps, by name, from each engine alike.
private func kept(_ records: [String], _ change: (inout ReadRules.Filter) -> Void) throws -> [String] {
    var rules = ReadRules()
    change(&rules.filter)
    let byStart = [100: records[0], 110: records[1], 120: records[2], 130: records[safe: 3], 140: records[safe: 4]]
        .compactMapValues { $0.map { String($0.prefix { $0 != "\t" }) } }
    var found: [[String]] = []
    try withBam(records, contigs: ["chr1", "chr2"]) { bam in
        for engine in [ReadEngine.htslib, .native] {
            let window = try AlignmentWindow.fetch(reader: BamReader(path: bam, engine: engine),
                                                   locus: Locus(contig: "chr1", start: 0, end: 1_000), rules: rules,
                                                   includeUnmapped: false, cacheWindow: false)
            found.append((0..<window.count).compactMap { byStart[Int(window.start[$0])] }.sorted())
        }
    }
    #expect(found.count == 2 && found[0] == found[1])
    return found.first ?? []
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

@Test func filterKeepsOnlyTheReadsAnExpressionPicks() throws {
    #expect(try kept(reads) { $0.onlyExpression = "clip > 0 || has(SA)" } == ["clipped"])
    #expect(try kept(reads) { $0.onlyExpression = "has(SA)" } == ["clipped"])
    #expect(try kept(reads) { $0.onlyExpression = "elsewhere" } == ["away"])
    #expect(try kept(reads) { $0.onlyExpression = "paired && !proper" } == ["away"])
    #expect(try kept(reads) { $0.onlyExpression = "mismatches >= 1" } == ["long"])
    // One that cannot be read hides nothing.
    #expect(try kept(reads) { $0.onlyExpression = "clip >" } == ["away", "clipped", "long", "single", "whole"])
    // Nor does one naming a word that is not a field, a tag or a function,
    // as a mistyped tlen, missing on every read: it hid them all.
    #expect(try kept(reads) { $0.onlyExpression = "tln < 300" } == ["away", "clipped", "long", "single", "whole"])
    // samtools' words.
    #expect(try kept(reads) { $0.onlyExpression = "tlen > 0 && tlen <= 300" } == ["whole"])
    #expect(try kept(reads) { $0.onlyExpression = "sclen > 0 || exists([SA])" } == ["clipped"])
    #expect(try kept(reads) { $0.onlyExpression = "flag.paired && !flag.proper_pair" } == ["away"])
    #expect(try kept(reads) { $0.onlyExpression = "rnext != rname && rnext != \"*\"" } == ["away"])
    #expect(try kept(reads) { $0.onlyExpression = "[NM] >= 1" } == ["long"])
    #expect(try kept(reads) { $0.onlyExpression = "qlen < 40" } == ["single"])
}

@Test func filterKeepsFragmentsAndReadsWithinTheirLengths() throws {
    // A mate elsewhere, or none, has no fragment length to be short by.
    #expect(try kept(reads) { $0.maximumInsertSize = 300 } == ["whole"])
    #expect(try kept(reads) { $0.minimumInsertSize = 300; $0.maximumInsertSize = 600 } == ["long"])
    #expect(try kept(reads) { $0.minimumReadLength = 40 } == ["away", "clipped", "long", "whole"])
    #expect(try kept(reads) { $0.maximumReadLength = 40 } == ["single"])
}

@Test func filterKeepsReadsWithAMotifAsTheyWereSequenced() throws {
    #expect(try kept(motifReads) { $0.motif = "CCCA"; $0.motifPlace = .start } == ["fwd", "rev"])
    #expect(try kept(motifReads) { $0.motif = "CCCA"; $0.motifPlace = .anywhere } == ["fwd", "rev"])
    #expect(try kept(motifReads) { $0.motif = "CCCA"; $0.motifPlace = .end } == [])
    // A reverse read's last base sequenced is its first stored, and the
    // other way round.
    #expect(try kept(motifReads) { $0.motif = "TTAA"; $0.motifPlace = .end } == ["rev"])
    #expect(try kept(motifReads) { $0.motif = "TTAA"; $0.motifPlace = .start } == [])
    #expect(try kept(motifReads) { $0.motif = "ACGT"; $0.motifPlace = .end } == ["fwd"])
    // IUPAC: S is C or G, N any base.
    #expect(try kept(motifReads) { $0.motif = "SSSA"; $0.motifPlace = .start } == ["fwd", "rev"])
    #expect(try kept(motifReads) { $0.motif = "NNNNNNNNNNNNNNNNNNNNN" } == [])
    // A letter IUPAC has not hides nothing.
    #expect(try kept(motifReads) { $0.motif = "CCXA" } == ["fwd", "plain", "rev"])
}

@Test func motifMasksAndTheirComplements() {
    #expect(RecordChecks.masks("acgtn") == [1, 2, 4, 8, 15])
    #expect(RecordChecks.masks("CCXA") == nil)
    #expect([1, 2, 4, 8, 5, 15].map { RecordChecks.complement($0) } == [8, 4, 2, 1, 10, 15])
    #expect(RecordChecks(ReadRules.Filter()) == nil)
}

/// Each kind of read shown, hidden or the only ones shown, under either
/// engine: several on Only show a read of any of them.
@Test func filterShowsHidesOrKeepsOnlyEachKindOfRead() throws {
    #expect(try kept(reads) { $0.set(.hide, for: .clipped) } == ["away", "long", "single", "whole"])
    #expect(try kept(reads) { $0.set(.only, for: .split) } == ["clipped"])
    #expect(try kept(reads) { $0.set(.only, for: .mateElsewhere) } == ["away"])
    #expect(try kept(reads) { $0.set(.only, for: .clipped); $0.set(.only, for: .mateElsewhere) } == ["away", "clipped"])
    #expect(try kept(reads) { $0.set(.hide, for: .mateElsewhere) } == ["clipped", "long", "single", "whole"])
    #expect(try kept(reads) { $0.set(.only, for: .duplicate) } == [])
}

/// A kind's choice reads and writes its own switches, Split asks for the SA
/// tag, and Only Clipped saved from before reads as clipped alone.
@Test func aKindsChoiceReadsAndWritesItsSwitches() throws {
    var filter = ReadRules.Filter()
    #expect(filter.choice(for: .duplicate) == .hide)
    filter.set(.only, for: .duplicate)
    #expect(!filter.hideDuplicates && filter.onlyKinds == [.duplicate])
    filter.set(.show, for: .duplicate)
    #expect(!filter.hideDuplicates && filter.onlyKinds.isEmpty)
    filter.set(.hide, for: .split)
    #expect(filter.hiddenKinds == [.split] && filter.choice(for: .split) == .hide)
    var rules = ReadRules()
    rules.filter = filter
    #expect(rules.requiredTags.contains("SA"))
    #expect(!ReadRules().requiredTags.contains("SA"))
    let older = try JSONDecoder().decode(ReadRules.Filter.self, from: Data(#"{"requireSoftClip": true}"#.utf8))
    #expect(older.onlyKinds == [.clipped] && !older.requireSoftClip && older.choice(for: .clipped) == .only)
}

/// Mate-elsewhere reads are counted always, and split ones once Split is
/// set and their SA tag read, held or left out alike.
@Test func filterCountsSplitAndMateElsewhereReads() throws {
    try withBam(reads, contigs: ["chr1", "chr2"]) { bam in
        for engine in [ReadEngine.htslib, .native] {
            let reader = try BamReader(path: bam, engine: engine)
            let locus = Locus(contig: "chr1", start: 0, end: 1_000)
            let plain = try AlignmentWindow.fetch(reader: reader, locus: locus, cacheWindow: false)
                .filterCounts(over: 0..<1_000)
            #expect(plain.count(of: .mateElsewhere) == 1)
            #expect(plain.count(of: .split) == nil)
            var rules = ReadRules()
            rules.filter.set(.only, for: .split)
            let split = try AlignmentWindow.fetch(reader: reader, locus: locus, rules: rules, cacheWindow: false)
                .filterCounts(over: 0..<1_000)
            #expect(split.count(of: .split) == 1)
            #expect(split.total == plain.total && split.shown == 1)
        }
    }
}
