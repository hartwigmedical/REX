import Foundation
import Testing
import CHTSlib
@testable import GBCore

/// Contigs for the synthetic BAMs: one with a colon in its name, as the HLA
/// contigs have, which htslib's region parser has to tell from a range.
private let contigs: [(name: String, length: Int)] = [
    ("chr1", 400_000), ("chr2", 250_000), ("HLA-A*01:01:01:01", 3_503), ("chrM", 16_569),
]

/// A coordinate sorted BAM of `lines` over `contigs`, indexed with a BAI, or a
/// CSI when `csi`, in a directory of its own for as long as `body` runs.
private func withSyntheticBam(_ lines: [String], csi: Bool = false, _ body: (String) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let sam = directory.appendingPathComponent("reads.sam")
    let bam = directory.appendingPathComponent("reads.bam").path
    let header = "@HD\tVN:1.6\tSO:coordinate\n"
        + contigs.map { "@SQ\tSN:\($0.name)\tLN:\($0.length)\n" }.joined()
        + "@RG\tID:synthetic\tSM:CLAUDETESTSAMPLE1\n"
    try (header + lines.joined(separator: "\n") + "\n").write(to: sam, atomically: true, encoding: .utf8)
    let input = try #require(hts_open(sam.path, "r"))
    defer { hts_close(input) }
    let samHeader = try #require(sam_hdr_read(input))
    defer { sam_hdr_destroy(samHeader) }
    let record = try #require(bam_init1())
    defer { bam_destroy1(record) }
    let output = try #require(hts_open(bam, "wb"))
    #expect(sam_hdr_write(output, samHeader) >= 0)
    while sam_read1(input, samHeader, record) >= 0 {
        #expect(sam_write1(output, samHeader, record) >= 0)
    }
    #expect(hts_close(output) == 0)
    #expect(sam_index_build(bam, csi ? 14 : 0) == 0)
    try body(bam)
}

/// Reads of every shape REX meets: spliced, clipped, gapped, paired and not,
/// secondary, supplementary, duplicate, unmapped but placed beside a mate,
/// names of every length so the padding htslib adds varies, and tags of every
/// type. Sorted by position, as an index needs.
private func syntheticReads(count: Int, seed: UInt64) -> [String] {
    var random = SplitMix64(seed: seed)
    func pick(_ n: Int) -> Int { Int(random.next() % UInt64(n)) }
    let bases = Array("ACGTN")
    var placed: [(tid: Int, pos: Int, line: String)] = []
    for number in 0..<count {
        let tid = pick(10) < 7 ? 0 : pick(contigs.count)
        let length = contigs[tid].length
        let pos = pick(length - 1) + 1
        let name = "r\(number)_" + String(repeating: "x", count: pick(40))
        var flag = pick(4) == 0 ? 0 : 1 | 2 | (pick(2) == 0 ? 64 : 128)
        if pick(2) == 0 { flag |= 16 }
        if pick(20) == 0 { flag |= 256 }
        if pick(25) == 0 { flag |= 2048 }
        if pick(15) == 0 { flag |= 1024 }
        let unmapped = flag & 1 != 0 && pick(30) == 0
        var cigar = "*"
        var queryLength = 20 + pick(130)
        if unmapped {
            flag |= 4
            flag &= ~(256 | 2048)
        } else {
            var parts: [String] = []
            var query = 0
            if pick(4) == 0 { let clip = 1 + pick(30); parts.append("\(clip)S"); query += clip }
            let blocks = 1 + pick(3)
            for block in 0..<blocks {
                let match = 5 + pick(60)
                parts.append("\(match)M")
                query += match
                if block < blocks - 1 {
                    switch pick(3) {
                    case 0: let skip = 1 + pick(pick(10) == 0 ? 200_000 : 2_000); parts.append("\(skip)N")
                    case 1: parts.append("\(1 + pick(6))D")
                    default: let inserted = 1 + pick(6); parts.append("\(inserted)I"); query += inserted
                    }
                }
            }
            if pick(4) == 0 { let clip = 1 + pick(30); parts.append("\(clip)S"); query += clip }
            if pick(20) == 0 { parts.append("\(1 + pick(20))H") }
            cigar = parts.joined()
            queryLength = query
        }
        let sequence = String((0..<queryLength).map { _ in bases[pick(bases.count)] })
        let quality = pick(3) == 0 ? "*" : String((0..<queryLength).map { _ in Character(UnicodeScalar(UInt8(33 + pick(40)))) })
        let mate = flag & 1 != 0 ? "=\t\(max(1, pos + pick(600) - 300))" : "*\t0"
        let insert = flag & 1 != 0 ? pick(1_000) - 500 : 0
        var tags = ["NM:i:\(pick(8))", "RG:Z:synthetic"]
        if pick(3) == 0 { tags.append("AS:i:\(pick(150))") }
        if pick(4) == 0 { tags.append("XS:f:\(Double(pick(1000)) / 10)") }
        if pick(5) == 0 { tags.append("MD:Z:\(pick(100))A\(pick(50))") }
        if pick(8) == 0 { tags.append("ZB:B:s,\(pick(9)),-\(pick(9)),\(pick(9))") }
        if pick(10) == 0 { tags.append("XA:Z:chr2,+\(pick(1000) + 1),\(queryLength)M,\(pick(4));") }
        if pick(12) == 0 { tags.append("ZA:A:\(bases[pick(4)])") }
        let line = [name, "\(flag)", contigs[tid].name, "\(pos)", "\(unmapped ? 0 : pick(61))", cigar, mate,
                    "\(insert)", sequence, quality].joined(separator: "\t") + "\t" + tags.joined(separator: "\t")
        placed.append((tid, pos, line))
    }
    return placed.sorted { ($0.tid, $0.pos) < ($1.tid, $1.pos) }.map(\.line)
}

@Test func theNativeEngineReadsExactlyWhatHtslibReads() throws {
    try withSyntheticBam(syntheticReads(count: 40_000, seed: 7)) { bam in
        let pair = try NativeTruthSet.Pair(path: bam)
        let regions = NativeTruthSet.regions(of: pair, count: 3_000, seed: 11)
            + contigs.map(\.name) + ["HLA-A*01:01:01:01:100-2000", "chr1:399990-400100", "chrM:1-16569"]
        let plans = try NativeTruthSet.plans(pair, regions: regions)
        #expect(plans.failures.isEmpty, "\(plans.failures.prefix(5))")
        let records = try NativeTruthSet.records(pair, regions: regions)
        #expect(records.failures.isEmpty, "\(records.failures.prefix(5))")
        #expect(records.records > 100_000)
        let whole = try NativeTruthSet.wholeFile(pair)
        #expect(whole.failures.isEmpty, "\(whole.failures.prefix(5))")
        #expect(whole.records == 40_000)
    }
}

@Test func windowsFromTheNativeEngineAreTheWindowsFromHtslib() throws {
    try withSyntheticBam(syntheticReads(count: 20_000, seed: 3)) { bam in
        let pair = try NativeTruthSet.Pair(path: bam)
        let windows = try NativeTruthSet.windows(pair, regions: NativeTruthSet.regions(of: pair, count: 60, seed: 5))
        #expect(windows.failures.isEmpty, "\(windows.failures.prefix(5))")
        #expect(windows.records > 10_000)
    }
}

@Test func aCigarTooLongForTheRecordComesBackFromItsCGTag() throws {
    // More than 65535 operations: htslib parks the real CIGAR in a CG tag
    // when writing, and moves it back when reading. So must the native engine.
    let operations = 70_000
    let cigar = String(repeating: "1M1I", count: operations / 2)
    let line = ["long", "0", "chr1", "1000", "60", cigar, "*", "0", "0",
                String(repeating: "A", count: operations), "*"].joined(separator: "\t")
    let neighbours = syntheticReads(count: 200, seed: 9).filter { $0.contains("\tchr2\t") }
    try withSyntheticBam([line] + neighbours) { bam in
        let pair = try NativeTruthSet.Pair(path: bam)
        let records = try NativeTruthSet.records(pair, regions: ["chr1:1-5000", "chr1", "chr2"])
        #expect(records.failures.isEmpty, "\(records.failures)")
        var seen: UInt32 = 0
        try pair.nativeReader.forEachRecord(region: "chr1:1000-1001") { seen = $0.pointee.core.n_cigar; return false }
        #expect(seen == UInt32(operations))
    }
}

@Test func aCsiIndexedBamIsLeftToHtslib() throws {
    try withSyntheticBam(syntheticReads(count: 500, seed: 1), csi: true) { bam in
        let asked = try BamReader(path: bam, engine: .native)
        #expect(asked.engine == .htslib)
    }
}

@Test func theBlockCacheDropsTheLeastRecentlyUsedFirst() throws {
    let cache = NativeBlockCache(budget: 3 * NativeBGZF.maximumBlock)
    let file = NativeFile.Identity(try #require(statOf("/")))
    func block(_ address: Int64) -> NativeBlock {
        NativeBlock(address: address, length: 100, count: 0,
                    bytes: UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))
    }
    for address: Int64 in [0, 100, 200] { cache.insert(block(address), for: .init(file: file, address: address)) }
    #expect(cache.block(.init(file: file, address: 0)) != nil)
    cache.insert(block(300), for: .init(file: file, address: 300))
    #expect(cache.block(.init(file: file, address: 100)) == nil)
    #expect(cache.block(.init(file: file, address: 0)) != nil)
    #expect(cache.block(.init(file: file, address: 300)) != nil)
    #expect(cache.summary.blocks == 3)
}

private func statOf(_ path: String) -> stat? {
    var status = stat()
    return stat(path, &status) == 0 ? status : nil
}
