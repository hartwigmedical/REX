import CHTSlib
import Foundation
import Testing
@testable import GBCore

/// Records on a contig of 600 million bases, `places` their first bases.
private func records(at places: [Int], _ body: (inout [UnsafeMutablePointer<bam1_t>], UnsafeMutablePointer<sam_hdr_t>) throws -> Void) throws {
    let text = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:600000000\n"
    let header = try #require(sam_hdr_parse(text.utf8.count, text))
    defer { sam_hdr_destroy(header) }
    var made: [UnsafeMutablePointer<bam1_t>] = []
    defer { made.forEach { bam_destroy1($0) } }
    for place in places {
        let record = try #require(bam_init1())
        made.append(record)
        var line = kstring_t()
        defer { free(line.s) }
        kputs("read\t0\tchr1\t1\t60\t10M\t*\t0\t0\tACGTACGTAC\t*", &line)
        #expect(sam_parse1(&line, header, record) >= 0)
        record.pointee.core.pos = hts_pos_t(place)
    }
    try body(&made, header)
}

private func withFolder(_ body: (String) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: folder) }
    try body(folder)
}

/// A write that fails part way, as on a full disk, leaves the file it was to
/// take the place of as it was, and nothing of its own behind.
@Test func aBamThatCannotBeWrittenWholeLeavesTheEarlierOne() throws {
    try withFolder { folder in
        let path = folder + "/out.bam"
        try records(at: [100]) { records, header in
            _ = try BamWriter.write(&records, header: header, to: path, sources: [])
        }
        let (bam, index) = (try Data(contentsOf: URL(fileURLWithPath: path)), try Data(contentsOf: URL(fileURLWithPath: path + ".bai")))
        // BAM has no room for a place this far along, which a write refuses.
        try records(at: [100, 3_000_000_000]) { records, header in
            do {
                _ = try BamWriter.write(&records, header: header, to: path, sources: [])
                Issue.record("written, though one of its records cannot be")
            } catch is HtsError {}
        }
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bam)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path + ".bai")) == index)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder).sorted() == ["out.bam", "out.bam.bai"])
    }
}

/// A .bai reaches 512 million bases. A BAM past it is written, said to have
/// no index, and the earlier file's is not left beside it.
@Test func aBamThatCannotBeIndexedIsWrittenWithoutAnIndex() throws {
    try withFolder { folder in
        let path = folder + "/out.bam"
        try records(at: [100]) { records, header in
            let first = try BamWriter.write(&records, header: header, to: path, sources: [])
            #expect(first.indexPath == path + ".bai")
        }
        try records(at: [100, 560_000_000]) { records, header in
            let (written, index) = try BamWriter.write(&records, header: header, to: path, sources: [])
            #expect(written == 2 && index == nil)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["out.bam"])
    }
}
