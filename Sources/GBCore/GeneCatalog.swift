import Foundation

public struct Gene: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let contig: String
    public let start: Int
    public let end: Int
    public let isForward: Bool
    public let band: String
    /// Listed in the driver gene panel, so worth marking on the gene track.
    public var isDriver: Bool = false
    /// Driver classification from the panel, such as ONCO or TSG.
    public var driverType: String = ""
    /// Where the gene is one of IMGT's rather than Ensembl's, what it is.
    public var imgt: Imgt?

    /// An IMGT gene's region, V_REGION, D_REGION, J_REGION or CONSTANT, and
    /// whether it is functional, F, an open reading frame, ORF, or a
    /// pseudogene, P.
    public struct Imgt: Sendable, Hashable {
        public let region: String
        public let functionality: String

        public init(region: String, functionality: String) {
            self.region = region
            self.functionality = functionality
        }

        /// As a line says it: V gene, pseudogene.
        public var summary: String {
            let kind = ["V_REGION": "V gene", "D_REGION": "D gene", "J_REGION": "J gene", "CONSTANT": "constant gene"][region]
                ?? region
            let state = ["F": "functional", "ORF": "open reading frame", "P": "pseudogene"][functionality] ?? functionality
            return state.isEmpty ? kind : "\(kind), \(state)"
        }
    }

    /// The gene body with a little context either side.
    public func locus(padding: Int = 1000, contigNamed resolve: (String) -> String?) -> Locus? {
        guard let actual = resolve(contig) else { return nil }
        return Locus(contig: actual, start: max(0, start - padding - 1), end: end + padding)
    }

    /// Whether the gene has a base in `locus`, its contig taken as matched.
    /// The locus counts from 0 and stops short of its end, where Ensembl
    /// counts from 1 and includes it: a gene ending on the base before the
    /// locus is not in it, where it was drawn as a name with no gene there.
    public func overlaps(_ locus: Locus) -> Bool { start <= locus.end && end > locus.start }

    /// A row for each of `genes`, sorted by start, packed as IGV packs a
    /// track: a gene goes on the first row that is free by its start, so
    /// genes that overlap stack and the rest share, every gene shows and the
    /// rows stay as few as they can. Rows hold at any zoom.
    public static func rows(_ genes: [Gene]) -> [Int] {
        rows(lines: genes.map { (key: $0.id, start: $0.start, end: $0.end) })
    }

    /// Rows for lines of genes packed the same way, the lines of one gene, as
    /// its MANE Select and its Plus Clinical, one under another: a run of
    /// lines with the same key takes the first rows free for every one of
    /// them, each line by its own span.
    public static func rows(lines: [(key: String, start: Int, end: Int)]) -> [Int] {
        var ends: [Int] = []
        var rows: [Int] = []
        var first = 0
        while first < lines.count {
            var last = first
            while last + 1 < lines.count, lines[last + 1].key == lines[first].key { last += 1 }
            let block = lines[first...last]
            var row = 0
            while !block.indices.allSatisfy({ row + $0 - first >= ends.count || ends[row + $0 - first] < lines[$0].start }) {
                row += 1
            }
            for index in block.indices {
                let at = row + index - first
                if at == ends.count { ends.append(lines[index].end) } else { ends[at] = lines[index].end }
                rows.append(at)
            }
            first = last + 1
        }
        return rows
    }
}

/// Gene names and coordinates from the ensembl data cache, indexed for
/// prefix search so the search field can suggest as the user types.
public final class GeneCatalog: @unchecked Sendable {

    // Keep offsets so driver annotations applied after loading stay visible.
    private struct Span: TrackInterval {
        let start: Int
        let end: Int
        let offset: Int
    }

    private var byContig: [String: IntervalIndex<Span>] = [:]
    private var genes: [Gene] = []
    private var byUppercasedName: [String: Int] = [:]
    private var sortedNames: [String] = []

    public var count: Int { genes.count }

    /// - Parameter directory: an `ensembl_data_cache/<build>` directory.
    /// Genes listed in the driver panel, with their classification.
    private var drivers: [String: String] = [:]

    public init(directory: String) throws {
        let path = directory + "/ensembl_gene_data.csv"
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw HtsError.ioFailed("no ensembl_gene_data.csv in \(directory)")
        }

        var spans: [String: [Span]] = [:]
        for line in contents.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: ",", omittingEmptySubsequences: false)
            guard columns.count >= 7,
                  let start = Int(columns[4]), let end = Int(columns[5]), start > 0, end >= start else { continue }

            let gene = Gene(id: String(columns[0]),
                            name: String(columns[1]),
                            contig: String(columns[2]),
                            start: start,
                            end: end,
                            isForward: columns[3] == "1",
                            band: String(columns[6]))
            byUppercasedName[gene.name.uppercased()] = genes.count
            spans[gene.contig, default: []].append(Span(start: start - 1, end: end, offset: genes.count))
            genes.append(gene)
        }
        byContig = spans.mapValues(IntervalIndex.init)
        sortedNames = byUppercasedName.keys.sorted()
    }

    /// The contig is named as in the Ensembl cache.
    public func genes(overlapping locus: Locus) -> [Gene] {
        byContig[locus.contig]?.overlapping(locus).map { genes[$0.offset] } ?? []
    }

    /// Marks genes that appear in the driver panel.
    ///
    /// The panel is a flat gene list, so this is a second pass over the cache
    /// rather than part of parsing it.
    public func applyDriverPanel(path: String) {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        var classifications: [String: String] = [:]

        let lines = contents.split(separator: "\n")
        guard let header = lines.first else { return }
        let columns = header.split(separator: "\t", omittingEmptySubsequences: false)
        let typeColumn = columns.firstIndex { $0 == "likelihoodType" }

        for line in lines.dropFirst() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard let name = fields.first else { continue }
            var type = ""
            if let typeColumn, fields.indices.contains(typeColumn) { type = String(fields[typeColumn]) }
            classifications[String(name).uppercased()] = type
        }

        drivers = classifications
        for index in genes.indices {
            if let type = classifications[genes[index].name.uppercased()] {
                genes[index].isDriver = true
                genes[index].driverType = type
            }
        }
    }

    public var driverCount: Int { drivers.count }



    /// Positional access, for scans over the whole catalogue.
    public func gene(atIndex index: Int) -> Gene? {
        index >= 0 && index < genes.count ? genes[index] : nil
    }

    public func gene(named name: String) -> Gene? {
        byUppercasedName[name.uppercased()].map { genes[$0] }
    }

    /// Genes whose name starts with `prefix`, shortest first so an exact match
    /// leads. Binary search over the sorted names keeps this cheap per keystroke.
    /// Genes whose names are a typo away from `name`, a letter changed,
    /// added, dropped or two swapped, as TP35 is from TP53: for a name that
    /// matched none, what was likely meant. Driver genes first, then the
    /// likeliest slip, two letters swapped, then one added or dropped, then
    /// one changed: BRCA1 before BRAT1 for BRAC1.
    public func nearestNames(to name: String, limit: Int = 3) -> [String] {
        let needle = Array(name.trimmingCharacters(in: .whitespaces).uppercased())
        guard needle.count >= 3 else { return [] }
        var found: [(name: String, driver: Bool, slip: Int)] = []
        for candidate in sortedNames where abs(candidate.count - needle.count) <= 1 {
            guard let slip = Self.slip(needle, Array(candidate)), let index = byUppercasedName[candidate] else { continue }
            let gene = genes[index]
            found.append((gene.name, drivers[gene.name] != nil, slip))
        }
        return found.sorted { ($0.driver ? 0 : 1, $0.slip, $0.name) < ($1.driver ? 0 : 1, $1.slip, $1.name) }
            .prefix(limit).map(\.name)
    }

    /// How one name is a single slip from another: 0 two letters swapped, 1
    /// one added or dropped, 2 one changed; nil when it is more, or none.
    static func slip(_ a: [Character], _ b: [Character]) -> Int? {
        if a.count == b.count {
            let differ = a.indices.filter { a[$0] != b[$0] }
            if differ.count == 1 { return 2 }
            return differ.count == 2 && differ[1] == differ[0] + 1
                && a[differ[0]] == b[differ[1]] && a[differ[1]] == b[differ[0]] ? 0 : nil
        }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        guard long.count - short.count == 1 else { return nil }
        var i = 0, j = 0, skipped = false
        while i < short.count, j < long.count {
            if short[i] == long[j] {
                i += 1
                j += 1
            } else {
                if skipped { return nil }
                skipped = true
                j += 1
            }
        }
        return 1
    }

    public func suggestions(prefix: String, limit: Int = 8) -> [Gene] {
        let needle = prefix.trimmingCharacters(in: .whitespaces).uppercased()
        guard !needle.isEmpty else { return [] }

        var low = 0
        var high = sortedNames.count
        while low < high {
            let mid = (low + high) / 2
            if sortedNames[mid] < needle { low = mid + 1 } else { high = mid }
        }

        var matches: [Gene] = []
        var slot = low
        while slot < sortedNames.count, sortedNames[slot].hasPrefix(needle), matches.count < limit * 4 {
            if let index = byUppercasedName[sortedNames[slot]] { matches.append(genes[index]) }
            slot += 1
        }
        return Array(matches.sorted { $0.name.count == $1.name.count
                                      ? $0.name < $1.name : $0.name.count < $1.name.count }
                            .prefix(limit))
    }

    /// True when a folder holds an ensembl cache. Locating one is the caller's
    /// job, because where resources live is machine specific.
    public static func isCacheDirectory(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path + "/ensembl_gene_data.csv")
    }
}

/// Distinguishes V37 from V38 by contig length, so the user is never asked.
public enum GenomeBuild: Int, Sendable {
    case v37 = 37
    case v38 = 38

    public static func infer(contigs: [(name: String, length: Int)]) -> GenomeBuild? {
        for (name, length) in contigs {
            let bare = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
            guard bare == "1" else { continue }
            if length == 248_956_422 { return .v38 }
            if length == 249_250_621 { return .v37 }
        }
        return nil
    }

    /// The build's chromosomes and their lengths, named as `like` names its
    /// contig, chr1 or 1: what a tab with no BAM is laid out by.
    public func chromosomes(namedLike like: String) -> [(name: String, length: Int)] {
        let lengths = self == .v38
            ? [248_956_422, 242_193_529, 198_295_559, 190_214_555, 181_538_259, 170_805_979, 159_345_973,
               145_138_636, 138_394_717, 133_797_422, 135_086_622, 133_275_309, 114_364_328, 107_043_718,
               101_991_189, 90_338_345, 83_257_441, 80_373_285, 58_617_616, 64_444_167, 46_709_983,
               50_818_468, 156_040_895, 57_227_415, 16_569]
            : [249_250_621, 243_199_373, 198_022_430, 191_154_276, 180_915_260, 171_115_067, 159_138_663,
               146_364_022, 141_213_431, 135_534_747, 135_006_516, 133_851_895, 115_169_878, 107_349_540,
               102_531_392, 90_354_753, 81_195_210, 78_077_248, 59_128_983, 63_025_520, 48_129_895,
               51_304_566, 155_270_560, 59_373_566, 16_569]
        let chr = like.hasPrefix("chr")
        let names = (1...22).map(String.init) + ["X", "Y", chr ? "M" : "MT"]
        return zip(names, lengths).map { ((chr ? "chr" : "") + $0, $1) }
    }
}
