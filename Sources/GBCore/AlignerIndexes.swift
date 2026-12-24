import Foundation
#if canImport(os)
import os
#endif

/// The aligner indexes the Read pane's BWA and BWA + TARS and its Realign
/// card run with, locked to the pipeline's own resources: REX downloads each
/// into a folder of its own, laid out the same way every time, and runs a
/// fixed command against it. There is no index to build, pick or point at,
/// which is where Realign went wrong for people.
///
/// - BWA aligns with bwa against the pipeline's genome, with the classic bwa
///   index the pipeline ships for GRIDSS: bwa aligns as bwa-mem2 does, from a
///   smaller download and in a third of the memory.
/// - BWA + TARS aligns with bwa-mem2 against the RNA pipeline's genome with
///   transcripts, with its own bwa-mem2 index, FASTA and contig sidecar, each
///   file by the md5 the pipeline resources' DVC keeps it under, read with the
///   gcloud login from the DVC buckets named in Settings.
public enum AlignerIndexes {

    public enum Kind: String, CaseIterable, Sendable {
        case genome, transcripts

        /// The Read pane's button it serves.
        public var name: String { self == .genome ? "BWA" : "BWA + TARS" }
    }

    /// A file of the pipeline resources, as its .dvc file pins it.
    public struct DvcFile: Sendable, Hashable {
        public let name: String
        public let md5: String
        public let size: Int64
    }

    /// Where a download comes from.
    public enum Source: Sendable, Hashable, CustomStringConvertible {
        /// A .tar.gz over https holding the files in one folder, `folder`.
        case archive(url: String, folder: String)
        /// Files of the pipeline resources, from its DVC buckets.
        case dvc([DvcFile])

        public var description: String {
            switch self {
            case .archive(let url, _): url
            case .dvc(let files): "pipeline-resources " + files.map { "\($0.name) \($0.md5)" }.joined(separator: ", ")
            }
        }
    }

    /// The pipeline resources' DVC buckets as named in Settings.
    public static let chosenDvcBuckets = OSAllocatedUnfairLock<String>(initialState: "")

    /// The DVC buckets named in Settings, in the order they are tried. None
    /// is built in, as the pipeline resources' are not public.
    public static var dvcBuckets: [String] { buckets(named: chosenDvcBuckets.withLock { $0 }) }

    /// Bucket names as typed in a box: separated by commas or spaces, a
    /// gs:// before one and a / after it dropped.
    public static func buckets(named text: String) -> [String] {
        text.split { $0 == "," || $0.isWhitespace }.compactMap { name in
            var bucket = name.hasPrefix("gs://") ? name.dropFirst("gs://".count) : name
            while bucket.hasSuffix("/") { bucket = bucket.dropLast() }
            return bucket.isEmpty ? nil : String(bucket)
        }
    }

    /// Where DVC keeps a file in its bucket, by its md5.
    public static func dvcObject(_ md5: String) -> String {
        "files/md5/\(md5.prefix(2))/\(md5.dropFirst(2))"
    }

    public struct Spec: Sendable, Hashable, Identifiable {
        public let build: GenomeBuild
        public let kind: Kind
        public let source: Source
        /// The FASTA's file name, which is the index's prefix.
        public let fasta: String
        /// The files kept, as they are named in its folder.
        public let files: [String]
        /// TARS's contig sidecar, one of the files.
        public let sidecar: String?
        /// What the download comes to, said before it starts.
        public let bytes: Int64

        public var id: String { "\(build.rawValue) \(kind.rawValue)" }
        /// Its name where it is offered, as GRCh38, BWA.
        public var title: String { "GRCh\(build.rawValue), \(kind.name)" }
        /// Where it comes from, in a few words.
        public var origin: String {
            switch source {
            case .archive(let url, _): url
            case .dvc(let files): "The pipeline resources' DVC store, \(files.count) files, each checked by its md5"
            }
        }
        /// The aligner that reads it.
        public var tool: Realigner.Tool { kind == .genome ? .bwa : .bwaMem2 }
    }

    /// Oncoanalyser's copy of the pipeline's genomes, release 26.1.
    static let genomes = "https://data.oncoanalyser.com/r2/reference/dist/v1/genomes"

    public static let all: [Spec] = [
        genome(.v38, folder: "GRCh38_hmf", fasta: "GRCh38_masked_exclusions_alts_hlas.fasta", bytes: 7_710_000_000),
        transcripts(.v38, fasta: "GRCh38_masked_exclusions_alts_hlas.with_rna_contigs.fasta",
                    sidecar: "GRCh38_masked_exclusions_alts_hlas.38.contigs_mapping.tsv", [
            ("", "1d2841e4bc3426f005a63d07673d3ff3", 3_734_458_902),
            (".fai", "57de30f534df359ca8ff903319edf6bf", 162_057),
            (".0123", "8915fb8371db9a6c52ee3e31d7e366e5", 7_404_401_380),
            (".amb", "7a051008ea1fa38e3e6fd8fc3659ae61", 3_422_382),
            (".ann", "96a39837997ec3ed305ede7415a6fab5", 172_122),
            (".bwt.2bit.64", "5d748b517ed0a98396f7256bee509b25", 12_032_152_329),
            (".pac", "c812972a39538245d4fa07ace9bc4a2f", 925_550_174),
        ], sidecarFile: ("9d3a2b5e797558f3ddc41c5f45356aa5", 43_588_479)),
        genome(.v37, folder: "GRCh37_hmf", fasta: "Homo_sapiens.GRCh37.GATK.illumina.fasta", bytes: 7_550_000_000),
        transcripts(.v37, fasta: "Homo_sapiens.GRCh37.GATK.illumina.with_rna_contigs.fasta",
                    sidecar: "Homo_sapiens.GRCh37.GATK.illumina.37.contigs_mapping.tsv", [
            ("", "9c35cf1ee4bfc5cce2785b21745832a8", 3_485_068_661),
            (".fai", "606ac8e59c9fc383926284397b53d8ff", 1_738),
            (".0123", "6974c4e868bd787f490dfe876e0d8610", 6_866_946_958),
            (".amb", "36ba1dc14a897f8a9f9b93d141c2d982", 2_680_394),
            (".ann", "7e6d2fbe74c6fc4ca3efd7150b485bd8", 1_816),
            (".bwt.2bit.64", "a01557126d87042997fca8700282ed5a", 11_158_788_914),
            (".pac", "dd5a596262b754a27c2b51d7a727379e", 858_368_371),
        ], sidecarFile: ("18c7188d0c618ece5a75ba08f2c3396c", 32_170_677)),
    ]

    private static func genome(_ build: GenomeBuild, folder: String, fasta: String, bytes: Int64) -> Spec {
        Spec(build: build, kind: .genome,
             source: .archive(url: "\(genomes)/\(folder)/26.1/gridss_index-2.13.2.tar.gz", folder: "gridss_index-2.13.2"),
             fasta: fasta, files: Realigner.Tool.bwa.indexSuffixes.map { fasta + $0 }, sidecar: nil, bytes: bytes)
    }

    /// The RNA genome's files as pipeline-resources' reference_genome_rna
    /// pins them, and its contig mapping from hmftools/rna/contigs_mapping.
    private static func transcripts(_ build: GenomeBuild, fasta: String, sidecar: String,
                                    _ suffixes: [(suffix: String, md5: String, size: Int64)],
                                    sidecarFile: (md5: String, size: Int64)) -> Spec {
        let files = suffixes.map { DvcFile(name: fasta + $0.suffix, md5: $0.md5, size: $0.size) }
            + [DvcFile(name: sidecar, md5: sidecarFile.md5, size: sidecarFile.size)]
        return Spec(build: build, kind: .transcripts, source: .dvc(files), fasta: fasta, files: files.map(\.name),
                    sidecar: sidecar, bytes: files.reduce(0) { $0 + $1.size })
    }

    public static func spec(_ build: GenomeBuild, _ kind: Kind) -> Spec? {
        all.first { $0.build == build && $0.kind == kind }
    }

    /// `~/Library/Application Support/REX/Aligner Indexes`, or a test's own.
    nonisolated(unsafe) public static var root = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("REX/Aligner Indexes", isDirectory: true)

    /// Its folder: GRCh38/genome, GRCh38/transcripts.
    public static func folder(of spec: Spec) -> URL {
        root.appendingPathComponent("GRCh\(spec.build.rawValue)", isDirectory: true)
            .appendingPathComponent(spec.kind.rawValue, isDirectory: true)
    }

    /// Where a download is put together, moved into its folder once whole.
    public static func staging(of spec: Spec) -> URL {
        let folder = folder(of: spec)
        return folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".partial",
                                                                         isDirectory: true)
    }

    /// The prefix its aligner takes: the FASTA's path in its folder.
    public static func prefix(of spec: Spec) -> String {
        folder(of: spec).appendingPathComponent(spec.fasta).path
    }

    /// Written last, once every file is in and whole: what it came from.
    public static let marker = "downloaded"

    /// Whether it is downloaded and whole: its marker, for its source, and
    /// every file.
    public static func isReady(_ spec: Spec) -> Bool {
        let folder = folder(of: spec)
        guard let written = try? String(contentsOf: folder.appendingPathComponent(marker), encoding: .utf8),
              written.trimmingCharacters(in: .whitespacesAndNewlines) == spec.source.description else { return false }
        return spec.files.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// What its folder takes on disk.
    public static func bytesOnDisk(_ spec: Spec) -> Int64 {
        let folder = folder(of: spec)
        return spec.files.reduce(0) { total, name in
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path))?[.size]
            return total + ((size as? NSNumber)?.int64Value ?? 0)
        }
    }

    /// Moves a whole download into its folder, in place of what was there,
    /// and marks it downloaded. Every file must be in the staging folder, and
    /// none be one of `sources`.
    public static func install(_ spec: Spec, against sources: [String?]) throws {
        let staging = staging(of: spec), folder = folder(of: spec)
        for name in spec.files + [marker] {
            try ReadOnly.check(folder.appendingPathComponent(name).path, against: sources)
        }
        let missing = spec.files.filter { !FileManager.default.fileExists(atPath: staging.appendingPathComponent($0).path) }
        guard missing.isEmpty else {
            throw HtsError.ioFailed("The download is missing \(missing.joined(separator: ", ")).")
        }
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: staging, to: folder)
        try ReadOnly.write(Data(spec.source.description.utf8), to: folder.appendingPathComponent(marker).path, against: sources)
    }

    /// The program a locked run takes: the one packed in REX, else one found
    /// where Homebrew puts it, never one chosen in Settings.
    public static func executable(_ name: String) -> String? {
        let packed = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)").path
        if FileManager.default.isExecutableFile(atPath: packed) { return packed }
        return ["/opt/homebrew/bin", "/usr/local/bin"].map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
