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
    public let source: String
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
    public let partialSources: [String]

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
        return (ReadTrace(name: name, entries: kept, partialSources: partialSources), entries.count - kept.count)
    }

    public func entries(from source: String) -> [ReadTraceEntry] {
        entries.filter { $0.source == source }
    }

    public var sources: [String] {
        var seen: [String] = []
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

    /// Assembles a trace for one read name.
    ///
    /// A source with a name index is searched in full. Without one, only its
    /// own window is available, which still resolves the mate and anything
    /// listed in the read's SA tag, those need no index.
    public static func trace(name: String,
                             sources: [(reader: BamReader, index: NameIndexReader?, window: AlignmentWindow?,
                                        label: String)]) -> ReadTrace {
        let hash = NameHash.of(name)
        var entries: [ReadTraceEntry] = []
        var partial: [String] = []

        for source in sources {
            var located: [(contig: String, position: Int)] = []

            if let index = source.index {
                for candidate in index.candidates(for: hash) {
                    guard let contig = source.reader.referenceName(candidate.tid) else { continue }
                    located.append((contig, Int(candidate.position)))
                }
            } else {
                partial.append(source.label)
                if let window = source.window {
                    for i in 0..<window.count where window.nameHash[i] == hash {
                        located.append((window.locus.contig, Int(window.start[i])))
                    }
                }
            }

            var seenMate = false
            for hit in located {
                guard let detail = try? source.reader.detail(contig: hit.contig,
                                                             position: hit.position,
                                                             nameHash: hash) else { continue }
                let kind: ReadTraceEntry.Kind =
                    detail.flagDescriptions.contains("supplementary") ? .supplementary
                    : detail.flagDescriptions.contains("secondary") ? .secondary
                    : .primary

                entries.append(ReadTraceEntry(
                    id: "\(source.label)|\(hit.contig)|\(hit.position)|\(kind.rawValue)",
                    source: source.label, contig: hit.contig, position: hit.position,
                    endPosition: detail.endPosition, mappingQuality: detail.mappingQuality,
                    cigar: detail.cigar, isReverse: detail.isReverse, kind: kind,
                    pairEnd: detail.pairEnd))

                // The mate and the SA entries come free from the record itself.
                if !seenMate, let mate = detail.mappedMate {
                    seenMate = true
                    entries.append(ReadTraceEntry(
                        id: "\(source.label)|mate|\(mate.contig)|\(mate.position)",
                        source: source.label, contig: mate.contig, position: mate.position,
                        endPosition: mate.position + 150, mappingQuality: -1,
                        cigar: ", ", isReverse: false, kind: .mate,
                        pairEnd: detail.pairEnd == "R1" ? "R2" : detail.pairEnd == "R2" ? "R1" : ""))
                }
                for alignment in detail.supplementaryAlignments {
                    let id = "\(source.label)|sa|\(alignment.contig)|\(alignment.position)"
                    guard !entries.contains(where: { $0.id == id }) else { continue }
                    entries.append(ReadTraceEntry(
                        id: id, source: source.label, contig: alignment.contig,
                        position: alignment.position - 1,
                        endPosition: alignment.position + 150,
                        mappingQuality: alignment.mappingQuality, cigar: alignment.cigar,
                        isReverse: alignment.strand == "-", kind: .supplementary,
                        // SA lists other parts of this same end of the pair.
                        pairEnd: detail.pairEnd))
                }
            }
        }
        return assembled(name: name, entries: entries, partial: partial)
    }

    /// The read among the records already loaded, from them alone: what a
    /// search can show at once, before a record is read again, which on a
    /// remote BAM is a round trip each. The mate comes from the records' own
    /// fields. The other parts of a split read, named only in its SA tag,
    /// wait for `trace`, unless they are loaded too.
    public static func inView(name: String,
                              sources: [(window: AlignmentWindow?, contigs: [String], indexed: Bool,
                                         label: String)]) -> ReadTrace {
        let hash = NameHash.of(name)
        var entries: [ReadTraceEntry] = []
        var partial: [String] = []
        for source in sources {
            if !source.indexed { partial.append(source.label) }
            guard let window = source.window else { continue }
            let contig = window.locus.contig
            var seenMate = false
            for i in 0..<window.count where window.nameHash[i] == hash {
                let flag = window.flag[i]
                let pairEnd = flag & UInt16(BAM_FREAD1) != 0 ? "R1" : flag & UInt16(BAM_FREAD2) != 0 ? "R2" : ""
                let kind: ReadTraceEntry.Kind = window.isSupplementary(i) ? .supplementary
                    : window.isSecondary(i) ? .secondary : .primary
                let position = Int(window.start[i])
                entries.append(ReadTraceEntry(
                    id: "\(source.label)|\(contig)|\(position)|\(kind.rawValue)",
                    source: source.label, contig: contig, position: position, endPosition: Int(window.end[i]),
                    mappingQuality: Int(window.mapq[i]), cigar: Cigar.string(window.operations(i)),
                    isReverse: window.isReverse(i), kind: kind, pairEnd: pairEnd))

                let mateTid = Int(window.mateTid[i])
                if !seenMate, window.isPaired(i), window.hasMappedMate(i), source.contigs.indices.contains(mateTid) {
                    seenMate = true
                    let mate = Int(window.matePosition[i])
                    entries.append(ReadTraceEntry(
                        id: "\(source.label)|mate|\(source.contigs[mateTid])|\(mate)",
                        source: source.label, contig: source.contigs[mateTid], position: mate,
                        endPosition: mate + 150, mappingQuality: -1, cigar: ", ", isReverse: false, kind: .mate,
                        pairEnd: pairEnd == "R1" ? "R2" : pairEnd == "R2" ? "R1" : ""))
                }
            }
        }
        return assembled(name: name, entries: entries, partial: partial)
    }

    private static func assembled(name: String, entries: [ReadTraceEntry], partial: [String]) -> ReadTrace {
        // Deduplicate: an SA-derived entry and an index-derived one can describe
        // the same alignment, in which case the index version is authoritative.
        var best: [String: ReadTraceEntry] = [:]
        for entry in entries {
            let key = "\(entry.source)|\(entry.contig)|\(entry.position / 10)"
            if let existing = best[key], existing.cigar != ", ", entry.cigar == ", " { continue }
            if best[key] == nil || entry.mappingQuality >= 0 { best[key] = entry }
        }

        let ordered = best.values.sorted {
            $0.source == $1.source
                ? ($0.contig == $1.contig ? $0.position < $1.position : $0.contig < $1.contig)
                : $0.source < $1.source
        }
        return ReadTrace(name: name, entries: ordered, partialSources: partial)
    }
}

