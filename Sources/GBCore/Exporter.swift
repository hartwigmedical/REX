import Foundation
import CHTSlib

/// Writes a subset of reads back out as a BAM, or as a table of chosen fields.
///
/// Output goes wherever the caller says, which for patient data means a location
/// the user already has access to. Nothing is written to a shared temporary path.
public enum Exporter {

    public struct Selection: Sendable {
        /// Read names to export. Empty means whatever the regions contain.
        public var names: Set<UInt64>
        /// Regions to sweep when no name index is available, or when capturing
        /// everything currently on screen.
        public var regions: [Locus]
        public var includeSupplementary: Bool
        public var includeSecondary: Bool
        /// Unmapped reads, placed beside their mates.
        public var includeUnmapped: Bool
        /// What every record must pass, as in the view: duplicates are out
        /// unless it says otherwise. Its Downsample leaves none out here.
        public var filter: ReadRules.Filter
        /// Reads written whatever the filter says, as the view shows them.
        public var pinned: Set<UInt64>
        /// Only these records of the names, when they were picked one by one
        /// rather than with their mates and other alignments.
        public var records: Set<AlignmentWindow.RecordKey>?

        /// A read's mate and its other alignments share its name, so a read
        /// exported by name brings them with it; there is no choice to make.
        public init(names: Set<UInt64> = [], regions: [Locus] = [],
                    includeSupplementary: Bool = true, includeSecondary: Bool = true, includeUnmapped: Bool = true,
                    filter: ReadRules.Filter = ReadRules.Filter(), pinned: Set<UInt64> = [],
                    records: Set<AlignmentWindow.RecordKey>? = nil) {
            self.names = names
            self.regions = regions
            self.includeSupplementary = includeSupplementary
            self.includeSecondary = includeSecondary
            self.includeUnmapped = includeUnmapped
            self.filter = filter
            self.pinned = pinned
            self.records = records
        }
    }

    public struct Summary: Sendable {
        public let recordsWritten: Int
        public let namesMatched: Int
        public let outputPath: String
        /// The index written beside a BAM, nil when it could not be.
        public let indexPath: String?
    }

    /// Fields a table export can carry. Tags are named separately.
    public enum Column: String, CaseIterable, Sendable, Identifiable {
        case readName = "read_name"
        case source = "source"
        case contig = "contig"
        case position = "position"
        case endPosition = "end_position"
        case strand = "strand"
        case mappingQuality = "mapq"
        case flag = "flag"
        case cigar = "cigar"
        case leftClip = "left_clip"
        case rightClip = "right_clip"
        case mateContig = "mate_contig"
        case matePosition = "mate_position"
        case insertSize = "insert_size"
        case alignmentType = "alignment_type"
        case pairEnd = "pair_end"
        case readLength = "read_length"
        case sequence = "sequence"
        case qualities = "qualities"

        public var id: String { rawValue }
    }

    public static let defaultColumns: [Column] = [
        .readName, .source, .contig, .position, .strand, .mappingQuality, .cigar, .alignmentType,
    ]

    // MARK: - Equivalent samtools command

    /// The samtools invocation that would produce the same output.
    ///
    /// Shown so what the app did is reproducible on the command line, and can be
    /// pointed at other BAMs without redoing the selection by hand.
    ///
    /// From the selection alone, the same one the export runs with, so the
    /// command and the file cannot disagree; the view's own filters once went
    /// into the command and not into the file. Throws, saying why, when no
    /// samtools line picks the same reads. `namesFile` lists the selection's
    /// names, looked for in the whole file when `hasNameIndex`, as an export
    /// with one looks, and in the regions when not.
    public static func samtoolsCommand(sourcePath: String,
                                       selection: Selection,
                                       outputPath: String,
                                       namesFile: String?,
                                       hasNameIndex: Bool = false) throws -> String {
        guard selection.records == nil else {
            throw HtsError.ioFailed("samtools picks reads by name, with every record they have, not one by one")
        }
        let filter = selection.filter
        var arguments = ["samtools", "view", "-b"]
        if filter.minimumMappingQuality > 0 { arguments += ["-q", "\(filter.minimumMappingQuality)"] }
        var excluded = 0
        if !selection.includeUnmapped { excluded |= 0x4 }
        if filter.hideSecondary || !selection.includeSecondary { excluded |= 0x100 }
        if filter.hideDuplicates { excluded |= 0x400 }
        if filter.hideSupplementary || !selection.includeSupplementary { excluded |= 0x800 }
        if excluded != 0 { arguments += ["-F", "0x" + String(excluded, radix: 16).uppercased()] }
        if let expression = try filter.samtoolsExpression() { arguments += ["-e", shellQuoted(expression)] }

        var regions = selection.regions
        if let namesFile, !selection.names.isEmpty {
            arguments += ["-N", shellQuoted(namesFile)]
            if hasNameIndex { regions = [] }
        }
        // A read two regions reach comes out once with -M, and in the file's order.
        if regions.count > 1 { arguments.append("-M") }

        arguments += ["-o", shellQuoted(outputPath), shellQuoted(sourcePath)]
        arguments += regions.map { shellQuoted($0.regionString) }
        return arguments.joined(separator: " ") + " \\\n  && samtools index " + shellQuoted(outputPath)
    }

    public static func shellQuoted(_ value: String) -> String {
        value.allSatisfy { $0.isLetter || $0.isNumber || "./_-:,".contains($0) }
            ? value
            : "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Gathering

    /// Every record matching the selection, in the order htslib returns them.
    ///
    /// With a name index the whole file is reachable, so a read's mate and its
    /// supplementary alignments are found wherever they landed. Without one the
    /// supplied regions are swept instead.
    ///
    /// `progress` hears how far through it is, from 0 to 1: the names looked
    /// up, or the bases of the regions passed.
    public static func gather(reader: BamReader,
                       index: NameIndexReader?,
                       selection: Selection,
                       shouldStop: () -> Bool = { false },
                       progress: (Double) -> Void = { _ in },
                       visit: (UnsafeMutablePointer<bam1_t>) -> Void) throws -> Int {
        var matched = 0
        var visited = 0
        // Asked now and then, and between queries, rather than at every record.
        func stopping() -> Bool {
            visited += 1
            return visited % 4_096 == 0 && shouldStop()
        }

        // The view's own two checks, so what it hides is not written.
        let checks = RecordChecks(selection.filter, header: reader.expressionHeader)
        func accept(_ record: UnsafeMutablePointer<bam1_t>) -> Bool {
            if record.isSecondary && !selection.includeSecondary { return false }
            if record.isSupplementary && !selection.includeSupplementary { return false }
            if record.isUnmapped && !selection.includeUnmapped { return false }
            let isPinned = !selection.pinned.isEmpty
                && selection.pinned.contains(record.withQueryNameBytes { NameHash.of($0) })
            if !isPinned, !AlignmentWindow.passes(record, filter: selection.filter)
                || checks?.passes(record) == false { return false }
            if !selection.names.isEmpty {
                let hash = record.withQueryNameBytes { NameHash.of($0) }
                guard selection.names.contains(hash) else { return false }
                if let records = selection.records {
                    let key = AlignmentWindow.RecordKey(nameHash: hash,
                                                        position: Int32(truncatingIfNeeded: record.pointee.core.pos),
                                                        flag: record.pointee.core.flag,
                                                        cigar: Cigar.hash(Cigar.operations(of: record)))
                    guard records.holds(key) else { return false }
                }
            }
            return true
        }

        if !selection.names.isEmpty, let index {
            // Positions can repeat across names, so each one is visited once.
            var seen = Set<String>()
            for (done, hash) in selection.names.enumerated() {
                progress(Double(done) / Double(selection.names.count))
                for candidate in index.candidates(for: hash) {
                    guard let contig = reader.referenceName(candidate.tid) else { continue }
                    let key = "\(candidate.tid):\(candidate.position)"
                    guard seen.insert(key).inserted else { continue }
                    if shouldStop() { throw Stopped() }
                    let region = "\(contig):\(candidate.position + 1)-\(candidate.position + 1)"
                    try reader.forEachRecord(region: region) { record in
                        if stopping() { return false }
                        if Int32(record.position) == candidate.position, accept(record) {
                            visit(record)
                            matched += 1
                        }
                        return true
                    }
                }
            }
            if shouldStop() { throw Stopped() }
            return matched
        }

        let bases = max(1, selection.regions.reduce(0) { $0 + $1.length })
        var passed = 0
        // A record two regions reach, the view and a selected read's place
        // say, is written once.
        var taken = Set<RecordIdentity>()
        for region in selection.regions {
            if shouldStop() { throw Stopped() }
            try reader.forEachRecord(region: region.regionString) { record in
                if stopping() { return false }
                if visited % 4_096 == 0 {
                    let into = min(max(0, Int(record.pointee.core.pos) - region.start), region.length)
                    progress(Double(passed + into) / Double(bases))
                }
                if accept(record) {
                    if selection.regions.count > 1, !taken.insert(RecordIdentity(record)).inserted { return true }
                    visit(record)
                    matched += 1
                }
                return true
            }
            passed += region.length
            progress(Double(passed) / Double(bases))
        }
        if shouldStop() { throw Stopped() }
        return matched
    }

    // MARK: - BAM

    /// Writes matching records to `<prefix>.bam` and builds its index.
    public static func exportBam(sourcePath: String,
                                 indexPath: String? = nil,
                                 index: NameIndexReader?,
                                 selection: Selection,
                                 outputPrefix: String,
                                 referenceFasta: String? = nil,
                                 protecting others: [String?] = [],
                                 shouldStop: () -> Bool = { false },
                                 progress: (Double) -> Void = { _ in }) throws -> Summary {
        let reader = try BamReader(path: sourcePath, indexPath: indexPath,
                                   threads: 4, referenceFasta: referenceFasta)
        // A CRAM subset is written as BAM, because a CRAM needs its reference
        // wherever it goes and a self contained subset travels better.
        let outputPath = outputPrefix.hasSuffix(".bam") ? outputPrefix : outputPrefix + ".bam"
        // Checked before anything opens: "wb" truncates on the spot. Against
        // every BAM open, not this one alone, now that a file of the same
        // name is replaced with one click.
        for written in [outputPath, outputPath + ".bai"] {
            try ReadOnly.check(written, against: [sourcePath, indexPath] + others)
        }

        // Records are collected first so they can be written in coordinate
        // order, which is what makes the output indexable.
        var records: [UnsafeMutablePointer<bam1_t>] = []
        defer { for record in records { bam_destroy1(record) } }

        let matched = try gather(reader: reader, index: index, selection: selection,
                                 shouldStop: shouldStop, progress: progress) { record in
            if let copy = bam_dup1(record) { records.append(copy) }
        }
        let (written, index) = try BamWriter.write(&records, header: reader.headerPointer,
                                                   to: outputPath, sources: [sourcePath, indexPath] + others)

        var names = Set<UInt64>()
        for record in records { names.insert(record.withQueryNameBytes { NameHash.of($0) }) }

        return Summary(recordsWritten: written,
                       namesMatched: selection.names.isEmpty ? names.count : matched,
                       outputPath: outputPath,
                       indexPath: index)
    }

    // MARK: - Table

    public static func header(columns: [Column], tags: [String]) -> String {
        (columns.map(\.rawValue) + tags.map { "tag_" + $0 }).joined(separator: "\t")
    }

    /// Writes one row per alignment to `<prefix>.tsv` or `.txt`.
    public static func exportTable(sourcePath: String,
                                   indexPath: String? = nil,
                                   referenceFasta: String? = nil,
                                   sourceLabel: String,
                                   index: NameIndexReader?,
                                   selection: Selection,
                                   columns: [Column],
                                   tags: [String],
                                   outputPath: String,
                                   protecting others: [String?] = [],
                                   shouldStop: () -> Bool = { false },
                                   progress: (Double) -> Void = { _ in }) throws -> Summary {
        try ReadOnly.check(outputPath, against: [sourcePath, indexPath] + others)
        let reader = try BamReader(path: sourcePath, indexPath: indexPath,
                                   threads: 4, referenceFasta: referenceFasta)
        var lines = [header(columns: columns, tags: tags)]

        let matched = try gather(reader: reader, index: index, selection: selection,
                                 shouldStop: shouldStop, progress: progress) { record in
            lines.append(row(record, reader: reader, sourceLabel: sourceLabel,
                             columns: columns, tags: tags))
        }

        try (lines.joined(separator: "\n") + "\n")
            .write(toFile: outputPath, atomically: true, encoding: .utf8)

        return Summary(recordsWritten: lines.count - 1,
                       namesMatched: matched,
                       outputPath: outputPath,
                       indexPath: nil)
    }

    private static func row(_ record: UnsafeMutablePointer<bam1_t>,
                            reader: BamReader,
                            sourceLabel: String,
                            columns: [Column],
                            tags: [String]) -> String {
        let fields = samFields(record, header: reader.headerPointer)
        var values: [String] = []
        for column in columns {
            switch column {
            case .readName: values.append(record.queryName)
            case .source: values.append(sourceLabel)
            case .contig: values.append(reader.referenceName(record.tid) ?? "*")
            case .position: values.append("\(record.position + 1)")
            case .endPosition: values.append("\(record.endPosition)")
            case .strand: values.append(record.isReverse ? "-" : "+")
            case .mappingQuality: values.append("\(record.mappingQuality)")
            case .flag: values.append("\(record.flag)")
            case .cigar: values.append(Cigar.string(Cigar.operations(of: record)))
            case .leftClip: values.append("\(Cigar.softClips(Cigar.operations(of: record)).leading)")
            case .rightClip: values.append("\(Cigar.softClips(Cigar.operations(of: record)).trailing)")
            case .mateContig: values.append(reader.referenceName(record.mateTid) ?? "*")
            case .matePosition: values.append("\(record.matePosition + 1)")
            case .insertSize: values.append("\(record.insertSize)")
            case .alignmentType:
                values.append(record.isSupplementary ? "supplementary"
                              : record.isSecondary ? "secondary" : "primary")
            case .pairEnd:
                values.append(record.flag & UInt16(BAM_FREAD1) != 0 ? "R1" : record.flag & UInt16(BAM_FREAD2) != 0 ? "R2" : "")
            case .readLength: values.append("\(record.pointee.core.l_qseq)")
            case .sequence: values.append(fields.count > 9 ? fields[9] : "")
            case .qualities: values.append(fields.count > 10 ? fields[10] : "")
            }
        }
        let available = tagValues(fields)
        for tag in tags { values.append(available[tag] ?? "") }
        return values.joined(separator: "\t")
    }

    private static func samFields(_ record: UnsafeMutablePointer<bam1_t>,
                                  header: UnsafeMutablePointer<sam_hdr_t>) -> [String] {
        var line = kstring_t()
        defer { free(line.s) }
        guard sam_format1(header, record, &line) >= 0, let text = line.s else { return [] }
        return String(cString: text).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    }

    private static func tagValues(_ fields: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for column in fields.dropFirst(11) {
            let parts = column.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 3 { out[parts[0]] = parts[2] }
        }
        return out
    }

    /// Tags present on a record, read from its formatted form so the values
    /// match what samtools would print.
    public static func tagValues(_ record: UnsafeMutablePointer<bam1_t>,
                                 header: UnsafeMutablePointer<sam_hdr_t>) -> [String: String] {
        tagValues(samFields(record, header: header))
    }


    /// Tags seen across the records a selection would export, for offering a
    /// column list rather than making the user remember tag names.
    public static func availableTags(sourcePath: String,
                                     indexPath: String? = nil,
                                     referenceFasta: String? = nil,
                                     index: NameIndexReader?,
                                     selection: Selection,
                                     limit: Int = 400) throws -> [String] {
        let reader = try BamReader(path: sourcePath, indexPath: indexPath,
                                   threads: 4, referenceFasta: referenceFasta)
        var seen = Set<String>()
        var inspected = 0
        _ = try gather(reader: reader, index: index, selection: selection) { record in
            guard inspected < limit else { return }
            inspected += 1
            for tag in tagValues(record, header: reader.headerPointer).keys { seen.insert(tag) }
        }
        return seen.sorted()
    }
}
