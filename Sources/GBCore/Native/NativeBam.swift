import Foundation
#if canImport(os)
import os
#endif
import CHTSlib

/// Which engine reads a BAM's records.
public enum ReadEngine: String, Sendable {
    /// htslib's iterator, as REX read until its own engine replaced it: kept
    /// for CRAM, remote files and CSI indexes, for the truth set to hold the
    /// native engine to, and as a fallback.
    case htslib
    /// REX's own, and how every REX reads a local BAM: the same records in
    /// the same order, decoded byte for byte as htslib decodes them, read and
    /// inflated in parallel and kept in a shared block cache.
    case native

    /// The htslib this build reads with, for reports.
    public static var htslibVersion: String { String(cString: hts_version()) }

    /// What this process uses unless a reader says otherwise: the native
    /// engine, or what REX_ENGINE names, `htslib` to read as REX used to.
    public static let preferred: ReadEngine = {
        if let named = ProcessInfo.processInfo.environment["REX_ENGINE"],
           let engine = ReadEngine(rawValue: named) { return engine }
        return .native
    }()

    /// Lets go of every pooled and native reader, the windows they built and
    /// the decompressed blocks they share, so that what runs next starts as a
    /// freshly opened REX does. For measuring: REX itself never calls it.
    public static func dropCaches() {
        ReaderPool.shared.evictAll()
        NativeBlockCache.shared.removeAll()
    }
}

/// REX's native reader of one BAM, shared by every BamReader open on it.
///
/// It reads the same records htslib's iterator returns, in the same order:
/// it plans from the BAI as hts_itr_query does, walks the chunks as
/// hts_itr_next does, and decodes each record as bam_read1 does, into the
/// same bam1_t. What differs is only how the bytes arrive: whole runs of
/// blocks read at once, inflated across every core, and kept afterwards.
public final class NativeBam: @unchecked Sendable {

    let file: NativeFile
    let index: NativeIndex
    let indexPath: String
    private let indexIdentity: NativeFile.Identity?
    let targets: Int32
    let dataStart: UInt64
    let cache: NativeBlockCache

    /// Windows built from this file, kept so asking again, as going back to
    /// a place does, is answered at once with the very same window.
    let windows = NativeWindowCache()

    private let prefetchGeneration = OSAllocatedUnfairLock(initialState: 0)
    private let prefetched = OSAllocatedUnfairLock(initialState: [(Int32, Int64, Int64)]())

    init(path: String, indexPath: String, targets: Int32, dataStart: UInt64,
         cache: NativeBlockCache = .shared) throws {
        file = try NativeFile(path: path)
        indexIdentity = NativeFile.identity(of: indexPath)
        index = try NativeIndex(path: indexPath)
        self.indexPath = indexPath
        self.targets = targets
        self.dataStart = dataStart
        self.cache = cache
        guard index.references.count <= Int(Int32.max) else { throw HtsError.indexMissing(indexPath) }
        // The header is walked here too, so a file whose records do not
        // start where htslib says they do is never read natively.
        guard try headerEnd() == dataStart else { throw HtsError.headerFailed(path) }
    }

    // MARK: - Opening

    private static let opened = OSAllocatedUnfairLock(uncheckedState: [String: NativeBam]())

    /// The native reader for a local BAM, shared while the file is unchanged,
    /// or nil when htslib has to read it: no BAI, or a CSI htslib would pick.
    static func shared(path: String, indexPath: String?, targets: Int32, dataStart: Int64) -> NativeBam? {
        guard dataStart >= 0, let location = indexLocation(for: path, explicit: indexPath) else { return nil }
        let key = path + "\u{0}" + location
        if let known = opened.withLockUnchecked({ $0[key] }), known.isCurrent, known.targets == targets,
           known.dataStart == UInt64(dataStart) {
            return known
        }
        guard let made = try? NativeBam(path: path, indexPath: location, targets: targets,
                                        dataStart: UInt64(dataStart)) else { return nil }
        opened.withLockUnchecked { $0[key] = made }
        return made
    }

    /// True while neither the file nor its index has changed since opening.
    var isCurrent: Bool {
        NativeFile.identity(of: file.path) == file.identity && NativeFile.identity(of: indexPath) == indexIdentity
    }

    /// Lets go of a closed source's reader, its index and its open file.
    static func forget(path: String) {
        opened.withLockUnchecked { readers in
            for key in readers.keys where key.hasPrefix(path + "\u{0}") { readers.removeValue(forKey: key) }
        }
    }

    static func forgetAll() {
        opened.withLockUnchecked { $0.removeAll() }
    }

    /// Where htslib would find the index of a local BAM, if it would be a BAI.
    /// htslib looks for x.bam.csi, x.csi, x.bam.bai and x.bai, in that order.
    static func indexLocation(for path: String, explicit: String?) -> String? {
        if let explicit {
            return isBai(explicit) ? explicit : nil
        }
        let files = FileManager.default
        func replacingExtension(_ suffix: String) -> String? {
            guard let dot = path.lastIndex(of: "."), dot > path.startIndex else { return nil }
            return String(path[..<dot]) + suffix
        }
        if files.fileExists(atPath: path + ".csi") { return nil }
        if let other = replacingExtension(".csi"), files.fileExists(atPath: other) { return nil }
        for candidate in [path + ".bai", replacingExtension(".bai")].compactMap({ $0 })
            where files.fileExists(atPath: candidate) {
            return isBai(candidate) ? candidate : nil
        }
        return nil
    }

    private static func isBai(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data("BAI\u{1}".utf8)
    }

    /// Walks the BAM header, returning where the first record begins.
    private func headerEnd() throws -> UInt64 {
        let pipeline = NativeBlockPipeline(file: file, spans: [.init(first: 0, last: .max)], cache: nil,
                                           batchBlocks: 16, batchBytes: 1 << 20)
        var stream = NativeStream(source: pipeline)
        var word: Int32 = 0
        func readWord() throws -> Int32 {
            guard withUnsafeMutableBytes(of: &word, { stream.read(into: $0.baseAddress!, count: 4) }) == 4 else {
                throw HtsError.headerFailed(file.path)
            }
            return Int32(littleEndian: word)
        }
        func skip(_ count: Int) throws {
            guard count >= 0 else { throw HtsError.headerFailed(file.path) }
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(1, min(count, 1 << 20)), alignment: 8)
            defer { buffer.deallocate() }
            var left = count
            while left > 0 {
                let step = min(left, 1 << 20)
                guard stream.read(into: buffer, count: step) == step else { throw HtsError.headerFailed(file.path) }
                left -= step
            }
        }
        guard try readWord() == Int32(bitPattern: 0x014D_4142) else { throw HtsError.headerFailed(file.path) }
        try skip(Int(try readWord()))
        let references = try readWord()
        guard references == targets else { throw HtsError.headerFailed(file.path) }
        for _ in 0..<max(0, references) {
            try skip(Int(try readWord()))
            _ = try readWord()
        }
        return stream.tell
    }

    // MARK: - Region queries

    /// What htslib makes of a region string, or nil for "." and "*", which
    /// only htslib's own iterator answers.
    func parse(region: String, header: UnsafeMutablePointer<sam_hdr_t>) throws -> (tid: Int32, beg: Int64, end: Int64)? {
        guard region != ".", region != "*" else { return nil }
        var tid: Int32 = -1
        var beg: hts_pos_t = 0
        var end: hts_pos_t = 0
        let parsed = region.withCString {
            hts_parse_region($0, &tid, &beg, &end, nameToTid, UnsafeMutableRawPointer(header),
                             Int32(HTS_PARSE_THOUSANDS_SEP))
        }
        guard parsed != nil else { throw HtsError.badRegion(region) }
        return (tid, beg, end)
    }

    /// Visits the records htslib's iterator would return for the region, in
    /// its order, each decoded into the same reused `bam1_t` as htslib would.
    /// Return false from `body` to stop early. `once` is for blocks read a
    /// single time, as a slice reads them: in the background, and not kept.
    func forEachRecord(tid: Int32, beg: Int64, end: Int64, region: String, once: Bool = false,
                       _ body: (UnsafeMutablePointer<bam1_t>) -> Bool) throws -> Int {
        let chunks: [NativeIndex.Chunk]?
        do { chunks = try index.plan(tid: Int(tid), beg: beg, end: end) } catch { throw HtsError.badRegion(region) }
        guard let chunks else { return 0 }
        let queryBeg = max(0, beg)

        let pipeline = NativeBlockPipeline(file: file, spans: Self.spans(of: chunks), cache: cache,
                                           background: once, keeps: !once)
        var stream = NativeStream(source: pipeline)
        guard let record = bam_init1() else { throw HtsError.ioFailed("bam_init1 failed") }
        defer { bam_destroy1(record) }
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        defer { scratch.deallocate() }

        // hts_itr_next, step for step.
        var current = -1
        var offset: UInt64 = 0
        var visited = 0
        while true {
            if offset == 0 || offset >= chunks[current].v {
                if current == chunks.count - 1 { break }
                if current < 0 || chunks[current].v != chunks[current + 1].u {
                    stream.seek(chunks[current + 1].u)
                    offset = stream.tell
                }
                current += 1
            }
            let status = NativeRecords.read(&stream, into: record, targets: targets, scratch: scratch)
            guard status >= 0 else {
                if status < -1 { throw HtsError.readFailed(status) }
                break
            }
            offset = stream.tell
            let recordTid = record.pointee.core.tid
            let recordBeg = record.pointee.core.pos
            if recordTid != tid || recordBeg >= end { break }
            if bam_endpos(record) > queryBeg && end > recordBeg {
                visited += 1
                if !body(record) { break }
            }
        }
        return visited
    }

    /// A region cut into runs of records for decoding in parallel: the
    /// chunks htslib's iterator reads, their blocks inflated, and where each
    /// run starts. Runs start at chunk starts and at the offsets the linear
    /// index gives, which are where records begin.
    struct Runs: @unchecked Sendable {
        let chunks: [NativeIndex.Chunk]
        let blocks: NativeBlockSource
        /// Each run's first record, and the chunk the iterator is reading there.
        let starts: [(offset: UInt64, chunk: Int)]
        /// About how many records each run holds, to size its columns.
        let expectedReads: [Int]
    }

    /// Nil when the region's blocks would not fit, or one will not read:
    /// reading the records in order then says what htslib would do.
    func runs(tid: Int32, beg: Int64, end: Int64, blockLimit: Int = 4_096, trace: NativeTrace? = nil, profile: RequestProfile? = nil) -> Runs? {
        let planning = profile?.begin("plan blocks and runs")
        defer { profile?.end(planning) }
        let chunks: [NativeIndex.Chunk]?
        do { chunks = try index.plan(tid: Int(tid), beg: beg, end: end) } catch { return nil }
        trace?.mark("plan")
        guard let chunks else {
            return Runs(chunks: [], blocks: NativePreparedBlocks([:], file: file, cache: cache),
                        starts: [], expectedReads: [])
        }
        guard let prepared = NativeLazyBlocks(file: file, spans: Self.spans(of: chunks), cache: cache,
                                              limit: blockLimit) else { return nil }
        let addresses = prepared.addresses
        trace?.mark("blocks")
        trace?.notes.append("\(addresses.count) blocks, \(prepared.cachedCount) cached")

        var candidates = chunks.map(\.u)
        if Int(tid) < index.references.count {
            let linear = index.references[Int(tid)].linear
            let first = Int(max(0, beg) >> Int64(NativeIndex.minShift))
            let last = Int((min(end, NativeIndex.maximumPosition) - 1) >> Int64(NativeIndex.minShift))
            if first < linear.count, first <= last {
                candidates.append(contentsOf: linear[first...min(last, linear.count - 1)])
            }
        }
        // More places to start, inside blocks: a record start found by
        // checking a few records in a row are plausible there. A wrong guess
        // costs only speed: a run that does not end exactly where the next
        // begins sends the whole window back to one record at a time.
        let wanted = max(1, NativeThreads.interactive * 4)
        if addresses.count > wanted {
            // Looked for in parallel: each look inflates the block it looks in,
            // which the run starting there then finds ready.
            let step = addresses.count / wanted
            let places = Array(stride(from: step, to: addresses.count, by: step))
            var found = [UInt64?](repeating: nil, count: places.count)
            let targets = self.targets
            found.withUnsafeMutableBufferPointer { found in
                // Each look writes only its own place.
                nonisolated(unsafe) let base = found.baseAddress!
                let next = OSAllocatedUnfairLock(initialState: 0)
                DispatchQueue.concurrentPerform(iterations: min(NativeThreads.interactive, places.count)) { _ in
                    while true {
                        let index = next.withLock { value -> Int in
                            defer { value += 1 }
                            return value
                        }
                        guard index < places.count else { return }
                        base[index] = Self.recordStart(in: addresses[places[index]], blocks: prepared,
                                                       tid: tid, targets: targets)
                    }
                }
            }
            candidates.append(contentsOf: found.compactMap { $0 })
        }
        candidates.sort()
        var starts: [(offset: UInt64, chunk: Int)] = []
        for candidate in candidates where candidate >= chunks[0].u && candidate != starts.last?.offset {
            // Only a record the iterator reads on its way can start a run.
            var low = 0, high = chunks.count
            while low < high {
                let middle = (low + high) / 2
                if chunks[middle].u <= candidate { low = middle + 1 } else { high = middle }
            }
            let chunk = low - 1
            if chunk >= 0, candidate < chunks[chunk].v { starts.append((candidate, chunk)) }
        }
        // A few runs a thread is enough to keep them all busy.
        if starts.count > wanted * 2 {
            starts = (0..<wanted * 2).map { starts[$0 * starts.count / (wanted * 2)] }
        }
        // Roughly a hundred compressed bytes a record, to size the columns.
        let expectedReads = starts.indices.map { run -> Int in
            let from = starts[run].offset >> 16
            let to = run + 1 < starts.count ? starts[run + 1].offset >> 16 : chunks[chunks.count - 1].v >> 16
            return Int(min(to &- from, 1 << 28) / 100) + 64
        }
        trace?.mark("starts")
        trace?.notes.append("\(starts.count) runs")
        return Runs(chunks: chunks, blocks: prepared, starts: starts, expectedReads: expectedReads)
    }

    /// The virtual offset of what looks like the first record to start in
    /// the block at `address`: four records in a row that parse as records
    /// of this reference, or nil when none is found in the block.
    static func recordStart(in address: Int64, blocks: NativeBlockSource, tid: Int32, targets: Int32) -> UInt64? {
        guard let first = try? blocks.block(at: address), first.count > 0 else { return nil }
        let spill = UnsafeMutablePointer<UInt8>.allocate(capacity: 36 + 256)
        defer { spill.deallocate() }

        /// `count` bytes from `offset` into the first block, running on into
        /// the blocks after it: straight from the block when they sit in it.
        func bytes(from offset: Int, count: Int) -> UnsafePointer<UInt8>? {
            if offset + count <= first.count {
                return UnsafePointer(first.bytes.assumingMemoryBound(to: UInt8.self) + offset)
            }
            var block = first, at = offset, done = 0
            while done < count {
                if at >= block.count {
                    guard let next = try? blocks.block(at: block.next) else { return nil }
                    at -= block.count
                    block = next
                    continue
                }
                let step = min(count - done, block.count - at)
                (spill + done).update(from: block.bytes.assumingMemoryBound(to: UInt8.self) + at, count: step)
                done += step
                at += step
            }
            return UnsafePointer(spill)
        }
        func word(_ p: UnsafePointer<UInt8>, _ at: Int) -> Int32 {
            Int32(bitPattern: UInt32(p[at]) | UInt32(p[at + 1]) << 8 | UInt32(p[at + 2]) << 16 | UInt32(p[at + 3]) << 24)
        }
        /// Where the next record would start, if a record starts here: block
        /// length, reference, position, name length at 12, CIGAR count at 16,
        /// sequence length at 20, mate reference at 24, name from 36.
        func plausible(at offset: Int) -> Int? {
            guard let p = bytes(from: offset, count: 36) else { return nil }
            let length = Int(word(p, 0))
            guard length >= 32, length <= 1 << 20, word(p, 4) == tid, word(p, 8) >= 0 else { return nil }
            let nameLength = Int(p[12])
            let cigarCount = Int(UInt16(p[16]) | UInt16(p[17]) << 8)
            let sequenceLength = Int(word(p, 20))
            let mate = word(p, 24)
            guard nameLength >= 2, sequenceLength >= 0, mate >= -1, mate < targets,
                  32 + nameLength + cigarCount * 4 + (sequenceLength + 1) / 2 + sequenceLength <= length,
                  let name = bytes(from: offset + 36, count: nameLength) else { return nil }
            // A name is printable, and ends in its NUL.
            guard name[nameLength - 1] == 0 else { return nil }
            for index in 0..<(nameLength - 1) where name[index] <= 32 || name[index] >= 127 { return nil }
            return offset + 4 + length
        }
        for offset in 0..<first.count {
            var at = offset, chain = 0
            while chain < 4, let next = plausible(at: at) {
                chain += 1
                at = next
            }
            if chain == 4 { return UInt64(address) << 16 | UInt64(offset) }
        }
        return nil
    }

    /// Every record in the file, in storage order, as sam_read1 returns them
    /// from just after the header.
    func forEachRecordInFile(_ body: (UnsafeMutablePointer<bam1_t>) -> Bool) throws -> Int {
        let pipeline = NativeBlockPipeline(file: file, spans: [.init(first: Int64(dataStart >> 16), last: .max)],
                                           cache: nil, background: true)
        var stream = NativeStream(source: pipeline)
        stream.seek(dataStart)
        guard let record = bam_init1() else { throw HtsError.ioFailed("bam_init1 failed") }
        defer { bam_destroy1(record) }
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        defer { scratch.deallocate() }
        var visited = 0
        while true {
            let status = NativeRecords.read(&stream, into: record, targets: targets, scratch: scratch)
            if status < -1 { throw HtsError.readFailed(status) }
            if status < 0 { break }
            visited += 1
            if !body(record) { break }
        }
        return visited
    }

    /// Inflates the blocks a region needs into the cache, in the background,
    /// so a pan that reaches it next finds them there. A later call makes an
    /// earlier one that has not started yet unnecessary, so it is skipped.
    func prefetch(tid: Int32, beg: Int64, end: Int64) {
        guard cache.budget > 0 else { return }
        // Asked for again, as a window fetched twice asks, it is already done.
        let wanted = (tid, beg, end)
        guard prefetched.withLock({ recent -> Bool in
            if recent.contains(where: { $0 == wanted }) { return false }
            recent.append(wanted)
            if recent.count > 8 { recent.removeFirst() }
            return true
        }) else { return }
        let generation = prefetchGeneration.withLock { value -> Int in
            value += 1
            return value
        }
        DispatchQueue.global(qos: .utility).async { [self] in
            guard prefetchGeneration.withLock({ $0 }) - generation < 2 else {
                if NativeTrace.on { FileHandle.standardError.write(Data("native prefetch: skipped\n".utf8)) }
                return
            }
            guard let chunks = try? index.plan(tid: Int(tid), beg: beg, end: end) else { return }
            let began = DispatchTime.now().uptimeNanoseconds
            let pipeline = NativeBlockPipeline(file: file, spans: Self.spans(of: chunks), cache: cache,
                                               background: true)
            pipeline.drain()
            if NativeTrace.on {
                let line = String(format: "native prefetch: %d kb, %d chunks, %.1f ms\n", Int(end - beg) / 1_000,
                                  chunks.count, Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6)
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
    }

    /// The blocks each chunk touches, as inclusive block address ranges. A
    /// chunk ending at the very start of a block does not need that block.
    static func spans(of chunks: [NativeIndex.Chunk]) -> [NativeBlockPipeline.Span] {
        var spans: [NativeBlockPipeline.Span] = []
        for chunk in chunks {
            let first = Int64(chunk.u >> 16)
            let last = chunk.v & 0xFFFF != 0 ? Int64(chunk.v >> 16) : Int64(chunk.v >> 16) - 1
            guard last >= first else { continue }
            if var previous = spans.last, first <= previous.last {
                previous.last = max(previous.last, last)
                spans[spans.count - 1] = previous
            } else {
                spans.append(.init(first: first, last: last))
            }
        }
        return spans
    }
}

/// htslib's own name lookup, as its iterator uses when parsing a region.
private let nameToTid: hts_name2id_f = { header, name in
    sam_hdr_name2tid(header?.assumingMemoryBound(to: sam_hdr_t.self), name)
}

/// Built windows, each kept under every setting that made it, and dropped
/// least recently used first beyond a byte budget. A window is a function of
/// the file and those settings alone, so one found here is the window a
/// fetch would build.
final class NativeWindowCache: @unchecked Sendable {

    struct Key: Equatable {
        let locus: Locus
        let safetyCeiling: Int
        let includeSecondary: Bool
        let viewAsPairs: Bool
        let pinned: Set<UInt64>
        let loadSequence: Bool
        let rules: ReadRules
        let line: Int?
        let sortReference: UInt8?
        let softClipsShown: Bool
        let includeUnmapped: Bool
        let junctions: [Int]
        let junction: ReadRules.JunctionContext
        let alleleMinimumQuality: Int?
    }

    private struct Entry {
        let key: Key
        let window: AlignmentWindow
        let bytes: Int
    }

    /// 256 MB unless REX_NATIVE_WINDOW_CACHE_MB says otherwise; 0 keeps none.
    static let budget: Int = {
        let megabytes = ProcessInfo.processInfo.environment["REX_NATIVE_WINDOW_CACHE_MB"].flatMap(Int.init) ?? 256
        return max(0, megabytes) << 20
    }()
    private static let most = 24

    private let entries = OSAllocatedUnfairLock(uncheckedState: [Entry]())

    func window(for key: Key) -> AlignmentWindow? {
        guard Self.budget > 0 else { return nil }
        return entries.withLockUnchecked { entries in
            guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.window
        }
    }

    func store(_ window: AlignmentWindow, for key: Key) {
        let bytes = window.approximateBytes
        guard Self.budget > 0, bytes <= Self.budget / 2 else { return }
        entries.withLockUnchecked { entries in
            entries.removeAll { $0.key == key }
            entries.append(Entry(key: key, window: window, bytes: bytes))
            var total = entries.reduce(0) { $0 + $1.bytes }
            while entries.count > Self.most || total > Self.budget {
                total -= entries.removeFirst().bytes
            }
        }
    }

    func removeAll() {
        entries.withLockUnchecked { $0.removeAll() }
    }
}
