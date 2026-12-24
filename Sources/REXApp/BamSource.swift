import Foundation
import Perception
import GBCore

/// One loaded BAM and the window currently rendered for it.
///
/// Each source owns its reader, because htslib file handles are not shareable
/// between threads, and its own window, because downsampling is applied per
/// source rather than across the stack.
@MainActor
@Perceptible
final class BamSource: Identifiable {
    let id = UUID()
    /// When it was asked for, among the BAMs opened: its tracks stack in this
    /// order, whichever opened first.
    var openOrder = 0
    let path: String
    /// Where the index lives, when not beside the data. Remote sources need
    /// this on every reader, not just the first.
    let indexPath: String?
    private(set) var referenceFasta: String?
    /// Its file's name, or a redacted URL; once its file changed on disk,
    /// with when, so it stands apart from the new file opened beside it.
    private(set) var name: String
    let reader: BamReader
    /// A local file and its index as they were when opened. Its reads are
    /// read only while they still are.
    let stamp: FileStamp?
    /// When its file, or its index, was found written over or replaced since
    /// it was opened. From then it is not read again: it keeps the reads it
    /// had, and opening the file again opens the new one as its own track.
    private(set) var changedOnDisk: Date?

    /// Marks it changed on disk at `time`, named for it.
    func markChanged(at time: Date) {
        guard changedOnDisk == nil else { return }
        changedOnDisk = time
        name += ", before \(Self.when(time))"
        isLoading = false
    }

    /// A time as short as says it: the hour today, the day too before.
    static func when(_ time: Date) -> String {
        time.formatted(date: Calendar.current.isDateInToday(time) ? .omitted : .abbreviated, time: .shortened)
    }

    /// Where the file is, without a signed URL's query, which is a credential.
    var location: String { Self.location(of: path) }

    static func location(of path: String) -> String {
        guard BamReader.isRemote(path), var components = URLComponents(string: path) else { return path }
        components.query = nil
        return components.string ?? path
    }

    /// The file's own name, without its folder or bucket.
    var fileName: String { (location as NSString).lastPathComponent }
    private(set) var nameIndex: NameIndexReader?
    let contigs: [(name: String, length: Int)]

    enum IndexState: Equatable {
        case ready
        case building(recordsSoFar: Int)
        case absent
        /// Not possible for this source, which is not the same as having failed.
        case unavailable(String)
        case failed(String)
        /// Too big to build unasked: its size, waiting for a yes in Settings.
        case waiting(Int64)

        /// The reason, for a tooltip or the problem log.
        var reason: String {
            switch self {
            case .ready, .building, .absent: ""
            case .unavailable(let why), .failed(let why): why
            case .waiting(let bytes):
                "Not built unasked: it would take about \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)). "
                    + "Build it in Settings, Read name indexes."
            }
        }
    }

    var indexState: IndexState = .absent
    /// Why an existing sidecar was rejected, when one was.
    private(set) var staleSidecarDetail: String?

    /// Window and the locus it was fetched for, updated together.
    var window: AlignmentWindow?
    /// The same source fetched at the compare locus, for the split view.
    var compareWindow: AlignmentWindow?
    /// Each half's window kept while its view is too wide for reads, shown
    /// again when the half zooms back in to it rather than read again.
    @PerceptionIgnored var heldWindow: AlignmentWindow?
    @PerceptionIgnored var heldCompareWindow: AlignmentWindow?
    /// Depth estimated from the index over a view too wide for reads, for
    /// each half.
    var estimate: DepthEstimate?
    var compareEstimate: DepthEstimate?
    var renderedLocus: Locus?
    var isLoading = false
    /// What the reads' fetch is doing now, in each half, for the overlay
    /// over them to say while they load.
    @PerceptionIgnored var loadProgress: LoadProgress?
    @PerceptionIgnored var compareLoadProgress: LoadProgress?
    var topQuality: Int?

    /// True for an http or https source, which changes what is possible: region
    /// queries work, a whole file scan does not.
    let isRemote: Bool

    /// True for a CRAM, which cannot decode records without a reference.
    var isCram: Bool { reader.isCram }

    /// Everything opening a source reads, carried across from the task that
    /// read it to the main actor exactly once.
    struct Opened: @unchecked Sendable {
        let reader: BamReader
        let referenceFasta: String?
        let nameIndex: NameIndexReader?
        /// Why a sidecar that is there cannot be used.
        let staleSidecarDetail: String?
        /// A local file and its index as they were just before opening.
        var stamp: FileStamp? = nil
    }

    /// Opens a source off the main actor, with `reference` asked for there
    /// too, since finding one lists folders.
    ///
    /// For a remote source the reader downloads the header and the whole
    /// index, and for a local one the first read of a folder can wait on a
    /// macOS permission prompt. Done on the main actor, either froze the
    /// window for as long as it took, with nothing on screen to say why.
    nonisolated static func open(path: String, indexPath: String?,
                                 reference: @escaping @Sendable () -> String?) async throws -> Opened {
        try await Task.detached(priority: .userInitiated) {
            let referenceFasta = reference()
            // Taken before the file is opened: written over in between, the
            // source is taken for changed, never the other way round.
            let stamp = FileStamp.of(path: path, indexPath: indexPath)
            let reader = try BamReader(path: path, indexPath: indexPath, threads: 4,
                                       referenceFasta: referenceFasta)
            guard !BamReader.isRemote(path), let sidecar = NameIndexStore.existing(forBam: path),
                  let index = try? NameIndexReader(path: sidecar) else {
                return Opened(reader: reader, referenceFasta: referenceFasta, nameIndex: nil,
                              staleSidecarDetail: nil, stamp: stamp)
            }
            guard index.isCurrent(forBam: path) else {
                // Distinguished from never having had one, because a partial
                // file left by an interrupted build looks valid otherwise.
                return Opened(reader: reader, referenceFasta: referenceFasta, nameIndex: nil,
                              staleSidecarDetail: index.isTruncated
                                  ? "the existing sidecar is incomplete, \(index.truncationDetail)"
                                  : "the existing sidecar was built from a different copy of this file",
                              stamp: stamp)
            }
            return Opened(reader: reader, referenceFasta: referenceFasta, nameIndex: index,
                          staleSidecarDetail: nil, stamp: stamp)
        }.value
    }

    init(path: String, indexPath: String?, opened: Opened) {
        self.path = path
        self.indexPath = indexPath
        referenceFasta = opened.referenceFasta
        isRemote = BamReader.isRemote(path)
        name = isRemote
            ? RemoteRequest.redacted(path)
            : URL(fileURLWithPath: path).lastPathComponent
        reader = opened.reader
        stamp = opened.stamp
        contigs = opened.reader.referenceNames.enumerated().map {
            ($0.element, opened.reader.referenceLength(Int32($0.offset)))
        }
        nameIndex = opened.nameIndex
        indexState = opened.nameIndex == nil ? .absent : .ready
        staleSidecarDetail = opened.staleSidecarDetail
    }

    /// The reference a CRAM's records are decoded with from now on. Its own
    /// reader is asked for the header alone, so stays as it is: opened again
    /// with the reference, a remote one held the window still for its header.
    func useReference(_ path: String) { referenceFasta = path }

    /// The most a read name index takes before it is built only when asked
    /// for: a whole genome's runs to tens of gigabytes, 40 GB for a 120 GB BAM.
    static let unaskedIndexBytes: Int64 = 4 << 30

    /// Builds the read name index in the background, in REX's own folder,
    /// unasked when it will take under unaskedIndexBytes, else once asked.
    ///
    /// Without it a read search only sees the current window. The index costs
    /// 16 bytes per alignment on disk.
    func buildNameIndexIfNeeded(activity: Activity? = nil,
                                diagnostics: Diagnostics? = nil,
                                log: EventLog? = nil,
                                asked: Bool = false) {
        switch indexState {
        case .absent: break
        case .waiting where asked: break
        default: return
        }
        // Building the sidecar means reading the whole file, which over a
        // network is the entire object. Remote sources go without.
        guard !isRemote else {
            log?.info("index", "\(name): skipped, remote source")
            indexState = .unavailable(
                "Read name search needs a local copy. Building the sidecar means reading the whole object over the network.")
            return
        }
        indexState = .building(recordsSoFar: 0)
        guard !asked else { return buildNameIndex(activity: activity, diagnostics: diagnostics, log: log) }
        let sourcePath = path
        let label = name
        Task {
            // Its size from the BAI's counts, before a byte of it is written.
            let bytes = await Task.detached(priority: .utility) { NameIndexBuilder.indexBytes(forBam: sourcePath) }.value
            if let bytes, bytes > Self.unaskedIndexBytes {
                self.indexState = .waiting(bytes)
                let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                log?.info("index", "\(label): not built unasked, it would take about \(size)")
                diagnostics?.record(.note, what: "Read names not indexed for \(label)",
                                    detail: "Its index would take about \(size) of disk.",
                                    remedy: "Build it in Settings, Read name indexes, to find a read anywhere in it. "
                                        + "Until then a read is found in the view.")
                return
            }
            self.buildNameIndex(activity: activity, diagnostics: diagnostics, log: log)
        }
    }

    private func buildNameIndex(activity: Activity?, diagnostics: Diagnostics?, log: EventLog?) {
        let sourcePath = path
        // Built in REX's own folder, never beside the BAM.
        let sidecar = NameIndexStore.path(forBam: path)

        let job = activity?.begin("Indexing read names", detail: name, background: true)

        let label = name
        log?.info("index", "\(label): building read name sidecar")
        if let stale = staleSidecarDetail {
            log?.warning("index", "\(label): \(stale)")
        }
        if let stale = staleSidecarDetail {
            diagnostics?.record(.note, what: "Rebuilding the read name index for \(label)",
                                detail: stale,
                                remedy: "Read name search works on what is in view until it finishes.",
                                reference: sidecar)
        }

        Task {
            defer { if let job { activity?.end(job) } }
            let outcome = await Task.detached(priority: .background) { () -> Result<Void, Error> in
                Result {
                    let builder = NameIndexBuilder(bamPath: sourcePath, outputPath: sidecar,
                                                   threads: 4)
                    _ = try builder.build()
                }
            }.value

            switch outcome {
            case .success:
                if let index = try? NameIndexReader(path: sidecar) {
                    self.nameIndex = index
                    self.indexState = .ready
                    log?.info("index", "\(label): ready, \(index.count) records")
                } else {
                    let why = "the sidecar was written but could not be read back"
                    self.indexState = .failed(why)
                    diagnostics?.record(.failure, what: "Read name index failed for \(label)",
                                        detail: why, reference: sidecar)
                }
            case .failure(let error):
                let why = (error as? HtsError)?.description ?? "\(error)"
                self.indexState = .failed(why)
                log?.error("index", "\(label): \(why)")
                diagnostics?.record(.failure, what: "Read name index failed for \(label)",
                                    detail: why,
                                    remedy: "Read name search falls back to what is in view. Everything else still works.",
                                    reference: sidecar)
            }
        }
    }

    var indexSummary: String {
        switch indexState {
        case .ready: "indexed"
        case .building: "indexing"
        case .absent: ""
        case .unavailable: "no read search"
        case .failed: "index failed"
        case .waiting: "names not indexed"
        }
    }

    var summary: String {
        // What a file written over since shows is what was read before:
        // short, to fit the gutter's two lines, its tooltip saying the rest.
        if let changed = changedOnDisk {
            return "changed on disk \(Self.when(changed))" + (window.map { "; \($0.count) reads kept" } ?? "")
        }
        // Without a window it is either fetching one, or the view is too
        // wide to fetch, which "loading" said too, for as long as it lasted.
        guard let window else { return isLoading ? "loading" : "" }
        var parts = ["\(window.count) reads", "\(window.rowCount) rows"]
        if window.omitted > 0 { parts.append("\(window.omitted) not shown") }
        // Over this many, mismatches are drawn only once a base is a point
        // wide or more, which went without a word.
        if window.loadsSequence && window.count > ReadsPicture.farMismatchReads { parts.append("mismatches zoomed in only") }
        return parts.joined(separator: ", ")
    }
}
