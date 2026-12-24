import CHTSlib
import Foundation

/// Writes records as a coordinate-sorted, indexed BAM, the one way REX writes
/// alignments, so the read-only rule is checked at the point of writing.
enum BamWriter {
    /// Sorts `records` in place and writes them under `header`, then indexes
    /// the result. Refuses to write over any of `sources` or their indexes.
    ///
    /// Written whole under a name of its own beside `outputPath`, and put
    /// there only once it is closed: a disk that fills up part way leaves a
    /// file of that name as it was. The index is nil when it could not be
    /// made, and the BAM stands without one.
    static func write(_ records: inout [UnsafeMutablePointer<bam1_t>],
                      header: UnsafeMutablePointer<sam_hdr_t>,
                      to outputPath: String,
                      sources: [String?]) throws -> (written: Int, indexPath: String?) {
        let index = outputPath + ".bai"
        let part = "\(outputPath).\(UUID().uuidString.prefix(8)).part"
        for written in [outputPath, index, part, part + ".bai"] {
            try ReadOnly.check(written, against: sources)
        }
        defer { for left in [part, part + ".bai"] { try? FileManager.default.removeItem(atPath: left) } }
        guard let output = hts_open(part, "wb") else {
            throw HtsError.ioFailed("could not open \(outputPath) for writing")
        }
        var closed = false
        defer { if !closed { hts_close(output) } }

        guard sam_hdr_write(output, header) == 0 else {
            throw HtsError.ioFailed("could not write header to \(outputPath)")
        }

        // Unplaced reads, tid -1, go last, as a sorted BAM keeps them. Ties go
        // by name, flag and then the rest, so the same records always make the
        // same file.
        records.sort {
            let (left, right) = ($0.pointee.core, $1.pointee.core)
            if left.tid != right.tid {
                return left.tid < 0 ? false : right.tid < 0 ? true : left.tid < right.tid
            }
            if left.pos != right.pos { return left.pos < right.pos }
            let names = strcmp(gb_qname($0), gb_qname($1))
            if names != 0 { return names < 0 }
            if left.flag != right.flag { return left.flag < right.flag }
            let (leftLength, rightLength) = ($0.pointee.l_data, $1.pointee.l_data)
            let contents = memcmp($0.pointee.data, $1.pointee.data, Int(min(leftLength, rightLength)))
            return contents != 0 ? contents < 0 : leftLength < rightLength
        }

        for (written, record) in records.enumerated() {
            guard sam_write1(output, header, record) >= 0 else {
                throw HtsError.ioFailed("write failed after \(written) records")
            }
        }
        // The last of it goes to the disk only now.
        closed = true
        guard hts_close(output) >= 0 else {
            throw HtsError.ioFailed("could not finish writing \(outputPath): is the disk full?")
        }

        let indexed = sam_index_build(part, 0) == 0
        // An index already there is the earlier file's, not this one's.
        try? FileManager.default.removeItem(atPath: index)
        try put(part, at: outputPath)
        if indexed { try put(part + ".bai", at: index) }
        return (records.count, indexed ? index : nil)
    }

    /// Moves a finished file to its name, in place of one already there.
    private static func put(_ finished: String, at path: String) throws {
        guard rename(finished, path) == 0 else {
            throw HtsError.ioFailed("could not write \(path): \(String(cString: strerror(errno)))")
        }
    }
}

/// One record told from every other: a read can have two alignments of the
/// same flag from the same base, which only their CIGARs tell apart.
struct RecordIdentity: Hashable {
    private let tid: Int32
    private let position: Int64
    private let flag: UInt16
    /// Its name, CIGAR, bases, qualities and tags, hashed.
    private let contents: Int

    init(_ record: UnsafeMutablePointer<bam1_t>) {
        let read = record.pointee
        (tid, position, flag) = (read.core.tid, Int64(read.core.pos), read.core.flag)
        var hasher = Hasher()
        hasher.combine(bytes: UnsafeRawBufferPointer(start: read.data, count: Int(read.l_data)))
        contents = hasher.finalize()
    }
}
