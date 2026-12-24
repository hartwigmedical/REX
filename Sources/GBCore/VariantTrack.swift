import Foundation
import CHTSlib

/// One ALT of a VCF's record, reduced to what a barebones track needs to draw.
public struct Variant: Sendable, Hashable {
    public enum Kind: String, Sendable {
        case snv = "SNV"
        case insertion = "INS"
        case deletion = "DEL"
        case duplication = "DUP"
        case inversion = "INV"
        case copyNumber = "CNV"
        case breakend = "BND"
        case other = "OTHER"

        /// Drawn as a span rather than a point.
        public var isInterval: Bool {
            self == .deletion || self == .duplication || self == .inversion || self == .copyNumber
        }
    }

    public let contig: String
    /// 0 based start.
    public let start: Int
    public let end: Int
    /// The ID its record has, `.` for none.
    public let name: String
    public let reference: String
    public let alternate: String
    public let kind: Kind
    /// None when its record gives no QUAL.
    public let quality: Double?
    /// Every filter its record names, as the VCF writes them.
    public let filter: String
    /// A breakend's partner, as the brackets of its ALT write it.
    let mate: String?
    /// The event this is drawn for, in a structural variant caller's VCF.
    public var structural: StructuralVariant?

    public var isPass: Bool { filter == "PASS" || filter == "." || filter.isEmpty }

    /// Where a breakend's partner lies, as chr:position.
    @MainActor public var partner: String? { partner(from: Coordinates.base) }

    public func partner(from base: CoordinateBase) -> String? {
        mate.map { written in Locus.base(written).map { base.place($0.contig, $0.end) } ?? written }
    }

    @MainActor public var label: String { label(from: Coordinates.base) }

    public func label(from base: CoordinateBase) -> String {
        if let structural { return structural.label(from: base) }
        return switch kind {
        case .snv: "\(reference)>\(alternate)"
        case .breakend: partner(from: base).map { "BND \($0)" } ?? "BND"
        default: length.map { "\(kind.rawValue) \(Coordinates.grouped($0)) bp" } ?? kind.rawValue
        }
    }

    /// Bases it adds, takes away or spans: none for a symbol whose record does
    /// not say. The base before it, which a VCF has it start on, is not one.
    public var length: Int? {
        if let structural { return structural.length }
        if alternate.hasPrefix("<") { return end - start > 1 ? end - start - 1 : nil }
        return kind == .insertion || kind == .deletion ? abs(alternate.count - reference.count) : end - start
    }

    /// Where its mark starts: past the base before it, for one with a length.
    public var firstBase: Int { structural == nil && kind.isInterval ? start + 1 : start }

    /// A QUAL as a card says it: without its decimals, or in powers of ten
    /// when no whole number holds it.
    public static func label(quality: Double?) -> String {
        quality.map { "QUAL " + whole($0) } ?? "No QUAL"
    }

    /// A QUAL without its decimals, as the SV table has it.
    public static func whole(_ quality: Double) -> String {
        Int(exactly: quality.rounded(.towardZero)).map(String.init) ?? String(format: "%.3g", quality)
    }
}

/// Reads variants for a locus from a VCF or BCF.
///
/// Deliberately small: positions, sizes, types and filter status. Genotypes and
/// per sample fields are out of scope.
public final class VariantTrack: @unchecked Sendable {

    public let path: String
    public let name: String
    public let contigs: [(name: String, length: Int)]
    public let first: Variant?
    /// Its calls that are no structural variant's, one for each ALT.
    public let callCount: Int
    /// How many records were read before one that could not be, which leaves
    /// out the rest: nil when the whole file was read.
    public let damagedAfter: Int?
    /// An SV caller's events, its mates joined, when the file is one's.
    public let structuralVariants: [StructuralVariant]
    /// Those events as they are drawn, by contig.
    private let events: [String: IntervalIndex<Variant>]
    private let calls: [String: IntervalIndex<Call>]
    /// The calls' IDs and alleles, one after another.
    private let letters: [UInt8]
    /// What the calls' records have under FILTER, each once.
    private let filters: [String]

    /// A track's name: its file's, without a signed URL's query, which is a
    /// credential. Taken whole, it went to the status line and the log.
    static func name(of path: String) -> String {
        (String(path.prefix { $0 != "?" }) as NSString).lastPathComponent
    }

    public init(path: String) throws {
        self.path = path
        name = Self.name(of: path)

        guard let file = hts_open(path, "r") else { throw HtsError.openFailed(path) }
        defer { hts_close(file) }
        hts_set_threads(file, 4)
        guard let header = bcf_hdr_read(file) else { throw HtsError.headerFailed(path) }
        defer { bcf_hdr_destroy(header) }

        // Read whole, index or not: an indexed file used to show nothing,
        // since only a file without one was ever read.
        var read = Calls()
        var records: [StructuralVariantFile.Record] = []
        damagedAfter = StructuralVariantFile.isStructural(header: header)
            ? Self.readLines(of: file, header: header) { line in
                guard let record = StructuralVariantFile.Record(line) else { return }
                if record.isStructural { records.append(record) } else { read.add(record) }
            }
            : Self.readCalls(of: file, header: header, into: &read)

        structuralVariants = StructuralVariantFile.joined(records)
        let drawn = structuralVariants.flatMap(Variant.drawn)
        events = Dictionary(grouping: drawn, by: \.contig).mapValues(IntervalIndex.init)
        (letters, filters, callCount) = (read.letters, read.filters, read.count)
        calls = read.byContig.mapValues(IntervalIndex.init)
        first = drawn.first
            ?? read.first.map { [letters, filters] in Self.variant($0.call, on: $0.contig, letters: letters, filters: filters) }

        var lengths = events.mapValues { $0.maxEnd }.merging(calls.mapValues { $0.maxEnd }, uniquingKeysWith: max)
        for id in 0..<gb_bcf_contig_count(header) {
            guard let name = gb_bcf_contig(header, id),
                  let length = Int(exactly: gb_bcf_contig_length(header, id)), length > 0 else { continue }
            let contig = String(cString: name)
            lengths[contig] = max(lengths[contig] ?? 0, length)
        }
        contigs = lengths.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }

    /// Variants overlapping a locus.
    public func variants(in locus: Locus) -> [Variant] {
        for name in ContigNames.spellings(of: locus.contig) where events[name] != nil || calls[name] != nil {
            return (events[name]?.overlapping(locus) ?? [])
                + (calls[name]?.overlapping(locus) ?? []).map { Self.variant($0, on: name, letters: letters, filters: filters) }
        }
        return []
    }

    // MARK: - Reading

    /// One ALT of one record as it is kept: a whole genome's few million as
    /// `Variant`s, each with strings of its own and room for an SV, took
    /// gigabytes.
    private struct Call: TrackInterval {
        let start: Int
        let end: Int
        /// Where its ID, REF and ALT start in `letters`, and each one's length.
        let letters: Int
        let name: Int32
        let reference: Int32
        let alternate: Int32
        /// Not a number when the record gives no QUAL.
        let quality: Float
        /// Its place in `filters`.
        let filter: Int32
        let kind: Variant.Kind
    }

    /// The calls as they are read.
    private struct Calls {
        var byContig: [String: [Call]] = [:]
        var letters: [UInt8] = []
        var filters: [String] = []
        var first: (contig: String, call: Call)?
        var count = 0
        private var numbers: [String: Int32] = [:]

        /// An ALT that is no call of its own: one saying another call's
        /// deletion spans this base, or a gVCF's any other allele, which is
        /// all its stretches with no variant have.
        private static let marks: Set<String> = ["*", "<*>", "<NON_REF>"]

        /// Adds a record's calls, one for each ALT. A record with none, a
        /// site called as the reference, is one with an empty ALT.
        mutating func add(contig: String, start: Int, end: Int, name: String, reference: String, alternates: [String],
                          quality: Float, filter: String) {
            let called = alternates.isEmpty ? [""] : alternates.filter { !Self.marks.contains($0) }
            guard !called.isEmpty else { return }
            let number = numbers[filter] ?? Int32(filters.count)
            if Int(number) == filters.count {
                numbers[filter] = number
                filters.append(filter)
            }
            for alternate in called {
                let (kind, callEnd, _) = classify(reference: reference, alternate: alternate, start: start, recordEnd: end)
                let call = Call(start: start, end: callEnd, letters: letters.count, name: Int32(name.utf8.count),
                                reference: Int32(reference.utf8.count), alternate: Int32(alternate.utf8.count),
                                quality: quality, filter: number, kind: kind)
                letters.append(contentsOf: name.utf8)
                letters.append(contentsOf: reference.utf8)
                letters.append(contentsOf: alternate.utf8)
                byContig[contig, default: []].append(call)
                if first == nil { first = (contig, call) }
                count += 1
            }
        }

        /// One read as text, among an SV caller's.
        mutating func add(_ record: StructuralVariantFile.Record) {
            let start = record.position - 1
            add(contig: record.contig, start: start, end: start + max(1, record.reference.count), name: record.id,
                reference: record.reference,
                alternates: record.alternate == "." ? [] : record.alternate.split(separator: ",").map(String.init),
                quality: record.quality.map(Float.init) ?? .nan, filter: record.filter)
        }
    }

    /// Reads an ordinary VCF or BCF, and says how many records it had read
    /// when one would not be read.
    private static func readCalls(of file: UnsafeMutablePointer<htsFile>, header: UnsafeMutablePointer<bcf_hdr_t>,
                                  into calls: inout Calls) -> Int? {
        guard let record = bcf_init() else { return nil }
        defer { bcf_destroy(record) }
        // INFO is worked out only where an ALT can be a symbol, as <DEL> is,
        // whose END or SVLEN is its length, and the samples never are.
        let symbols = (["DEL", "DUP", "INV", "CNV"] as [String]).contains {
            bcf_hdr_get_hrec(header, BCF_HL_STR, "ID", $0, "ALT") != nil
        }
        record.pointee.max_unpack = symbols ? BCF_UN_INFO : BCF_UN_FLT

        var records = 0
        while true {
            let status = bcf_read(file, header, record)
            // -1 is the file's end, and anything below it a record that would not be read.
            guard status == 0 else { return status < -1 ? records : nil }
            records += 1
            bcf_unpack(record, BCF_UN_FLT)
            guard let contig = gb_bcf_contig(header, record.pointee.rid),
                  record.pointee.n_allele > 0, let alleles = record.pointee.d.allele else { continue }
            let written = (0..<Int(record.pointee.n_allele)).map { alleles[$0].map { String(cString: $0) } ?? "" }
            let start = Int(record.pointee.pos)
            calls.add(contig: String(cString: contig), start: start, end: start + max(1, Int(record.pointee.rlen)),
                      name: record.pointee.d.id.map { String(cString: $0) } ?? ".", reference: written[0],
                      alternates: Array(written.dropFirst()), quality: record.pointee.qual,
                      filter: filter(of: record, header: header))
        }
    }

    /// What a record has under FILTER: every filter it names, PASS among
    /// them, or `.` when none was applied.
    private static func filter(of record: UnsafeMutablePointer<bcf1_t>,
                               header: UnsafeMutablePointer<bcf_hdr_t>) -> String {
        guard record.pointee.d.n_flt > 0, let named = record.pointee.d.flt else { return "." }
        return (0..<Int(record.pointee.d.n_flt)).compactMap { gb_bcf_filter_name(header, named[$0]).map { String(cString: $0) } }
            .joined(separator: ";")
    }

    /// Hands over an SV caller's records as the lines its VCF has, a BCF's
    /// written out as one's, and says how many it had read when one would not be.
    private static func readLines(of file: UnsafeMutablePointer<htsFile>, header: UnsafeMutablePointer<bcf_hdr_t>,
                                  _ take: (String) -> Void) -> Int? {
        var line = kstring_t()
        defer { free(line.s) }
        let record = file.pointee.format.format == bcf ? bcf_init() : nil
        defer { bcf_destroy(record) }

        var records = 0
        while true {
            line.l = 0
            let status: Int32
            if let record {
                status = bcf_read(file, header, record)
                // Written with the line's end, which one read from a VCF has not.
                if status == 0, vcf_format(header, record, &line) == 0, line.l > 0 { line.s[line.l - 1] = 0 }
            } else {
                status = hts_getline(file, 2, &line)
            }
            guard status >= 0 else { return status < -1 ? records : nil }
            records += 1
            if let text = line.s { take(String(cString: text)) }
        }
    }

    /// A call as it is drawn and shown, its text taken from what is kept.
    private static func variant(_ call: Call, on contig: String, letters: [UInt8], filters: [String]) -> Variant {
        var at = call.letters
        func text(_ length: Int32) -> String {
            defer { at += Int(length) }
            return String(decoding: letters[at..<at + Int(length)], as: UTF8.self)
        }
        let name = text(call.name), reference = text(call.reference), alternate = text(call.alternate)
        let mate = call.kind == .breakend
            ? classify(reference: reference, alternate: alternate, start: call.start, recordEnd: call.end).2 : nil
        return Variant(contig: contig, start: call.start, end: call.end, name: name, reference: reference,
                       alternate: alternate, kind: call.kind, quality: call.quality.isNaN ? nil : Double(call.quality),
                       filter: filters[Int(call.filter)], mate: mate)
    }

    /// Works out the variant type from REF and ALT alone.
    ///
    /// Symbolic ALTs such as `<DEL>` name their type directly; a breakend uses
    /// bracket notation carrying the partner locus; everything else is decided
    /// by comparing allele lengths.
    static func classify(reference: String, alternate: String,
                         start: Int, recordEnd: Int) -> (Variant.Kind, Int, String?) {
        if alternate.hasPrefix("<") {
            let symbol = alternate.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            let kind: Variant.Kind = symbol.hasPrefix("DEL") ? .deletion
                : symbol.hasPrefix("DUP") ? .duplication
                : symbol.hasPrefix("INV") ? .inversion
                : symbol.hasPrefix("CN") ? .copyNumber
                : symbol.hasPrefix("INS") ? .insertion : .other
            return (kind, recordEnd, nil)
        }

        if alternate.contains("[") || alternate.contains("]") {
            let separators = CharacterSet(charactersIn: "[]")
            let pieces = alternate.components(separatedBy: separators)
            let partner = pieces.first { $0.contains(":") }
            return (.breakend, start + 1, partner)
        }

        if reference.count == alternate.count, reference.count == 1 {
            return (.snv, start + 1, nil)
        }
        if alternate.count > reference.count {
            return (.insertion, start + 1, nil)
        }
        if alternate.count < reference.count, !alternate.isEmpty {
            return (.deletion, start + reference.count, nil)
        }
        return (.other, recordEnd, nil)
    }

}

extension Variant {
    /// How a structural variant is drawn along a contig: the span between its
    /// ends when both lie on one, else each end as a breakend of its own.
    static func drawn(_ variant: StructuralVariant) -> [Variant] {
        func make(_ kind: Kind, contig: String, start: Int, end: Int) -> Variant {
            Variant(contig: contig, start: start, end: end, name: variant.id, reference: "", alternate: "", kind: kind,
                    quality: variant.quality, filter: variant.filter, mate: nil, structural: variant)
        }
        let start = variant.start
        let spans: [StructuralVariant.Kind: Kind] = [.deletion: .deletion, .duplication: .duplication,
                                                     .inversion: .inversion, .copyNumber: .copyNumber]
        if let end = variant.end, end.contig == start.contig, let kind = spans[variant.kind] {
            return [make(kind, contig: start.contig, start: min(start.edge, end.edge), end: max(start.edge, end.edge))]
        }
        if variant.kind == .insertion {
            return [make(.insertion, contig: start.contig, start: start.edge, end: start.edge + 1)]
        }
        return [start, variant.end].compactMap { $0 }.map {
            make(.breakend, contig: $0.contig, start: $0.edge, end: $0.edge + 1)
        }
    }
}
