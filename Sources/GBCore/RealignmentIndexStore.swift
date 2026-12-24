import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(os)
import os
#endif

/// Aligner indexes built by REX, separate from the reference's own folder.
/// A source change gives a new directory; unfinished builds are never used.
public enum RealignmentIndexStore {
    /// The index folder chosen in Settings, empty for REX's own: looked in
    /// for a reference's index, and where one is built.
    public static let chosenFolder = OSAllocatedUnfairLock<String>(initialState: "")

    /// Indexes picked in Settings by their files, wherever they are: looked
    /// in before any folder.
    public static let picked = OSAllocatedUnfairLock<[PickedIndex]>(initialState: [])

    /// An aligner index picked by one of its files, or by the FASTA it sits
    /// beside, whatever that FASTA is called: its prefix and its aligner.
    public struct PickedIndex: Codable, Hashable, Sendable, Identifiable {
        public let prefix: String
        public let tool: Realigner.Tool
        public var id: String { "\(prefix)|\(tool.rawValue)" }
        public var name: String { (prefix as NSString).lastPathComponent }

        public init(prefix: String, tool: Realigner.Tool) {
            self.prefix = prefix
            self.tool = tool
        }

        /// The index a file belongs to: bwa-mem2's where it is whole there,
        /// else bwa's, or nil with neither whole.
        public static func from(file: String) -> PickedIndex? {
            let suffixes = Set(Realigner.Tool.bwaMem2.indexSuffixes + Realigner.Tool.bwa.indexSuffixes + [".img", ".fai"])
                .sorted { $0.count > $1.count }
            let prefix = suffixes.first(where: file.hasSuffix).map { String(file.dropLast($0.count)) } ?? file
            return [Realigner.Tool.bwaMem2, .bwa].first { $0.indexProblemAtPrefix(prefix) == nil }
                .map { PickedIndex(prefix: prefix, tool: $0) }
        }

        /// Its first contigs as its .ann lists them, a line naming each and
        /// one giving its place and length.
        public func contigs(limit: Int = 64) -> [(name: String, length: Int)] {
            guard let handle = FileHandle(forReadingAtPath: prefix + ".ann"),
                  let head = try? handle.read(upToCount: 64 * 1024) else { return [] }
            try? handle.close()
            let lines = String(decoding: head, as: UTF8.self).split(separator: "\n").dropFirst()
            return stride(from: lines.startIndex, to: lines.endIndex - 1, by: 2).prefix(limit).compactMap { at in
                let named = lines[at].split(separator: " "), placed = lines[at + 1].split(separator: " ")
                guard named.count >= 2, placed.count >= 2, let length = Int(placed[1]) else { return nil }
                return (String(named[1]), length)
            }
        }

        public var build: GenomeBuild? { GenomeBuild.infer(contigs: contigs()) }

        /// Whether it is of a genome with transcripts, as RNA is aligned to.
        public var hasTranscripts: Bool {
            guard let ann = try? String(contentsOfFile: prefix + ".ann", encoding: .utf8) else { return false }
            return ann.contains("_tx ")
        }
    }

    /// `~/Library/Application Support/REX/Alignment Indexes`.
    public static var ownDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("REX/Alignment Indexes", isDirectory: true)
    }

    /// Where an index is built: the folder REX_ALIGNMENT_INDEX_DIR names, the
    /// one chosen in Settings, or REX's own.
    public static var directory: URL {
        if let named = ProcessInfo.processInfo.environment["REX_ALIGNMENT_INDEX_DIR"], !named.isEmpty {
            return URL(fileURLWithPath: named, isDirectory: true)
        }
        let chosen = chosenFolder.withLock { $0 }
        return chosen.isEmpty ? ownDirectory : URL(fileURLWithPath: chosen, isDirectory: true)
    }

    /// The index folder, then REX's own when it is another: one REX built
    /// before a folder was chosen is still found.
    static func roots(_ folder: URL) -> [URL] {
        folder.standardizedFileURL.path == ownDirectory.standardizedFileURL.path ? [folder] : [folder, ownDirectory]
    }

    /// Where an aligner's index of a reference is.
    public enum Place: String, Sendable {
        /// At the reference's own path, where the aligner's index command leaves one.
        case beside = "beside the reference"
        /// Picked in Settings by its files.
        case picked = "picked in Settings"
        /// Under the reference's file name in the index folder.
        case folder = "in the index folder"
        /// Built by REX, in the index folder or its own.
        case built = "built by REX"
        /// The pipeline's, downloaded by REX, which Realign runs with.
        case downloaded = "the pipeline's, downloaded by REX"
        /// Whole nowhere.
        case none = "none"
    }

    /// The prefix an aligner takes for a reference's index, and where that is.
    public struct Located: Equatable, Sendable {
        public let prefix: String
        public let place: Place
    }

    /// A reference's index for an aligner: beside the reference first, then
    /// one picked in Settings holding as many bases, then under its file name
    /// in the index folder, of the same length, then one REX built; the
    /// reference itself when none is whole, so what is missing is said of it.
    /// minimap2 needs none, and takes a .mmi REX built.
    public static func locate(_ source: String, tool: Realigner.Tool, folder: URL = directory,
                              picked: [PickedIndex] = picked.withLock { $0 }) -> Located {
        if !tool.indexSuffixes.isEmpty {
            if tool.indexProblemAtPrefix(source, reference: source) == nil { return Located(prefix: source, place: .beside) }
            if let index = picked.first(where: {
                $0.tool == tool && $0.prefix != source && tool.indexProblemAtPrefix($0.prefix, reference: source) == nil
                    && tool.indexMatches($0.prefix, reference: source)
            }) {
                return Located(prefix: index.prefix, place: .picked)
            }
            let named = folder.appendingPathComponent((source as NSString).lastPathComponent).path
            if named != source, tool.indexProblemAtPrefix(named, reference: source) == nil,
               tool.indexMatches(named, reference: source) {
                return Located(prefix: named, place: .folder)
            }
        }
        for root in roots(folder) {
            if let built = built(source, tool: tool, root: root),
               tool.indexProblemAtPrefix(built, reference: source) == nil {
                return Located(prefix: built, place: .built)
            }
        }
        return Located(prefix: source, place: .none)
    }

    /// The prefix to give the aligner for a reference.
    public static func reference(for source: String, tool: Realigner.Tool) -> String {
        locate(source, tool: tool).prefix
    }

    static func folder(reference: String, tool: Realigner.Tool, root: URL) -> URL {
        let path = URL(fileURLWithPath: reference).resolvingSymlinksInPath().path
        var identity = path + "\n" + tool.rawValue
        for source in [reference, reference + ".fai"] {
            let attributes = try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: source).resolvingSymlinksInPath().path)
            identity += "\n\(attributes?[.size] ?? 0) \((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(attributes?[.systemFileNumber] ?? 0)"
        }
        let hash = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(hash, isDirectory: true)
    }

    /// The prefix of an index REX built of a reference in one root, once ready.
    static func built(_ source: String, tool: Realigner.Tool, root: URL) -> String? {
        let folder = folder(reference: source, tool: tool, root: root)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("ready").path) else { return nil }
        let prefix = folder.appendingPathComponent("reference.fa").path
        if tool == .minimap2 {
            let size = (try? FileManager.default.attributesOfItem(atPath: prefix + ".mmi")[.size] as? NSNumber)?.intValue ?? 0
            return size > 0 ? prefix + ".mmi" : nil
        }
        return prefix
    }

    /// An index REX built, as Settings lists it.
    public struct BuiltIndex: Identifiable, Sendable {
        public let folder: URL
        /// The FASTA it was built from.
        public let reference: String
        public let tool: Realigner.Tool
        public let bytes: Int64
        public var id: String { folder.path }
    }

    /// The indexes REX built, in the index folder and its own, finished ones only.
    public static func builtIndexes(folder: URL = directory) -> [BuiltIndex] {
        let manager = FileManager.default
        return roots(folder).flatMap { root -> [BuiltIndex] in
            let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            return folders.compactMap { folder in
                guard manager.fileExists(atPath: folder.appendingPathComponent("ready").path),
                      let reference = try? manager.destinationOfSymbolicLink(
                        atPath: folder.appendingPathComponent("reference.fa").path) else { return nil }
                func has(_ suffix: String) -> Bool {
                    manager.fileExists(atPath: folder.appendingPathComponent("reference.fa" + suffix).path)
                }
                let tool: Realigner.Tool = has(".bwt.2bit.64") ? .bwaMem2 : has(".mmi") ? .minimap2 : .bwa
                // The files built, not the FASTA and .fai it links to.
                let names = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
                let bytes = names.reduce(Int64(0)) { total, name in
                    let attributes = try? manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
                    guard attributes?[.type] as? FileAttributeType == .typeRegular else { return total }
                    return total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
                }
                return BuiltIndex(folder: folder, reference: reference, tool: tool, bytes: bytes)
            }
        }
        .sorted { ($0.reference, $0.tool.rawValue) < ($1.reference, $1.tool.rawValue) }
    }

    /// Takes away an index REX built, and nothing else: a finished folder of
    /// its own in the index folder or REX's own. The FASTA and .fai it links
    /// to are left as they are; only the links go.
    public static func delete(_ index: BuiltIndex, folder: URL = directory) throws {
        // Compared as resolved, as a folder reached through a link is listed by where it is.
        let parent = index.folder.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard roots(folder).contains(where: { $0.resolvingSymlinksInPath().path == parent }),
              FileManager.default.fileExists(atPath: index.folder.appendingPathComponent("ready").path) else {
            throw HtsError.ioFailed("\(index.folder.lastPathComponent) is not an index REX built")
        }
        try ReadOnly.check(index.folder.path, against: [index.reference, index.reference + ".fai"])
        try FileManager.default.removeItem(at: index.folder)
    }

    /// Build only when asked. Every command writes under a staging directory,
    /// then publishes a validated index in one move. Existing source indexes
    /// and FASTA files are only read, including when reached through symlinks.
    @discardableResult
    public static func build(reference source: String, tool: Realigner.Tool, root: URL = directory,
                             executable: String? = nil) throws -> String {
        let manager = FileManager.default
        let resolved = URL(fileURLWithPath: source).resolvingSymlinksInPath().path
        guard manager.fileExists(atPath: resolved), manager.fileExists(atPath: source + ".fai") else {
            throw HtsError.ioFailed("Choose a reference FASTA with a .fai beside it first")
        }
        guard let program = executable ?? Realigner.resolveExecutable(tool.executableName) else {
            throw HtsError.ioFailed("\(tool.rawValue) is not installed; choose it in Settings")
        }
        let destination = folder(reference: source, tool: tool, root: root)
        if let kept = built(source, tool: tool, root: root), tool.indexProblemAtPrefix(kept, reference: source) == nil {
            return kept
        }
        let stage = root.appendingPathComponent("building-" + UUID().uuidString, isDirectory: true)
        let prefix = stage.appendingPathComponent("reference.fa").path
        let sources: [String?] = [source, resolved, source + ".fai"] + tool.indexSuffixes.map { source + $0 }
        try ReadOnly.check(root.path, against: sources)
        try ReadOnly.check(stage.path, against: sources)
        try ReadOnly.check(destination.path, against: sources)
        try manager.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: stage) }
        // The aligner sees a FASTA at a private prefix and puts its outputs
        // beside that prefix. It must never resolve the link for its output.
        for (path, target) in [(prefix, resolved), (prefix + ".fai", URL(fileURLWithPath: source + ".fai").resolvingSymlinksInPath().path)] {
            try ReadOnly.check(path, against: sources)
            try manager.createSymbolicLink(atPath: path, withDestinationPath: target)
        }
        let outputs = tool == .minimap2 ? [prefix + ".mmi"] : tool.indexSuffixes.map { prefix + $0 }
        for output in outputs { try ReadOnly.check(output, against: sources) }
        let arguments = tool == .minimap2 ? ["-x", "sr", "-d", prefix + ".mmi", prefix] : ["index", prefix]
        let result = try Subprocess.run(URL(fileURLWithPath: program), arguments: arguments)
        guard result.status == 0 else {
            throw HtsError.ioFailed("\(tool.rawValue) index build failed: " + Realigner.lastLines(String(decoding: result.stderr, as: UTF8.self), count: 3))
        }
        for output in outputs {
            let size = (try? manager.attributesOfItem(atPath: output)[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0 else { throw HtsError.ioFailed("The index build did not produce \((output as NSString).lastPathComponent)") }
        }
        if let problem = tool.indexProblemAtPrefix(prefix) { throw HtsError.ioFailed(problem) }
        // Do not publish if the source changed while the aligner was running.
        guard destination == folder(reference: source, tool: tool, root: root) else {
            throw HtsError.ioFailed("The reference changed during indexing; build the index again")
        }
        let marker = stage.appendingPathComponent("ready").path
        try ReadOnly.write(Data(), to: marker, against: sources)
        if manager.fileExists(atPath: destination.path) {
            // A complete winner from another build can be reused. Incomplete
            // older output stays untouched; this build reports why it cannot publish.
            if let other = built(source, tool: tool, root: root), tool.indexProblemAtPrefix(other, reference: source) == nil {
                return other
            }
            try manager.removeItem(at: destination)
        }
        try manager.moveItem(at: stage, to: destination)
        return built(source, tool: tool, root: root) ?? source
    }
}
