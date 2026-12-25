import Foundation
import GBCore

/// Where the web engine finds the genes desktop REX carries, in the order the
/// desktop looks: the environment, the person's settings, the genes packed
/// beside the engine or in an installed REX, then the resource root's
/// conventional folders.
enum WebResources {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    private static func expanded(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return NSString(string: path).expandingTildeInPath
    }

    /// What the web page's Settings chose, ahead of desktop REX's own.
    private static let chosen = NSLock()
    nonisolated(unsafe) private static var resourceRoot: String?
    nonisolated(unsafe) private static var ensembl: String?
    nonisolated(unsafe) private static var driverPanel: String?

    static func configure(resourceRoot: String?, ensembl: String?, driverPanel: String?) {
        chosen.lock(); defer { chosen.unlock() }
        (self.resourceRoot, self.ensembl, self.driverPanel) = (expanded(resourceRoot), expanded(ensembl), expanded(driverPanel))
    }

    private static var picked: (root: String?, ensembl: String?, driverPanel: String?) {
        chosen.lock(); defer { chosen.unlock() }
        return (resourceRoot, ensembl, driverPanel)
    }

    /// Folders that might hold a reference FASTA to realign against: the locked reference's, when it is a copy on
    /// this Mac, then the resource roots' conventional ones.
    static func referenceDirectories() -> [String] {
        let locked = WebReferences.locked.path
        let beside = locked.contains("://") ? [] : [URL(fileURLWithPath: locked).deletingLastPathComponent().path]
        var seen = Set<String>()
        return (beside + roots.flatMap(ReferenceFiles.resourceDirectories(root:)))
            .filter { FileManager.default.fileExists(atPath: $0) && seen.insert($0).inserted }
    }

    /// Desktop REX's own choices, read and never written.
    static var settings: [String: Any] {
        let url = environment["REX_SETTINGS_PATH"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("REX/settings.json")
        return (try? Data(contentsOf: url)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
    }

    /// Folders holding the genes an app carries: beside this engine, in a
    /// packed app's Resources, and in an installed desktop REX.
    static func builtInGenes(build: Int) -> [String] {
        let engine = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        var apps = [engine.appendingPathComponent("Genes"), engine.appendingPathComponent("../Resources/Genes")].map(\.path)
        for folder in ["/Applications", NSHomeDirectory() + "/Applications"] {
            for app in ["REX PROD.app", "REX.app"] { apps.append("\(folder)/\(app)/Contents/Resources/Genes") }
        }
        return apps.map { "\($0)/\(build)" }
    }

    private static var roots: [String] {
        [picked.root, expanded(settings["resourceRoot"] as? String), expanded(environment["REX_RESOURCE_ROOT"])].compactMap { $0 }
    }

    static func ensemblDirectory(build: Int) -> String? {
        // A folder named for the other build, as genes/37, stands for this one's beside it, genes/38: a server names one.
        let ofBuild = { (path: String) -> String in
            let folder = URL(fileURLWithPath: path)
            guard let named = Int(folder.lastPathComponent), named != build else { return path }
            return folder.deletingLastPathComponent().appendingPathComponent("\(build)").path
        }
        let chosen = [picked.ensembl, expanded(environment["REX_ENSEMBL_DIR"]), expanded(settings["ensemblDirectory"] as? String)]
            .compactMap { $0 }.map(ofBuild)
        let conventional = roots.flatMap { root in
            ["common-resources-public/ensembl_data_cache/\(build)", "ensembl_data_cache/\(build)"].map { root + "/" + $0 }
        }
        return (chosen + builtInGenes(build: build) + conventional).first(where: GeneCatalog.isCacheDirectory)
    }

    static func driverPanel(build: Int, genes directory: String) -> String? {
        let candidates = [picked.driverPanel, expanded(environment["REX_DRIVER_PANEL"]), expanded(settings["driverPanelPath"] as? String),
                          directory + "/DriverGenePanel.\(build).tsv"].compactMap { $0 }
            + roots.flatMap { root in
                ["common-resources-public/gene_panel/\(build)/DriverGenePanel.\(build).tsv",
                 "gene_panel/\(build)/DriverGenePanel.\(build).tsv"].map { root + "/" + $0 }
            }
        // One named for the other build, as DriverGenePanel.37.tsv, is passed over, as desktop REX does.
        let other = build == 37 ? ".38." : ".37."
        return candidates.first { !($0 as NSString).lastPathComponent.contains(other) && FileManager.default.fileExists(atPath: $0) }
    }

    /// MANE's statuses, packed with the GRCh38 genes, else in this repository's Resources.
    static func mane(build: Int, genes directory: String) -> String? {
        guard build == 38 else { return nil }
        if FileManager.default.fileExists(atPath: directory + "/mane.tsv") { return directory + "/mane.tsv" }
        // A development engine sits a few folders down the repository, whose Resources hold the MANE list.
        var folder = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<5 {
            folder.deleteLastPathComponent()
            let resources = folder.appendingPathComponent("Resources").path
            if let found = (try? FileManager.default.contentsOfDirectory(atPath: resources))?
                .filter({ $0.hasPrefix("MANE.GRCh38.") && $0.hasSuffix(".tsv") }).sorted().last {
                return resources + "/" + found
            }
        }
        return nil
    }
}

/// One build's genes: the catalogue at once, the exons on another thread, as
/// they are a large table. Until the exons are in, a gene draws as its span.
final class WebGenes: @unchecked Sendable {
    let build: Int
    let directory: String
    let catalog: GeneCatalog
    let vdj: [Gene]
    private var exonCatalog: ExonCatalog?
    private var loading = true
    private let lock = NSLock()

    init(build: Int, directory: String) throws {
        self.build = build
        self.directory = directory
        catalog = try GeneCatalog(directory: directory)
        if let panel = WebResources.driverPanel(build: build, genes: directory) { catalog.applyDriverPanel(path: panel) }
        vdj = (try? VdjGenes.load(path: directory + "/igtcr_gene.tsv")) ?? []
        let mane = WebResources.mane(build: build, genes: directory)
        DispatchQueue.global(qos: .utility).async {
            let exons = try? ExonCatalog(directory: directory, mane: mane)
            self.lock.lock(); self.exonCatalog = exons; self.loading = false; self.lock.unlock()
        }
    }

    var exons: (catalog: ExonCatalog?, loading: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (exonCatalog, loading)
    }

    /// The catalogue's name for a BAM's contig: Ensembl's caches leave out chr.
    static func ensemblContig(_ name: String) -> String { name.hasPrefix("chr") ? String(name.dropFirst(3)) : name }

    /// Every gene in view as the gene track draws it: its MANE Select or
    /// canonical transcript, then its MANE Plus Clinical ones, in order of
    /// where each starts, packed into rows; IMGT's VDJ genes where asked for
    /// and Ensembl has none of that name there. Codons are named where the
    /// view is narrow enough to read them.
    func inView(_ view: Locus, vdj expand: Bool, reference: WebReferenceBlocks?) -> [String: Any] {
        let contig = Self.ensemblContig(view.contig), (exonCatalog, loading) = exons
        var hits: [Gene] = []
        for index in 0..<catalog.count {
            guard let gene = catalog.gene(atIndex: index), gene.contig == contig, gene.overlaps(view) else { continue }
            hits.append(gene)
        }
        var lines: [[(gene: Gene, transcript: Transcript?)]] = hits.map { gene in
            let shown = exonCatalog?.shownTranscripts(forGene: gene.id) ?? []
            return shown.isEmpty ? [(gene, nil)] : shown.map { (gene, $0) }
        }
        if expand {
            for gene in vdj where gene.contig == contig && gene.overlaps(view) && !hits.contains(where: {
                VdjGenes.sameName($0.name, gene.name) && $0.start <= gene.end && gene.start <= $0.end
            }) { lines.append([(gene, VdjGenes.block(gene))]) }
        }
        let sorted = lines.sorted { ($0[0].transcript?.start ?? $0[0].gene.start) < ($1[0].transcript?.start ?? $1[0].gene.start) }
            .flatMap { $0 }
        let span = { (line: (gene: Gene, transcript: Transcript?)) in line.transcript.map { ($0.start, $0.end) } ?? (line.gene.start, line.gene.end) }
        let rows = Gene.rows(lines: sorted.map { (key: $0.gene.id, start: span($0).0, end: span($0).1) })
        // A view narrow enough for letters, and the margin fetched either side of it.
        let codons = view.length <= 12_000 && reference != nil
        return ["loading": loading, "vdj": !vdj.isEmpty, "build": build, "directory": directory, "drivers": catalog.driverCount,
                "lines": sorted.enumerated().map { index, line -> [String: Any] in
            var entry: [String: Any] = ["row": rows[index], "gene": Self.json(line.gene)]
            if let transcript = line.transcript {
                var shown = Self.json(transcript)
                if codons, line.gene.imgt == nil {
                    shown["codons"] = Self.codons(of: transcript, in: view, reference: reference!)
                }
                entry["transcript"] = shown
            }
            return entry
        }]
    }

    /// Up to eight genes whose names start with what has been typed.
    func suggestions(_ prefix: String) -> [[String: Any]] {
        catalog.suggestions(prefix: prefix, limit: 8).map(Self.json)
    }

    func gene(named name: String) -> Gene? {
        catalog.gene(named: name) ?? catalog.suggestions(prefix: name, limit: 1).first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// What a click on a gene says of where it landed: exon or intron, UTR,
    /// c. and p. positions, the codon on the coding strand and what it codes.
    /// What a change the reads carry needs to show: this many reads, and this share of the calls, carrying another base, as
    /// desktop REX's gene card goes by. The card says so.
    static let codonReads = 3
    static let codonShare = 0.2

    /// `alleles`, the calls the reads in view make, gives the codon as the reads change it too.
    func card(geneID: String, transcriptName: String?, position: Int, reference: WebReferenceBlocks?, contig: String,
              alleles: AlleleCounts? = nil) -> [String: Any] {
        guard let transcript = exons.catalog?.transcripts(forGene: geneID).first(where: { $0.name == transcriptName })
                ?? exons.catalog?.canonicalTranscript(forGene: geneID) else { return [:] }
        let place = GenePlace.at(position, in: transcript)
        var out: [String: Any] = ["exonCount": place.exonCount]
        switch place.region {
        case .upstream: out["region"] = "upstream"
        case .downstream: out["region"] = "downstream"
        case .intron(let number): out["region"] = "intron"; out["number"] = number
        case .exon(let number): out["region"] = "exon"; out["number"] = number
        }
        if let untranslated = place.untranslated { out["untranslated"] = untranslated == .five ? "5′ UTR" : "3′ UTR" }
        if let coding = place.coding, let amino = place.aminoAcid {
            out["coding"] = coding; out["aminoAcid"] = amino
            let forward = place.codon.compactMap { reference?.bases(contig: contig, start: $0 - 1, end: $0)?.first }
            if place.codon.count == 3, forward.count == 3 {
                let read = transcript.isForward ? forward : forward.map(GeneticCode.complement)
                let letters = String(decoding: read.map { $0 & 0xDF }, as: UTF8.self)
                out["codon"] = letters
                if let coded = GeneticCode.aminoAcid(of: letters) { out["three"] = coded.three; out["one"] = String(coded.one) }
                out["codonReads"] = Self.codonReads; out["codonShare"] = Self.codonShare
                // The codon as the reads change it, on the coding strand: one for each of its bases where at least 3
                // reads, and a fifth of the calls, carry another, with how many calls do of how many.
                if let alleles {
                    out["readCodons"] = (0..<3).compactMap { index -> [String: Any]? in
                        guard let counts = alleles.counts(at: place.codon[index] - 1),
                              let own = AlleleCounts.bases.firstIndex(of: forward[index] & 0xDF) else { return nil }
                        let total = counts.reduce(0, +)
                        guard total > 0, let other = (0..<4).filter({ $0 != own }).max(by: { counts[$0] < counts[$1] }),
                              counts[other] >= Self.codonReads, Double(counts[other]) / Double(total) >= Self.codonShare else { return nil }
                        var changed = read
                        changed[index] = transcript.isForward ? AlleleCounts.bases[other] : GeneticCode.complement(AlleleCounts.bases[other])
                        let text = String(decoding: changed.map { $0 & 0xDF }, as: UTF8.self)
                        guard let amino = GeneticCode.aminoAcid(of: text) else { return nil }
                        return ["codon": text, "three": amino.three, "one": String(amino.one), "carried": counts[other], "calls": total]
                    }
                }
            }
        }
        return out
    }

    /// The codons of a transcript in view, each with its amino acid, read off
    /// the reference on the coding strand.
    private static func codons(of transcript: Transcript, in view: Locus, reference: WebReferenceBlocks) -> [[String: Any]] {
        guard let bases = reference.bases(contig: view.contig, start: view.start - 2, end: view.end + 2) else { return [] }
        let offset = view.start - 2
        return GenePlace.codons(of: transcript, overlapping: (view.start + 1)...max(view.start + 1, view.end)).compactMap { codon in
            let forward = codon.positions.compactMap { position -> UInt8? in
                let at = position - 1 - offset
                return at >= 0 && at < bases.count ? bases[at] : nil
            }
            guard forward.count == 3 else { return nil }
            let read = transcript.isForward ? forward : forward.map(GeneticCode.complement)
            guard let amino = GeneticCode.aminoAcid(of: String(decoding: read.map { $0 & 0xDF }, as: UTF8.self)) else { return nil }
            return ["number": codon.number, "positions": codon.positions, "one": String(amino.one), "three": amino.three]
        }
    }

    static func json(_ gene: Gene) -> [String: Any] {
        ["id": gene.id, "name": gene.name, "contig": gene.contig, "start": gene.start, "end": gene.end, "forward": gene.isForward,
         "band": gene.band, "driver": gene.isDriver, "driverType": gene.driverType,
         "imgt": gene.imgt.map { $0.summary } as Any? ?? NSNull()]
    }

    static func json(_ transcript: Transcript) -> [String: Any] {
        ["name": transcript.name, "refSeq": transcript.refSeq, "mane": transcript.mane?.rawValue as Any? ?? NSNull(),
         "biotype": transcript.biotype, "start": transcript.start, "end": transcript.end, "forward": transcript.isForward,
         "exons": transcript.exons.map { [$0.rank, $0.start, $0.end, $0.codingStart, $0.codingEnd] }]
    }
}
