import Foundation
#if canImport(os)
import os
#endif
import CDeflate

/// A file read with pread, which any number of threads can share. Opened read
/// only, like every source REX reads.
final class NativeFile: @unchecked Sendable {

    /// What makes two opens the same file, and tells a file changed since.
    struct Identity: Hashable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let modified: Int64

        init(_ status: stat) {
            device = UInt64(status.st_dev)
            inode = UInt64(status.st_ino)
            size = Int64(status.st_size)
            #if os(Linux)
            modified = Int64(status.st_mtim.tv_sec) * 1_000_000_000 + Int64(status.st_mtim.tv_nsec)
            #else
            modified = Int64(status.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(status.st_mtimespec.tv_nsec)
            #endif
        }
    }

    let path: String
    let identity: Identity
    var size: Int64 { identity.size }
    private let descriptor: Int32

    init(path: String) throws {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw HtsError.openFailed(path) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            close(descriptor)
            throw HtsError.openFailed(path)
        }
        self.path = path
        self.descriptor = descriptor
        identity = Identity(status)
    }

    /// The identity of whatever is at `path` now, without opening it.
    static func identity(of path: String) -> Identity? {
        var status = stat()
        guard stat(path, &status) == 0 else { return nil }
        return Identity(status)
    }

    deinit { close(descriptor) }

    /// Reads up to `count` bytes at `offset`, fewer only where the file ends.
    func read(at offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws -> Int {
        var done = 0
        while done < count {
            let got = pread(descriptor, buffer + done, count - done, off_t(offset) + off_t(done))
            if got < 0 {
                if errno == EINTR { continue }
                throw HtsError.ioFailed("could not read \(path)")
            }
            if got == 0 { break }
            done += got
        }
        return done
    }
}

/// One BGZF block, decompressed. Never changed once made, so every reader of
/// the file can share it.
final class NativeBlock: @unchecked Sendable {
    /// Where the block starts in the file, and where the one after it does.
    let address: Int64
    let next: Int64
    let count: Int
    let bytes: UnsafeMutableRawPointer

    init(address: Int64, length: Int, count: Int, bytes: UnsafeMutableRawPointer) {
        self.address = address
        self.next = address + Int64(length)
        self.count = count
        self.bytes = bytes
    }

    deinit { bytes.deallocate() }
}

/// BGZF as htslib reads it: which headers it accepts, and how a block inflates.
enum NativeBGZF {
    static let headerLength = 18
    static let maximumBlock = 65_536

    /// How a block failed, in the terms htslib's own errors take.
    enum Failure: Error {
        /// Not a gzip header at all, or a BGZF length too short to be one.
        case header
        /// Gzip, but not blocked: htslib reads those as a stream, never by index.
        case notBlocked
        /// The file ends partway through a block.
        case truncated
        case inflate
        case checksum
    }

    /// The whole length of the block whose header starts at `header`, as
    /// htslib's check_header and bgzf_read_block judge it.
    static func blockLength(_ header: UnsafeRawPointer) throws -> Int {
        let byte = header.assumingMemoryBound(to: UInt8.self)
        guard byte[0] == 31, byte[1] == 139, byte[2] == 8 else { throw Failure.header }
        guard byte[3] & 4 != 0, UInt16(byte[10]) | UInt16(byte[11]) << 8 == 6,
              byte[12] == UInt8(ascii: "B"), byte[13] == UInt8(ascii: "C"),
              UInt16(byte[14]) | UInt16(byte[15]) << 8 == 2 else { throw Failure.notBlocked }
        let length = Int(UInt16(byte[16]) | UInt16(byte[17]) << 8) + 1
        guard length >= headerLength else { throw Failure.header }
        return length
    }

    /// Inflates one whole block, `length` bytes from `start`. The deflate data
    /// is handed over with its trailer, as htslib hands it, and the checksum
    /// is checked over what came out.
    static func inflate(_ start: UnsafeRawPointer, length: Int, address: Int64,
                        with decompressor: OpaquePointer) throws -> NativeBlock {
        let output = UnsafeMutableRawPointer.allocate(byteCount: maximumBlock, alignment: 16)
        var produced = 0
        let result = libdeflate_deflate_decompress(decompressor, start + headerLength, length - headerLength,
                                                   output, maximumBlock, &produced)
        guard result == LIBDEFLATE_SUCCESS else {
            output.deallocate()
            throw Failure.inflate
        }
        let trailer = (start + length - 8).assumingMemoryBound(to: UInt8.self)
        let expected = UInt32(trailer[0]) | UInt32(trailer[1]) << 8 | UInt32(trailer[2]) << 16 | UInt32(trailer[3]) << 24
        guard libdeflate_crc32(0, output, produced) == expected else {
            output.deallocate()
            throw Failure.checksum
        }
        return NativeBlock(address: address, length: length, count: produced, bytes: output)
    }
}

/// How many threads the native engine takes for one piece of work. REX
/// shares the Mac, so a fetch someone is waiting on gets 12 threads, never
/// more than the cores less two, and work nobody is waiting on gets half that
/// at a lower priority. Maximum performance gives both every core.
/// REX_NATIVE_THREADS sets the count outright, or "all" for every core.
public enum NativeThreads {
    /// Every core for REX, for a Mac doing nothing else.
    nonisolated(unsafe) public static var maximumPerformance: Bool = {
        if ProcessInfo.processInfo.environment["REX_NATIVE_THREADS"] == "all" { return true }
        return UserDefaults.standard.bool(forKey: "NativeMaximumPerformance")
    }()

    private static let cores = ProcessInfo.processInfo.activeProcessorCount
    private static let shared: Int = {
        if let count = ProcessInfo.processInfo.environment["REX_NATIVE_THREADS"].flatMap(Int.init) {
            return max(1, min(cores, count))
        }
        return min(12, max(1, cores - 2))
    }()

    /// Set only by the truth set, to hold one build to another at any count.
    nonisolated(unsafe) static var forced: Int?

    /// For what is on screen, or about to be.
    public static var interactive: Int { forced ?? (maximumPerformance ? cores : shared) }

    /// For whole-file reads and prefetching, which run behind everything else.
    public static var background: Int { maximumPerformance ? interactive : max(1, interactive / 2) }
}

/// libdeflate decompressors, kept rather than made per block as htslib does.
final class NativeInflaters: @unchecked Sendable {
    static let shared = NativeInflaters()

    private let idle = OSAllocatedUnfairLock(uncheckedState: [OpaquePointer]())

    func with<R>(_ body: (OpaquePointer) throws -> R) throws -> R {
        let taken = idle.withLockUnchecked { $0.popLast() }
        guard let decompressor = taken ?? libdeflate_alloc_decompressor() else {
            throw HtsError.ioFailed("could not make a decompressor")
        }
        defer { idle.withLockUnchecked { $0.append(decompressor) } }
        return try body(decompressor)
    }
}

/// Decompressed blocks shared by every native reader, held to a byte budget
/// and dropped least recently used first. A pan or a zoom back over reads just
/// seen finds its blocks here rather than inflating them again.
final class NativeBlockCache: @unchecked Sendable {

    struct Key: Hashable {
        let file: NativeFile.Identity
        let address: Int64
    }

    static let shared = NativeBlockCache(budget: defaultBudget)

    /// A twenty-fourth of the Mac's memory, between 256 MB and 2 GB, unless
    /// REX_NATIVE_CACHE_MB says otherwise.
    static var defaultBudget: Int {
        if let megabytes = ProcessInfo.processInfo.environment["REX_NATIVE_CACHE_MB"].flatMap(Int.init) {
            return max(0, megabytes) << 20
        }
        let share = Int(ProcessInfo.processInfo.physicalMemory / 24)
        return min(2 << 30, max(256 << 20, share))
    }

    private struct Entries {
        var slot: [Key: Int] = [:]
        var keys: [Key?] = []
        var blocks: [NativeBlock?] = []
        var older: [Int] = []
        var newer: [Int] = []
        var free: [Int] = []
        var newest = -1
        var oldest = -1
        var bytes = 0
    }

    let budget: Int
    private let state = OSAllocatedUnfairLock(uncheckedState: Entries())

    init(budget: Int) { self.budget = budget }

    func block(_ key: Key) -> NativeBlock? {
        state.withLockUnchecked { entries in
            guard let index = entries.slot[key] else { return nil }
            Self.unlink(index, &entries)
            Self.pushNewest(index, &entries)
            return entries.blocks[index]
        }
    }

    func insert(_ block: NativeBlock, for key: Key) {
        guard budget > 0 else { return }
        state.withLockUnchecked { entries in
            if let index = entries.slot[key] {
                Self.unlink(index, &entries)
                Self.pushNewest(index, &entries)
                return
            }
            let index: Int
            if let reused = entries.free.popLast() {
                index = reused
                entries.keys[index] = key
                entries.blocks[index] = block
            } else {
                index = entries.keys.count
                entries.keys.append(key)
                entries.blocks.append(block)
                entries.older.append(-1)
                entries.newer.append(-1)
            }
            entries.slot[key] = index
            Self.pushNewest(index, &entries)
            entries.bytes += NativeBGZF.maximumBlock
            while entries.bytes > budget, entries.oldest >= 0, entries.oldest != index {
                let evicted = entries.oldest
                Self.unlink(evicted, &entries)
                if let evictedKey = entries.keys[evicted] { entries.slot.removeValue(forKey: evictedKey) }
                entries.keys[evicted] = nil
                entries.blocks[evicted] = nil
                entries.free.append(evicted)
                entries.bytes -= NativeBGZF.maximumBlock
            }
        }
    }

    func removeAll() {
        state.withLockUnchecked { $0 = Entries() }
    }

    var summary: (blocks: Int, bytes: Int) {
        state.withLockUnchecked { ($0.slot.count, $0.bytes) }
    }

    private static func unlink(_ index: Int, _ entries: inout Entries) {
        let older = entries.older[index], newer = entries.newer[index]
        if older >= 0 { entries.newer[older] = newer } else if entries.oldest == index { entries.oldest = newer }
        if newer >= 0 { entries.older[newer] = older } else if entries.newest == index { entries.newest = older }
        entries.older[index] = -1
        entries.newer[index] = -1
    }

    private static func pushNewest(_ index: Int, _ entries: inout Entries) {
        entries.older[index] = entries.newest
        entries.newer[index] = -1
        if entries.newest >= 0 { entries.newer[entries.newest] = index }
        entries.newest = index
        if entries.oldest < 0 { entries.oldest = index }
    }
}

/// A fetch's time, stage by stage, written to the standard error when
/// REX_NATIVE_TRACE is set: sizes and times only, never where or what.
final class NativeTrace: @unchecked Sendable {
    static let on = ProcessInfo.processInfo.environment["REX_NATIVE_TRACE"] != nil

    private let started = DispatchTime.now().uptimeNanoseconds
    private var last = DispatchTime.now().uptimeNanoseconds
    private var stages: [(String, UInt64)] = []
    var notes: [String] = []

    /// Marks the end of a stage.
    func mark(_ stage: String) {
        let now = DispatchTime.now().uptimeNanoseconds
        stages.append((stage, now - last))
        last = now
    }

    func write() {
        let total = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        let times = stages.map { String(format: "%@ %.2f", $0.0, Double($0.1) / 1e6) }.joined(separator: "  ")
        let line = "native fetch: \(notes.joined(separator: ", ")) | \(times)  total \(String(format: "%.2f", total)) ms\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
