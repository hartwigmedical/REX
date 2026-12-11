import Foundation
import Testing
@testable import GBCore

/// An insertion is as sure as its least sure base; a deletion as the base
/// after it, the lower of its quality and its t0. Nothing is read from tp.
@Test func anIndelIsAsSureAsItsLeastSureBaseOrTheBaseAfterIt() {
    #expect(IndelQuality.insertion([30, 12, 25].map { UInt8?($0) }) == 12)
    #expect(IndelQuality.insertion([nil, 20]) == 20)
    #expect(IndelQuality.insertion([UInt8?]()) == nil)
    #expect(IndelQuality.deletion(quality: 30, t0: 8) == 8)
    #expect(IndelQuality.deletion(quality: 12, t0: 30) == 12)
    #expect(IndelQuality.deletion(quality: nil, t0: 17) == 17)
    #expect(IndelQuality.deletion(quality: 25, t0: nil) == 25)
    #expect(IndelQuality.deletion(quality: nil, t0: nil) == nil)
    #expect(IndelQuality.fraction(0) == 0)
    #expect(IndelQuality.fraction(20) == 0.5)
    #expect(IndelQuality.fraction(60) == 1)
}

/// Made-up Ultima reads: a window keeps the t0 of a read with an insertion or
/// a deletion, which their marks are drawn from, and of no other read; the
/// native engine keeps the same as htslib, and as PROD's build would.
@Test func aWindowKeepsAnUltimaReadsT0WhereItHasAnIndel() throws {
    let sequence = String(repeating: "ACGT", count: 5)
    let quality = String(repeating: "I", count: 20)
    // t0 30 at every base but 10 at offset 8, the base after the deletion.
    var t0 = Array(repeating: Character("?"), count: 20)
    t0[8] = "+"
    let tags = "\ttp:B:c," + Array(repeating: "0", count: 20).joined(separator: ",") + "\tt0:Z:" + String(t0)
    let records = [
        "plain\t0\tchr1\t100\t60\t20M\t*\t0\t0\t\(sequence)\t\(quality)" + tags,
        "deleted\t0\tchr1\t100\t60\t8M2D12M\t*\t0\t0\t\(sequence)\t\(quality)" + tags,
        "inserted\t16\tchr1\t100\t60\t10M2I8M\t*\t0\t0\t\(sequence)\t\(quality)" + tags,
        "other\t0\tchr1\t100\t60\t8M2D12M\t*\t0\t0\t\(sequence)\t\(quality)",
    ]
    try withBam(records) { bam in
        let locus = Locus(contig: "chr1", start: 0, end: 300)
        let htslib = try BamReader(path: bam, engine: .htslib)
        let window = try AlignmentWindow.fetch(reader: htslib, locus: locus)
        func read(_ name: String) throws -> Int { try #require(window.nameHash.firstIndex(of: NameHash.of(name))) }

        #expect(try !window.keepsT0(read("plain")))
        #expect(try !window.keepsT0(read("other")))
        #expect(try window.keepsT0(read("inserted")))
        let deleted = try read("deleted")
        #expect(window.keepsT0(deleted))
        #expect(window.t0(deleted, queryOffset: 0) == 30)
        #expect(window.t0(deleted, queryOffset: 8) == 10)
        #expect(window.t0(deleted, queryOffset: 20) == nil)
        #expect(IndelQuality.deletion(quality: window.quality(deleted, queryOffset: 8),
                                      t0: window.t0(deleted, queryOffset: 8)) == 10)

        let native = try AlignmentWindow.fetch(reader: BamReader(path: bam, engine: .native), locus: locus)
        #expect(native.firstDifference(from: window) == nil)
        let reference = try ReferenceWindow.build(reader: htslib, locus: locus, safetyCeiling: .max, includeSecondary: true,
                                                  pinned: [], loadSequence: true, rules: ReadRules())
        #expect(reference.difference(from: window, loadSequence: true) == nil)

        // With no bases loaded, as far out, nothing is kept.
        let far = try AlignmentWindow.fetch(reader: htslib, locus: locus, loadSequence: false)
        #expect((0..<far.count).allSatisfy { !far.keepsT0($0) })
    }
}
