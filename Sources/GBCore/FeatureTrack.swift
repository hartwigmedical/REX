import Foundation

/// A table read from a TSV or CSV: its columns and its rows, as text, for a
/// track to be made from. Any file whose rows name a place on the genome
/// will do: Esvee's junctions, a fusion list, a BED file.
public struct FeatureTable: Sendable {
    public let path: String
    public let columns: [String]
    public let rows: [[String]]

    public var name: String {
        (String(path.prefix { $0 != "?" }) as NSString).lastPathComponent
    }

    /// A path on this Mac, gs:// with the gcloud login in place, or a signed
    /// https:// URL, plain or gzipped.
    public static func load(_ path: String) throws -> FeatureTable {
        parse(try TextFile.contents(of: path), path: path)
    }

    static func parse(_ text: String, path: String) -> FeatureTable {
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        if isGFF(path) { return gff(text, path: path) }
        let bed = isBed(path)
        func isMetadata(_ line: Substring) -> Bool {
            if line.hasPrefix("##") { return true }
            guard bed else { return false }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let word = trimmed.split(whereSeparator: \.isWhitespace).first
            return trimmed.hasPrefix("#") || word == "track" || word == "browser"
        }
        let first = text.split(whereSeparator: \.isNewline).first { !isMetadata($0) }
        guard let first else { return FeatureTable(path: path, columns: [], rows: []) }
        let delimiter: Character = bed || first.contains("\t") ? "\t" : ","
        let records: [[String]]
        if delimiter == "\t" {
            records = text.split(whereSeparator: \.isNewline).filter { !isMetadata($0) }.map {
                $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            }
        } else {
            records = csvRecords(text)
        }
        guard let top = records.first else { return FeatureTable(path: path, columns: [], rows: []) }
        // A BED file has no header: its second field is already a number.
        let headed = !(top.count > 1 && Int(top[1]) != nil)
        let columns = headed ? top.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
                             : (1...top.count).map { "column \($0)" }
        return FeatureTable(path: path, columns: columns, rows: Array(records.dropFirst(headed ? 1 : 0)))
    }

    /// GFF, GFF3 and GTF: nine columns without a header, counted from 1, the
    /// ninth its attributes, of which the feature's name is kept.
    static func isGFF(_ path: String) -> Bool {
        let name = String(path.prefix { $0 != "?" }).lowercased()
        return [".gff", ".gff3", ".gtf"].contains { name.hasSuffix($0) || name.hasSuffix($0 + ".gz") }
    }

    private static func gff(_ text: String, path: String) -> FeatureTable {
        let rows = text.split(whereSeparator: \.isNewline).compactMap { line -> [String]? in
            guard !line.hasPrefix("#") else { return nil }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 9 else { return nil }
            return Array(fields.prefix(8)) + [gffName(fields[8])]
        }
        return FeatureTable(path: path, columns: ["seqname", "source", "feature", "start", "end", "score", "strand",
                                                  "frame", "name"], rows: rows)
    }

    /// A feature's name from GFF3's Name= or ID=, or GTF's gene_name or
    /// gene_id, else its attributes as written.
    private static func gffName(_ attributes: String) -> String {
        var found: [String: String] = [:]
        for part in attributes.split(separator: ";") {
            let field = part.trimmingCharacters(in: .whitespaces)
            if let equals = field.firstIndex(of: "=") {
                found[String(field[..<equals])] = String(field[field.index(after: equals)...])
            } else if let space = field.firstIndex(of: " ") {
                found[String(field[..<space])] = field[field.index(after: space)...]
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            }
        }
        return ["Name", "gene_name", "gene", "ID", "gene_id", "transcript_id"].lazy.compactMap { found[$0] }.first
            ?? attributes
    }

    static func isBed(_ path: String) -> Bool {
        let name = String(path.prefix { $0 != "?" }).lowercased()
        return name.hasSuffix(".bed") || name.hasSuffix(".bed.gz") || name.hasSuffix(".bed.bgz")
    }

    /// Quotes may contain commas and newlines; doubled quotes represent one
    /// literal quote. TSV stays literal because its fields do not use CSV escaping.
    private static func csvRecords(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var index = text.startIndex
        var recordStart = index
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if character == "\"" {
                if quoted, next < text.endIndex, text[next] == "\"" {
                    field.append("\"")
                    index = text.index(after: next)
                    continue
                } else if quoted || field.isEmpty {
                    quoted.toggle()
                } else {
                    field.append(character)
                }
            } else if !quoted && character == "," {
                row.append(field)
                field = ""
            } else if !quoted && character.isNewline {
                if index != recordStart && !text[recordStart..<index].hasPrefix("##") {
                    records.append(row + [field])
                }
                row = []
                field = ""
                recordStart = next
            } else {
                field.append(character)
            }
            index = next
        }
        if recordStart != text.endIndex && !text[recordStart...].hasPrefix("##") {
            records.append(row + [field])
        }
        return records
    }

}

/// Which of a table's columns place a row on the genome and which labels it,
/// as a pivot table picks its rows and values.
public struct FeatureLayout: Sendable, Equatable {
    public var contig: Int
    public var start: Int
    /// None for a point, as a junction is.
    public var end: Int?
    public var label: Int?
    /// As BED counts, from 0 with the end left out, rather than as SAM and VCF
    /// do, from 1 with it included.
    public var zeroBased: Bool

    public init(contig: Int, start: Int, end: Int? = nil, label: Int? = nil, zeroBased: Bool = false) {
        self.contig = contig
        self.start = start
        self.end = end
        self.label = label
        self.zeroBased = zeroBased
    }

    /// A first guess from the names columns usually go by, or the first
    /// three columns of a file without a header, as BED is.
    public static func guess(for table: FeatureTable) -> FeatureLayout? {
        let names = table.columns.map { $0.lowercased() }
        func first(_ wanted: [String]) -> Int? { wanted.lazy.compactMap { names.firstIndex(of: $0) }.first }
        if table.columns.first == "column 1", table.columns.count >= 3 {
            return FeatureLayout(contig: 0, start: 1, end: 2, label: table.columns.count > 3 ? 3 : nil, zeroBased: true)
        }
        // A seg file's loc.start and a MAF's Start_Position too.
        guard let contig = first(["chromosome", "chrom", "chr", "contig", "seqname", "chromosomeup", "chrup"]),
              let start = first(["position", "pos", "start", "chromstart", "positionup", "posup", "startup",
                                 "loc.start", "start_position"]) else {
            return nil
        }
        return FeatureLayout(contig: contig, start: start,
                             end: first(["end", "chromend", "stop", "endup", "loc.end", "end_position"]),
                             // A junction file has no name, so which way it faces; a seg file its mean, before
                             // its ID, which names a sample.
                             label: first(["name", "gene", "genename", "gene_name", "hugo_symbol", "fusionname",
                                           "seg.mean", "type", "id", "orientation"]),
                             zeroBased: FeatureTable.isBed(table.path))
    }
}

/// A table laid out on the genome by a layout: what a feature track draws.
public final class FeatureTrack: @unchecked Sendable {
    public struct Feature: Sendable, Hashable, Identifiable {
        /// The row it came from.
        public let id: Int
        public let contig: String
        /// 0-based, the end left out.
        public let start: Int
        public let end: Int
        public let label: String
        public let isPoint: Bool
    }

    public let table: FeatureTable
    public let layout: FeatureLayout
    public let name: String
    /// Rows whose place could not be read, as a header repeated mid-file.
    public let skipped: Int
    /// By contig, chr set aside so either naming finds them, sorted by start.
    private let byContig: [String: [Feature]]
    private let longest: [String: Int]

    public var count: Int { byContig.values.reduce(0) { $0 + $1.count } }
    public var contigs: [(name: String, length: Int)] {
        byContig.values.compactMap { features in
            features.first.map { ($0.contig, features.reduce(0) { max($0, $1.end) }) }
        }.sorted { $0.0 < $1.0 }
    }
    /// The first feature in the file, where a view of the track alone opens.
    public let first: Feature?

    public init(table: FeatureTable, layout: FeatureLayout, name: String? = nil) {
        self.table = table
        self.layout = layout
        self.name = name ?? table.name
        var features: [Feature] = []
        var skipped = 0
        for (row, fields) in table.rows.enumerated() {
            func field(_ column: Int?) -> String? {
                column.flatMap { fields.indices.contains($0) ? fields[$0].trimmingCharacters(in: .whitespaces) : nil }
            }
            guard let contig = field(layout.contig), !contig.isEmpty,
                  let first = field(layout.start).flatMap({ Int($0.replacingOccurrences(of: ",", with: "")) }) else {
                skipped += 1
                continue
            }
            let last = field(layout.end).flatMap { Int($0.replacingOccurrences(of: ",", with: "")) }
            // Validate before subtracting or extending a coordinate: an
            // arbitrary table can contain Int.min or Int.max as well as
            // positions before the beginning of a contig.
            guard first >= (layout.zeroBased ? 0 : 1),
                  !layout.zeroBased || first < Int.max,
                  last.map({ $0 >= (layout.zeroBased ? 0 : 1) }) ?? true else {
                skipped += 1
                continue
            }
            // An inclusive end counted from 1 and an exclusive one from 0 are
            // the same number; only a start moves.
            let start = layout.zeroBased ? first : first - 1
            let end = last ?? start + 1
            features.append(Feature(id: row, contig: contig, start: min(start, end - 1), end: max(end, start + 1),
                                    label: field(layout.label) ?? "", isPoint: last == nil))
        }
        self.skipped = skipped
        first = features.first
        let grouped = Dictionary(grouping: features) { Self.key($0.contig) }
        byContig = grouped.mapValues { $0.sorted { $0.start < $1.start } }
        longest = grouped.mapValues { $0.reduce(0) { max($0, $1.end - $1.start) } }
    }

    private static func key(_ contig: String) -> String {
        let bare = contig.lowercased().hasPrefix("chr") ? String(contig.dropFirst(3)) : contig
        return bare == "M" || bare == "MT" ? "MT" : bare
    }

    /// Features overlapping a locus, whichever way the file names the contig.
    public func features(in locus: Locus) -> [Feature] {
        let key = Self.key(locus.contig)
        guard let sorted = byContig[key] else { return [] }
        // A range can start well before the window, so the search goes back
        // by the longest one on the contig.
        let from = locus.start - (longest[key] ?? 0)
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle].start < from { low = middle + 1 } else { high = middle }
        }
        return sorted[low...].prefix { $0.start < locus.end }.filter { $0.end > locus.start }
    }

    /// Every value of a feature's row, by column.
    public func values(of feature: Feature) -> [(column: String, value: String)] {
        guard table.rows.indices.contains(feature.id) else { return [] }
        let row = table.rows[feature.id]
        return table.columns.enumerated().map { ($0.element, row.indices.contains($0.offset) ? row[$0.offset] : "") }
    }
}
