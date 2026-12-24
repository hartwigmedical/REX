import Foundation
#if canImport(os)
import os
#endif
import CHTSlib

/// Holds the native engine to htslib on one BAM: the same chunks planned, the
/// same records in the same order byte for byte, the same windows built from
/// them, and the same records across the whole file. Nothing about a read is
/// printed, only where a difference was found.
public enum NativeTruthSet {

    public struct Outcome: Sendable {
        public var checked = 0
        public var records = 0
        public var failures: [String] = []
        public var htslibSeconds = 0.0
        public var nativeSeconds = 0.0
        /// Windows downsampling thinned, so a check of it is seen to have bitten.
        public var thinned = 0
    }

    /// Readers of one BAM through both engines.
    public final class Pair {
        let htslib: BamReader
        let nativeReader: BamReader
        let native: NativeBam
        public let references: [(name: String, length: Int)]

        public init(path: String) throws {
            let htslib = try BamReader(path: path, threads: 4, engine: .htslib)
            let nativeReader = try BamReader(path: path, threads: 4, engine: .native)
            guard let native = nativeReader.native else {
                throw HtsError.ioFailed("the native engine does not read \(path): it needs a local BAM with a BAI")
            }
            self.htslib = htslib
            self.nativeReader = nativeReader
            self.native = native
            references = (0..<htslib.referenceCount).map {
                (htslib.referenceName(Int32($0)) ?? "", htslib.referenceLength(Int32($0)))
            }
        }

        public var indexPath: String { native.indexPath }
    }

    // MARK: - Regions

    /// Deterministic regions: a mix of sizes from one base to a whole view,
    /// most of them where the index says reads start, some anywhere at all,
    /// and the edges of a spread of contigs, whole small contigs included.
    public static func regions(of pair: Pair, count: Int, seed: UInt64) -> [String] {
        var random = SplitMix64(seed: seed)
        let references = pair.references
        var regions: [String] = []
        guard !references.isEmpty else { return [] }

        // Edges, for up to a quarter of the regions, spread over the contigs.
        let edgeContigs = max(1, min(references.count, count / 16))
        let stride = max(1, references.count / edgeContigs)
        for number in Swift.stride(from: 0, to: references.count, by: stride) {
            let (name, length) = references[number]
            guard length > 0 else { continue }
            regions.append("\(name):1-\(min(length, 1_000))")
            regions.append("\(name):\(max(1, length - 999))-\(length)")
            regions.append("\(name):\(max(1, length - 99))-\(length + 5_000)")
            if length <= 2_000_000 { regions.append(name) }
        }

        // The 16 kb bins that hold reads, from the index.
        var occupied: [(tid: Int, bin: Int)] = []
        let first = NativeIndex.binFirst(NativeIndex.levels)
        for (tid, reference) in pair.native.index.references.enumerated() {
            for (slot, number) in reference.bins.enumerated()
                where Int(number) >= first && Int(number) < NativeIndex.binCount
                && reference.chunkStart[slot + 1] > reference.chunkStart[slot] {
                occupied.append((tid, Int(number) - first))
            }
        }
        let total = references.reduce(0) { $0 + max(0, $1.length) }

        while regions.count < count {
            let span = Int(exp(Double(random.next() % 1_000_000) / 1_000_000 * log(250_000.0))) + 1
            let pick = random.next() % 10
            let tid: Int, start: Int
            if pick < 7, !occupied.isEmpty {
                let chosen = occupied[Int(random.next() % UInt64(occupied.count))]
                tid = chosen.tid
                start = chosen.bin << NativeIndex.minShift + Int(random.next() % UInt64(1 << NativeIndex.minShift))
            } else if pick < 9, total > 0 {
                var target = Int(random.next() % UInt64(total))
                var chosen = 0
                for (number, reference) in references.enumerated() where reference.length > 0 {
                    if target < reference.length { chosen = number; break }
                    target -= reference.length
                }
                tid = chosen
                start = Int(random.next() % UInt64(max(1, references[chosen].length)))
            } else {
                tid = Int(random.next() % UInt64(references.count))
                start = Int(random.next() % UInt64(max(1, references[tid].length)))
            }
            regions.append("\(references[tid].name):\(start + 1)-\(start + span)")
        }
        return regions
    }

    // MARK: - Plans

    /// The chunks each engine would read for each region, compared exactly.
    public static func plans(_ pair: Pair, regions: [String]) throws -> Outcome {
        var outcome = Outcome()
        let index = try pair.htslib.loadIndex()
        let header = pair.htslib.headerPointer
        for region in regions {
            outcome.checked += 1
            let iterator = sam_itr_querys(index, header, region)
            defer { if let iterator { hts_itr_destroy(iterator) } }
            let native: [NativeIndex.Chunk]?
            do {
                guard let query = try pair.native.parse(region: region, header: header) else { continue }
                native = try pair.native.index.plan(tid: Int(query.tid), beg: query.beg, end: query.end)
            } catch {
                if iterator != nil { outcome.failures.append("\(region): native refused a region htslib accepts") }
                continue
            }
            guard let iterator else {
                outcome.failures.append("\(region): htslib refused a region native accepts")
                continue
            }
            var expected: [NativeIndex.Chunk] = []
            if iterator.pointee.finished == 0, let off = iterator.pointee.off {
                expected = (0..<Int(iterator.pointee.n_off)).map { NativeIndex.Chunk(u: off[$0].u, v: off[$0].v) }
            }
            if (native ?? []) != expected {
                outcome.failures.append("\(region): planned \(native?.count ?? 0) chunks, htslib \(expected.count)")
            }
        }
        return outcome
    }

    // MARK: - Records

    /// Every record each engine returns for each region, compared field by
    /// field and byte by byte, in order.
    public static func records(_ pair: Pair, regions: [String],
                               progress: ((Int) -> Void)? = nil) throws -> Outcome {
        var outcome = Outcome()
        let expected = RecordLog()
        for (number, region) in regions.enumerated() {
            outcome.checked += 1
            expected.clear()
            let htslibStart = DispatchTime.now()
            let htslibResult = Result { try pair.htslib.forEachRecord(region: region) { expected.append($0); return true } }
            outcome.htslibSeconds += seconds(since: htslibStart)

            var position = 0
            var mismatch: String?
            let nativeStart = DispatchTime.now()
            let nativeResult = Result {
                try pair.nativeReader.forEachRecord(region: region) { record in
                    if mismatch == nil, let difference = expected.difference(at: position, from: record) {
                        mismatch = "record \(position + 1): \(difference)"
                    }
                    position += 1
                    return true
                }
            }
            outcome.nativeSeconds += seconds(since: nativeStart)

            switch (htslibResult, nativeResult) {
            case (.success(let count), .success(let nativeCount)):
                outcome.records += count
                if let mismatch {
                    outcome.failures.append("\(region): \(mismatch)")
                } else if count != nativeCount || count != expected.count {
                    outcome.failures.append("\(region): \(nativeCount) records natively, \(count) from htslib")
                }
            case (.failure(let error), .failure(let nativeError)):
                if "\(error)" != "\(nativeError)" {
                    outcome.failures.append("\(region): failed differently: \(nativeError) against \(error)")
                }
            case (.success, .failure(let error)):
                outcome.failures.append("\(region): native failed where htslib did not: \(error)")
            case (.failure(let error), .success):
                outcome.failures.append("\(region): htslib failed where native did not: \(error)")
            }
            if number % 500 == 499 { progress?(number + 1) }
        }
        return outcome
    }

    // MARK: - Windows

    /// Settings a window is fetched under, as the app's controls set them.
    struct Variant {
        var label: String
        var safetyCeiling = Int.max
        var includeSecondary = true
        var viewAsPairs = false
        var pinned: Set<UInt64> = []
        var loadSequence = true
        var rules = ReadRules()
        var line: Int?
        var junctions: [Int] = []
        var includeUnmapped = false

        /// With its alleles counted as the app counts them, so that one
        /// thread and every core are held to the same counts too.
        func fetch(_ reader: BamReader, _ locus: Locus) throws -> AlignmentWindow {
            try AlignmentWindow.fetch(reader: reader, locus: locus, safetyCeiling: safetyCeiling,
                                      includeSecondary: includeSecondary, viewAsPairs: viewAsPairs, pinned: pinned,
                                      loadSequence: loadSequence, rules: rules, sortAt: line,
                                      includeUnmapped: includeUnmapped, junctions: junctions,
                                      alleleMinimumQuality: 20)
        }
    }

    static func variants(pinned: Set<UInt64>, line: Int, junctions: [Int]) -> [Variant] {
        var tags = ReadRules()
        tags.filter.minimumMappingQuality = 5
        tags.filter.hideDuplicates = false
        tags.sortKey = .mappingQuality
        tags.sortDescending = true
        tags.tagRules = [ReadRules.TagRule(tag: "NM", condition: .atLeast, value: "2"),
                         ReadRules.TagRule(tag: "RG", condition: .present),
                         ReadRules.TagRule(tag: "AS", condition: .between, value: "100", upperValue: "140")]
        var expressions = ReadRules()
        var shade = ReadRules.TagRule(tag: "")
        shade.whenExpression = "mapq == 0"
        shade.colourExpression = "gray(205)"
        var clipped = ReadRules.TagRule(tag: "")
        clipped.whenExpression = "clip > 10"
        clipped.colourExpression = "gray(120)"
        expressions.tagRules = [shade, clipped]
        func grouped(_ group: ReadRules.GroupKey, _ key: ReadRules.SortKey, descending: Bool = false) -> ReadRules {
            var rules = ReadRules()
            rules.groupBy = group
            rules.sortKey = key
            rules.sortDescending = descending
            rules.filter.hideDuplicates = false
            return rules
        }
        var clips = ReadRules()
        clips.filter.requireSoftClip = true
        clips.filter.minimumInsertSize = 300
        clips.filter.hideSupplementary = true
        return [
            Variant(label: "as opened"),
            Variant(label: "as pairs", viewAsPairs: true),
            Variant(label: "unmapped mates shown, as pairs", viewAsPairs: true, includeUnmapped: true),
            Variant(label: "bases off", loadSequence: false),
            Variant(label: "no secondary", includeSecondary: false),
            Variant(label: "tag rules, sorted by MAPQ at the line", rules: tags, line: line),
            Variant(label: "expressions, as pairs", viewAsPairs: true, rules: expressions),
            Variant(label: "pinned, as pairs", viewAsPairs: true, pinned: pinned),
            Variant(label: "grouped by junction", rules: grouped(.junction, .junction), line: line, junctions: junctions),
            Variant(label: "grouped by orientation, sorted by base", viewAsPairs: true,
                    rules: grouped(.pairOrientation, .base), line: line, junctions: junctions),
            Variant(label: "grouped by clips, sorted by clip, pinned", pinned: pinned,
                    rules: grouped(.clips, .softClip, descending: true), line: line),
            Variant(label: "clipped reads only, grouped by strand", rules: {
                var rules = clips
                rules.groupBy = .strand
                rules.sortKey = .insertSize
                return rules
            }(), line: line),
            Variant(label: "past a ceiling of 500", safetyCeiling: 500, pinned: pinned),
            Variant(label: "downsampled as IGV does, pinned", pinned: pinned, rules: {
                var rules = ReadRules()
                rules.filter.downsample = true
                return rules
            }()),
        ]
    }

    /// Each window built as PROD built it, from htslib's records, and then
    /// built now under every condition the native engine can meet: cold,
    /// from the window cache, on one thread, on every core, and by htslib
    /// with today's window building. Every one must equal PROD's in every
    /// field and every row, and every other.
    public static func windows(_ pair: Pair, regions: [String]) throws -> Outcome {
        var outcome = Outcome()
        let header = pair.htslib.headerPointer
        defer { NativeThreads.forced = nil }
        for region in regions {
            guard let query = try? pair.native.parse(region: region, header: header),
                  let name = pair.htslib.referenceName(query.tid) else { continue }
            let length = pair.htslib.referenceLength(query.tid)
            let locus = Locus(contig: name, start: Int(min(Int64(length), query.beg)),
                              end: Int(min(Int64(length), min(query.end, query.beg + 250_000))))
            let plain = try AlignmentWindow.fetch(reader: pair.htslib, locus: locus)
            var pinned: Set<UInt64> = []
            if plain.count > 0 {
                for index in [0, plain.count / 2, plain.count - 1] { pinned.insert(plain.nameHash[index]) }
            }
            let line = locus.centre
            let junctions = [line, min(locus.end - 1, line + 100)]
            for variant in variants(pinned: pinned, line: line, junctions: junctions) {
                outcome.checked += 1
                let reference = try ReferenceWindow.build(reader: pair.htslib, locus: locus,
                                                          safetyCeiling: variant.safetyCeiling,
                                                          includeSecondary: variant.includeSecondary,
                                                          pinned: variant.pinned, loadSequence: variant.loadSequence,
                                                          rules: variant.rules, includeUnmapped: variant.includeUnmapped)
                outcome.records += reference.count
                if !reference.thinned.isEmpty { outcome.thinned += 1 }
                let at = variant.line ?? locus.centre
                let conditions: [(String, () throws -> AlignmentWindow)] = [
                    ("htslib", { NativeThreads.forced = nil; return try variant.fetch(pair.htslib, locus) }),
                    // Windows kept from the settings before must never stand
                    // in for these: every setting is part of what is kept.
                    ("native, window cache kept across settings", { try variant.fetch(pair.nativeReader, locus) }),
                    ("native, caches emptied", {
                        NativeThreads.forced = nil
                        NativeBlockCache.shared.removeAll()
                        pair.native.windows.removeAll()
                        return try variant.fetch(pair.nativeReader, locus)
                    }),
                    ("native, from the window cache", { try variant.fetch(pair.nativeReader, locus) }),
                    ("native, one thread", {
                        NativeThreads.forced = 1
                        pair.native.windows.removeAll()
                        return try variant.fetch(pair.nativeReader, locus)
                    }),
                    ("native, every core", {
                        NativeThreads.forced = ProcessInfo.processInfo.activeProcessorCount
                        pair.native.windows.removeAll()
                        return try variant.fetch(pair.nativeReader, locus)
                    }),
                ]
                var first: AlignmentWindow?
                var expected: ReferenceLayout.Layout?
                for (condition, build) in conditions {
                    let window = try build()
                    let place = "\(locus.regionString) \(variant.label), \(condition)"
                    if let difference = reference.difference(from: window, loadSequence: variant.loadSequence) {
                        outcome.failures.append("\(place): \(difference) differs from PROD's")
                        continue
                    }
                    let layout = expected ?? ReferenceLayout.layout(
                        of: window, viewAsPairs: variant.viewAsPairs, pinned: variant.pinned, rules: variant.rules,
                        line: at, junctions: variant.junctions.isEmpty ? [at] : variant.junctions)
                    expected = layout
                    if let difference = ReferenceLayout.difference(window, layout) {
                        outcome.failures.append("\(place): \(difference) laid out otherwise than PROD")
                    }
                    if let first, let difference = window.firstDifference(from: first) {
                        outcome.failures.append("\(place): \(difference) differs from htslib's")
                    }
                    if first == nil { first = window }
                }
            }
        }
        return outcome
    }

    // MARK: - Whole file

    /// Every record in the file from both engines at once, compared in order,
    /// byte for byte.
    public static func wholeFile(_ pair: Pair, progress: ((Int, Double) -> Void)? = nil) throws -> Outcome {
        var outcome = Outcome()
        let batchRecords = 1 << 16
        let htslibQueue = BatchQueue(), nativeQueue = BatchQueue()
        let started = DispatchTime.now()

        func produce(_ reader: BamReader, into queue: BatchQueue) -> Thread {
            // Read by its own thread alone, once handed over.
            nonisolated(unsafe) let reader = reader
            let thread = Thread {
                var log = RecordLog(capacity: 64 << 20)
                let result = Result {
                    try reader.forEachRecord { record in
                        log.append(record)
                        if log.count == batchRecords {
                            guard queue.put(log) else { return false }
                            log = RecordLog(capacity: 64 << 20)
                        }
                        return true
                    }
                }
                if log.count > 0 { _ = queue.put(log) }
                queue.finish(result.map { _ in () }, seconds: seconds(since: started))
            }
            thread.stackSize = 8 << 20
            thread.start()
            return thread
        }
        let whole = try BamReader(path: pair.htslib.path, threads: 8, engine: .htslib)
        _ = produce(whole, into: htslibQueue)
        _ = produce(pair.nativeReader, into: nativeQueue)

        var compared = 0
        while true {
            let left = htslibQueue.take(), right = nativeQueue.take()
            if left == nil && right == nil { break }
            guard let left, let right else {
                outcome.failures.append("one engine ended after \(compared + (left?.count ?? right?.count ?? 0)) records, the other at \(compared)")
                break
            }
            if let difference = left.difference(from: right) {
                outcome.failures.append("record \(compared + difference.index + 1) in file order: \(difference.what)")
                break
            }
            compared += left.count
            if compared % (batchRecords * 64) == 0 { progress?(compared, seconds(since: started)) }
        }
        htslibQueue.cancel()
        nativeQueue.cancel()
        let (htslibEnd, nativeEnd) = (htslibQueue.waitForEnd(), nativeQueue.waitForEnd())
        if case .failure(let error) = htslibEnd.result { outcome.failures.append("htslib failed: \(error)") }
        if case .failure(let error) = nativeEnd.result { outcome.failures.append("native failed: \(error)") }
        outcome.records = compared
        outcome.checked = 1
        outcome.htslibSeconds = htslibEnd.seconds
        outcome.nativeSeconds = nativeEnd.seconds
        return outcome
    }

    static func seconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
    }
}

/// Records written out as they are held in memory, the 48 byte core, the
/// data length and the data, to compare later byte for byte.
final class RecordLog: @unchecked Sendable {
    private var storage: UnsafeMutableRawPointer
    private var capacity: Int
    private(set) var used = 0
    private(set) var starts: [Int] = []
    var count: Int { starts.count }

    static let coreBytes = MemoryLayout<bam1_core_t>.size

    init(capacity: Int = 1 << 20) {
        self.capacity = capacity
        storage = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
    }

    deinit { storage.deallocate() }

    func clear() {
        used = 0
        starts.removeAll(keepingCapacity: true)
    }

    func append(_ record: UnsafeMutablePointer<bam1_t>) {
        let length = Int(record.pointee.l_data)
        let needed = Self.coreBytes + 4 + length
        if used + needed > capacity {
            var grown = capacity * 2
            while used + needed > grown { grown *= 2 }
            let moved = UnsafeMutableRawPointer.allocate(byteCount: grown, alignment: 16)
            moved.copyMemory(from: storage, byteCount: used)
            storage.deallocate()
            storage = moved
            capacity = grown
        }
        starts.append(used)
        Self.write(record, to: storage + used)
        used += needed
    }

    static func write(_ record: UnsafeMutablePointer<bam1_t>, to destination: UnsafeMutableRawPointer) {
        withUnsafeBytes(of: record.pointee.core) { destination.copyMemory(from: $0.baseAddress!, byteCount: coreBytes) }
        destination.storeBytes(of: record.pointee.l_data, toByteOffset: coreBytes, as: Int32.self)
        let length = Int(record.pointee.l_data)
        if length > 0, let data = record.pointee.data {
            (destination + coreBytes + 4).copyMemory(from: data, byteCount: length)
        }
    }

    private func bytes(of index: Int) -> UnsafeRawBufferPointer {
        let from = starts[index], to = index + 1 < starts.count ? starts[index + 1] : used
        return UnsafeRawBufferPointer(start: storage + from, count: to - from)
    }

    /// What differs between logged record `index` and `record`, or nil.
    func difference(at index: Int, from record: UnsafeMutablePointer<bam1_t>) -> String? {
        guard index < starts.count else { return "not returned by htslib" }
        let length = Self.coreBytes + 4 + Int(record.pointee.l_data)
        let written = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 16)
        defer { written.deallocate() }
        Self.write(record, to: written)
        return Self.describe(bytes(of: index), UnsafeRawBufferPointer(start: written, count: length))
    }

    /// The first record that differs between two logs, and how.
    func difference(from other: RecordLog) -> (index: Int, what: String)? {
        if used == other.used, starts == other.starts, memcmp(storage, other.storage, used) == 0 { return nil }
        for index in 0..<min(count, other.count) {
            if let what = Self.describe(bytes(of: index), other.bytes(of: index)) { return (index, what) }
        }
        return (min(count, other.count), "one batch holds more records")
    }

    /// Fields of bam1_core_t by offset, as htslib 1.24 lays it out.
    private static let fields: [(range: Range<Int>, name: String)] = [
        (0..<8, "position"), (8..<12, "reference"), (12..<14, "bin"), (14..<15, "mapping quality"),
        (15..<16, "name padding"), (16..<18, "flag"), (18..<20, "name length"), (20..<24, "cigar length"),
        (24..<28, "sequence length"), (28..<32, "mate reference"), (32..<40, "mate position"),
        (40..<48, "insert size"), (48..<52, "data length"),
    ]

    static func describe(_ expected: UnsafeRawBufferPointer, _ actual: UnsafeRawBufferPointer) -> String? {
        if expected.count == actual.count, memcmp(expected.baseAddress!, actual.baseAddress!, expected.count) == 0 {
            return nil
        }
        for field in fields where expected.count >= field.range.upperBound && actual.count >= field.range.upperBound {
            if !expected[field.range].elementsEqual(actual[field.range]) { return field.name }
        }
        return "data bytes"
    }
}

/// Batches of records passed from a reading thread to the comparer, a few at
/// most in flight so memory stays bounded.
private final class BatchQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var batches: [RecordLog] = []
    private var ended: (result: Result<Void, Error>, seconds: Double)?
    private var cancelled = false

    func put(_ batch: RecordLog) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while batches.count >= 4 && !cancelled { condition.wait() }
        guard !cancelled else { return false }
        batches.append(batch)
        condition.broadcast()
        return true
    }

    func take() -> RecordLog? {
        condition.lock()
        defer { condition.unlock() }
        while batches.isEmpty && ended == nil { condition.wait() }
        guard !batches.isEmpty else { return nil }
        let batch = batches.removeFirst()
        condition.broadcast()
        return batch
    }

    func finish(_ result: Result<Void, Error>, seconds: Double) {
        condition.lock()
        ended = (result, seconds)
        condition.broadcast()
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    func waitForEnd() -> (result: Result<Void, Error>, seconds: Double) {
        condition.lock()
        defer { condition.unlock() }
        while ended == nil { condition.wait() }
        return ended!
    }
}

/// A small, fast, seeded generator, so a truth set run can be repeated.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
