import Foundation
import CHTSlib

/// Summary statistics over a set of reads, for answering "what do these have in
/// common?" without exporting them first.
public struct ReadAggregate: Sendable {

    public struct Numeric: Sendable {
        public let count: Int
        public let minimum: Double
        public let median: Double
        public let maximum: Double
        public let mean: Double

        public var summary: String {
            String(format: "min %.0f, median %.0f, max %.0f, mean %.1f",
                   minimum, median, maximum, mean)
        }

        init?(_ values: [Double]) {
            let sorted = values.sorted()
            guard let first = sorted.first, let last = sorted.last else { return nil }
            count = sorted.count
            minimum = first
            maximum = last
            median = sorted[sorted.count / 2]
            mean = sorted.reduce(0, +) / Double(sorted.count)
        }
    }

    public struct Tally: Sendable, Identifiable {
        public let name: String
        public let entries: [(value: String, count: Int)]
        public var id: String { name }

        public var topSummary: String {
            entries.prefix(3).map { "\($0.value) x\($0.count)" }.joined(separator: ", ")
        }
    }

    public var readCount = 0
    public var alignmentCount = 0
    public var primaryCount = 0
    public var secondaryCount = 0
    public var supplementaryCount = 0
    public var duplicateCount = 0
    public var forwardCount = 0
    public var reverseCount = 0
    public var mappingQuality: Numeric?
    public var insertSize: Numeric?
    public var softClipped: Numeric?
    /// Contigs the reads touched, with how many alignments landed on each.
    public var contigs: [(contig: String, count: Int)] = []
    /// Reads with more than one alignment, which is what multimapping looks like.
    public var multiMappedReads = 0
    public var maximumAlignmentsPerRead = 0
    public var numericTags: [(tag: String, stats: Numeric)] = []
    public var categoricalTags: [Tally] = []

    public var isEmpty: Bool { alignmentCount == 0 }
}

public enum Aggregator {

    /// Walks the selection once and summarises it.
    ///
    /// Tag values are read from the formatted record, so the numbers match what
    /// samtools would print, and tags are discovered rather than named up front.
    public static func summarise(sourcePath: String,
                                 indexPath: String? = nil,
                                 referenceFasta: String? = nil,
                                 index: NameIndexReader?,
                                 selection: Exporter.Selection,
                                 tagLimit: Int = 12) throws -> ReadAggregate {
        let reader = try BamReader(path: sourcePath, indexPath: indexPath,
                                   threads: 4, referenceFasta: referenceFasta)
        var aggregate = ReadAggregate()
        var qualities: [Double] = []
        var inserts: [Double] = []
        var clips: [Double] = []
        var contigCounts: [String: Int] = [:]
        var perRead: [UInt64: Int] = [:]
        var tagNumbers: [String: [Double]] = [:]
        var tagStrings: [String: [String: Int]] = [:]

        _ = try Exporter.gather(reader: reader, index: index, selection: selection) { record in
            aggregate.alignmentCount += 1

            if record.isSupplementary { aggregate.supplementaryCount += 1 }
            else if record.isSecondary { aggregate.secondaryCount += 1 }
            else { aggregate.primaryCount += 1 }

            if record.flag & UInt16(BAM_FDUP) != 0 { aggregate.duplicateCount += 1 }
            if record.isReverse { aggregate.reverseCount += 1 } else { aggregate.forwardCount += 1 }

            qualities.append(Double(record.mappingQuality))
            if record.insertSize != 0 { inserts.append(Double(abs(Int(record.insertSize)))) }

            if let contig = reader.referenceName(record.tid) {
                contigCounts[contig, default: 0] += 1
            }

            let hash = record.withQueryNameBytes { NameHash.of($0) }
            perRead[hash, default: 0] += 1

            let clipped = Cigar.softClips(Cigar.operations(of: record))
            clips.append(Double(clipped.leading + clipped.trailing))

            for (tag, value) in Exporter.tagValues(record, header: reader.headerPointer) {
                if let number = Double(value) {
                    tagNumbers[tag, default: []].append(number)
                } else {
                    tagStrings[tag, default: [:]][value, default: 0] += 1
                }
            }
        }

        aggregate.readCount = perRead.count
        aggregate.multiMappedReads = perRead.values.filter { $0 > 1 }.count
        aggregate.maximumAlignmentsPerRead = perRead.values.max() ?? 0
        aggregate.mappingQuality = ReadAggregate.Numeric(qualities)
        aggregate.insertSize = ReadAggregate.Numeric(inserts)
        aggregate.softClipped = ReadAggregate.Numeric(clips)
        aggregate.contigs = contigCounts.sorted { $0.value > $1.value }
            .map { (contig: $0.key, count: $0.value) }

        aggregate.numericTags = tagNumbers.compactMap { tag, values in
            ReadAggregate.Numeric(values).map { (tag: tag, stats: $0) }
        }
        .sorted { $0.tag < $1.tag }
        .prefix(tagLimit)
        .map { $0 }

        aggregate.categoricalTags = tagStrings.map { tag, counts in
            ReadAggregate.Tally(name: tag,
                                entries: counts.sorted { $0.value > $1.value }
                                    .prefix(6)
                                    .map { (value: $0.key, count: $0.value) })
        }
        .sorted { $0.name < $1.name }
        .prefix(tagLimit)
        .map { $0 }

        return aggregate
    }
}
