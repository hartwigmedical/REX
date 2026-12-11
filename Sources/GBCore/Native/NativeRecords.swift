import Foundation
import CHTSlib

/// BAM records decoded byte for byte as htslib 1.24's bam_read1 and
/// sam_read1 decode them, into the same bam1_t, with the same checks and the
/// same return codes. Everything downstream of a record therefore sees what
/// it would have seen from htslib.
enum NativeRecords {

    /// Reads the record at the stream's position into `record`. Returns what
    /// sam_read1 would: 4 plus the block length, -1 at the end of the file,
    /// -2 or lower on a failure.
    static func read(_ stream: inout NativeStream, into record: UnsafeMutablePointer<bam1_t>,
                     targets: Int32, scratch: UnsafeMutableRawPointer) -> Int32 {
        var end: Int64 = 0
        return read(&stream, into: record, targets: targets, scratch: scratch, endPosition: &end)
    }

    /// As read, also giving where the record ends on the reference, as
    /// bam_endpos would. With `withoutQualities`, a record wholly inside one
    /// block leaves out its base qualities and tags, which a window built
    /// with no tag rules and no bases never reads; with `withoutTags`, its
    /// tags alone, for one that keeps bases and so their qualities.
    /// Everything else is as htslib has it.
    static func read(_ stream: inout NativeStream, into record: UnsafeMutablePointer<bam1_t>,
                     targets: Int32, scratch: UnsafeMutableRawPointer, endPosition: inout Int64,
                     withoutQualities: Bool = false, withoutTags: Bool = false) -> Int32 {
        let status: Int32
        // Most records sit wholly inside one block, and are copied straight
        // out of it. The rest go the long way, a field at a time, as htslib's do.
        if let loaded = stream.loadedBytes, loaded.count >= 4,
           case let blockLength = Int32(littleEndian: loaded.loadUnaligned(as: Int32.self)),
           blockLength >= 32, loaded.count - 4 >= Int(blockLength) {
            status = decodeWhole(loaded.baseAddress!, blockLength: blockLength, into: record,
                                 withoutQualities: withoutQualities, withoutTags: withoutTags,
                                 endPosition: &endPosition)
            stream.consume(4 + Int(blockLength))
        } else {
            status = decode(&stream, into: record, scratch: scratch, endPosition: &endPosition)
        }
        guard status >= 0 else { return status }
        let core = record.pointee.core
        if core.tid >= targets || core.tid < -1 || core.mtid >= targets || core.mtid < -1 {
            errno = ERANGE
            return -3
        }
        return status
    }

    // MARK: - Decoding

    /// The 32 byte fixed part, as bam_read1 unpacks it.
    private static func core(_ x: UnsafeRawPointer) -> bam1_core_t {
        func u32(_ at: Int) -> UInt32 { UInt32(littleEndian: x.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        var core = bam1_core_t()
        core.tid = Int32(bitPattern: u32(0))
        core.pos = hts_pos_t(Int32(bitPattern: u32(4)))
        let x2 = u32(8)
        core.bin = UInt16(truncatingIfNeeded: x2 >> 16)
        core.qual = UInt8(truncatingIfNeeded: x2 >> 8)
        core.l_qname = UInt16(truncatingIfNeeded: x2 & 0xff)
        core.l_extranul = core.l_qname % 4 != 0 ? UInt8(4 - core.l_qname % 4) : 0
        let x3 = u32(12)
        core.flag = UInt16(truncatingIfNeeded: x3 >> 16)
        core.n_cigar = x3 & 0xffff
        core.l_qseq = Int32(bitPattern: u32(16))
        core.mtid = Int32(bitPattern: u32(20))
        core.mpos = hts_pos_t(Int32(bitPattern: u32(24)))
        core.isize = hts_pos_t(Int32(bitPattern: u32(28)))
        return core
    }

    /// bam_read1's size checks: the length of the data the record will hold,
    /// or nil where htslib returns -4.
    private static func dataLength(_ core: bam1_core_t, blockLength: Int32) -> Int? {
        let newLength = UInt32(bitPattern: blockLength - 32) &+ UInt32(core.l_extranul)
        if newLength > UInt32(Int32.max) || core.l_qseq < 0 || core.l_qname < 1 { return nil }
        let needed = (UInt64(core.n_cigar) << 2) + UInt64(core.l_qname) + UInt64(core.l_extranul)
            + ((UInt64(core.l_qseq) + 1) >> 1) + UInt64(core.l_qseq)
        if needed > UInt64(newLength) { return nil }
        return Int(newLength)
    }

    /// A record whose every byte is at `start`, block length first.
    private static func decodeWhole(_ start: UnsafeRawPointer, blockLength: Int32,
                                    into record: UnsafeMutablePointer<bam1_t>, withoutQualities: Bool,
                                    withoutTags: Bool, endPosition: inout Int64) -> Int32 {
        record.pointee.l_data = 0
        let header = core(start + 4)
        record.pointee.core = header
        guard var length = dataLength(header, blockLength: blockLength) else { return -4 }
        let nameLength = Int(header.l_qname)
        let source = start + 36
        // Qualities and tags are left out only where nothing can need them:
        // not beside a CIGAR parked in a CG tag, which a tag holds, nor on a
        // read with an insertion or a deletion that keeps its bases, whose
        // marks an Ultima read's t0 gives.
        if withoutQualities || (withoutTags && !hasIndel(source + nameLength, operations: Int(header.n_cigar))),
           !(header.n_cigar > 0 && isPlaceholder(
            UInt32(littleEndian: source.loadUnaligned(fromByteOffset: nameLength, as: UInt32.self)), header)) {
            length = Int(header.l_extranul) + nameLength + Int(header.n_cigar) * 4 + (Int(header.l_qseq) + 1) / 2
                + (withoutQualities ? 0 : Int(header.l_qseq))
        }
        guard reserve(record, length) else { return -4 }
        record.pointee.l_data = Int32(length)
        record.pointee.data!.update(from: source.assumingMemoryBound(to: UInt8.self), count: nameLength)
        guard terminateName(record, nameLength: nameLength) else { return -4 }
        let rest = Int(record.pointee.l_data) - Int(record.pointee.core.l_qname)
        guard rest >= 0 else { return -4 }
        (UnsafeMutableRawPointer(record.pointee.data!) + Int(record.pointee.core.l_qname))
            .copyMemory(from: source + nameLength, byteCount: rest)
        return finish(record, blockLength: blockLength, endPosition: &endPosition)
    }

    /// Whether a CIGAR, as the file holds it, has an insertion or a deletion.
    @inline(__always)
    private static func hasIndel(_ cigar: UnsafeRawPointer, operations: Int) -> Bool {
        for at in 0..<operations {
            let operation = UInt32(littleEndian: cigar.loadUnaligned(fromByteOffset: at * 4, as: UInt32.self)) & 0xf
            if operation == UInt32(BAM_CINS) || operation == UInt32(BAM_CDEL) { return true }
        }
        return false
    }

    /// A record read a field at a time, for one that runs across blocks.
    private static func decode(_ stream: inout NativeStream, into record: UnsafeMutablePointer<bam1_t>,
                               scratch: UnsafeMutableRawPointer, endPosition: inout Int64) -> Int32 {
        record.pointee.l_data = 0

        let got = stream.read(into: scratch, count: 4)
        if got != 4 { return got == 0 ? -1 : -2 }
        let blockLength = Int32(littleEndian: scratch.loadUnaligned(as: Int32.self))
        if blockLength < 32 { return -4 }
        if stream.read(into: scratch, count: 32) != 32 { return -3 }
        record.pointee.core = core(scratch)

        guard let length = dataLength(record.pointee.core, blockLength: blockLength),
              reserve(record, length) else { return -4 }
        record.pointee.l_data = Int32(length)

        let nameLength = Int(record.pointee.core.l_qname)
        if stream.read(into: record.pointee.data!, count: nameLength) != nameLength { return -4 }
        guard terminateName(record, nameLength: nameLength) else { return -4 }
        let rest = Int(record.pointee.l_data) - Int(record.pointee.core.l_qname)
        if rest < 0 || stream.read(into: record.pointee.data! + Int(record.pointee.core.l_qname), count: rest) != rest {
            return -4
        }
        return finish(record, blockLength: blockLength, endPosition: &endPosition)
    }

    /// Gives a name missing its NUL one, as htslib does, then pads it with
    /// NULs so the CIGAR after it is aligned, as htslib does.
    @inline(__always)
    private static func terminateName(_ record: UnsafeMutablePointer<bam1_t>, nameLength: Int) -> Bool {
        var nameEnd = Int(record.pointee.core.l_qname)
        var padding = Int(record.pointee.core.l_extranul)
        if record.pointee.data[nameLength - 1] != 0 {
            if padding > 0 {
                record.pointee.data[nameEnd] = 0
                nameEnd += 1
                padding -= 1
            } else {
                if record.pointee.l_data > Int32.max - 4 { return false }
                guard reserve(record, Int(record.pointee.l_data) + 4) else { return false }
                record.pointee.l_data += 4
                record.pointee.data[nameEnd] = 0
                nameEnd += 1
                padding = 3
            }
        }
        let data = record.pointee.data!
        for i in 0..<padding { data[nameEnd + i] = 0 }
        record.pointee.core.l_extranul = UInt8(padding)
        record.pointee.core.l_qname = UInt16(nameEnd + padding)
        return true
    }

    /// What bam_read1 does once the bytes are in: moves a long CIGAR back
    /// from its CG tag, recomputes the bin, checks the CIGAR against the
    /// sequence. Where the record ends comes out of the same pass.
    private static func finish(_ record: UnsafeMutablePointer<bam1_t>, blockLength: Int32,
                               endPosition: inout Int64) -> Int32 {
        let operations = Int(record.pointee.core.n_cigar)
        let pos = record.pointee.core.pos
        guard operations > 0 else {
            endPosition = pos + 1
            return 4 + blockLength
        }
        if isPlaceholder(gb_cigar(record)![0], record.pointee.core), moveLongCigar(record) < 0 { return -4 }
        var referenceLength: hts_pos_t = 0, queryLength: hts_pos_t = 0
        let cigar = gb_cigar(record)!
        for k in 0..<Int(record.pointee.core.n_cigar) {
            let type = gb_cigar_type(gb_cigar_op(cigar[k]))
            let length = hts_pos_t(gb_cigar_oplen(cigar[k]))
            if type & 1 != 0 { queryLength += length }
            if type & 2 != 0 { referenceLength += length }
        }
        let flag = record.pointee.core.flag
        if flag & UInt16(BAM_FUNMAP) != 0 || referenceLength == 0 { referenceLength = 1 }
        record.pointee.core.bin = UInt16(truncatingIfNeeded: hts_reg2bin(pos, pos + referenceLength, 14, 5))
        endPosition = pos + referenceLength
        if record.pointee.core.l_qseq > 0 && flag & UInt16(BAM_FUNMAP) == 0
            && queryLength != hts_pos_t(record.pointee.core.l_qseq) {
            return -4
        }
        return 4 + blockLength
    }

    /// htslib's sam_realloc_bam_data: room for `desired` bytes, grown to a
    /// power of two plus 32.
    private static func reserve(_ record: UnsafeMutablePointer<bam1_t>, _ desired: Int) -> Bool {
        guard desired > Int(record.pointee.m_data) else { return true }
        var size = UInt32(truncatingIfNeeded: desired)
        size -= 1
        size |= size >> 1; size |= size >> 2; size |= size >> 4; size |= size >> 8; size |= size >> 16
        size &+= 1
        size &+= 32
        guard Int(size) >= desired, let grown = realloc(record.pointee.data, Int(size)) else { return false }
        record.pointee.data = grown.assumingMemoryBound(to: UInt8.self)
        record.pointee.m_data = size
        return true
    }

    /// The soft clip of the whole sequence that stands in for a CIGAR too
    /// long for the record, which htslib parks in a CG tag.
    private static func isPlaceholder(_ first: UInt32, _ core: bam1_core_t) -> Bool {
        first == UInt32(BAM_CSOFT_CLIP) | UInt32(bitPattern: core.l_qseq) << 4 && core.tid >= 0 && core.pos >= 0
    }

    /// htslib's bam_tag2cigar: a CIGAR too long for the record, parked in a
    /// CG tag behind a placeholder, is moved back where it belongs.
    private static func moveLongCigar(_ record: UnsafeMutablePointer<bam1_t>) -> Int32 {
        let core = record.pointee.core
        guard core.n_cigar > 0, let first = gb_cigar(record), isPlaceholder(first[0], core) else { return 0 }

        let saved = errno
        errno = 0
        guard let tag = bam_aux_get(record, "CG") else {
            if errno != ENOENT { return -1 }
            errno = saved
            return 0
        }
        errno = saved
        guard tag[0] == UInt8(ascii: "B"), tag[1] == UInt8(ascii: "I") || tag[1] == UInt8(ascii: "i") else { return 0 }
        let data = record.pointee.data!
        let realCount = UInt32(tag[2]) | UInt32(tag[3]) << 8 | UInt32(tag[4]) << 16 | UInt32(tag[5]) << 24
        guard realCount >= core.n_cigar, realCount < 1 << 29 else { return 0 }

        let originalLength = Int(record.pointee.l_data)
        let fakeBytes = Int(core.n_cigar) * 4
        let cigarStart = UnsafeRawPointer(first) - UnsafeRawPointer(data)
        let realBytes = Int(realCount) * 4
        let tagStart = UnsafeRawPointer(tag) - UnsafeRawPointer(data) - 2
        let tagEnd = tagStart + 8 + realBytes
        let grown = originalLength + realBytes - fakeBytes
        guard grown <= Int(Int32.max), reserve(record, grown) else { return -1 }
        record.pointee.core.n_cigar = realCount
        let moved = record.pointee.data!
        record.pointee.l_data = Int32(grown)
        memmove(moved + cigarStart + realBytes, moved + cigarStart + fakeBytes, originalLength - (cigarStart + fakeBytes))
        memcpy(moved + cigarStart, moved + (realBytes - fakeBytes) + tagStart + 8, realBytes)
        if originalLength > tagEnd {
            memmove(moved + tagStart + realBytes - fakeBytes, moved + tagEnd + realBytes - fakeBytes, originalLength - tagEnd)
        }
        record.pointee.l_data -= Int32(realBytes + 8)
        return 1
    }
}
