import Foundation
import Testing
import CHTSlib
@testable import GBCore

/// Rows are packed, and sorted by start at the line, by where each read is
/// drawn from, its clip included. By the aligned start, reverse reads, whose
/// 3' ends are clipped on their left, sank to the bottom of the pile, and
/// forward reads, clipped on their right, rose to the top.
@Test func clippedReadsLeaveTheStrandsMixed() throws {
    // 1,500 pairs over 1 kb, two reads in five clipped 10 to 40 bases at
    // their 3' end, sorted as samtools sorts them, the same every run.
    var seed: UInt64 = 7
    func next(_ range: ClosedRange<Int>) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
    }
    let sequence = String(repeating: "A", count: 100)
    var records: [(position: Int, reverse: Bool, line: String)] = []
    for pair in 0..<1_500 {
        let start = next(1_500...2_500), length = next(250...350)
        let forwardClip = next(1...5) <= 2 ? next(10...40) : 0
        let reverseClip = next(1...5) <= 2 ? next(10...40) : 0
        let mate = start + length - 100 + reverseClip
        let forwardCigar = forwardClip > 0 ? "\(100 - forwardClip)M\(forwardClip)S" : "100M"
        let reverseCigar = reverseClip > 0 ? "\(reverseClip)S\(100 - reverseClip)M" : "100M"
        records.append((start, false, "p\(pair)\t99\tchr1\t\(start)\t60\t\(forwardCigar)\t=\t\(mate)\t\(length)\t\(sequence)\t*"))
        records.append((mate, true, "p\(pair)\t147\tchr1\t\(mate)\t60\t\(reverseCigar)\t=\t\(start)\t-\(length)\t\(sequence)\t*"))
    }
    records.sort { $0.position != $1.position ? $0.position < $1.position : !$0.reverse && $1.reverse }

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sam = folder.appendingPathComponent("reads.sam")
    let bam = folder.appendingPathComponent("reads.bam").path
    try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:10000\n" + records.map(\.line).joined(separator: "\n") + "\n")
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

    let line = 2_000
    let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 1_850, end: 2_150),
                                           sortAt: line)
    // Forward reads take about as many of the top rows as of the bottom ones.
    func forwardShare(_ rows: Range<Int32>) -> Double {
        let reads = (0..<window.count).filter { rows.contains(window.row[$0]) }
        return Double(reads.filter { !window.isReverse($0) }.count) / Double(max(1, reads.count))
    }
    let half = Int32(window.rowCount / 2)
    #expect(abs(forwardShare(0..<half) - forwardShare(half..<Int32(window.rowCount))) < 0.1)
    // At the line, top to bottom, where each read is drawn from never goes back.
    let atLine = (0..<window.count)
        .filter { Int(window.drawnFrom[$0]) <= line && line < Int(window.drawnTo[$0]) }
        .sorted { window.row[$0] < window.row[$1] }
    #expect(atLine.count > 100)
    #expect(zip(atLine, atLine.dropFirst()).allSatisfy { window.drawnFrom[$0] <= window.drawnFrom[$1] })
}
