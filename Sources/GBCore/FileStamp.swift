import Foundation

/// What a local file and its index were when it was opened, to tell when
/// either has changed on disk since: written over, replaced or gone.
///
/// A file written over under an open reader is read at the old index's
/// offsets in the new bytes, and a reader opened afresh reads a file the
/// window on screen was never built from. A source whose stamp no longer
/// matches is not read again; opened again, it is a new source.
public struct FileStamp: Hashable, Sendable {
    let file: NativeFile.Identity
    let index: NativeFile.Identity?

    /// The stamp of a local file and the index htslib would read with it, or
    /// nil for a remote file, or one that is not there.
    public static func of(path: String, indexPath: String?) -> FileStamp? {
        guard !BamReader.isRemote(path), let file = NativeFile.identity(of: path) else { return nil }
        let candidates = indexPath.map { [$0] } ?? indexCandidates(for: path)
        return FileStamp(file: file, index: candidates.lazy.compactMap(NativeFile.identity(of:)).first)
    }

    /// When the file was last written, as its modification time says.
    public var modified: Date { Date(timeIntervalSince1970: Double(file.modified) / 1_000_000_000) }

    /// Where htslib looks for a local file's index, in its order: a BAM's
    /// x.bam.csi, x.csi, x.bam.bai and x.bai, a CRAM's x.cram.crai and x.crai.
    static func indexCandidates(for path: String) -> [String] {
        let stem = (path as NSString).deletingPathExtension
        return path.lowercased().hasSuffix(".cram")
            ? [path + ".crai", stem + ".crai"]
            : [path + ".csi", stem + ".csi", path + ".bai", stem + ".bai"]
    }
}
