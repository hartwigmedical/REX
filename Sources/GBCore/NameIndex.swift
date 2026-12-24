import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// One entry of the read-name index: a hashed query name and where it aligned.
///
/// Flags, MAPQ and CIGAR are deliberately absent, they are recovered by
/// re-fetching the record at `(tid, position)` through the BAI, which keeps the
/// sidecar at 16 bytes per alignment.
public struct NameIndexRecord {
    public var hash: UInt64
    public var tid: Int32
    public var position: Int32

    public init(hash: UInt64, tid: Int32, position: Int32) {
        self.hash = hash
        self.tid = tid
        self.position = position
    }
}

public enum NameHash {
    /// FNV-1a over the raw query-name bytes.
    public static func of(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    public static func of(_ name: String) -> UInt64 {
        var name = name
        return name.withUTF8 { buffer in of(UnsafeRawBufferPointer(buffer)) }
    }
}

public struct NameIndexHeader {
    public static let magic: [UInt8] = Array("GBRNI\0\0\0".utf8)
    public static let version: UInt32 = 1
    public static let byteCount = 64

    public var bamSize: UInt64
    public var bamModified: UInt64
    public var recordCount: UInt64
}

public struct NameIndexBuildStats {
    public var recordCount: Int
    public var elapsedSeconds: Double
    public var peakResidentBytes: Int
    public var outputBytes: Int

    /// Payload cost per alignment, excluding the fixed header.
    public var bytesPerRecord: Double {
        recordCount == 0 ? 0 : Double(outputBytes - NameIndexHeader.byteCount) / Double(recordCount)
    }
    public var recordsPerSecond: Double {
        elapsedSeconds == 0 ? 0 : Double(recordCount) / elapsedSeconds
    }
}

/// Where REX keeps the read-name indexes it builds: a folder of its own, so
/// nothing is ever written beside a BAM, nobody needs to be able to write
/// where their BAMs are, and the whole lot can be seen and deleted in one
/// place. Each is named by a hash of its BAM's path, so no file name carries
/// a sample's name, and holds the BAM's size and modification time, so one
/// that no longer matches is built again.
public enum NameIndexStore {
    /// A folder of a test's own in place of the person's.
    nonisolated(unsafe) public static var override: URL?

    /// `~/Library/Application Support/REX/Name Indexes`, or what
    /// REX_NAME_INDEX_DIR names.
    public static var directory: URL {
        if let override { return override }
        if let named = ProcessInfo.processInfo.environment["REX_NAME_INDEX_DIR"], !named.isEmpty {
            return URL(fileURLWithPath: named, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("REX", isDirectory: true)
            .appendingPathComponent("Name Indexes", isDirectory: true)
    }

    /// Where the index of the BAM at `bamPath` is built.
    public static func path(forBam bamPath: String) -> String {
        let resolved = URL(fileURLWithPath: bamPath).resolvingSymlinksInPath().standardizedFileURL.path
        let digest = SHA256.hash(data: Data(resolved.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".rni").path
    }

    /// An index of the BAM to read: REX's own, else one an earlier REX left
    /// beside the BAM, which is read but never written again.
    public static func existing(forBam bamPath: String) -> String? {
        let own = path(forBam: bamPath)
        if FileManager.default.fileExists(atPath: own) { return own }
        let beside = bamPath + ".rni"
        return FileManager.default.fileExists(atPath: beside) ? beside : nil
    }

    /// The indexes in the folder, and the bytes they take.
    public static func contents() -> (count: Int, bytes: Int64) {
        let files = indexes()
        let bytes = files.reduce(Int64(0)) { total, file in
            total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return (files.count, bytes)
    }

    /// Deletes every index in the folder, and nothing else: no other file in
    /// it, and nothing beside any BAM.
    public static func removeAll() throws {
        for file in indexes() { try FileManager.default.removeItem(at: file) }
    }

    private static func indexes() -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        return found.filter { $0.pathExtension == "rni" }
    }
}

/// Builds the `.rni` sidecar: one pass over the BAM, hashing query names into
/// 256 spill buckets, then an in-RAM sort of each bucket. Peak memory is bounded
/// by the largest bucket rather than by the read count.
public final class NameIndexBuilder {

    public static let bucketCount = 256
    public static let recordSize = 16

    private let bamPath: String
    private let outputPath: String
    private let threads: Int32
    /// How many alignments apart progress is reported.
    private let progressStep: Int

    public init(bamPath: String, outputPath: String, threads: Int32 = 4, progressStep: Int = 1_000_000) {
        self.bamPath = bamPath
        self.outputPath = outputPath
        self.threads = threads
        self.progressStep = progressStep
    }

    /// What the index will take once built: its header and 16 bytes for each
    /// placed alignment, counted from the BAI without reading a record. Nil
    /// when the BAM has no index to count from.
    public static func indexBytes(forBam path: String) -> Int64? {
        guard let reader = try? BamReader(path: path),
              let contigs = try? CoverageSurvey.perContig(reader: reader) else { return nil }
        let alignments = contigs.reduce(Int64(0)) { $0 + $1.mapped }
        return Int64(NameIndexHeader.byteCount) + Int64(recordSize) * alignments
    }

    /// Space the sidecar and its spill files will need, so a build that cannot
    /// finish is refused before it writes gigabytes.
    public static func estimatedBytes(forBam path: String) -> Int64 {
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size]
            as? NSNumber)?.int64Value ?? 0
        // Roughly a quarter of the BAM, counting the spill pass and the result.
        return size / 4
    }

    private static func freeBytes(at path: String) -> Int64 {
        #if os(Linux)
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init) ?? .max
        #else
        let values = try? URL(fileURLWithPath: path).resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? .max
        #endif
    }

    public func build(progress: ((Int) -> Void)? = nil) throws -> NameIndexBuildStats {
        try ReadOnly.check(outputPath, against: [bamPath])
        let started = Date()

        // Checked up front, because running out halfway leaves a partial file
        // and an error that does not say why.
        let needed = Self.estimatedBytes(forBam: bamPath)
        let outputDirectory = (outputPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
        for (place, label) in [(outputDirectory, "where the index goes"),
                               (NSTemporaryDirectory(), "in the temporary folder")] {
            let free = Self.freeBytes(at: place)
            if free < needed {
                let want = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
                let have = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
                throw HtsError.ioFailed(
                    "needs about \(want) \(label) but only \(have) is free")
            }
        }
        guard FileManager.default.isWritableFile(atPath: outputDirectory) else {
            throw HtsError.ioFailed("\(outputDirectory) is not writable")
        }
        let spillDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("gb-rni-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: spillDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: spillDirectory) }

        // As the BAM is before it is read. Stamped after, an index of a BAM
        // written over meanwhile was taken for one of the new file.
        let stamp = FileStamp.of(path: bamPath, indexPath: nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: bamPath)
        let recordCount = try spill(into: spillDirectory, progress: progress)
        guard FileStamp.of(path: bamPath, indexPath: nil) == stamp else { throw HtsError.changedOnDisk(bamPath) }
        let outputBytes = try mergeSorted(from: spillDirectory, header: headerBytes(attributes, recordCount: recordCount),
                                          recordCount: recordCount)

        return NameIndexBuildStats(
            recordCount: recordCount,
            elapsedSeconds: Date().timeIntervalSince(started),
            peakResidentBytes: GBCore.peakResidentBytes(),
            outputBytes: outputBytes
        )
    }

    // MARK: - Pass 1: hash and spill

    private func spill(into directory: URL, progress: ((Int) -> Void)?) throws -> Int {
        let reader = try BamReader(path: bamPath, threads: threads)

        var writers: [BufferedWriter] = []
        writers.reserveCapacity(Self.bucketCount)
        for bucket in 0..<Self.bucketCount {
            let url = directory.appendingPathComponent(String(format: "%03d.bin", bucket))
            writers.append(try BufferedWriter(url: url))
        }
        defer { for writer in writers { try? writer.close() } }

        var written = 0
        var scratch = [UInt8](repeating: 0, count: Self.recordSize)

        try reader.forEachRecord { record in
            if record.isUnmapped { return true }

            let hash = record.withQueryNameBytes { NameHash.of($0) }
            let bucket = Int(hash >> 56)

            scratch.withUnsafeMutableBytes { raw in
                raw.storeBytes(of: hash.littleEndian, toByteOffset: 0, as: UInt64.self)
                raw.storeBytes(of: record.tid.littleEndian, toByteOffset: 8, as: Int32.self)
                raw.storeBytes(of: Int32(truncatingIfNeeded: record.position).littleEndian,
                               toByteOffset: 12, as: Int32.self)
            }
            writers[bucket].append(scratch)

            written += 1
            if written % progressStep == 0 { progress?(written) }
            return true
        }

        for writer in writers { try writer.close() }
        return written
    }

    // MARK: - Pass 2: sort each bucket, concatenate

    private func mergeSorted(from directory: URL, header: [UInt8], recordCount: Int) throws -> Int {
        // Written beside the target then renamed into place. Replacing a file
        // that another process has memory mapped would pull the pages out from
        // under it, which crashes rather than failing.
        let temporaryPath = outputPath + ".building"
        FileManager.default.createFile(atPath: temporaryPath, contents: nil)
        guard let output = FileHandle(forWritingAtPath: temporaryPath) else {
            throw HtsError.ioFailed("could not open \(temporaryPath) for writing")
        }
        defer {
            try? output.close()
            // Left only when it could not be finished.
            try? FileManager.default.removeItem(atPath: temporaryPath)
        }

        try output.write(contentsOf: header)
        var totalBytes = NameIndexHeader.byteCount

        for bucket in 0..<Self.bucketCount {
            let url = directory.appendingPathComponent(String(format: "%03d.bin", bucket))
            guard let data = try? Data(contentsOf: url), !data.isEmpty,
                  data.count % Self.recordSize == 0 else {
                continue
            }

            var records = [NameIndexRecord]()
            records.reserveCapacity(data.count / Self.recordSize)
            data.withUnsafeBytes { raw in
                for offset in stride(from: 0, to: data.count, by: Self.recordSize) {
                    records.append(NameIndexRecord(
                        hash: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)),
                        tid: Int32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 8, as: Int32.self)),
                        position: Int32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 12, as: Int32.self))
                    ))
                }
            }
            records.sort { $0.hash == $1.hash ? ($0.tid, $0.position) < ($1.tid, $1.position) : $0.hash < $1.hash }

            var blob = [UInt8](repeating: 0, count: records.count * Self.recordSize)
            blob.withUnsafeMutableBytes { raw in
                for (i, record) in records.enumerated() {
                    raw.storeBytes(of: record.hash.littleEndian, toByteOffset: i * 16, as: UInt64.self)
                    raw.storeBytes(of: record.tid.littleEndian, toByteOffset: i * 16 + 8, as: Int32.self)
                    raw.storeBytes(of: record.position.littleEndian, toByteOffset: i * 16 + 12, as: Int32.self)
                }
            }
            try output.write(contentsOf: blob)
            totalBytes += blob.count
        }

        try output.close()
        // A disk that fills while the records are set aside loses some without
        // a word, and their reads were then said not to be in the BAM.
        guard totalBytes == NameIndexHeader.byteCount + recordCount * Self.recordSize else {
            throw HtsError.ioFailed("could not write the whole index: is the disk full?")
        }
        // Rename is atomic within a filesystem, so a reader sees either the old
        // sidecar or the new one, never a half written file.
        _ = try? FileManager.default.replaceItemAt(URL(fileURLWithPath: outputPath),
                                                   withItemAt: URL(fileURLWithPath: temporaryPath))
        if FileManager.default.fileExists(atPath: temporaryPath) {
            try? FileManager.default.removeItem(atPath: outputPath)
            try? FileManager.default.moveItem(atPath: temporaryPath, toPath: outputPath)
        }

        return totalBytes
    }

    private func headerBytes(_ attributes: [FileAttributeKey: Any], recordCount: Int) -> [UInt8] {
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = UInt64((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)

        var bytes = [UInt8](repeating: 0, count: NameIndexHeader.byteCount)
        bytes.replaceSubrange(0..<8, with: NameIndexHeader.magic)
        bytes.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: NameIndexHeader.version.littleEndian, toByteOffset: 8, as: UInt32.self)
            raw.storeBytes(of: size.littleEndian, toByteOffset: 16, as: UInt64.self)
            raw.storeBytes(of: modified.littleEndian, toByteOffset: 24, as: UInt64.self)
            raw.storeBytes(of: UInt64(recordCount).littleEndian, toByteOffset: 32, as: UInt64.self)
        }
        return bytes
    }
}

/// Small append-only writer. 256 of these are live during the spill pass, so the
/// buffer is kept modest on purpose.
private final class BufferedWriter {
    private static let capacity = 64 * 1024

    private let handle: FileHandle
    private var buffer: [UInt8] = []

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: url.path) else {
            throw HtsError.ioFailed("could not open spill file \(url.path)")
        }
        self.handle = handle
        buffer.reserveCapacity(Self.capacity)
    }

    func append(_ bytes: [UInt8]) {
        buffer.append(contentsOf: bytes)
        if buffer.count >= Self.capacity { flush() }
    }

    private func flush() {
        guard !buffer.isEmpty else { return }
        try? handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    func close() throws {
        flush()
        try? handle.close()
    }
}
