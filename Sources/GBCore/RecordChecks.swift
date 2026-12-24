import CHTSlib

/// What Filter asks of a read's own length, fragment, fields and bases as it
/// is read, beyond its flags and MAPQ: a read length, an upper end to the
/// insert size, Only's expression and a motif. Made once for each fetch, the
/// expression compiled then, and asked of every record a fetch reads.
public struct RecordChecks: Sendable {
    private let minimumLength: Int
    private let maximumLength: Int
    private let maximumInsert: Int
    private let only: Expression.Program?
    private let needs: Expression.TextNeeds
    private let tags: [String]
    private let contig: String
    private let header: ExpressionHeader
    /// The motif as each base's IUPAC mask, A 1, C 2, G 4 and T 8 as BAM packs
    /// bases, and as it reads on a reverse read's bases as stored.
    private let motif: [UInt8]
    private let reversed: [UInt8]
    private let place: ReadRules.Filter.MotifPlace
    /// Kinds a read must be one of, and kinds left out, beyond the flags
    /// AlignmentWindow.passes already checks.
    private let onlyKinds: Set<ReadRules.Filter.Kind>
    private let hiddenKinds: Set<ReadRules.Filter.Kind>

    /// Nil when Filter asks none of them. An expression or a motif that
    /// cannot be read asks nothing, as a colour rule's colours nothing, and
    /// the panel says why. So does an expression naming a word that is not a
    /// field, a tag or a function, missing on every read. `header` names
    /// contigs by number and read groups' libraries, for rnext and library.
    public init?(_ filter: ReadRules.Filter, contig: String = "", header: ExpressionHeader = ExpressionHeader()) {
        minimumLength = max(0, filter.minimumReadLength)
        maximumLength = max(0, filter.maximumReadLength)
        maximumInsert = max(0, filter.maximumInsertSize)
        only = Self.expression(of: filter)
        needs = Expression.TextNeeds(only?.names ?? [])
        tags = only.map { ReadRules.tagsMentioned(in: $0.source) } ?? []
        self.contig = contig
        self.header = header
        motif = Self.masks(filter.motif) ?? []
        reversed = motif.reversed().map(Self.complement)
        place = filter.motifPlace
        onlyKinds = filter.onlyKinds
        hiddenKinds = filter.hiddenKinds
        if minimumLength == 0, maximumLength == 0, maximumInsert == 0, only == nil, motif.isEmpty,
           onlyKinds.isEmpty, hiddenKinds.isEmpty { return nil }
    }

    /// Filter's expression, nil for none and for one that asks nothing: that
    /// cannot be read, or names a word REX does not know.
    static func expression(of filter: ReadRules.Filter) -> Expression.Program? {
        let source = filter.onlyExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, let program = try? Expression.compile(source),
              Expression.unknownNames(in: program).isEmpty else { return nil }
        return program
    }

    /// Whether a record is of a kind Filter lists, as the panel counts it.
    static func isKind(_ kind: ReadRules.Filter.Kind, _ record: UnsafeMutablePointer<bam1_t>) -> Bool {
        let core = record.pointee.core
        switch kind {
        case .duplicate: return core.flag & UInt16(BAM_FDUP) != 0
        case .secondary: return core.flag & UInt16(BAM_FSECONDARY) != 0
        case .supplementary: return core.flag & UInt16(BAM_FSUPPLEMENTARY) != 0
        case .unmappedMate: return core.flag & UInt16(BAM_FUNMAP) != 0
        case .clipped:
            let operations = Int(core.n_cigar)
            return operations > 0 && gb_cigar(record).map {
                AlignmentWindow.ReadKind.clips(first: $0[0], last: $0[operations - 1])
            } ?? false
        case .split: return gb_aux_get(record, "SA") != nil
        case .mateElsewhere: return mateElsewhere(core)
        }
    }

    public func passes(_ record: UnsafeMutablePointer<bam1_t>) -> Bool {
        if hiddenKinds.contains(where: { Self.isKind($0, record) }) { return false }
        if !onlyKinds.isEmpty, !onlyKinds.contains(where: { Self.isKind($0, record) }) { return false }
        if minimumLength > 0 || maximumLength > 0 {
            let length = Self.readLength(record)
            if length < minimumLength || (maximumLength > 0 && length > maximumLength) { return false }
        }
        if maximumInsert > 0 {
            // A fragment's length is known only for a pair whose mate is
            // placed on the same contig; any other is not known to be short.
            let core = record.pointee.core
            guard core.flag & UInt16(BAM_FPAIRED) != 0, core.flag & UInt16(BAM_FMUNMAP) == 0, core.mtid == core.tid,
                  core.isize != 0, abs(Int(core.isize)) <= maximumInsert else { return false }
        }
        if !motif.isEmpty, !hasMotif(record) { return false }
        if let only, !only.matches(context(record)) { return false }
        return true
    }

    // MARK: - Motif

    /// A motif's IUPAC letters as BAM's base masks, nil for a letter IUPAC
    /// has not. U reads as T.
    public static func masks(_ motif: String) -> [UInt8]? {
        let codes: [Character: UInt8] = [
            "A": 1, "C": 2, "M": 3, "G": 4, "R": 5, "S": 6, "V": 7, "T": 8, "U": 8,
            "W": 9, "Y": 10, "H": 11, "K": 12, "D": 13, "B": 14, "N": 15,
        ]
        var masks: [UInt8] = []
        for letter in motif.uppercased() where !letter.isWhitespace {
            guard let mask = codes[letter] else { return nil }
            masks.append(mask)
        }
        return masks
    }

    /// The other strand's mask: A and T swapped, C and G.
    static func complement(_ mask: UInt8) -> UInt8 {
        (mask & 1) << 3 | (mask & 8) >> 3 | (mask & 2) << 1 | (mask & 4) >> 1
    }

    /// Whether the read's bases as sequenced, its soft clips among them,
    /// carry the motif where asked. A reverse read's bases are stored as the
    /// other strand reads them, so its first bases as sequenced are the last
    /// stored, and the motif is looked for as that strand reads it.
    private func hasMotif(_ record: UnsafeMutablePointer<bam1_t>) -> Bool {
        let length = Int(record.pointee.core.l_qseq)
        let reverse = record.isReverse
        let pattern = reverse ? reversed : motif
        guard length >= pattern.count, let bases = gb_seq(record) else { return false }
        func matches(at offset: Int) -> Bool {
            for (step, mask) in pattern.enumerated() {
                // A base an N or an ambiguity code could be is taken only by
                // a motif letter that allows each of its bases.
                let base = UInt8(truncatingIfNeeded: gb_seqi(bases, Int32(offset + step)))
                if base == 0 || base & mask != base { return false }
            }
            return true
        }
        switch place {
        case .anywhere: return (0...(length - pattern.count)).contains(where: matches)
        case .start: return matches(at: reverse ? length - pattern.count : 0)
        case .end: return matches(at: reverse ? 0 : length - pattern.count)
        }
    }

    // MARK: - Fields

    /// Its bases as sequenced, soft clips too, by its CIGAR where it was
    /// stored without them.
    static func readLength(_ record: UnsafeMutablePointer<bam1_t>) -> Int {
        let stored = Int(record.pointee.core.l_qseq)
        guard stored == 0 else { return stored }
        return Cigar.operations(of: record).reduce(0) { total, operation in
            gb_cigar_type(operation) & 1 != 0 ? total + Int(operation >> 4) : total
        }
    }

    /// Where's expression reads base qualities, which REX's own engine
    /// otherwise leaves out of a record while zoomed out.
    public var readsQualities: Bool { needs.qualities }

    /// What an expression sees of a record, named as a colour rule sees a
    /// read the window holds, and worked out only as far as it names.
    private func context(_ record: UnsafeMutablePointer<bam1_t>) -> Expression.Context {
        let core = record.pointee.core
        var read = ReadFacts()
        read.flag = core.flag
        read.tid = core.tid
        read.position = Int(core.pos)
        read.endPosition = Int(record.endPosition)
        read.mateTid = core.mtid
        read.matePosition = Int(core.mpos)
        read.insertSize = Int(core.isize)
        read.mappingQuality = Int(core.qual)
        read.storedLength = Int(core.l_qseq)
        read.cigar = CigarCounts(Cigar.operations(of: record))
        if needs.contig { read.contig = header.name(of: core.tid) ?? contig }
        if needs.mateContig { read.mateContig = header.name(of: core.mtid) }
        if needs.name { read.name = record.queryName }
        if needs.cigar { read.cigarText = Cigar.string(Cigar.operations(of: record)) }
        if needs.bases { read.bases = Self.bases(record) }
        if needs.qualities { read.qualities = Self.qualities(record) }
        if needs.library { read.library = Self.value(of: "RG", record).flatMap { header.libraries[$0.asText] } ?? "" }
        if needs.editDistance { read.editDistance = Self.value(of: "NM", record)?.asNumber }
        var values: [String: Expression.Value] = [:]
        for tag in tags { values[tag] = Self.value(of: tag, record) }
        return Expression.Context(fields: Expression.fields(only?.names ?? [], of: read), tags: values)
    }

    /// Its bases as stored, the forward strand, as samtools' seq gives them.
    private static func bases(_ record: UnsafeMutablePointer<bam1_t>) -> String {
        let length = Int(record.pointee.core.l_qseq)
        guard length > 0, let packed = gb_seq(record) else { return "" }
        var bases = String.UnicodeScalarView()
        for offset in 0..<length {
            bases.append(Unicode.Scalar(UInt8(bitPattern: gb_seq_base(packed, Int32(offset)))))
        }
        return String(bases)
    }

    /// Its qualities, each the Phred value as one character, as samtools'
    /// qual gives them for min, max and avg.
    private static func qualities(_ record: UnsafeMutablePointer<bam1_t>) -> String {
        let length = Int(record.pointee.core.l_qseq)
        guard length > 0, let quality = gb_qual(record) else { return "" }
        var qualities = String.UnicodeScalarView()
        for offset in 0..<length { qualities.append(Unicode.Scalar(quality[offset])) }
        return String(qualities)
    }

    /// A pair whose mate is placed on another contig.
    static func mateElsewhere(_ core: bam1_core_t) -> Bool {
        core.flag & UInt16(BAM_FPAIRED) != 0 && core.flag & UInt16(BAM_FMUNMAP) == 0 && core.mtid >= 0 && core.mtid != core.tid
    }

    /// A tag's value as an expression takes it: a number for a tag that holds
    /// one, and text for any other, whatever it looks like.
    private static func value(of tag: String, _ record: UnsafeMutablePointer<bam1_t>) -> Expression.Value? {
        tag.withCString { name -> Expression.Value? in
            guard let pointer = gb_aux_get(record, name) else { return nil }
            switch UInt8(bitPattern: gb_aux_type(pointer)) {
            case UInt8(ascii: "c"), UInt8(ascii: "C"), UInt8(ascii: "s"),
                 UInt8(ascii: "S"), UInt8(ascii: "i"), UInt8(ascii: "I"):
                return .number(Double(bam_aux2i(pointer)))
            case UInt8(ascii: "f"), UInt8(ascii: "d"):
                let value = bam_aux2f(pointer)
                return value.isNaN ? .text("nan") : .number(value)
            case UInt8(ascii: "A"):
                return .text(String(UnicodeScalar(UInt8(bitPattern: bam_aux2A(pointer)))))
            default:
                return bam_aux2Z(pointer).map { .text(String(cString: $0)) }
            }
        }
    }
}
