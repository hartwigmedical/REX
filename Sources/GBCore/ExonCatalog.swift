import Foundation

public struct Exon: Sendable, Hashable {
    public let rank: Int
    public let start: Int
    public let end: Int
    public let codingStart: Int
    public let codingEnd: Int
}

public struct Transcript: Sendable, Hashable {
    public let geneId: String
    public let name: String
    public let biotype: String
    public let start: Int
    public let end: Int
    public let isForward: Bool
    public let isCanonical: Bool
    public let exons: [Exon]
    /// Its RefSeq counterpart, as NM_000546, when Ensembl names one.
    public var refSeq = ""
    /// Its MANE status, on GRCh38, when it has one.
    public var mane: Mane?

    /// The transcripts NCBI and Ensembl agree on for a gene: one Select for
    /// each, and a Plus Clinical beside it where variants are reported on
    /// another.
    public enum Mane: String, Sendable, Hashable {
        case select = "MANE Select"
        case plusClinical = "MANE Plus Clinical"
    }
}

/// Exon structures from `ensembl_trans_exon_data.csv`.
///
/// The file is ~200 MB, so it is never read whole. Rows are grouped by gene, so
/// one pass records each gene's byte range and later lookups seek straight to it.
public final class ExonCatalog: @unchecked Sendable {

    private let path: String
    private var ranges: [String: (offset: UInt64, length: Int)] = [:]
    /// Each MANE transcript's status, by its Ensembl ID.
    private var mane: [String: Transcript.Mane] = [:]
    private let handle: FileHandle
    /// Lookups come from several tasks at once as the view moves, and a seek
    /// then a read on one handle is two steps: another lookup's seek between
    /// them gave a gene some other gene's exons.
    private let reading = NSLock()

    public var indexedGenes: Int { ranges.count }

    /// - Parameter mane: a table of MANE transcripts and their status, by
    ///   default the one beside the exons, as REX packs its GRCh38 genes.
    public init(directory: String, mane manePath: String? = nil) throws {
        path = directory + "/ensembl_trans_exon_data.csv"
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw HtsError.ioFailed("no ensembl_trans_exon_data.csv in \(directory)")
        }
        self.handle = handle
        try buildIndex()
        if let text = try? String(contentsOfFile: manePath ?? directory + "/mane.tsv", encoding: .utf8) {
            mane = Self.maneStatuses(text)
        }
    }

    /// Statuses from a table of transcript and status, one a line.
    static func maneStatuses(_ text: String) -> [String: Transcript.Mane] {
        var statuses: [String: Transcript.Mane] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            if fields.count >= 2, let status = Transcript.Mane(rawValue: String(fields[1])) {
                statuses[String(fields[0])] = status
            }
        }
        return statuses
    }

    deinit { try? handle.close() }

    private func buildIndex() throws {
        let newline = UInt8(ascii: "\n")
        let comma = UInt8(ascii: ",")
        var offset: UInt64 = 0
        var currentGene: String?
        var geneStart: UInt64 = 0
        var carry = [UInt8]()

        while true {
            guard let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty else { break }
            // Where the working buffer starts in the file. The leftover from the
            // previous chunk sits in front of it, so the buffer begins that many
            // bytes earlier than the file offset reached so far.
            let bufferOrigin = offset - UInt64(carry.count)
            var bytes = carry
            bytes.append(contentsOf: chunk)
            carry.removeAll(keepingCapacity: true)

            var lineStart = 0
            for i in 0..<bytes.count where bytes[i] == newline {
                let line = bytes[lineStart..<i]
                let absolute = bufferOrigin + UInt64(lineStart)

                if let field = line.firstIndex(of: comma) {
                    let gene = String(decoding: line[line.startIndex..<field], as: UTF8.self)
                    if gene != currentGene {
                        if let previous = currentGene {
                            ranges[previous] = (geneStart, Int(absolute - geneStart))
                        }
                        currentGene = gene
                        geneStart = absolute
                    }
                }
                lineStart = i + 1
            }
            carry = Array(bytes[lineStart...])
            offset += UInt64(chunk.count)
        }

        if let previous = currentGene {
            ranges[previous] = (geneStart, Int(offset - geneStart))
        }
        ranges.removeValue(forKey: "GeneId")
    }

    /// Transcripts for a gene, canonical first.
    public func transcripts(forGene geneId: String) -> [Transcript] {
        guard let range = ranges[geneId] else { return [] }
        guard let data = try? reading.withLock({ () -> Data? in
            try handle.seek(toOffset: range.offset)
            return try handle.read(upToCount: range.length)
        }) else { return [] }

        var exonsByTranscript: [String: [Exon]] = [:]
        var meta: [String: (String, String, Int, Int, Bool, Bool)] = [:]
        var refSeqs: [String: String] = [:]

        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let c = line.split(separator: ",", omittingEmptySubsequences: false)
            guard c.count >= 15,
                  let transStart = Int(c[6]), let transEnd = Int(c[7]),
                  let rank = Int(c[8]), let exonStart = Int(c[9]), let exonEnd = Int(c[10])
            else { continue }

            let transcriptId = String(c[3])
            meta[transcriptId] = (String(c[4]), String(c[5]), transStart, transEnd,
                                  c[2] == "1", c[1] == c[3])
            if c.count > 15, !c[15].isEmpty { refSeqs[transcriptId] = String(c[15]) }
            exonsByTranscript[transcriptId, default: []].append(
                Exon(rank: rank, start: exonStart, end: exonEnd,
                     codingStart: Int(c[13]) ?? 0, codingEnd: Int(c[14]) ?? 0))
        }

        return exonsByTranscript.compactMap { transcriptId, exons in
            guard let info = meta[transcriptId] else { return nil }
            var transcript = Transcript(geneId: geneId, name: info.0, biotype: info.1,
                                        start: info.2, end: info.3, isForward: info.4,
                                        isCanonical: info.5,
                                        exons: exons.sorted { $0.start < $1.start })
            transcript.refSeq = refSeqs[transcriptId] ?? ""
            transcript.mane = mane[info.0]
            return transcript
        }
        .sorted { $0.isCanonical && !$1.isCanonical }
    }

    public func canonicalTranscript(forGene geneId: String) -> Transcript? {
        let all = transcripts(forGene: geneId)
        return all.first { $0.isCanonical } ?? all.first
    }

    /// The transcripts the gene track draws for a gene: its MANE Select, else
    /// its canonical, then each MANE Plus Clinical, on a line of its own.
    public func shownTranscripts(forGene geneId: String) -> [Transcript] {
        let all = transcripts(forGene: geneId)
        guard let main = all.first(where: { $0.mane == .select }) ?? all.first(where: \.isCanonical) ?? all.first
        else { return [] }
        return [main] + all.filter { $0.mane == .plusClinical && $0.name != main.name }.sorted { $0.start < $1.start }
    }
}
