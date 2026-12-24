import Foundation
import GBCore

/// The references the web UI reads with. The locked one first: HMF's GRCh38
/// at the address SETUP.md downloads it from, with its index at another
/// address. REX_WEB_REFERENCE and REX_WEB_REFERENCE_INDEX put a copy elsewhere
/// in its place, for working offline and for tests, and Load Genome a FASTA of
/// the person's own, only when the server was started allowing it. A BAM whose
/// contigs agree with it by length gets it. Any other gets HMF's reference of
/// its own build, GRCh37 or GRCh38, when they agree with that, as desktop REX
/// keeps one for each build; else it has none.
enum WebReferences {
    static let grch38 = "https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh38_hmf/26.1/GRCh38_masked_exclusions_alts_hlas.fasta"
    static let grch38Index = "https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh38_hmf/26.1/samtools_index-1.16/GRCh38_masked_exclusions_alts_hlas.fasta.fai"
    static let grch37 = "https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh37_hmf/26.1/Homo_sapiens.GRCh37.GATK.illumina.fasta"
    static let grch37Index = "https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh37_hmf/26.1/samtools_index-1.16/Homo_sapiens.GRCh37.GATK.illumina.fasta.fai"

    /// HMF's reference of a build, for a BAM the locked one is not for:
    /// REX_WEB_REFERENCE_37 or REX_WEB_REFERENCE_38, with _INDEX after it for
    /// its index, put a copy elsewhere in its place.
    static func hmf(build: Int) -> (path: String, index: String?)? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["REX_WEB_REFERENCE_\(build)"], !path.isEmpty {
            return (path, environment["REX_WEB_REFERENCE_\(build)_INDEX"].flatMap { $0.isEmpty ? nil : $0 })
        }
        switch build {
        case 37: return (grch37, grch37Index)
        case 38: return (grch38, grch38Index)
        default: return nil
        }
    }

    private static let chosen = NSLock()
    nonisolated(unsafe) private static var loaded: (path: String, index: String?)?

    /// Whether Load Genome may replace the locked reference: REX_WEB_CUSTOM_GENOMES=1, which the server sets.
    static var allowsGenomes: Bool { ProcessInfo.processInfo.environment["REX_WEB_CUSTOM_GENOMES"] == "1" }

    /// A FASTA with its .fai beside it, as desktop REX's Load Genome takes one, or one by URL, as its Load Genome from
    /// URL does: a gs:// FASTA, or a signed URL with its .fai's own signed URL.
    static func load(_ path: String, index: String? = nil) {
        chosen.lock(); defer { chosen.unlock() }
        loaded = (path, index)
    }

    static var locked: (path: String, index: String?) {
        chosen.lock()
        let genome = loaded
        chosen.unlock()
        if let genome { return genome }
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["REX_WEB_REFERENCE"], !path.isEmpty else { return (grch38, grch38Index) }
        return (path, environment["REX_WEB_REFERENCE_INDEX"].flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// A reference read in blocks and kept, so panning about a locus reads it
/// once: over the network each read is a round trip. Safe to read from one
/// thread while another waits on it.
final class WebReferenceBlocks: @unchecked Sendable {
    static let blockSize = 1 << 18
    private static let keptBlocks = 64

    let path: String
    let indexPath: String?
    let contigs: [(name: String, length: Int)]
    private let sequence: ReferenceSequence
    private let lengths: [String: Int]
    private var blocks: [String: [UInt8]] = [:]
    private var order: [String] = []
    private let lock = NSLock()

    init(path: String, indexPath: String?) throws {
        self.path = path
        self.indexPath = indexPath
        sequence = try ReferenceSequence(path: path, indexPath: indexPath)
        contigs = sequence.contigs
        lengths = Dictionary(contigs.map { ($0.name, $0.length) }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether a BAM's contigs are this reference's, by name either way of
    /// spelling chr and by length.
    func agrees(with contigs: [(name: String, length: Int)]) -> Bool {
        ContigNames.agree(contigs, with: { self.lengths[$0] })
    }

    /// This reference's name for a BAM's contig.
    func contig(for name: String) -> String? {
        ContigNames.spellings(of: name).first { lengths[$0] != nil }
    }

    /// Bases as the FASTA holds them for a 0-based half-open interval, cut
    /// short at the contig's end, or nil when the contig is not in it.
    func bases(contig name: String, start: Int, end: Int) -> [UInt8]? {
        lock.lock()
        defer { lock.unlock() }
        guard let contig = contig(for: name), let length = lengths[contig] else { return nil }
        let from = max(0, start), to = min(end, length)
        guard from < to else { return [] }
        var out: [UInt8] = []
        out.reserveCapacity(to - from)
        for block in (from / Self.blockSize)...((to - 1) / Self.blockSize) {
            let blockStart = block * Self.blockSize
            guard let bases = load(contig, block: block, length: length) else { return nil }
            let a = max(from, blockStart) - blockStart, b = min(to, blockStart + bases.count) - blockStart
            if a < b { out.append(contentsOf: bases[a..<b]) }
        }
        return out
    }

    private func load(_ contig: String, block: Int, length: Int) -> [UInt8]? {
        let key = "\(contig):\(block)"
        if let kept = blocks[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return kept
        }
        let start = block * Self.blockSize
        guard let bases = sequence.bases(contig: contig, start: start, end: min(length, start + Self.blockSize)) else { return nil }
        blocks[key] = bases
        order.append(key)
        if order.count > Self.keptBlocks { blocks[order.removeFirst()] = nil }
        return bases
    }
}
