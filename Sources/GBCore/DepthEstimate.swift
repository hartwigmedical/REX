import CHTSlib
#if canImport(os)
import os
#endif

/// Depth over a view too wide to read every read in, estimated from the
/// index alone: the compressed bytes of reads the index points at in each
/// 16 kb, as many reads as their share of the contig's bytes of the reads the
/// index counts on it, each as long as the reads sampled. Duplicates and
/// secondary alignments count, as the index cannot tell them apart, so it
/// says where reads gather and thin out rather than an exact depth. A BAM's
/// index only: a CRAM's is htslib's own business.
public struct DepthEstimate: Sendable, Equatable {
    /// The index's linear bins, 16 kb each.
    public static let binSize = 16_384

    public let contig: String
    /// The first bin's start, counted from 0.
    public let firstBin: Int
    public let depths: [Double]

    /// The depth over a position, counted from 0, or nil outside the bins.
    public func depth(at position: Int) -> Double? {
        guard position >= firstBin else { return nil }
        let bin = (position - firstBin) / Self.binSize
        return depths.indices.contains(bin) ? depths[bin] : nil
    }

    /// The deepest bin over a view.
    public func peak(in view: Locus) -> Double {
        guard view.contig == contig else { return 0 }
        let from = max(0, (view.start - firstBin) / Self.binSize)
        let to = min(depths.count, (view.end - firstBin) / Self.binSize + 1)
        return from < to ? depths[from..<to].max() ?? 0 : 0
    }

    /// What is worked out once for one opening of a BAM: each contig's bin
    /// offsets, as a whole chromosome's takes thousands of index lookups, and
    /// the reads' length. By the BAM's path alone, one written over and
    /// opened again was drawn with the depths of the file before it.
    private struct Worked {
        let opening: Int
        var offsets: [Int32: [UInt64]] = [:]
        var readLength: Int?
    }
    private static let worked = OSAllocatedUnfairLock(uncheckedState: [String: Worked]())

    private static func kept(for reader: BamReader) -> Worked? {
        worked.withLockUnchecked { $0[reader.path] }.flatMap { $0.opening == reader.opening ? $0 : nil }
    }

    private static func keep(for reader: BamReader, _ change: (inout Worked) -> Void) {
        worked.withLockUnchecked { all in
            // One of a file let go of since is not worth keeping.
            guard (all[reader.path]?.opening ?? 0) <= reader.opening else { return }
            var mine = all[reader.path].flatMap { $0.opening == reader.opening ? $0 : nil } ?? Worked(opening: reader.opening)
            change(&mine)
            all[reader.path] = mine
        }
    }

    /// The estimate over a view, nil where there is none to make: a CRAM, a
    /// contig the BAM does not have, or one the index counts no reads on.
    public static func estimate(reader: BamReader, over view: Locus) throws -> DepthEstimate? {
        guard !reader.isCram, let tid = reader.referenceId(view.contig) else { return nil }
        let index = try reader.loadIndex()
        var mapped: UInt64 = 0, unmapped: UInt64 = 0
        guard hts_idx_get_stat(index, tid, &mapped, &unmapped) == 0, mapped > 0 else { return nil }
        let starts: [UInt64]
        if let kept = kept(for: reader)?.offsets[tid] {
            starts = kept
        } else {
            let made = binStarts(index: index, tid: tid, length: reader.referenceLength(tid))
            keep(for: reader) { $0.offsets[tid] = made }
            starts = made
        }
        guard starts.count > 1, let first = starts.first, let last = starts.last, last > first else { return nil }
        let readLength = try sampledReadLength(reader: reader, view: view)
        // A bin's bytes over the contig's, as a share of the reads it holds.
        let bytesPerRead = Double(last - first) / Double(mapped)
        let from = max(0, view.start / binSize), to = min(starts.count - 1, view.end / binSize + 1)
        guard from < to else { return nil }
        let depths = (from..<to).map { bin -> Double in
            let bytes = starts[bin + 1] > starts[bin] ? Double(starts[bin + 1] - starts[bin]) : 0
            return bytes / bytesPerRead * Double(readLength) / Double(binSize)
        }
        return DepthEstimate(contig: view.contig, firstBin: from * binSize, depths: depths)
    }

    /// Where each bin's reads start in the file, compressed, and where the
    /// last one's end: the first chunk the index gives for each bin. A bin with
    /// no reads starts where the next does, so it holds no bytes.
    static func binStarts(index: OpaquePointer, tid: Int32, length: Int) -> [UInt64] {
        let bins = (length + binSize - 1) / binSize
        var starts = [UInt64?](repeating: nil, count: bins + 1)
        /// The chunks the index gives for a span, as compressed offsets.
        func chunks(_ start: Int, _ end: Int) -> [(start: UInt64, end: UInt64)] {
            guard let iterator = sam_itr_queryi(index, tid, hts_pos_t(start), hts_pos_t(end)) else { return [] }
            defer { hts_itr_destroy(iterator) }
            let found = iterator.pointee
            guard found.n_off > 0, let off = found.off else { return [] }
            return (0..<Int(found.n_off)).map { (off[$0].u >> 16, off[$0].v >> 16) }
        }
        for bin in 0..<bins {
            starts[bin] = chunks(bin * binSize, min(length, (bin + 1) * binSize)).map(\.start).min()
        }
        // Where the contig's last reads end: as far as any of its chunks reaches.
        starts[bins] = chunks(0, length).map(\.end).max()
        // Each gap takes the start of the bin after it, and the end, when no
        // chunk says where the last reads end, where they start.
        var next = starts[bins] ?? starts.compactMap { $0 }.max() ?? 0
        var filled = [UInt64](repeating: 0, count: starts.count)
        for bin in stride(from: bins, through: 0, by: -1) {
            filled[bin] = starts[bin] ?? next
            next = filled[bin]
        }
        return filled
    }

    /// The reads' length, as the middle of the first 200 in view, once a BAM.
    private static func sampledReadLength(reader: BamReader, view: Locus) throws -> Int {
        if let kept = kept(for: reader)?.readLength { return kept }
        var lengths: [Int] = []
        _ = try reader.forEachRecord(region: "\(view.contig):\(view.start + 1)-\(view.end)") { record in
            let length = Int(record.queryLength)
            if length > 0, record.flag & UInt16(BAM_FSECONDARY | BAM_FSUPPLEMENTARY) == 0 { lengths.append(length) }
            return lengths.count < 200
        }
        let length = lengths.isEmpty ? 150 : lengths.sorted()[lengths.count / 2]
        if !lengths.isEmpty { keep(for: reader) { $0.readLength = length } }
        return length
    }
}
