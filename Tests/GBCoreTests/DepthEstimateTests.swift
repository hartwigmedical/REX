import Testing
@testable import GBCore

/// Reads of 100 varied bases, as many as asked for, starting through a span,
/// so the BAM compresses as a real one does rather than to nothing.
private func reads(_ count: Int, from start: Int, across span: Int, named prefix: String, seed: inout UInt64) -> [String] {
    (0..<count).map { index in
        let sequence = String((0..<100).map { _ -> Character in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Array("ACGT")[Int(seed >> 62)]
        })
        let quality = String((0..<100).map { _ -> Character in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Character(UnicodeScalar(UInt8(35 + (seed >> 59))))
        })
        return "\(prefix)\(index)\t0\tchr1\t\(start + 1 + index * span / count)\t60\t100M\t*\t0\t0\t\(sequence)\t\(quality)"
    }
}

/// Where reads gather the estimate is deep, where they thin out shallow, and
/// where there are none nothing: 4,000 reads in the first 16 kb, about 24×,
/// 1,000 in the sixth, about 6×, and none between.
@Test func theIndexEstimatesWhereReadsGatherAndThinOut() throws {
    var seed: UInt64 = 7
    let records = reads(4_000, from: 0, across: 16_000, named: "deep", seed: &seed)
        + reads(1_000, from: 5 * 16_384, across: 16_000, named: "thin", seed: &seed)
    try withBam(records, contigLength: 200_000) { bam in
        let view = Locus(contig: "chr1", start: 0, end: 200_000)
        let estimate = try #require(try DepthEstimate.estimate(reader: BamReader(path: bam), over: view, name: bam))
        let deep = try #require(estimate.depth(at: 1_000))
        let thin = try #require(estimate.depth(at: 5 * 16_384 + 1_000))
        #expect((15...35).contains(deep), "\(deep)")
        #expect(thin > 0 && deep > 2 * thin, "\(deep) and \(thin)")
        #expect(estimate.depth(at: 3 * 16_384) == 0)
        #expect(estimate.depth(at: 150_000) == 0)
        #expect(estimate.peak(in: view) == deep)
        // A contig the BAM does not have gets none.
        #expect(try DepthEstimate.estimate(reader: BamReader(path: bam), over: Locus(contig: "chr9", start: 0, end: 200_000),
                                           name: bam) == nil)
    }
}
