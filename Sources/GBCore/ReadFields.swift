import CHTSlib

/// One read as an expression sees it, the same from a record as it is read,
/// for Filter's Where, as from a read a window holds, for colour rules, so
/// both name every field alike. Text is filled in only when an expression
/// names a field that needs it.
struct ReadFacts {
    var flag: UInt16 = 0
    var tid: Int32 = -1
    /// From 0; the end one past the last base, as bam_endpos gives it.
    var position = 0
    var endPosition = 0
    var mateTid: Int32 = -1
    var matePosition = 0
    var insertSize = 0
    var mappingQuality = 0
    /// Bases stored, l_qseq: 0 where SEQ is *.
    var storedLength = 0
    var cigar = CigarCounts()
    var contig: String?
    var mateContig: String?
    var name: String?
    /// The CIGAR as text, * for none.
    var cigarText: String?
    var bases: String?
    var qualities: String?
    /// LB of the read's read group, empty where it has none, as samtools
    /// gives it.
    var library: String?
    var editDistance: Double?
}

/// What a CIGAR adds up to, for qlen, rlen, sclen and the rest.
struct CigarCounts {
    var operations = 0
    var queryBases = 0
    var referenceBases = 0
    var softClipped = 0
    var hardClipped = 0
    var leadingClip = 0
    var trailingClip = 0
    var indelBases = 0
    var skips = 0
    var longestSkip = 0

    init() {}

    init<C: BidirectionalCollection>(_ cigar: C) where C.Element == UInt32 {
        operations = cigar.count
        for packed in cigar {
            let length = Int(packed >> 4)
            switch packed & 0xf {
            case UInt32(BAM_CMATCH), UInt32(BAM_CEQUAL), UInt32(BAM_CDIFF):
                queryBases += length
                referenceBases += length
            case UInt32(BAM_CINS):
                queryBases += length
                indelBases += length
            case UInt32(BAM_CDEL):
                referenceBases += length
                indelBases += length
            case UInt32(BAM_CREF_SKIP):
                referenceBases += length
                skips += 1
                longestSkip = max(longestSkip, length)
            case UInt32(BAM_CSOFT_CLIP):
                queryBases += length
                softClipped += length
            case UInt32(BAM_CHARD_CLIP):
                hardClipped += length
            default:
                break
            }
        }
        (leadingClip, trailingClip) = Cigar.softClips(cigar)
    }
}

/// What an expression reads from a BAM's header: each contig's name by its
/// number, for rname and rnext, and each read group's library, for library.
public struct ExpressionHeader: Sendable {
    public var contigs: [String] = []
    public var libraries: [String: String] = [:]

    public init() {}

    public init(contigs: [String], text: String) {
        self.contigs = contigs
        for line in text.split(separator: "\n") where line.hasPrefix("@RG\t") {
            var id: Substring?
            var library: Substring?
            for field in line.split(separator: "\t").dropFirst() {
                if field.hasPrefix("ID:") { id = field.dropFirst(3) }
                if field.hasPrefix("LB:") { library = field.dropFirst(3) }
            }
            if let id, let library { libraries[String(id)] = String(library) }
        }
    }

    /// A contig's name by its number, * for none, as samtools gives it.
    func name(of tid: Int32) -> String? {
        if tid < 0 { return "*" }
        return Int(tid) < contigs.count ? contigs[Int(tid)] : nil
    }
}

extension Expression {
    /// The fields an expression names, of one read.
    static func fields(_ names: Set<String>, of read: ReadFacts) -> [String: Value] {
        var fields: [String: Value] = [:]
        for name in names {
            if let value = value(of: name, read) { fields[name] = value }
        }
        return fields
    }

    /// A field by its lower-case name, nil for one the read cannot give,
    /// which the expression then takes as unknown.
    static func value(of field: String, _ read: ReadFacts) -> Value? {
        let flag = Int(read.flag)
        // samtools gives a flag's bit as its value, flag.dup as 1024.
        func bit(_ mask: Int) -> Value { .number(Double(flag & mask)) }
        func set(_ mask: Int) -> Value { .truth(flag & mask != 0) }
        let cigar = read.cigar
        switch field {
        case "mapq": return .number(Double(read.mappingQuality))
        case "flag": return .number(Double(flag))
        case "flag.paired": return bit(0x1)
        case "flag.proper_pair": return bit(0x2)
        case "flag.unmap": return bit(0x4)
        case "flag.munmap": return bit(0x8)
        case "flag.reverse": return bit(0x10)
        case "flag.mreverse": return bit(0x20)
        case "flag.read1": return bit(0x40)
        case "flag.read2": return bit(0x80)
        case "flag.secondary": return bit(0x100)
        case "flag.qcfail": return bit(0x200)
        case "flag.dup": return bit(0x400)
        case "flag.supplementary": return bit(0x800)
        case "pos": return .number(Double(read.position + 1))
        case "endpos": return .number(Double(read.endPosition))
        case "pnext", "mpos": return .number(Double(read.matePosition + 1))
        case "tlen": return .number(Double(read.insertSize))
        case "refid": return .number(Double(read.tid))
        case "mrefid": return .number(Double(read.mateTid))
        case "rname": return read.contig.map(Value.text)
        case "rnext", "mrname": return read.mateContig.map(Value.text)
        case "qlen": return .number(Double(cigar.queryBases))
        case "rlen": return .number(Double(cigar.referenceBases))
        case "sclen": return .number(Double(cigar.softClipped))
        case "hclen": return .number(Double(cigar.hardClipped))
        case "cigar": return read.cigarText.map(Value.text)
        case "ncigar": return .number(Double(cigar.operations))
        case "qname": return read.name.map(Value.text)
        case "seq": return read.bases.map(Value.text)
        case "qual": return read.qualities.map(Value.text)
        case "library": return read.library.map(Value.text)
        // REX's own, for what samtools has no word for.
        case "mismatches": return read.editDistance.map { .number(max(0, $0 - Double(cigar.indelBases))) }
        case "indels": return .number(Double(cigar.indelBases))
        case "leftclip": return .number(Double(cigar.leadingClip))
        case "rightclip": return .number(Double(cigar.trailingClip))
        case "introns": return .number(Double(cigar.skips))
        case "intron": return .number(Double(cigar.longestSkip))
        case "elsewhere": return .truth(flag & 0x1 != 0 && flag & 0x8 == 0 && read.mateTid >= 0 && read.mateTid != read.tid)
        // REX's words from before samtools', still read for saved rules.
        case "length": return .number(Double(read.storedLength))
        case "span": return .number(Double(read.endPosition - read.position))
        case "insert": return .number(Double(abs(read.insertSize)))
        case "clip": return .number(Double(cigar.leadingClip + cigar.trailingClip))
        case "reverse": return set(0x10)
        case "duplicate": return set(0x400)
        case "secondary": return set(0x100)
        case "supplementary": return set(0x800)
        case "paired": return set(0x1)
        case "proper": return set(0x2)
        case "first": return set(0x40)
        case "contig": return read.contig.map(Value.text)
        default: return nil
        }
    }

    /// Which text an expression's names need filled in.
    struct TextNeeds {
        let contig: Bool
        let mateContig: Bool
        let name: Bool
        let cigar: Bool
        let bases: Bool
        let qualities: Bool
        let library: Bool
        let editDistance: Bool

        init(_ names: Set<String>) {
            contig = names.contains("rname") || names.contains("contig")
            mateContig = names.contains("rnext") || names.contains("mrname")
            name = names.contains("qname")
            cigar = names.contains("cigar")
            bases = names.contains("seq")
            qualities = names.contains("qual")
            library = names.contains("library")
            editDistance = names.contains("mismatches")
        }
    }
}
