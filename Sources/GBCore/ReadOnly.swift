import Foundation

/// REX never changes a read. Every alignment file is opened read only, and
/// nothing REX writes may land on a file it reads from: a BAM or CRAM, or the
/// index beside one. Every writer asks here first, because an export named
/// after its source would otherwise truncate that source the moment it opened.
public enum ReadOnly {
    public struct Refused: Error, CustomStringConvertible {
        public let path: String
        public var description: String {
            "refused to write \(path): REX never writes over a BAM, CRAM or index it reads"
        }
    }

    /// Throws when `output` is one of `sources`, or an index htslib could find
    /// beside one: the same path once links are followed, or the same file
    /// under another name. Remote sources cannot be written to, so are left out.
    public static func check(_ output: String, against sources: [String?]) throws {
        let target = resolved(output)
        for source in sources.compactMap({ $0 }) where !BamReader.isRemote(source) {
            for path in guarded(source) where resolved(path) == target || isSameFile(path, output) {
                throw Refused(path: output)
            }
        }
    }

    /// Writes `data` to `path`, unless that is a source or an index beside one.
    public static func write(_ data: Data, to path: String, against sources: [String?]) throws {
        try check(path, against: sources)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// A source and the indexes that can sit beside it. Not its .rni: that
    /// sidecar is REX's own, and rebuilding it is how a stale one is replaced.
    private static func guarded(_ source: String) -> [String] {
        let stem = (source as NSString).deletingPathExtension
        return [source, source + ".bai", source + ".csi", source + ".crai",
                stem + ".bai", stem + ".csi", stem + ".crai"]
    }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Two names for one file, as a hard link gives.
    private static func isSameFile(_ first: String, _ second: String) -> Bool {
        func identity(_ path: String) -> (UInt64, UInt64)? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
                  let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
            else { return nil }
            return (device, inode)
        }
        guard let one = identity(first), let other = identity(second) else { return false }
        return one == other
    }
}
