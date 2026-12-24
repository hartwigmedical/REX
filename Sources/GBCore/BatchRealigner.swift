import CHTSlib
import Foundation

/// Realigns pieces of many reads against a library of references.
///
/// One aligner process per reference, not per read: loading a human genome index
/// takes seconds and dominates everything else, so a per-read process would make
/// a selection of a few hundred reads unusable.
public enum BatchRealigner {

    /// One piece of one read, sent to one reference.
    public struct Query: Sendable, Hashable {
        public let readName: String
        public let nameHash: UInt64
        /// Which of its pair the read is, R1 or R2, or nothing.
        public let mate: String
        public let source: Realigner.SequenceSource
        public let sequence: String
        /// Where the read sat in the BAM, for comparison against the result.
        public let originContig: String
        public let originPosition: Int

        public init(readName: String, nameHash: UInt64, mate: String = "", source: Realigner.SequenceSource,
                    sequence: String, originContig: String, originPosition: Int) {
            self.readName = readName
            self.nameHash = nameHash
            self.mate = mate
            self.source = source
            self.sequence = sequence
            self.originContig = originContig
            self.originPosition = originPosition
        }
    }

    /// Where a piece landed on one reference.
    public struct Outcome: Sendable, Hashable, Identifiable {
        /// By how far it landed from its read too: another BAM can hold the
        /// read elsewhere.
        public var id: String {
            "\(nameHash)-\(mate)-\(source.rawValue)-\(targetId)-\(contig)-\(position)-\(distanceFromOrigin ?? -1)"
        }

        public let nameHash: UInt64
        public let readName: String
        /// Which of its pair the read is, R1 or R2, or nothing.
        public let mate: String
        public let source: Realigner.SequenceSource
        public let targetId: UUID
        public let targetLabel: String
        public let contig: String
        public let position: Int
        public let mappingQuality: Int
        public let cigar: String
        public let isReverse: Bool
        public let editDistance: Int?
        public let alignmentScore: Int?
        public let queryLength: Int
        public let matchedBases: Int
        /// Distance from where the read itself sits, or nil when on another contig.
        public let distanceFromOrigin: Int?

        public var coverageFraction: Double {
            queryLength == 0 ? 0 : Double(matchedBases) / Double(queryLength)
        }

        /// A short verdict, which is what a filter or a colour rule keys on.
        public var verdict: Verdict {
            if mappingQuality == 0 { return .ambiguous }
            guard let distance = distanceFromOrigin else { return .otherContig }
            if distance < BatchRealigner.nearbyWithin { return .nearby }
            if distance < BatchRealigner.farWithin { return .sameContigFar }
            return .sameContigVeryFar
        }
    }

    public enum Verdict: String, Sendable, CaseIterable {
        case nearby = "Nearby"
        case sameContigFar = "Same contig, far"
        case sameContigVeryFar = "Same contig, very far"
        case otherContig = "Other contig"
        case ambiguous = "Ambiguous, MAPQ 0"

        /// What puts a piece here, said beside its tally: the distances are
        /// nearbyWithin and farWithin.
        public var meaning: String {
            switch self {
            case .nearby: "Landed within 1 kb of where its read sits"
            case .sameContigFar: "Landed 1 kb to 1 Mb from where its read sits"
            case .sameContigVeryFar: "Landed 1 Mb or more from where its read sits"
            case .otherContig: "Landed on another contig"
            case .ambiguous: "MAPQ 0: as good in more than one place. Checked before the distance"
            }
        }

        /// Worth a user's attention: the aligner's choice is not obviously right.
        public var isInteresting: Bool { self != .nearby }
    }

    public struct Progress: Sendable {
        public let target: String
        public let completed: Int
        public let total: Int
        public let detail: String
    }

    /// What a run found, and the references it could not align against.
    public struct Run: Sendable {
        public let outcomes: [Outcome]
        /// Each reference that gave nothing, and why.
        public let failures: [(reference: String, reason: String)]

        public init(outcomes: [Outcome], failures: [(reference: String, reason: String)]) {
            self.outcomes = outcomes
            self.failures = failures
        }
    }

    /// Where the verdicts part, by how far a piece landed from its read.
    public static let nearbyWithin = 1_000
    public static let farWithin = 1_000_000

    /// One record for each end of each read, its primary where that is among
    /// them: the others hold the same bases, or some of them.
    public static func oneForEachEnd<Record>(_ records: [Record],
                                             _ read: (Record) -> (hash: UInt64, flag: UInt16)) -> [Record] {
        var seen = Set<AlignmentWindow.RecordKey>()
        func ends(primary: Bool) -> [Record] {
            records.filter { record in
                let (hash, flag) = read(record)
                return (flag & UInt16(BAM_FSECONDARY | BAM_FSUPPLEMENTARY) == 0) == primary
                    && seen.insert(.init(nameHash: hash, position: 0, flag: flag & UInt16(BAM_FREAD1 | BAM_FREAD2))).inserted
            }
        }
        return ends(primary: true) + ends(primary: false)
    }

    /// Builds the queries for a set of reads: the reads the view shows, so
    /// duplicates come in only when the Filter panel shows them.
    public static func queries(for reads: [ReadDetail],
                               library: ReferenceLibrary) -> [Query] {
        var out: [Query] = []
        for read in reads {
            for source in library.sources {
                guard let sequence = Realigner.sequence(for: source, of: read),
                      sequence.count >= library.minimumLength else { continue }
                out.append(Query(readName: read.name,
                                 nameHash: NameHash.of(read.name),
                                 mate: read.pairEnd,
                                 source: source,
                                 sequence: sequence,
                                 originContig: read.contig,
                                 originPosition: read.position + 1))
            }
        }
        return out
    }

    /// Runs every enabled target over every query.
    ///
    /// Queries are written once per target as a single FASTQ, so the aligner
    /// loads its index once and streams through all of them.
    public static func run(queries: [Query],
                           library: ReferenceLibrary,
                           tool: Realigner.Tool,
                           extraArguments: String = "", reporting: Realigner.Reporting = .toolDefaults,
                           progress: @escaping @Sendable (Progress) -> Void) throws -> Run {
        guard !queries.isEmpty else { return Run(outcomes: [], failures: []) }

        let workspace = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rex-batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        // Identical sequences are aligned once and the result fanned back out.
        // Even with duplicate flagged reads excluded, the same clipped end
        // recurs across reads spanning one breakpoint, which is exactly the
        // case this feature is for.
        var byKey: [String: [Query]] = [:]
        var keyForSequence: [String: String] = [:]
        var fastq = ""
        for query in queries {
            if let existing = keyForSequence[query.sequence] {
                byKey[existing, default: []].append(query)
                continue
            }
            let key = "q\(keyForSequence.count)"
            keyForSequence[query.sequence] = key
            byKey[key] = [query]
            fastq += "@\(key)\n\(query.sequence)\n+\n\(String(repeating: "I", count: query.sequence.count))\n"
        }
        let uniqueCount = keyForSequence.count

        let targets = library.enabled(for: tool)
        let readsURL = workspace.appendingPathComponent("queries.fq")
        try ReadOnly.write(Data(fastq.utf8), to: readsURL.path, against: targets.map(\.path))

        var outcomes: [Outcome] = []
        var failures: [(reference: String, reason: String)] = []
        // Every core: the aligner is the only work under way.
        let threads = ProcessInfo.processInfo.activeProcessorCount
        let extra = extraArguments.split(whereSeparator: \.isWhitespace).map(String.init)

        for (index, target) in targets.enumerated() {
            let sequences = uniqueCount == queries.count
                ? "\(uniqueCount) sequences" : "\(uniqueCount) unique of \(queries.count) sequences"
            progress(Progress(target: target.label, completed: index, total: targets.count,
                              detail: "\(target.tool.rawValue) aligning \(sequences)"
                                  + target.tool.slowStart(reference: target.path)))

            guard let executable = Realigner.resolveExecutable(target.tool.executableName) else {
                failures.append((target.label, "\(target.tool.executableName) is not installed"))
                continue
            }

            let finished = try Subprocess.run(
                URL(fileURLWithPath: executable),
                arguments: target.tool.leadingArguments + reporting.arguments(for: target.tool) + extra + ["-t", "\(threads)", RealignmentIndexStore.reference(for: target.path, tool: target.tool), readsURL.path])
            guard finished.status == 0 else {
                let said = String(decoding: finished.stderr, as: UTF8.self)
                    .split(separator: "\n").last.map(String.init) ?? ""
                failures.append((target.label, "\(target.tool.rawValue) stopped with status \(finished.status)"
                                 + (said.isEmpty ? "" : ": \(said)")))
                continue
            }

            outcomes += parse(String(decoding: finished.stdout, as: UTF8.self),
                              target: target, byKey: byKey)
        }

        progress(Progress(target: "", completed: targets.count, total: targets.count,
                          detail: "\(outcomes.count) alignments"))
        return Run(outcomes: outcomes, failures: failures)
    }

    private static func parse(_ sam: String,
                              target: RealignmentTarget,
                              byKey: [String: [Query]]) -> [Outcome] {
        var out: [Outcome] = []
        for line in sam.split(separator: "\n") where !line.hasPrefix("@") {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count >= 11,
                  let flag = Int(columns[1]),
                  let position = Int(columns[3]),
                  let quality = Int(columns[4]),
                  let sharing = byKey[String(columns[0])] else { continue }
            if flag & 0x4 != 0 { continue }

            let cigar = String(columns[5])
            var editDistance: Int?
            var score: Int?
            for column in columns.dropFirst(11) {
                if column.hasPrefix("NM:i:") { editDistance = Int(column.dropFirst(5)) }
                if column.hasPrefix("AS:i:") { score = Int(column.dropFirst(5)) }
            }

            let contig = String(columns[2])

            // One alignment, reported for every read that supplied this sequence.
            for query in sharing {
                let distance = contig == query.originContig
                    ? abs(position - query.originPosition) : nil

                out.append(Outcome(
                    nameHash: query.nameHash,
                    readName: query.readName,
                    mate: query.mate,
                    source: query.source,
                    targetId: target.id,
                    targetLabel: target.label,
                    contig: contig,
                    position: position,
                    mappingQuality: quality,
                    cigar: cigar,
                    isReverse: flag & 0x10 != 0,
                    editDistance: editDistance,
                    alignmentScore: score,
                    queryLength: query.sequence.count,
                    matchedBases: matchedBases(cigar),
                    distanceFromOrigin: distance))
            }
        }
        return out
    }

    private static func matchedBases(_ cigar: String) -> Int {
        var total = 0
        var number = ""
        for character in cigar {
            if character.isNumber { number.append(character) }
            else {
                if "M=X".contains(character) { total += Int(number) ?? 0 }
                number = ""
            }
        }
        return total
    }
}
