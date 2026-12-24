import Foundation
import os
import CHTSlib

/// Thin, owning wrapper over an htslib SAM/BAM/CRAM handle.
///
/// One reader owns one `htsFile` and at most one iterator at a time. htslib file
/// handles are not shareable between threads, so a worker that wants concurrent
/// access opens its own reader.
public final class BamReader {

    public let path: String

    private var file: UnsafeMutablePointer<htsFile>
    private var header: UnsafeMutablePointer<sam_hdr_t>
    private var index: OpaquePointer?
    private let threads: Int32
    /// Reference handed to htslib, which CRAM needs in order to decode records.
    private var referenceFasta: String?

    /// Offset of the first record, captured once the header has been consumed,
    /// so that a whole-file scan can be repeated. Negative for formats that are
    /// not bgzf backed, such as CRAM.
    private var dataStart: Int64

    /// An explicitly named index, for remote sources where the conventional
    /// name cannot be derived from the data URL.
    private let indexPath: String?

    /// - Parameters:
    ///   - path: a local path, or an http/https URL.
    ///   - indexPath: where the .bai or .csi lives, when it is not beside the data.
    ///   - threads: extra threads handed to htslib for bgzf decompression.
    /// - Parameters:
    ///   - path: a local path, or an http/https URL.
    ///   - indexPath: where the .bai, .csi or .crai lives, when not beside the data.
    ///   - threads: extra threads handed to htslib for bgzf decompression.
    ///   - referenceFasta: required to decode CRAM. A CRAM naming a reference
    ///     that still exists will find it without this, but that is luck rather
    ///     than something to depend on.
    ///   - engine: who reads the records. Native reads a local BAM with a BAI
    ///     itself; anything else is left to htslib whichever is asked for.
    public init(path: String, indexPath: String? = nil, threads: Int32 = 0,
                referenceFasta: String? = nil, engine: ReadEngine = .preferred) throws {
        self.path = path
        self.indexPath = indexPath
        self.threads = threads
        self.referenceFasta = referenceFasta
        // Before the file is opened: let go of meanwhile, it is the old one's.
        opening = Self.openings.withLock { $0[path]?.count ?? 0 }

        let opened = try Self.openFile(path: path, threads: threads,
                                       referenceFasta: referenceFasta)
        file = opened.file
        header = opened.header
        dataStart = gb_bgzf(opened.file).map { gb_bgzf_tell($0) } ?? -1
        if engine == .native, !Self.isRemote(path), gb_is_bgzf(file) != 0, gb_is_bam(file) != 0 {
            native = NativeBam.shared(path: path, indexPath: indexPath,
                                      targets: sam_hdr_nref(header), dataStart: dataStart)
        }
    }

    /// REX's own reader of this file, when it reads it rather than htslib.
    private(set) var native: NativeBam?

    /// Which opening of its file this reader is of: how many times the file
    /// had been let go of by then. Another can be at its place the next time,
    /// a file written over or a URL that now serves a rerun, so what is worked
    /// out once for every reader of a file, a remote one's index or its depths,
    /// is kept for one opening alone.
    let opening: Int
    /// The pool's count of its file's readers dropped, when it opened this one.
    var evictionsWhenOpened = 0

    private struct Openings {
        var count = 0
        var indexCopies: Set<String> = []
    }
    private static let openings = OSAllocatedUnfairLock(initialState: [String: Openings]())

    /// Lets go of what is kept of a file, once it is closed or read afresh.
    static func letGo(of path: String) {
        let copies = openings.withLock { openings -> Set<String> in
            let old = openings[path] ?? Openings()
            openings[path] = Openings(count: old.count + 1)
            return old.indexCopies
        }
        for copy in copies { try? FileManager.default.removeItem(atPath: copy) }
    }

    /// Who is reading this file's records.
    public var engine: ReadEngine { native == nil ? .htslib : .native }

    private static func openFile(path: String, threads: Int32, referenceFasta: String?)
        throws -> (file: UnsafeMutablePointer<htsFile>, header: UnsafeMutablePointer<sam_hdr_t>) {
        guard let file = hts_open(RequesterPays.billed(path), "r") else {
            // Over a network the reason is the useful part: a refused login
            // and a missing object both arrive here.
            let reason = errno == 0 ? "" : " (\(String(cString: strerror(errno))))"
            throw HtsError.openFailed(path + reason)
        }
        let remote = Self.isRemote(path)

        // Over a network every miss is a round trip, so the decompressed block
        // cache is raised well above the local default. The read size is not:
        // htslib's https reader returns only once its buffer is full, so at
        // 4 MB every view waited for 4 MB to arrive, 9.7 s a view at 500 KB/s
        // where the default's took 0.8 s, and a header read the same. Locally
        // the cache still pays for itself, because panning re-reads the blocks
        // either side of where it already was.
        if !remote { gb_set_block_size(file, 256 << 10) }
        gb_set_cache_size(file, remote ? 128 << 20 : 32 << 20)
        // Must be set before any record is read, or CRAM decoding fails.
        if let referenceFasta, !referenceFasta.isEmpty {
            hts_set_fai_filename(file, referenceFasta)
        }
        // Threads last. Turning them on starts a thread reading ahead at
        // once, and the block size above reallocates the buffer it reads
        // into: set afterwards, a read still arriving over the network was
        // written into freed memory, and REX crashed opening a URL. Over a
        // network the waiting is in the reading, not the inflating, and that
        // thread downloaded a 4 MB block nobody had asked for the moment each
        // reader opened, so a remote file is read on the caller's thread.
        if threads > 0, !remote {
            hts_set_threads(file, threads)
        }
        guard let header = sam_hdr_read(file) else {
            hts_close(file)
            throw HtsError.headerFailed(path)
        }
        return (file, header)
    }

    /// True for a CRAM, which cannot be read without a reference.
    public var isCram: Bool { gb_is_cram(file) != 0 }

    /// Points htslib at a reference and reopens, since the reference has to be
    /// in place before the first record is read.
    public func useReference(_ fastaPath: String) throws {
        guard referenceFasta != fastaPath else { return }
        let reopened = try Self.openFile(path: path, threads: threads,
                                         referenceFasta: fastaPath)
        if let index { hts_idx_destroy(index) }
        index = nil
        sam_hdr_destroy(header)
        hts_close(file)
        file = reopened.file
        header = reopened.header
        referenceFasta = fastaPath
        dataStart = gb_bgzf(file).map { gb_bgzf_tell($0) } ?? -1
    }

    deinit {
        if let index { hts_idx_destroy(index) }
        sam_hdr_destroy(header)
        hts_close(file)
    }

    /// Exposed so record formatting helpers can reach the header.
    var headerPointer: UnsafeMutablePointer<sam_hdr_t> { header }

    // MARK: - Header

    public var referenceCount: Int {
        Int(sam_hdr_nref(header))
    }

    public var referenceNames: [String] {
        (0..<referenceCount).compactMap { i in
            sam_hdr_tid2name(header, Int32(i)).map { String(cString: $0) }
        }
    }

    /// The header as text, @HD to the last @CO.
    public var headerText: String {
        sam_hdr_str(header).map { String(cString: $0) } ?? ""
    }

    /// What expressions read from the header, contig names and read groups'
    /// libraries, made the first time a fetch asks.
    public var expressionHeader: ExpressionHeader {
        if let made = madeExpressionHeader { return made }
        let made = ExpressionHeader(contigs: referenceNames, text: headerText)
        madeExpressionHeader = made
        return made
    }
    private var madeExpressionHeader: ExpressionHeader?

    public func referenceLength(_ tid: Int32) -> Int {
        Int(sam_hdr_tid2len(header, tid))
    }

    public func referenceName(_ tid: Int32) -> String? {
        sam_hdr_tid2name(header, tid).map { String(cString: $0) }
    }

    // MARK: - Index

    /// The loaded index, for callers that read its counters rather than query it.
    public func loadIndex() throws -> OpaquePointer { try loadedIndex() }

    public func referenceId(_ name: String) -> Int32? {
        let tid = sam_hdr_name2tid(header, name)
        return tid >= 0 ? tid : nil
    }

    /// Loads the BAI/CSI index on first use. Required for any region query.
    private func loadedIndex() throws -> OpaquePointer {
        if let index { return index }
        // A CRAM's index is htslib's own business, and is not kept.
        let loaded = if let copies = Self.remoteIndexCopies, isRemote, gb_is_cram(file) == 0 {
            try remoteIndex(keepingCopyIn: copies)
        } else {
            try index(at: indexPath)
        }
        index = loaded
        return loaded
    }

    private func index(at location: String?) throws -> OpaquePointer {
        // The index location is separate, which is what makes a signed URL
        // pair work. No flags: by default htslib saves a remote index into
        // the current directory before reading it, and an app opened from
        // the Dock or Finder runs in /, which cannot be written, so every
        // remote open failed there while working from a terminal.
        // A remote file given no index has the one beside it asked for
        // first: htslib asks for a BAM's .csi before its .bai, and waits out
        // its minute-long low speed timeout on the missing file that Cloud
        // Storage answers.
        let isCram = gb_is_cram(file) != 0
        let billed = RequesterPays.billed(path)
        if location == nil {
            for beside in Self.indexesBeside(path, isCram: isCram) {
                if let loaded = sam_index_load3(file, billed, RequesterPays.billed(beside), 0) { return loaded }
            }
        }
        // Left to find a remote CRAM's index itself, htslib saves it into the
        // current directory whatever the flags, so it is never asked to.
        if location == nil, isRemote, isCram { throw HtsError.indexMissing(path) }
        guard let loaded = sam_index_load3(file, billed, location.map(RequesterPays.billed), 0) else {
            throw location.map { HtsError.indexUnreadable($0) } ?? HtsError.indexMissing(path)
        }
        return loaded
    }

    /// The indexes a remote file given none is read with, by the names htslib
    /// looks for beside it: a CRAM's x.cram.crai or x.crai, a BAM's x.bam.bai
    /// before htslib looks for the others itself. None for a local file, which
    /// htslib finds itself, or a signed URL, whose signature is good for its
    /// own object alone.
    static func indexesBeside(_ path: String, isCram: Bool) -> [String] {
        guard isRemote(path), !path.contains("?") else { return [] }
        guard isCram else { return [path + ".bai"] }
        let stem = path.lowercased().hasSuffix(".cram") ? [String(path.dropLast(".cram".count)) + ".crai"] : []
        return [path + ".crai"] + stem
    }

    /// A folder of the app's own where a remote BAM's index is kept once read,
    /// so every reader of that BAM after the first loads it from there rather
    /// than over the network, until the BAM is let go of. An index runs to
    /// megabytes, and REX opens a reader per worker. Nil, as in tests and the
    /// command line, keeps none. Set once at launch, before any reader opens.
    nonisolated(unsafe) public static var remoteIndexCopies: URL?

    /// One lock per kept copy: a reader waits while another fetches the same
    /// index, then loads its copy, rather than fetching it too.
    private static let copyLocks = OSAllocatedUnfairLock(uncheckedState: [String: NSLock]())

    private func remoteIndex(keepingCopyIn folder: URL) throws -> OpaquePointer {
        // One for each opening: a rerun at the same URL was read by the index
        // of the file before it, and gave the wrong reads, or none, until REX
        // was opened again.
        let stem = folder.appendingPathComponent(String(NameHash.of("\(path)|\(indexPath ?? "")|\(opening)"), radix: 16)).path
        let lock = Self.copyLocks.withLockUnchecked { locks in
            if let held = locks[stem] { return held }
            let made = NSLock()
            locks[stem] = made
            return made
        }
        lock.lock()
        defer { lock.unlock() }
        for copy in [stem + ".bai", stem + ".csi"] where FileManager.default.fileExists(atPath: copy) {
            if let loaded = sam_index_load3(file, path, copy, 0) { return loaded }
        }
        let loaded = try index(at: indexPath)
        // Without a copy the next reader fetches the index again, and that is all.
        let copy = stem + (hts_idx_fmt(loaded) == HTS_FMT_CSI ? ".csi" : ".bai")
        if (try? Self.saveIndexCopy(loaded, of: path, indexPath: indexPath, to: copy)) != nil {
            _ = Self.openings.withLock { [path] in $0[path, default: Openings()].indexCopies.insert(copy) }
        }
        return loaded
    }

    /// Writes a loaded index to `copy`, whole or not at all, and never over a
    /// source or an index beside one.
    static func saveIndexCopy(_ index: OpaquePointer, of path: String, indexPath: String?, to copy: String) throws {
        let partial = copy + ".part"
        for written in [copy, partial] {
            try ReadOnly.check(written, against: [path, indexPath])
        }
        guard hts_idx_save_as(index, path, partial, hts_idx_fmt(index)) == 0, rename(partial, copy) == 0 else {
            try? FileManager.default.removeItem(atPath: partial)
            throw HtsError.ioFailed("could not keep a copy of the index of \(path)")
        }
    }

    /// Whether each block is read once, as by a slice, and so kept nowhere.
    private(set) var readsOnce = false

    /// For a reader that reads each block once, as a slice's do: its blocks
    /// are read in the background, kept out of the engine's shared cache,
    /// and htslib keeps only the last few. A slice's sixteen readers held up
    /// to 128 MB each, and filled the shared cache, pushing out what the views
    /// had read. The few are the block one piece of a region ends in and the
    /// next begins in, which, kept by none, was fetched again.
    public func readEachBlockOnce() {
        readsOnce = true
        gb_set_cache_size(file, 4 << 20)
    }

    // MARK: - Iteration

    /// Visits every record overlapping `region` (an htslib locus string such as
    /// `chr7:140,753,000-140,754,000`). Return `false` from `body` to stop early.
    ///
    /// The record pointer is reused between callbacks, copy anything you keep.
    @discardableResult
    public func forEachRecord(region: String,
                              _ body: (UnsafeMutablePointer<bam1_t>) -> Bool) throws -> Int {
        if region != "*", let native, let query = try native.parse(region: region, header: header) {
            return try native.forEachRecord(tid: query.tid, beg: query.beg, end: query.end,
                                            region: region, once: readsOnce, body)
        }
        let index = try loadedIndex()
        guard let iterator = sam_itr_querys(index, header, region) else {
            throw HtsError.badRegion(region)
        }
        defer { hts_itr_destroy(iterator) }

        guard let record = bam_init1() else { throw HtsError.ioFailed("bam_init1 failed") }
        defer { bam_destroy1(record) }

        var visited = 0
        while true {
            let status = sam_itr_next(file, iterator, record)
            if status < -1 { throw HtsError.readFailed(status) }
            if status < 0 { break }
            visited += 1
            if !body(record) { break }
        }
        return visited
    }

    /// The names of the reads over `region` that `keep` takes, each once and in
    /// file order, up to `limit`. `shouldStop` is asked every few thousand reads.
    public func readNames(in region: String, limit: Int, shouldStop: () -> Bool = { false },
                          where keep: (String) -> Bool) throws -> [String] {
        var names: [String] = []
        var visited = 0
        try forEachRecord(region: region) { record in
            visited += 1
            if visited % 4_096 == 0, shouldStop() { return false }
            let name = String(cString: gb_qname(record))
            if !names.contains(name), keep(name) { names.append(name) }
            return names.count < limit
        }
        return names
    }

    /// Readies the blocks either side of `locus` in the background, so the
    /// next pan finds them inflated. Only the native engine keeps blocks.
    public func prefetch(around locus: Locus) {
        guard let native, let tid = referenceId(locus.contig) else { return }
        let width = Int64(locus.length)
        native.prefetch(tid: tid, beg: max(0, Int64(locus.start) - width), end: Int64(locus.start))
        native.prefetch(tid: tid, beg: Int64(locus.end), end: Int64(locus.end) + width)
    }

    /// True when this source is remote, which rules out a whole-file scan.
    public var isRemote: Bool { Self.isRemote(path) }

    /// A path htslib reads over the network rather than from this Mac. The one
    /// test for it, so that nothing treats an s3:// path as a local file.
    public static func isRemote(_ path: String) -> Bool {
        ["http://", "https://", "s3://", "gs://"].contains { path.hasPrefix($0) }
    }

    /// Rewinds to the first record so a whole-file scan can be repeated.
    ///
    /// Seekable bgzf only. A stream (a pipe, or a remote handle that cannot
    /// range-request) has no way back, and says so rather than silently
    /// returning an empty scan.
    private func rewindToFirstRecord() throws {
        if isRemote {
            throw HtsError.ioFailed(
                "A whole file scan is not available for a remote source. Region queries are.")
        }

        // bgzf backed formats seek back cheaply. CRAM is not bgzf, so it is
        // reopened instead, which is the only portable way to start over.
        if dataStart >= 0, let bgzf = gb_bgzf(file) {
            if bgzf_seek(bgzf, dataStart, SEEK_SET) < 0 {
                throw HtsError.ioFailed("could not rewind \(path)")
            }
            return
        }

        let reopened = try Self.openFile(path: path, threads: threads,
                                         referenceFasta: referenceFasta)
        sam_hdr_destroy(header)
        hts_close(file)
        file = reopened.file
        header = reopened.header
        dataStart = gb_bgzf(file).map { gb_bgzf_tell($0) } ?? -1
    }

    /// Visits every record in the file, in storage order. No index needed.
    ///
    /// Rewinds first, so repeated calls each see the whole file.
    @discardableResult
    public func forEachRecord(_ body: (UnsafeMutablePointer<bam1_t>) -> Bool) throws -> Int {
        if let native { return try native.forEachRecordInFile(body) }
        try rewindToFirstRecord()
        guard let record = bam_init1() else { throw HtsError.ioFailed("bam_init1 failed") }
        defer { bam_destroy1(record) }

        var visited = 0
        while true {
            let status = sam_read1(file, header, record)
            if status < -1 { throw HtsError.readFailed(status) }
            if status < 0 { break }
            visited += 1
            if !body(record) { break }
        }
        return visited
    }

    // MARK: - M0 verification

    /// Record count for a region. Equivalent to `samtools view -c <bam> <region>`.
    public func countRecords(region: String) throws -> Int {
        try forEachRecord(region: region) { _ in true }
    }

    /// Record count for the whole file. Equivalent to `samtools view -c <bam>`.
    public func countRecords() throws -> Int {
        try forEachRecord { _ in true }
    }
}

// MARK: - Record accessors

/// Query length of a record, for callers outside this module.
public func gbQueryLength(_ record: UnsafeMutablePointer<bam1_t>) -> Int32 {
    gb_l_qseq(record)
}

extension UnsafeMutablePointer where Pointee == bam1_t {

    public var queryName: String {
        gb_qname(self).map { String(cString: $0) } ?? ""
    }

    /// Query name as raw bytes, without constructing a Swift String. Hot path helper.
    ///
    /// A record with no name yields an empty buffer rather than dereferencing
    /// null, so a malformed BAM degrades instead of crashing.
    public func withQueryNameBytes<R>(_ body: (UnsafeRawBufferPointer) -> R) -> R {
        guard let start = gb_qname(self) else {
            return body(UnsafeRawBufferPointer(start: nil, count: 0))
        }
        let length = Int(pointee.core.l_qname) - Int(pointee.core.l_extranul) - 1
        return body(UnsafeRawBufferPointer(start: start, count: max(0, length)))
    }

    public var tid: Int32 { pointee.core.tid }
    public var position: Int64 { pointee.core.pos }
    public var endPosition: Int64 { bam_endpos(self) }
    public var mappingQuality: UInt8 { pointee.core.qual }
    public var flag: UInt16 { pointee.core.flag }
    public var mateTid: Int32 { pointee.core.mtid }
    public var matePosition: Int64 { pointee.core.mpos }
    public var insertSize: Int64 { pointee.core.isize }
    public var queryLength: Int32 { gb_l_qseq(self) }
    public var isReverse: Bool { gb_is_rev(self) != 0 }

    public var isSecondary: Bool { flag & UInt16(BAM_FSECONDARY) != 0 }
    public var isSupplementary: Bool { flag & UInt16(BAM_FSUPPLEMENTARY) != 0 }
    public var isUnmapped: Bool { flag & UInt16(BAM_FUNMAP) != 0 }
    public var isPrimary: Bool { !isSecondary && !isSupplementary }
}
