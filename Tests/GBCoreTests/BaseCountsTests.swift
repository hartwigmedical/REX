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

@Test func packedAllelesMatchIndividualCallsAfterClippingAndQualityFiltering() throws {
    try withBam([
        "a\t0\tchr1\t11\t60\t2S3M2I2M1D3M\t*\t0\t0\tGGACGTTACAGT\t!+5I!+5I!+5I",
        "b\t16\tchr1\t11\t60\t3=1X2N5M\t*\t0\t0\tACGTNACGT\t*",
        "c\t0\tchr1\t11\t60\t15M\t*\t0\t0\tACMGRSVTWYHKDBN\t*",
        "d\t0\tchr1\t12\t60\t10M\t*\t0\t0\t*\t*",
    ]) { bam in
        for engine in [ReadEngine.htslib, .native] {
            let reader = try BamReader(path: bam, engine: engine)
            let locus = Locus(contig: "chr1", start: 11, end: 19)
            let window = try AlignmentWindow.fetch(reader: reader, locus: locus)
            for cutoff in [0, 20, 41] {
                var calls = [UInt32](repeating: 0, count: locus.length * 4)
                var sums = calls
                for pos in locus.start..<locus.end {
                    for i in 0..<window.count {
                        guard case .base(_, let query, false) = window.point(i, at: pos),
                              let kind = AlleleCounts.bases.firstIndex(of: window.base(i, queryOffset: query)) else { continue }
                        let q = window.quality(i, queryOffset: query)
                        if let q, q < cutoff { continue }
                        let at = (pos - locus.start) * 4 + kind
                        calls[at] += 1
                        sums[at] += UInt32(max(1, q ?? 1))
                    }
                }
                let actual = window.withAlleles(minimumQuality: cutoff)
                #expect(actual.alleles == AlleleCounts(start: locus.start, counts: calls, qualities: sums))
                #expect(actual.approximateBytes == window.approximateBytes + locus.length * 32)
            }
        }
    }
}

@Test func allelesCountedAcrossCoresMatchEveryReadsOwnCalls() throws {
    // Enough reads to be counted across cores, bunched over a pileup as an
    // exon's are, with clips, an insertion, a deletion, a splice, ambiguous
    // codes and reads without qualities.
    var state: UInt64 = 88
    func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
    }
    let cigars = ["20M", "3S15M2S", "5M2I8M5S", "6M3D14M", "4S6M30N10M", "10=1X9="]
    let letters = Array("ACGTACGTACGTNMRWSY")
    let records = (0..<3_000).map { i -> (Int, String) in
        let position = next(2) == 0 ? 300 + next(20) : 1 + next(600)
        let sequence = String((0..<20).map { _ in letters[next(letters.count)] })
        let scores = next(5) == 0 ? "*" : String((0..<20).map { _ in Character(UnicodeScalar(UInt8(33 + next(42)))) })
        let cigar = cigars[next(cigars.count)]
        return (position, "r\(i)\t\(next(2) * 16)\tchr1\t\(position)\t60\t\(cigar)\t*\t0\t0\t\(sequence)\t\(scores)")
    }.sorted { $0.0 < $1.0 }.map(\.1)
    try withBam(records) { bam in
        let reader = try BamReader(path: bam, engine: .native)
        let locus = Locus(contig: "chr1", start: 0, end: 700)
        let window = try AlignmentWindow.fetch(reader: reader, locus: locus)
        #expect(window.count >= 1_000)
        for cutoff in [0, 20] {
            var calls = [UInt32](repeating: 0, count: locus.length * 4)
            var sums = calls
            for i in 0..<window.count {
                for pos in Int(window.start[i])..<min(Int(window.end[i]), locus.end) {
                    guard case .base(_, let query, false) = window.point(i, at: pos),
                          let kind = AlleleCounts.bases.firstIndex(of: window.base(i, queryOffset: query)) else { continue }
                    let q = window.quality(i, queryOffset: query)
                    if let q, q < cutoff { continue }
                    calls[(pos - locus.start) * 4 + kind] += 1
                    sums[(pos - locus.start) * 4 + kind] += UInt32(max(1, q ?? 1))
                }
            }
            #expect(window.withAlleles(minimumQuality: cutoff).alleles
                    == AlleleCounts(start: locus.start, counts: calls, qualities: sums))
        }
    }
}

@Test func cachedAllelesFollowTheQualityCutoffAndCancelledRequestsDoNotPublish() throws {
    let records = (0..<1024).map { "r\($0)\t0\tchr1\t11\t60\t4M\t*\t0\t0\tACGT\t!+5I" }
    try withBam(records) { bam in
        let reader = try BamReader(path: bam, engine: .native)
        let locus = Locus(contig: "chr1", start: 0, end: 40)
        let plain = try AlignmentWindow.fetch(reader: reader, locus: locus)
        var checks = 0
        #expect(throws: CancellationError.self) {
            try plain.alleleCounts(minimumQuality: 20) {
                checks += 1
                if checks == 2 { throw CancellationError() }
            }
        }
        let filtered = try AlignmentWindow.fetch(reader: reader, locus: locus, alleleMinimumQuality: 20)
        let all = try AlignmentWindow.fetch(reader: reader, locus: locus, alleleMinimumQuality: 0)
        let again = try AlignmentWindow.fetch(reader: reader, locus: locus, alleleMinimumQuality: 20)
        #expect(plain.alleles == nil)
        #expect(filtered.alleles?.counts(at: 10) == [0, 0, 0, 0])
        #expect(filtered.alleles?.counts(at: 12) == [0, 0, 1024, 0])
        #expect(all.alleles?.counts(at: 10) == [1024, 0, 0, 0])
        #expect(again.alleles == filtered.alleles)
        if reader.engine == .native, filtered.approximateBytes <= NativeWindowCache.budget / 2 {
            #expect(again.serial == filtered.serial)
        }
        #expect(throws: CancellationError.self) {
            try AlignmentWindow.fetch(reader: reader, locus: locus, alleleMinimumQuality: 20, shouldStop: { true })
        }
    }
}
