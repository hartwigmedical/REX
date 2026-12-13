import Foundation
import GBCore

/// Where REX looks for reference and annotation data.
///
/// Nothing is hardcoded to one machine's layout. Locations come from, in order:
/// what the user set, an environment variable, the genes REX carries, and a
/// single configurable root that the conventional subdirectories hang off. A
/// colleague with a different layout sets the root once, or points at each
/// file directly.
enum ResourcePaths {

    enum Variable: String, CaseIterable {
        case root = "REX_RESOURCE_ROOT"
        case reference = "REX_REFERENCE"
        case ensembl = "REX_ENSEMBL_DIR"
        case driverPanel = "REX_DRIVER_PANEL"

        var value: String? {
            guard let raw = ProcessInfo.processInfo.environment[rawValue],
                  !raw.isEmpty else { return nil }
            return NSString(string: raw).expandingTildeInPath
        }
    }

    /// Subdirectories REX expects under the root, relative rather than absolute
    /// so the root is the only thing that has to be right.
    private enum Layout {
        static func referenceDirectories(root: String) -> [String] {
            ["data/rna/ref_genome/38", "data/rna/ref_genome/37",
             "reference_genome/38", "reference_genome/37",
             "ref_genome/38", "ref_genome/37",
             // A DVC resources checkout keeps its references a level deeper,
             // and that is where an aligner index is most likely to already be.
             "pipeline-resources/reference_genome/38",
             "pipeline-resources/reference_genome/37",
             "pipeline-resources/reference_genome_rna/38",
             "pipeline-resources/reference_genome_rna/37"].map { root + "/" + $0 }
        }

        static func ensembl(root: String, build: Int) -> [String] {
            ["common-resources-public/ensembl_data_cache/\(build)",
             "ensembl_data_cache/\(build)"].map { root + "/" + $0 }
        }

        static func driverPanel(root: String, build: Int) -> [String] {
            ["common-resources-public/gene_panel/\(build)/DriverGenePanel.\(build).tsv",
             "gene_panel/\(build)/DriverGenePanel.\(build).tsv"].map { root + "/" + $0 }
        }
    }

    /// Roots to search, in priority order.
    static func roots(configured: String) -> [String] {
        var out: [String] = []
        if !configured.isEmpty { out.append(NSString(string: configured).expandingTildeInPath) }
        if let fromEnvironment = Variable.root.value { out.append(fromEnvironment) }
        return out
    }

    /// Directories that might hold a reference FASTA.
    static func referenceDirectories(configuredRoot: String) -> [String] {
        roots(configured: configuredRoot).flatMap { Layout.referenceDirectories(root: $0) }
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Every FASTA with a .fai, under the configured roots.
    static func references(configuredRoot: String) -> [String] {
        var found: [String] = []
        if let explicit = Variable.reference.value { found.append(explicit) }

        found += referenceDirectories(configuredRoot: configuredRoot).flatMap(ReferenceFiles.fastas(in:))
        return found.filter(ReferenceFiles.isIndexed)
    }

    static func ensemblDirectory(configuredRoot: String, build: Int) -> String? {
        if let explicit = Variable.ensembl.value, GeneCatalog.isCacheDirectory(explicit) {
            return explicit
        }
        if let builtIn = builtInGenes(build: build), GeneCatalog.isCacheDirectory(builtIn) {
            return builtIn
        }
        for root in roots(configured: configuredRoot) {
            for candidate in Layout.ensembl(root: root, build: build)
            where GeneCatalog.isCacheDirectory(candidate) {
                return candidate
            }
        }
        return nil
    }

    static func driverPanel(configuredRoot: String, build: Int) -> String? {
        if let explicit = Variable.driverPanel.value,
           FileManager.default.fileExists(atPath: explicit) {
            return explicit
        }
        if let builtIn = builtInGenes(build: build).map({ "\($0)/DriverGenePanel.\(build).tsv" }),
           FileManager.default.fileExists(atPath: builtIn) {
            return builtIn
        }
        for root in roots(configured: configuredRoot) {
            for candidate in Layout.driverPanel(root: root, build: build)
            where FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func build(namedIn path: String) -> Int? {
        let url = URL(fileURLWithPath: path)
        if let build = Int(url.lastPathComponent), [37, 38].contains(build) { return build }
        return [37, 38].first { url.lastPathComponent.contains(".\($0).") }
    }

    static func builtInGenes(build: Int) -> String? {
        Bundle.main.resourcePath.map { "\($0)/Genes/\(build)" }
    }

    static func isBuiltIn(_ path: String) -> Bool {
        Bundle.main.resourcePath.map { path.hasPrefix("\($0)/Genes/") } ?? false
    }

    static let downloadCommands = """
        mkdir -p ~/hmf-resources/ref_genome/38 && cd ~/hmf-resources/ref_genome/38
        curl -O https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh38_hmf/26.1/GRCh38_masked_exclusions_alts_hlas.fasta
        curl -O https://data.oncoanalyser.com/r2/reference/dist/v1/genomes/GRCh38_hmf/26.1/samtools_index-1.16/GRCh38_masked_exclusions_alts_hlas.fasta.fai
        """

    /// What a search inside a chosen folder found of a reference genome.
    struct Found: Equatable {
        enum Place: Equatable {
            case missing
            case underRoot(String)
            case elsewhere(String)

            var path: String? {
                switch self {
                case .missing: nil
                case .underRoot(let path), .elsewhere(let path): path
                }
            }
        }

        struct Candidate: Equatable, Identifiable {
            let path: String
            let build: Int
            var id: String { path }
        }

        var root: String
        var reference = Place.missing
        var candidates: [Candidate] = []
        var unindexed: String?

        func apply(to preferences: inout Preferences) {
            let build = candidates.first { $0.path == reference.path }?.build
            switch reference {
            case .missing:
                break
            case .underRoot(let path):
                preferences.resourceRoot = root
                preferences.rememberReference(path, build: build)
            case .elsewhere(let path):
                preferences.rememberReference(path, build: build)
            }
        }
    }

    static func search(in folder: String, build: Int) -> Found {
        let fastas = ReferenceFiles.files(endingWith: ReferenceFiles.suffixes, under: folder, depth: 5)
        let candidates = fastas.filter(ReferenceFiles.isIndexed).compactMap { path in
            genomeBuild(ofFasta: path).map { Found.Candidate(path: path, build: $0) }
        }
        let ofBuild = candidates.filter { $0.build == build }
        guard let pick = ofBuild.count == 1 ? ofBuild.first : ofBuild.isEmpty && candidates.count == 1
                ? candidates.first : nil else {
            return Found(root: folder, candidates: candidates,
                         unindexed: candidates.isEmpty ? largestUnindexed(fastas) : nil)
        }
        let directory = (pick.path as NSString).deletingLastPathComponent
        for layout in Layout.referenceDirectories(root: "") where directory.hasSuffix(layout) {
            let root = String(directory.dropLast(layout.count))
            if reference(under: root) == pick.path {
                return Found(root: root, reference: .underRoot(pick.path), candidates: candidates)
            }
        }
        return Found(root: folder, reference: .elsewhere(pick.path), candidates: candidates)
    }

    static func references(for contigs: [(name: String, length: Int)], build: Int?, besideBam bamPath: String?,
                           preferences: Preferences, preferring inUse: String? = nil,
                           onMismatch: (String, [String: Int]) -> Void = { _, _ in }) -> [String] {
        let candidates = [inUse].compactMap { $0 } + preferences.referenceCandidates(besideBam: bamPath, build: build)
        return candidates.filter { candidate in
            // Read over the network to be checked, when it is tried.
            if BamReader.isRemote(candidate) { return true }
            guard ReferenceFiles.isIndexed(candidate) else { return false }
            guard !contigs.isEmpty else { return true }
            let lengths = ReferenceFiles.contigLengths(ofIndexed: candidate)
            let matches = ContigNames.agree(contigs, with: { lengths[$0] })
            if !matches, !lengths.isEmpty { onMismatch(candidate, lengths) }
            return matches
        }
    }

    static func reference(of preferences: Preferences) -> String? {
        preferences.referenceCandidates(besideBam: nil).first(where: ReferenceFiles.isIndexed)
    }

    private static func reference(under root: String) -> String? {
        Layout.referenceDirectories(root: root).flatMap(ReferenceFiles.fastas(in:))
            .first(where: ReferenceFiles.isIndexed)
    }

    static func genomeBuild(ofFasta path: String) -> Int? {
        guard let handle = FileHandle(forReadingAtPath: path + ".fai") else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 1 << 16)) ?? Data(), as: UTF8.self)
        let contigs = head.split(separator: "\n").compactMap { line -> (name: String, length: Int)? in
            let fields = line.split(separator: "\t")
            guard fields.count > 1, let length = Int(fields[1]) else { return nil }
            return (String(fields[0]), length)
        }
        return GenomeBuild.infer(contigs: contigs)?.rawValue
    }

    private static func largestUnindexed(_ fastas: [String]) -> String? {
        fastas.filter { !ReferenceFiles.isIndexed($0) }
            .map { (path: $0, size: ((try? FileManager.default.attributesOfItem(atPath: $0))?[.size] as? Int) ?? 0) }
            .filter { $0.size >= 1 << 30 }
            .max { $0.size < $1.size }?.path
    }
}
