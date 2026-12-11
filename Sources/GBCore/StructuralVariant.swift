import Foundation
import CHTSlib

/// A structural variant as an SV caller's VCF has it: its two breakends joined
/// from the records that name each other as mates, or one alone for a single
/// breakend. Read from the VCF's text, so any caller that writes SVTYPE and
/// MATEID, bracket notation, or a symbolic ALT with END reads the same way:
/// Esvee, GRIDSS or Manta.
public struct StructuralVariant: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable, CaseIterable {
        case deletion = "DEL", duplication = "DUP", inversion = "INV", insertion = "INS"
        case translocation = "BND", single = "SGL"
    }

    /// One end of the variant.
    public struct Breakend: Sendable, Hashable {
        public let contig: String
        /// As the VCF writes it, 1-based.
        public let position: Int
        /// 1 when the sequence kept runs up to the junction from the left, -1
        /// when it runs on from it to the right.
        public let orientation: Int

        /// The junction as an edge between bases, 0-based: after the base for
        /// orientation 1, before it for -1.
        public var edge: Int { orientation == 1 ? position : position - 1 }

        public var place: String { "\(contig):\(Coordinates.grouped(position))" }
    }

    public let id: String
    public let kind: Kind
    public let start: Breakend
    /// None for a single breakend.
    public let end: Breakend?
    public let quality: Double
    public let filter: String
    /// Bases identical either side of the junction, when the caller says.
    public let homology: String
    /// Bases the junction adds that neither side has.
    public let inserted: String
    /// Fragments supporting it, when the caller says.
    public let support: Int?

    /// One INFO field, as the VCF writes it.
    public struct Field: Sendable, Hashable {
        public let key: String
        public let value: String
    }

    /// Its record's INFO in the VCF's order, so a card can show whatever the
    /// caller wrote, not only the fields REX reads.
    public var fields: [Field] = []

    /// A field's value by its key, when the record has it.
    public func field(_ key: String) -> String? { fields.first { $0.key == key }?.value }

    public var isPass: Bool { filter == "PASS" || filter == "." }

    /// Bases from one end to the other on one contig, or what an insertion adds.
    public var length: Int? {
        if kind == .insertion { return inserted.isEmpty ? nil : inserted.count }
        guard let end, end.contig == start.contig else { return nil }
        return end.position - start.position
    }

    public var label: String {
        switch kind {
        case .translocation: "BND \(end?.place ?? "")"
        case .single: "SGL"
        default: length.map { "\(kind.rawValue) \(Coordinates.grouped($0)) bp" } ?? kind.rawValue
        }
    }

    /// Whether a search names it: a type, a chromosome, a place within a
    /// kilobase of chr:position, or one in chr:start-end.
    public func matches(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        if query.uppercased() == kind.rawValue { return true }
        let ends = [start] + (end.map { [$0] } ?? [])
        let parts = query.lowercased().replacingOccurrences(of: ",", with: "").split(separator: ":", maxSplits: 1)
        let chromosome = parts[0].hasPrefix("chr") ? String(parts[0].dropFirst(3)) : String(parts[0])
        let here = ends.filter { ($0.contig.lowercased().hasPrefix("chr") ? String($0.contig.dropFirst(3)) : $0.contig).lowercased() == chromosome }
        guard parts.count == 2 else { return !here.isEmpty }
        let bounds = parts[1].split(separator: "-").compactMap { Int($0) }
        guard let first = bounds.first else { return false }
        let (low, high) = bounds.count == 2 ? (first, bounds[1]) : (first - 1_000, first + 1_000)
        return here.contains { low <= $0.position && $0.position <= high }
    }
}

/// The structural variants in a VCF.
public enum StructuralVariantFile {
    /// Whether a VCF's header declares SVTYPE, which is what an SV caller writes.
    public static func isStructural(header: UnsafeMutablePointer<bcf_hdr_t>) -> Bool {
        bcf_hdr_id2int(header, BCF_DT_ID, "SVTYPE") >= 0
    }

    public static func load(_ path: String) throws -> [StructuralVariant] {
        parse(try TextFile.contents(of: path))
    }

    /// One VCF line, as far as an SV needs it.
    private struct Record {
        let id: String
        let contig: String
        let position: Int
        let reference: String
        let alternate: String
        let quality: Double
        let filter: String
        let info: [String: String]
        let fields: [StructuralVariant.Field]
    }

    static func parse(_ text: String) -> [StructuralVariant] {
        var records: [Record] = []
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count >= 8, let position = Int(fields[1]) else { continue }
            var info: [String: String] = [:]
            var ordered: [StructuralVariant.Field] = []
            for entry in fields[7].split(separator: ";") {
                let pair = entry.split(separator: "=", maxSplits: 1)
                let key = String(pair[0]), value = pair.count == 2 ? String(pair[1]) : ""
                info[key] = value
                ordered.append(StructuralVariant.Field(key: key, value: value))
            }
            records.append(Record(id: String(fields[2]), contig: String(fields[0]), position: position,
                                  reference: String(fields[3]), alternate: String(fields[4]),
                                  quality: Double(fields[5]) ?? 0, filter: String(fields[6]), info: info,
                                  fields: ordered))
        }

        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var joined = Set<String>()
        var variants: [StructuralVariant] = []
        for record in records where !joined.contains(record.id) {
            let start = breakend(of: record)
            var end: StructuralVariant.Breakend?
            if let mateId = record.info["MATEID"], let mate = byId[mateId], mate.id != record.id {
                end = breakend(of: mate)
                joined.insert(mate.id)
            } else if let endPosition = record.info["END"].flatMap({ Int($0) }), record.alternate.hasPrefix("<") {
                // A symbolic ALT names its other end in END.
                let type = record.info["SVTYPE"] ?? ""
                end = StructuralVariant.Breakend(contig: record.contig, position: endPosition,
                                                 orientation: type == "DUP" ? 1 : type == "INV" ? 1 : -1)
            }
            joined.insert(record.id)
            variants.append(StructuralVariant(
                id: record.info["SVID"] ?? record.id, kind: kind(of: record, start: start, end: end),
                start: start, end: end, quality: record.quality, filter: record.filter,
                homology: record.info["HOMSEQ"] ?? "", inserted: inserted(in: record, orientation: start.orientation),
                support: record.info["VF"].flatMap { Int($0) }, fields: record.fields))
        }
        return variants
    }

    /// Where a record's junction is and which way it faces: BEOR when the
    /// caller writes it, else the ALT's shape. `t[p[`, `t]p]` and `t.` keep
    /// the sequence up to the junction; `]p]t`, `[p[t` and `.t` keep it from
    /// the junction on.
    private static func breakend(of record: Record) -> StructuralVariant.Breakend {
        let alternate = record.alternate
        let startsOpen = alternate.hasPrefix("[") || alternate.hasPrefix("]") || alternate.hasPrefix(".")
        let written = record.info["BEOR"].flatMap { Int($0) }
        let orientation = written ?? (record.info["SVTYPE"] == "DUP" && alternate.hasPrefix("<") ? -1 : startsOpen ? -1 : 1)
        return StructuralVariant.Breakend(contig: record.contig, position: record.position, orientation: orientation)
    }

    /// The caller's own type, or, for a pair it calls BND, the one its ends make.
    private static func kind(of record: Record, start: StructuralVariant.Breakend,
                             end: StructuralVariant.Breakend?) -> StructuralVariant.Kind {
        if let type = record.info["SVTYPE"], type != "BND", let named = StructuralVariant.Kind(rawValue: type) {
            return named
        }
        guard let end else { return .single }
        if end.contig != start.contig { return .translocation }
        if end.orientation == start.orientation { return .inversion }
        let (low, high) = start.position <= end.position ? (start, end) : (end, start)
        return low.orientation == 1 && high.orientation == -1 ? .deletion : .duplication
    }

    /// What the ALT adds beside the reference base: before a bracket that
    /// follows the bases, after one that leads them.
    private static func inserted(in record: Record, orientation: Int) -> String {
        let alternate = record.alternate
        guard !alternate.hasPrefix("<") else { return "" }
        let bases = alternate.split(whereSeparator: { $0 == "[" || $0 == "]" }).map(String.init)
            .filter { !$0.contains(":") }.joined().replacingOccurrences(of: ".", with: "")
        guard bases.count > record.reference.count else { return "" }
        return orientation == 1 ? String(bases.dropFirst(record.reference.count))
                                : String(bases.dropLast(record.reference.count))
    }
}
