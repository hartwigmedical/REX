import Foundation

/// A build's chromosome bands, as IGV's chromosome bar draws them: from a
/// UCSC cytoBand table, chrom, start, end, name and Giemsa stain, with or
/// without its header, as hmftools carries it for 37 and 38.
public enum Cytobands {
    public struct Band: Sendable, Equatable {
        /// Counted from 0, the end not in the band.
        public let start: Int
        public let end: Int
        /// As p36.33 or q21.1.
        public let name: String
        public let stain: Stain
    }

    /// How a band stains: a darkness from 0 to 1 for G bands, gneg 0, and the
    /// centromere, variable regions and stalks apart, as each draws its own.
    public enum Stain: Sendable, Equatable {
        case band(Double)
        case centromere
        case variable
        case stalk
    }

    /// Bands by chromosome, as the table names them, each chromosome's in
    /// order. A gpos band's darkness is its number over the table's darkest,
    /// gpos100 in UCSC's tables and gpos31 in hmftools'.
    public static func parse(_ text: String) -> [String: [Band]] {
        var rows: [(contig: String, start: Int, end: Int, name: String, stain: String)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 5, let start = Int(fields[1]), let end = Int(fields[2]), end > start else { continue }
            rows.append((String(fields[0]), start, end, String(fields[3]), String(fields[4]).lowercased()))
        }
        let darkest = rows.compactMap { Self.number(inPositive: $0.stain) }.max() ?? 100
        var bands: [String: [Band]] = [:]
        for row in rows {
            let stain: Stain
            switch row.stain {
            case "acen": stain = .centromere
            case "gvar": stain = .variable
            case "stalk": stain = .stalk
            default: stain = .band(Self.number(inPositive: row.stain).map { min(1, $0 / darkest) } ?? 0)
            }
            bands[row.contig, default: []].append(Band(start: row.start, end: row.end, name: row.name, stain: stain))
        }
        return bands.mapValues { $0.sorted { $0.start < $1.start } }
    }

    public static func load(path: String) throws -> [String: [Band]] {
        parse(try String(contentsOfFile: path, encoding: .utf8))
    }

    /// The bands of a contig however a BAM spells it, chr17 or 17.
    public static func bands(of contig: String, in table: [String: [Band]]) -> [Band]? {
        ContigNames.spellings(of: contig).lazy.compactMap { table[$0] }.first
    }

    /// The band a position, counted from 0, falls in.
    public static func band(at position: Int, in bands: [Band]) -> Band? {
        bands.first { $0.start <= position && position < $0.end }
    }

    private static func number(inPositive stain: String) -> Double? {
        stain.hasPrefix("gpos") ? Double(stain.dropFirst(4)) : nil
    }
}
