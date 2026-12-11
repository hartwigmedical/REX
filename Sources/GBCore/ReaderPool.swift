import Foundation

/// Keeps open readers so a fetch does not have to open the source again.
///
/// Opening costs a header read and an index load. Locally that is cheap enough
/// to ignore; over a network it is a download of both on every pan, and an
/// index can be several megabytes. htslib file handles cannot be shared between
/// threads, so readers are not shared, they are lent out one at a time and
/// handed back.
public final class ReaderPool: @unchecked Sendable {

    public struct Key: Hashable, Sendable {
        public let path: String
        let indexPath: String?
        let referenceFasta: String?
        /// The file as it was when its source opened it: a reader is lent
        /// only while it is still so. Nil reads whatever is there.
        let stamp: FileStamp?

        public init(path: String, indexPath: String? = nil, referenceFasta: String? = nil, stamp: FileStamp? = nil) {
            self.path = path
            self.indexPath = indexPath
            self.referenceFasta = referenceFasta
            self.stamp = stamp
        }
    }

    public static let shared = ReaderPool()

    private let lock = NSLock()
    private var idle: [Key: [BamReader]] = [:]
    private var openCount: [Key: Int] = [:]

    /// Readers kept per source. Enough for a few concurrent panels without
    /// holding open handles nobody is using.
    private let perSourceLimit = 3

    private(set) public var hits = 0
    private(set) public var misses = 0

    public init() {}

    /// Borrows a reader, opening one only if none is free.
    public func borrow(_ key: Key, threads: Int32 = 4) throws -> BamReader {
        // Written over or replaced since its source opened it: not read
        // again, through a reader of the old file or one of the new.
        if let stamp = key.stamp, FileStamp.of(path: key.path, indexPath: key.indexPath) != stamp {
            lock.lock()
            idle.removeValue(forKey: key)
            openCount.removeValue(forKey: key)
            lock.unlock()
            throw HtsError.changedOnDisk(key.path)
        }
        lock.lock()
        if var available = idle[key], let reader = available.popLast() {
            idle[key] = available
            hits += 1
            lock.unlock()
            return reader
        }
        misses += 1
        openCount[key, default: 0] += 1
        lock.unlock()

        do {
            return try BamReader(path: key.path, indexPath: key.indexPath,
                                 threads: threads, referenceFasta: key.referenceFasta)
        } catch {
            lock.lock()
            openCount[key, default: 1] -= 1
            lock.unlock()
            throw error
        }
    }

    /// Hands a reader back. Beyond the limit it is simply dropped.
    public func giveBack(_ reader: BamReader, for key: Key) {
        lock.lock()
        defer { lock.unlock() }
        var available = idle[key] ?? []
        guard available.count < perSourceLimit else {
            openCount[key, default: 1] -= 1
            return
        }
        available.append(reader)
        idle[key] = available
    }

    /// Borrows for the duration of a call and always hands back.
    public func withReader<R>(_ key: Key, threads: Int32 = 4,
                              _ body: (BamReader) throws -> R) throws -> R {
        let reader = try borrow(key, threads: threads)
        defer { giveBack(reader, for: key) }
        return try body(reader)
    }

    /// Drops every reader for a source, for when it is closed or its index
    /// changes underneath it.
    public func evict(path: String) {
        lock.lock()
        defer { lock.unlock() }
        for key in idle.keys where key.path == path {
            idle.removeValue(forKey: key)
            openCount.removeValue(forKey: key)
        }
        NativeBam.forget(path: path)
    }

    public func evictAll() {
        lock.lock()
        defer { lock.unlock() }
        idle.removeAll()
        openCount.removeAll()
        NativeBam.forgetAll()
    }

    public var summary: String {
        lock.lock()
        defer { lock.unlock() }
        let waiting = idle.values.reduce(0) { $0 + $1.count }
        return "\(hits) reused, \(misses) opened, \(waiting) idle"
    }
}
