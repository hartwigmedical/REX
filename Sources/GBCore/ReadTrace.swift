import Foundation
import CHTSlib

/// One alignment of a read, wherever it was found.
public struct ReadTraceEntry: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable {
        case primary = "primary"
        case secondary = "secondary"
        case supplementary = "supplementary"
        case mate = "mate"
    }

    public let id: String
    /// The BAM it is in, by the id it was asked for under: two BAMs can have
    /// one file name.
    public let source: UUID
    public let contig: String
    public let position: Int
    public let endPosition: Int
    public let mappingQuality: Int
    public let cigar: String
    public let isReverse: Bool
    public let kind: Kind
    /// R1 or R2, or empty for a single read.
    public let pairEnd: String

    public var locusString: String { "\(contig):\(position + 1)" }

    /// A window centred on this alignment, for navigating to it.
    public func locus(span: Int = 2000) -> Locus {
        let centre = position + (endPosition - position) / 2
        return Locus(contig: contig, start: max(0, centre - span / 2), end: centre + span / 2)
    }
}

/// Everywhere one read went, across every loaded BAM.
public struct ReadTrace: Sendable {
    public let name: String
    public let entries: [ReadTraceEntry]
    /// Sources that had no name index, so only what was in view could be checked.
    public let partialSources: [UUID]
    /// Sources that could not be read, and why.
    public var unreadSources: [UUID: String] = [:]

    public var isEmpty: Bool { entries.isEmpty }

    /// The trace less the alignments a filter hides: secondary and
    /// supplementary ones when it hides those, and any below its MAPQ. The
    /// mate, known only from the read's own record, stays.
    public func following(_ filter: ReadRules.Filter) -> (trace: ReadTrace, hidden: Int) {
        let kept = entries.filter { entry in
            switch entry.kind {
            case .secondary where filter.hideSecondary, .supplementary where filter.hideSupplementary: false
            case .mate: true
            default: entry.mappingQuality < 0 || entry.mappingQuality >= filter.minimumMappingQuality
            }
        }
        return (ReadTrace(name: name, entries: kept, partialSources: partialSources, unreadSources: unreadSources),
                entries.count - kept.count)
    }

    public func entries(from source: UUID) -> [ReadTraceEntry] {
        entries.filter { $0.source == source }
    }

    public var sources: [UUID] {
        var seen: [UUID] = []
        for entry in entries where !seen.contains(entry.source) { seen.append(entry.source) }
        return seen
    }

    public var contigsTouched: [String] {
        var seen: [String] = []
        for entry in entries where !seen.contains(entry.contig) { seen.append(entry.contig) }
        return seen
    }
}

public enum ReadTracer {

    /// What one BAM says of a read: its own records, and the places they name
    /// besides, a mate's and those of an SA tag.
    public struct Part: Sendable {
        public let source: UUID
        /// Whether only the reads in view could be looked in.
        let isPartial: Bool
        fileprivate(set) var records: [ReadTraceEntry] = []
        fileprivate(set) var named: [ReadTraceEntry] = []

        /// The other end of the pair, known by a record's own fields.
        fileprivate mutating func add(mateAt position: Int, on contig: String, of pairEnd: String) {
            named.append(ReadTraceEntry(
                id: "\(source)|mate|\(contig)|\(position)", source: source, contig: contig, position: position,
                endPosition: position + 150, mappingQuality: -1, cigar: "", isReverse: false, kind: .mate,
                pairEnd: pairEnd == "R1" ? "R2" : pairEnd == "R2" ? "R1" : ""))
        }
    }

    /// One BAM's part of a read's trace, its records read again.
    ///
    /// A source with a name index is searched in full. Without one, only its
    /// own window is available, which still resolves the mate and anything
    /// listed in the read's SA tag, those need no index.
    public static func part(of name: String, in source: UUID, reader: BamReader, index: NameIndexReader?,
                            window: AlignmentWindow?) throws -> Part {
        let hash = NameHash.of(name)
        var part = Part(source: source, isPartial: index == nil)
        var places: [(contig: String, position: Int)] = []
        if let index {
            places = index.candidates(for: hash).compactMap { found in
                reader.referenceName(found.tid).map { ($0, Int(found.position)) }
            }
        } else if let window {
            places = (0..<window.count).filter { window.nameHash[$0] == hash }.map { (window.locus.contig, Int(window.start[$0])) }
        }
        // Records that start together share a place, which is read once.
        var seen = Set<String>()
        for place in places where seen.insert("\(place.contig):\(place.position)").inserted {
            for detail in try reader.details(contig: place.contig, position: place.position, nameHash: hash) {
                part.records.append(ReadTraceEntry(
                    id: "\(source)|\(place.contig)|\(place.position)|\(detail.flag)|\(detail.cigar)",
                    source: source, contig: place.contig, position: place.position,
                    endPosition: detail.endPosition, mappingQuality: detail.mappingQuality,
                    cigar: detail.cigar, isReverse: detail.isReverse,
                    kind: detail.isSupplementary ? .supplementary : detail.isSecondary ? .secondary : .primary,
                    pairEnd: detail.pairEnd))
                if let mate = detail.mappedMate { part.add(mateAt: mate.position, on: mate.contig, of: detail.pairEnd) }
                for (order, alignment) in detail.supplementaryAlignments.enumerated() {
                    part.named.append(ReadTraceEntry(
                        id: "\(source)|sa|\(alignment.contig)|\(alignment.position)|\(detail.pairEnd)|\(alignment.cigar)",
                        source: source, contig: alignment.contig, position: alignment.position - 1,
                        endPosition: alignment.position + 150,
                        mappingQuality: alignment.mappingQuality, cigar: alignment.cigar,
                        isReverse: alignment.strand == "-",
                        // A supplementary's SA lists the read's primary first.
                        kind: detail.isSupplementary && order == 0 ? .primary : .supplementary,
                        // SA lists other parts of this same end of the pair.
                        pairEnd: detail.pairEnd))
                }
            }
        }
        return part
    }

    /// The read among the records already loaded, from them alone: what a
    /// search can show at once, before a record is read again, which on a
    /// remote BAM is a round trip each. The mate comes from the records' own
    /// fields. The other parts of a split read, named only in its SA tag,
    /// wait for `part`, unless they are loaded too.
    public static func inView(name: String, in source: UUID, window: AlignmentWindow?, contigs: [String],
                              indexed: Bool) -> Part {
        let hash = NameHash.of(name)
        var part = Part(source: source, isPartial: !indexed)
        guard let window else { return part }
        let contig = window.locus.contig
        for i in 0..<window.count where window.nameHash[i] == hash {
            let flag = window.flag[i], position = Int(window.start[i]), cigar = Cigar.string(window.operations(i))
            let pairEnd = flag & UInt16(BAM_FREAD1) != 0 ? "R1" : flag & UInt16(BAM_FREAD2) != 0 ? "R2" : ""
            part.records.append(ReadTraceEntry(
                id: "\(source)|\(contig)|\(position)|\(flag)|\(cigar)",
                source: source, contig: contig, position: position, endPosition: Int(window.end[i]),
                mappingQuality: Int(window.mapq[i]), cigar: cigar, isReverse: window.isReverse(i),
                kind: window.isSupplementary(i) ? .supplementary : window.isSecondary(i) ? .secondary : .primary,
                pairEnd: pairEnd))
            let mateTid = Int(window.mateTid[i])
            if window.isPaired(i), window.hasMappedMate(i), contigs.indices.contains(mateTid) {
                part.add(mateAt: Int(window.matePosition[i]), on: contigs[mateTid], of: pairEnd)
            }
        }
        return part
    }

    /// The parts put together, in the BAMs' order, each alignment once: a
    /// place another record names is left out where its own record was read.
    public static func trace(name: String, parts: [Part], unread: [UUID: String] = [:]) -> ReadTrace {
        func alike(_ one: ReadTraceEntry, _ other: ReadTraceEntry) -> Bool {
            one.contig == other.contig && one.position == other.position && one.pairEnd == other.pairEnd
        }
        let entries = parts.flatMap { part in
            var kept = part.records
            for entry in part.named where entry.kind != .mate
                && !part.records.contains(where: { alike($0, entry) }) && !kept.contains(where: { $0.id == entry.id }) {
                kept.append(entry)
            }
            // The mate's place last: an SA tag says more of it.
            for entry in part.named where entry.kind == .mate && !kept.contains(where: { alike($0, entry) }) { kept.append(entry) }
            return kept.sorted { ($0.contig, $0.position, $0.id) < ($1.contig, $1.position, $1.id) }
        }
        return ReadTrace(name: name, entries: entries, partialSources: parts.filter(\.isPartial).map(\.source),
                         unreadSources: unread)
    }
}
