import Foundation
import GBCore

/// A page of a window's rows as the browser draws them, in one buffer it reads
/// in place, so neither the server nor the browser parses a read. Little-endian
/// and every section 4-byte aligned, in this order:
///
///     UInt32  header length, then the header's JSON, padded with spaces
///     Int32   start, end, row, drawnFrom, drawnTo, mateAhead, insertSize   n each
///     UInt32  hashHigh, hashLow, cigarHash                                 n each
///     Int32   segmentOffsets, markOffsets                                  n + 1 each
///     Int32   segmentStart, segmentEnd, segmentQuery, segmentLength        m each
///     Int32   markPosition                                                 k
///     Int32   coverage                                                     c
///     UInt8   colours, RGBA, alpha 0 where the colour scheme decides       4n
///     UInt16  flag                                                         n
///     UInt8   mapq, facing, mateChromosome, group, hardClips               n each
///     UInt8   segmentOperation, as CIGAR letters                           m
///     UInt8   markBase, as ASCII, then markKind, then markQuality         k each
///
/// A mark's kind has `markInClip`, `markMismatch` and `markInserted` set as it
/// is: an inserted base sits at the site its insertion opens before, in the
/// order the read has them.
///     UInt8   reference, as the FASTA holds it                             r
///     UInt8   segmentQuality                                               q
///
/// `segmentQuality` is how sure an Ultima read is of each of its insertions
/// and deletions, as `IndelQuality` gives it, 255 for any other segment or
/// read. It is there, q being m, only when a read of the page keeps its t0,
/// which a read does with an insertion or a deletion while bases are loaded;
/// else q is 0. The header's `indelQualities` says which.
/// UInt16 and UInt8 sections are padded to 4 bytes. `mateAhead` is -1 unless
/// the mate is mapped further along the same contig. `mateChromosome` is 0 for
/// no mapped mate, 254 for one on this contig, 255 for another contig that is
/// not a numbered chromosome, else that chromosome, X 23 and Y 24. `group` is
/// 255 for none. `hardClips` has 1 for a hard clip on the left, 2 on the right.
/// `cigarHash` is a read's CIGAR as RecordKey has it, for the browser to tell
/// apart two of its alignments that start together with the same flags.
enum WebWindowEncoder {
    /// What the bases of a read are drawn as, as desktop REX's Bases and
    /// Inside a clip settings say.
    struct Bases {
        var all = false
        /// Inside a soft clip: nothing (a band), its mismatches, or every base.
        var clips = Clips.mismatches
        /// Each inserted base too, for Expand insertions to draw in its column.
        var insertions = false
        enum Clips: String { case band, mismatches, all }
    }

    /// A base drawn on a read: in a soft clip, and whether it differs from the
    /// reference, which is all that is drawn zoomed out.
    static let markInClip: UInt8 = 1
    static let markMismatch: UInt8 = 2
    static let markInserted: UInt8 = 4

    /// `chromosomes` gives each contig's chromosome number by tid, as `mateChromosome` writes it. `extras` is
    /// merged into the header once the columns are built, so work for it can run beside theirs.
    static func encode(window: AlignmentWindow, indices: [Int], rows: [Int32], header: [String: Any],
                       coverage: [Int32], reference: [UInt8]?, referenceStart: Int, bases: Bases?,
                       chromosomes: [UInt8], extras: () -> [String: Any] = { [:] }) throws -> Data {
        assert(1.littleEndian == 1, "the browser reads the columns as little-endian")
        let started = Date()
        let n = indices.count
        // Worked out in pieces on several cores and joined in order. Past eight it goes little faster.
        // Nothing here may retain one of the window's arrays, or the reference, for each read: that is one count
        // for every core to contend for, and took more of the time than the writing did.
        let pieceCount = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount, n / 2_000))
        let pieces = Pieces(count: pieceCount)
        let marksIndels = indices.contains { window.keepsT0($0) }
        let referenceBases = reference ?? []
        DispatchQueue.concurrentPerform(iterations: pieceCount) { p in
            let slots = (p * n / pieceCount)..<((p + 1) * n / pieceCount)
            // One buffer for every read's segments, and one for its bases.
            var piece = Piece(reserving: slots.count), segments: [AlignmentWindow.Segment] = [], calls: [UInt8] = []
            for slot in slots {
                let i = indices[slot]
                piece.start.append(window.start[i]); piece.end.append(window.end[i]); piece.row.append(rows[slot])
                piece.drawnFrom.append(window.drawnFrom[i]); piece.drawnTo.append(window.drawnTo[i])
                piece.mateAhead.append(window.mateAhead(i) ?? -1); piece.insertSize.append(window.insertSize[i])
                piece.hashHigh.append(UInt32(truncatingIfNeeded: window.nameHash[i] >> 32))
                piece.hashLow.append(UInt32(truncatingIfNeeded: window.nameHash[i]))
                piece.cigarHash.append(window.recordKey(i).cigar)
                piece.flag.append(window.flag[i]); piece.mapq.append(window.mapq[i])
                piece.facing.append(UInt8(window.pairFacing(i).rawValue))
                let mateTid = Int(window.mateTid[i])
                piece.mateChromosome.append(!window.hasMappedMate(i) ? 0 : window.mateTid[i] == window.tidOfWindow ? 254
                    : mateTid < chromosomes.count ? chromosomes[mateTid] : 255)
                let groupIndex = window.groupOf.indices.contains(i) ? Int(window.groupOf[i]) : -1
                piece.group.append(groupIndex >= 0 && groupIndex < 255 ? UInt8(groupIndex) : 255)
                let hard = window.hardClippedEnds(i)
                piece.hardClips.append((hard.leading ? 1 : 0) | (hard.trailing ? 2 : 0))
                // A tag rule or a colour expression is about this read, so it beats
                // the colour scheme, as on the desktop.
                if let colour = window.expressionColour(for: i) ?? window.rule(for: i).flatMap({
                    $0 < window.ruleColours.count ? window.ruleColours[$0] : nil }) {
                    piece.colours.append(byte(colour.red)); piece.colours.append(byte(colour.green))
                    piece.colours.append(byte(colour.blue)); piece.colours.append(255)
                } else {
                    piece.colours.append(contentsOf: repeatElement(0, count: 4))
                }
                var loaded = false
                // The read's next base, for a deletion's quality: the one after it.
                let keepsT0 = marksIndels && window.keepsT0(i)
                var nextBase = 0
                window.segments(i, includeSoftClips: true, into: &segments)
                for segment in segments {
                    piece.segmentStart.append(Int32(segment.referenceStart)); piece.segmentEnd.append(Int32(segment.referenceEnd))
                    piece.segmentQuery.append(Int32(segment.queryStart)); piece.segmentLength.append(Int32(segment.queryLength))
                    piece.segmentOperation.append(segment.operation.letter.utf8.first ?? UInt8(ascii: "?"))
                    // Inserted bases are drawn without a reference; the rest are told from it.
                    if let bases, reference != nil || bases.insertions && segment.operation == .insertion {
                        if !loaded { window.bases(i, into: &calls); loaded = true }
                        marks(window, i, segment, calls, bases, referenceBases, referenceStart, &piece)
                    }
                    if marksIndels {
                        piece.segmentQuality.append(keepsT0 ? indelQuality(window, i, segment, nextBase: nextBase) : 255)
                    }
                    if segment.queryStart >= 0, segment.queryLength > 0 { nextBase = segment.queryStart + segment.queryLength }
                }
                piece.segmentCounts.append(Int32(piece.segmentStart.count)); piece.markCounts.append(Int32(piece.markPosition.count))
            }
            pieces.store(piece, at: p)
        }
        var joined = Piece(), segmentOffsets: [Int32] = [0], markOffsets: [Int32] = [0]
        for piece in pieces.all {
            let segmentBase = Int32(joined.segmentStart.count), markBase = Int32(joined.markPosition.count)
            segmentOffsets += piece.segmentCounts.map { $0 + segmentBase }; markOffsets += piece.markCounts.map { $0 + markBase }
            joined.append(piece)
        }

        var header = header
        header["encodeMs"] = Date().timeIntervalSince(started) * 1000
        header.merge(extras()) { _, new in new }
        header["reads"] = n; header["segments"] = joined.segmentStart.count; header["marks"] = joined.markPosition.count
        header["coverageLength"] = coverage.count; header["referenceLength"] = reference?.count ?? 0
        header["indelQualities"] = joined.segmentQuality.count
        var headerBytes = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
        while (headerBytes.count + 4) % 4 != 0 { headerBytes.append(UInt8(ascii: " ")) }
        var out = Data(capacity: 4 + headerBytes.count + n * 84 + joined.segmentStart.count * 17 + joined.markPosition.count * 6
                       + coverage.count * 4 + (reference?.count ?? 0) + joined.segmentQuality.count + 64)
        func append<T: FixedWidthInteger>(_ values: [T]) {
            values.withUnsafeBytes { out.append(contentsOf: $0) }
            while out.count % 4 != 0 { out.append(0) }
        }
        append([UInt32(headerBytes.count)])
        out.append(headerBytes)
        let c = joined
        for column in [c.start, c.end, c.row, c.drawnFrom, c.drawnTo, c.mateAhead, c.insertSize] { append(column) }
        append(c.hashHigh); append(c.hashLow); append(c.cigarHash)
        append(segmentOffsets); append(markOffsets)
        for column in [c.segmentStart, c.segmentEnd, c.segmentQuery, c.segmentLength] { append(column) }
        append(c.markPosition); append(coverage); append(c.colours)
        append(c.flag)
        for column in [c.mapq, c.facing, c.mateChromosome, c.group, c.hardClips, c.segmentOperation, c.markBase, c.markKind, c.markQuality] { append(column) }
        append(reference ?? [])
        append(c.segmentQuality)
        return out
    }

    /// One core's share of the columns, in read order.
    private struct Piece {
        var start: [Int32] = [], end: [Int32] = [], row: [Int32] = [], drawnFrom: [Int32] = [], drawnTo: [Int32] = []
        var mateAhead: [Int32] = [], insertSize: [Int32] = [], hashHigh: [UInt32] = [], hashLow: [UInt32] = []
        var cigarHash: [UInt32] = []
        var flag: [UInt16] = [], mapq: [UInt8] = [], facing: [UInt8] = [], mateChromosome: [UInt8] = [], group: [UInt8] = []
        var hardClips: [UInt8] = [], colours: [UInt8] = []
        var segmentStart: [Int32] = [], segmentEnd: [Int32] = [], segmentQuery: [Int32] = [], segmentLength: [Int32] = []
        var segmentOperation: [UInt8] = [], segmentCounts: [Int32] = [], segmentQuality: [UInt8] = []
        var markPosition: [Int32] = [], markBase: [UInt8] = [], markKind: [UInt8] = [], markQuality: [UInt8] = [], markCounts: [Int32] = []

        init() {}

        init(reserving count: Int) {
            for column in [\Piece.start, \.end, \.row, \.drawnFrom, \.drawnTo, \.mateAhead, \.insertSize, \.segmentStart, \.segmentEnd,
                           \.segmentQuery, \.segmentLength, \.segmentCounts, \.markCounts] {
                self[keyPath: column].reserveCapacity(count + count / 4)
            }
            for column in [\Piece.mapq, \.facing, \.mateChromosome, \.group, \.hardClips, \.segmentOperation] {
                self[keyPath: column].reserveCapacity(count + count / 4)
            }
            hashHigh.reserveCapacity(count); hashLow.reserveCapacity(count); cigarHash.reserveCapacity(count)
            flag.reserveCapacity(count); colours.reserveCapacity(4 * count)
        }

        mutating func append(_ other: Piece) {
            start += other.start; end += other.end; row += other.row; drawnFrom += other.drawnFrom; drawnTo += other.drawnTo
            mateAhead += other.mateAhead; insertSize += other.insertSize; hashHigh += other.hashHigh; hashLow += other.hashLow; cigarHash += other.cigarHash
            flag += other.flag; mapq += other.mapq; facing += other.facing; mateChromosome += other.mateChromosome
            group += other.group; hardClips += other.hardClips; colours += other.colours
            segmentStart += other.segmentStart; segmentEnd += other.segmentEnd; segmentQuery += other.segmentQuery
            segmentLength += other.segmentLength; segmentOperation += other.segmentOperation; segmentQuality += other.segmentQuality
            markPosition += other.markPosition; markBase += other.markBase; markKind += other.markKind; markQuality += other.markQuality
        }
    }

    /// Each piece written by one core into its own slot.
    private final class Pieces: @unchecked Sendable {
        private let slots: UnsafeMutablePointer<Piece>
        private let count: Int
        init(count: Int) {
            self.count = count
            slots = .allocate(capacity: count)
            slots.initialize(repeating: Piece(), count: count)
        }
        deinit { slots.deinitialize(count: count); slots.deallocate() }
        func store(_ piece: Piece, at index: Int) { slots[index] = piece }
        var all: [Piece] { Array(UnsafeBufferPointer(start: slots, count: count)) }
    }

    private static func byte(_ value: Double) -> UInt8 {
        // A colour expression can compute anything, NaN included.
        value.isFinite ? UInt8(max(0, min(255, (value * 255).rounded()))) : 0
    }

    /// How sure an Ultima read is of an insertion, by its least sure base, or
    /// of a deletion, by the base after it, the lower of its quality and t0,
    /// as desktop REX marks them; 255 for any other segment, or none to say.
    private static func indelQuality(_ window: AlignmentWindow, _ i: Int, _ segment: AlignmentWindow.Segment,
                                     nextBase: Int) -> UInt8 {
        let quality: Int?
        switch segment.operation {
        case .insertion:
            quality = IndelQuality.insertion((0..<segment.queryLength).lazy.map {
                window.quality(i, queryOffset: segment.queryStart + $0)
            })
        case .deletion:
            quality = IndelQuality.deletion(quality: window.quality(i, queryOffset: nextBase),
                                            t0: window.t0(i, queryOffset: nextBase))
        default:
            quality = nil
        }
        return quality.map { UInt8(clamping: min(254, $0)) } ?? 255
    }

    /// The bases of one segment worth drawing: those that differ from the
    /// reference, or with All bases every one, and in a soft clip as its own
    /// setting says. Case is folded, as soft-masked reference is lowercase.
    private static func marks(_ window: AlignmentWindow, _ i: Int, _ segment: AlignmentWindow.Segment, _ calls: [UInt8], _ bases: Bases,
                              _ reference: [UInt8], _ referenceStart: Int, _ piece: inout Piece) {
        let inClip = segment.operation == .softClip
        switch segment.operation {
        case .match, .equal, .diff, .softClip: break
        case .insertion where bases.insertions:
            for offset in 0..<segment.queryLength {
                let query = segment.queryStart + offset
                piece.markPosition.append(Int32(segment.referenceStart))
                piece.markBase.append(query >= 0 && query < calls.count ? calls[query] : UInt8(ascii: "N"))
                piece.markKind.append(markInserted)
                piece.markQuality.append(window.quality(i, queryOffset: query) ?? 255)
            }
            return
        default: return
        }
        if inClip && bases.clips == .band || reference.isEmpty { return }
        let everyBase = inClip ? bases.clips == .all : bases.all
        for offset in 0..<(segment.referenceEnd - segment.referenceStart) {
            let position = segment.referenceStart + offset, at = position - referenceStart, query = segment.queryStart + offset
            guard at >= 0, at < reference.count else { continue }
            let call = query >= 0 && query < calls.count ? calls[query] : UInt8(ascii: "N")
            let mismatch = (call | 0x20) != (reference[at] | 0x20)
            guard mismatch || everyBase else { continue }
            piece.markPosition.append(Int32(position)); piece.markBase.append(call)
            piece.markKind.append((inClip ? markInClip : 0) | (mismatch ? markMismatch : 0))
            piece.markQuality.append(window.quality(i, queryOffset: query) ?? 255)
        }
    }
}
