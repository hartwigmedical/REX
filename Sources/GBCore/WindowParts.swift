import Foundation
import os
import CHTSlib

/// A growable run of values, written without the copy-on-write check an
/// array append makes. Each one belongs to one part of one fetch.
final class WindowColumn<T> {
    private(set) var base: UnsafeMutablePointer<T>
    private(set) var count = 0
    private var capacity: Int

    init(capacity: Int = 4_096) {
        self.capacity = max(16, capacity)
        base = .allocate(capacity: self.capacity)
    }

    deinit {
        base.deinitialize(count: count)
        base.deallocate()
    }

    var buffer: UnsafeBufferPointer<T> { UnsafeBufferPointer(start: base, count: count) }

    @inline(__always)
    func append(_ value: T) {
        if count == capacity { grow(to: count + 1) }
        (base + count).initialize(to: value)
        count += 1
    }

    func append(_ values: UnsafePointer<T>, count added: Int) {
        guard added > 0 else { return }
        if count + added > capacity { grow(to: count + added) }
        (base + count).initialize(from: values, count: added)
        count += added
    }

    private func grow(to needed: Int) {
        var size = capacity * 2
        while size < needed { size *= 2 }
        let moved = UnsafeMutablePointer<T>.allocate(capacity: size)
        moved.moveInitialize(from: base, count: count)
        base.deallocate()
        base = moved
        capacity = size
    }
}

/// The reads a fetch admits from one run of consecutive records, kept column
/// by column until the window joins every run's, in file order.
final class WindowPart: @unchecked Sendable {

    /// What a fetch lets in, fixed for the whole fetch.
    struct Admission: @unchecked Sendable {
        let safetyCeiling: Int
        let includeSecondary: Bool
        let pinned: Set<UInt64>
        let rules: ReadRules
        let loadsSequence: Bool
        let span: Range<Int>
        /// Unmapped reads placed at their mate's position, the unmapped half
        /// of a half-mapped pair, drawn grey beside it.
        var includeUnmapped = false
        /// Filter's checks of a read's length, fragment, fields and bases.
        var checks: RecordChecks? = nil
    }

    let admission: Admission
    let start: WindowColumn<Int32>
    let end: WindowColumn<Int32>
    let mapq: WindowColumn<UInt8>
    let flag: WindowColumn<UInt16>
    let insertSize: WindowColumn<Int32>
    let mateTid: WindowColumn<Int32>
    let matePosition: WindowColumn<Int32>
    let nameHash: WindowColumn<UInt64>
    /// Each read's name, kept until the part is whole and hashed then, four
    /// at a time, which hashing each as it comes cannot do.
    private let names: WindowColumn<UInt8>
    private let nameLengths: WindowColumn<UInt8>
    let cigarCount: WindowColumn<Int32>
    let cigarArena: WindowColumn<UInt32>
    /// Where each read is drawn from and to, its soft clips included.
    let drawnFrom: WindowColumn<Int32>
    let drawnTo: WindowColumn<Int32>
    /// Each read's row, when the parts are packed as they come in.
    let rows: WindowColumn<Int32>
    let sequenceLength: WindowColumn<Int32>
    let sequenceArena: WindowColumn<UInt8>
    /// Each base's quality, a byte a base, kept with the bases.
    let qualityArena: WindowColumn<UInt8>
    /// An Ultima read's t0, a byte a base, kept for a read with an insertion
    /// or a deletion, whose marks are drawn from it: its length, 0 for any
    /// other read, and its bytes.
    let t0Length: WindowColumn<Int32>
    let t0Arena: WindowColumn<UInt8>
    /// Coverage updates: an offset into the span, doubled, plus one where it
    /// takes one away.
    let coverage: WindowColumn<Int32>
    /// The reads this part leaves out, for the Filter panel's counts: where
    /// each lies, its MAPQ and its kind, as AlignmentWindow.ReadKind.
    let leftStart: WindowColumn<Int32>
    let leftEnd: WindowColumn<Int32>
    let leftMapq: WindowColumn<UInt8>
    let leftKind: WindowColumn<UInt8>
    /// This part's depth at each span offset from `depthFrom` on, worked out
    /// from its updates once the part is whole; nil until then.
    private var depth: UnsafeMutablePointer<Int32>?
    private var depthFrom = 0
    private var depthCount = 0
    private let requestedTags: [String]
    /// Whether a read left out is told split by its SA tag.
    private let readsSplit: Bool
    private(set) var tagText: [[String?]]
    private(set) var tagNumber: [[Double]]
    private(set) var omitted = 0
    private(set) var tid: Int32 = -1
    /// Records the iterator returned, admitted or not.
    private(set) var visited = 0

    var count: Int { start.count }

    deinit { depth?.deallocate() }

    /// What is left once every record is in: the name hashes, and the depth.
    func finish() {
        finishNames()
        finishDepth()
    }

    /// NameHash.of each read's name, FNV-1a byte by byte, for four reads at
    /// once: each hash waits on its own last step, so four go as fast as one.
    private func finishNames() {
        guard nameHash.count < nameLengths.count else { return }
        let basis: UInt64 = 0xcbf2_9ce4_8422_2325, prime: UInt64 = 0x0000_0100_0000_01b3
        let lengths = nameLengths.base, total = nameLengths.count
        var at = names.base
        var index = 0
        while index + 4 <= total {
            let l0 = Int(lengths[index]), l1 = Int(lengths[index + 1])
            let l2 = Int(lengths[index + 2]), l3 = Int(lengths[index + 3])
            let p0 = at, p1 = p0 + l0, p2 = p1 + l1, p3 = p2 + l2
            var h0 = basis, h1 = basis, h2 = basis, h3 = basis
            let shared = min(min(l0, l1), min(l2, l3))
            var k = 0
            while k < shared {
                h0 = (h0 ^ UInt64(p0[k])) &* prime
                h1 = (h1 ^ UInt64(p1[k])) &* prime
                h2 = (h2 ^ UInt64(p2[k])) &* prime
                h3 = (h3 ^ UInt64(p3[k])) &* prime
                k += 1
            }
            var k0 = k, k1 = k, k2 = k, k3 = k
            while k0 < l0 { h0 = (h0 ^ UInt64(p0[k0])) &* prime; k0 += 1 }
            while k1 < l1 { h1 = (h1 ^ UInt64(p1[k1])) &* prime; k1 += 1 }
            while k2 < l2 { h2 = (h2 ^ UInt64(p2[k2])) &* prime; k2 += 1 }
            while k3 < l3 { h3 = (h3 ^ UInt64(p3[k3])) &* prime; k3 += 1 }
            nameHash.append(h0)
            nameHash.append(h1)
            nameHash.append(h2)
            nameHash.append(h3)
            at = p3 + l3
            index += 4
        }
        while index < total {
            let length = Int(lengths[index])
            nameHash.append(NameHash.of(UnsafeRawBufferPointer(start: at, count: length)))
            at += length
            index += 1
        }
    }

    /// Works this part's updates out into its depth over the offsets they
    /// touch, as the one prefix sum a window takes would give them.
    private func finishDepth() {
        guard depth == nil else { return }
        let events = coverage.buffer
        var low = Int32.max, high = Int32.min
        for event in events {
            low = min(low, event >> 1)
            high = max(high, event >> 1)
        }
        guard low < high else { depth = .allocate(capacity: 1); return }
        let width = Int(high - low)
        let changes = UnsafeMutablePointer<Int32>.allocate(capacity: width + 1)
        changes.initialize(repeating: 0, count: width + 1)
        for event in events {
            let at = Int((event >> 1) - low)
            if event & 1 == 0 { changes[at] &+= 1 } else { changes[at] &-= 1 }
        }
        var running: Int32 = 0
        for offset in 0..<width {
            running &+= changes[offset]
            changes[offset] = running
        }
        depth = changes
        depthFrom = Int(low)
        depthCount = width
    }

    /// Adds this part's depth at span offsets `from..<to` into `total`.
    func addDepth(into total: UnsafeMutablePointer<Int32>, from: Int, to: Int) {
        guard let depth else { return }
        let low = max(from, depthFrom), high = min(to, depthFrom + depthCount)
        guard low < high else { return }
        let source = depth + (low - depthFrom)
        let target = total + low
        for offset in 0..<(high - low) { target[offset] &+= source[offset] }
    }

    init(_ admission: Admission, expectedReads: Int = 4_096) {
        self.admission = admission
        let reads = max(64, expectedReads)
        start = WindowColumn(capacity: reads)
        end = WindowColumn(capacity: reads)
        mapq = WindowColumn(capacity: reads)
        flag = WindowColumn(capacity: reads)
        insertSize = WindowColumn(capacity: reads)
        mateTid = WindowColumn(capacity: reads)
        matePosition = WindowColumn(capacity: reads)
        nameHash = WindowColumn(capacity: reads)
        names = WindowColumn(capacity: reads * 40)
        nameLengths = WindowColumn(capacity: reads)
        cigarCount = WindowColumn(capacity: reads)
        cigarArena = WindowColumn(capacity: reads * 2)
        drawnFrom = WindowColumn(capacity: reads)
        drawnTo = WindowColumn(capacity: reads)
        rows = WindowColumn(capacity: reads)
        sequenceLength = WindowColumn(capacity: reads)
        sequenceArena = WindowColumn(capacity: admission.loadsSequence ? reads * 76 : 16)
        qualityArena = WindowColumn(capacity: admission.loadsSequence ? reads * 151 : 16)
        t0Length = WindowColumn(capacity: reads)
        t0Arena = WindowColumn(capacity: 16)
        coverage = WindowColumn(capacity: reads * 2)
        // As REX starts only duplicates are left out, a few in a hundred.
        leftStart = WindowColumn(capacity: reads / 8)
        leftEnd = WindowColumn(capacity: reads / 8)
        leftMapq = WindowColumn(capacity: reads / 8)
        leftKind = WindowColumn(capacity: reads / 8)
        requestedTags = admission.rules.requiredTags
        readsSplit = requestedTags.contains("SA")
        tagText = requestedTags.map { _ in [] }
        tagNumber = requestedTags.map { _ in [] }
    }

    /// Every step a fetch takes with one record the iterator returns, in
    /// order. `endPosition` is where it ends, as bam_endpos gives it.
    func visit(_ record: UnsafeMutablePointer<bam1_t>, endPosition: Int64) {
        visited += 1
        // An unmapped read has no alignment of its own: it spans its length
        // from where it was placed.
        let endPosition = record.isUnmapped
            ? Int64(record.pointee.core.pos) + Int64(record.pointee.core.l_qseq) : endPosition
        if record.isUnmapped && !admission.includeUnmapped { leave(record, endPosition: endPosition); return }
        if !admission.includeSecondary && record.isSecondary { leave(record, endPosition: endPosition); return }

        // Filters run before anything is stored, so a rejected read costs
        // only the flag checks and a note of its place, MAPQ and kind.
        let isPinnedRead = !admission.pinned.isEmpty
            && admission.pinned.contains(record.withQueryNameBytes { NameHash.of($0) })
        if !isPinnedRead && (!AlignmentWindow.passes(record, filter: admission.rules.filter)
                             || admission.checks?.passes(record) == false) {
            leave(record, endPosition: endPosition)
            return
        }

        Cigar.alignedBlockEvents(of: record, over: admission.span, into: coverage)

        // A searched read is kept whatever the count.
        if !isPinnedRead && count >= admission.safetyCeiling {
            omitted += 1
            return
        }

        if tid < 0 { tid = record.tid }
        append(record, endPosition: endPosition)
        if !requestedTags.isEmpty { captureTags(record) }
    }

    /// Notes a read left out, for the Filter panel to count.
    private func leave(_ record: UnsafeMutablePointer<bam1_t>, endPosition: Int64) {
        let core = record.pointee.core
        leftStart.append(Int32(truncatingIfNeeded: core.pos))
        leftEnd.append(Int32(truncatingIfNeeded: endPosition))
        leftMapq.append(core.qual)
        let operations = Int(core.n_cigar)
        let clipped = operations > 0 && gb_cigar(record).map {
            AlignmentWindow.ReadKind.clips(first: $0[0], last: $0[operations - 1])
        } ?? false
        // A split read is known by its SA tag only while the tag is read.
        let split = readsSplit && gb_aux_get(record, "SA") != nil
        leftKind.append(AlignmentWindow.ReadKind(flag: core.flag, clipped: clipped, split: split,
                                                 mateElsewhere: RecordChecks.mateElsewhere(core)).rawValue)
    }

    private func append(_ record: UnsafeMutablePointer<bam1_t>, endPosition: Int64) {
        let core = record.pointee.core
        start.append(Int32(truncatingIfNeeded: core.pos))
        end.append(Int32(truncatingIfNeeded: endPosition))
        mapq.append(core.qual)
        flag.append(core.flag)
        insertSize.append(Int32(truncatingIfNeeded: core.isize))
        mateTid.append(core.mtid)
        matePosition.append(Int32(truncatingIfNeeded: core.mpos))
        record.withQueryNameBytes { name in
            let length = min(name.count, 255)
            if let base = name.baseAddress {
                names.append(base.assumingMemoryBound(to: UInt8.self), count: length)
            }
            nameLengths.append(UInt8(length))
        }

        let operations = Int(core.n_cigar)
        cigarCount.append(Int32(operations))
        // As Cigar.softClips: hard clips are looked past, never counted.
        var leading = 0, trailing = 0
        if let cigar = gb_cigar(record) {
            cigarArena.append(cigar, count: operations)
            var k = 0
            while k < operations {
                let packed = cigar[k]
                if packed & 0xf != UInt32(BAM_CHARD_CLIP) {
                    if packed & 0xf == UInt32(BAM_CSOFT_CLIP) { leading = Int(packed >> 4) }
                    break
                }
                k += 1
            }
            k = operations - 1
            while k >= 0 {
                let packed = cigar[k]
                if packed & 0xf != UInt32(BAM_CHARD_CLIP) {
                    if packed & 0xf == UInt32(BAM_CSOFT_CLIP) { trailing = Int(packed >> 4) }
                    break
                }
                k -= 1
            }
        }
        drawnFrom.append(Int32(truncatingIfNeeded: core.pos) - Int32(leading))
        drawnTo.append(Int32(truncatingIfNeeded: endPosition) + Int32(trailing))

        // With sequence loading off the arena stays empty, which halves the
        // per-read cost. Mismatch display needs the bases, so it is unavailable
        // until the window is refetched with loading on.
        let bases = admission.loadsSequence ? Int(core.l_qseq) : 0
        sequenceLength.append(Int32(bases))
        if admission.loadsSequence, let sequence = gb_seq(record) {
            sequenceArena.append(sequence, count: (bases + 1) / 2)
        }
        // A base's quality says how far its call can be taken at its word.
        if admission.loadsSequence, let quality = gb_qual(record) {
            qualityArena.append(quality, count: bases)
        }
        // An Ultima read's t0, for the marks on its insertions and deletions:
        // looked up only for a read that has one.
        var t0Kept = 0
        if admission.loadsSequence, Self.hasIndel(record, operations: operations),
           let tag = gb_aux_get(record, "t0"), UInt8(bitPattern: gb_aux_type(tag)) == UInt8(ascii: "Z"),
           let text = bam_aux2Z(tag) {
            t0Kept = min(Int(strlen(text)), bases)
            for at in 0..<t0Kept {
                // Phred+33, a character a base.
                let character = UInt8(bitPattern: text[at])
                t0Arena.append(character >= 33 ? character - 33 : 0)
            }
        }
        t0Length.append(Int32(t0Kept))
    }

    /// Whether a record's CIGAR holds an insertion or a deletion.
    private static func hasIndel(_ record: UnsafeMutablePointer<bam1_t>, operations: Int) -> Bool {
        guard let cigar = gb_cigar(record) else { return false }
        for at in 0..<operations {
            let operation = cigar[at] & 0xf
            if operation == UInt32(BAM_CINS) || operation == UInt32(BAM_CDEL) { return true }
        }
        return false
    }

    /// Reads the tags the rules named, as text and, where possible, as a number.
    private func captureTags(_ record: UnsafeMutablePointer<bam1_t>) {
        for (slot, tag) in requestedTags.enumerated() {
            var text: String?
            var number = Double.nan

            tag.withCString { name in
                guard let pointer = gb_aux_get(record, name) else { return }
                switch UInt8(bitPattern: gb_aux_type(pointer)) {
                case UInt8(ascii: "c"), UInt8(ascii: "C"), UInt8(ascii: "s"),
                     UInt8(ascii: "S"), UInt8(ascii: "i"), UInt8(ascii: "I"):
                    let value = bam_aux2i(pointer)
                    number = Double(value)
                    text = String(value)
                case UInt8(ascii: "f"), UInt8(ascii: "d"):
                    let value = bam_aux2f(pointer)
                    number = value
                    text = String(value)
                case UInt8(ascii: "A"):
                    text = String(UnicodeScalar(UInt8(bitPattern: bam_aux2A(pointer))))
                default:
                    if let string = bam_aux2Z(pointer) { text = String(cString: string) }
                }
            }
            tagText[slot].append(text)
            tagNumber[slot].append(number)
        }
    }

    // MARK: - Parallel

    /// How a run of records ended.
    private enum Ending {
        /// At the very record the next run starts with.
        case joined
        /// Where htslib's iterator stops: nothing after it counts.
        case finished
        /// Anything else: the window is built one record at a time instead.
        case unsure
    }

    /// The window's records in runs that start where the BAI's linear index
    /// says a record starts, each run decoded and admitted on its own thread.
    /// Every run must end on the record the next one starts with, or the
    /// parts are thrown away and the window built one record at a time, so
    /// the result is always the one that build gives. Nil under htslib.
    static func inParallel(reader: BamReader, locus: Locus, admission: Admission, follower: PartFollower? = nil,
                           trace: NativeTrace? = nil, profile: RequestProfile? = nil) -> (parts: [WindowPart], followed: Bool)? {
        guard let native = reader.native,
              let query = try? native.parse(region: locus.regionString, header: reader.headerPointer),
              let plan = native.runs(tid: query.tid, beg: query.beg, end: query.end, trace: trace, profile: profile) else { return nil }
        let decoding = profile?.begin("parallel decode and pack")
        defer { profile?.end(decoding) }
        let chunks = plan.chunks
        guard !chunks.isEmpty else { return ([WindowPart(admission, expectedReads: 64)], false) }
        let runs = plan.starts.count
        var parts = [WindowPart?](repeating: nil, count: runs)
        var endings = [Ending](repeating: .unsure, count: runs)
        let next = OSAllocatedUnfairLock(initialState: 0)
        let kept = OSAllocatedUnfairLock(initialState: 0)
        let queryBeg = max(0, query.beg), queryEnd = query.end, tid = query.tid
        let targets = native.targets
        let lazy = plan.blocks as? NativeLazyBlocks
        // Blocks still to inflate are worth threads of their own, even for a
        // region with one run to decode.
        let uninflated = lazy.map { $0.count - $0.cachedCount } ?? 0
        let workers = min(NativeThreads.interactive, max(runs, runs + uninflated / 4))
        let inflating = OSAllocatedUnfairLock(initialState: 0)
        // Where reading qual needs qualities as much as a tag needs tags.
        let withoutTags = admission.rules.requiredTags.isEmpty && admission.checks?.readsQualities != true
        // Which runs are done, and the next the follower takes, in order.
        let progress = OSAllocatedUnfairLock(initialState: (done: [Bool](repeating: false, count: runs), next: 0,
                                                            stopped: false))
        let packing = OSAllocatedUnfairLock()
        let followTime = OSAllocatedUnfairLock(initialState: UInt64(0))

        parts.withUnsafeMutableBufferPointer { parts in
            endings.withUnsafeMutableBufferPointer { endings in
                // Each run writes only its own part and ending, and the
                // follower reads one only once its run says it is done.
                nonisolated(unsafe) let partBase = parts.baseAddress!, endingBase = endings.baseAddress!
                /// Follows every run done so far after the last one followed,
                /// if no other thread is following. Whoever is re-checks once
                /// it lets go, so no finished run waits past the end.
                nonisolated(unsafe) let advance: () -> Void = {
                    guard let follower else { return }
                    while true {
                        let held: Void? = packing.withLockIfAvailableUnchecked { () -> Void in
                            while true {
                                let run: Int? = progress.withLock { state in
                                    guard !state.stopped, state.next < runs, state.done[state.next] else { return nil }
                                    return state.next
                                }
                                guard let run, let part = partBase[run] else { return }
                                let ending = endingBase[run]
                                guard ending != .unsure else {
                                    progress.withLock { $0.stopped = true }
                                    return
                                }
                                let began = trace == nil ? 0 : DispatchTime.now().uptimeNanoseconds
                                let following = profile?.begin("follow rows")
                                follower.follow(part)
                                profile?.end(following)
                                if trace != nil {
                                    followTime.withLock { $0 += DispatchTime.now().uptimeNanoseconds - began }
                                }
                                progress.withLock { state in
                                    state.next += 1
                                    if ending == .finished { state.stopped = true }
                                }
                            }
                        }
                        guard held != nil, progress.withLock({ state in
                            !state.stopped && state.next < runs && state.done[state.next]
                        }) else { return }
                    }
                }
                DispatchQueue.concurrentPerform(iterations: workers) { _ in
                    let worker = profile?.begin("decode worker")
                    defer { profile?.end(worker) }
                    guard let record = bam_init1() else { return }
                    defer { bam_destroy1(record) }
                    let scratch = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
                    defer { scratch.deallocate() }
                    while true {
                        let run = next.withLock { value -> Int in
                            defer { value += 1 }
                            return value
                        }
                        // With every run taken, a thread inflates blocks ahead
                        // of the threads decoding, in file order.
                        guard run < runs else {
                            guard let lazy else { return }
                            while true {
                                let ahead = inflating.withLock { value -> Int in
                                    defer { value += 1 }
                                    return value
                                }
                                guard ahead < lazy.count else { return }
                                lazy.inflateAhead(ahead)
                            }
                        }
                        let decodingRun = profile?.begin("decode run")
                        let first = plan.starts[run]
                        let limit = run + 1 < runs ? plan.starts[run + 1] : nil
                        let part = WindowPart(admission, expectedReads: plan.expectedReads[run])
                        var stream = NativeStream(source: plan.blocks)
                        var current = first.chunk
                        var offset = first.offset
                        stream.seek(offset)
                        var ending = Ending.finished
                        var sinceCheck = 0

                        // hts_itr_next, step for step, from the middle of a chunk.
                        reading: while true {
                            if offset >= chunks[current].v {
                                if current == chunks.count - 1 { ending = .finished; break reading }
                                if chunks[current].v != chunks[current + 1].u {
                                    stream.seek(chunks[current + 1].u)
                                    offset = stream.tell
                                }
                                current += 1
                            }
                            if let limit, offset >= limit.offset {
                                ending = offset == limit.offset && current == limit.chunk ? .joined : .unsure
                                break reading
                            }
                            var recordEnd: Int64 = 0
                            let status = NativeRecords.read(&stream, into: record, targets: targets, scratch: scratch,
                                                            endPosition: &recordEnd,
                                                            withoutQualities: withoutTags && !admission.loadsSequence,
                                                            withoutTags: withoutTags && admission.loadsSequence)
                            guard status >= 0 else {
                                ending = status == -1 ? .finished : .unsure
                                break reading
                            }
                            offset = stream.tell
                            let recordBeg = record.pointee.core.pos
                            if record.pointee.core.tid != tid || recordBeg >= queryEnd {
                                ending = .finished
                                break reading
                            }
                            if recordEnd > queryBeg && queryEnd > recordBeg {
                                part.visit(record, endPosition: recordEnd)
                                // Past the ceiling only the one record at a
                                // time build knows which reads it keeps.
                                sinceCheck += 1
                                if sinceCheck == 1_024 {
                                    sinceCheck = 0
                                    let total = kept.withLock { value -> Int in
                                        value += 1_024
                                        return value
                                    }
                                    if total > admission.safetyCeiling { ending = .unsure; break reading }
                                }
                            }
                        }
                        let finishing = profile?.begin("hash names and finish depth")
                        part.finish()
                        profile?.end(finishing)
                        profile?.end(decodingRun)
                        partBase[run] = part
                        endingBase[run] = ending
                        progress.withLock { $0.done[run] = true }
                        advance()
                    }
                }
                advance()
            }
        }

        trace?.mark("decode")
        trace?.notes.append("\(workers) threads")
        if follower != nil { trace?.notes.append(String(format: "packing %.2f ms", Double(followTime.withLock { $0 }) / 1e6)) }
        if let lazy { trace?.notes.append("\(lazy.inflated) inflated") }
        var used: [WindowPart] = []
        for run in 0..<runs {
            guard endings[run] != .unsure, let part = parts[run] else { return nil }
            used.append(part)
            if endings[run] == .finished { break }
        }
        guard used.reduce(0, { $0 + $1.count }) <= admission.safetyCeiling,
              used.allSatisfy({ $0.omitted == 0 }) else { return nil }
        let followed = follower.map { $0.inOrder && $0.followed == used.count } ?? false
        return (used, followed)
    }
}
