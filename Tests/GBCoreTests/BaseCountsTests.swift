import Testing
@testable import GBCore

@Test func baseCountsSayWhatEachReadCallsAtAPosition() throws {
    // At 0-based 14: an A forward, a C reverse at Q2, a read deleting it,
    // and one calling A there with an insertion just after.
    try withBam([
        "a\t0\tchr1\t11\t60\t10M\t*\t0\t0\tAAAAAAAAAA\tIIIIIIIIII",
        "c\t16\tchr1\t11\t60\t10M\t*\t0\t0\tAAAACAAAAA\tIIII#IIIII",
        "d\t0\tchr1\t11\t60\t4M1D5M\t*\t0\t0\tAAAAAAAAA\tIIIIIIIII",
        "i\t0\tchr1\t11\t60\t5M1I4M\t*\t0\t0\tAAAAAGAAAA\tIIIIIIIIII",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        let counts = try #require(window.baseCounts(at: 14))
        #expect(counts.forward == [2, 0, 0, 0, 0, 1, 1])
        #expect(counts.reverse == [0, 1, 0, 0, 0, 0, 0])
        // The insertion is beside the base, so not in its depth.
        #expect(counts.depth == 4)
        // The C's quality, # in the record, is kept beside its base.
        let reverse = try #require((0..<window.count).first { window.isReverse($0) })
        #expect(window.quality(reverse, queryOffset: 4) == 2)
        #expect(window.quality(reverse, queryOffset: 3) == 40)
    }
}

@Test func everyBaseOfAWindowIsCountedByTheCallsItsReadsMake() throws {
    try withBam([
        "a\t0\tchr1\t11\t60\t4M\t*\t0\t0\tACGT\tIIII",
        "b\t16\tchr1\t11\t60\t4M\t*\t0\t0\tATGT\tIIII",
        "c\t0\tchr1\t11\t60\t1M1D2M\t*\t0\t0\tAGT\tIII",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        let alleles = try #require(window.alleleCounts())
        #expect(alleles.counts(at: 10) == [3, 0, 0, 0])
        #expect(alleles.counts(at: 11) == [0, 1, 0, 1])
        #expect(alleles.counts(at: 12) == [0, 0, 3, 0])
        #expect(alleles.otherShare(at: 11, reference: UInt8(ascii: "c")) == 0.5)
        #expect(alleles.otherShare(at: 12, reference: UInt8(ascii: "G")) == 0)
        #expect(alleles.otherShare(at: 30, reference: UInt8(ascii: "A")) == nil)
    }
}

@Test func aCallWeighsInAColumnByItsQuality() throws {
    try withBam([
        "a\t0\tchr1\t11\t60\t1M\t*\t0\t0\tA\tI",
        "b\t0\tchr1\t11\t60\t1M\t*\t0\t0\tA\tI",
        "c\t0\tchr1\t11\t60\t1M\t*\t0\t0\tA\tI",
        "d\t0\tchr1\t11\t60\t1M\t*\t0\t0\tC\t5",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        let alleles = try #require(window.alleleCounts())
        #expect(alleles.otherShare(at: 10, reference: UInt8(ascii: "A")) == 0.25)
        // A Q20 C beside three Q40 As: a quarter of the calls, a seventh of their quality.
        #expect(alleles.otherQualityShare(at: 10, reference: UInt8(ascii: "A")) == 20.0 / 140.0)
        #expect(alleles.otherQualityShare(at: 30, reference: UInt8(ascii: "A")) == nil)
    }
}

@Test func alleleSharesWidenBeforeAddingAndIgnoreMissingCalls() {
    let counts = AlleleCounts(start: 40, counts: [.max, .max, 0, 0, 0, 0, 0, 0],
                              qualities: [.max, .max, .max, .max, 0, 0, 0, 0])
    #expect(counts.otherShare(at: 40, reference: UInt8(ascii: "a")) == 0.5)
    #expect(counts.otherQualityShare(at: 40, reference: UInt8(ascii: "T")) == 0.75)
    #expect(counts.otherQualityShare(at: 40, reference: UInt8(ascii: "N")) == nil)
    for position in [39, 41, 42] {
        #expect(counts.otherShare(at: position, reference: UInt8(ascii: "A")) == nil)
        #expect(counts.otherQualityShare(at: position, reference: UInt8(ascii: "A")) == nil)
    }
}
