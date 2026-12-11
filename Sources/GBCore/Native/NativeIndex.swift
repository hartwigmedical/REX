import Foundation

/// A BAI, loaded as htslib loads one and planned from as htslib plans.
///
/// A region query reads the chunks the plan names, in the plan's order, so
/// the native engine visits exactly the records htslib's iterator visits. The
/// planning follows htslib 1.24's hts_itr_query step for step: the same
/// bins, the same lower bound from the bins and the linear index, the same
/// upper bound, and the same sorting and merging of chunks.
final class NativeIndex: @unchecked Sendable {

    struct Chunk: Equatable, Sendable {
        var u: UInt64
        var v: UInt64
    }

    struct Reference: Sendable {
        /// Bin numbers, ascending, and for each its lower bound and chunks.
        var bins: [UInt32] = []
        var lowerBound: [UInt64] = []
        var chunkStart: [Int] = [0]
        var chunks: [Chunk] = []
        var linear: [UInt64] = []
        /// Unmapped reads placed on this reference, as the pseudo-bin counts
        /// them, or 1 when there is no pseudo-bin, as htslib assumes.
        var unmapped: UInt32 = 1

        func bin(_ number: UInt32) -> Int? {
            var low = 0, high = bins.count
            while low < high {
                let middle = (low + high) / 2
                if bins[middle] < number { low = middle + 1 } else { high = middle }
            }
            return low < bins.count && bins[low] == number ? low : nil
        }

        func chunks(ofBin slot: Int) -> ArraySlice<Chunk> {
            chunks[chunkStart[slot]..<chunkStart[slot + 1]]
        }
    }

    static let minShift = 14
    static let levels = 5
    /// htslib's n_bins, one past the last real bin.
    static let binCount = ((1 << (3 * levels + 3)) - 1) / 7
    static let metaBin = UInt32(binCount + 1)
    static let maximumPosition: Int64 = 1 << (minShift + 3 * levels)

    let references: [Reference]

    init(path: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        references = try data.withUnsafeBytes { raw in
            var reader = LittleEndian(raw)
            guard reader.remaining >= 4, reader.bytes(4) == Array("BAI\u{1}".utf8) else {
                throw HtsError.indexMissing(path)
            }
            let count = try reader.u32()
            guard count <= UInt32(Int32.max) else { throw HtsError.indexMissing(path) }
            var references: [Reference] = []
            references.reserveCapacity(Int(count))
            for _ in 0..<count { references.append(try Self.readReference(&reader, path: path)) }
            return references
        }
    }

    private static func readReference(_ reader: inout LittleEndian, path: String) throws -> Reference {
        var reference = Reference()
        let binTotal = Int32(bitPattern: try reader.u32())
        guard binTotal >= 0 else { throw HtsError.indexMissing(path) }
        var unsorted: [(number: UInt32, chunks: [Chunk])] = []
        unsorted.reserveCapacity(Int(binTotal))
        var seen = Set<UInt32>()
        for _ in 0..<binTotal {
            let number = try reader.u32()
            guard seen.insert(number).inserted else { throw HtsError.indexMissing(path) }
            let chunkTotal = Int32(bitPattern: try reader.u32())
            guard chunkTotal >= 0 else { throw HtsError.indexMissing(path) }
            var chunks: [Chunk] = []
            chunks.reserveCapacity(Int(chunkTotal))
            for _ in 0..<chunkTotal { chunks.append(Chunk(u: try reader.u64(), v: try reader.u64())) }
            if number == metaBin, chunks.count > 1 {
                // htslib keeps the count in 32 bits, so it does too.
                reference.unmapped = UInt32(truncatingIfNeeded: chunks[1].v)
            }
            unsorted.append((number, chunks))
        }

        let intervals = Int32(bitPattern: try reader.u32())
        guard intervals >= 0 else { throw HtsError.indexMissing(path) }
        var linear: [UInt64] = []
        linear.reserveCapacity(Int(intervals))
        for _ in 0..<intervals { linear.append(try reader.u64()) }
        // Missing entries are filled as htslib fills them on loading: leading
        // zeros stay, later ones take the value to their right.
        var first = 0
        while first < linear.count && linear[first] == 0 { first += 1 }
        var j = linear.count - 1
        while j > first {
            if linear[j - 1] == 0 { linear[j - 1] = linear[j] }
            j -= 1
        }
        if linear.count >= 2 {
            for l in stride(from: linear.count - 2, through: 0, by: -1) where linear[l] == UInt64.max {
                linear[l] = linear[l + 1]
            }
        }
        reference.linear = linear

        unsorted.sort { $0.number < $1.number }
        reference.bins.reserveCapacity(unsorted.count)
        reference.lowerBound.reserveCapacity(unsorted.count)
        for (number, chunks) in unsorted {
            reference.bins.append(number)
            var lower: UInt64 = 0
            if Int(number) < binCount {
                let bottom = binBottom(Int(number))
                lower = bottom < linear.count ? linear[bottom] : 0
            }
            reference.lowerBound.append(lower)
            reference.chunks.append(contentsOf: chunks)
            reference.chunkStart.append(reference.chunks.count)
        }
        return reference
    }

    // MARK: - Planning

    static func binFirst(_ level: Int) -> Int { ((1 << (level * 3)) - 1) / 7 }
    static func binParent(_ bin: Int) -> Int { (bin - 1) >> 3 }
    static func binLevel(_ bin: Int) -> Int {
        var level = 0, b = bin
        while b != 0 { level += 1; b = binParent(b) }
        return level
    }
    static func binBottom(_ bin: Int) -> Int {
        let level = binLevel(bin)
        return (bin - binFirst(level)) << ((levels - level) * 3)
    }

    /// What htslib's iterator would read for `beg..<end` on reference `tid`:
    /// nil when it would read nothing at all.
    func plan(tid: Int, beg rawBeg: Int64, end: Int64) throws -> [Chunk]? {
        guard tid >= 0 else { return nil }
        guard tid < references.count else { return nil }
        let reference = references[tid]
        let beg = max(0, rawBeg)
        guard end >= beg else { throw HtsError.badRegion("\(tid):\(rawBeg)-\(end)") }
        guard !reference.bins.isEmpty else { return nil }
        guard beg < Self.maximumPosition else { return nil }

        // The lower bound: the nearest bin at or left of beg at the lowest
        // level, walking left along siblings and up to parents.
        let relative = Int(beg >> Self.minShift)
        var bin = Self.binFirst(Self.levels) + relative
        var found: Int? = nil
        repeat {
            if let slot = reference.bin(UInt32(bin)) { found = slot; break }
            let first = (Self.binParent(bin) << 3) + 1
            if bin > first { bin -= 1 } else { bin = Self.binParent(bin) }
        } while bin != 0
        if bin == 0 { found = reference.bin(0) }
        var minimum: UInt64 = found.map { reference.lowerBound[$0] } ?? 0
        if relative < reference.linear.count {
            if minimum < reference.linear[relative] { minimum = reference.linear[relative] }
            if reference.unmapped != 0 {
                // Unmapped reads are outside the linear index, so look back
                // for a smaller offset, and fall back to the bin's if that
                // went too far.
                var back = relative - 1
                while back >= 0 {
                    if reference.linear[back] < minimum {
                        minimum = reference.linear[back]
                        break
                    }
                    back -= 1
                }
                if let found, minimum < reference.lowerBound[found] || back < 0 {
                    minimum = reference.lowerBound[found]
                }
            }
        } else if reference.unmapped != 0, let found {
            minimum = reference.lowerBound[found]
        }

        // The upper bound: the first chunk of the next bin to the right of end.
        var maximum = UInt64.max
        if end <= Self.maximumPosition {
            var right = Self.binFirst(Self.levels) + Int((end - 1) >> Self.minShift) + 1
            if right >= Self.binCount { right = 0 }
            while true {
                while right % 8 == 1 { right = Self.binParent(right) }
                if right == 0 { maximum = .max; break }
                if let slot = reference.bin(UInt32(right)), reference.chunkStart[slot + 1] > reference.chunkStart[slot] {
                    maximum = reference.chunks[reference.chunkStart[slot]].u
                    break
                }
                right += 1
            }
        }

        // Every chunk of every bin overlapping the region, clipped to the bounds.
        var chunks: [(chunk: Chunk, order: UInt64)] = []
        let clampedEnd = min(end, Self.maximumPosition)
        guard beg < clampedEnd else { return nil }
        let last = clampedEnd - 1
        var shift = Self.minShift + 3 * Self.levels
        var offset = 0
        for level in 0...Self.levels {
            let from = offset + Int(beg >> shift), through = offset + Int(last >> shift)
            if from <= through {
                for number in from...through {
                    guard let slot = reference.bin(UInt32(number)) else { continue }
                    for (j, chunk) in reference.chunks(ofBin: slot).enumerated()
                        where chunk.v > minimum && chunk.u < maximum {
                        chunks.append((Chunk(u: max(minimum, chunk.u), v: min(maximum, chunk.v)),
                                       UInt64(tid) << 32 | UInt64(j)))
                    }
                }
            }
            shift -= 3
            offset += 1 << (level * 3)
        }
        guard !chunks.isEmpty else { return nil }

        chunks.sort { $0.chunk.u != $1.chunk.u ? $0.chunk.u < $1.chunk.u
            : $0.order != $1.order ? $0.order < $1.order : $0.chunk.v < $1.chunk.v }
        var merged = chunks.map(\.chunk)
        // Drop chunks wholly inside the one before.
        var l = 0
        for i in 1..<merged.count where merged[l].v < merged[i].v {
            l += 1
            merged[l] = merged[i]
        }
        merged.removeSubrange((l + 1)...)
        // Trim overlaps between neighbours.
        for i in stride(from: 1, to: merged.count, by: 1) where merged[i - 1].v >= merged[i].u {
            merged[i - 1].v = merged[i].u
        }
        // Join chunks that meet in the same block.
        l = 0
        for i in stride(from: 1, to: merged.count, by: 1) {
            if merged[l].v >> 16 == merged[i].u >> 16 {
                merged[l].v = merged[i].v
            } else {
                l += 1
                merged[l] = merged[i]
            }
        }
        merged.removeSubrange((l + 1)...)
        return merged
    }
}

/// A cursor over little-endian bytes that fails rather than read past the end.
struct LittleEndian {
    private let raw: UnsafeRawBufferPointer
    private(set) var position = 0

    init(_ raw: UnsafeRawBufferPointer) { self.raw = raw }

    var remaining: Int { raw.count - position }

    mutating func bytes(_ count: Int) -> [UInt8] {
        defer { position += count }
        return Array(raw[position..<position + count])
    }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw HtsError.ioFailed("index ends early") }
        defer { position += 4 }
        return UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: position, as: UInt32.self))
    }

    mutating func u64() throws -> UInt64 {
        guard remaining >= 8 else { throw HtsError.ioFailed("index ends early") }
        defer { position += 8 }
        return UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: position, as: UInt64.self))
    }
}
