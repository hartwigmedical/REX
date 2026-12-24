import CHTSlib

/// CIGAR arithmetic over operations as htslib packs them, length << 4 | op, so
/// the pileup, the inspector, export and aggregates all count the same way.
enum Cigar {
    static func operations(of record: UnsafeMutablePointer<bam1_t>) -> UnsafeBufferPointer<UInt32> {
        UnsafeBufferPointer(start: gb_cigar(record), count: Int(gb_n_cigar(record)))
    }

    /// The CIGAR as SAM writes it, such as 3S97M, or * when there is none.
    static func string<C: Sequence>(_ operations: C) -> String where C.Element == UInt32 {
        let text = operations.map {
            "\(gb_cigar_oplen($0))\(AlignmentWindow.CigarOperation(gb_cigar_op($0)).letter)"
        }.joined()
        return text.isEmpty ? "*" : text
    }

    /// A CIGAR as a number, the same from one launch to the next, as a session
    /// keeps it. Never 0, which stands for one not known.
    static func hash<C: Sequence>(_ operations: C) -> UInt32 where C.Element == UInt32 {
        max(1, operations.reduce(0x811c_9dc5) { ($0 ^ $1) &* 0x0100_0193 })
    }

    /// Counts a record's aligned bases into a difference array over `span`: one
    /// more where each aligned block starts and one less just past its end.
    /// Only M, = and X count; a deletion or an N gap has no read bases, and
    /// crediting one would show an intron in RNA as covered.
    static func addAlignedBlocks(of record: UnsafeMutablePointer<bam1_t>,
                                 to delta: inout [Int32], over span: Range<Int>) {
        var reference = Int(record.pointee.core.pos)
        for packed in operations(of: record) {
            let type = gb_cigar_type(gb_cigar_op(packed))
            let length = Int(gb_cigar_oplen(packed))
            guard type & 2 != 0 else { continue }
            if type & 1 != 0 {
                let from = max(reference, span.lowerBound)
                let to = min(reference + length, span.upperBound)
                if from < to {
                    delta[from - span.lowerBound] += 1
                    delta[to - span.lowerBound] -= 1
                }
            }
            reference += length
        }
    }

    /// The same updates as addAlignedBlocks, listed rather than applied, for
    /// a part of a window built apart from the rest: each an offset into the
    /// span, doubled, plus one where it takes one away.
    static func alignedBlockEvents(of record: UnsafeMutablePointer<bam1_t>, over span: Range<Int>,
                                   into events: WindowColumn<Int32>) {
        var reference = Int(record.pointee.core.pos)
        for packed in operations(of: record) {
            let type = gb_cigar_type(gb_cigar_op(packed))
            let length = Int(gb_cigar_oplen(packed))
            guard type & 2 != 0 else { continue }
            if type & 1 != 0 {
                let from = max(reference, span.lowerBound)
                let to = min(reference + length, span.upperBound)
                if from < to {
                    events.append(Int32(from - span.lowerBound) << 1)
                    events.append(Int32(to - span.lowerBound) << 1 | 1)
                }
            }
            reference += length
        }
    }

    static func queryLength<C: Sequence>(_ operations: C) -> Int where C.Element == UInt32 {
        operations.reduce(0) { gb_cigar_type(gb_cigar_op($1)) & 1 != 0 ? $0 + Int(gb_cigar_oplen($1)) : $0 }
    }

    /// Soft clipped bases at each end: the one rule for which clip leads and
    /// which trails, by which AlignmentWindow.place draws them and rows are
    /// packed. An operation that takes no place, on the reference or in the
    /// read, is looked past: a hard clip can sit outside a soft one, as in
    /// 2H3S97M. Hard clipped bases are never counted: they are not in the record.
    static func softClips<C: BidirectionalCollection>(_ operations: C) -> (leading: Int, trailing: Int)
        where C.Element == UInt32 {
        (softClip(operations), softClip(operations.reversed()))
    }

    private static func softClip<S: Sequence>(_ end: S) -> Int where S.Element == UInt32 {
        for packed in end where gb_cigar_type(gb_cigar_op(packed)) != 0 {
            return gb_cigar_op(packed) == UInt32(BAM_CSOFT_CLIP) ? Int(gb_cigar_oplen(packed)) : 0
        }
        return 0
    }
}
