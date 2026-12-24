import Foundation
#if canImport(os)
import os
#endif
import CHTSlib

/// A small BAM for a few regions, cut from a large one, local or remote.
///
/// It holds every record over the regions and, for each read whose primary
/// alignment is there, the rest of that read wherever it aligns: its mate,
/// its supplementaries and its secondaries, and the mate's too. So the slice
/// behaves as the whole file would for those reads. With a read-name index
/// every record of those reads is found. Without one, as for a remote BAM,
/// they are followed from the mate fields and the SA tags, which find every
/// mate and supplementary. XA is not followed: an aligner that writes XA, as
/// TARS does, writes no secondary records, and one that writes secondaries,
/// as STAR does, lists them nowhere, so those elsewhere need the index.
public enum Slicer {
    public struct Summary: Sendable {
        public let recordsWritten: Int
        /// Reads whose primary was in the regions.
        public let reads: Int
        public let outputPath: String
        /// The index written beside it, nil when it could not be.
        public let indexPath: String?
        public let followedByNameIndex: Bool
    }

    public static func slice(sourcePath: String, indexPath: String? = nil,
                             referenceFasta: String? = nil, nameIndex: NameIndexReader? = nil,
                             regions: [Locus], outputPath: String,
                             protecting others: [String?] = [],
                             shouldStop: (@Sendable () -> Bool)? = nil,
                             progress: (@Sendable (Double, String) -> Void)? = nil) throws -> Summary {
        // Checked now, rather than after a long remote read.
        for written in [outputPath, outputPath + ".bai"] {
            try ReadOnly.check(written, against: [sourcePath, indexPath] + others)
        }
        let reader = try BamReader(path: sourcePath, indexPath: indexPath, threads: 4,
                                   referenceFasta: referenceFasta)
        return try slice(from: reader, sourcePath: sourcePath, indexPath: indexPath,
                         referenceFasta: referenceFasta, nameIndex: nameIndex, regions: regions,
                         outputPath: outputPath, protecting: others, shouldStop: shouldStop, progress: progress)
    }

    /// The same, from a reader already open on the source, so a remote BAM's
    /// header and index are read once for reading the regions and slicing both.
    public static func slice(from reader: BamReader, sourcePath: String, indexPath: String?,
                             referenceFasta: String? = nil, nameIndex: NameIndexReader?,
                             regions: [Locus], outputPath: String,
                             protecting others: [String?] = [],
                             shouldStop: (@Sendable () -> Bool)? = nil,
                             progress: (@Sendable (Double, String) -> Void)? = nil) throws -> Summary {
        // Against every BAM open, not this one alone: a slice named as one
        // would have written over it.
        for written in [outputPath, outputPath + ".bai"] {
            try ReadOnly.check(written, against: [sourcePath, indexPath] + others)
        }
        let readers = Readers(first: reader) {
            try BamReader(path: sourcePath, indexPath: indexPath, threads: 2, referenceFasta: referenceFasta)
        }
        var kept = KeptRecords()
        defer { kept.destroy() }

        // The regions are the first half of the work, following the second.
        let parts = regions.flatMap(pieces(of:))
        progress?(0, "reading the regions")
        let found = try query(parts.map(\.regionString), on: readers, shouldStop: shouldStop) { done in
            progress?(0.5 * Double(done) / Double(parts.count), "reading the regions, \(done) of \(parts.count)")
        } visit: { record, _, own, out in
            if !record.isSecondary && !record.isSupplementary {
                out.reads.insert(name(of: record))
                out.places.formUnion(pointers(from: record, reader: own))
            }
            return true
        }
        kept.adopt(found.records)
        let reads = found.reads
        var places = found.places

        let swept = regions.compactMap { region in
            reader.referenceId(region.contig).map { (tid: $0, range: region.start..<region.end) }
        }
        func unswept(_ place: Place) -> Bool {
            !swept.contains { $0.tid == place.tid && $0.range.contains(Int(place.position)) }
        }

        if let nameIndex {
            // The index knows every place each read aligns.
            for read in reads {
                for candidate in nameIndex.candidates(for: read) {
                    places.insert(Place(tid: candidate.tid, position: Int64(candidate.position)))
                }
            }
            try collect(places.filter(unswept), reads: reads, readers: readers,
                        into: &kept, from: 0.5, to: 0.95, shouldStop: shouldStop, progress: progress)
        } else {
            // Followed from the tags, and again from whatever that finds, such
            // as a mate's own supplementaries, until nothing new turns up.
            var looked = Set<Place>()
            var next = places.filter(unswept)
            var round = 0
            while !next.isEmpty {
                looked.formUnion(next)
                // Each round of following takes half of what is left.
                let from = 0.5 + 0.45 * (1 - pow(0.5, Double(round)))
                let found = try collect(next, reads: reads, readers: readers,
                                        into: &kept, from: from,
                                        to: 0.5 + 0.45 * (1 - pow(0.5, Double(round + 1))),
                                        shouldStop: shouldStop, progress: progress)
                next = found.subtracting(looked).filter(unswept)
                round += 1
            }
        }

        if shouldStop?() ?? false { throw Stopped() }
        progress?(0.95, "writing \(kept.records.count) records")
        let (written, index) = try BamWriter.write(&kept.records, header: reader.headerPointer,
                                                   to: outputPath, sources: [sourcePath, indexPath] + others)
        return Summary(recordsWritten: written, reads: reads.count, outputPath: outputPath,
                       indexPath: index, followedByNameIndex: nameIndex != nil)
    }

    /// The regions asked for, as written: one to a line, or ; between them.
    /// Within one, spaces and commas can separate its contig, start and end.
    public static func entries(in text: String) -> [String] {
        text.split(whereSeparator: { $0.isNewline || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Where a read has another record: a reference and a 0-based start.
    struct Place: Hashable, Comparable {
        let tid: Int32
        let position: Int64
        static func < (left: Place, right: Place) -> Bool {
            left.tid != right.tid ? left.tid < right.tid : left.position < right.position
        }
    }

    /// The other places a primary record points at: its mate and its SA
    /// entries, whose positions are 1-based.
    static func pointers(from record: UnsafeMutablePointer<bam1_t>, reader: BamReader) -> Set<Place> {
        var places = Set<Place>()
        let flag = record.flag
        if flag & UInt16(BAM_FPAIRED) != 0, flag & UInt16(BAM_FMUNMAP) == 0, record.mateTid >= 0 {
            places.insert(Place(tid: record.mateTid, position: record.matePosition))
        }
        let placements = SamTags.splits(tag("SA", of: record))
        for placement in placements {
            if let tid = reader.referenceId(placement.contig) {
                places.insert(Place(tid: tid, position: Int64(placement.position - 1)))
            }
        }
        return places
    }

    /// Reads records of `reads` that start at `places`, merging places that sit
    /// close together into one query, and returns where those records point.
    @discardableResult
    private static func collect(_ places: Set<Place>, reads: Set<String>, readers: Readers,
                                into kept: inout KeptRecords, from: Double, to: Double,
                                shouldStop: (@Sendable () -> Bool)?,
                                progress: (@Sendable (Double, String) -> Void)?) throws -> Set<Place> {
        let reader = try readers.reader(0)
        let windows = merged(places.sorted()).compactMap { window in
            reader.referenceName(window.tid).map {
                (places: window.places, region: "\($0):\(window.start + 1)-\(window.end + 1)")
            }
        }
        let found = try query(windows.map(\.region), on: readers, shouldStop: shouldStop) { done in
            progress?(from + (to - from) * Double(done) / Double(windows.count),
                      "following reads elsewhere, \(done) of \(windows.count)")
        } visit: { record, index, own, out in
            guard windows[index].places.contains(Place(tid: record.tid, position: record.position)),
                  reads.contains(name(of: record)) else { return false }
            if !record.isSecondary { out.places.formUnion(pointers(from: record, reader: own)) }
            return true
        }
        kept.adopt(found.records)
        return found.places
    }

    /// What some queries found: copies of the records kept, the reads whose
    /// primaries were among them, and the places those records point at.
    struct Found {
        var records: [UnsafeMutablePointer<bam1_t>] = []
        var reads = Set<String>()
        var places = Set<Place>()

        mutating func add(_ other: Found) {
            records += other.records
            reads.formUnion(other.reads)
            places.formUnion(other.places)
        }
    }

    /// Queries at once: one per core, up to sixteen, so a local BAM keeps the
    /// cores busy and a remote one has that many connections open.
    static let workers = min(16, max(4, ProcessInfo.processInfo.activeProcessorCount))

    /// Runs `regions` on up to `workers` readers at once, each with its own
    /// connection: a remote BAM pays a round trip per query, and they need not
    /// wait on one another. `visit` sees each record, which of the regions it
    /// came from and the reader that read it, and says whether to keep a copy.
    private static func query(_ regions: [String], on readers: Readers,
                              shouldStop: (@Sendable () -> Bool)?,
                              progress: @Sendable (Int) -> Void,
                              visit: @Sendable (UnsafeMutablePointer<bam1_t>, Int, BamReader, inout Found) -> Bool)
        throws -> Found {
        let stopped: @Sendable () -> Bool = { shouldStop?() ?? false }
        let next = OSAllocatedUnfairLock(initialState: 0)
        let shared = OSAllocatedUnfairLock(uncheckedState: Gathered())

        DispatchQueue.concurrentPerform(iterations: min(workers, regions.count)) { worker in
            var found = Found()
            defer { shared.withLockUnchecked { $0.found.add(found) } }
            var own: BamReader
            do { own = try readers.reader(worker) } catch {
                shared.withLockUnchecked { $0.failure = $0.failure ?? error }
                return
            }
            // A remote read cut short, as when a connection drops, is asked
            // again on a new connection. Records it saw twice are kept once.
            func run(_ index: Int) throws {
                for attempt in 1... {
                    do {
                        var count = 0
                        try own.forEachRecord(region: regions[index]) { record in
                            // Now and then: every worker asking at every record would queue on the flag.
                            count += 1
                            if count % 4_096 == 0, stopped() { return false }
                            if visit(record, index, own, &found), let copy = bam_dup1(record) {
                                found.records.append(copy)
                            }
                            return true
                        }
                        return
                    } catch HtsError.readFailed where own.isRemote && attempt <= 3 {
                        Thread.sleep(forTimeInterval: Double(attempt))
                        own = try readers.fresh(worker)
                    }
                }
            }
            while true {
                let index = next.withLock { value -> Int in
                    defer { value += 1 }
                    return value
                }
                guard index < regions.count, shared.withLockUnchecked({ $0.failure == nil }), !stopped() else { break }
                do { try run(index) } catch {
                    shared.withLockUnchecked { $0.failure = $0.failure ?? error }
                    break
                }
                progress(shared.withLockUnchecked { state -> Int in
                    state.done += 1
                    return state.done
                })
            }
        }

        let gathered = shared.withLockUnchecked { $0 }
        if gathered.failure != nil || stopped() {
            for record in gathered.found.records { bam_destroy1(record) }
            throw gathered.failure ?? Stopped()
        }
        return gathered.found
    }

    /// What the readers of one query have found between them, and how far
    /// they have got.
    private struct Gathered {
        var found = Found()
        var done = 0
        var failure: Error?
    }

    /// One reader per worker: for the first the one already open, and for the
    /// rest one opened when first needed and kept for later queries, since
    /// opening a remote BAM reads its header and index again. Each is only
    /// ever used by its own worker, one query at a time.
    private final class Readers: @unchecked Sendable {
        private let opened: OSAllocatedUnfairLock<[Int: BamReader]>
        private let open: @Sendable () throws -> BamReader

        init(first: BamReader, open: @escaping @Sendable () throws -> BamReader) {
            // A slice reads each block once, so none is kept.
            first.readEachBlockOnce()
            opened = OSAllocatedUnfairLock(uncheckedState: [0: first])
            self.open = {
                let reader = try open()
                reader.readEachBlockOnce()
                return reader
            }
        }

        func reader(_ worker: Int) throws -> BamReader {
            if let reader = opened.withLockUnchecked({ $0[worker] }) { return reader }
            return try fresh(worker)
        }

        /// A new reader for the worker, in place of any it had.
        func fresh(_ worker: Int) throws -> BamReader {
            // Opened outside the lock, so the workers open theirs at once.
            let reader = try open()
            opened.withLockUnchecked { $0[worker] = reader }
            return reader
        }
    }

    /// How much of a region one query takes, so a large region is read by
    /// several readers at once rather than by one.
    static let pieceLength = 50_000

    static func pieces(of region: Locus) -> [Locus] {
        stride(from: region.start, to: region.end, by: pieceLength).map {
            Locus(contig: region.contig, start: $0, end: min($0 + pieceLength, region.end))
        }
    }

    /// Places on one reference within a few kilobases, as one query each: a
    /// remote BAM pays a round trip per query.
    static func merged(_ places: [Place]) -> [(tid: Int32, start: Int64, end: Int64, places: Set<Place>)] {
        var windows: [(tid: Int32, start: Int64, end: Int64, places: Set<Place>)] = []
        for place in places {
            if let last = windows.last, last.tid == place.tid, place.position - last.end <= 5_000,
               place.position - last.start <= 200_000 {
                windows[windows.count - 1].end = place.position
                windows[windows.count - 1].places.insert(place)
            } else {
                windows.append((place.tid, place.position, place.position, [place]))
            }
        }
        return windows
    }

    private static func name(of record: UnsafeMutablePointer<bam1_t>) -> String {
        String(cString: gb_qname(record))
    }

    private static func tag(_ name: String, of record: UnsafeMutablePointer<bam1_t>) -> String {
        guard let value = gb_aux_get(record, name), let text = bam_aux2Z(value) else { return "" }
        return String(cString: text)
    }

    /// The records a slice holds, each once, however many ways it was reached.
    struct KeptRecords {
        var records: [UnsafeMutablePointer<bam1_t>] = []
        private var seen = Set<RecordIdentity>()

        /// Takes over copies made for the slice, destroying any it holds already.
        mutating func adopt(_ copies: [UnsafeMutablePointer<bam1_t>]) {
            for record in copies {
                if seen.insert(RecordIdentity(record)).inserted { records.append(record) } else { bam_destroy1(record) }
            }
        }

        func destroy() { for record in records { bam_destroy1(record) } }
    }
}
