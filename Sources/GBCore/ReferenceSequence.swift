import Foundation
import CHTSlib

/// faidx-backed random access to the reference. Only the visible slice is ever
/// held, so the genome is never resident.
///
/// A reference in a bucket or at a URL is read by range, as a remote BAM is:
/// its .fai once, then its bases a chunk at a time, each kept so it crosses
/// the network once. A view's chunks are read ahead of it, off the main
/// thread, so drawing finds them held.
public final class ReferenceSequence: @unchecked Sendable {

    private let index: OpaquePointer
    /// What bases are read through, one read at a time: `index`, until a read
    /// over the network fails, as with a token that has lapsed. Its file stays
    /// in error from then on, so the next read opens it afresh.
    private var opened: OpaquePointer?
    public let path: String
    private let indexPath: String?
    /// Read over the network, from gs:// or a URL.
    public let isRemote: Bool
    /// Bases kept a chunk at a time: a remote reference's, or in a test a
    /// local one's.
    private let chunked: Bool
    /// faidx reads through one file handle, so one read at a time.
    private let reading = NSLock()
    /// Held briefly, over the chunks alone, so asking what is held never
    /// waits on a read over the network.
    private let holding = NSLock()

    private struct Chunk: Hashable {
        let contig: String
        let number: Int
    }
    /// A remote reference's chunks read so far, and the order they were last
    /// used in, oldest first, at most `chunkLimit` of them.
    private var chunks: [Chunk: [UInt8]] = [:]
    private var used: [Chunk] = []
    static let chunkSize = 1 << 16
    static let chunkLimit = 64

    /// `indexPath` names the .fai where it is not beside the FASTA, as a
    /// signed URL's own signed URL does.
    public convenience init(path: String, indexPath: String? = nil) throws {
        try self.init(path: path, indexPath: indexPath, chunked: BamReader.isRemote(path))
    }

    init(path: String, indexPath: String?, chunked: Bool) throws {
        isRemote = BamReader.isRemote(path)
        self.chunked = chunked
        self.indexPath = indexPath
        // A remote one is never indexed where it is: with no .fai, faidx would
        // read the whole genome over the network to build one.
        guard let loaded = isRemote || indexPath != nil ? fai_load3(path, indexPath, nil, 0) : fai_load(path) else {
            // A signed URL's query is its signature, so only its name is said.
            let name = isRemote ? URL(string: path)?.lastPathComponent ?? "the reference" : path
            throw HtsError.openFailed("\(name) (no .fai alongside it?)")
        }
        index = loaded
        opened = loaded
        self.path = path
    }

    deinit {
        if let opened, opened != index { fai_destroy(opened) }
        fai_destroy(index)
    }

    public var contigs: [(name: String, length: Int)] {
        (0..<faidx_nseq(index)).compactMap { position in
            guard let name = faidx_iseq(index, position) else { return nil }
            let text = String(cString: name)
            return length(of: text).map { (text, $0) }
        }
    }

    public func length(of contig: String) -> Int? {
        let length = faidx_seq_len(index, contig)
        return length < 0 ? nil : Int(length)
    }

    /// Whether asking for a span reads nothing over the network: always for a
    /// local reference, and for a remote one once its chunks are held.
    public func holds(contig: String, start: Int, end: Int) -> Bool {
        guard chunked, let span = chunkSpan(contig, start, end) else { return true }
        return missing(contig, span).isEmpty
    }

    /// Reads a remote reference's chunks over a span before they are asked
    /// for, off the main thread, so drawing finds them held.
    public func prefetch(contig: String, start: Int, end: Int) {
        guard chunked else { return }
        _ = bases(contig: contig, start: start, end: end)
    }

    /// Bases as the FASTA holds them, lowercase where it soft-masks a repeat, for a 0-based half-open interval, or
    /// nil if absent.
    public func bases(contig: String, start: Int, end: Int) -> [UInt8]? {
        guard chunked else {
            reading.lock()
            defer { reading.unlock() }
            return fetch(contig, start, end)
        }
        guard let span = chunkSpan(contig, start, end) else { return nil }
        let size = Self.chunkSize
        if !missing(contig, span).isEmpty {
            reading.lock()
            // Asked again once it is this read's turn: one before it may
            // have read the same chunks. Those still missing are read in one
            // request, from the first to the last.
            let still = missing(contig, span)
            if let first = still.first, let last = still.last,
               let read = fetch(contig, first * size, (last + 1) * size) {
                holding.lock()
                for number in first...last where (number - first) * size < read.count {
                    let from = (number - first) * size
                    keep(Chunk(contig: contig, number: number), Array(read[from..<min(read.count, from + size)]))
                }
                holding.unlock()
            }
            reading.unlock()
        }
        holding.lock()
        defer { holding.unlock() }
        var bases: [UInt8] = []
        bases.reserveCapacity(end - start)
        for number in span {
            let chunk = Chunk(contig: contig, number: number)
            guard let held = chunks[chunk] else { return nil }
            let chunkStart = number * size
            let from = max(start, chunkStart) - chunkStart
            let to = min(end, chunkStart + held.count) - chunkStart
            if from < to { bases += held[from..<to] }
            keep(chunk, held)
        }
        return bases.isEmpty ? nil : bases
    }

    /// The chunks of a span not held yet.
    private func missing(_ contig: String, _ span: ClosedRange<Int>) -> [Int] {
        holding.lock()
        defer { holding.unlock() }
        return span.filter { chunks[Chunk(contig: contig, number: $0)] == nil }
    }

    private func fetch(_ contig: String, _ start: Int, _ end: Int) -> [UInt8]? {
        var fetched: Int32 = 0
        if opened == nil { opened = fai_load3(path, indexPath, nil, 0) }
        guard let from = opened else { return nil }
        guard let buffer = faidx_fetch_seq(from, contig, Int32(start), Int32(end - 1), &fetched), fetched > 0 else {
            if isRemote {
                if from != index { fai_destroy(from) }
                opened = nil
            }
            return nil
        }
        defer { free(buffer) }
        return (0..<Int(fetched)).map { UInt8(bitPattern: buffer[$0]) }
    }

    /// The chunks a span covers, within its contig, or nil for none.
    private func chunkSpan(_ contig: String, _ start: Int, _ end: Int) -> ClosedRange<Int>? {
        guard let length = length(of: contig) else { return nil }
        let end = min(end, length)
        guard start >= 0, end > start else { return nil }
        return (start / Self.chunkSize)...((end - 1) / Self.chunkSize)
    }

    /// Holds a chunk as the most recently used, dropping the oldest past the limit.
    private func keep(_ chunk: Chunk, _ bases: [UInt8]) {
        if chunks.updateValue(bases, forKey: chunk) != nil { used.removeAll { $0 == chunk } }
        used.append(chunk)
        while used.count > Self.chunkLimit { chunks[used.removeFirst()] = nil }
    }
}
