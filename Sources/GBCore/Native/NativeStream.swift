import Foundation
#if canImport(os)
import os
#endif

/// Where a stream's blocks come from: nil at the end of the file.
protocol NativeBlockSource: AnyObject {
    func block(at address: Int64) throws -> NativeBlock?
}

/// Reads through BGZF blocks as htslib's bgzf_read does, so every virtual
/// offset it reports, and every short read and failure, is the one htslib's
/// would be.
struct NativeStream {
    private let source: NativeBlockSource
    /// htslib's block_address, block_offset and loaded block. No block is
    /// htslib's block_length of 0: not loaded yet, or the end of the file.
    private var address: Int64 = 0
    private var offset = 0
    private var block: NativeBlock?
    /// The block just read to its end, kept alive until the next one loads,
    /// so bytes handed out from it stay valid.
    private var held: NativeBlock?
    /// Once a block fails, every read after fails, as htslib's errcode makes it.
    private var failed = false

    init(source: NativeBlockSource) { self.source = source }

    var tell: UInt64 { UInt64(address) << 16 | UInt64(offset & 0xFFFF) }

    mutating func seek(_ virtualOffset: UInt64) {
        address = Int64(virtualOffset >> 16)
        offset = Int(virtualOffset & 0xFFFF)
        block = nil
    }

    /// htslib's bgzf_read_block: the block at `address`, stepping over empty
    /// ones. At the end of the file nothing loads and `address` stays.
    private mutating func load() throws {
        var at = address
        while let found = try source.block(at: at) {
            if found.count > 0 {
                block = found
                address = at
                held = nil
                return
            }
            at = found.next
        }
        block = nil
    }

    /// Up to `count` bytes, fewer only at the end of the file, -1 on a failure.
    mutating func read(into destination: UnsafeMutableRawPointer, count: Int) -> Int {
        advance(count, into: destination)
    }

    /// Moves past `count` bytes as reading them would, without copying them.
    mutating func skip(_ count: Int) -> Int {
        advance(count, into: nil)
    }

    /// What is left of the loaded block, without moving: where the next
    /// bytes are when they sit in one block, as most records do.
    var loadedBytes: UnsafeRawBufferPointer? {
        guard let block, offset < block.count else { return nil }
        return UnsafeRawBufferPointer(start: block.bytes + offset, count: block.count - offset)
    }

    /// Moves past `count` of the bytes `loadedBytes` showed, as reading them
    /// would. They stay valid until the next block loads.
    mutating func consume(_ count: Int) {
        let loaded = block!
        offset += count
        if offset == loaded.count {
            held = loaded
            address = loaded.next
            offset = 0
            block = nil
        }
    }

    private mutating func advance(_ count: Int, into destination: UnsafeMutableRawPointer?) -> Int {
        guard count > 0 else { return 0 }
        var done = 0
        while done < count {
            var available = (block?.count ?? 0) - offset
            if available <= 0 {
                if failed { return -1 }
                do { try load() } catch {
                    failed = true
                    return -1
                }
                available = (block?.count ?? 0) - offset
                if available == 0 {
                    guard let loaded = block else { break }
                    // Seeked to the very end of a block: the next one follows.
                    address = loaded.next
                    offset = 0
                    block = nil
                    continue
                } else if available < 0 {
                    failed = true
                    return -1
                }
            }
            let loaded = block!
            let copied = min(count - done, available)
            if let destination {
                (destination + done).copyMemory(from: loaded.bytes + offset, byteCount: copied)
            }
            offset += copied
            done += copied
            if offset == loaded.count {
                held = loaded
                address = loaded.next
                offset = 0
                block = nil
            }
        }
        return done
    }
}

/// A region's blocks, read in one go and inflated on demand, each exactly
/// once, by whichever thread reaches it first: the threads decoding a
/// window's runs inflate their own blocks as they go, so inflating and
/// decoding overlap rather than one waiting on the other.
final class NativeLazyBlocks: NativeBlockSource, @unchecked Sendable {
    private struct Entry {
        let address: Int64
        let length: Int
        let buffer: Int
        let offset: Int
    }

    private let file: NativeFile
    private let cache: NativeBlockCache?
    private var buffers: [UnsafeMutableRawBufferPointer] = []
    private var entries: [Entry] = []
    private var slotOf: [Int64: Int] = [:]
    private let slots: UnsafeMutablePointer<NativeBlock?>
    private let locks: [OSAllocatedUnfairLock<Void>]

    /// Every block address the spans cover, in file order.
    var addresses: [Int64] { entries.map(\.address) }
    /// How many were in the cache already, and how many have been inflated since.
    private(set) var cachedCount = 0
    private let inflatedCount = OSAllocatedUnfairLock(initialState: 0)
    var inflated: Int { inflatedCount.withLock { $0 } }

    /// Nil when a block header will not read or there are more than `limit`
    /// blocks: the region is then read one record at a time.
    init?(file: NativeFile, spans: [NativeBlockPipeline.Span], cache: NativeBlockCache?, limit: Int) {
        self.file = file
        self.cache = cache
        // First what the cache holds: its blocks say where the next one
        // starts, so a region seen before is walked without reading the file.
        var cached: [Int: NativeBlock] = [:]
        var reads: [(span: NativeBlockPipeline.Span, from: Int64, count: Int)] = []
        var pending: [[Entry]] = []
        for span in spans {
            var address = span.first
            var walked: [Entry] = []
            while address <= span.last, let block = cache?.block(.init(file: file.identity, address: address)) {
                cached[entries.count + walked.count] = block
                walked.append(Entry(address: address, length: Int(block.next - address), buffer: -1, offset: 0))
                address = block.next
            }
            for entry in walked {
                slotOf[entry.address] = entries.count
                entries.append(entry)
            }
            if address <= span.last, address < file.size {
                let end = min(file.size, span.last + Int64(NativeBGZF.maximumBlock))
                reads.append((span, address, Int(end - address)))
            }
            pending.append([])
        }
        // Then every span still to read, all read at once.
        for read in reads {
            buffers.append(UnsafeMutableRawBufferPointer.allocate(byteCount: max(read.count, NativeBGZF.headerLength),
                                                                alignment: 16))
        }
        guard let got = Self.readAll(file, reads.map { ($0.from, $0.count) }, into: buffers) else {
            Self.release(buffers)
            return nil
        }
        for (index, read) in reads.enumerated() {
            var address = read.from
            let buffer = buffers[index]
            while address <= read.span.last {
                let at = Int(address - read.from)
                guard at + NativeBGZF.headerLength <= got[index],
                      let length = try? NativeBGZF.blockLength(buffer.baseAddress! + at),
                      at + length <= got[index] else { break }
                if slotOf[address] == nil {
                    slotOf[address] = entries.count
                    if let block = cache?.block(.init(file: file.identity, address: address)) {
                        cached[entries.count] = block
                    }
                    entries.append(Entry(address: address, length: length, buffer: index, offset: at))
                }
                address += Int64(length)
            }
            guard entries.count <= limit else { Self.release(buffers); return nil }
        }
        guard entries.count <= limit else { Self.release(buffers); return nil }
        // Blocks in file order, which is the order streams ask for them.
        let found = entries
        let order = found.indices.sorted { found[$0].address < found[$1].address }
        if order != Array(found.indices) {
            let sorted = order.map { found[$0] }
            var moved: [Int: NativeBlock] = [:]
            for (place, old) in order.enumerated() { if let block = cached[old] { moved[place] = block } }
            entries = sorted
            cached = moved
            slotOf = [:]
            for (index, entry) in entries.enumerated() { slotOf[entry.address] = index }
        }
        slots = .allocate(capacity: max(1, entries.count))
        slots.initialize(repeating: nil, count: max(1, entries.count))
        locks = (0..<entries.count).map { _ in OSAllocatedUnfairLock() }
        // What the cache already holds needs no inflating.
        for (index, block) in cached { slots[index] = block }
        cachedCount = cached.count
        _ = pending
    }

    /// How many blocks the region covers.
    var count: Int { entries.count }

    /// Inflates block `index` if nobody has yet, ahead of the stream that
    /// will want it: threads with no run of their own to decode do this.
    func inflateAhead(_ index: Int) {
        guard index < entries.count else { return }
        if locks[index].withLockUnchecked({ slots[index] != nil }) { return }
        _ = try? block(at: entries[index].address)
    }

    /// Several reads at once, each split into pieces read at once: a solid
    /// state disk, and copies out of the file cache, both go faster several
    /// at a time. Each read's length is up to its first short piece.
    private static func readAll(_ file: NativeFile, _ reads: [(from: Int64, count: Int)],
                                into buffers: [UnsafeMutableRawBufferPointer]) -> [Int]? {
        let piece = 1 << 20
        var jobs: [(read: Int, offset: Int, size: Int)] = []
        for (index, read) in reads.enumerated() {
            var offset = 0
            repeat {
                jobs.append((index, offset, min(piece, read.count - offset)))
                offset += piece
            } while offset < read.count
        }
        let got = UnsafeMutablePointer<Int>.allocate(capacity: max(1, jobs.count))
        defer { got.deallocate() }
        got.initialize(repeating: -1, count: max(1, jobs.count))
        // Each job reads into its own piece of a buffer and sets its own count.
        nonisolated(unsafe) let run: (Int) -> Void = { job in
            let (read, offset, size) = jobs[job]
            got[job] = (try? file.read(at: reads[read].from + Int64(offset), count: size,
                                       into: buffers[read].baseAddress! + offset)) ?? -1
        }
        if jobs.count <= 1 {
            for job in 0..<jobs.count { run(job) }
        } else {
            let next = OSAllocatedUnfairLock(initialState: 0)
            DispatchQueue.concurrentPerform(iterations: min(jobs.count, max(1, NativeThreads.interactive / 2))) { [jobs] _ in
                while true {
                    let job = next.withLock { value -> Int in
                        defer { value += 1 }
                        return value
                    }
                    guard job < jobs.count else { return }
                    run(job)
                }
            }
        }
        var totals = [Int](repeating: 0, count: reads.count)
        var short = [Bool](repeating: false, count: reads.count)
        for (job, entry) in jobs.enumerated() {
            guard got[job] >= 0 else { return nil }
            guard !short[entry.read] else { continue }
            totals[entry.read] += got[job]
            if got[job] < entry.size { short[entry.read] = true }
        }
        return totals
    }

    deinit {
        slots.deinitialize(count: max(1, entries.count))
        slots.deallocate()
        Self.release(buffers)
    }

    private static func release(_ buffers: [UnsafeMutableRawBufferPointer]) {
        for buffer in buffers { buffer.deallocate() }
    }

    func block(at address: Int64) throws -> NativeBlock? {
        guard let index = slotOf[address] else {
            return try NativeBlockPipeline.single(at: address, in: file, cache: cache)
        }
        return try locks[index].withLockUnchecked { () throws -> NativeBlock? in
            if let ready = slots[index] { return ready }
            let entry = entries[index]
            let block = try NativeInflaters.shared.with { decompressor in
                try NativeBGZF.inflate(buffers[entry.buffer].baseAddress! + entry.offset, length: entry.length,
                                       address: entry.address, with: decompressor)
            }
            slots[index] = block
            cache?.insert(block, for: .init(file: file.identity, address: entry.address))
            inflatedCount.withLock { $0 += 1 }
            return block
        }
    }
}

/// Blocks decoded ahead, shared read only by any number of streams at once.
final class NativePreparedBlocks: NativeBlockSource, @unchecked Sendable {
    private let blocks: [Int64: NativeBlock]
    private let file: NativeFile
    private let cache: NativeBlockCache?

    init(_ blocks: [Int64: NativeBlock], file: NativeFile, cache: NativeBlockCache?) {
        self.blocks = blocks
        self.file = file
        self.cache = cache
    }

    func block(at address: Int64) throws -> NativeBlock? {
        if let found = blocks[address] { return found }
        return try NativeBlockPipeline.single(at: address, in: file, cache: cache)
    }
}

/// Blocks a read is known to need, inflated a batch at a time ahead of it and
/// in parallel. The first batch is inflated before the first record is read,
/// every later one while the one before it is being read.
final class NativeBlockPipeline: NativeBlockSource, @unchecked Sendable {

    /// Blocks from `first` to `last` inclusive, by block address. A last of
    /// Int64.max runs to the end of the file.
    struct Span: Sendable {
        var first: Int64
        var last: Int64
    }

    private struct Batch {
        var blocks: [NativeBlock] = []
        /// Where production stopped: the next span index and block address.
        var span = 0
        var next: Int64 = 0
        /// A block that could not be read, and why, where production stopped.
        var failure: (address: Int64, error: Error)?
    }

    private final class Pending: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var batch: Batch?
    }

    private let file: NativeFile
    private let spans: [Span]
    private let cache: NativeBlockCache?
    /// Whether the blocks it inflates go into the cache, or are read once.
    private let keeps: Bool
    private let batchBlocks: Int
    private let batchBytes: Int
    private let threads: Int
    private let quality: DispatchQoS.QoSClass
    private var ready: [Int64: NativeBlock] = [:]
    private var readyEnd: Int64 = -1
    private var failure: (address: Int64, error: Error)?
    private var cursor: (span: Int, next: Int64)
    private var pending: Pending?
    private var finished = false

    /// - Parameter cache: shared blocks to take from and add to, or nil for a
    ///   whole-file read, which would only push everyone else's blocks out.
    /// - Parameter background: work nobody is waiting on, which takes fewer
    ///   threads at a lower priority.
    /// - Parameter keeps: false for blocks read once, as by a slice: what the
    ///   cache holds is still taken, but nothing is added, where a slice
    ///   filled it, 2 GB here, and pushed out the blocks the views had read.
    init(file: NativeFile, spans: [Span], cache: NativeBlockCache?,
         batchBlocks: Int = 256, batchBytes: Int = 8 << 20, background: Bool = false, keeps: Bool = true) {
        self.file = file
        self.spans = spans
        self.cache = cache
        self.keeps = keeps
        self.batchBlocks = batchBlocks
        self.batchBytes = batchBytes
        threads = background ? NativeThreads.background : NativeThreads.interactive
        quality = background ? .utility : .userInitiated
        cursor = (0, spans.first?.first ?? 0)
        finished = spans.isEmpty
    }

    func block(at address: Int64) throws -> NativeBlock? {
        if let found = ready[address] { return found }
        if let failure, failure.address == address { throw failure.error }
        // Beyond what is ready: take the next batch if this is where it
        // starts, and otherwise read the block on its own.
        while !finished || pending != nil, address > readyEnd, failure == nil {
            advance()
            if let found = ready[address] { return found }
            if let failure, failure.address == address { throw failure.error }
            if address < readyEnd { break }
        }
        return try Self.single(at: address, in: file, cache: cache, keeps: keeps)
    }

    /// Reads every planned block into the cache and keeps none of them here.
    func drain() {
        repeat { advance() } while !finished || pending != nil
        ready.removeAll()
    }

    /// Makes the next batch ready, and starts the one after it.
    private func advance() {
        let batch: Batch
        if let pending {
            pending.done.wait()
            batch = pending.batch ?? Batch()
            self.pending = nil
        } else {
            batch = Self.produce(file: file, spans: spans, from: cursor, cache: cache, keeps: keeps,
                                 blocks: batchBlocks, bytes: batchBytes, threads: threads)
        }
        ready.removeAll(keepingCapacity: true)
        for block in batch.blocks { ready[block.address] = block }
        readyEnd = batch.blocks.last?.address ?? readyEnd
        failure = batch.failure
        cursor = (batch.span, batch.next)
        // A batch that found nothing and did not fail would find nothing
        // again: what is left is read block by block.
        finished = batch.failure != nil || batch.span >= spans.count || batch.blocks.isEmpty
        guard !finished else { return }

        let next = Pending()
        let (file, spans, cursor, cache, keeps) = (self.file, self.spans, self.cursor, self.cache, self.keeps)
        let (blocks, bytes, threads) = (batchBlocks, batchBytes, self.threads)
        DispatchQueue.global(qos: quality).async {
            next.batch = Self.produce(file: file, spans: spans, from: cursor, cache: cache, keeps: keeps,
                                      blocks: blocks, bytes: bytes, threads: threads)
            next.done.signal()
        }
        pending = next
    }

    private enum Entry {
        case cached(NativeBlock)
        case compressed(address: Int64, length: Int, offset: Int)
    }

    /// Up to a batch of blocks from `start`: those the cache holds, and the
    /// rest read in one go and inflated across the cores. Block headers are
    /// walked to find where each block begins.
    private static func produce(file: NativeFile, spans: [Span], from start: (span: Int, next: Int64),
                                cache: NativeBlockCache?, keeps: Bool, blocks limit: Int, bytes budget: Int,
                                threads: Int) -> Batch {
        var batch = Batch(span: start.span, next: start.next)
        var entries: [Entry] = []
        var buffer: UnsafeMutableRawBufferPointer?
        var bufferStart: Int64 = 0
        var bufferCount = 0
        defer { buffer?.deallocate() }

        walk: while batch.span < spans.count, entries.count < limit {
            let span = spans[batch.span]
            let address = max(batch.next, span.first)
            guard address <= span.last else {
                batch.span += 1
                if batch.span < spans.count { batch.next = spans[batch.span].first }
                continue
            }
            guard address < file.size else {
                batch.span = spans.count
                batch.next = address
                break
            }
            if let cache, let cached = cache.block(.init(file: file.identity, address: address)) {
                entries.append(.cached(cached))
                batch.next = cached.next
                continue
            }
            if buffer == nil {
                let spanEnd = span.last == .max ? file.size : min(file.size, span.last + Int64(NativeBGZF.maximumBlock))
                let count = Int(max(min(spanEnd, address + Int64(budget)) - address, Int64(NativeBGZF.headerLength)))
                let made = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 16)
                buffer = made
                bufferStart = address
                do { bufferCount = try file.read(at: address, count: count, into: made.baseAddress!) } catch {
                    batch.failure = (address, error)
                    break
                }
            }
            let at = Int(address - bufferStart)
            // Only one read per batch: a block outside it starts the next batch.
            guard at >= 0, at + NativeBGZF.headerLength <= bufferCount else {
                if at >= 0, address + Int64(NativeBGZF.headerLength) > file.size {
                    batch.failure = (address, NativeBGZF.Failure.truncated)
                }
                break
            }
            let length: Int
            do { length = try NativeBGZF.blockLength(buffer!.baseAddress! + at) } catch {
                batch.failure = (address, error)
                break walk
            }
            guard at + length <= bufferCount else {
                if address + Int64(length) > file.size { batch.failure = (address, NativeBGZF.Failure.truncated) }
                break
            }
            entries.append(.compressed(address: address, length: length, offset: at))
            batch.next = address + Int64(length)
        }

        // Inflate what the cache did not have, spread over the cores.
        let missing = entries.indices.filter { if case .compressed = entries[$0] { return true } else { return false } }
        var made = [NativeBlock?](repeating: nil, count: entries.count)
        var failures = [Error?](repeating: nil, count: entries.count)
        if let base = buffer?.baseAddress, !missing.isEmpty {
            made.withUnsafeMutableBufferPointer { made in
                failures.withUnsafeMutableBufferPointer { failures in
                    let madeBase = made.baseAddress!, failureBase = failures.baseAddress!
                    let workers = min(missing.count, threads)
                    // Each worker inflates its own slots and writes only those.
                    nonisolated(unsafe) let inflate: (Int) -> Void = { worker in
                        do {
                            try NativeInflaters.shared.with { decompressor in
                                var slot = worker
                                while slot < missing.count {
                                    let index = missing[slot]
                                    if case let .compressed(address, length, offset) = entries[index] {
                                        do {
                                            madeBase[index] = try NativeBGZF.inflate(base + offset, length: length,
                                                                                     address: address, with: decompressor)
                                        } catch {
                                            failureBase[index] = error
                                        }
                                    }
                                    slot += workers
                                }
                            }
                        } catch {
                            var slot = worker
                            while slot < missing.count { failureBase[missing[slot]] = error; slot += workers }
                        }
                    }
                    if workers <= 2 {
                        for worker in 0..<workers { inflate(worker) }
                    } else {
                        DispatchQueue.concurrentPerform(iterations: workers) { inflate($0) }
                    }
                }
            }
        }
        for (index, entry) in entries.enumerated() {
            switch entry {
            case .cached(let block):
                batch.blocks.append(block)
            case .compressed(let address, _, _):
                guard let block = made[index] else {
                    // Everything before a block that failed is still good.
                    batch.failure = (address, failures[index] ?? NativeBGZF.Failure.inflate)
                    return batch
                }
                if keeps { cache?.insert(block, for: .init(file: file.identity, address: address)) }
                batch.blocks.append(block)
            }
        }
        return batch
    }

    /// One block read on its own, for a read that goes where no plan said.
    static func single(at address: Int64, in file: NativeFile, cache: NativeBlockCache?,
                       keeps: Bool = true) throws -> NativeBlock? {
        if let cached = cache?.block(.init(file: file.identity, address: address)) { return cached }
        guard address < file.size else { return nil }
        var header = [UInt8](repeating: 0, count: NativeBGZF.headerLength)
        let got = try header.withUnsafeMutableBytes { try file.read(at: address, count: NativeBGZF.headerLength, into: $0.baseAddress!) }
        guard got == NativeBGZF.headerLength else { throw NativeBGZF.Failure.truncated }
        let length = try header.withUnsafeBytes { try NativeBGZF.blockLength($0.baseAddress!) }
        let whole = UnsafeMutableRawBufferPointer.allocate(byteCount: length, alignment: 16)
        defer { whole.deallocate() }
        guard try file.read(at: address, count: length, into: whole.baseAddress!) == length else {
            throw NativeBGZF.Failure.truncated
        }
        let block = try NativeInflaters.shared.with { decompressor in
            try NativeBGZF.inflate(whole.baseAddress!, length: length, address: address, with: decompressor)
        }
        if keeps { cache?.insert(block, for: .init(file: file.identity, address: address)) }
        return block
    }
}
