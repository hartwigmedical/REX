import CHTSlib

/// Writes records as a coordinate-sorted, indexed BAM, the one way REX writes
/// alignments, so the read-only rule is checked at the point of writing.
enum BamWriter {
    /// Sorts `records` in place and writes them under `header`, then indexes
    /// the result. Refuses to write over any of `sources` or their indexes.
    static func write(_ records: inout [UnsafeMutablePointer<bam1_t>],
                      header: UnsafeMutablePointer<sam_hdr_t>,
                      to outputPath: String,
                      sources: [String?]) throws -> (written: Int, indexPath: String?) {
        for written in [outputPath, outputPath + ".bai"] {
            try ReadOnly.check(written, against: sources)
        }
        guard let output = hts_open(outputPath, "wb") else {
            throw HtsError.ioFailed("could not open \(outputPath) for writing")
        }
        var closed = false
        defer { if !closed { hts_close(output) } }

        guard sam_hdr_write(output, header) == 0 else {
            throw HtsError.ioFailed("could not write header to \(outputPath)")
        }

        // Unplaced reads, tid -1, go last, as a sorted BAM keeps them. Ties go
        // by name then flag, so the same records always make the same file.
        records.sort {
            let (left, right) = ($0.pointee.core, $1.pointee.core)
            if left.tid != right.tid {
                return left.tid < 0 ? false : right.tid < 0 ? true : left.tid < right.tid
            }
            if left.pos != right.pos { return left.pos < right.pos }
            let names = strcmp(gb_qname($0), gb_qname($1))
            return names != 0 ? names < 0 : left.flag < right.flag
        }

        var written = 0
        for record in records {
            guard sam_write1(output, header, record) >= 0 else {
                throw HtsError.ioFailed("write failed after \(written) records")
            }
            written += 1
        }
        hts_close(output)
        closed = true
        return (written, sam_index_build(outputPath, 0) == 0 ? outputPath + ".bai" : nil)
    }
}
