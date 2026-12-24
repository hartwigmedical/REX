import Foundation

/// A fusion as Isofox writes it, from either of its files: every candidate
/// (`fusions.tsv`) or only those passing (`pass_fusions.tsv`), which name
/// their columns differently. Columns are found by name, so either reads.
public struct IsofoxFusion: Sendable, Identifiable, Equatable {
    public struct Breakend: Sendable, Equatable {
        public let gene: String
        public let chromosome: String
        /// 1-based, as Isofox writes it.
        public let position: Int
        /// 1 when the junction follows the position, -1 when it precedes it.
        public let orientation: Int
        /// KNOWN, CANONICAL or UNKNOWN.
        public let junctionType: String
        public let coverage: Int
        public let maxAnchor: Int

        /// The edge between bases the junction lies on, as the 0-based base after it.
        public var edge: Int { orientation == 1 ? position : position - 1 }
    }

    public struct Problem: Error, CustomStringConvertible {
        public let description: String
    }

    public let id: String
    public let up: Breakend
    public let down: Breakend
    public let split: Int
    public let realigned: Int
    public let discordant: Int
    public let total: Int
    /// PASS, or the filters it failed.
    public let filter: String
    public let knownType: String
    /// The structural variant it implies: BND, DEL, DUP or INV.
    public let svType: String
    /// A read Isofox took the fusion from, where the file gives one.
    public let readId: String?

    public var isPassing: Bool { filter == "PASS" }

    /// What a fusion made up in REX carries where a called one has its filter.
    public static let fabricatedFilter = "MADE"

    public var isFabricated: Bool { filter == Self.fabricatedFilter }

    /// A fusion made up by hand, to look for in the BAMs as a called one is
    /// looked for: no counts of its own, and the SV its ends imply.
    public static func fabricated(number: Int,
                                  up: (gene: String, chromosome: String, position: Int, orientation: Int),
                                  down: (gene: String, chromosome: String, position: Int, orientation: Int))
        -> IsofoxFusion {
        func end(_ given: (gene: String, chromosome: String, position: Int, orientation: Int)) -> Breakend {
            Breakend(gene: given.gene, chromosome: given.chromosome, position: given.position,
                     orientation: given.orientation, junctionType: "", coverage: 0, maxAnchor: 0)
        }
        let (low, high) = up.position <= down.position ? (up, down) : (down, up)
        let svType = up.chromosome != down.chromosome ? "BND"
            : up.orientation == down.orientation ? "INV"
            : low.orientation == 1 && high.orientation == -1 ? "DEL" : "DUP"
        return IsofoxFusion(id: "made-\(number)", up: end(up), down: end(down), split: 0, realigned: 0, discordant: 0,
                            total: 0, filter: fabricatedFilter, knownType: "", svType: svType, readId: nil)
    }

    /// Whether the fusion answers a search: a chromosome, as chr2 or 2; a
    /// place on one, as chr:position, a breakend within a kilobase of it, or
    /// chr:start-end, counted from `base`; or else part of either gene's name.
    public func matches(_ query: String, base: CoordinateBase = .one) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        guard !text.isEmpty else { return true }
        func bare(_ name: String) -> String {
            let lower = name.lowercased()
            return lower.hasPrefix("chr") ? String(lower.dropFirst(3)) : lower
        }
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        // A lone colon, on the way to a place, names nothing yet.
        guard let named = parts.first else { return true }
        let chromosome = bare(named)
        let onChromosome = [up, down].filter { bare($0.chromosome) == chromosome }
        if parts.count == 2 {
            let bounds = parts[1].split(separator: "-").compactMap { Int($0) }
            guard let first = bounds.first else { return false }
            let (low, high) = bounds.count == 2 ? (first, bounds[1]) : (first &- 1_000, first &+ 1_000)
            return onChromosome.map { $0.position - 1 + base.offset }.contains { low <= $0 && $0 <= high }
        }
        // A chromosome's name alone: digits, X, Y or M, with or without chr.
        if chromosome.allSatisfy(\.isNumber) || ["x", "y", "m", "mt"].contains(chromosome) {
            return !onChromosome.isEmpty
        }
        return up.gene.localizedCaseInsensitiveContains(text) || down.gene.localizedCaseInsensitiveContains(text)
    }

    /// A fusions file on this Mac, or one htslib reaches: gs:// with the
    /// gcloud login in place, or a signed https:// URL.
    public static func load(_ path: String) throws -> [IsofoxFusion] {
        try parse(BamReader.isRemote(path) ? TextFile.contents(of: path) : String(contentsOfFile: path, encoding: .utf8))
    }

    static func parse(_ text: String) throws -> [IsofoxFusion] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let header = lines.first else { return [] }
        // Older Isofox wrote comma separated files.
        let delimiter: Character = header.contains("\t") ? "\t" : ","
        let columns = header.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
        func index(_ names: String...) -> Int? { names.lazy.compactMap { columns.firstIndex(of: $0) }.first }

        guard let chrUp = index("ChrUp", "ChromosomeUp"), let chrDown = index("ChrDown", "ChromosomeDown"),
              let posUp = index("PosUp", "PositionUp"), let posDown = index("PosDown", "PositionDown"),
              let orientUp = index("OrientUp", "OrientationUp"),
              let orientDown = index("OrientDown", "OrientationDown") else {
            throw Problem(description: "Not an Isofox fusion file: it has no ChrUp, PosUp and OrientUp columns.")
        }
        let geneUp = index("GeneNameUp"), geneDown = index("GeneNameDown"), name = index("Name")
        let junctionUp = index("JuncTypeUp", "JunctionTypeUp"), junctionDown = index("JuncTypeDown", "JunctionTypeDown")
        let coverageUp = index("CoverageUp", "DepthUp"), coverageDown = index("CoverageDown", "DepthDown")
        let anchorUp = index("MaxAnchorLengthUp"), anchorDown = index("MaxAnchorLengthDown")
        let split = index("SplitFrags", "SplitFragments"), realigned = index("RealignedFrags", "RealignedFragments")
        let discordant = index("DiscordantFrags", "DiscordantPairs"), total = index("TotalFragments")
        let filter = index("Filter"), known = index("KnownFusionType", "KnownType")
        let structural = index("SVType", "SvType")
        let fusionId = index("FusionId"), readId = index("InitReadId")

        return lines.dropFirst().enumerated().compactMap { row, line -> IsofoxFusion? in
            let fields = line.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
            func text(_ column: Int?) -> String { column.flatMap { fields.indices.contains($0) ? fields[$0] : nil } ?? "" }
            func number(_ column: Int?) -> Int { Int(text(column)) ?? 0 }
            guard let upPosition = Int(text(posUp)), let downPosition = Int(text(posDown)) else { return nil }
            // The passing file names the fusion GENEUP_GENEDOWN rather than each gene.
            let names = text(name).split(separator: "_", maxSplits: 1).map(String.init)
            let counts = (number(split), number(realigned), number(discordant))
            return IsofoxFusion(
                id: fusionId == nil ? "\(row + 1)" : text(fusionId),
                up: Breakend(gene: geneUp == nil ? names.first ?? "" : text(geneUp), chromosome: text(chrUp),
                             position: upPosition, orientation: number(orientUp), junctionType: text(junctionUp),
                             coverage: number(coverageUp), maxAnchor: number(anchorUp)),
                down: Breakend(gene: geneDown == nil ? names.dropFirst().first ?? "" : text(geneDown),
                               chromosome: text(chrDown), position: downPosition, orientation: number(orientDown),
                               junctionType: text(junctionDown), coverage: number(coverageDown),
                               maxAnchor: number(anchorDown)),
                split: counts.0, realigned: counts.1, discordant: counts.2,
                total: total == nil ? counts.0 + counts.1 + counts.2 : number(total),
                // The passing file holds only those that pass.
                filter: filter == nil ? "PASS" : text(filter),
                knownType: text(known),
                svType: text(structural),
                readId: readId.map { _ in text(readId) }.flatMap { $0.isEmpty ? nil : $0 })
        }
    }
}
