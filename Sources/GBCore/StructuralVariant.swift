import Foundation
import CHTSlib

/// A structural variant as an SV caller's VCF has it: its two breakends joined
/// from the records that name each other as mates, or one alone for a single
/// breakend. Read from the VCF's text, so any caller that writes SVTYPE and
/// MATEID, bracket notation, or an ALT with END or SVLEN reads the same way:
/// Esvee, GRIDSS or Manta.
public struct StructuralVariant: Sendable, Hashable {
    public enum Kind: String, Sendable, CaseIterable {
        case deletion = "DEL", duplication = "DUP", inversion = "INV", insertion = "INS", copyNumber = "CNV"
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

        @MainActor public var place: String { place(from: Coordinates.base) }

        public func place(from base: CoordinateBase) -> String { base.place(contig, position) }
    }

    /// Its SVID, or its record's ID: `.` when the VCF gives it none, so no
    /// two events can be told apart by it alone.
    public let id: String
    public let kind: Kind
    public let start: Breakend
    /// None for a single breakend.
    public let end: Breakend?
    /// None when its record gives no QUAL.
    public let quality: Double?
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

    @MainActor public var label: String { label(from: Coordinates.base) }

    public func label(from base: CoordinateBase) -> String {
        switch kind {
        case .translocation: "BND \(end?.place(from: base) ?? "")"
        case .single: "SGL"
        default: length.map { "\(kind.rawValue) \(Coordinates.grouped($0)) bp" } ?? kind.rawValue
        }
    }

    /// Whether a search names it: a type, a chromosome, a place within a
    /// kilobase of chr:position, or one in chr:start-end, counted from `base`.
    public func matches(_ text: String, base: CoordinateBase = .one) -> Bool {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        if query.uppercased() == kind.rawValue { return true }
        let ends = [start] + (end.map { [$0] } ?? [])
        let parts = query.lowercased().replacingOccurrences(of: ",", with: "").split(separator: ":", maxSplits: 1)
        // A lone comma or colon, on the way to a place, names nothing yet.
        guard let named = parts.first else { return true }
        let chromosome = named.hasPrefix("chr") ? String(named.dropFirst(3)) : String(named)
        let here = ends.filter { ($0.contig.lowercased().hasPrefix("chr") ? String($0.contig.dropFirst(3)) : $0.contig).lowercased() == chromosome }
        guard parts.count == 2 else { return !here.isEmpty }
        let bounds = parts[1].split(separator: "-").compactMap { Int($0) }
        guard let first = bounds.first else { return false }
        let (low, high) = bounds.count == 2 ? (first, bounds[1]) : (first &- 1_000, first &+ 1_000)
        return here.map { $0.position - 1 + base.offset }.contains { low <= $0 && $0 <= high }
    }
}

/// The structural variants in a VCF.
public enum StructuralVariantFile {
    /// Whether a VCF's header declares SVTYPE, which is what an SV caller writes.
    public static func isStructural(header: UnsafeMutablePointer<bcf_hdr_t>) -> Bool {
        bcf_hdr_id2int(header, BCF_DT_ID, "SVTYPE") >= 0
    }

    /// One VCF line, as far as a call needs it.
    struct Record {
        let contig: String
        let position: Int
        let id: String
        let reference: String
        let alternate: String
        let quality: Double?
        let filter: String
        /// Its INFO, only when it is a structural variant's.
        fileprivate let fields: [StructuralVariant.Field]
        fileprivate let info: [String: String]
        /// Its SVTYPE, or its ALT's symbol, without the detail some callers
        /// add, as in DUP:TANDEM.
        fileprivate let type: String

        /// Whether it is a structural variant: it has an SVTYPE, or an ALT in
        /// the notation of one. VarDict and TNscope declare SVTYPE and write
        /// small calls without it, each of which showed as a single breakend.
        let isStructural: Bool

        init?(_ line: String) {
            let columns = line.utf8.split(separator: UInt8(ascii: "\t"), maxSplits: 8, omittingEmptySubsequences: false)
                .map { Substring($0) }
            guard columns.count >= 8, let position = number(columns[1]) else { return nil }
            contig = String(columns[0])
            self.position = position
            id = String(columns[2])
            reference = String(columns[3])
            alternate = String(columns[4])
            quality = Double(columns[5]).flatMap { $0.isNaN ? nil : $0 }
            filter = String(columns[6])

            let entries = columns[7].utf8.split(separator: UInt8(ascii: ";"))
            isStructural = entries.contains { $0.starts(with: "SVTYPE=".utf8) } || isNotation(alternate)
            guard isStructural else {
                (fields, info, type) = ([], [:], "")
                return
            }
            fields = entries.compactMap { entry in
                let pair = entry.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
                    .map { String(Substring($0)) }
                return pair[0].isEmpty || pair[0] == "." ? nil : .init(key: pair[0], value: pair.count == 2 ? pair[1] : "")
            }
            info = Dictionary(fields.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
            let named = info["SVTYPE"] ?? (alternate.hasPrefix("<") ? String(alternate.dropFirst()) : "")
            type = String(named.prefix { $0 != ":" && $0 != ">" })
        }
    }

    /// Whether an ALT is written as a structural variant's: a symbol, a
    /// breakend's brackets, or a single breakend's dot.
    private static func isNotation(_ alternate: String) -> Bool {
        if alternate.hasPrefix("<") { return alternate != "<*>" && alternate != "<NON_REF>" }
        return alternate.contains { $0 == "[" || $0 == "]" }
            || alternate.count > 1 && (alternate.hasPrefix(".") || alternate.hasSuffix("."))
    }

    /// A place or a length as written, when a genome could hold it: one near
    /// the largest number there is would overflow where it is added to.
    private static func number(_ text: some StringProtocol) -> Int? {
        Int(text).flatMap { $0.magnitude < 1 << 40 ? $0 : nil }
    }

    /// The events the records make, two that are each other's mates as one.
    static func joined(_ records: [Record]) -> [StructuralVariant] {
        let byId = Dictionary(records.indices.filter { records[$0].id != "." }.map { (records[$0].id, $0) },
                              uniquingKeysWith: { first, _ in first })
        // The records by where each lies and faces, for those with no MATEID.
        lazy var byBreakend = Dictionary(grouping: records.indices) { breakend(of: records[$0]) }
        var used = [Bool](repeating: false, count: records.count)
        var variants: [StructuralVariant] = []
        for index in records.indices where !used[index] {
            used[index] = true
            let record = records[index], start = breakend(of: record)
            var end: StructuralVariant.Breakend?
            if let mate = record.info["MATEID"].flatMap({ byId[$0] }), !used[mate] {
                used[mate] = true
                end = breakend(of: records[mate])
            } else if let partner = partner(in: record.alternate) {
                // Its ALT names its other end whether or not a record of that
                // end's own is here, to be joined when it names this one back.
                end = partner
                if let mate = byBreakend[partner]?.first(where: {
                    !used[$0] && self.partner(in: records[$0].alternate) == start
                }) { used[mate] = true }
            } else {
                end = farEnd(of: record)
            }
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
        let duplicates = record.type == "DUP" && partner(in: alternate) == nil
        return StructuralVariant.Breakend(contig: record.contig, position: record.position,
                                          orientation: written ?? (startsOpen || duplicates ? -1 : 1))
    }

    /// The other end a breakend's ALT names: `[p[` runs on from it to the
    /// right, `]p]` up to it from the left.
    private static func partner(in alternate: String) -> StructuralVariant.Breakend? {
        guard let open = alternate.firstIndex(where: { $0 == "[" || $0 == "]" }) else { return nil }
        let place = alternate[alternate.index(after: open)...].prefix { $0 != alternate[open] }
        // An HLA contig's name has colons of its own.
        guard let colon = place.lastIndex(of: ":"), let position = number(place[place.index(after: colon)...]) else { return nil }
        return StructuralVariant.Breakend(contig: String(place[..<colon]), position: position,
                                          orientation: alternate[open] == "[" ? -1 : 1)
    }

    /// The other end of an event on one contig that names no mate: its END,
    /// or as far on as its SVLEN, or as its REF for a deletion written out.
    private static func farEnd(of record: Record) -> StructuralVariant.Breakend? {
        guard record.alternate.hasPrefix("<") || ["DEL", "DUP", "INV"].contains(record.type) else { return nil }
        // What an insertion adds takes up none of the contig.
        let length = record.type == "INS" ? nil : record.info["SVLEN"].flatMap { number($0) }.map(abs)
            ?? (record.type == "DEL" && record.reference.count > 1 ? record.reference.count - 1 : nil)
        guard let position = record.info["END"].flatMap({ number($0) }) ?? length.map({ record.position + $0 }) else {
            return nil
        }
        return StructuralVariant.Breakend(contig: record.contig, position: position,
                                          orientation: record.type == "DUP" || record.type == "INV" ? 1 : -1)
    }

    /// The caller's own type, or, for a pair it calls BND, the one its ends make.
    private static func kind(of record: Record, start: StructuralVariant.Breakend,
                             end: StructuralVariant.Breakend?) -> StructuralVariant.Kind {
        if record.type != "BND", let named = StructuralVariant.Kind(rawValue: record.type) { return named }
        // A count of copies as a symbol, <CN0> or <CN3>, with no SVTYPE.
        if record.type.hasPrefix("CN") { return .copyNumber }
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
