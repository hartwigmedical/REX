import Foundation
import CHTSlib
#if canImport(os)
import os
#endif

/// One read, and its mate, through bwa-mem2 and TARS as the RNA pipeline runs
/// them, or through bwa-mem2 alone as the DNA pipeline does, so where they put
/// the read can be set beside what the BAM says.
///
/// For RNA, bwa-mem2 aligns against the genome with each transcript appended
/// as a `_tx` contig, where a read across an intron has somewhere continuous
/// to land. TARS then lifts every placement back to the genome, the intron as
/// an N.
public enum TarsRun {
    /// bwa-mem2 alone against the genome, for DNA, or against the genome with
    /// transcripts and then TARS, for RNA.
    public enum Route: String, CaseIterable, Sendable, Codable, Identifiable {
        case bwa = "BWA"
        case bwaTars = "BWA + TARS"

        public var id: String { rawValue }

        /// bwa-mem2's -T and -h as each pipeline sets them: for RNA, -T 19
        /// keeps the short anchored supplementaries TARS merges and -h 75 is
        /// its XA cap; for DNA, bwa-mem2's own.
        public var minimumScore: Int { self == .bwa ? 30 : 19 }
        public var xaLimit: Int { self == .bwa ? 5 : 75 }
    }

    /// Everything a run needs besides the read.
    public struct Tools: Sendable {
        /// The FASTA aligned to, or a picked index's prefix where none is known.
        public let reference: String
        /// bwa-mem2, or for BWA alone bwa where only its index is whole, and
        /// where the program is.
        public var aligner: Realigner.Tool = .bwaMem2
        public let alignerPath: String
        /// Where its index is.
        public let index: RealignmentIndexStore.Located
        /// What TARS needs, or nil when the aligner runs alone.
        public let lifting: Lifting?
    }

    public struct Lifting: Sendable {
        public let sidecar: String
        public let jar: String
        public let samtools: String
        public let java: String
    }

    /// A read as it came off the sequencer. A BAM keeps a reverse strand
    /// record's bases reverse complemented, and a pair given to the aligner
    /// that way would face the wrong way round.
    public struct Read: Sendable {
        public let name: String
        public let bases: String
        public let isReverse: Bool
        public let isFirst: Bool

        public init(name: String, bases: String, isReverse: Bool, isFirst: Bool) {
            self.name = name
            self.bases = bases
            self.isReverse = isReverse
            self.isFirst = isFirst
        }

        public init(_ record: ReadDetail) {
            self.init(name: record.name, bases: record.sequence, isReverse: record.isReverse,
                      isFirst: record.flag & UInt16(BAM_FREAD1) != 0)
        }
    }

    /// A record a run wrote, in brief.
    public struct Record: Sendable {
        public let flag: UInt16
        public let contig: String
        /// 1-based, as SAM has it; 0 when unplaced.
        public let position: Int
        public let mappingQuality: Int
        public let cigar: String
        /// The optional TAG:TYPE:VALUE fields.
        public let tags: [String]

        public init?(_ line: String) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 11, let flag = UInt16(fields[1]), let position = Int(fields[3]),
                  let quality = Int(fields[4]) else { return nil }
            self.flag = flag
            contig = fields[2]
            self.position = position
            mappingQuality = quality
            cigar = fields[5]
            tags = Array(fields.dropFirst(11))
        }

        /// Which of a pair it is, or nothing for a single read.
        public var mate: String {
            flag & UInt16(BAM_FREAD1) != 0 ? "R1" : flag & UInt16(BAM_FREAD2) != 0 ? "R2" : ""
        }

        /// The other places bwa says the read fits, from its XA tag.
        public var alternatives: [TagPlacement] {
            tags.first { $0.hasPrefix("XA:Z:") }.map { SamTags.alternatives(String($0.dropFirst(5))) } ?? []
        }

        /// Every tag but XA, whose places are listed on their own.
        public var otherTags: [String] { tags.filter { !$0.hasPrefix("XA:Z:") } }

        /// Those tags as TAG value, without the type letter between.
        public var readableTags: [String] {
            otherTags.map { tag in
                let parts = tag.split(separator: ":", maxSplits: 2)
                return parts.count == 3 ? "\(parts[0]) \(parts[2])" : tag
            }
        }

        /// Where it lies, as chr:position, or unplaced.
        @MainActor public var place: String { place(from: Coordinates.base) }

        public func place(from base: CoordinateBase) -> String { position > 0 ? base.place(contig, position) : "unplaced" }

        public var kind: String {
            if flag & UInt16(BAM_FUNMAP) != 0 { return "unmapped" }
            if flag & UInt16(BAM_FSUPPLEMENTARY) != 0 { return "supplementary" }
            if flag & UInt16(BAM_FSECONDARY) != 0 { return "secondary" }
            return "primary"
        }
    }

    public struct Result: Sendable {
        /// SAM records without the header: bwa-mem2's against the genome, with
        /// transcripts for TARS, then TARS's lifted to the genome.
        public let aligned: [String]
        public let lifted: [String]
        public let commands: [String]
        public let elapsedSeconds: Double
        public var route: Route = .bwaTars
        /// bwa-mem2, or bwa where only its index was whole.
        public var aligner: Realigner.Tool = .bwaMem2
        /// The FASTA aligned to, where its index was, and for TARS
        /// the contig sidecar, so the dialog can say what a run used.
        public var reference: String?
        public var index: RealignmentIndexStore.Located?
        public var sidecar: String?

        public init(aligned: [String], lifted: [String], commands: [String], elapsedSeconds: Double,
                    route: Route = .bwaTars) {
            self.aligned = aligned
            self.lifted = lifted
            self.commands = commands
            self.elapsedSeconds = elapsedSeconds
            self.route = route
        }

        /// The titles of what each step wrote, as the dialog heads them.
        public var sections: [(title: String, records: [String])] {
            route == .bwa ? [(aligner == .bwa ? "BWA-MEM · GENOME" : "BWA-MEM2 · GENOME", aligned)]
                : [("BWA-MEM2 · GENOME + TRANSCRIPTS", aligned), ("TARS · GENOME", lifted)]
        }

        /// What bwa-mem2 wrote that TARS's output does not hold, as which of
        /// the pair, how many and of what kind, such as R2's 2 supplementary
        /// alignments, or nil when it holds them all. TARS leaves out a
        /// supplementary, and the dialog showed it nowhere and said nothing.
        public var notLifted: String? {
            func tally(_ lines: [String]) -> [String: Int] {
                lines.compactMap(Record.init).reduce(into: [:]) { counts, record in
                    counts[record.mate + "\t" + record.kind, default: 0] += 1
                }
            }
            let lifts = tally(lifted)
            let missing = tally(aligned).compactMap { key, count -> (mate: String, kind: String, count: Int)? in
                let left = count - (lifts[key] ?? 0)
                guard left > 0 else { return nil }
                let parts = key.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                return (parts[0], parts[1], left)
            }.sorted { ($0.mate, $0.kind) < ($1.mate, $1.kind) }
            guard !missing.isEmpty else { return nil }
            return missing.map { part in
                (part.mate.isEmpty ? "" : part.mate + "'s ")
                    + "\(part.count) \(part.kind) alignment\(part.count == 1 ? "" : "s")"
            }.joined(separator: ", ")
        }

        /// The whole run as text, laid out as the dialog shows it, then the
        /// commands it ran, for one copy into a note or a message.
        @MainActor public func report(readName: String) -> String { report(readName: readName, from: Coordinates.base) }

        public func report(readName: String, from base: CoordinateBase) -> String {
            func pad(_ text: String, _ width: Int) -> String {
                text + String(repeating: " ", count: max(0, width - text.count))
            }
            var lines = ["\(aligner.rawValue)\(route == .bwa ? "" : " + TARS")  \(readName)  " + String(format: "%.1f s", elapsedSeconds)]
            for (title, sam) in sections {
                lines += ["", title]
                let records = sam.compactMap { Record($0) }
                if records.isEmpty { lines.append("  no records") }
                for record in records {
                    lines.append("  " + pad(record.mate, 3) + pad(record.kind, 15) + pad(record.place(from: base), 26)
                                 + pad(record.cigar, 20) + "MAPQ \(record.mappingQuality)")
                    if !record.readableTags.isEmpty {
                        lines.append("      " + record.readableTags.joined(separator: " · "))
                    }
                    for place in record.alternatives {
                        lines.append("      XA  " + pad(place.place(from: base), 26) + (place.isReverse ? "-  " : "+  ")
                                     + pad(place.cigar, 12) + (place.editDistance.map { "NM \($0)" } ?? ""))
                    }
                }
                if route == .bwaTars, sam == lifted, let notLifted { lines.append("  not in TARS's output: \(notLifted)") }
            }
            lines += ["", "COMMANDS"] + commands
            return lines.map { line in
                var line = line
                while line.hasSuffix(" ") { line.removeLast() }
                return line
            }.joined(separator: "\n") + "\n"
        }
    }

    public struct Problem: Error, CustomStringConvertible {
        public let description: String
        /// The locked index whose download sets it right.
        public let download: AlignerIndexes.Spec?
        public init(description: String, download: AlignerIndexes.Spec? = nil) {
            self.description = description
            self.download = download
        }
    }

    /// The tools for a route, locked: bwa, or bwa-mem2 then TARS, as packed
    /// in REX, against the pipeline's index REX downloaded for the BAM's
    /// build. Nothing is looked for, picked or built.
    public static func lockedTools(for route: Route, build: GenomeBuild?, jar: String?) throws -> Tools {
        guard let build else {
            throw Problem(description: "REX could not tell this BAM's genome build from its contigs, "
                          + "so it has no index to align the read with.")
        }
        guard let spec = AlignerIndexes.spec(build, route == .bwa ? .genome : .transcripts) else {
            throw Problem(description: "There is no \(route.rawValue) index for GRCh\(build.rawValue).")
        }
        guard AlignerIndexes.isReady(spec) else {
            throw Problem(description: "\(spec.title) needs the pipeline's index, downloaded once: "
                          + ByteCountFormatter.string(fromByteCount: spec.bytes, countStyle: .file) + ".",
                          download: spec)
        }
        guard let aligner = AlignerIndexes.executable(spec.tool.executableName) else {
            throw Problem(description: "\(spec.tool.rawValue) is not packed in this build of REX.")
        }
        let prefix = AlignerIndexes.prefix(of: spec)
        let index = RealignmentIndexStore.Located(prefix: prefix, place: .downloaded)
        guard route == .bwaTars else {
            return Tools(reference: prefix, aligner: .bwa, alignerPath: aligner, index: index, lifting: nil)
        }
        guard let jar, FileManager.default.fileExists(atPath: jar) else {
            throw Problem(description: "TARS is not packed in this build of REX.")
        }
        let sidecar = AlignerIndexes.folder(of: spec).appendingPathComponent(spec.sidecar ?? "").path
        return Tools(reference: prefix, aligner: .bwaMem2, alignerPath: aligner, index: index,
                     lifting: Lifting(sidecar: sidecar, jar: jar, samtools: try executable("samtools"),
                                      java: try executable("java")))
    }

    /// The tools and files for a run, from the references and sidecars found,
    /// or what is missing. The reference is one with transcript contigs, of
    /// the BAM's build when that is known, and a sidecar that maps them.
    public static func tools(references: [String], sidecars: [String], build: GenomeBuild?,
                             jar: String?) throws -> Tools {
        guard let jar, FileManager.default.fileExists(atPath: jar) else {
            throw Problem(description: "TARS is not packed in this build of REX.")
        }
        let bwaMem2 = try executable(Realigner.Tool.bwaMem2.executableName)
        let samtools = try executable("samtools")
        let java = try executable("java")

        var unmapped: String?
        for reference in references
        where build == nil || Realigner.referenceBuild(forReference: reference) == build {
            guard !transcriptContigs(reference, count: 1).isEmpty else { continue }
            if let sidecar = sidecar(for: reference, among: sidecars, build: build) {
                // Said here, where bwa-mem2's own word for it is unreadable.
                if let problem = Realigner.Tool.bwaMem2.indexProblem(forReference: reference) {
                    throw Problem(description: "The bwa-mem2 index of \((reference as NSString).lastPathComponent): "
                                  + "\(problem). Choose the index's files, or build one.")
                }
                return Tools(reference: reference, alignerPath: bwaMem2,
                             index: RealignmentIndexStore.locate(reference, tool: .bwaMem2),
                             lifting: Lifting(sidecar: sidecar, jar: jar, samtools: samtools, java: java))
            }
            unmapped = unmapped ?? reference
        }
        if let unmapped {
            throw Problem(description: "No contig sidecar, a .rna_contigs_mappings.tsv or .contigs_mapping.tsv "
                          + "with a ContigStart column, beside \((unmapped as NSString).lastPathComponent) "
                          + "or in the resource folder maps its transcripts.")
        }
        throw Problem(description: "No bwa-mem2 index of a genome with transcripts (_tx contigs) "
                      + "in the resource folders.")
    }

    /// The tools for BWA alone: the index of a genome of the BAM's build,
    /// without the transcript contigs RNA is aligned to, and its aligner.
    /// Without one, what is missing: the genome itself, or its index.
    public static func genomeTools(references: [String], build: GenomeBuild?,
                                   picked: [RealignmentIndexStore.PickedIndex] = RealignmentIndexStore.picked.withLock { $0 })
        throws -> Tools {
        if let chosen = genomeIndex(references: references, build: build, picked: picked) {
            return Tools(reference: chosen.reference, aligner: chosen.tool,
                         alignerPath: try executable(chosen.tool.executableName), index: chosen.index, lifting: nil)
        }
        let named = build.map { " GRCh\($0.rawValue)" } ?? ""
        let genomes = references.filter { genome(among: [$0], build: build) != nil }
        guard let reference = genomes.first,
              let problem = Realigner.Tool.bwaMem2.indexProblem(forReference: reference) else {
            throw Problem(description: "No\(named) genome without transcripts among the references found: a FASTA "
                          + "with its .fai under the resource root, or choose an index's files.")
        }
        throw Problem(description: "The bwa-mem2 index of \((reference as NSString).lastPathComponent): \(problem). "
                      + "Choose an index's files, or build one.")
    }

    /// The index BWA alone aligns with: one picked in Settings of the build
    /// and of a genome without transcripts, bwa-mem2's first; else the first
    /// genome found with a whole bwa-mem2 index, then with a bwa one.
    static func genomeIndex(references: [String], build: GenomeBuild?, picked: [RealignmentIndexStore.PickedIndex])
        -> (reference: String, tool: Realigner.Tool, index: RealignmentIndexStore.Located)? {
        // Still whole, as a picked index's files can move.
        let usable = picked.filter {
            $0.tool.indexProblemAtPrefix($0.prefix) == nil && (build == nil || $0.build == build) && !$0.hasTranscripts
        }
        if let index = usable.first(where: { $0.tool == .bwaMem2 }) ?? usable.first {
            return (index.prefix, index.tool, .init(prefix: index.prefix, place: .picked))
        }
        let genomes = references.filter { genome(among: [$0], build: build) != nil }
        for tool in [Realigner.Tool.bwaMem2, .bwa] {
            if let reference = genomes.first(where: { tool.indexProblem(forReference: $0) == nil }) {
                return (reference, tool, RealignmentIndexStore.locate(reference, tool: tool, picked: picked))
            }
        }
        return nil
    }

    /// The reference a route aligns to, whether or not its index is there:
    /// for BWA a genome of the build, for BWA + TARS one with transcripts.
    public static func candidate(for route: Route, among references: [String], build: GenomeBuild?) -> String? {
        switch route {
        case .bwa:
            genome(among: references, build: build)
        case .bwaTars:
            references.first {
                (build == nil || Realigner.referenceBuild(forReference: $0) == build) && !transcriptContigs($0, count: 1).isEmpty
            }
        }
    }

    /// The first of the references of the build, or of any when it is not
    /// known, with no transcript contigs.
    static func genome(among references: [String], build: GenomeBuild?) -> String? {
        references.first {
            (build == nil || Realigner.referenceBuild(forReference: $0) == build) && transcriptContigs($0, count: 1).isEmpty
        }
    }

    /// Where an executable a run needs is, or how to get it.
    static func executable(_ name: String) throws -> String {
        guard let path = Realigner.resolveExecutable(name) else {
            let install = ["samtools": "brew install samtools", "java": "brew install openjdk",
                           "bwa-mem2": "brew install brewsci/bio/bwa-mem2"][name]
            throw Problem(description: "\(name) is needed and was not found. "
                          + (install.map { "Install it with \($0), or choose" } ?? "Choose") + " it in Settings, Pipeline indexes.")
        }
        return path
    }

    /// The first few of a FASTA's transcript contigs, by the names in its .fai.
    static func transcriptContigs(_ fasta: String, count: Int) -> [String] {
        guard let index = try? String(contentsOfFile: fasta + ".fai", encoding: .utf8) else { return [] }
        var names: [String] = []
        for line in index.split(separator: "\n") where names.count < count {
            let name = line.prefix { $0 != "\t" }
            if name.hasSuffix("_tx") { names.append(String(name)) }
        }
        return names
    }

    /// What a contig sidecar's name ends with.
    public static let sidecarSuffixes = [".contigs_mapping.tsv", ".rna_contigs_mappings.tsv"]

    /// The sidecar that maps a reference's transcripts: one with a few of them
    /// as its rows' contigs, in the columns TARS reads. One beside the
    /// reference comes first, then one of the reference's build by its name
    /// when more than one does.
    static func sidecar(for reference: String, among sidecars: [String], build: GenomeBuild?) -> String? {
        let transcripts = transcriptContigs(reference, count: 3)
        guard !transcripts.isEmpty else { return nil }
        let beside = ReferenceFiles.files(endingWith: sidecarSuffixes,
                                          under: (reference as NSString).deletingLastPathComponent, depth: 0)
        let mapping = (beside + sidecars.filter { !beside.contains($0) }).filter { path in
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
            // TARS reads ContigStart and ContigEnd, which an older sidecar
            // names AltStart and AltEnd. A transcript is a row's whole first
            // field: GRCh38's chr11_tx holds GRCh37's 11_tx.
            return text.prefix { $0 != "\n" }.split(separator: "\t").contains("ContigStart")
                && transcripts.allSatisfy { text.contains("\n\($0)\t") }
        }
        func first(_ paths: [String]) -> String? {
            guard let build else { return paths.first }
            return paths.first { ($0 as NSString).lastPathComponent.contains("\(build.rawValue)") } ?? paths.first
        }
        return first(mapping.filter(beside.contains)) ?? first(mapping)
    }

    /// The read and its mate as sequenced, the first of the pair first.
    static func fastq(_ read: Read, mate: Read?) -> String {
        [read, mate].compactMap { $0 }
            .sorted { $0.isFirst && !$1.isFirst }
            .map { record in
                let bases = record.isReverse ? Homology.reverseComplement(record.bases) : record.bases
                return "@\(record.name)\n\(bases)\n+\n\(String(repeating: "I", count: bases.count))\n"
            }
            .joined()
    }

    /// Runs bwa-mem2, and then TARS when the tools have it, on the read, in a
    /// folder of their own that is removed when they are done.
    public static func run(_ read: Read, mate: Read?, tools: Tools, sources: [String?],
                           minimumScore: Int = Route.bwaTars.minimumScore,
                           xaLimit: Int = Route.bwaTars.xaLimit, extraArguments: String = "",
                           reporting: Realigner.Reporting? = nil, progress: LoadProgress? = nil) throws -> Result {
        let started = Date()
        let workspace = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rex-tars-\(UUID().uuidString)")
        let output = workspace.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let reads = workspace.appendingPathComponent("reads.fq").path
        let aligned = workspace.appendingPathComponent("aligned.sam").path
        let alignedBam = workspace.appendingPathComponent("aligned.bam").path
        let lifted = output.appendingPathComponent("rex.tars.bam").path
        for written in [reads, aligned, alignedBam, lifted] {
            try ReadOnly.check(written, against: sources)
        }
        try fastq(read, mate: mate).write(toFile: reads, atomically: true, encoding: .utf8)

        var commands: [String] = []
        func step(_ what: String, _ executable: String, _ arguments: [String]) throws -> Data {
            commands.append(display(executable, arguments, workspace: workspace.path))
            let finished = try Subprocess.run(URL(fileURLWithPath: executable), arguments: arguments,
                                              timeout: 900)
            guard finished.status == 0 else {
                let why = Realigner.lastLines(String(decoding: finished.stderr, as: UTF8.self), count: 3)
                throw Problem(description: "\(what) failed" + (why.isEmpty ? "." : ": \(why)"))
            }
            return finished.stdout
        }

        // -p takes the two records of one name as a pair. -Y soft clips a
        // supplementary, as the pipeline does, so it keeps the whole read.
        let index = tools.index
        // The aligner reads its whole index before it aligns a base, most of
        // the wait for one read, so its size is said.
        let indexBytes = (tools.aligner.indexSuffixes).reduce(Int64(0)) { total, suffix in
            let file = URL(fileURLWithPath: index.prefix + suffix).resolvingSymlinksInPath().path
            return total + (((try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.int64Value ?? 0)
        }
        progress?.step("\(tools.aligner.rawValue): reading its \(ByteCountFormatter.string(fromByteCount: indexBytes, countStyle: .file)) "
                       + "index of \((index.prefix as NSString).lastPathComponent), then aligning \(mate == nil ? "the read" : "the pair")")
        var effectiveReporting = reporting ?? .toolDefaults
        effectiveReporting.minimumScore = minimumScore
        effectiveReporting.xaHitLimit = xaLimit
        // Built a part at a time: as one expression it takes Linux's compiler longer than it allows.
        var arguments = ["mem"] + (mate == nil ? [] : ["-p"]) + ["-Y"]
        arguments += effectiveReporting.arguments(for: tools.aligner)
        arguments += extraArguments.split(whereSeparator: \.isWhitespace).map(String.init)
        arguments += [index.prefix, reads]
        let sam = try step(tools.aligner.rawValue, tools.alignerPath, arguments)
        guard let lifting = tools.lifting else {
            var result = Result(aligned: records(sam), lifted: [], commands: commands,
                                elapsedSeconds: Date().timeIntervalSince(started), route: .bwa)
            result.aligner = tools.aligner
            result.reference = tools.reference
            result.index = index
            return result
        }
        try sam.write(to: URL(fileURLWithPath: aligned))
        progress?.step("samtools: writing bwa-mem2's \(records(sam).count) records as a BAM for TARS")
        _ = try step("samtools", lifting.samtools, ["view", "-b", "-o", alignedBam, aligned])
        progress?.step("TARS: lifting each placement on a transcript back to the genome, its intron as an N")
        _ = try step("TARS", lifting.java, ["-jar", lifting.jar, "-sample", "rex", "-input_bam", alignedBam,
                                            "-ref_genome", tools.reference, "-contig_sidecar", lifting.sidecar,
                                            "-bamtool", lifting.samtools, "-output_dir", output.path])
        progress?.step("samtools: reading TARS's records")
        let liftedSam = try step("samtools", lifting.samtools, ["view", lifted])
        var result = Result(aligned: records(sam), lifted: records(liftedSam), commands: commands,
                            elapsedSeconds: Date().timeIntervalSince(started))
        result.reference = tools.reference
        result.index = index
        result.sidecar = lifting.sidecar
        return result
    }

    private static func records(_ sam: Data) -> [String] {
        String(decoding: sam, as: UTF8.self).split(separator: "\n")
            .filter { !$0.hasPrefix("@") }.map(String.init)
    }

    /// A command as someone would type it: the home directory as ~, and the
    /// run's own files by name, since the folder is gone once it ends.
    private static func display(_ executable: String, _ arguments: [String], workspace: String) -> String {
        let home = NSHomeDirectory()
        let words = [URL(fileURLWithPath: executable).lastPathComponent] + arguments.map { word in
            if word.hasPrefix(workspace + "/") { return String(word.dropFirst(workspace.count + 1)) }
            return word.hasPrefix(home + "/") ? "~" + word.dropFirst(home.count) : word
        }
        return words.joined(separator: " ")
    }
}
