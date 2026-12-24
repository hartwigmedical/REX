import Foundation
import Perception
import GBCore

/// Realignment outcomes, held as data the rest of the app can view and filter on.
///
/// The point of the library is not a one-off answer but a layer: once a
/// selection has been realigned, every read carries a verdict that the pileup
/// can be coloured by and the view filtered on.
@MainActor
@Perceptible
final class RealignmentResults {

    private(set) var outcomes: [BatchRealigner.Outcome] = []
    /// Best verdict per read, which is what colouring and filtering key on.
    private(set) var verdictByRead: [UInt64: BatchRealigner.Verdict] = [:]
    private(set) var lastRun: Date?
    private(set) var queryCount = 0

    var isEmpty: Bool { outcomes.isEmpty }
    var readCount: Int { verdictByRead.count }

    var interestingCount: Int {
        verdictByRead.values.filter(\.isInteresting).count
    }

    func replace(with outcomes: [BatchRealigner.Outcome], queries: Int) {
        self.outcomes = outcomes
        self.queryCount = queries
        lastRun = Date()

        // A read's verdict is the most interesting thing any of its pieces did,
        // because one clip landing on another contig is the finding.
        var best: [UInt64: BatchRealigner.Verdict] = [:]
        for outcome in outcomes {
            let current = best[outcome.nameHash]
            if current == nil || rank(outcome.verdict) > rank(current!) {
                best[outcome.nameHash] = outcome.verdict
            }
        }
        verdictByRead = best
    }

    func clear() {
        outcomes.removeAll()
        verdictByRead.removeAll()
        queryCount = 0
        lastRun = nil
    }

    func outcomes(forRead hash: UInt64) -> [BatchRealigner.Outcome] {
        outcomes.filter { $0.nameHash == hash }
    }

    /// Reads grouped for the results table, most interesting first.
    var groupedByRead: [(name: String, hash: UInt64,
                         verdict: BatchRealigner.Verdict,
                         outcomes: [BatchRealigner.Outcome])] {
        Dictionary(grouping: outcomes, by: \.nameHash)
            .compactMap { hash, rows in
                guard let verdict = verdictByRead[hash], let first = rows.first else { return nil }
                return (name: first.readName, hash: hash, verdict: verdict,
                        outcomes: rows.sorted { $0.mappingQuality > $1.mappingQuality })
            }
            .sorted {
                rank($0.verdict) == rank($1.verdict)
                    ? $0.name < $1.name
                    : rank($0.verdict) > rank($1.verdict)
            }
    }

    var tallies: [(verdict: BatchRealigner.Verdict, count: Int)] {
        BatchRealigner.Verdict.allCases.map { verdict in
            (verdict, verdictByRead.values.filter { $0 == verdict }.count)
        }
        .filter { $0.1 > 0 }
    }

    /// Tab separated, for pasting into a sheet.
    var copyableTable: String {
        var lines = ["read\tmate\tpiece\treference\tcontig\tposition\tmapq\tcigar\tnm\tmatched\tquery\tverdict"]
        for outcome in outcomes {
            lines.append([
                outcome.readName, outcome.mate, outcome.source.short, outcome.targetLabel,
                outcome.contig, "\(outcome.position)", "\(outcome.mappingQuality)",
                outcome.cigar, outcome.editDistance.map(String.init) ?? "",
                "\(outcome.matchedBases)", "\(outcome.queryLength)",
                outcome.verdict.rawValue,
            ].joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    private func rank(_ verdict: BatchRealigner.Verdict) -> Int {
        switch verdict {
        case .nearby: 0
        case .ambiguous: 1
        case .sameContigFar: 2
        case .sameContigVeryFar: 3
        case .otherContig: 4
        }
    }
}
