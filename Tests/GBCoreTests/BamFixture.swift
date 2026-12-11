import Foundation
import Testing
import CHTSlib
@testable import GBCore

/// A coordinate sorted, indexed BAM holding `records`, SAM lines against
/// `contigs`, chr1 alone unless more are named, each of `contigLength` bp, in a
/// directory of its own for as long as `body` runs, with any `header` lines,
/// such as @RG, after the contigs.
func withBam(_ records: [String], contigLength: Int = 1_000, contigs: [String] = ["chr1"],
             header lines: [String] = [], _ body: (String) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let sam = directory.appendingPathComponent("reads.sam")
    let bam = directory.appendingPathComponent("reads.bam").path
    let sequences = contigs.map { "@SQ\tSN:\($0)\tLN:\(contigLength)\n" }.joined()
        + lines.map { $0 + "\n" }.joined()
    try ("@HD\tVN:1.6\tSO:coordinate\n" + sequences + records.joined(separator: "\n") + "\n")
        .write(to: sam, atomically: true, encoding: .utf8)
    let input = try #require(hts_open(sam.path, "r"))
    defer { hts_close(input) }
    let header = try #require(sam_hdr_read(input))
    defer { sam_hdr_destroy(header) }
    let record = try #require(bam_init1())
    defer { bam_destroy1(record) }
    let output = try #require(hts_open(bam, "wb"))
    #expect(sam_hdr_write(output, header) >= 0)
    while sam_read1(input, header, record) >= 0 {
        #expect(sam_write1(output, header, record) >= 0)
    }
    #expect(hts_close(output) == 0)
    #expect(sam_index_build(bam, 0) == 0)
    try body(bam)
}
