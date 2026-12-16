import Foundation
import CHTSlib

/// What the index alone can say about coverage, and what it cannot.
///
/// A BAI or CSI already holds a mapped and unmapped count per reference, so a
/// whole-genome read tally costs nothing: no record is decoded and no data
/// block is read. Depth has to be inferred from those counts, which makes it
/// an estimate rather than a measurement, and the estimate is stated as such.
///
/// Per-gene depth is a different thing. The finest BAI bin is 16 kb, coarser
/// than most genes, so an exact answer means decoding the records over the
/// gene. That is quick for one gene and slow for twenty thousand.
public enum CoverageSurvey {

    public struct ContigCoverage: Sendable, Identifiable {
        public let name: String
        public let length: Int
        public let mapped: Int64
        public let unmapped: Int64

        public var id: String { name }

        /// Mean depth implied by the read count, given a read length.
        ///
        /// Assumes every read is that long and that coverage is even, so it is
        /// right for comparing contigs against each other and wrong for any
        /// particular base.
        public func estimatedDepth(readLength: Int) -> Double {
            length > 0 ? Double(mapped) * Double(readLength) / Double(length) : 0
        }
    }

    /// One bar of the chromosome chart: a chromosome, every other contig on
    /// the reference together, or the reads that did not align.
    public struct ChromosomeBar: Sendable, Identifiable, Equatable {
        public enum Kind: Sendable { case chromosome, other, unmapped }
        public let name: String
        public let kind: Kind
        public let reads: Int64
        /// The bases the reads sit on: the chromosome, or all the other contigs.
        public let length: Int
        /// How many contigs the bar adds up.
        public let contigs: Int
        public var id: String { name }
    }

    /// The main chromosomes in karyotype order, 1 to 22, X, Y and M, then
    /// every other contig (alts, decoys, unplaced scaffolds, HLA) as one Other,
    /// then the unmapped reads, placed beside a mate or not placed at all.
    public static func chromosomeBars(_ contigs: [ContigCoverage], unplaced: Int64) -> [ChromosomeBar] {
        let ranked = contigs.compactMap { contig in karyotypeRank(contig.name).map { ($0, contig) } }
        var bars = ranked.sorted { $0.0 < $1.0 }.map { _, contig in
            ChromosomeBar(name: contig.name, kind: .chromosome, reads: contig.mapped,
                          length: contig.length, contigs: 1)
        }
        let other = contigs.filter { karyotypeRank($0.name) == nil }
        if !other.isEmpty {
            bars.append(ChromosomeBar(name: "Other", kind: .other,
                                      reads: other.reduce(0) { $0 + $1.mapped },
                                      length: other.reduce(0) { $0 + $1.length },
                                      contigs: other.count))
        }
        bars.append(ChromosomeBar(name: "Unmapped", kind: .unmapped,
                                  reads: contigs.reduce(unplaced) { $0 + $1.unmapped },
                                  length: 0, contigs: 0))
        return bars
    }

    /// Where a main chromosome sits in the karyotype, with or without chr, or
    /// nil for any other contig.
    static func karyotypeRank(_ name: String) -> Int? {
        let bare = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        if let number = Int(bare), (1...22).contains(number) { return number }
        switch bare {
        case "X": return 23
        case "Y": return 24
        case "M", "MT": return 25
        default: return nil
        }
    }

    /// Reads the per-reference counters out of the index.
    ///
    /// Contigs with no mapped reads are dropped: a V38 header carries hundreds
    /// of decoys and unplaced scaffolds, and listing every empty one buries
    /// the chromosomes.
    public static func perContig(reader: BamReader) throws -> [ContigCoverage] {
        let index = try reader.loadIndex()
        var result: [ContigCoverage] = []
        for tid in 0..<Int32(reader.referenceCount) {
            var mapped: UInt64 = 0
            var unmapped: UInt64 = 0
            guard hts_idx_get_stat(index, tid, &mapped, &unmapped) == 0 else { continue }
            guard mapped > 0, let name = reader.referenceName(tid) else { continue }
            result.append(ContigCoverage(name: name,
                                         length: reader.referenceLength(tid),
                                         mapped: Int64(mapped),
                                         unmapped: Int64(unmapped)))
        }
        return result
    }

    /// Reads with no place on any reference. Held once for the whole file.
    public static func unplaced(reader: BamReader) throws -> Int64 {
        Int64(hts_idx_get_n_no_coor(try reader.loadIndex()))
    }

    /// The median mapped read length, for turning counts into a depth.
    ///
    /// Sampled rather than counted: a few hundred records settle it, and the
    /// alternative is reading the file to learn something the first page
    /// already says.
    public static func sampleReadLength(reader: BamReader, contig: String,
                                        limit: Int = 400) -> Int {
        var lengths: [Int] = []
        lengths.reserveCapacity(limit)
        let length = reader.referenceLength(reader.referenceId(contig) ?? 0)
        let window = max(1, min(length, 2_000_000))
        _ = try? reader.forEachRecord(region: "\(contig):1-\(window)") { record in
            let observed = Int(gb_l_qseq(record))
            if observed > 0 { lengths.append(observed) }
            return lengths.count < limit
        }
        guard !lengths.isEmpty else { return 0 }
        lengths.sort()
        return lengths[lengths.count / 2]
    }

    /// Where the first mapped read actually sits.
    ///
    /// Opening at the start of the first contig lands in telomeric N, which
    /// has no reads, so a freshly opened BAM looked empty. The index already
    /// knows which references carry reads, so the right contig costs nothing
    /// and only the first record has to be read.
    public static func firstRead(reader: BamReader) -> (contig: String, position: Int)? {
        guard let index = try? reader.loadIndex() else { return nil }
        for tid in 0..<Int32(reader.referenceCount) {
            var mapped: UInt64 = 0
            var unmapped: UInt64 = 0
            guard hts_idx_get_stat(index, tid, &mapped, &unmapped) == 0, mapped > 0,
                  let name = reader.referenceName(tid) else { continue }
            var position: Int?
            _ = try? reader.forEachRecord(region: name) { record in
                position = Int(record.pointee.core.pos)
                return false
            }
            if let position { return (name, position) }
        }
        return nil
    }

    /// Depth over a stretch of bases, from a count for each.
    public struct Depth: Sendable, Equatable {
        public let bases: Int
        public let mean: Double
        public let median: Int
        /// For each depth asked about, the share of bases at it or more.
        public let atLeast: [Int: Double]
    }

    /// Use a cumulative histogram for ordinary depths. If a few bases
    /// are very deep, sort the observed counts to bound memory by view size.
    public static func depth(of counts: ArraySlice<Int32>, thresholds: [Int] = [1, 10, 20, 30]) -> Depth? {
        guard !counts.isEmpty else { return nil }
        var total = 0, deepest = 0
        for count in counts {
            total += Int(count)
            deepest = max(deepest, Int(count))
        }
        let middle = (counts.count - 1) / 2
        let median: Int
        var atLeast: [Int: Double] = [:]
        if deepest > max(256, counts.count * 16) {
            let sorted = counts.sorted()
            median = max(0, Int(sorted[middle]))
            for threshold in thresholds {
                var low = 0, high = sorted.count
                if threshold > 0 {
                    while low < high {
                        let mid = (low + high) / 2
                        if sorted[mid] < threshold { low = mid + 1 } else { high = mid }
                    }
                }
                atLeast[threshold] = Double(sorted.count - low) / Double(sorted.count)
            }
        } else {
            var cumulative = [Int](repeating: 0, count: deepest + 1)
            for count in counts { cumulative[max(0, Int(count))] += 1 }
            var seen = 0
            for i in cumulative.indices {
                seen += cumulative[i]
                cumulative[i] = seen
            }
            median = cumulative.firstIndex { $0 > middle } ?? 0
            for threshold in thresholds {
                let below = threshold <= 0 ? 0 : cumulative[min(threshold - 1, deepest)]
                atLeast[threshold] = Double(counts.count - below) / Double(counts.count)
            }
        }
        return Depth(bases: counts.count, mean: Double(total) / Double(counts.count), median: median, atLeast: atLeast)
    }

    public struct IntervalCoverage: Sendable {
        public let contig: String
        public let start: Int
        public let end: Int
        public let meanDepth: Double
        public let coveredFraction: Double
        /// The share of bases at the depth asked for or more, 0 when none was.
        public var fractionAtLeast: Double = 0
        public let readCount: Int
    }

    /// Exact mean depth over an interval, by decoding the records there.
    ///
    /// Depth is accumulated with a difference array rather than per base per
    /// read, so the cost follows the read count and not the product of reads
    /// and read length. Given a `filter`, the reads are those the views show
    /// by it, and `threshold`, the share of bases at that depth or more.
    public static func interval(reader: BamReader, contig: String, start: Int, end: Int,
                                filter: ReadRules.Filter? = nil, atLeast threshold: Int = 0) throws -> IntervalCoverage {
        let span = max(1, end - start)
        var delta = [Int32](repeating: 0, count: span + 1)
        var reads = 0

        // Matches what samtools depth counts: unmapped, secondary, QC failed
        // and duplicate records are left out, supplementary ones are not.
        let excluded: UInt16 = 0x4 | 0x100 | 0x200 | 0x400
        let checks = filter.flatMap { RecordChecks($0, contig: contig, header: reader.expressionHeader) }

        _ = try reader.forEachRecord(region: "\(contig):\(start + 1)-\(end)") { record in
            if let filter {
                // As a view takes reads: by the Filter panel, and never one
                // unmapped or failing QC.
                guard record.pointee.core.flag & (0x4 | 0x200) == 0,
                      AlignmentWindow.passes(record, filter: filter), checks?.passes(record) != false else { return true }
            } else {
                guard record.pointee.core.flag & excluded == 0 else { return true }
            }
            reads += 1

            // Only the blocks the read actually aligns over, as the coverage
            // track counts them.
            Cigar.addAlignedBlocks(of: record, to: &delta, over: start..<end)
            return true
        }

        var running: Int32 = 0
        var total = 0
        var covered = 0
        var deep = 0
        for offset in 0..<span {
            running += delta[offset]
            if running > 0 { covered += 1 }
            if threshold > 0, running >= threshold { deep += 1 }
            total += Int(running)
        }
        return IntervalCoverage(contig: contig, start: start, end: end,
                                meanDepth: Double(total) / Double(span),
                                coveredFraction: Double(covered) / Double(span),
                                fractionAtLeast: Double(deep) / Double(span),
                                readCount: reads)
    }
}
