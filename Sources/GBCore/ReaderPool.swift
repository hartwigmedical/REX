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
    /// How many times the readers of a file, and of every file, have been
    /// dropped. One lent out at the time is dropped when it comes back: it
    /// went back in, and was lent again after Reload for all that.
    private var evictions: [String: Int] = [:]
    private var evictionsOfAll = 0
    /// Called with the lock held.
    private func evictions(of path: String) -> Int { evictionsOfAll + evictions[path, default: 0] }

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
        let opened = evictions(of: key.path)
        lock.unlock()

        do {
            let reader = try BamReader(path: key.path, indexPath: key.indexPath,
                                       threads: threads, referenceFasta: key.referenceFasta)
            reader.evictionsWhenOpened = opened
            return reader
        } catch {
            lock.lock()
            openCount[key, default: 1] -= 1
            lock.unlock()
            throw error
        }
    }

    /// Hands a reader back. Beyond the limit, or once its file's readers have
    /// been dropped, it is simply dropped.
    public func giveBack(_ reader: BamReader, for key: Key) {
        lock.lock()
        defer { lock.unlock() }
        var available = idle[key] ?? []
        guard available.count < perSourceLimit, reader.evictionsWhenOpened == evictions(of: key.path) else {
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

    /// Drops every reader for a source, for when it is closed, read afresh or
    /// changes underneath them, and what is kept of its file with them, a
    /// remote one's index and its depths. `keepingFile` keeps that, for a file
    /// that is the same and only needs new readers, as for a new token.
    public func evict(path: String, keepingFile: Bool = false) {
        if !keepingFile { BamReader.letGo(of: path) }
        lock.lock()
        defer { lock.unlock() }
        evictions[path, default: 0] += 1
        for key in idle.keys where key.path == path {
            idle.removeValue(forKey: key)
            openCount.removeValue(forKey: key)
        }
        NativeBam.forget(path: path)
    }

    public func evictAll() {
        lock.lock()
        defer { lock.unlock() }
        evictionsOfAll += 1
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
