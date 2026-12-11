import Foundation

/// Read side of the `.rni` sidecar: memory-mapped, binary searched by name hash.
///
/// A hit gives candidate `(tid, position)` pairs only. Callers re-fetch those
/// positions through the BAI and compare the actual query name, which is what
/// makes hash collisions harmless and keeps the sidecar at 16 bytes per record.
public final class NameIndexReader: @unchecked Sendable {

    private let data: Data
    private let recordCount: Int
    public let bamSize: UInt64
    public let bamModified: UInt64

    public init(path: String) throws {
        data = try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)
        guard data.count >= NameIndexHeader.byteCount else {
            throw HtsError.ioFailed("\(path) is too short to be a name index")
        }
        guard Array(data.prefix(8)) == NameIndexHeader.magic else {
            throw HtsError.ioFailed("\(path) is not a REX name index")
        }

        let header = data.withUnsafeBytes { raw -> (UInt32, UInt64, UInt64, UInt64) in
            (UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self)),
             UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self)),
             UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 24, as: UInt64.self)),
             UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 32, as: UInt64.self)))
        }
        guard header.0 == NameIndexHeader.version else {
            throw HtsError.ioFailed("\(path) has index version \(header.0), expected \(NameIndexHeader.version)")
        }
        bamSize = header.1
        bamModified = header.2

        // The header count is never trusted on its own. A sidecar that was
        // truncated, or replaced while this one was mapped, would otherwise
        // send the binary search off the end of the mapping.
        let storable = max(0, (data.count - NameIndexHeader.byteCount) / NameIndexBuilder.recordSize)
        declaredCount = Int(header.3)
        recordCount = min(declaredCount, storable)
    }

    /// What the header claims, against what the file can actually hold.
    private let declaredCount: Int

    /// True when the file is shorter than its own header says.
    ///
    /// An interrupted build leaves exactly this, and it is dangerous precisely
    /// because everything else about it looks right: the magic, the version and
    /// the BAM it was built from all still match.
    public var isTruncated: Bool { recordCount < declaredCount }

    public var truncationDetail: String {
        guard isTruncated else { return "" }
        let missing = declaredCount - recordCount
        return "holds \(recordCount) of \(declaredCount) records, \(missing) missing"
    }

    public var count: Int { recordCount }

    /// True when the sidecar still matches the BAM it was built from, and is
    /// complete. A partial index is treated as absent rather than trusted.
    public func isCurrent(forBam bamPath: String) -> Bool {
        guard !isTruncated else { return false }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: bamPath) else {
            return false
        }
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = UInt64((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        return size == bamSize && modified == bamModified
    }

    /// Record at a slot, in stored (hash-sorted) order.
    ///
    /// Out of range slots return an empty record rather than reading past the
    /// mapping, which is a segmentation fault rather than an exception.
    public func record(at slot: Int) -> NameIndexRecord {
        guard slot >= 0, slot < recordCount else {
            return NameIndexRecord(hash: 0, tid: -1, position: -1)
        }
        let offset = NameIndexHeader.byteCount + slot * NameIndexBuilder.recordSize
        guard offset + NameIndexBuilder.recordSize <= data.count else {
            return NameIndexRecord(hash: 0, tid: -1, position: -1)
        }
        return data.withUnsafeBytes { raw in
            NameIndexRecord(
                hash: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)),
                tid: Int32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 8, as: Int32.self)),
                position: Int32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 12, as: Int32.self)))
        }
    }

    /// Candidate alignment positions for a query name. May include collisions.
    public func candidates(for name: String) -> [NameIndexRecord] {
        candidates(for: NameHash.of(name))
    }

    public func candidates(for wanted: UInt64) -> [NameIndexRecord] {

        var low = 0
        var high = recordCount
        while low < high {
            let mid = (low + high) / 2
            if record(at: mid).hash < wanted { low = mid + 1 } else { high = mid }
        }

        var hits: [NameIndexRecord] = []
        var slot = low
        while slot >= 0 && slot < recordCount {
            let candidate = record(at: slot)
            if candidate.hash != wanted { break }
            if candidate.tid >= 0 { hits.append(candidate) }
            slot += 1
        }
        return hits
    }
}
