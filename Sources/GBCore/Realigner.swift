import Foundation
#if canImport(os)
import os
#endif

/// Re-aligns a single read with an external aligner, to answer "where would
/// this tool have put this read?".
///
/// The read sequence is patient data, so it is written only to a user scoped
/// temporary directory and deleted as soon as the aligner exits.
public enum Realigner {

    /// Where a hit was found. bwa reports its better alternatives as their own
    /// SAM records only under -a; by default the rest arrive folded into the
    /// XA tag of the primary record, and split alignments into SA. A read with
    /// low MAPQ is low precisely because those alternatives exist, so they are
    /// unfolded into hits of their own rather than left in a tag.
    public enum Origin: String, Sendable, Hashable {
        case record, xa, sa

        public var label: String {
            switch self {
            case .record: "record"
            case .xa: "XA"
            case .sa: "SA"
            }
        }
    }

    public struct Hit: Sendable, Identifiable, Hashable {
        public let id: String
        public let contig: String
        public let position: Int
        /// -1 when the source does not carry one, as XA entries do not.
        public let mappingQuality: Int
        public let cigar: String
        public let isReverse: Bool
        public let isSecondary: Bool
        public let isSupplementary: Bool
        public let editDistance: Int?
        public let alignmentScore: Int?
        public let queryLength: Int
        public let origin: Origin
        /// Query bases, for counting Ns. Empty when not supplied.
        public let querySequence: String

        public init(id: String, contig: String, position: Int, mappingQuality: Int,
                    cigar: String, isReverse: Bool, isSecondary: Bool,
                    isSupplementary: Bool, editDistance: Int?, alignmentScore: Int?,
                    queryLength: Int, origin: Origin = .record, querySequence: String = "") {
            self.id = id
            self.contig = contig
            self.position = position
            self.mappingQuality = mappingQuality
            self.cigar = cigar
            self.isReverse = isReverse
            self.isSecondary = isSecondary
            self.isSupplementary = isSupplementary
            self.editDistance = editDistance
            self.alignmentScore = alignmentScore
            self.queryLength = queryLength
            self.origin = origin
            self.querySequence = querySequence
        }

        public var hasMappingQuality: Bool { mappingQuality >= 0 }
        public var mappingQualityText: String { hasMappingQuality ? "\(mappingQuality)" : "-" }

        /// CIGAR split once into (length, operation) runs. Everything derived
        /// from the CIGAR reads this rather than walking the string again.
        public var runs: [(length: Int, operation: Character)] {
            var result: [(Int, Character)] = []
            var number = 0
            var sawDigit = false
            for character in cigar {
                if let digit = character.wholeNumberValue, character.isNumber {
                    number = number * 10 + digit
                    sawDigit = true
                } else {
                    if sawDigit { result.append((number, character)) }
                    number = 0
                    sawDigit = false
                }
            }
            return result
        }

        /// Bases the CIGAR consumes from the reference.
        public var referenceSpan: Int {
            runs.filter { "MDN=X".contains($0.operation) }.reduce(0) { $0 + $1.length }
        }

        public var endPosition: Int { position + referenceSpan }

        /// Query bases that took part in the alignment, ignoring clipped ends.
        public var matchedBases: Int {
            runs.filter { "M=X".contains($0.operation) }.reduce(0) { $0 + $1.length }
        }

        public var leftClip: Int { clip(leading: true) }
        public var rightClip: Int { clip(leading: false) }

        private func clip(leading: Bool) -> Int {
            let candidate = leading ? runs.first : runs.last
            guard let candidate, candidate.operation == "S" || candidate.operation == "H" else {
                return 0
            }
            return candidate.length
        }

        // PSL-shaped counts, so the hit table can carry the columns BLAT does.
        // BLAT compares a query against the genome and reports these directly;
        // here they are recovered from the CIGAR and NM, which is the same
        // information arrived at from the other side.

        /// Insertions relative to the reference: gaps in the target.
        public var queryGapCount: Int { runs.filter { $0.operation == "I" }.count }
        public var queryGapBases: Int {
            runs.filter { $0.operation == "I" }.reduce(0) { $0 + $1.length }
        }
        /// Deletions and skips: gaps in the query.
        public var targetGapCount: Int { runs.filter { "DN".contains($0.operation) }.count }
        public var targetGapBases: Int {
            runs.filter { "DN".contains($0.operation) }.reduce(0) { $0 + $1.length }
        }

        /// NM counts mismatched, inserted and deleted bases together, so the
        /// last two come back out to leave substitutions alone. The bases an
        /// intron skips are not in it.
        public var mismatchCount: Int {
            guard let editDistance else { return 0 }
            return max(0, editDistance - runs.filter { "ID".contains($0.operation) }.reduce(0) { $0 + $1.length })
        }

        /// Aligned bases that actually agree with the reference.
        public var matchCount: Int { max(0, matchedBases - mismatchCount) }

        /// Ambiguous query bases inside the aligned span. BLAT reports these
        /// separately because they are neither a match nor a mismatch.
        public var ambiguousCount: Int {
            guard !querySequence.isEmpty else { return 0 }
            let bases = Array(querySequence.utf8)
            let start = min(leftClip, bases.count)
            let end = min(bases.count, bases.count - rightClip)
            guard start < end else { return 0 }
            return bases[start..<end].reduce(0) { $0 + (($1 | 0x20) == UInt8(ascii: "n") ? 1 : 0) }
        }

        /// BLAT has this from repeat masking. An aligner does not report it,
        /// so it stays absent rather than being reported as a confident zero.
        public var repeatMatchCount: Int? { nil }

        /// UCSC's pslScore, the number BLAT results are ordered by:
        /// match + (repMatch >> 1) - misMatch - qNumInsert - tNumInsert.
        public var pslScore: Int {
            matchCount + ((repeatMatchCount ?? 0) >> 1)
                - mismatchCount - queryGapCount - targetGapCount
        }

        /// Fraction of the query that aligned, the headline quality number.
        public var coverageFraction: Double {
            queryLength == 0 ? 0 : Double(matchedBases) / Double(queryLength)
        }

        public var locusString: String { "\(contig):\(position)" }
        public var kind: String {
            switch origin {
            case .xa: "alternative"
            case .sa: "split"
            case .record:
                isSupplementary ? "supplementary" : isSecondary ? "secondary" : "primary"
            }
        }

        public func locus(span: Int = 2000) -> Locus {
            Locus(contig: contig, start: max(0, position - 1 - span / 2), end: position + span / 2)
        }
    }

    public struct Result: Sendable {
        public let hits: [Hit]
        public let command: String
        public let elapsedSeconds: Double
        public let stderrTail: String
    }

    public enum Failure: Error, CustomStringConvertible {
        case executableMissing(String)
        case indexMissing(String)
        case noSequence
        case failed(status: Int32, message: String)

        public var description: String {
            switch self {
            case .executableMissing(let name):
                return "\(name) is not on PATH. Install it, or set the path in Settings."
            case .indexMissing(let detail):
                return detail
            case .noSequence:
                return "This read has no sequence loaded. Set Bases to Mismatches or All, then retry."
            case .failed(_, let message):
                return message.isEmpty ? "The aligner failed without saying why." : message
            }
        }
    }

    /// Which part of the read to send to the aligner.
    ///
    /// Mirrors IGV's BLAT menu, which offers the whole read, the clipped pieces,
    /// or an inserted sequence, because those answer different questions: a
    /// clipped end usually points at the other side of a breakpoint.
    public enum SequenceSource: String, CaseIterable, Sendable, Codable {
        case fullRead = "Full read"
        case alignedBases = "Aligned bases"
        case leftClip = "Left clip"
        case rightClip = "Right clip"

        public var short: String {
            switch self {
            case .fullRead: "read"
            case .alignedBases: "aligned"
            case .leftClip: "LC"
            case .rightClip: "RC"
            }
        }
    }

    /// Extracts the requested piece of a read, or nil when it has none.
    public static func sequence(for source: SequenceSource, of read: ReadDetail) -> String? {
        let full = read.sequence
        guard !full.isEmpty else { return nil }
        let characters = Array(full)
        let leading = min(read.leadingSoftClip, characters.count)
        let trailing = min(read.trailingSoftClip, characters.count - leading)

        switch source {
        case .fullRead:
            return full
        case .alignedBases:
            let slice = characters[leading..<(characters.count - trailing)]
            return slice.isEmpty ? nil : String(slice)
        case .leftClip:
            return leading > 0 ? String(characters[0..<leading]) : nil
        case .rightClip:
            return trailing > 0 ? String(characters[(characters.count - trailing)...]) : nil
        }
    }

    /// Aligners this can drive. Each has its own argument shape and its own
    /// idea of what an index looks like, so the differences live here rather
    /// than being typed into an arguments box.
    public enum Tool: String, CaseIterable, Sendable, Identifiable, Codable {
        case bwaMem2 = "bwa-mem2"
        case bwa = "bwa"
        case minimap2 = "minimap2"

        public var id: String { rawValue }
        public var executableName: String { rawValue }

        /// The command that builds the index a reference lacks, to run by hand,
        /// and what it costs for a human genome; nil for minimap2, which
        /// indexes as it runs.
        public func indexCommand(reference path: String) -> (command: String, cost: String)? {
            let quoted = path.allSatisfy { $0.isLetter || $0.isNumber || "./_-".contains($0) }
                ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            switch self {
            case .bwaMem2: return ("bwa-mem2 index \(quoted)", "About an hour and some 60 GB of memory for a human genome")
            case .bwa: return ("bwa index \(quoted)", "About an hour and some 5 GB of memory for a human genome")
            case .minimap2: return nil
            }
        }

        /// What the aligner does before its first read, most of the wait for
        /// a few reads, said while it runs.
        public func slowStart(reference path: String) -> String {
            switch self {
            case .bwaMem2, .bwa: ", reading its index first"
            case .minimap2: path.hasSuffix(".mmi") ? "" : ", indexing the whole reference first, which takes minutes"
            }
        }

        /// Arguments before the reference and reads.
        public var leadingArguments: [String] {
            switch self {
            case .bwaMem2, .bwa: ["mem"]
            // Short read preset, SAM output, and no secondary records so the
            // hit list stays the alternatives rather than every seed chain.
            case .minimap2: ["-a", "-x", "sr"]
            }
        }

        /// Index files that must sit beside the reference.
        public var indexSuffixes: [String] {
            switch self {
            case .bwaMem2: [".0123", ".amb", ".ann", ".bwt.2bit.64", ".pac"]
            case .bwa: [".amb", ".ann", ".bwt", ".pac", ".sa"]
            // minimap2 builds its index on the fly, which is slow on a whole
            // genome but needs nothing prepared.
            case .minimap2: []
            }
        }

        /// What to do about a missing or broken index.
        ///
        /// Pulling one beats building one: these indexes already exist in the
        /// resources bucket, and building a human genome index takes tens of
        /// minutes and writes well over ten gigabytes. Building is the fallback,
        /// not the first suggestion.
        public var indexRemedy: String {
            switch self {
            case .minimap2:
                return "minimap2 needs no index, though a prebuilt .mmi is faster."
            case .bwaMem2, .bwa:
                return "Pull one from the resources bucket, which is far quicker than building: "
                    + "in your pipeline resources checkout run dvc pull on the "
                    + "reference_genome files for this reference. Building locally with "
                    + "\(buildCommand) also works but takes tens of minutes."
            }
        }

        /// The local build, for when there is nothing to pull.
        public var buildCommand: String {
            switch self {
            case .bwaMem2: "bwa-mem2 index <reference.fasta>"
            case .bwa: "bwa index <reference.fasta>"
            case .minimap2: "minimap2 -d <reference.mmi> <reference.fasta>"
            }
        }

        /// Why the index cannot be used, or nil when it looks sound.
        ///
        /// A truncated index is common, because building one writes several
        /// gigabytes and a cancelled or out-of-space run leaves the files in
        /// place. The aligner's own error for this is unreadable, so the sizes
        /// are checked up front.
        public func indexProblem(forReference source: String) -> String? {
            indexProblemAtPrefix(RealignmentIndexStore.reference(for: source, tool: self), reference: source)
        }

        /// What is wrong with the index at a prefix, its sizes held to the
        /// bases of the reference it is for: the prefix's own, unless one
        /// apart from it is named.
        func indexProblemAtPrefix(_ path: String, reference: String? = nil) -> String? {
            guard !indexSuffixes.isEmpty else { return nil }

            let missing = indexSuffixes.filter { !FileManager.default.fileExists(atPath: path + $0) }
            if !missing.isEmpty {
                return "index is missing \(missing.joined(separator: ", "))"
            }

            guard let bases = referenceBases(reference ?? path) else { return nil }

            // bwa-mem2 stores two bytes per base in .0123 and in the bwt.
            let expectations: [(suffix: String, minimum: Int)] = switch self {
            case .bwaMem2: [(".0123", bases * 2 * 9 / 10), (".bwt.2bit.64", bases * 2 * 9 / 10)]
            case .bwa: [(".bwt", bases / 2)]
            case .minimap2: []
            }

            for expectation in expectations {
                let attributes = try? FileManager.default
                    .attributesOfItem(atPath: URL(fileURLWithPath: path + expectation.suffix).resolvingSymlinksInPath().path)
                let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
                if size < expectation.minimum {
                    let got = ByteCountFormatter.string(fromByteCount: Int64(size),
                                                        countStyle: .file)
                    let want = ByteCountFormatter.string(fromByteCount: Int64(expectation.minimum),
                                                         countStyle: .file)
                    return "\(expectation.suffix) is \(got), expected at least \(want). The index is incomplete."
                }
            }
            return nil
        }

        /// Whether an index found by a reference's file name is of that
        /// reference: its .ann starts with the bases it holds, which must be
        /// the reference's own count.
        func indexMatches(_ prefix: String, reference: String) -> Bool {
            guard self != .minimap2 else { return true }
            guard let handle = FileHandle(forReadingAtPath: prefix + ".ann"),
                  let head = try? handle.read(upToCount: 128) else { return false }
            try? handle.close()
            let length = String(decoding: head, as: UTF8.self).prefix { $0 != " " && $0 != "\n" }
            return Int(length) != nil && Int(length) == referenceBases(reference)
        }

        /// Total reference length, read from the .fai.
        /// Each reference's bases by its .fai, kept while the .fai is as it
        /// was: the library asks on every look at its list, and adding up a
        /// .fai of many contigs took 0.4 s, twice on the main thread a run.
        private static let basesByIndex = OSAllocatedUnfairLock(initialState: [String: (stamp: String, bases: Int?)]())

        private func referenceBases(_ path: String) -> Int? {
            let fai = path + ".fai"
            let attributes = try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: fai).resolvingSymlinksInPath().path)
            let stamp = "\((attributes?[.size] as? NSNumber)?.intValue ?? -1) "
                + "\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            if let known = Self.basesByIndex.withLock({ $0[fai] }), known.stamp == stamp { return known.bases }
            guard let data = FileManager.default.contents(atPath: fai) else { return nil }
            // The second column of each line, read byte by byte: a transcript
            // reference's .fai runs to 200,000 lines, and splitting it as
            // text was most of the wait.
            var total = 0
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var column = 0, value = 0
                for byte in bytes {
                    switch byte {
                    case UInt8(ascii: "\t"):
                        if column == 1 { total += value }
                        column += 1
                        value = 0
                    case UInt8(ascii: "\n"):
                        if column == 1 { total += value }
                        column = 0
                        value = 0
                    case UInt8(ascii: "0")...UInt8(ascii: "9") where column == 1:
                        value = value * 10 + Int(byte - UInt8(ascii: "0"))
                    default:
                        break
                    }
                }
                if column == 1 { total += value }
            }
            let bases = total > 0 ? total : nil
            Self.basesByIndex.withLock { $0[fai] = (stamp, bases) }
            return bases
        }
    }

    /// How much of the alternative mapping picture the aligner is asked for.
    ///
    /// A read with low MAPQ is ambiguous: the aligner found other places it
    /// fits nearly as well, and MAPQ is the statement that it cannot choose.
    /// Those other places are the interesting part, and by default bwa keeps
    /// most of them in the XA tag of a single record rather than emitting them.
    public struct Reporting: Sendable, Equatable, Codable {
        /// bwa -a: emit every alignment found as its own record, flagged
        /// secondary, instead of folding the alternatives into XA.
        public var allAlignments: Bool
        /// bwa -h INT: report alternatives in XA while there are fewer than
        /// this many. bwa's own default is 5, which hides a repeat quickly.
        public var xaHitLimit: Int
        /// bwa -h ,INT2: the XA cap applied when the alternatives are far
        /// worse than the best. bwa's default is 200.
        public var xaHitLimitLowScore: Int
        /// bwa -c INT: ignore seeds occurring more than this often. Raising it
        /// lets a read in a repeat report where else it sits, at some cost.
        public var maxSeedOccurrence: Int
        /// bwa -T INT: minimum alignment score worth reporting.
        public var minimumScore: Int
        /// Unfold XA and SA entries into hits of their own.
        public var expandTags: Bool

        public init(allAlignments: Bool = false,
                    xaHitLimit: Int = 50,
                    xaHitLimitLowScore: Int = 200,
                    maxSeedOccurrence: Int = 500,
                    minimumScore: Int = 30,
                    expandTags: Bool = true) {
            self.allAlignments = allAlignments
            self.xaHitLimit = xaHitLimit
            self.xaHitLimitLowScore = xaHitLimitLowScore
            self.maxSeedOccurrence = maxSeedOccurrence
            self.minimumScore = minimumScore
            self.expandTags = expandTags
        }

        /// What REX starts from. The XA limit is deliberately well above
        /// bwa's own 5: bwa writes the XA tag only when a read has fewer good
        /// hits than the limit, so in a repeat the default emits nothing at
        /// all and a MAPQ 0 read looks unique. Measured on one such read, 5
        /// reports no other location and 50 reports twenty-eight.
        public static let defaults = Reporting()

        /// What the aligner does when given no flags, used to decide which
        /// flags are worth putting on the command line.
        public static let toolDefaults = Reporting(allAlignments: false,
                                                   xaHitLimit: 5,
                                                   xaHitLimitLowScore: 200,
                                                   maxSeedOccurrence: 500,
                                                   minimumScore: 30)

        /// Only what differs from the aligner's own defaults, so the command
        /// shown to the user stays the short one they could have typed.
        public func arguments(for tool: Tool) -> [String] {
            guard tool != .minimap2 else {
                // The sr preset turns secondary output off, so -N alone is
                // silent. These come after the preset and override it.
                return ["--secondary=yes", "-N", "\(max(xaHitLimit, allAlignments ? 50 : 5))"]
            }
            var result: [String] = []
            if allAlignments { result.append("-a") }
            if xaHitLimit != Reporting.toolDefaults.xaHitLimit
                || xaHitLimitLowScore != Reporting.toolDefaults.xaHitLimitLowScore {
                result += ["-h", "\(xaHitLimit),\(xaHitLimitLowScore)"]
            }
            if maxSeedOccurrence != Reporting.toolDefaults.maxSeedOccurrence {
                result += ["-c", "\(maxSeedOccurrence)"]
            }
            if minimumScore != Reporting.toolDefaults.minimumScore {
                result += ["-T", "\(minimumScore)"]
            }
            return result
        }
    }

    /// bwa's -k for a minimum score of `bases`: an exact stretch five
    /// shorter, bwa's own 19 at most, 10 at least. At 20 an exact 20 bp
    /// piece is placed; one with a mismatch scores 15 to 17, and needs less.
    public static func seedLength(forShortest bases: Int) -> Int {
        min(19, max(10, bases - 5))
    }

    public struct Configuration: Sendable {
        public var tool: Tool
        /// Executable name or absolute path.
        public var executable: String
        /// Reference FASTA whose aligner index will be used.
        public var referencePath: String
        /// Extra arguments, split on whitespace.
        public var extraArguments: String
        /// Align the mate alongside, as a pair.
        public var includeMate: Bool
        /// The library's insert size, mean and deviation, for bwa's -I: one
        /// pair tells bwa nothing of it, and without it bwa pairs nothing.
        public var insertSize: (mean: Int, deviation: Int)?
        /// The options that decide how many other locations get reported.
        public var reporting: Reporting

        public init(tool: Tool = .bwaMem2,
                    executable: String? = nil,
                    referencePath: String,
                    extraArguments: String = "",
                    includeMate: Bool = false,
                    insertSize: (mean: Int, deviation: Int)? = nil,
                    reporting: Reporting = Reporting()) {
            self.tool = tool
            self.executable = executable ?? tool.executableName
            self.referencePath = referencePath
            self.extraArguments = extraArguments
            self.includeMate = includeMate
            self.insertSize = insertSize
            self.reporting = reporting
        }
    }

    /// Aligners actually installed on this machine.
    public static var availableTools: [Tool] {
        Tool.allCases.filter { resolveExecutable($0.executableName) != nil }
    }

    /// References a given tool could align against right now.
    ///
    /// The genome build a reference is, read from its .fai.
    ///
    /// Only the first contig lines are read: chromosome 1's length is enough to
    /// tell 37 from 38, and it comes first in every human FASTA in use.
    public static func referenceBuild(forReference path: String) -> GenomeBuild? {
        guard let handle = FileHandle(forReadingAtPath: path + ".fai") else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 * 1024) else { return nil }
        let contigs = String(decoding: head, as: UTF8.self)
            .split(separator: "\n")
            .prefix(64)
            .compactMap { line -> (name: String, length: Int)? in
                let fields = line.split(separator: "\t")
                guard fields.count >= 2, let length = Int(fields[1]) else { return nil }
                return (String(fields[0]), length)
            }
        return GenomeBuild.infer(contigs: contigs)
    }

    /// Judged by whether the index is sound, not merely present. An interrupted
    /// build leaves files of the right names at the wrong sizes, and offering
    /// one of those means the failure only surfaces when someone tries to use
    /// it.
    public static func indexedReferences(near directories: [String], tool: Tool) -> [String] {
        directories.flatMap(ReferenceFiles.fastas(in:)).filter {
            ReferenceFiles.isIndexed($0) && tool.indexProblem(forReference: $0) == nil
        }
    }

    /// Executables chosen in Settings, by name, taken before any folder is
    /// searched.
    public static let chosenExecutables = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    public static func resolveExecutable(_ name: String) -> String? {
        if name.contains("/") {
            return FileManager.default.isExecutableFile(atPath: name) ? name : nil
        }
        if let chosen = chosenExecutables.withLock({ $0[name] }), FileManager.default.isExecutableFile(atPath: chosen) {
            return chosen
        }

        // Bundled helpers come first, so the app works on a machine where
        // nothing is installed.
        var searchPaths: [String] = []
        if let helpers = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers").path as String? {
            searchPaths.append(helpers)
        }

        // A GUI app does not inherit a login shell's PATH, so the usual
        // locations are searched explicitly, including where a hand built
        // tool tends to land.
        // Homebrew's Java is not linked into its bin, and /usr/bin/java is
        // macOS's stub, which only asks for a Java to be installed.
        searchPaths += [
            NSString(string: "~/.local/bin").expandingTildeInPath,
            NSString(string: "~/bin").expandingTildeInPath,
            "/opt/homebrew/bin", "/usr/local/bin", "/opt/homebrew/opt/openjdk/bin", "/usr/local/opt/openjdk/bin",
            "/usr/bin", "/bin",
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            searchPaths += path.split(separator: ":").map(String.init)
        }

        for directory in searchPaths {
            let candidate = directory + "/" + name
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    public static func run(read: ReadDetail,
                           sequence: String,
                           mateSequence: String?,
                           configuration: Configuration) throws -> Result {
        let queryLength = sequence.count
        guard !sequence.isEmpty else { throw Failure.noSequence }
        guard let executable = resolveExecutable(configuration.executable) else {
            throw Failure.executableMissing(configuration.executable)
        }
        if let problem = configuration.tool.indexProblem(forReference: configuration.referencePath) {
            throw Failure.indexMissing(problem + " " + configuration.tool.indexRemedy)
        }

        // Per user temporary directory, removed as soon as the aligner exits.
        let workspace = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("gb-realign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let readsURL = workspace.appendingPathComponent("read.fq")
        var fastq = fastqRecord(name: read.name, sequence: sequence)
        let pairing = configuration.includeMate && configuration.tool != .minimap2 && !(mateSequence ?? "").isEmpty
        if pairing, let mateSequence {
            fastq += fastqRecord(name: read.name, sequence: mateSequence)
        }
        try ReadOnly.write(Data(fastq.utf8), to: readsURL.path, against: [configuration.referencePath])

        var arguments = configuration.tool.leadingArguments
        // Two records of one name are a pair only under -p, and bwa pairs
        // them, the concordant pair scored up and a mate rescued, only
        // knowing the library's insert size, which one pair cannot tell it.
        if pairing {
            arguments.append("-p")
            if let insert = configuration.insertSize { arguments += ["-I", "\(insert.mean),\(insert.deviation)"] }
        }
        arguments += configuration.reporting.arguments(for: configuration.tool)
        let extra = configuration.extraArguments
            .split(whereSeparator: \.isWhitespace).map(String.init)
        arguments.append(contentsOf: extra)
        arguments.append(RealignmentIndexStore.reference(for: configuration.referencePath, tool: configuration.tool))
        arguments.append(readsURL.path)

        let started = Date()
        let finished = try Subprocess.run(URL(fileURLWithPath: executable), arguments: arguments)
        let elapsed = Date().timeIntervalSince(started)

        let errorText = String(decoding: finished.stderr, as: UTF8.self)
        guard finished.status == 0 else {
            throw Failure.failed(status: finished.status, message: lastLines(errorText, count: 3))
        }

        return Result(hits: parse(String(decoding: finished.stdout, as: UTF8.self),
                                  queryLength: queryLength,
                                  querySequence: sequence,
                                  expandTags: configuration.reporting.expandTags),
                      command: displayCommand(executable: executable, arguments: arguments,
                                              readsPath: readsURL.path),
                      elapsedSeconds: elapsed,
                      stderrTail: lastLines(errorText, count: 2))
    }

    /// The command as someone would type it: the aligner by name, the home
    /// directory as ~, and the temporary FASTQ, which is deleted the moment
    /// the run ends, as read.fq. The full temporary path was both unrunnable
    /// and a long string of noise under the results.
    static func displayCommand(executable: String, arguments: [String],
                               readsPath: String) -> String {
        let home = NSHomeDirectory()
        let words = [URL(fileURLWithPath: executable).lastPathComponent] + arguments.map { word in
            if word == readsPath { return "read.fq" }
            return word.hasPrefix(home + "/") ? "~" + word.dropFirst(home.count) : word
        }
        return words.joined(separator: " ")
    }

    private static func fastqRecord(name: String, sequence: String) -> String {
        "@\(name)\n\(sequence)\n+\n\(String(repeating: "I", count: sequence.count))\n"
    }

    /// The useful part of an aligner's stderr.
    ///
    /// These tools narrate their progress, so the tail is usually noise. Lines
    /// that name a failure are preferred, and the result is trimmed so the UI
    /// shows a sentence rather than a paragraph.
    static func lastLines(_ text: String, count: Int) -> String {
        let lines = text
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let markers = ["error", "fail", "cannot", "unable", "unexpected", "no such", "corrupt"]
        let complaints = lines.filter { line in
            let lowered = line.lowercased()
            return markers.contains { lowered.contains($0) }
        }

        let chosen = complaints.isEmpty ? Array(lines.suffix(count)) : Array(complaints.prefix(count))
        let joined = chosen.joined(separator: " ")
        return joined.count > 240 ? String(joined.prefix(240)) + "..." : joined
    }

    private static func parse(_ sam: String, queryLength: Int,
                              querySequence: String = "",
                              expandTags: Bool = true) -> [Hit] {
        var hits: [Hit] = []
        var seen = Set<String>()

        func add(_ hit: Hit) {
            // A place reported both as a record and inside a tag is one place.
            let place = "\(hit.contig):\(hit.position):\(hit.isReverse)"
            guard seen.insert(place).inserted else { return }
            hits.append(hit)
        }

        for line in sam.split(separator: "\n") where !line.hasPrefix("@") {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count >= 11,
                  let flag = Int(columns[1]),
                  let position = Int(columns[3]),
                  let quality = Int(columns[4]) else { continue }
            // Unplaced, or the mate's own record, when aligned as a pair.
            if flag & 0x4 != 0 || flag & 0x80 != 0 { continue }

            var editDistance: Int?
            var score: Int?
            var alternatives = ""
            var splits = ""
            for column in columns.dropFirst(11) {
                if column.hasPrefix("NM:i:") { editDistance = Int(column.dropFirst(5)) }
                if column.hasPrefix("AS:i:") { score = Int(column.dropFirst(5)) }
                if column.hasPrefix("XA:Z:") { alternatives = String(column.dropFirst(5)) }
                if column.hasPrefix("SA:Z:") { splits = String(column.dropFirst(5)) }
            }

            add(Hit(id: "\(columns[2])-\(position)-\(flag)",
                    contig: String(columns[2]),
                    position: position,
                    mappingQuality: quality,
                    cigar: String(columns[5]),
                    isReverse: flag & 0x10 != 0,
                    isSecondary: flag & 0x100 != 0,
                    isSupplementary: flag & 0x800 != 0,
                    editDistance: editDistance,
                    alignmentScore: score,
                    queryLength: queryLength,
                    origin: .record,
                    querySequence: querySequence))

            guard expandTags else { continue }
            for hit in parseXA(alternatives, queryLength: queryLength,
                               querySequence: querySequence) { add(hit) }
            for hit in parseSA(splits, queryLength: queryLength,
                               querySequence: querySequence) { add(hit) }
        }

        // Descending score, as BLAT results are ordered. Records come before
        // tag entries at equal score, since they carry a MAPQ to judge by.
        return hits.sorted {
            $0.pslScore != $1.pslScore ? $0.pslScore > $1.pslScore
                : $0.origin == .record && $1.origin != .record
        }
    }

    /// bwa's XA tag: `chr,±pos,CIGAR,NM;` repeated. These are the other places
    /// the read fits, and the reason its MAPQ is low. No MAPQ of their own.
    private static func parseXA(_ tag: String, queryLength: Int,
                                querySequence: String) -> [Hit] {
        SamTags.alternatives(tag).map { placement in
            Hit(id: "xa-\(placement.entry)",
                contig: placement.contig,
                position: placement.position,
                mappingQuality: -1,
                cigar: placement.cigar,
                isReverse: placement.isReverse,
                isSecondary: true,
                isSupplementary: false,
                editDistance: placement.editDistance,
                alignmentScore: nil,
                queryLength: queryLength,
                origin: .xa,
                querySequence: querySequence)
        }
    }

    /// The SA tag: `rname,pos,strand,CIGAR,mapQ,NM;` repeated. Parts of the
    /// read that aligned elsewhere, which is what a split read looks like.
    private static func parseSA(_ tag: String, queryLength: Int,
                                querySequence: String) -> [Hit] {
        SamTags.splits(tag).map { placement in
            Hit(id: "sa-\(placement.entry)",
                contig: placement.contig,
                position: placement.position,
                mappingQuality: placement.mappingQuality ?? -1,
                cigar: placement.cigar,
                isReverse: placement.isReverse,
                isSecondary: false,
                isSupplementary: true,
                editDistance: placement.editDistance,
                alignmentScore: nil,
                queryLength: queryLength,
                origin: .sa,
                querySequence: querySequence)
        }
    }
}
