import Foundation
import Testing
import CHTSlib
@testable import GBCore

@Test func readNamesAreFoundOnceEachAndStopAtTheLimit() throws {
    let line = { (name: String, position: Int) in
        "\(name)\t0\tchr1\t\(position)\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*"
    }
    try withBam([line("pairA", 11), line("pairA", 21), line("pairB", 31), line("other", 41),
                 line("pairC", 51)]) { bam in
        let reader = try BamReader(path: bam)
        #expect(try reader.readNames(in: "chr1:1-1000", limit: 8) { $0.hasPrefix("pair") }
                == ["pairA", "pairB", "pairC"])
        #expect(try reader.readNames(in: "chr1:1-1000", limit: 2) { $0.hasPrefix("pair") }
                == ["pairA", "pairB"])
    }
}

@Test func anIndexCopyServesAsTheIndexItWasTakenFrom() throws {
    // What a remote BAM's readers after the first load, rather than the index
    // over the network again.
    let reads = (0..<5).map { "read\($0)\t0\tchr1\t\(10 + $0 * 100)\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*" }
    try withBam(reads) { bam in
        let copy = (bam as NSString).deletingLastPathComponent + "/copy.bai"
        // The index belongs to its reader, so the reader is held while it is written.
        let reader = try BamReader(path: bam)
        try withExtendedLifetime(reader) {
            try BamReader.saveIndexCopy(try reader.loadIndex(), of: bam, indexPath: nil, to: copy)
        }
        #expect(!FileManager.default.fileExists(atPath: copy + ".part"))
        var found = 0
        try BamReader(path: bam, indexPath: copy).forEachRecord(region: "chr1:100-350") { _ in
            found += 1
            return true
        }
        #expect(found == 3)
    }
}

/// A CRAM of `records` against a reference of its own, with its .crai beside
/// it, in a folder of its own for as long as `body` runs.
private func withCram(_ records: [String], _ body: (_ cram: String, _ reference: String) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let reference = directory.appendingPathComponent("reference.fa").path
    try (">chr1\n" + String(repeating: "ACGT", count: 250) + "\n").write(toFile: reference, atomically: true, encoding: .utf8)
    #expect(fai_build(reference) == 0)
    let sam = directory.appendingPathComponent("reads.sam")
    let cram = directory.appendingPathComponent("reads.cram").path
    try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:1000\n" + records.joined(separator: "\n") + "\n")
        .write(to: sam, atomically: true, encoding: .utf8)
    let input = try #require(hts_open(sam.path, "r"))
    defer { hts_close(input) }
    let header = try #require(sam_hdr_read(input))
    defer { sam_hdr_destroy(header) }
    let record = try #require(bam_init1())
    defer { bam_destroy1(record) }
    let output = try #require(hts_open(cram, "wc"))
    // Against the reference here, so nothing is looked up over the network.
    #expect(hts_set_fai_filename(output, reference) == 0)
    #expect(sam_hdr_write(output, header) >= 0)
    while sam_read1(input, header, record) >= 0 {
        #expect(sam_write1(output, header, record) >= 0)
    }
    #expect(hts_close(output) == 0)
    #expect(sam_index_build(cram, 0) == 0)
    try body(cram, reference)
}

@Test func aCramIsReadWithTheIndexItIsGivenWhereverThatIs() throws {
    // As a signed URL's index is named apart from it: the .crai given must be
    // the one htslib reads, for a CRAM as for a BAM.
    let reads = (0..<5).map { "read\($0)\t0\tchr1\t\(10 + $0 * 100)\t60\t10M\t*\t0\t0\tACGTACGTAC\t*" }
    try withCram(reads) { cram, reference in
        let folder = (cram as NSString).deletingLastPathComponent + "/elsewhere"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let index = folder + "/reads.crai"
        try FileManager.default.moveItem(atPath: cram + ".crai", toPath: index)

        let found = try BamReader(path: cram, indexPath: index, referenceFasta: reference)
            .forEachRecord(region: "chr1:100-350") { _ in true }
        #expect(found == 3)

        // With none beside it and none given, the CRAM's own kind is named.
        #expect(failure {
            try BamReader(path: cram, referenceFasta: reference).forEachRecord(region: "chr1:100-350") { _ in true }
        } == "no index (.crai) alongside \(cram)")
        // One given that is not there is named as the index that could not be read.
        #expect(failure {
            try BamReader(path: cram, indexPath: folder + "/gone.crai", referenceFasta: reference)
                .forEachRecord(region: "chr1:100-350") { _ in true }
        } == "could not read the index \(folder)/gone.crai")
    }
}

/// What `body` threw, in words, or nil when it threw nothing.
private func failure(_ body: () throws -> Int) -> String? {
    do {
        _ = try body()
        return nil
    } catch {
        return String(describing: error)
    }
}

@Test func aRemoteFileGivenNoIndexIsReadWithTheOneBesideIt() {
    // Named for htslib, which left to find a remote CRAM's would save it into
    // the working directory first, / for an app opened from Finder.
    #expect(BamReader.indexesBeside("gs://bucket/run/sample.cram", isCram: true)
            == ["gs://bucket/run/sample.cram.crai", "gs://bucket/run/sample.crai"])
    #expect(BamReader.indexesBeside("gs://bucket/run/sample.bam", isCram: false) == ["gs://bucket/run/sample.bam.bai"])
    #expect(BamReader.indexesBeside("https://host/run/sample.cram", isCram: true)
            == ["https://host/run/sample.cram.crai", "https://host/run/sample.crai"])
    // A signed URL's signature is good for its own object alone.
    #expect(BamReader.indexesBeside("https://host/run/sample.cram?X-Goog-Signature=0f", isCram: true).isEmpty)
    // A local file's htslib finds itself, by any of its names.
    #expect(BamReader.indexesBeside("/data/sample.cram", isCram: true).isEmpty)
    #expect(HtsError.indexMissing("https://host/run/sample.cram?X-Goog-Signature=0f").description
            .hasPrefix("no index (.crai) alongside"))
    #expect(HtsError.indexMissing("/data/sample.bam").description == "no index (.bai/.csi) alongside /data/sample.bam")
}
