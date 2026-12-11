import Foundation
import CHTSlib

/// One VCF record, reduced to what a barebones track needs to draw.
public struct Variant: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable {
        case snv = "SNV"
        case insertion = "INS"
        case deletion = "DEL"
        case duplication = "DUP"
        case inversion = "INV"
        case breakend = "BND"
        case other = "OTHER"

        /// Drawn as a span rather than a point.
        public var isInterval: Bool {
            self == .deletion || self == .duplication || self == .inversion
        }
    }

    public let id: String
    public let contig: String
    /// 0 based start.
    public let start: Int
    public let end: Int
    public let reference: String
    public let alternate: String
    public let kind: Kind
    public let quality: Double
    public let filter: String
    /// Partner locus for a breakend, parsed from the ALT bracket notation.
    public let mate: String?
    /// The event this is drawn for, in a structural variant caller's VCF.
    public var structural: StructuralVariant?

    public var isPass: Bool { filter == "PASS" || filter == "." || filter.isEmpty }

    public var label: String {
        if let structural { return structural.label }
        return switch kind {
        case .snv: "\(reference)>\(alternate)"
        case .breakend: mate.map { "BND \($0)" } ?? "BND"
        default: "\(kind.rawValue) \(end - start) bp"
        }
    }
}

/// Reads variants for a locus from a VCF or BCF.
///
/// Deliberately small: positions, sizes, types and filter status. Genotypes and
/// per sample fields are out of scope.
public final class VariantTrack: @unchecked Sendable {

    public let path: String
    public let name: String
    private let file: UnsafeMutablePointer<htsFile>
    private let header: UnsafeMutablePointer<bcf_hdr_t>
    /// The whole file, as far as the ceiling in `readAll`.
    private var cached: [Variant] = []
    /// An SV caller's events, its mates joined, when the file is one's.
    public private(set) var structuralVariants: [StructuralVariant] = []
    /// Variants grouped by contig and sorted by start, so a locus query is a
    /// binary search rather than a scan of every record on every redraw.
    private var byContig: [String: [Variant]] = [:]
    private var longestByContig: [String: Int] = [:]

    /// A track's name: its file's, without a signed URL's query, which is a
    /// credential. Taken whole, it went to the status line and the log.
    static func name(of path: String) -> String {
        (String(path.prefix { $0 != "?" }) as NSString).lastPathComponent
    }

    public init(path: String) throws {
        self.path = path
        name = Self.name(of: path)

        guard let file = hts_open(path, "r") else { throw HtsError.openFailed(path) }
        guard let header = bcf_hdr_read(file) else {
            hts_close(file)
            throw HtsError.headerFailed(path)
        }
        self.file = file
        self.header = header

        // Read whole, index or not: an indexed file used to show nothing,
        // since only a file without one was ever read.
        if StructuralVariantFile.isStructural(header: header) {
            structuralVariants = try StructuralVariantFile.load(path)
            cached = structuralVariants.flatMap(Variant.drawn)
        } else {
            cached = Self.readAll(file: file, header: header)
        }
        byContig = Dictionary(grouping: cached, by: \.contig)
            .mapValues { $0.sorted { $0.start < $1.start } }
        longestByContig = byContig.mapValues { variants in
            variants.reduce(0) { max($0, $1.end - $1.start) }
        }
    }

    deinit {
        bcf_hdr_destroy(header)
        hts_close(file)
    }

    /// The first variant in the file, where a view of the track alone opens.
    public var first: Variant? { cached.first }

    public var contigs: [(name: String, length: Int)] {
        var lengths = byContig.mapValues { $0.reduce(0) { max($0, $1.end) } }
        for id in 0..<gb_bcf_contig_count(header) {
            guard let name = gb_bcf_contig(header, id),
                  let length = Int(exactly: gb_bcf_contig_length(header, id)), length > 0 else { continue }
            let contig = String(cString: name)
            lengths[contig] = max(lengths[contig] ?? 0, length)
        }
        return lengths.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }

    /// Variants overlapping a locus.
    public func variants(in locus: Locus) -> [Variant] {
        guard let name = ContigNames.spellings(of: locus.contig).first(where: { byContig[$0] != nil }),
              let sorted = byContig[name] else { return [] }

        // An interval can start well before the window, so the search rewinds by
        // the longest event on this contig rather than assuming point variants.
        let longest = longestByContig[name] ?? 0
        let from = locus.start - longest

        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid].start < from { low = mid + 1 } else { high = mid }
        }

        var out: [Variant] = []
        var slot = low
        while slot < sorted.count, sorted[slot].start < locus.end {
            let variant = sorted[slot]
            if variant.end > locus.start { out.append(variant) }
            slot += 1
        }
        return out
    }

    private static func readAll(file: UnsafeMutablePointer<htsFile>,
                                header: UnsafeMutablePointer<bcf_hdr_t>) -> [Variant] {
        guard let record = bcf_init() else { return [] }
        defer { bcf_destroy(record) }

        var out: [Variant] = []
        while bcf_read(file, header, record) == 0 {
            bcf_unpack(record, gb_bcf_unpack_str())
            guard let variant = make(record, header: header) else { continue }
            out.append(variant)
            if out.count > 200_000 { break }
        }
        return out
    }

    private static func make(_ record: UnsafeMutablePointer<bcf1_t>,
                             header: UnsafeMutablePointer<bcf_hdr_t>) -> Variant? {
        guard let contigName = gb_bcf_contig(header, record.pointee.rid) else { return nil }
        let contig = String(cString: contigName)
        let start = Int(record.pointee.pos)

        guard record.pointee.n_allele > 0, let alleles = record.pointee.d.allele else { return nil }
        let reference = alleles[0].map { String(cString: $0) } ?? ""
        let alternate = record.pointee.n_allele > 1
            ? (alleles[1].map { String(cString: $0) } ?? "") : ""

        var filter = "."
        if record.pointee.d.n_flt > 0, let first = record.pointee.d.flt {
            if let text = gb_bcf_filter_name(header, first[0]) {
                filter = String(cString: text)
            }
        } else if record.pointee.d.n_flt == 0 {
            filter = "PASS"
        }

        let (kind, end, mate) = classify(reference: reference, alternate: alternate, start: start,
                                         recordEnd: start + max(1, reference.count))

        return Variant(id: "\(contig):\(start):\(reference):\(alternate)",
                       contig: contig, start: start, end: end,
                       reference: reference, alternate: alternate, kind: kind,
                       quality: Double(record.pointee.qual.isNaN ? 0 : record.pointee.qual),
                       filter: filter, mate: mate)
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

    public var variantCount: Int { structuralVariants.isEmpty ? cached.count : structuralVariants.count }
}

extension Variant {
    /// How a structural variant is drawn along a contig: the span between its
    /// ends when both lie on one, else each end as a breakend of its own.
    static func drawn(_ variant: StructuralVariant) -> [Variant] {
        func make(_ kind: Kind, contig: String, start: Int, end: Int, mate: String?, part: String) -> Variant {
            var drawn = Variant(id: "sv:\(variant.id):\(part)", contig: contig, start: start, end: end,
                                reference: "", alternate: "", kind: kind, quality: variant.quality,
                                filter: variant.filter, mate: mate)
            drawn.structural = variant
            return drawn
        }
        let start = variant.start
        let spans: [StructuralVariant.Kind: Kind] = [.deletion: .deletion, .duplication: .duplication,
                                                     .inversion: .inversion]
        if let end = variant.end, end.contig == start.contig, let kind = spans[variant.kind] {
            return [make(kind, contig: start.contig, start: min(start.edge, end.edge), end: max(start.edge, end.edge),
                         mate: nil, part: "span")]
        }
        if variant.kind == .insertion {
            return [make(.insertion, contig: start.contig, start: start.edge, end: start.edge + 1, mate: nil, part: "at")]
        }
        guard let end = variant.end else {
            return [make(.breakend, contig: start.contig, start: start.edge, end: start.edge + 1, mate: nil, part: "at")]
        }
        return [make(.breakend, contig: start.contig, start: start.edge, end: start.edge + 1, mate: end.place, part: "start"),
                make(.breakend, contig: end.contig, start: end.edge, end: end.edge + 1, mate: start.place, part: "end")]
    }
}
