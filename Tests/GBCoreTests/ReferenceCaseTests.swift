import Foundation
import Testing
import CHTSlib
@testable import GBCore

@Test func softMaskedBasesKeepTheirLowercase() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).fa").path
    try ">chr1\nACGTacgtNN\n".write(toFile: path, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: path); try? FileManager.default.removeItem(atPath: path + ".fai") }
    #expect(fai_build(path) == 0)
    let reference = try ReferenceSequence(path: path)
    #expect(reference.bases(contig: "chr1", start: 2, end: 8).map { String(decoding: $0, as: UTF8.self) } == "GTacgt")
}

/// A remote reference's bases come a chunk at a time and are held once read:
/// any span, across chunks and up to a contig's end, reads as the FASTA has it.
@Test func chunkedBasesReadAsTheFastaHasThem() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).fa").path
    let letters = Array("ACGTacgtN".utf8)
    var state: UInt64 = 42
    let length = 200_000
    let sequence: [UInt8] = (0..<length).map { _ in
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return letters[Int(state >> 33) % letters.count]
    }
    let lines = stride(from: 0, to: length, by: 60).map { String(decoding: sequence[$0..<min(length, $0 + 60)], as: UTF8.self) }
    try (">chr1\n" + lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: path); try? FileManager.default.removeItem(atPath: path + ".fai") }
    #expect(fai_build(path) == 0)
    let direct = try ReferenceSequence(path: path)
    let chunked = try ReferenceSequence(path: path, indexPath: nil, chunked: true)
    let size = ReferenceSequence.chunkSize

    #expect(!chunked.holds(contig: "chr1", start: 0, end: 10))
    for (start, end) in [(0, 10), (size - 5, size + 5), (2 * size - 1, 3 * size + 1), (length - 20, length),
                         (length - 20, length + 50), (0, length)] {
        #expect(chunked.bases(contig: "chr1", start: start, end: end) == direct.bases(contig: "chr1", start: start, end: end),
                "\(start)-\(end)")
    }
    #expect(chunked.holds(contig: "chr1", start: 0, end: length))
    #expect(chunked.bases(contig: "chr2", start: 0, end: 10) == nil)
    #expect(direct.holds(contig: "chr1", start: 0, end: 10))
}

/// A bucket folder's listing gives the FASTA whose .fai sits beside it.
@Test func aFolderListingGivesItsIndexedFasta() {
    let folder = "gs://bucket/ref_genome/"
    #expect(ReferenceFiles.indexedFasta(in: [folder + "genome.dict", folder + "other.fa", folder + "genome.fasta.fai",
                                             folder + "genome.fasta", folder + "genome.fasta.bwt"]) == folder + "genome.fasta")
    #expect(ReferenceFiles.indexedFasta(in: [folder + "genome.fasta", folder + "genome.dict"]) == nil)
    #expect(ReferenceFiles.indexedFasta(in: []) == nil)
}
