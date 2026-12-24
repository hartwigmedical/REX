import Foundation
import CHTSlib

/// Everything about one alignment, assembled on demand when a read is clicked.
///
/// Tags are read here rather than held in the window, which is why the store
/// stays small: the full record is re-fetched from the BAM for exactly the one
/// read being inspected.
public struct ReadDetail: Sendable {
    public let name: String
    public let contig: String
    public let position: Int
    public let endPosition: Int
    public let mappingQuality: Int
    public let flag: UInt16
    public let cigar: String
    public let isReverse: Bool
    public var isUnmapped: Bool { flag & UInt16(BAM_FUNMAP) != 0 }
    public var isSupplementary: Bool { flag & UInt16(BAM_FSUPPLEMENTARY) != 0 }
    public var isSecondary: Bool { flag & UInt16(BAM_FSECONDARY) != 0 }
    public var isDuplicate: Bool { flag & UInt16(BAM_FDUP) != 0 }
    public var isPaired: Bool { flag & UInt16(BAM_FPAIRED) != 0 }
    public var isFirstOfPair: Bool { flag & UInt16(BAM_FREAD1) != 0 }
    public var isMateReverse: Bool { flag & UInt16(BAM_FMREVERSE) != 0 }
    /// Which end of a pair it is, R1 or R2, or nothing for a single read.
    public var pairEnd: String {
        flag & UInt16(BAM_FREAD1) != 0 ? "R1" : flag & UInt16(BAM_FREAD2) != 0 ? "R2" : ""
    }
    public let mateContig: String?
    public let matePosition: Int

    /// Where the mate aligns, when the pair has one that is mapped, read from
    /// the flag rather than from its label.
    public var mappedMate: (contig: String, position: Int)? {
        guard let mateContig, matePosition >= 0, flag & UInt16(BAM_FMUNMAP) == 0 else { return nil }
        return (mateContig, matePosition)
    }
    /// The pair's orientation as IGV writes it, F1R2: each read's strand and
    /// number, leftmost first. Nil without a mate on its contig, and for a
    /// supplementary, a piece of its read whose pair is its primary's.
    public var pairOrientation: String? {
        guard isPaired, !isSupplementary, let mate = mappedMate, mate.contig == contig else { return nil }
        let own = (isReverse ? "R" : "F") + (isFirstOfPair ? "1" : "2")
        let other = (isMateReverse ? "R" : "F") + (isFirstOfPair ? "2" : "1")
        return position <= mate.position ? own + other : other + own
    }
    public let insertSize: Int
    public let leadingSoftClip: Int
    public let trailingSoftClip: Int
    public let tags: [(String, String)]
    public let samLine: String

    /// Read bases, as stored in the record. Empty when the record had none.
    public var sequence: String {
        let columns = samLine.split(separator: "\t", omittingEmptySubsequences: false)
        guard columns.count > 9 else { return "" }
        let seq = String(columns[9])
        return seq == "*" ? "" : seq
    }

    /// Base qualities, Phred, one a base in the order `sequence` has them.
    /// Empty when the record had none.
    public var qualities: [UInt8] {
        let columns = samLine.split(separator: "\t", omittingEmptySubsequences: false)
        guard columns.count > 10, columns[10] != "*" else { return [] }
        return columns[10].utf8.map { $0 &- 33 }
    }

    /// The bases as the sequencer read them, 5′ to 3′: with 0x10 set, a
    /// record stores their reverse complement, an unmapped one too.
    public var sequenced: String { isReverse ? Homology.reverseComplement(sequence) : sequence }

    /// The read as samtools fasta writes it: as sequenced, named /1 or /2
    /// for its end of a pair.
    public var fasta: String { ">\(nameWithEnd)\n\(sequenced)\n" }

    /// The read as samtools fastq writes it, its qualities reversed with its
    /// bases; nil when the record has none to give.
    public var fastq: String? {
        let qualities = isReverse ? self.qualities.reversed() : self.qualities
        guard !qualities.isEmpty else { return nil }
        return "@\(nameWithEnd)\n\(sequenced)\n+\n\(String(decoding: qualities.map { $0 &+ 33 }, as: UTF8.self))\n"
    }

    /// Its name with /1 or /2 for its end of a pair, as samtools writes it:
    /// bare when its flag sets both ends, or neither.
    private var nameWithEnd: String {
        switch flag & UInt16(BAM_FREAD1 | BAM_FREAD2) {
        case UInt16(BAM_FREAD1): name + "/1"
        case UInt16(BAM_FREAD2): name + "/2"
        default: name
        }
    }

    /// Whether this is the other end of `read`'s pair: its name, and the
    /// other of R1 and R2.
    public func isMate(of read: ReadDetail) -> Bool {
        name == read.name
            && flag & UInt16(BAM_FREAD1 | BAM_FREAD2) != read.flag & UInt16(BAM_FREAD1 | BAM_FREAD2)
    }

    /// Where each base, in the order `sequence` has them, sits on the reference, 0-based.
    public var basePlaces: [BasePlace] {
        var places: [BasePlace] = []
        var reference = position - leadingSoftClip
        var length = 0
        for character in cigar {
            if let digit = character.wholeNumberValue {
                length = length * 10 + digit
                continue
            }
            switch character {
            case "M", "=", "X":
                places += (reference..<reference + length).map(BasePlace.aligned)
                reference += length
            case "S":
                places += (reference..<reference + length).map(BasePlace.clipped)
                reference += length
            case "I":
                places += Array(repeating: .inserted(after: reference - 1), count: length)
            case "D", "N":
                reference += length
            default:
                break
            }
            length = 0
        }
        return places
    }

    public var flagDescriptions: [String] {
        var out: [String] = []
        if flag & UInt16(BAM_FPAIRED) != 0 { out.append("paired") }
        if flag & UInt16(BAM_FPROPER_PAIR) != 0 { out.append("proper pair") }
        if flag & UInt16(BAM_FUNMAP) != 0 { out.append("unmapped") }
        if flag & UInt16(BAM_FMUNMAP) != 0 { out.append("mate unmapped") }
        if flag & UInt16(BAM_FREVERSE) != 0 { out.append("reverse") }
        if flag & UInt16(BAM_FMREVERSE) != 0 { out.append("mate reverse") }
        if flag & UInt16(BAM_FREAD1) != 0 { out.append("read 1") }
        if flag & UInt16(BAM_FREAD2) != 0 { out.append("read 2") }
        if flag & UInt16(BAM_FSECONDARY) != 0 { out.append("secondary") }
        if flag & UInt16(BAM_FQCFAIL) != 0 { out.append("QC fail") }
        if flag & UInt16(BAM_FDUP) != 0 { out.append("duplicate") }
        if flag & UInt16(BAM_FSUPPLEMENTARY) != 0 { out.append("supplementary") }
        return out
    }

    /// What the flag says of the read, in words, the bits left clear among
    /// them: a single-end, forward, primary read sets none, as Ultima's do,
    /// and its card had no word for it. Pairing, then strand, then which
    /// alignment of the read it is, then QC and duplicates.
    public var flagSummary: [String] { Self.flagWords(flag) }

    public static func flagWords(_ flag: UInt16) -> [String] {
        func set(_ bit: Int32) -> Bool { flag & UInt16(bit) != 0 }
        var out: [String] = []
        let paired = set(BAM_FPAIRED)
        out.append(paired ? "paired" : "single-end")
        if set(BAM_FPROPER_PAIR) { out.append("proper pair") }
        if set(BAM_FREAD1) { out.append("read 1") }
        if set(BAM_FREAD2) { out.append("read 2") }
        out.append(set(BAM_FUNMAP) ? "unmapped" : set(BAM_FREVERSE) ? "reverse" : "forward")
        if paired {
            out.append(set(BAM_FMUNMAP) ? "mate unmapped" : set(BAM_FMREVERSE) ? "mate reverse" : "mate forward")
        }
        if set(BAM_FSECONDARY) { out.append("secondary") }
        if set(BAM_FSUPPLEMENTARY) { out.append("supplementary") }
        if !set(BAM_FSECONDARY) && !set(BAM_FSUPPLEMENTARY) { out.append("primary") }
        if set(BAM_FQCFAIL) { out.append("QC fail") }
        if set(BAM_FDUP) { out.append("duplicate") }
        return out
    }

    /// Alternative hits from the XA tag, which bwa writes for multimapping
    /// reads. Format is `(chr,[+-]pos,CIGAR,NM;)+`. No index needed.
    public var alternativeAlignments: [(contig: String, position: Int, isReverse: Bool,
                                        cigar: String, editDistance: Int)] {
        guard let xa = tags.first(where: { $0.0 == "XA" })?.1 else { return [] }
        return SamTags.alternatives(xa).map {
            ($0.contig, $0.position, $0.isReverse, $0.cigar, $0.editDistance ?? 0)
        }
    }

    /// Other alignments of this read, parsed from the SA tag. No index needed.
    public var supplementaryAlignments: [(contig: String, position: Int, strand: String,
                                          cigar: String, mappingQuality: Int)] {
        guard let sa = tags.first(where: { $0.0 == "SA" })?.1 else { return [] }
        return SamTags.splits(sa).compactMap { split in
            split.mappingQuality.map {
                (split.contig, split.position, split.isReverse ? "-" : "+", split.cigar, $0)
            }
        }
    }
}

extension BamReader {

    /// Re-reads one alignment at a known position and returns its full detail.
    public func detail(contig: String, position: Int, nameHash wanted: UInt64, flag: UInt16? = nil) throws -> ReadDetail? {
        var found: ReadDetail?
        try forEachRecord(of: wanted, contig: contig, position: position) { record in
            guard flag.map({ record.flag == $0 }) ?? !record.isUnmapped else { return true }
            found = self.makeDetail(record)
            return false
        }
        return found
    }

    /// The full detail of one record a window holds.
    public func detail(contig: String, record key: AlignmentWindow.RecordKey) throws -> ReadDetail? {
        var found: ReadDetail?
        try forEachRecord(of: key.nameHash, contig: contig, position: Int(key.position)) { record in
            guard record.flag == key.flag,
                  key.cigar == 0 || Cigar.hash(Cigar.operations(of: record)) == key.cigar else { return true }
            found = self.makeDetail(record)
            return false
        }
        return found
    }

    /// Every alignment of a read that starts at a position: both of a pair
    /// whose reads start together, and each of a read spliced several ways.
    public func details(contig: String, position: Int, nameHash wanted: UInt64) throws -> [ReadDetail] {
        var found: [ReadDetail] = []
        try forEachRecord(of: wanted, contig: contig, position: position) { record in
            if !record.isUnmapped { found.append(self.makeDetail(record)) }
            return true
        }
        return found
    }

    /// Visits a read's records that start at a position, until `body` says to stop.
    private func forEachRecord(of wanted: UInt64, contig: String, position: Int,
                               _ body: (UnsafeMutablePointer<bam1_t>) -> Bool) throws {
        try forEachRecord(region: "\(contig):\(position + 1)-\(position + 1)") { record in
            guard Int(record.position) == position,
                  record.withQueryNameBytes({ NameHash.of($0) }) == wanted else { return true }
            return body(record)
        }
    }

    /// The most records of the unplaced tail one search for mates reads.
    /// A whole genome's tail holds every pair neither end of which mapped,
    /// which can be tens of millions of records, in no order a search could
    /// stop early by. Two million are read in under a second from a local
    /// BAM; a mate past them is for samtools to find, not a click to wait on.
    public static let unplacedSearchLimit = 2_000_000

    /// The other half of a pair, as a full record.
    ///
    /// A BAM record carries only where its mate sits and how far away it is.
    /// Everything else about the mate, its MAPQ, CIGAR, clips and tags, lives
    /// in the mate's own record, so it is fetched rather than guessed at.
    /// One that did not map, and was not placed beside its read, is looked
    /// for through at most `unplacedLimit` records of the unplaced tail:
    /// `stoppedShort` says it was not among them, with more left unread.
    /// `shouldStop` is asked every few thousand, and ends it with `Stopped`.
    public func mate(of read: ReadDetail, unplacedLimit: Int = unplacedSearchLimit,
                     shouldStop: () -> Bool = { false }) throws -> (mate: ReadDetail?, stoppedShort: Bool) {
        guard read.flag & UInt16(BAM_FPAIRED) != 0 else { return (nil, false) }
        let firstInPair = read.flag & UInt16(BAM_FREAD1) != 0
        let expectsUnmapped = read.flag & UInt16(BAM_FMUNMAP) != 0
        let name = Array(read.name.utf8)
        var found: ReadDetail?
        func accept(_ record: UnsafeMutablePointer<bam1_t>) -> Bool {
            // By the bytes of its name, so no record of a tail of millions is made a String.
            guard (record.flag & UInt16(BAM_FREAD1) != 0) != firstInPair,
                  record.flag & 0x900 == 0,
                  record.isUnmapped == expectsUnmapped,
                  record.withQueryNameBytes({ $0.elementsEqual(name) }) else { return true }
            found = self.makeDetail(record)
            return false
        }
        if let contig = read.mateContig, read.matePosition >= 0 {
            try forEachRecord(region: "\(contig):\(read.matePosition + 1)-\(read.matePosition + 1)", accept)
        }
        // Unplaced mates have no genomic position. The index can seek to the
        // no-coordinate tail; never scan the complete BAM to find one.
        guard found == nil, expectsUnmapped else { return (found, false) }
        let stoppedShort = try forEachUnplaced(limit: unplacedLimit, shouldStop: shouldStop, accept)
        return (found, stoppedShort)
    }

    /// Collect a selection's unmapped mates, scanning the indexed unplaced
    /// tail at most once, and at most `unplacedLimit` records of it, after
    /// checking the coordinate-placed mates. `stoppedShort` says some were
    /// not among those records, with more left unread.
    public func unmappedMates(of reads: [ReadDetail], unplacedLimit: Int = unplacedSearchLimit)
        throws -> (mates: [ReadDetail], stoppedShort: Bool) {
        let wanted = reads.filter { $0.flag & UInt16(BAM_FMUNMAP) != 0 && !$0.isUnmapped }
        var found: [String: ReadDetail] = [:]
        func key(_ name: String, first: Bool) -> String { name + (first ? "|R1" : "|R2") }
        let keys = Set(wanted.map { key($0.name, first: $0.flag & UInt16(BAM_FREAD1) == 0) })
        // Names by their hash first, so only a likely one is made a String.
        let hashes = Set(wanted.map { NameHash.of($0.name) })
        func accept(_ record: UnsafeMutablePointer<bam1_t>) -> Bool {
            guard record.isUnmapped, record.flag & 0x900 == 0,
                  hashes.contains(record.withQueryNameBytes { NameHash.of($0) }) else { return true }
            let id = key(record.queryName, first: record.flag & UInt16(BAM_FREAD1) != 0)
            if keys.contains(id) { found[id] = makeDetail(record) }
            return found.count < keys.count
        }
        var places: Set<String> = []
        for read in wanted {
            guard let contig = read.mateContig, read.matePosition >= 0 else { continue }
            let place = "\(contig):\(read.matePosition + 1)-\(read.matePosition + 1)"
            if places.insert(place).inserted { try forEachRecord(region: place, accept) }
        }
        var stoppedShort = false
        if found.count < keys.count { stoppedShort = try forEachUnplaced(limit: unplacedLimit, accept) }
        return (found.keys.sorted().compactMap { found[$0] }, stoppedShort)
    }

    /// Whether a read is among the records with no place, as one of a pair
    /// neither end of which aligned, looking through at most `limit` of them.
    public func holdsUnplaced(readNamed name: String, limit: Int = unplacedSearchLimit) throws -> Bool {
        let wanted = NameHash.of(name)
        var found = false
        _ = try forEachUnplaced(limit: limit) { record in
            found = record.withQueryNameBytes { NameHash.of($0) } == wanted
            return !found
        }
        return found
    }

    /// Visits the unplaced tail, at most `limit` records of it, asking
    /// `shouldStop` every few thousand; true when it stopped at the limit
    /// with more of the tail unread.
    private func forEachUnplaced(limit: Int, shouldStop: () -> Bool = { false },
                                 _ body: (UnsafeMutablePointer<bam1_t>) -> Bool) throws -> Bool {
        var visited = 0
        var stoppedShort = false
        var stopped = false
        try forEachRecord(region: "*") { record in
            guard visited < limit else {
                stoppedShort = true
                return false
            }
            visited += 1
            if visited % 4_096 == 0, shouldStop() {
                stopped = true
                return false
            }
            return body(record)
        }
        if stopped { throw Stopped() }
        return stoppedShort
    }

    private func makeDetail(_ record: UnsafeMutablePointer<bam1_t>) -> ReadDetail {
        let operations = Cigar.operations(of: record)
        let cigar = Cigar.string(operations)
        let (leading, trailing) = Cigar.softClips(operations)

        var line = kstring_t()
        var sam = ""
        if sam_format1(headerPointer, record, &line) >= 0, let text = line.s {
            sam = String(cString: text)
        }
        free(line.s)

        // Tags come from the formatted line, which avoids writing a second aux
        // decoder and always matches what samtools would print.
        let columns = sam.split(separator: "\t", omittingEmptySubsequences: false)
        let tags: [(String, String)] = columns.dropFirst(11).compactMap { column in
            // A tag can hold nothing, as XX:Z: does.
            let parts = column.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { return nil }
            return (parts[0], parts[2])
        }

        return ReadDetail(
            name: record.queryName,
            contig: referenceName(record.tid) ?? "*",
            position: Int(record.position),
            endPosition: Int(record.endPosition),
            mappingQuality: Int(record.mappingQuality),
            flag: record.flag,
            cigar: cigar,
            isReverse: record.isReverse,
            mateContig: referenceName(record.mateTid),
            matePosition: Int(record.matePosition),
            insertSize: Int(record.insertSize),
            leadingSoftClip: leading,
            trailingSoftClip: trailing,
            tags: tags,
            samLine: sam)
    }
}

public enum BasePlace: Equatable, Sendable {
    case aligned(Int)
    case clipped(Int)
    case inserted(after: Int)
}
