import SwiftUI
import AppKit
import GBCore
import Perception

// MARK: - Read inspector

extension ReadDetail {
    /// SAM's TLEN as what it measures, for the Read pane and Hover's card:
    /// the fragment's length, its sign only saying which of the pair sits
    /// leftmost. Nil for a single read, one whose mate has no place, and a
    /// supplementary, whose TLEN, where an aligner sets one, measures from a
    /// piece of the read rather than the fragment, so is left to the primary.
    var insert: (value: String, help: String)? {
        guard isPaired, mateContig != nil, !isSupplementary else { return nil }
        guard insertSize != 0 else {
            return ("not given", "TLEN is 0: the mate is unmapped or on another chromosome")
        }
        return ("\(Coordinates.grouped(abs(insertSize))) bp",
                "TLEN \(insertSize): \(insertSize > 0 ? "this read" : "its mate") is leftmost. Its sign only says "
                    + "which read of the pair is leftmost, + for the leftmost and − for the other, as IGV shows it.")
    }
}

struct ReadInspector: View {
    let read: ReadDetail
    /// The BAM it came from, by file name, and by id for its mate.
    var sourceName: String?
    var sourceId: UUID?
    /// Closes the pane, or the window the read was popped out into.
    var onClose: () -> Void
    /// Opens the read in a window of its own; nil once it is in one.
    var onPopOut: (() -> Void)?
    var point: ReadPoint? = nil
    /// What bwa made of this read.
    let realignment: ReadRealignment
    @State private var showTars = false
    @State private var readReference: ReadReference?
    /// The mate of a read popped out into a window of its own, looked for
    /// there: the model's is the last read clicked's, by then another's.
    @State private var windowMate: BrowserModel.MateLookup?

    /// Where looking for this read's mate stands: the pane's from the model,
    /// a window's its own, and a record only when it is this read's mate.
    private var mateLookup: BrowserModel.MateLookup? {
        let lookup = onPopOut == nil ? windowMate : model.mateLookup
        if case .found(let mate) = lookup, !mate.isMate(of: read) { return nil }
        return lookup
    }

    /// The mate's own record when the mate is split and this read is not,
    /// as the other read of a fusion's junction read is: the mate's SA tag
    /// says where the rest of it aligns.
    private var splitMate: ReadDetail? {
        guard read.supplementaryAlignments.isEmpty, case .found(let mate) = mateLookup,
              !mate.supplementaryAlignments.isEmpty else { return nil }
        return mate
    }

    /// The read's buttons under a name for what they do, the names in a
    /// column so the rows' buttons line up. In a narrow pane they wrap onto
    /// a second line, where on one they were cut off.
    private func buttonRow<Content: View>(_ name: String, @ViewBuilder _ buttons: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(name)
                .panelHeading(size: 8)
                .frame(width: 58 * Theme.uiScale, alignment: .leading)
            FlowLayout(spacing: 6) { buttons() }
        }
    }

    /// MAPQ, strand, which read of its pair, the pair's orientation and its
    /// insert size side by side, at the top: what a read is looked at for
    /// first. The CIGAR has the row under them, where a long one wraps across
    /// the card: beside five cells it had a few characters' width.
    private var mappingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                mappingCell("MAPQ", "\(read.mappingQuality)").fixedSize()
                mappingCell("Strand", read.isReverse ? "reverse" : "forward").fixedSize()
                if !read.pairEnd.isEmpty { mappingCell("Pair", read.pairEnd).fixedSize() }
                if let orientation = read.pairOrientation { mappingCell("Orientation", orientation).fixedSize() }
                if let insert = read.insert { mappingCell("Insert", insert.value).fixedSize().help(insert.help) }
            }
            mappingCell("CIGAR", read.cigar, cigar: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardChrome()
        .tourTarget("readMapping")
    }

    private func mappingCell(_ label: String, _ value: String, cigar: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .panelHeading(size: 8)
            Text(cigar ? CigarText.attributed(value) : AttributedString(value))
                .font(.ui(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.swiftUIText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copyChip(_ name: String, _ value: @autoclosure @escaping () -> String, label: String) -> some View {
        HStack(spacing: 3) {
            Text(name).panelNote(size: 9)
            CopyButton(value: value(), label: label)
        }
    }

    private func pointTitle(_ point: ReadPoint) -> String {
        switch point {
        case .base(let position, _, let clipped):
            return (clipped ? "Soft clipped, at " : "At ") + "\(read.contig):\(coordinate(position))"
        case .deletion(let position):
            return "At \(read.contig):\(coordinate(position))"
        case .insertion(let after, _, let length):
            return "\(length) bp inserted after \(read.contig):\(coordinate(after))"
        }
    }

    private func pointBases(_ point: ReadPoint) -> [(base: String, quality: String, ultima: [String], reference: String?)] {
        let offsets: Range<Int>
        var position: Int?
        switch point {
        case .base(let at, let offset, let clipped):
            offsets = offset..<offset + 1
            position = clipped ? nil : at
        case .insertion(_, let offset, let length):
            offsets = offset..<offset + length
        case .deletion:
            return []
        }
        let sequence = Array(read.sequence)
        let qualities = read.qualities
        let ultima = UltimaTags.perBase(read.tags)
        let reference = position.flatMap { readReference?.base(at: $0) }.map { String(UnicodeScalar($0)).uppercased() }
        return offsets.map { at in
            let base = sequence.indices.contains(at) ? String(sequence[at]) : "?"
            return (base, qualities.indices.contains(at) ? "Q\(qualities[at])" : "no quality",
                    [ultima.tp.indices.contains(at) ? "tp \(ultima.tp[at])" : nil,
                     ultima.t0.indices.contains(at) ? "t0 \(ultima.t0[at])" : nil].compactMap { $0 },
                    reference.flatMap { $0 == base.uppercased() ? nil : $0 })
        }
    }

    private func pointRows(_ point: ReadPoint) -> [SelectableFields.Row] {
        if case .deletion = point { return [.init(label: "Base", value: "deleted in this read")] }
        let bases = pointBases(point)
        return bases.enumerated().map { index, entry in
            .init(label: bases.count == 1 ? "Base" : "\(index + 1)",
                  value: ([entry.base, entry.quality] + entry.ultima + (entry.reference.map { ["ref \($0)"] } ?? []))
                    .joined(separator: "  "))
        }
    }

    private func pointTable(_ point: ReadPoint) -> String? {
        let bases = pointBases(point)
        guard !bases.isEmpty else { return nil }
        let ultima = bases.contains { !$0.ultima.isEmpty }
        let lines = bases.map { entry in
            ([entry.base, entry.quality.replacingOccurrences(of: "Q", with: "")]
             + (ultima ? entry.ultima.map { String($0.split(separator: " ").last ?? "") } : []))
                .joined(separator: "\t")
        }
        return ((ultima ? ["base\tquality\ttp\tt0"] : ["base\tquality"]) + lines).joined(separator: "\n")
    }

    /// Where one record aligns, shown the same way for the read and its mate;
    /// the read's MAPQ, strand and CIGAR are its top card's instead.
    private func alignmentFields(_ detail: ReadDetail, mapping: Bool) -> [SelectableFields.Row] {
        var rows: [SelectableFields.Row] = [
            .init(label: "End", value: coordinate(detail.endPosition - 1)),
            .init(label: "Span", value: "\(grouped(detail.endPosition - detail.position)) bp"),
        ]
        if mapping {
            rows += [
                .init(label: "MAPQ", value: "\(detail.mappingQuality)"),
                .init(label: "Strand", value: detail.isReverse ? "reverse" : "forward"),
                .init(label: "CIGAR", value: detail.cigar, cigars: .whole),
            ]
            if !detail.pairEnd.isEmpty { rows.append(.init(label: "Pair", value: detail.pairEnd)) }
        }
        if detail.leadingSoftClip > 0 || detail.trailingSoftClip > 0 {
            rows.append(.init(label: "Clipped", value: "\(detail.leadingSoftClip) left, \(detail.trailingSoftClip) right"))
        }
        return rows
    }

    /// The Alignment card's rows: where the read lies, then its tags.
    private var alignmentRows: [SelectableFields.Row] {
        var rows: [SelectableFields.Row] = [.init(label: "Position", value: "\(read.contig):\(coordinate(read.position))")]
        rows += alignmentFields(read, mapping: false)
        // Ultima's tags, and Redux's for Ultima, are put in words with
        // their meaning on hover.
        let ultima = UltimaTags.isUltima(read.tags)
        for tag in read.tags {
            if let reading = UltimaTags.reading(tag.0, tag.1, sequence: read.sequence,
                                                ultima: ultima, base: Coordinates.base) {
                rows.append(.init(label: tag.0, value: reading.value, help: reading.meaning))
            } else {
                // A read group, sample, library or platform unit
                // commonly carries a sample's ID: covered in a screenshot.
                rows.append(.init(label: tag.0, value: tag.1, namesASample: ["RG", "SM", "LB", "PU"].contains(tag.0),
                                  cigars: CigarPlace.of(tag: tag.0)))
            }
        }
        return rows
    }

    /// The read's other alignments, from its SA tag, each place a link there.
    private var otherAlignments: TextBuilder {
        var built = TextBuilder()
        built.paragraph = TextBuilder.paragraph(tabs: [150, 166], after: 3)
        for (index, other) in read.supplementaryAlignments.enumerated() {
            if index > 0 { built.newline() }
            built.add("\(other.contig):\(coordinate(other.position - 1))", Fonts.monospaced(11),
                      value: true, link: "\(index)")
            built.add("\t", Fonts.monospaced(11))
            built.add(other.strand, Fonts.system(10), Theme.dimText, value: true)
            built.add("\t", Fonts.monospaced(11))
            built.addCigars(other.cigar, Fonts.monospaced(9), Theme.dimText)
        }
        return built
    }

    /// The Mate card's title. A supplementary is a piece of its read, so its
    /// mate is named as the read's: SAM gives every record of a pair the other
    /// read's primary as its mate.
    private var mateTitle: String {
        guard read.isSupplementary, !read.pairEnd.isEmpty else { return "Mate" }
        return "Mate of \(read.pairEnd): \(read.pairEnd == "R1" ? "R2" : "R1")"
    }

    /// The Mate card's rows: where the mate lies, and once its own record is
    /// read, how it aligns.
    private func mateRows(on contig: String) -> [SelectableFields.Row] {
        var rows: [SelectableFields.Row] = [.init(label: "Position", value: "\(contig):\(coordinate(read.matePosition))")]
        if case .found(let other) = mateLookup {
            // Fetched from the mate's own record: none of this is
            // in the record being inspected.
            rows += alignmentFields(other, mapping: true)
            if let score = other.tags.first(where: { $0.0 == "AS" })?.1 {
                rows.append(.init(label: "AS", value: score))
            }
            if let distance = other.tags.first(where: { $0.0 == "NM" })?.1 {
                rows.append(.init(label: "NM", value: distance))
            }
        }
        return rows
    }

    @ViewBuilder private func otherBam(_ source: BamSource, in trace: ReadTrace) -> some View {
        let entries = trace.entries(from: source.id)
        let hidden = model.traceHiddenBySource[source.id] ?? 0
        let unread = trace.unreadSources[source.id]
        panelCard("Also in \(model.shownName(of: source))", titleIsAName: true) {
            if !entries.isEmpty {
                SelectableText(traceText(entries), onLink: { link in
                    if let index = Int(link), entries.indices.contains(index) { model.go(to: entries[index]) }
                }) { index in
                    if entries.indices.contains(index) {
                        CopyButton(value: entries[index].locusString, label: "Copy locus, as samtools takes it")
                    }
                }
                .tourTarget("alsoIn")
            } else if !model.traceIsFull {
                HStack(spacing: 6) {
                    ThinkingOrb(state: .searching, size: 10)
                    Text("Looking").panelNote()
                }
            } else if hidden == 0, unread == nil {
                Text(source.changedOnDisk != nil
                     ? "Not in view, and its file changed on disk, so the rest of it was not searched"
                     : trace.partialSources.contains(source.id)
                     ? "Not in view, and without its read name index the rest of it was not searched"
                     : "Not in this BAM")
                    .panelNote()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let unread {
                Text("Could not search this BAM: \(unread)")
                    .panelWarning()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if hidden > 0 {
                Label("\(hidden) \(entries.isEmpty ? "" : "more ")hidden by the Filter panel",
                      systemImage: "line.3.horizontal.decrease.circle")
                    .panelNote()
            }
        }
    }
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        // In a window of its own nothing around it is drawn again when Count
        // from changes, so it asks itself.
        let _ = model.settings.coordinateBase
        PanelFrame(title: "Read",
                   trailing: { HStack(spacing: 6) {
                       CopyButton(value: read.name, label: "Copy read name")
                       if let onPopOut {
                           Button(action: onPopOut) { Image(systemName: "macwindow.badge.plus") }
                               .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                               .help("Open this read in a window of its own, to set beside others")
                       }
                   } },
                   // Lets the read go, which closes the pane.
                   onClose: onClose) {
            Text(read.name)
                .font(.ui(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.swiftUIText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .namesASample()
                .task(id: read.samLine) {
                    let reference = await model.loadReadReference(for: read)
                    // The pane shows another read by now, and has its bases.
                    guard !Task.isCancelled else { return }
                    readReference = reference
                    // In a window of its own, the read's mate is looked for here.
                    if onPopOut == nil, read.flag & 1 != 0 {
                        windowMate = .looking
                        windowMate = await model.lookUpMate(of: read, from: sourceId)
                    }
                }
            if let sourceName {
                Label(sourceName, systemImage: "doc")
                    .panelNote()
                    .cutShort(.middle)
                    .namesASample()
            }

            // Said up front: everywhere else in the pane a supplementary,
            // secondary or duplicate record reads just like any other.
            let kinds = [
                read.isSupplementary ? ("SUPPLEMENTARY", "A part of the read aligned apart from its primary alignment.") : nil,
                read.isSecondary ? ("SECONDARY", "Another place the read aligns, besides its primary alignment.") : nil,
                read.isDuplicate ? ("DUPLICATE", "Flagged a duplicate: another read is from the same molecule and stands in for it.") : nil,
            ].compactMap { $0 }
            if !kinds.isEmpty {
                Text(kinds.map(\.0).joined(separator: " · "))
                    .font(.ui(size: 9, weight: .bold))
                    .foregroundStyle(Theme.swiftUIChipText)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Theme.swiftUIChipFill, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.swiftUIChipEdge))
                    .help(kinds.map(\.1).joined(separator: " "))
            }

            mappingCard
            if read.cigar.contains("H") {
                Text("This read has hard clipping. Those clipped bases are absent from this record; inspect its primary alignment to see them.")
                    .panelNote()
            }

            if read.flag & 1 != 0 {
                let mate = read.mappedMate
                buttonRow("MATE") {
                    Button { model.goToMate(of: read) } label: { Label("Go to Mate", systemImage: "arrow.left.arrow.right") }
                    .buttonStyle(ChipButtonStyle(isOn: true)).fixedSize()
                    .disabled(mate == nil)
                    .tourTarget("goToMate")
                    .help(mate == nil ? "The mate did not map."
                          : read.isSupplementary ? "Jump to the mate of the read this is a piece of, the pair pinned to the top rows"
                                                 : "Jump to the mate, the pair pinned to the top rows")
                    // A discordant pair puts its two halves where they cannot
                    // share a view, so the mate opens beside the read too.
                    Button { model.openMateBeside(of: read) } label: { Label("Open Mate Beside", systemImage: "arrow.right.square") }
                    .buttonStyle(ChipButtonStyle(isOn: true)).fixedSize()
                    .disabled(mate == nil)
                    .tourTarget("besideMate")
                    .help(mate == nil ? "The mate did not map."
                                      : "Show the mate's locus in the right half, the pair pinned to the top rows")
                    // A mate that did not map has nowhere to go to: its bases
                    // are what is wanted of it.
                    if read.flag & 8 != 0 { MateSequenceCopy(lookup: mateLookup) }
                }
            }

            // A fusion puts the two halves of one observation where they
            // cannot share a view. This opens the partner beside the read
            // rather than jumping away from it.
            if let other = read.supplementaryAlignments.first {
                buttonRow("OPEN BESIDE") {
                    // A supplementary's SA lists the rest of the read, its primary first.
                    Button {
                        model.openCompare(Locus.around(other.position, on: other.contig, span: 1200))
                    } label: { Label(read.isSupplementary ? "Primary" : "Supplementary",
                                     systemImage: "arrow.right.square") }
                    .uiControlSize(.small)
                    .help(read.isSupplementary ? "Show the primary alignment's locus in the right half"
                                               : "Show the supplementary's locus in the right half")
                }
            } else if let mate = splitMate, let other = mate.supplementaryAlignments.first {
                buttonRow("OPEN BESIDE") {
                    Button {
                        model.openCompare(Locus.around(other.position, on: other.contig, span: 1200))
                    } label: { Label("Mate's supplementary", systemImage: "arrow.right.square") }
                    .uiControlSize(.small)
                    .tourTarget("besideSupplementary")
                    .help("Show the locus of the mate's supplementary alignment in the right half")
                }
            }

            // Named as the row above is: these move the view there, those
            // open it beside.
            buttonRow("GO TO") {
                if let mate = splitMate {
                    let count = mate.supplementaryAlignments.count
                    Button { model.goToNextSupplementary(of: mate, isMate: true) } label: {
                        Label(count > 1 ? "Mate's supplementary (\(count))" : "Mate's supplementary",
                              systemImage: "arrow.triangle.branch")
                    }
                    .uiControlSize(.small)
                    .tourTarget("goToSupplementary")
                    .help("This read has no SA tag; its mate's lists where the rest of the mate aligns. "
                          + "Jump to the mate's supplementary alignment")
                } else {
                    let supplementaryCount = read.supplementaryAlignments.count
                    Button { model.goToNextSupplementary(of: read) } label: {
                        Label(read.isSupplementary
                              ? (supplementaryCount > 1 ? "Rest of read (\(supplementaryCount))" : "Primary")
                              : (supplementaryCount > 1 ? "Supplementary (\(supplementaryCount))" : "Supplementary"),
                              systemImage: "arrow.triangle.branch")
                    }
                    .uiControlSize(.small)
                    .disabled(supplementaryCount == 0)
                    .tourTarget("goToSupplementary")
                    .help(supplementaryCount == 0
                          ? "This read has no SA tag, so it crosses no breakpoint."
                          : read.isSupplementary ? "Jump through the rest of the read, its primary alignment first"
                                                 : "Jump to a supplementary alignment")
                }
            }

            buttonRow("REALIGN") {
                // BWA alone, as DNA is aligned, is a button of its own: most
                // reads want only that, and it sat behind BWA + TARS's dialog.
                ForEach(TarsRun.Route.allCases) { route in
                    Button {
                        if !model.isRunningTars {
                            model.realignRoute = route
                            model.runTars(read, from: sourceId)
                        }
                        showTars = true
                    } label: { Label(route.rawValue, systemImage: route == .bwa ? "text.alignleft" : "wand.and.stars") }
                    .uiControlSize(.small)
                    .tourTarget(route == .bwa ? "bwa" : "tars")
                    .help(route == .bwa
                          ? "Align the read, and its mate, with bwa-mem2 -Y against the genome, as the DNA pipeline does"
                          : "Align the read, and its mate, with bwa-mem2 -Y -T 19 -h 75 against the genome with transcripts, "
                            + "then lift it to the genome with TARS, as the RNA pipeline does")
                }
            }

            if let point {
                panelCard(pointTitle(point), copyValue: pointTable(point).map { table in { table } }) {
                    SelectableFields(rows: pointRows(point))
                        .tourTarget("readPoint")
                }
            }

            // Each card's rows one text, so a drag takes several at once.
            panelCard("Alignment") {
                SelectableFields(rows: alignmentRows)
                    .tourTarget("readFields")
            }

            panelCard("Flags") {
                // The number apart from the flags it adds up to, in hex too,
                // as the SAM spec and samtools -f and -F write it.
                SelectableFields(rows: [.init(label: "Value",
                                              value: "\(read.flag) · 0x\(String(read.flag, radix: 16, uppercase: true))")])
                WrappingChips(items: read.flagSummary)
            }

            if read.flag & 1 != 0 {
                if case .looking = mateLookup {
                    HStack(spacing: 6) {
                        ThinkingOrb(state: .searching, size: 12)
                        Text(read.mappedMate.map { "Reading the mate at \($0.contig):\(coordinate($0.position))…" }
                             ?? "Reading the mate…").panelNote()
                    }
                } else if case .found(let mate) = mateLookup, mate.isUnmapped, model.showUnmapped {
                    panelCard("Unmapped mate", info: "These bases have no reference alignment. Their stored coordinate only places the record beside its mate. Copy Mate Sequence gives them as sequenced, 5′ to 3′; its menu gives them as stored, or as FASTA or FASTQ as samtools writes them, named /1 or /2.") {
                        Text(mate.name).font(.ui(size: 10, design: .monospaced)).namesASample()
                        Text("\(mate.pairEnd) · \(mate.sequence.count) bases").font(.ui(size: 10))
                        // Shown as stored, which with 0x10 set is not as read.
                        if mate.isReverse {
                            Text("Stored reverse complemented, as its flag's 0x10 says")
                                .panelNote()
                        }
                        ScrollView(.horizontal) {
                            Text(mate.sequence).panelNote(size: 12, weight: .medium, design: .monospaced).textSelection(.enabled)
                        }
                        MateSequenceCopy(lookup: mateLookup)
                    }
                    .padding(5).background(Color.gray.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                } else if let mate = read.mateContig, read.mappedMate != nil {
                    panelCard(mateTitle) { SelectableFields(rows: mateRows(on: mate)) }
                } else if case .missing(let why) = mateLookup {
                    Text(why).panelNote()
                }
            }

            if !read.supplementaryAlignments.isEmpty {
                panelCard("Other alignments") {
                    // A click on a place goes there; the rest selects as text.
                    SelectableText(otherAlignments, onLink: { link in
                        guard let index = Int(link), read.supplementaryAlignments.indices.contains(index) else { return }
                        let other = read.supplementaryAlignments[index]
                        model.jump(toPosition: other.position + 1, contig: other.contig)
                    })
                }
            }

            if model.sources.count > 1, let trace = model.trace, trace.name == read.name {
                ForEach(model.sources.filter { $0.id != sourceId }) { other in
                    WithPerceptionTracking { otherBam(other, in: trace) }
                }
            }

            // Its info was the Bases setting's, which is in the Filter panel.
            panelCard("Sequence", info: "The bases as the BAM stores them, on the reference's forward strand, so a reverse read's are its reverse complement. LC and RC copy its soft clipped ends alone. The bars are each base's quality, 5′ to 3′: grey, amber below Q30, red below the dashed low-quality line, Q20 unless Settings says otherwise, fainter where clipped and purple where inserted, with a dot in the base's colour over each base that differs from the reference.") {
                HStack(spacing: 10) {
                    Text("\(read.sequence.count) bp")
                        .font(.ui(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.swiftUIText)
                    Spacer()
                    if !read.sequence.isEmpty {
                        CopyButton(value: read.sequence, label: "Copy read sequence")
                    }
                }
                let qualities = read.qualities
                if !qualities.isEmpty {
                    QualityStrip(sequence: Array(read.sequence.utf8), qualities: qualities, places: read.basePlaces,
                                 reference: readReference, reverse: read.isReverse, lowQuality: model.lowQuality,
                                 topQuality: sourceId.flatMap { model.source($0)?.topQuality } ?? 41,
                                 t0: UltimaTags.perBase(read.tags).t0)
                        .tourTarget("qualityStrip")
                    HStack(spacing: 8) {
                        copyChip("Quals", String(decoding: qualities.map { $0 &+ 33 }, as: UTF8.self),
                                 label: "Copy the base qualities as SAM writes them, Phred+33")
                        if let tp = read.tags.first(where: { $0.0 == "tp" })?.1 {
                            copyChip("tp", tp.split(separator: ",").dropFirst().joined(separator: ","),
                                     label: "Copy Ultima's tp, a value a base")
                        }
                        if let t0 = read.tags.first(where: { $0.0 == "t0" })?.1 {
                            copyChip("t0", t0, label: "Copy Ultima's t0, a quality a base, Phred+33")
                        }
                        Spacer()
                    }
                }
                if read.leadingSoftClip > 0 || read.trailingSoftClip > 0 {
                    HStack(spacing: 8) {
                        if let clip = Realigner.sequence(for: .leftClip, of: read) {
                            HStack(spacing: 3) {
                                Text("LC \(clip.count)").panelNote(size: 9)
                                CopyButton(value: clip, label: "Copy left clipped sequence")
                            }
                        }
                        if let clip = Realigner.sequence(for: .rightClip, of: read) {
                            HStack(spacing: 3) {
                                Text("RC \(clip.count)").panelNote(size: 9)
                                CopyButton(value: clip, label: "Copy right clipped sequence")
                            }
                        }
                        if let aligned = Realigner.sequence(for: .alignedBases, of: read) {
                            HStack(spacing: 3) {
                                Text("Aligned \(aligned.count)").panelNote(size: 9)
                                CopyButton(value: aligned, label: "Copy aligned bases")
                            }
                        }
                        Spacer()
                    }
                }
            }

            RealignBlock(read: read, sourceId: sourceId, mate: mateLookup, realignment: realignment, model: model)

            panelCard("SAM record", copyValue: { read.samLine }) {
                // Its RG among its fields: covered whole in a screenshot.
                SidewaysText(fields: read.samLine, size: 10, sam: true)
                    .frame(height: 30 * Theme.uiScale)
                    .namesASample()
                    .tourTarget("samLine")
            }
        }
        .sheet(isPresented: $showTars) { TarsSheet(model: model) }
    }
}

// MARK: - Trace

struct TracePanel: View {
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Trace") {
            if let trace = model.trace, !trace.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text(trace.name)
                        .font(.ui(size: 11, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .namesASample()
                    CopyButton(value: trace.name, label: "Copy read name")
                }

                if trace.contigsTouched.count > 1 {
                    Label("Spans \(trace.contigsTouched.joined(separator: ", "))",
                          systemImage: "arrow.triangle.branch")
                        .panelNote()
                }

                ForEach(model.sources.filter { trace.sources.contains($0.id) }) { source in
                    WithPerceptionTracking {
                        let entries = trace.entries(from: source.id)
                        panelCard(model.shownName(of: source), titleIsAName: true) {
                            // A click on a place goes there; the rest selects as text.
                            SelectableText(traceText(entries), onLink: { link in
                                if let index = Int(link), entries.indices.contains(index) { model.go(to: entries[index]) }
                            }) { index in
                                if entries.indices.contains(index) {
                                    CopyButton(value: entries[index].locusString, label: "Copy locus, as samtools takes it")
                                }
                            }
                            .tourTarget("traceText")
                        }
                    }
                }

                if model.traceHidden > 0 {
                    Label("\(model.traceHidden) more hidden by the Filter panel",
                          systemImage: "line.3.horizontal.decrease.circle")
                        .panelNote()
                        .help("Secondary or supplementary alignments, or ones below its MAPQ, as the Filter panel has them")
                }
                if !trace.partialSources.isEmpty {
                    Label("Still indexing, showing what is in view",
                          systemImage: "clock.arrow.circlepath")
                        .panelNote()
                }
            } else {
                Text("Search a read name to see every place it aligned.")
                    .panelNote(size: 11)
                // The read open in the Read pane is one click from its trace,
                // where it had to be searched for by name first.
                if let read = model.selectedRead {
                    Button { model.buildTrace(forReadNamed: read.name) } label: {
                        Label("Trace the Read in the Read Pane", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                    .buttonStyle(ChipButtonStyle(isOn: true))
                    .help(read.name)
                    .tourTarget("traceRead")
                }
            }
        }
    }

}

/// Each place on a line, a click going there, and what aligned there on
/// a line below.
@MainActor
func traceText(_ entries: [ReadTraceEntry]) -> TextBuilder {
    let small = Fonts.system(9)
    var built = TextBuilder()
    for (index, entry) in entries.enumerated() {
        if index > 0 { built.newline() }
        built.paragraph = TextBuilder.paragraph(before: index > 0 ? 5 : 0, after: 1, reserve: 24)
        // Grouped as every place is; Copy keeps it plain, for a tool.
        built.pin(built.add("\(entry.contig):\(coordinate(entry.position))", Fonts.monospaced(11),
                            value: true, link: "\(index)"))
        built.newline()
        built.paragraph = TextBuilder.paragraph(after: 1, reserve: 24)
        let parts = [(entry.pairEnd, false), (entry.kind.rawValue, false),
                     (entry.mappingQuality >= 0 ? "MAPQ \(entry.mappingQuality)" : "", false), (entry.cigar, true)]
        for (number, part) in parts.filter({ !$0.0.isEmpty }).enumerated() {
            if number > 0 { built.add("  ", small) }
            if part.1 {
                built.addCigars(part.0, small, Theme.dimText)
            } else {
                built.add(part.0, number == 0 && !entry.pairEnd.isEmpty ? Fonts.system(9, .semibold) : small,
                          Theme.dimText, value: true)
            }
        }
    }
    return built
}

// MARK: - Selection buffer

struct SelectionPanel: View {
    @Perception.Bindable var model: BrowserModel

    private var allNames: String {
        model.selectedNames.map(\.name).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Selection",
                   trailing: { HStack(spacing: 6) {
                       if !model.selectedNames.isEmpty {
                           CopyButton(value: allNames, label: "Copy all read names")
                               .disabled(model.selectedNames.contains(where: \.isNaming))
                           Button("Clear") { model.clearSelection() }.uiControlSize(.small)
                       }
                   } }) {
            Toggle("With mates and supplementaries", isOn: Binding(
                get: { model.settings.selectionGrabsMates },
                set: { model.setSelectionGrabsMates($0) }))
                .uiControlSize(.small)
                .tourTarget("grabMates")
                .help("Off, a command click takes the one record clicked; on, the read with its mate and its "
                      + "other alignments, as they share its name. Switched, what is picked is kept: on, each record "
                      + "becomes its read, and off, each read its records in view.")
            Button("Open Unmapped Mates Window…") {
                UnmappedMatesWindow.open(model: model)
                if !model.selectedNames.isEmpty { model.unmappedStack.collect(from: model) }
            }
            .uiControlSize(.small)
            .disabled(model.sources.isEmpty || model.selectedNames.contains(where: \.isNaming))
            if model.selectedNames.isEmpty {
                Text("Command click reads to collect them here.")
                    .panelNote(size: 11)
            } else {
                HStack(spacing: 8) {
                    let count = model.selectedNames.count
                    Text("\(count) \(model.settings.selectionGrabsMates ? "read" : "record")\(count == 1 ? "" : "s")")
                        .font(.ui(size: 11, weight: .medium))
                    Spacer()
                    Button("Pin All") { model.pinSelection() }.uiControlSize(.small)
                }

                let pending = model.selectedNames.filter(\.isNaming).count
                HStack(spacing: 6) {
                        ThinkingOrb(state: .searching, size: 12)
                        Text(pending > 0 ? "Loading \(pending) read name\(pending == 1 ? "" : "s")…" : "Read names loaded")
                            .panelNote()
                }
                .frame(height: 16 * Theme.uiScale).opacity(pending > 0 ? 1 : 0)
                ForEach(model.selectedNames) { entry in
                    WithPerceptionTracking {
                        SelectionEntryRow(entry: entry) { model.remove(selected: entry) }
                    }
                }
            }
        }
    }
}

/// A name arriving from a remote BAM replaces only the text, never the row's
/// height or button positions.
struct SelectionEntryRow: View {
    let entry: BrowserModel.SelectedRead
    let remove: () -> Void

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.isNaming ? "Loading read name…" : entry.nameError ?? entry.name)
                    .font(.ui(size: 10, design: .monospaced))
                    .foregroundStyle(entry.isNaming ? Theme.swiftUIDim : Theme.swiftUIText)
                    .cutShort(.middle)
                    .frame(height: 14 * Theme.uiScale, alignment: .leading)
                    .textSelection(.enabled).namesASample()
                Text([entry.locus, entry.source].filter { !$0.isEmpty }.joined(separator: " · "))
                    .panelNote(size: 9)
                    .cutShort(.middle)
                    .frame(height: 12 * Theme.uiScale, alignment: .leading).namesASample()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if entry.isNaming { ThinkingOrb(state: .searching, size: 12) }
                else { Color.clear.frame(width: 12 * Theme.uiScale, height: 12 * Theme.uiScale) }
            }
            .frame(width: 12 * Theme.uiScale, height: 12 * Theme.uiScale)
            CopyButton(value: entry.name, label: "Copy name").disabled(entry.name.isEmpty)
            Button(action: remove) {
                Image(systemName: "xmark.circle").font(.ui(size: 10))
            }
            .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
        }
        .frame(height: 36 * Theme.uiScale)
    }
}

// MARK: - Settings

/// An aligner index as Settings lists it: found beside a reference or in the
/// index folder, or built by REX, which alone can be deleted there.
private struct AlignerIndexEntry: Identifiable {
    let reference: String
    let tool: Realigner.Tool
    let place: RealignmentIndexStore.Place
    let prefix: String
    let bytes: Int64
    var built: RealignmentIndexStore.BuiltIndex?
    var id: String { prefix + "|" + tool.rawValue }

    static func all(references: [String]) -> [AlignerIndexEntry] {
        let found = references.flatMap { reference in
            [Realigner.Tool.bwaMem2, .bwa].compactMap { tool -> AlignerIndexEntry? in
                let located = RealignmentIndexStore.locate(reference, tool: tool)
                guard located.place == .beside || located.place == .folder else { return nil }
                let bytes = tool.indexSuffixes.reduce(Int64(0)) { total, suffix in
                    let file = URL(fileURLWithPath: located.prefix + suffix).resolvingSymlinksInPath().path
                    return total + (((try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.int64Value ?? 0)
                }
                return AlignerIndexEntry(reference: reference, tool: tool, place: located.place, prefix: located.prefix,
                                         bytes: bytes)
            }
        }
        let picked = RealignmentIndexStore.picked.withLock { $0 }.map { index in
            AlignerIndexEntry(reference: index.prefix, tool: index.tool, place: .picked, prefix: index.prefix,
                              bytes: index.tool.indexSuffixes.reduce(Int64(0)) { total, suffix in
                                  let file = URL(fileURLWithPath: index.prefix + suffix).resolvingSymlinksInPath().path
                                  return total + (((try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.int64Value ?? 0)
                              })
        }
        let built = RealignmentIndexStore.builtIndexes().map {
            AlignerIndexEntry(reference: $0.reference, tool: $0.tool, place: .built,
                              prefix: $0.folder.appendingPathComponent("reference.fa").path, bytes: $0.bytes, built: $0)
        }
        return picked + found.filter { $0.place != .picked } + built
    }
}

struct SettingsPanel: View {
    @Perception.Bindable var model: BrowserModel
    @State private var nameIndexes = NameIndexStore.contents()
    @State private var confirmingDelete = false
    @State private var alignerIndexes: [AlignerIndexEntry] = []
    @State private var deletingIndex: RealignmentIndexStore.BuiltIndex?
    @State private var awsProfiles: [String] = []
    @State private var awsStatus = ""
    @State private var awsChecked = ""
    @AppStorage("AWSCheckFolder", store: Tour.defaults) private var awsCheckFolder = ""

    private func indexState(_ path: String) -> String {
        if let problem = model.realignTool.indexProblem(forReference: path) {
            return problem
        }
        return "ready"
    }

    private func refreshAlignerIndexes() {
        alignerIndexes = AlignerIndexEntry.all(references: model.discoveredReferences.map(\.path))
    }

    /// Each aligner's index of the reference in use: where it was found, or
    /// that there is none, with a button to build one in the index folder.
    private func referenceIndexes(_ reference: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Realigner.Tool.allCases) { tool in
                WithPerceptionTracking {
                    let located = RealignmentIndexStore.locate(reference, tool: tool)
                    HStack(spacing: 6) {
                        Text(tool.rawValue).font(.ui(size: 9, weight: .medium))
                        if tool.indexSuffixes.isEmpty && located.place == .none {
                            Text("needs none, built as it runs").panelNote(size: 9)
                        } else if located.place == .none {
                            Text("no index").panelWarning(size: 9)
                        } else {
                            Text(located.place.rawValue).panelNote(size: 9).help(located.prefix)
                        }
                        Spacer()
                        if located.place == .none && !tool.indexSuffixes.isEmpty {
                            if model.isBuildingAlignmentIndex(for: reference, tool: tool) {
                                Text("building…").panelNote(size: 9)
                            } else {
                                Button("Build") { model.buildAlignmentIndex(for: reference, tool: tool) }
                                    .uiControlSize(.mini)
                                    .help("Builds it in the index folder: tens of minutes, and over 10 GB for a human genome")
                            }
                        }
                    }
                }
            }
        }
        .padding(.leading, 8)
    }

    /// Aligner indexes picked by their files, each with its aligner and
    /// build and a way to forget it, and a button to pick more.
    private var pickedIndexesRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Aligner indexes").panelNote()
                Spacer()
                Button("Choose…") { chooseAlignerIndexFiles(for: model) }
                    .uiControlSize(.mini)
                    .help("Any file of a bwa-mem2 or bwa index, or the FASTA it sits beside")
                    .tourTarget("pickIndex")
            }
            if model.preferences.pickedIndexes.isEmpty {
                Text("none picked; one beside a reference is found by itself")
                    .font(.ui(size: 9)).foregroundStyle(Theme.swiftUIDim)
            }
            ForEach(model.preferences.pickedIndexes) { index in
                HStack(spacing: 6) {
                    Text(index.name).font(.ui(size: 9, design: .monospaced)).cutShort(.middle).help(index.prefix)
                    Text("\(index.tool.rawValue)\(index.build.map { ", GRCh\($0.rawValue)" } ?? "")")
                        .font(.ui(size: 9)).foregroundStyle(Theme.swiftUIDim).fixedSize()
                    Spacer()
                    Button("Forget") { model.forgetIndex(index) }.uiControlSize(.mini)
                }
            }
        }
    }

    /// Where REX builds an index: its own folder, or one chosen, which it
    /// also looks in for a reference's index under its file name.
    private var indexFolderRow: some View {
        let chosen = model.preferences.alignmentIndexFolder
        let folder = RealignmentIndexStore.directory.path
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Index builds go in").panelNote()
                Spacer()
                if !chosen.isEmpty {
                    Button("Use REX's Own") { model.setAlignmentIndexFolder("") }
                        .uiControlSize(.mini)
                        .help("Look in and build in REX's own folder again")
                }
                Button("Change") { chooseAlignmentIndexFolder(for: model) }.uiControlSize(.mini)
            }
            Text(folder == RealignmentIndexStore.ownDirectory.path ? "REX's own folder" : folder)
                .font(.ui(size: 9, design: .monospaced))
                .foregroundStyle(Theme.swiftUIText)
                .textSelection(.enabled)
                .cutShort(.middle, lines: 2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help("Where REX builds an index, also looked in for a reference's index under its file name")
    }

    /// One configurable path: what is in use, and a button to change it.
    private func pathRow(label: String, value: String, missing: String,
                         choose: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).panelNote()
                Spacer()
                Button("Change") { choose() }.uiControlSize(.mini)
            }
            Text(value.isEmpty ? missing : value)
                .font(.ui(size: 9, design: .monospaced))
                .foregroundStyle(value.isEmpty ? Theme.swiftUIWarning : Theme.swiftUIText)
                .textSelection(.enabled)
                .cutShort(.middle, lines: 2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The AWS profiles to offer, and what s3:// reads use now.
    private func refreshAws() async {
        awsProfiles = await CloudStorage.shared.profiles()
        awsStatus = await CloudStorage.shared.status()
        awsChecked = ""
    }

    /// A program REX runs: where it was found or chosen, or that it was not,
    /// and a button to choose it, and to find it again once chosen.
    private func executableRow(_ name: String) -> some View {
        let found = name == "gcloud" ? CloudStorage.gcloudPath?.path : Realigner.resolveExecutable(name)
        return HStack(spacing: 6) {
            Text(name).font(.ui(size: 10, weight: .medium))
            Spacer()
            Text(found ?? "not found")
                .font(.ui(size: 9)).foregroundStyle(found == nil ? Theme.swiftUIWarning : Theme.swiftUIDim)
                .cutShort(.head)
                .help(found ?? "Not in /opt/homebrew/bin, /usr/local/bin or the other usual folders")
            if model.preferences.executables[name] != nil {
                Button("Forget") { model.preferences.executables[name] = nil }
                    .uiControlSize(.mini).help("Find \(name) in the usual folders again")
            }
            Button("Choose") { chooseExecutable(name) }
                .uiControlSize(.mini).help("Choose the \(name) program to run")
                .tourTarget("choose:" + name)
        }
    }

    private func chooseExecutable(_ name: String) {
        let panel = NSOpenPanel()
        panel.message = "Choose the \(name) program."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: ["/opt/homebrew/bin", "/usr/local/bin"]
            .first { FileManager.default.fileExists(atPath: $0) } ?? "/usr/bin")
        panel.runOnREX { response in
            guard response == .OK, let path = panel.url?.path else { return }
            if FileManager.default.isExecutableFile(atPath: path) {
                model.preferences.executables[name] = path
            } else {
                model.status = "\(URL(fileURLWithPath: path).lastPathComponent) is not a program REX can run"
            }
        }
    }

    private func chooseFile(message: String, then: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.message = message
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.runOnREX { if $0 == .OK, let url = panel.url { then(url.path) } }
    }

    private func chooseDirectory(message: String, then: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.message = message
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.runOnREX { if $0 == .OK, let url = panel.url { then(url.path) } }
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Settings") {
            panelCard("Paths", info: "Remembered between launches in Application Support/REX/settings.json. Each can also be set with an environment variable.", copyValue: { model.referencePathInUse }) {
                pathRow(label: "Resource root",
                        value: model.preferences.resourceRoot,
                        missing: "none, set it to the folder your resources live under",
                        choose: { chooseReferenceFolder(for: model) })

                pathRow(label: "Reference",
                        value: model.referencePathInUse,
                        missing: "none, pick a FASTA with a .fai beside it",
                        choose: { chooseFile(message: "Choose a reference FASTA. A .fai must sit beside it.") { model.loadReference(path: $0) } })
                if FileManager.default.fileExists(atPath: model.referencePathInUse) {
                    referenceIndexes(model.referencePathInUse)
                }

                pickedIndexesRow

                indexFolderRow

                pathRow(label: "Ensembl",
                        value: model.preferences.ensemblCandidate(build: model.build?.rawValue ?? 38)
                            .map { ResourcePaths.isBuiltIn($0) ? "built in" : $0 } ?? "",
                        missing: "none, pick an ensembl_data_cache folder",
                        choose: { chooseDirectory(message: "Choose an ensembl_data_cache folder.") { model.setEnsemblDirectory($0) } })

                pathRow(label: "Driver panel",
                        value: model.preferences.driverPanelCandidate(build: model.build?.rawValue ?? 38)
                            .map { ResourcePaths.isBuiltIn($0) ? "built in" : $0 } ?? "",
                        missing: "none, optional",
                        choose: { chooseFile(message: "Choose a DriverGenePanel TSV.") { model.setDriverPanel($0) } })
            }

            panelCard("Pipeline indexes", info: "The Read pane's BWA and BWA + TARS and its Realign card align with the "
                      + "pipeline's own indexes and commands, downloaded once into REX's folder: bwa against the "
                      + "pipeline's genome, with the classic bwa index it ships for GRIDSS, and bwa-mem2 then TARS "
                      + "against its genome with transcripts, from the pipeline resources' DVC store with the gcloud login. "
                      + "Nothing to build, pick or point at.") {
                ForEach(AlignerIndexes.all) { spec in
                    AlignerIndexRow(spec: spec)
                }
                Button("Show in Finder") {
                    try? FileManager.default.createDirectory(at: AlignerIndexes.root, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(AlignerIndexes.root)
                }
                .uiControlSize(.small)
                Text("BWA + TARS also runs").panelNote(size: 9)
                executableRow("samtools")
                executableRow("java")
            }

            panelCard("Realign panel aligner", info: "The aligner the Realign panel runs over the references added to it, "
                      + "and what each aligner is given. Further parameters go to every run of it; reporting decides "
                      + "how many other places a read's alignment shows. Each program is found where Homebrew and "
                      + "the usual folders put it, or is chosen here.") {
                AlignerProfileControls(model: model)
                ForEach(Realigner.Tool.allCases) { tool in
                    WithPerceptionTracking {
                        VStack(alignment: .leading, spacing: 2) {
                            executableRow(tool.executableName)
                        }
                    }
                }
            }

            panelCard("Realign panel indexes", info: "Where the Realign panel's aligner finds a reference's index: beside "
                      + "the reference, then under its file name in the index folder set under Paths, then one REX "
                      + "built. One REX builds goes in the index folder. minimap2 needs none.") {
                if alignerIndexes.isEmpty {
                    Text("None found.").panelNote()
                }
                ForEach(alignerIndexes) { entry in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text((entry.reference as NSString).lastPathComponent)
                                .font(.ui(size: 10)).cutShort(.middle)
                            Text("\(entry.tool.rawValue), \(entry.place.rawValue), "
                                 + ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file))
                                .panelNote(size: 9)
                            // The reference's folder: two copies of one FASTA read alike by name.
                            Text(((entry.reference as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                                .font(.ui(size: 9, design: .monospaced)).foregroundStyle(Theme.swiftUIDim)
                                .cutShort(.middle)
                        }
                        .help(entry.prefix)
                        Spacer()
                        if let built = entry.built {
                            Button("Delete") { deletingIndex = built }
                                .uiControlSize(.mini)
                                .help("Delete this index REX built; its reference is not touched")
                        }
                    }
                }
                HStack {
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: RealignmentIndexStore.directory,
                                                                 withIntermediateDirectories: true)
                        NSWorkspace.shared.open(RealignmentIndexStore.directory)
                    }
                    Button("Look Again") { refreshAlignerIndexes() }
                        .help("Find the indexes again, as after copying one into a folder")
                }
                .uiControlSize(.small)
            }
            .onAppear { refreshAlignerIndexes() }
            .onChangeOf(model.preferences.alignmentIndexFolder) { refreshAlignerIndexes() }
            .onChangeOf(model.preferences.pickedIndexes) { refreshAlignerIndexes() }
            .onChangeOf(model.buildingAlignmentIndexes) { refreshAlignerIndexes() }
            .confirmationDialog("Delete this aligner index?", isPresented: Binding(
                get: { deletingIndex != nil }, set: { if !$0 { deletingIndex = nil } })) {
                Button("Delete", role: .destructive) {
                    if let index = deletingIndex {
                        do { try RealignmentIndexStore.delete(index) } catch {
                            model.diagnostics.record(error, what: "Could not delete the aligner index")
                        }
                    }
                    deletingIndex = nil
                    refreshAlignerIndexes()
                }
            } message: {
                Text("Building it again takes tens of minutes for a human genome. The reference is not touched.")
            }

            panelCard("Google Cloud", info: "Uses your gcloud login for gs:// files. If gcloud is installed elsewhere, choose it here. "
                      + "A requester-pays bucket's reads are billed to the Billing project, or gcloud's own when it is "
                      + "empty. BWA + TARS downloads its index from the pipeline resources' DVC buckets named here, "
                      + "tried in order; none is built in, as they are not public.") {
                executableRow("gcloud")
                HStack(spacing: 6) {
                    Text("Billing").font(.ui(size: 11)).fixedSize()
                        .frame(width: 56 * Theme.uiScale, alignment: .leading)
                    TakenTextField("gcloud's own project", text: $model.preferences.billingProject)
                        .font(.ui(size: 10, design: .monospaced))
                        .textFieldStyle(.roundedBorder).uiControlSize(.small)
                        .tourTarget("billingProject")
                }
                .help("The project a requester-pays bucket's reads are billed to; empty for gcloud's own")
                HStack(spacing: 6) {
                    Text("DVC").font(.ui(size: 11)).fixedSize()
                        .frame(width: 56 * Theme.uiScale, alignment: .leading)
                    TakenTextField("buckets for BWA + TARS", text: $model.preferences.dvcBuckets)
                        .font(.ui(size: 10, design: .monospaced))
                        .textFieldStyle(.roundedBorder).uiControlSize(.small)
                        .tourTarget("dvcBuckets")
                }
                .help("The pipeline resources' DVC buckets BWA + TARS downloads its index from, tried in order, "
                      + "separated by commas or spaces")
            }

            panelCard("AWS", info: "s3:// files are read with the login of this AWS profile, an SSO one too, as "
                      + "aws configure export-credentials gives it, and renewed as it runs. With no login, public buckets "
                      + "are read unsigned. The aws CLI also lists an s3:// folder. Behind a private endpoint, such as "
                      + "a VPC interface endpoint, give its URL; empty takes the profile's endpoint_url, if it has one. "
                      + "Check lists a folder with these, to try them before opening a file.") {
                executableRow("aws")
                Picker("Profile", selection: $model.preferences.awsProfile) {
                    Text(CloudStorage.launchProfile.isEmpty ? "Default" : "Default, \(CloudStorage.launchProfile)").tag("")
                    // The one chosen stays offered when the list cannot be had.
                    ForEach(([model.preferences.awsProfile] + awsProfiles).reduce(into: [String]()) { shown, name in
                        if !name.isEmpty, name != "default", !shown.contains(name) { shown.append(name) }
                    }, id: \.self) { Text($0).tag($0) }
                }
                .uiControlSize(.small)
                .pickerLabel("Profile", width: 56)
                .tourTarget("awsProfile")
                .help("The profile in ~/.aws/config or ~/.aws/credentials that signs s3:// requests")
                HStack(spacing: 6) {
                    Text("Endpoint").font(.ui(size: 11)).fixedSize()
                        .frame(width: 56 * Theme.uiScale, alignment: .leading)
                    TakenTextField("AWS", text: $model.preferences.awsEndpoint)
                        .font(.ui(size: 10, design: .monospaced))
                        .textFieldStyle(.roundedBorder).uiControlSize(.small)
                        .tourTarget("awsEndpoint")
                }
                .help("The https URL s3:// is read through, such as https://bucket.vpce-….s3.<region>.vpce.amazonaws.com; "
                      + "empty for the profile's endpoint_url, else AWS")
                if !awsStatus.isEmpty {
                    Text(awsStatus).panelNote().textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .tourTarget("awsStatus")
                }
                HStack(spacing: 6) {
                    TakenTextField("s3://bucket/folder/", text: $awsCheckFolder)
                        .font(.ui(size: 10, design: .monospaced))
                        .textFieldStyle(.roundedBorder).uiControlSize(.small)
                        .tourTarget("awsCheckFolder")
                    Button("Check") {
                        awsChecked = "Listing \(awsCheckFolder)..."
                        let folder = awsCheckFolder
                        Task { awsChecked = await CloudStorage.shared.check(folder) }
                    }
                    .uiControlSize(.small)
                    .disabled(!CloudStorage.isS3(awsCheckFolder))
                    .help("Lists the folder with the profile and endpoint above, as Load Genome from URL lists one")
                    .tourTarget("awsCheck")
                }
                if !awsChecked.isEmpty {
                    Text(awsChecked).panelNote().textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .task { await refreshAws() }
            .onChangeOf(model.preferences.awsProfile) { Task { await refreshAws() } }
            .onChangeOf(model.preferences.awsEndpoint) { Task { await refreshAws() } }

            panelCard("Read name indexes",
                      info: "Built for each BAM opened, so a read can be found anywhere in it, unasked when it takes "
                        + "under 4 GB; a bigger one, as for a whole genome, waits for a yes here. Kept in REX's own "
                        + "folder, never beside a BAM, and built again when a BAM changes.") {
                ForEach(model.sources.filter { if case .waiting = $0.indexState { true } else { false } }) { source in
                    WithPerceptionTracking {
                        if case .waiting(let bytes) = source.indexState {
                            HStack(spacing: 6) {
                                Text(model.shownName(of: source)).font(.ui(size: 10)).cutShort(.middle)
                                    .namesASample()
                                Spacer()
                                Button("Build, about \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))") {
                                    source.buildNameIndexIfNeeded(activity: model.activity, diagnostics: model.diagnostics,
                                                                  log: model.log, asked: true)
                                }
                                .uiControlSize(.small)
                                .help("Reads the whole BAM once, in the background, to find any read in it by name")
                            }
                        }
                    }
                }
                Text(nameIndexes.count == 0
                     ? "None yet."
                     : "\(nameIndexes.count) \(nameIndexes.count == 1 ? "index" : "indexes"), "
                       + ByteCountFormatter.string(fromByteCount: nameIndexes.bytes, countStyle: .file))
                    .panelNote()
                HStack {
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: NameIndexStore.directory,
                                                                 withIntermediateDirectories: true)
                        NSWorkspace.shared.open(NameIndexStore.directory)
                    }
                    Button("Delete All") { confirmingDelete = true }
                        .disabled(nameIndexes.count == 0)
                }
                .uiControlSize(.small)
            }
            .onAppear { nameIndexes = NameIndexStore.contents() }
            .confirmationDialog("Delete every read name index?", isPresented: $confirmingDelete) {
                Button("Delete All", role: .destructive) {
                    try? NameIndexStore.removeAll()
                    nameIndexes = NameIndexStore.contents()
                }
            } message: {
                Text("Each is built again the next time its BAM is opened, which reads the whole BAM. "
                     + "Nothing beside any BAM is touched, and BAMs open now keep theirs until closed.")
            }

            panelCard("Interface", info: "Theme colours the whole window, reads too; ⌘⇧D goes round them. Size makes "
                      + "panel text, track labels, controls and the space they sit in larger, for a monitor where REX "
                      + "reads small. Read letters follow the read height instead.") {
                Picker("Theme", selection: Binding(
                    get: { model.settings.themeMode },
                    set: { model.setTheme($0) })) {
                    ForEach(ThemeMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .uiControlSize(.small)
                .pickerLabel("Theme")
                .tourTarget("theme")
                Picker("Interface size", selection: Binding(
                    get: { model.preferences.interfaceSize },
                    set: { model.setInterfaceSize($0) })) {
                    ForEach(InterfaceSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .uiControlSize(.small)
                .pickerLabel("Size")
                .tourTarget("interfaceSize")
            }

            panelCard("Coordinates") {
                Picker("Count from", selection: Binding(
                    get: { model.settings.coordinateBase },
                    set: { model.setCoordinateBase($0) })) {
                    ForEach(CoordinateBase.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .uiControlSize(.small)
                .pickerLabel("Count from")
            }

            panelCard("Region box", info: "A region copied from elsewhere, pasted into the gene or region box as it "
                      + "takes the keyboard, takes the place of all it holds, as typing over it selected would; Undo puts "
                      + "it back. Once typing has started, and with this off, a paste goes in at the caret.") {
                Toggle("Paste replaces what it holds", isOn: $model.preferences.pasteReplacesRegion)
                    .uiControlSize(.small)
            }

            panelCard("Base quality", info: "Bases below this quality are red in the Read pane's quality chart and excluded from coverage allele counts. This does not hide reads or change pileup fading.") {
                Stepper("Low below Q\(model.lowQuality)", value: $model.lowQuality, in: 1...60)
                    .uiControlSize(.small)
                    .tourTarget("lowQuality")
            }

            panelCard("Updates", info: "REX looks for its newest release on GitHub, where it is public, with no login. "
                      + "Installing one checks it against GitHub's digest and its signature, keeps this copy aside, "
                      + "and opens REX again with its tabs.") {
                UpdatesRow()
            }

        }
    }
}

/// This copy's version, a check for a newer release, and the button that
/// installs one.
private struct UpdatesRow: View {
    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        let updates = Updates.shared
        HStack(spacing: 6) {
            Text("REX \(updates.version)").font(.ui(size: 11, weight: .medium))
            Spacer()
            // One click where it can install, as the person asked: a check
            // first, and an install button after it, was a click too many.
            Button(updates.cannotInstall == nil ? "Install Latest" : "Check for Updates") {
                Task { await updates.installLatest() }
            }
                .uiControlSize(.small)
                .disabled(updates.state == .checking || isInstalling(updates.state))
                .help(updates.cannotInstall == nil
                      ? "Looks for the newest release on GitHub and, when it is newer, installs it and opens REX again with its tabs"
                      : "Looks for the newest release on GitHub")
                .tourTarget("installLatest")
        }
        switch updates.state {
        case .idle:
            EmptyView()
        case .checking:
            Text("Asking GitHub").panelNote(size: 9)
        case .current(let latest):
            Text("Up to date: \(latest) is the newest release").panelNote(size: 9)
        case .available(let release):
            if let reason = updates.cannotInstall {
                Text("REX \(release.version) is out. " + reason).panelNote(size: 9)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button("Install REX \(release.version) and Relaunch") { updates.install(release) }
                    .uiControlSize(.small)
                    .tourTarget("installUpdate")
            }
        case .installing(let step):
            Text(step).panelNote(size: 9)
        case .failed(let reason):
            Text(reason).panelWarning(size: 9)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func isInstalling(_ state: Updates.State) -> Bool {
        if case .installing = state { return true }
        return false
    }
}

// MARK: - Track gutter

/// Name column beside each track, carrying its label and reorder controls.
struct TrackGutter: View {
    let title: String
    /// The title is a file's name, and so can name a sample.
    var titleNamesASample = false
    /// A BAM's path, from a bucket or on the Mac, for the copy button beside
    /// its name.
    var path: String?
    let detail: String
    var tooltip: String = ""
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void
    var remove: (() -> Void)?
    var removeHelp = "Remove the track"
    /// Set on the sequence track: which strand is shown, and how to flip it.
    var strand: Binding<Bool>?
    /// On a track too short for two lines the detail sits beside the title,
    /// where under it, it was cut off.
    var oneLine = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        let lines = oneLine ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 5))
                            : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
        HStack(alignment: .top, spacing: 2) {
            lines {
                HStack(spacing: 3) {
                    if let strand {
                        Button { strand.wrappedValue.toggle() } label: {
                            Image(systemName: strand.wrappedValue
                                  ? "arrow.left" : "arrow.right")
                                .font(.ui(size: 9, weight: .bold))
                        }
                        .buttonStyle(.plain)
                        .tourTarget("strand")
                        .foregroundStyle(strand.wrappedValue ? Theme.swiftUIChipText
                                                             : Theme.swiftUIDim)
                        .help(strand.wrappedValue
                              ? "Showing the negative strand. Click for positive."
                              : "Showing the positive strand. Click for negative.")
                    }
                    Text(title)
                        .font(.ui(size: 11, weight: .medium))
                        .foregroundStyle(Theme.swiftUIText)
                        .cutShort(.middle)
                        .modifier(SampleNameIf(titleNamesASample))
                    if let path {
                        CopyButton(value: path, label: Self.copyHelp(for: path))
                            .fixedSize()
                            .tourTarget("copyPath:\(title)")
                    }
                }
                if !detail.isEmpty {
                    Text(detail)
                        .panelNote(size: 9, design: .monospaced)
                        .cutShort(lines: oneLine ? 1 : 2)
                        .help(tooltip)
                }
            }
            // A BAM's name and counts copy, as a panel's words do.
            .textSelection(.enabled)
            Spacer(minLength: 0)

            // Always visible: a hover only control is easy to miss on a 20 point
            // track. Each takes more than its glyph, which alone was a target
            // a few points wide.
            VStack(spacing: 0) {
                Button { move(-1) } label: { gutterGlyph("chevron.up", "Move the track up") }
                    .disabled(!canMoveUp).help("Move the track up")
                Button { move(1) } label: { gutterGlyph("chevron.down", "Move the track down") }
                    .disabled(!canMoveDown).help("Move the track down")
                if let remove {
                    Button { remove() } label: { gutterGlyph("xmark", removeHelp) }
                        .padding(.top, 1).help(removeHelp)
                }
            }
            .buttonStyle(.plain)
            .panelNote(size: 8)
        }
        .padding(.horizontal, 7)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.swiftUIPanel)
    }
}

extension TrackGutter {
    /// What the copy button beside a BAM's name copies, as its tooltip says.
    static func copyHelp(for path: String) -> String {
        if path.hasPrefix("gs://") || path.hasPrefix("s3://") { return "Copy the BAM's bucket path" }
        if BamReader.isRemote(path) { return "Copy the BAM's URL, without the signature that lets anyone read it" }
        return "Copy the BAM's path on this Mac"
    }
}

private func gutterGlyph(_ name: String, _ label: String) -> some View {
    Image(systemName: name)
        .frame(width: 18 * Theme.uiScale, height: 9).contentShape(Rectangle())
        .accessibilityLabel(label)
}

// MARK: - Filter

/// Which reads every tab shows, and how many of those in view each choice
/// names, shown or not. In what order, coloured and drawn how, is the
/// Display panel's.
struct FilterPanel: View {
    @Perception.Bindable var model: BrowserModel

    /// The rows' headings in a column, so their controls line up.
    private static let headingWidth: CGFloat = 54
    /// Where a row's own note starts, under its controls.
    private var indent: CGFloat { (Self.headingWidth + 6) * Theme.uiScale }

    /// The MAPQ a drag of its slider is at, taken when it is let go.
    @State private var mapqDraft: Double?
    @State private var draggingMapq = false
    /// The reads in view counted, nil with none: worked out away from the
    /// main thread once the view rests, since over a deep RNA window a count
    /// takes milliseconds, too long for every step of a pan.
    @State private var counts: FilterCounts?

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Filter",
                   trailing: {
                       let changes = model.filterChanges
                       Button(changes > 0 ? "Reset · \(changes)" : "Reset") { model.resetFilter() }
                           .buttonStyle(ChipButtonStyle())
                           .disabled(changes == 0)
                           .help("Every filter back as REX starts, in every tab")
                           .tourTarget("filterReset") }) {
            if let counts { summary(counts) }
            inEffect
            Group {
                panelCard("Kinds of read", info: "Each kind shown, hidden, or the only ones shown: with several on "
                          + "Only, a read of any of them shows. Every tab goes by it, and the coverage track, Export, "
                          + "Realign and the Read pane's other BAMs too. Beside each, how many reads in view are of "
                          + "it, shown or not, over every BAM and both halves of a split; split reads once Split is "
                          + "set, as their SA tag is read for it.") {
                    ForEach(ReadRules.Filter.Kind.allCases, id: \.self) { kind in
                        WithPerceptionTracking { kindRow(kind) }
                    }
                }
                panelCard("Mapping quality") { mapq(counts) }
                panelCard("Size") { sizes }
                panelCard("Bases") { motifBoxes }
                panelCard("Expression", info: "Only the reads an expression picks, written as samtools view -e "
                          + "writes one: sclen > 0 || exists([SA]) || !flag.proper_pair keeps the reads an SV "
                          + "leaves and hides those mapped whole. The (i) beside it lists every word, and the tags "
                          + "these reads carry. Empty shows every read.") { whereBox }
                panelCard("Thin") { thin }
            }
            .uiControlSize(.small)
        }
        .task(id: model.windowsInView.map { [$0.window.serial, $0.view.start, $0.view.end] }) { await recount() }
    }

    /// A size in bases, typed, empty for off.
    private func sizeField(_ size: WritableKeyPath<ReadRules.Filter, Int>, tour: String) -> some View {
        TakenTextField("any", text: Binding(
            get: {
                let value = model.rules.filter[keyPath: size]
                return value > 0 ? "\(value)" : ""
            },
            set: { model.rules.filter[keyPath: size] = Int($0.filter(\.isNumber)) ?? 0 }))
            .font(.ui(size: 10, design: .monospaced))
            .textFieldStyle(.roundedBorder).frame(width: 56 * Theme.uiScale)
            .tourTarget(tour)
    }

    /// Only the reads an expression picks, in samtools' words: one that
    /// cannot be read hides nothing and says why.
    @ViewBuilder private var whereBox: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                TakenTextField("Off, or as samtools: sclen > 0 || exists([SA]) || !flag.proper_pair",
                               text: $model.rules.filter.onlyExpression)
                    .font(.ui(size: 10, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .tourTarget("onlyExpression")
                InfoButton(text: ExpressionHelp.intro(colours: false),
                           table: ExpressionHelp.table(tags: model.tagsInView, looked: model.tagsLookedAt,
                                                       colours: false),
                           width: 520, maxHeight: 520, arrowEdge: .leading)
                    .help(ExpressionHelp.tooltip(tags: model.tagsInView, looked: model.tagsLookedAt, colours: false))
                    .tourTarget("whereWords")
            }
            if let problem = Self.problem(withExpression: model.rules.filter.onlyExpression) {
                Text(problem).panelWarning()
            }
        }
        .onAppear { model.surveyTags() }
    }

    /// Why an expression typed under Where hides nothing, or nil.
    static func problem(withExpression source: String) -> String? {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        do {
            let unknown = Expression.unknownNames(in: try Expression.compile(text))
            return unknown.isEmpty ? nil : "Hides nothing: " + Expression.unknownWords(unknown)
        } catch {
            return "Hides nothing: \(error)"
        }
    }

    /// What leaves reads out now, each with a × that undoes it, duplicates
    /// hidden as REX starts among them, so nothing is hidden unsaid.
    @ViewBuilder private var inEffect: some View {
        let effects = model.filterEffects
        if !effects.isEmpty {
            FlowLayout(spacing: 5) {
                ForEach(effects, id: \.self) { effect in
                    Button { model.undo(effect) } label: {
                        HStack(spacing: 4) {
                            Text(effect.title)
                            Image(systemName: "xmark").font(.ui(size: 7, weight: .bold))
                                .foregroundStyle(Theme.swiftUIDim)
                        }
                    }
                    .buttonStyle(ChipButtonStyle())
                    .help("Undo it")
                    .accessibilityLabel("Undo \(effect.title)")
                }
            }
            .tourTarget("filterEffects")
        }
    }

    /// A kind of read, how many of it are in view, and whether it is shown,
    /// hidden or the only kind shown.
    @ViewBuilder private func kindRow(_ kind: ReadRules.Filter.Kind) -> some View {
        HStack(spacing: 6) {
            Text(kind.title).font(.ui(size: 11)).foregroundStyle(Theme.swiftUIText)
            if let count = counts?.count(of: kind) {
                Text(grouped(count)).font(.ui(size: 11)).monospacedDigit().foregroundStyle(Theme.swiftUIDim)
            }
            Spacer(minLength: 6)
            ChoiceSegments(choice: Binding(get: { model.choice(for: kind) }, set: { model.setChoice($0, for: kind) }),
                           name: kind.title)
                .tourTarget("kind:\(kind.rawValue)")
        }
        .frame(minHeight: 22 * Theme.uiScale)
        .help(Self.kindHelp[kind] ?? "")
    }

    static let kindHelp: [ReadRules.Filter.Kind: String] = [
        .duplicate: "Reads flagged as duplicates, the same molecule read again: hidden as REX starts",
        .secondary: "Secondary alignments, the other places a read could go",
        .supplementary: "Supplementary alignments, the other parts of a split read",
        .unmappedMate: "The unmapped half of a half-mapped pair, drawn grey at its mate's place in a row of its own",
        .clipped: "Reads clipped, soft or hard, at either end",
        .split: "Reads with an SA tag, aligned in parts, as across an SV's junction",
        .mateElsewhere: "Pairs whose mate is mapped on another contig",
    ]

    /// An insert size and a read length, each at least and at most.
    @ViewBuilder private var sizes: some View {
        range("Insert size", \.minimumInsertSize, \.maximumInsertSize, tours: ("insertSize", "insertSizeAtMost"))
            .help("Pairs whose fragment spans at least the first and at most the second many bases, as short cfDNA "
                  + "fragments do. A pair whose mate lies on another contig has no insert size: the first keeps it, "
                  + "the second leaves it out, as it does a read whose mate is not placed. Empty is no limit.")
        range("Read length", \.minimumReadLength, \.maximumReadLength, tours: ("readLengthAtLeast", "readLengthAtMost"))
            .help("Reads at least the first and at most the second many bases long, as sequenced, soft clips "
                  + "counted. Empty is no limit.")
    }

    /// A range's two boxes, at least and at most, in bases.
    private func range(_ name: String, _ least: WritableKeyPath<ReadRules.Filter, Int>,
                       _ most: WritableKeyPath<ReadRules.Filter, Int>, tours: (String, String)) -> some View {
        HStack(spacing: 5) {
            Text(name).font(.ui(size: 11)).foregroundStyle(Theme.swiftUIText).frame(width: 74 * Theme.uiScale, alignment: .leading)
            sizeField(least, tour: tours.0)
            Text("to").panelNote()
            sizeField(most, tour: tours.1)
            Text("bp").panelNote()
            Spacer(minLength: 0)
        }
    }

    /// Downsampling, and the depth it keeps.
    @ViewBuilder private var thin: some View {
        HStack(spacing: 6) {
            chip("Downsample", nil, isOn: $model.rules.filter.downsample)
                .help("Reads kept to about the depth beside it, the same ones every time, gathered by the "
                      + "\(Downsampling.window) bases they start in, as IGV downsamples. Coverage still counts every "
                      + "read, and thinned stretches are marked along the top.")
                .tourTarget("downsample")
            if model.rules.filter.downsample {
                Text("to").panelNote()
                TakenTextField("\(Downsampling.depth)", text: Binding(
                    get: { "\(model.rules.filter.downsampleDepth)" },
                    set: { typed in
                        if let depth = Int(typed.filter(\.isNumber)), depth > 0 {
                            model.rules.filter.downsampleDepth = depth
                        }
                    }))
                    .font(.ui(size: 10, design: .monospaced))
                    .textFieldStyle(.roundedBorder).frame(width: 56 * Theme.uiScale)
                    .tourTarget("downsampleDepth")
                Text("× deep").panelNote()
            }
            Spacer(minLength: 0)
        }
    }

    /// The motif's letters and where in the read it is.
    @ViewBuilder private var motifBoxes: some View {
        let motif = model.rules.filter.motif
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Motif").font(.ui(size: 11)).foregroundStyle(Theme.swiftUIText)
                    .frame(width: 74 * Theme.uiScale, alignment: .leading)
                TakenTextField("none", text: Binding(
                    get: { model.rules.filter.motif },
                    set: { model.rules.filter.motif = $0.uppercased().filter { !$0.isWhitespace } }))
                    .font(.ui(size: 10, design: .monospaced))
                    .textFieldStyle(.roundedBorder).frame(width: 96 * Theme.uiScale)
                    .tourTarget("motif")
                Picker("Where the motif is", selection: $model.rules.filter.motifPlace) {
                    ForEach(ReadRules.Filter.MotifPlace.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().uiControlSize(.small).fixedSize()
                .tourTarget("motifPlace")
                Spacer(minLength: 0)
            }
            if !motif.isEmpty, RecordChecks.masks(motif) == nil {
                Text("Hides nothing: a motif is IUPAC letters, A C G T U R Y S W K M B D H V N").panelWarning()
            }
        }
        .help("Only reads whose bases as sequenced carry this motif, in IUPAC letters, N for any base: anywhere, "
              + "at their start, the first bases sequenced, or at their end. A reverse read is read as it was "
              + "sequenced, from the last base drawn. Soft clipped bases count; hard clipped ones are not in the file.")
    }

    /// Counts the reads in view, at once when the panel opens and otherwise
    /// once the view has rested a moment.
    private func recount() async {
        let windows = model.windowsInView
        guard !windows.isEmpty else { counts = nil; return }
        if counts != nil {
            try? await Task.sleep(for: .milliseconds(60))
            if Task.isCancelled { return }
        }
        let found = await Task.detached(priority: .userInitiated) {
            windows.map { $0.window.filterCounts(over: $0.view.start..<$0.view.end) }.reduce(FilterCounts(), +)
        }.value
        if !Task.isCancelled { counts = found }
    }

    /// How many of the reads in view show, in words and as a bar.
    @ViewBuilder private func summary(_ counts: FilterCounts) -> some View {
        if counts.total == 0 {
            Text("No reads in view").panelNote(size: 11)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                (Text(grouped(counts.shown)).fontWeight(.semibold) + Text(" of \(grouped(counts.total)) reads in view shown"))
                    .font(.ui(size: 11)).monospacedDigit()
                    .foregroundStyle(Theme.swiftUIText)
                    .tourTarget("filterSummary")
                let share = CGFloat(counts.shown) / CGFloat(counts.total)
                GeometryReader { geometry in
                    Capsule().fill(Theme.swiftUIGrid)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Theme.swiftUIChipEdge).frame(width: geometry.size.width * share)
                        }
                }
                .frame(height: 6)
            }
        }
    }

    /// MAPQ at least, by its slider or typed, and how many reads in view it
    /// hides, which follows a drag before the drag is let go.
    @ViewBuilder private func mapq(_ counts: FilterCounts?) -> some View {
        let threshold = model.rules.filter.minimumMappingQuality
        let shown = mapqDraft.map { Int($0.rounded()) } ?? threshold
        headedRow("At least", width: Self.headingWidth) {
            // Taken when let go: each step of a drag reloaded the view, a
            // dozen reloads a drag, the view stuttering through each.
            Slider(value: Binding(
                get: { mapqDraft ?? Double(min(threshold, 60)) },
                set: { value in
                    if draggingMapq {
                        mapqDraft = value
                    } else {
                        model.rules.filter.minimumMappingQuality = Int(value.rounded())
                    }
                }),
                   in: 0...60) { editing in
                draggingMapq = editing
                if !editing, let draft = mapqDraft {
                    model.rules.filter.minimumMappingQuality = Int(draft.rounded())
                    mapqDraft = nil
                }
            }
            .accessibilityLabel("MAPQ at least")
            .tourTarget("mapqSlider")
            // To 255, past the slider's 60, for STAR's unique reads.
            TakenTextField("0", text: Binding(
                get: { "\(shown)" },
                set: { typed in
                    model.rules.filter.minimumMappingQuality = min(255, Int(typed.filter(\.isNumber)) ?? 0)
                }))
                .font(.ui(size: 10, design: .monospaced))
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder).frame(width: 40 * Theme.uiScale)
                .tourTarget("mapqBox")
        }
        .help("Reads below this MAPQ are left out of the pileup and the coverage alike. Typed, it goes past the "
              + "slider's 60 to 255, for STAR's unique reads.")
        let note = shown == 0 ? "Every read, MAPQ 0 among them"
            : counts.map { "\(grouped($0.below(shown))) below it hidden" } ?? "Reads below it hidden"
        Text(note).monospacedDigit().panelNote(size: 9.5)
            .padding(.leading, indent)
    }

    /// A kind of read, on or off, and how many of it are in view.
    private func chip(_ title: String, _ count: Int?, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 4) {
                Text(title)
                if let count {
                    Text(grouped(count)).fontWeight(.regular).monospacedDigit().foregroundStyle(Theme.swiftUIDim)
                }
            }
        }
        .toggleStyle(ChipToggleStyle()).fixedSize()
    }

    private func highlightRow(_ title: String, isOn: Binding<Bool>, colour: Binding<RGB>, help: String) -> some View {
        HStack(spacing: 6) {
            Toggle(title, isOn: isOn)
            Spacer(minLength: 4)
            ColorPicker(title, selection: Binding(get: { Color(nsColor: colour.wrappedValue.nsColor) },
                                                  set: { colour.wrappedValue = RGB(NSColor($0)) }),
                        supportsOpacity: false)
                .labelsHidden()
                .disabled(!isOn.wrappedValue)
        }
        .help(help)
    }
}

// MARK: - Display

/// How every tab shows its reads: in what order, coloured, shaded and drawn
/// how. Each colour sits beside what it colours; textures, base colours and
/// the clip band wait under More.
struct DisplayPanel: View {
    @Perception.Bindable var model: BrowserModel
    /// More open: the textures, base colours and clip band.
    @AppStorage("DisplayShowsMore", store: Tour.defaults) private var showsMore = false

    /// Each card's labels in a column, so their menus line up.
    private static let labelWidth: CGFloat = 64
    /// Where a choice's own controls start, under its menu.
    private var indent: CGFloat { (Self.labelWidth + 6) * Theme.uiScale }

    /// Height's sizes, the first three by IGV's names; any other is Custom.
    private static let heights: [(name: String, points: Int)] = [
        ("Squished", 4), ("Collapsed", 8), ("Expanded", 13), ("Large", 21), ("Extra large", 27),
    ]

    /// What each colour means, for the two schemes whose colours say nothing
    /// on their own.
    private var colourKey: [(colour: NSColor, meaning: String)]? {
        switch model.settings.colourBy {
        case .insertSize:
            [(Theme.smallInsert, "Insert under \(Coordinates.grouped(model.insertLimits.small)) bp"),
             (Theme.largeInsert, "Over \(Coordinates.grouped(model.insertLimits.large)) bp, or mate on a contig that is no chromosome"),
             (Theme.inversion, "Mates on the same strand, as an inversion's are"),
             (Theme.chromosome(1), "Mate on another chromosome, in that chromosome's colour"),
             (Theme.defaultRead, "Between, or no mate placed")]
        case .pairOrientation:
            [(Theme.orientationRL, "Facing out, RL"),
             (Theme.orientationRR, "Both reverse, RR"),
             (Theme.orientationLL, "Both forward, LL"),
             (Theme.defaultRead, "Facing in, FR, or mate on another contig")]
        case .consensus:
            [(Theme.duplex, "Duplex: from both strands' copies, UT DUAL, or fgbio's aD and bD both above 0"),
             (Theme.simplex, "Simplex: from one strand's copies, UT SINGLE, or aD or bD alone"),
             (Theme.defaultRead, "Not a consensus read, or no UT, aD or bD tag")]
        default: nil
        }
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Display",
                   trailing: {
                       let changes = model.displayChanges
                       Button(changes > 0 ? "Reset · \(changes)" : "Reset") { model.resetDisplay() }
                           .buttonStyle(ChipButtonStyle())
                           .disabled(changes == 0)
                           .help("Everything in this panel back as REX starts, in every tab")
                           .tourTarget("displayReset") }) {
            panelCard("Rows") { rows }
            panelCard("Colour") { colour }
            panelCard("Bases") { bases }
            more
        }
    }

    // MARK: Rows

    @ViewBuilder private var rows: some View {
        HStack(spacing: 6) {
            Picker("Sort by", selection: $model.rules.sortKey) {
                ForEach(ReadRules.SortKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .uiControlSize(.small)
            .pickerLabel("Sort by", width: Self.labelWidth)
            SortAgainButton(model: model)
        }
        if model.rules.sortKey == .tag {
            HStack(spacing: 6) {
                Text("Tag").font(.ui(size: 10))
                TakenTextField("HP", text: $model.rules.sortTag)
                    .font(.ui(size: 10, design: .monospaced))
                    .textFieldStyle(.roundedBorder).uiControlSize(.small).frame(width: 48 * Theme.uiScale)
                    .tourTarget("sortTag")
                if !model.rules.sortTag.isEmpty && !ReadRules.isTag(model.rules.sortTag) {
                    Text("two letters, as HP or tp").panelWarning(size: 9)
                }
                Spacer()
            }
            .padding(.leading, indent)
            .help("Rows in order by this tag's value on each one's read at the line: numbers first, then text "
                  + "in order, then reads without it")
        }
        let custom = heightChoice.wrappedValue == 0
        HStack(spacing: 6) {
            Picker("Height", selection: heightChoice) {
                ForEach(Self.heights, id: \.points) { Text($0.name).tag($0.points) }
                if custom { Text("Custom").tag(0) }
            }
            .uiControlSize(.small)
            .pickerLabel("Height", width: Self.labelWidth)
            // A point up or down from any size, as the read height always went.
            Stepper(value: Binding(get: { Int(model.settings.rowHeight.points) },
                                   set: { model.readHeight = $0 }), in: 4...40) {
                Text("\(Int(model.settings.rowHeight.points)) pt")
                    .font(.ui(size: 11, design: .monospaced)).monospacedDigit()
            }
            .uiControlSize(.small)
            .fixedSize()
        }
        .tourTarget("readHeight")
        .help("Height of each read row, as IGV's squished, collapsed and expanded. Base letters grow with the row "
              + "when there is room.")
        HStack(spacing: 6) {
            Toggle("Descending", isOn: $model.rules.sortDescending)
                .toggleStyle(ChipToggleStyle()).fixedSize()
            Toggle("Mates on one row", isOn: Binding(
                get: { model.settings.viewAsPairs },
                set: { model.settings.viewAsPairs = $0; model.reloadBoth() }))
                .toggleStyle(ChipToggleStyle()).fixedSize()
                .help("Each read and its mate on one row, joined by a line, as IGV's View as pairs")
                .tourTarget("pairs")
        }
        .padding(.leading, indent)
    }

    /// Height's choice: a size by its points, or 0, Custom, for one stepped
    /// to between them.
    private var heightChoice: Binding<Int> {
        Binding(get: {
                    let points = Int(model.settings.rowHeight.points)
                    return Self.heights.contains { $0.points == points } ? points : 0
                },
                set: { points in
                    if points > 0 { model.readHeight = points }
                })
    }

    // MARK: Colour and shade

    /// What each read is, by Colour by, and how sure its place is, by Shade
    /// by, as IGV keeps the two apart; then the rules that colour reads
    /// themselves.
    @ViewBuilder private var colour: some View {
        Picker("Colour by", selection: $model.settings.colourBy) {
            ForEach(colourChoices, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .uiControlSize(.small)
        .pickerLabel("Colour by", width: Self.labelWidth)
        .help("What each read is, as its colour says")
        .tourTarget("colourBy")
        switch model.settings.colourBy {
        case .strand:
            HStack(spacing: 12) {
                strandColour("Forward", \.forward)
                strandColour("Reverse", \.reverse)
                InfoButton(text: Self.strandsHelp, table: Self.strandsTable)
            }
            .padding(.leading, indent)
        case .fragmentStrand:
            HStack(spacing: 12) {
                strandColour("Forward", \.forward)
                strandColour("Reverse", \.reverse)
                InfoButton(text: Self.strandsHelp, table: Self.strandsTable)
            }
            .padding(.leading, indent)
            .help("Each read in its fragment's strand, which is R1's: R2 takes its mate's, so both mates are one "
                  + "colour, as IGV's first-of-pair strand. The strand colours are shared with Strand")
        case .insertSize:
            HStack(spacing: 4) {
                Text("Small under").font(.ui(size: 10))
                TextField("150", value: $model.insertLimits.small, format: .number)
                    .textFieldStyle(.roundedBorder).uiControlSize(.small).frame(width: 52 * Theme.uiScale)
                    .tourTarget("smallInsert")
                Text("bp, large over").font(.ui(size: 10))
                TextField("1000", value: $model.insertLimits.large, format: .number)
                    .textFieldStyle(.roundedBorder).uiControlSize(.small).frame(width: 60 * Theme.uiScale)
                    .tourTarget("largeInsert")
                Text("bp").font(.ui(size: 10))
            }
            .padding(.leading, indent)
            .help("Kept between launches")
        default:
            EmptyView()
        }
        if let key = colourKey {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(key, id: \.meaning) { entry in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: entry.colour))
                            .frame(width: 14 * Theme.uiScale, height: 7)
                        Text(entry.meaning).panelNote(size: 9.5)
                    }
                }
            }
            .padding(.leading, indent)
            .tourTarget("colourKey")
        }
        Picker("Shade by", selection: $model.settings.shadeBy) {
            ForEach(ViewSettings.ShadeBy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .uiControlSize(.small)
        .pickerLabel("Shade by", width: Self.labelWidth)
        .help("How sure each read's place is, whatever its colour, as IGV's Shade alignments by: paler as its MAPQ "
              + "falls, its clips and bases with it, MAPQ 0 the palest shade of the read's own colour; or, low "
              + "standing out, as it rises. Kept between launches")
        .tourTarget("shadeBy")
        if model.settings.shadesByMappingQuality {
            MappingQualityStrip(model: model)
        }
        Divider().overlay(Theme.swiftUIGrid)
        rules
    }

    /// Colour by's choices, Realignment verdict once a Realign run has given
    /// some.
    private var colourChoices: [ViewSettings.ColourBy] {
        ViewSettings.ColourBy.allCases.filter {
            $0 != .realignment || !model.settings.realignmentVerdicts.isEmpty || model.settings.colourBy == .realignment
        }
    }

    static let strandsHelp = "Strand colours each read by its own strand. Fragment strand colours it by its fragment's, "
        + "which is R1's, so both mates of a pair are one colour. The two share these colours."

    /// Which colour each read takes under Strand and Fragment strand.
    static let strandsTable = [
        ["Read", "Strand", "Fragment strand"],
        ["R1 forward", "Forward", "Forward"],
        ["R1 reverse", "Reverse", "Reverse"],
        ["R2 forward, mate (R1) reverse", "Forward", "**Reverse**"],
        ["R2 reverse, mate (R1) forward", "Reverse", "**Forward**"],
        ["R2 with its mate unplaced", "own strand", "opposite of own"],
        ["Unpaired read", "own strand", "own strand"],
    ]

    private func strandColour(_ label: String, _ key: WritableKeyPath<ReadColourSettings, RGB>) -> some View {
        ColorPicker(label, selection: Binding(
            get: { Color(nsColor: model.readColours[keyPath: key].nsColor) },
            set: { model.readColours[keyPath: key] = RGB(NSColor($0)) }), supportsOpacity: false)
            .font(.ui(size: 10))
            .tourTarget("strand:\(label)")
    }

    @ViewBuilder private var rules: some View {
        HStack(spacing: 5) {
            Text("Rules").font(.ui(size: 11))
            InfoButton(text: ExpressionHelp.intro(colours: true),
                       table: ExpressionHelp.table(tags: model.tagsInView, looked: model.tagsLookedAt, colours: true),
                       width: 520, maxHeight: 520, arrowEdge: .leading)
                .help(ExpressionHelp.tooltip(tags: model.tagsInView, looked: model.tagsLookedAt, colours: true))
                .tourTarget("rulesWords")
                .onAppear { model.surveyTags() }
            Spacer()
            if !model.rules.tagRules.isEmpty {
                CopyButton(label: "Copy colour rules") { model.rules.tagRules.map(\.summary).joined(separator: "\n") }
            }
        }
        ForEach(model.rules.tagRules) { rule in
            // By id, as the Colors window is: a box that takes its
            // words as its rule goes, or after, changes nothing.
            TagRuleRow(rule: Binding(
                get: { model.rules.tagRules.first { $0.id == rule.id } ?? rule },
                set: { changed in
                    if let index = model.rules.tagRules.firstIndex(where: { $0.id == rule.id }) {
                        model.rules.tagRules[index] = changed
                    }
                }), recolour: { [id = rule.id] colour in
                // By id: the Colors window stays open while rules
                // above this one come and go.
                if let index = model.rules.tagRules.firstIndex(where: { $0.id == id }) {
                    model.rules.tagRules[index].setColour(colour)
                }
            }) {
                model.rules.tagRules.removeAll { $0.id == rule.id }
            }
        }
        Button {
            // No tag of its own: an empty rule picks nothing, where
            // the NM it was given coloured nearly every read at once.
            model.rules.tagRules.append(ReadRules.TagRule(tag: ""))
        } label: { Label("Add Rule", systemImage: "plus") }
        .tourTarget("addRule")
        .uiControlSize(.small)
    }

    // MARK: Bases

    @ViewBuilder private var bases: some View {
        Picker("Bases", selection: Binding(
            get: { model.settings.baseDisplay },
            set: { model.apply(baseDisplay: $0) })) {
            ForEach(ViewSettings.BaseDisplay.allCases, id: \.self) { Text($0.short).tag($0) }
        }
        .uiControlSize(.small)
        .pickerLabel("Bases", width: Self.labelWidth)
        .help(model.settings.baseDisplay == .off
              ? "Read sequence is not loaded: lowest memory, and no mismatches can be shown"
              : "How much of each read's sequence is kept. Changing it reads the view again, "
                + "because it changes what is stored.")
        .tourTarget("bases")
        Picker("Clips", selection: clipsChoice) {
            Text("Hidden").tag(ClipsChoice.hidden)
            ForEach(ViewSettings.ClipDetail.allCases) { Text($0.rawValue).tag(ClipsChoice.shown($0)) }
        }
        .uiControlSize(.small)
        .pickerLabel("Clips", width: Self.labelWidth)
        .help("What a soft clip shows, at every zoom. Hidden, its end is marked on the read")
        .tourTarget("clipDetail")
        Picker("Letters", selection: $model.settings.mismatchStyle) {
            ForEach(ViewSettings.MismatchStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .uiControlSize(.small)
        .pickerLabel("Letters", width: Self.labelWidth)
        .help("Applies once a letter fits. Zoomed out further, a mismatch is always a coloured block.")
        HStack(spacing: 4) {
            TextField("20", value: $model.alleleCutoff, format: .number)
                .textFieldStyle(.roundedBorder).uiControlSize(.small).frame(width: 40 * Theme.uiScale)
                .tourTarget("alleleCutoff")
            Text("% of a column's quality colours it").font(.ui(size: 10))
        }
        .pickerLabel("Depth", width: Self.labelWidth)
        .help("A depth column takes its bases' colours where this share of its calls' quality is another base: "
              + "20, as IGV, or lower to show rarer changes. Kept between launches")
        Picker("Insertions", selection: $model.settings.expandsInsertions) {
            Text("Marks").tag(false)
            Text("Opened out").tag(true)
        }
        .uiControlSize(.small)
        .pickerLabel("Insertions", width: Self.labelWidth)
        .help("Opened out: within \(Coordinates.grouped(BrowserModel.insertionSpanLimit)) bp, a site where as many "
              + "reads insert as the box below says opens a column as wide as its longest insertion, up to 30 bases, "
              + "in every track; reads draw their inserted bases there, and the rest leave it blank. Each such site "
              + "has a dark purple mark at the foot of the depth histogram, and every other site where a read "
              + "inserts a fainter one; a click on either opens or closes it alone, and a read's menu opens its own "
              + "insertion, as wide as it is")
        .tourTarget("expandInsertions")
        HStack(spacing: 4) {
            Text("From").font(.ui(size: 10))
            TextField("2", value: $model.insertionCutoff.reads, format: .number)
                .textFieldStyle(.roundedBorder).uiControlSize(.small).frame(width: 40 * Theme.uiScale)
                .tourTarget("insertionReads")
            Text("reads and").font(.ui(size: 10))
            TextField("5", value: $model.insertionCutoff.percent, format: .number)
                .textFieldStyle(.roundedBorder).uiControlSize(.small).frame(width: 40 * Theme.uiScale)
                .tourTarget("insertionPercent")
            Text("% of the depth").font(.ui(size: 10))
        }
        .padding(.leading, indent)
        .help("Where reads insert enough for a dark mark at the foot of the depth histogram, and, opened out, a column: "
              + "at least this many reads, and this share of the depth there. Kept between launches")
        Toggle("Fade low-quality bases", isOn: $model.settings.shadeByQuality)
            .toggleStyle(ChipToggleStyle()).fixedSize()
            .help("Low-quality base calls fade: Q5 and below faint, Q20 and above whole, as IGV draws them")
            .padding(.leading, indent)
    }

    /// Clips and what shows inside one, as one choice.
    private enum ClipsChoice: Hashable {
        case hidden
        case shown(ViewSettings.ClipDetail)
    }

    private var clipsChoice: Binding<ClipsChoice> {
        Binding(get: { model.settings.showSoftClips ? .shown(model.settings.clipDetail) : .hidden },
                set: { choice in
                    var settings = model.settings
                    switch choice {
                    case .hidden:
                        settings.showSoftClips = false
                    case .shown(let detail):
                        settings.showSoftClips = true
                        settings.clipDetail = detail
                    }
                    model.settings = settings
                })
    }

    // MARK: More

    @ViewBuilder private var more: some View {
        Button { showsMore.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: showsMore ? "chevron.down" : "chevron.right")
                    .font(.ui(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.swiftUIDim)
                Text("MORE").panelHeading()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Textures, base colours, CIGAR colours and the clip band")
        .tourTarget("displayMore")
        if showsMore { ColoursPane(model: model) }
    }
}

/// Shade by's range on a strip: the MAPQs of the reads in view as bars over
/// the shade each takes, from 0 to an end of one's own, 60 as BWA's go or
/// 255 for STAR's, with the range's two ends on sliders under it.
private struct MappingQualityStrip: View {
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        let shade = model.mappingQualityShade
        let lowStandsOut = model.settings.shadeBy == .mappingQualityLow
        let counts = Self.bins(model.mappingQualitiesInView, top: shade.top)
        let bar = Color(nsColor: Theme.coverage)
        VStack(alignment: .leading, spacing: 4) {
            Canvas { context, size in
                // On a log scale, so a few reads placed with doubt show beside
                // thousands placed once.
                let most = log(1 + Double(max(1, counts.max() ?? 1)))
                let step = size.width / CGFloat(counts.count)
                for (mapq, count) in counts.enumerated() where count > 0 {
                    let height = max(1, size.height * CGFloat(log(1 + Double(count)) / most))
                    context.fill(Path(CGRect(x: CGFloat(mapq) * step, y: size.height - height,
                                             width: max(1, step - 1), height: height)), with: .color(bar))
                }
            }
            .frame(height: 24)
            .accessibilityLabel("How many reads in view take each MAPQ")
            .tourTarget("mapqStrip")
            LinearGradient(stops: Self.stops(shade, lowStandsOut: lowStandsOut, colour: model.readColours.forward.nsColor),
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 8)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.swiftUIGrid))
            HStack(spacing: 4) {
                Text("0").font(.ui(size: 9, design: .monospaced)).foregroundStyle(Theme.swiftUIDim)
                Spacer()
                Text("MAPQ of the reads in view").panelNote(size: 9)
                Spacer()
                TakenTextField("60", text: topText)
                    .font(.ui(size: 9, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder).uiControlSize(.small)
                    .frame(width: 38 * Theme.uiScale)
                    .help("Where the strip ends: 60 for BWA's MAPQs, 255 for STAR's. Kept between launches")
                    .tourTarget("mapqTop")
            }
            rangeEnd(lowStandsOut ? "Full at" : "Palest at", \.low, of: shade)
            rangeEnd(lowStandsOut ? "Palest at" : "Full at", \.high, of: shade)
        }
    }

    /// One end of the range on a slider along the strip, its MAPQ beside it.
    private func rangeEnd(_ label: String, _ end: WritableKeyPath<MappingQualityShade, Int>,
                          of shade: MappingQualityShade) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.ui(size: 10)).frame(width: 50 * Theme.uiScale, alignment: .leading)
            // Whole MAPQs, rounded rather than stepped: a step draws a tick for
            // every MAPQ under the slider.
            Slider(value: Binding(get: { Double(model.mappingQualityShade[keyPath: end]) },
                                  set: { move(end, to: Int($0.rounded())) }),
                   in: 0...Double(max(1, shade.top)))
                .uiControlSize(.small)
                .accessibilityLabel(label)
            Text("\(shade[keyPath: end])")
                .font(.ui(size: 10, design: .monospaced)).monospacedDigit()
                .frame(width: 24 * Theme.uiScale, alignment: .trailing)
        }
        .tourTarget(end == \MappingQualityShade.low ? "mapqShadeLow" : "mapqShadeHigh")
    }

    /// An end moved, the range kept the right way round, as IGV keeps its two.
    private func move(_ end: WritableKeyPath<MappingQualityShade, Int>, to value: Int) {
        var shade = model.mappingQualityShade
        if end == \MappingQualityShade.low {
            shade.low = max(0, min(value, shade.high - 1))
        } else {
            shade.high = min(shade.top, max(value, shade.low + 1))
        }
        model.mappingQualityShade = shade
    }

    /// The strip's end as its box shows it, its digits taken.
    private var topText: Binding<String> {
        Binding(get: { "\(model.mappingQualityShade.top)" },
                set: { typed in
                    guard let top = Int(typed.filter(\.isNumber)), top > 0 else { return }
                    model.mappingQualityShade = MappingQualityShade(top: top, keeping: model.mappingQualityShade)
                })
    }

    /// Reads by MAPQ from 0 to the strip's end, those above it counted at it.
    static func bins(_ counts: [Int], top: Int) -> [Int] {
        let top = max(1, min(255, top))
        var bins = Array(counts.prefix(top + 1))
        bins += [Int](repeating: 0, count: max(0, top + 1 - bins.count))
        bins[top] += counts.dropFirst(top + 1).reduce(0, +)
        return bins
    }

    /// The shade each MAPQ along the strip takes, in a read's own colour.
    static func stops(_ shade: MappingQualityShade, lowStandsOut: Bool, colour: NSColor) -> [Gradient.Stop] {
        let top = max(1, shade.top)
        var marks = Array(stride(from: 0, through: top, by: max(1, top / 24)))
        if marks.last != top { marks.append(top) }
        return marks.map { mapq in
            let level = ReadsPicture.mappingQualityLevel(mapq, shade: shade, lowStandsOut: lowStandsOut)
            return Gradient.Stop(color: Color(nsColor: ReadsPicture.mappingQualityShaded(colour, level: level)),
                                 location: CGFloat(mapq) / CGFloat(top))
        }
    }
}

private struct TagRuleRow: View {
    @Binding var rule: ReadRules.TagRule
    let recolour: (NSColor) -> Void
    let remove: () -> Void

    /// A colour expression that is one colour for every read, a name or a
    /// hex; one worked out from each read has no single swatch.
    private var fixedColour: Color? {
        let tint = rule.colourExpression.trimmingCharacters(in: .whitespaces)
        guard tint.range(of: "^([A-Za-z]+|#[0-9A-Fa-f]{6})$", options: .regularExpression) != nil,
              let colour = (try? Expression.compile(tint))?.colour(Expression.Context()) else { return nil }
        return Color(red: colour.red, green: colour.green, blue: colour.blue)
    }

    /// What the rule picks: its expression, or for a rule saved with a tag
    /// and a sign, the expression that picks the same reads, which typing
    /// over makes the rule's own.
    private var when: Binding<String> {
        Binding(get: { rule.usesExpressions ? rule.whenExpression : (rule.tagExpression ?? "") },
                set: { rule.whenExpression = $0 })
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Toggle("", isOn: $rule.enabled).labelsHidden().uiControlSize(.mini)
                TakenTextField("[NM] >= 3 && !exists([SA])", text: when)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(size: 10, design: .monospaced))
                    .tourTarget("ruleWhen")
                Button { remove() } label: { Image(systemName: "xmark.circle").accessibilityLabel("Remove the rule") }
                    .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                    .help("Remove the rule")
            }
            HStack(spacing: 5) {
                Text("colour").panelNote(size: 9)
                // The swatch while no colour is written; a written colour
                // that is one colour shows as one, and one worked out from
                // each read shows none.
                if rule.colourExpression.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button {
                        ColourPanel.shared.show(NSColor(srgbRed: rule.red, green: rule.green, blue: rule.blue, alpha: 1),
                                                for: rule.id, apply: recolour)
                    } label: {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(red: rule.red, green: rule.green, blue: rule.blue))
                            .frame(width: 22 * Theme.uiScale, height: 14 * Theme.uiScale)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.swiftUIGrid, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Choose the colour")
                    .tourTarget("ruleColour")
                } else if let fixed = fixedColour {
                    RoundedRectangle(cornerRadius: 3).fill(fixed)
                        .frame(width: 22 * Theme.uiScale, height: 14 * Theme.uiScale)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.swiftUIGrid, lineWidth: 1))
                }
                TakenTextField("or orange, #ff8000, heat(scale([NM], 0, 8))", text: $rule.colourExpression)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(size: 10, design: .monospaced))
                    .tourTarget("ruleColourExpression")
            }
            .padding(.leading, 20 * Theme.uiScale)
            if let problem = rule.expressionProblem {
                Text(problem)
                    .panelWarning(size: 9)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .onDisappear { [id = rule.id] in ColourPanel.shared.release(id) }
    }
}

/// A box whose words are taken once typing stops, or on Return, as the
/// insert size's are. Bound straight to the rules, each character read every
/// view again, and half an expression coloured the reads as it went.
private struct TakenTextField: View {
    let placeholder: String
    @Binding var text: String
    /// What is typed and not yet taken.
    @State private var draft: String?
    @State private var taking: Task<Void, Never>?

    init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        _text = text
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        TextField(placeholder, text: Binding(get: { draft ?? text }, set: { typed in
            draft = typed
            taking?.cancel()
            taking = Task {
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { take() }
            }
        }))
        .onSubmit(take)
        .onDisappear(perform: take)
    }

    private func take() {
        taking?.cancel()
        guard let typed = draft else { return }
        if typed != text { text = typed }
        draft = nil
    }
}

private extension ReadRules.TagRule {
    mutating func setColour(_ colour: NSColor) {
        let components = colour.usingColorSpace(.sRGB)
        red = Double(components?.redComponent ?? 0.85)
        green = Double(components?.greenComponent ?? 0.45)
        blue = Double(components?.blueComponent ?? 0.10)
    }
}

/// The system's Colors window, for a rule's colour. SwiftUI's own picker
/// opens one that only closes by clicking away; this window has a close
/// button. It colours the rule that opened it last, until that rule's row
/// goes, and then closes.
@MainActor
private final class ColourPanel: NSObject {
    static let shared = ColourPanel()
    private var owner: UUID?
    private var apply: (NSColor) -> Void = { _ in }

    func show(_ colour: NSColor, for owner: UUID, apply: @escaping (NSColor) -> Void) {
        let panel = NSColorPanel.shared
        // Detached while it takes the rule's colour, so that is not sent back
        // as a choice.
        panel.setTarget(nil)
        panel.showsAlpha = false
        panel.color = colour
        self.owner = owner
        self.apply = apply
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.makeKeyAndOrderFront(nil)
    }

    func release(_ owner: UUID) {
        guard self.owner == owner else { return }
        self.owner = nil
        apply = { _ in }
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.close()
    }

    @objc private func changed(_ panel: NSColorPanel) { apply(panel.color) }
}

// MARK: - Export

struct ExportPanel: View {
    @Perception.Bindable var model: BrowserModel

    private var mode: BrowserModel.ExportFormat { model.exportFormat }
    /// The file an export would write over, while asking whether to.
    @State private var replacing: String?
    @AppStorage("ExportShowsSamtools", store: Tour.defaults) private var showsSamtools = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Export",
                   trailing: {
                       Picker("", selection: $model.exportFormat) {
                           ForEach(BrowserModel.ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                       }
                       .pickerStyle(.segmented).uiControlSize(.small).fixedSize() }) {
            source
            include

            switch mode {
            case .bam: EmptyView()
            case .table: tableSection
            }

            saveAs
            write

            if mode == .bam { samtools }
        }
        // As a Mac asks before a save writes over a file: the default name of
        // a view exported twice is the same, and the first was lost unasked.
        .alert("“\(URL(fileURLWithPath: replacing ?? "").lastPathComponent)” already exists. Do you want to replace it?",
               isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } })) {
            Button("Replace", role: .destructive) { run() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A file with the same name already exists in \(folderName). Replacing it overwrites what it holds.")
        }
    }

    // MARK: - Writing

    /// Name and place, as a Mac's save panel has them, with what the writer
    /// adds after the name.
    private var saveAs: some View {
        panelCard("Save as") {
            HStack(spacing: 6) {
                Text("Name").font(.ui(size: 11)).frame(width: 44 * Theme.uiScale, alignment: .leading)
                // Named after the BAM, which can name a sample: covered in a screenshot.
                TextField(model.defaultExportName, text: $model.exportName)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(size: 10, design: .monospaced))
                    .namesASample()
                    .help(model.exportName.isEmpty ? "The view's place, as a slice names its file" : "")
                if mode == .bam {
                    Text(".bam").panelNote(size: 10, design: .monospaced)
                        .help("With its index beside it, as .bam.bai")
                } else {
                    Picker("", selection: $model.exportTableExtension) {
                        Text(".tsv").tag("tsv")
                        Text(".txt").tag("txt")
                    }
                    .labelsHidden().uiControlSize(.small).fixedSize()
                    .help("The same table either way; .txt for what opens files by their extension")
                }
            }
            HStack(spacing: 6) {
                Text("Where").font(.ui(size: 11)).frame(width: 44 * Theme.uiScale, alignment: .leading)
                Menu {
                    ForEach(places, id: \.self) { folder in
                        Button((folder as NSString).lastPathComponent) { model.exportFolder = folder }
                    }
                    Divider()
                    Button("Other...") { chooseFolder() }
                } label: {
                    Label(folderName, systemImage: "folder")
                }
                .uiControlSize(.small).fixedSize()
                .help(model.exportFolder)
                Spacer(minLength: 0)
            }
        }
    }

    /// The button, and how the last export went beside the file it wrote.
    private var write: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.isWorking {
                // A bar that moves, as far through the reads as it is.
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(model.exportStatus == "Writing..."
                             ? "Writing, \(Int(model.exportProgress * 100))%" : model.exportStatus)
                            .panelNote(size: 11)
                            .monospacedDigit()
                        Spacer()
                        Button("Stop") { model.stopExport() }.uiControlSize(.small)
                    }
                    ProgressView(value: model.exportProgress)
                        .progressViewStyle(.linear).tint(Theme.swiftUIChipText)
                }
            } else {
                Button { export() } label: {
                    Label(mode == .bam ? "Export BAM and BAI" : "Export table",
                          systemImage: mode == .bam ? "square.and.arrow.down" : "tablecells")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipButtonStyle(isOn: true))
                .disabled(blocker != nil)
                .help(blocker ?? "Writes \(URL(fileURLWithPath: model.exportOutput(table: mode == .table)).lastPathComponent)"
                      + " to \(folderName)")
                .tourTarget("exportBam")
                if let blocker {
                    Text(blocker).panelNote()
                } else if !model.exportStatus.isEmpty {
                    HStack(spacing: 6) {
                        if model.lastExport != nil {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(nsColor: Theme.healthy))
                        }
                        Text(model.exportStatus).font(.ui(size: 10)).foregroundStyle(Theme.swiftUIText)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if let file = model.lastExport {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                                .uiControlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private var blocker: String? {
        model.exportBlocker ?? (mode == .table && model.exportColumns.isEmpty ? "Pick at least one column" : nil)
    }

    private func export() {
        let output = model.exportOutput(table: mode == .table)
        if FileManager.default.fileExists(atPath: output) { replacing = output } else { run() }
    }

    private func run() {
        replacing = nil
        switch mode {
        case .bam: model.exportBam()
        case .table: model.exportTable()
        }
    }

    private var folderName: String {
        FileManager.default.displayName(atPath: model.exportFolder)
    }

    /// The folder in use, then the usual places, as the save panel offers them.
    private var places: [String] {
        let usual = ["~/Downloads", "~/Desktop", "~/Documents"].map { NSString(string: $0).expandingTildeInPath }
        return usual.contains(model.exportFolder) ? usual : [model.exportFolder] + usual
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose the folder exports go to."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: model.exportFolder)
        panel.runOnREX { response in
            if response == .OK, let url = panel.url { model.exportFolder = url.path }
        }
    }

    /// The command line that writes the same reads, put away until asked
    /// for: most exports want the file, not the command.
    private var samtools: some View {
        let (command, notes) = model.exportSamtools
        return DisclosureGroup(isExpanded: $showsSamtools) {
            VStack(alignment: .leading, spacing: 4) {
                if let command {
                    Text(command)
                        .font(.ui(size: 9, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .namesASample()
                }
                ForEach(notes, id: \.self) { note in
                    Text(note).panelNote(size: 9).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardChrome()
        } label: {
            HStack(spacing: 5) {
                Text("EQUIVALENT SAMTOOLS")
                    .panelHeading()
                Spacer()
                if let command { CopyButton(value: command, label: "Copy the samtools command") }
            }
        }
    }

    // MARK: - Shared

    private var source: some View {
        panelCard("What to export") {
            if model.sources.count > 1 {
                let bams = model.sources.map { (id: $0.id, name: model.shownName(of: $0)) }
                Picker("From", selection: Binding(
                    get: { model.exportSource?.id },
                    set: { model.exportSourceId = $0 })) {
                    ForEach(bams, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                }
                .uiControlSize(.small)
                .help("The BAM the reads are exported from")
                .namesASample()
                .pickerLabel("From")
            }
            ScopeBanner(model: model, scope: model.exportScope, source: model.exportSource,
                        onChange: { model.exportScope = $0 })

            if model.exportScope == .selection, !model.selectedNames.isEmpty {
                Button("Clear Selection") { model.clearSelection() }.uiControlSize(.mini)
            }

            if model.exportScope == .names {
                TextEditor(text: $model.exportPastedNames)
                    .font(.ui(size: 10, design: .monospaced))
                    .frame(height: 60 * Theme.uiScale)
                    .overlay(RoundedRectangle(cornerRadius: 4)
                        .stroke(Theme.swiftUIGrid, lineWidth: 1))
                HStack {
                    Text("One per line, or comma separated")
                        .panelNote(size: 9)
                    Spacer()
                    Button("Clear") { model.exportPastedNames = "" }
                        .uiControlSize(.mini)
                        .disabled(model.exportPastedNames.isEmpty)
                }
            }
        }
    }

    private var include: some View {
        panelCard("Include", info: "Everything in view goes by the Filter panel, as the pileup does, but for "
                  + "Downsample: the reads it leaves out are written too. Command clicked and named reads go by its "
                  + "duplicates and MAPQ alone. Records picked one by one go alone; a read picked with its mates "
                  + "and supplementaries brings those of its records these let through.") {
            Toggle("Supplementary", isOn: $model.exportIncludeSupplementary)
            Toggle("Secondary", isOn: $model.exportIncludeSecondary)
        }
        .uiControlSize(.small)
    }

    // MARK: - TSV

    private var tableSection: some View {
        Group {
            panelCard("Columns") {
                FlowLayout(spacing: 4) {
                    ForEach(Exporter.Column.allCases) { column in
                        WithPerceptionTracking {
                            Toggle(column.rawValue, isOn: Binding(
                                get: { model.exportColumns.contains(column) },
                                set: { on in
                                    if on { model.exportColumns.append(column) }
                                    else { model.exportColumns.removeAll { $0 == column } }
                                }))
                                .toggleStyle(ChipToggleStyle()).fixedSize()
                        }
                    }
                }
                HStack {
                    Button("All") { model.exportColumns = Exporter.Column.allCases }
                        .uiControlSize(.mini)
                    Button("Default") { model.exportColumns = Exporter.defaultColumns }
                        .uiControlSize(.mini)
                    Button("None") { model.exportColumns = [] }
                        .uiControlSize(.mini)
                    Spacer()
                }
            }

            panelCard("Tags", info: "Read from the records themselves, so only tags actually present appear.") {
                HStack {
                    Spacer()
                    Button("Find") { model.refreshExportTags() }.uiControlSize(.mini)
                }
                if model.exportAvailableTags.isEmpty {
                    Text("Reading which tags these reads carry; Find reads them again.")
                        .panelNote(size: 9)
                        .task(id: model.exportSourceId) { model.refreshExportTags() }
                } else {
                    FlowLayout(spacing: 4) {
                        ForEach(model.exportAvailableTags, id: \.self) { tag in
                            WithPerceptionTracking {
                                Toggle(tag, isOn: Binding(
                                    get: { model.exportTags.contains(tag) },
                                    set: { on in
                                        if on { model.exportTags.append(tag) }
                                        else { model.exportTags.removeAll { $0 == tag } }
                                    }))
                                    .toggleStyle(ChipToggleStyle()).fixedSize()
                            }
                        }
                    }
                    HStack {
                        Button("Clear Tags") { model.exportTags = [] }
                            .uiControlSize(.mini).disabled(model.exportTags.isEmpty)
                        Spacer()
                    }
                }
            }

            panelCard("Header preview", copyValue: { model.exportHeaderPreview }) {
                SidewaysText(fields: model.exportHeaderPreview, size: 9)
                    .frame(height: 24 * Theme.uiScale)
                Text("\(model.exportColumns.count) columns and \(model.exportTags.count) tags, one row per alignment.")
                    .panelNote(size: 9)
            }
        }
    }
}

// MARK: - Aggregate

struct AggregatePanel: View {
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Aggregate",
                   trailing: {
                       Button("Compute") { model.computeAggregate() }
                           .uiControlSize(.small).disabled(model.isWorking) }) {
            ScopeBanner(model: model,
                        scope: model.settings.selected.isEmpty ? .view : .selection)

            if let aggregate = model.aggregate, !aggregate.isEmpty {
                panelCard("Counts") {
                    panelField("Reads", "\(aggregate.readCount)")
                    panelField("Alignments", "\(aggregate.alignmentCount)")
                    panelField("Primary", "\(aggregate.primaryCount)")
                    panelField("Secondary", "\(aggregate.secondaryCount)")
                    panelField("Supplementary", "\(aggregate.supplementaryCount)")
                    panelField("Duplicates", "\(aggregate.duplicateCount)")
                    panelField("Forward", "\(aggregate.forwardCount)")
                    panelField("Reverse", "\(aggregate.reverseCount)")
                }

                panelCard("Distributions") {
                    if let stats = aggregate.mappingQuality { panelField("MAPQ", stats.summary, wraps: true) }
                    if let stats = aggregate.insertSize { panelField("Insert", stats.summary, wraps: true) }
                    if let stats = aggregate.softClipped { panelField("Clipped", stats.summary, wraps: true) }
                }

                panelCard("Multimapping") {
                    panelField("Multi mapped", "\(aggregate.multiMappedReads) of \(aggregate.readCount)")
                    panelField("Most per read", "\(aggregate.maximumAlignmentsPerRead)")
                    ForEach(aggregate.contigs.prefix(8), id: \.contig) { entry in
                        panelField(entry.contig, "\(entry.count)")
                    }
                }

                if !aggregate.numericTags.isEmpty {
                    panelCard("Numeric tags") {
                        ForEach(aggregate.numericTags, id: \.tag) { entry in
                            panelField(entry.tag, entry.stats.summary, wraps: true)
                        }
                    }
                }

                if !aggregate.categoricalTags.isEmpty {
                    panelCard("Text tags") {
                        ForEach(aggregate.categoricalTags) { tally in
                            panelField(tally.name, tally.topSummary, wraps: true)
                        }
                    }
                }
            } else {
                Text("Command click reads, then press Compute. With nothing selected it summarises everything in view.")
                    .panelNote(size: 11)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}


// MARK: - Realign, inside the read pane

/// Asks another aligner where this read belongs.
///
/// Sits with the read rather than in its own panel, because the question is
/// always about the read currently open.
struct RealignBlock: View {
    let read: ReadDetail
    let sourceId: UUID?
    let mate: BrowserModel.MateLookup?
    let realignment: ReadRealignment
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        panelCard("Realign", info: "Aligns the read, or a part of it, with bwa as packed in REX against the "
                  + "pipeline's genome of the BAM's build, with the classic bwa index the pipeline ships, downloaded "
                  + "once. bwa aligns as the pipeline's bwa-mem2 does. Nothing to build or choose.") {
            // Locked: bwa against the pipeline's genome index for the BAM's
            // build, downloaded once.
            if let spec = model.realignIndex {
                AlignerIndexRow(spec: spec)
            }

            Picker("Sequence", selection: $model.realignSource) {
                ForEach(Realigner.SequenceSource.allCases, id: \.self) { source in
                    Text(label(source)).tag(source)
                }
            }
            .uiControlSize(.small)
            .pickerLabel("Sequence", width: 60)

            TextField("20", value: $model.realignMinScore, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 44 * Theme.uiScale)
                .uiControlSize(.small)
                .pickerLabel("Min score", width: 60)
                .help("bwa's -T, the lowest alignment score it reports, with -k set to seed a match that short. "
                      + "A base matched scores 1, so 20 places an exact 20 bp clip; one with a mismatch scores less "
                      + "and needs a lower number. 30 is bwa's own, which leaves short clips unplaced.")

            Toggle("Use mate", isOn: $model.realignWithMate)
                .uiControlSize(.small)
                .disabled(model.realignSource != .fullRead)
                .help("Aligns the whole read with its mate as a pair: bwa scores a concordant pair up and can rescue "
                      + "a mate, taking the library's insert size from the proper pairs in view. Off, the read or "
                      + "its clip is placed alone.")

            HStack(spacing: 6) {
                Button { model.realign(read, from: sourceId, mate: mate, into: realignment) } label: {
                    Label("Run bwa", systemImage: "play.fill")
                }
                .tourTarget("runRealign")
                .uiControlSize(.small)
                .disabled(realignment.isRunning
                          || model.realignBlocker != nil
                          || Realigner.sequence(for: model.realignSource, of: read) == nil)

                if realignment.isRunning { ThinkingOrb(state: .solving, size: 12) }
                Spacer()
                if realignment.result != nil {
                    Button("Clear") { realignment.clear() }.uiControlSize(.small)
                }
            }

            if let blocker = model.realignBlocker {
                Text(blocker)
                    .panelWarning(size: 9)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error = realignment.error {
                Text(error)
                    .panelWarning(size: 9)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let result = realignment.result {
                HStack(spacing: 6) {
                    Text("\(counted(result.hits.count, "hit")) in \(String(format: "%.2f", result.elapsedSeconds))s")
                    Spacer()
                    Picker("", selection: $model.realignTableStyle) {
                        Text("Rows").tag(RealignTableStyle.rows)
                        Text("Table").tag(RealignTableStyle.blat)
                    }
                    .pickerStyle(.segmented).uiControlSize(.mini).fixedSize()
                }
                .panelNote(size: 9)

                if model.realignTableStyle == .blat {
                    BlatStyleTable(hits: result.hits, query: realignment.query, onSelect: { model.go(to: $0) })
                } else {
                    ForEach(result.hits) { hit in hitRow(hit) }
                }

                Text(result.command)
                    .panelNote(size: 8, design: .monospaced)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func label(_ source: Realigner.SequenceSource) -> String {
        let length = Realigner.sequence(for: source, of: read)?.count ?? 0
        return length > 0 ? "\(source.rawValue), \(length) bp" : "\(source.rawValue), none"
    }

    /// A hit as text: a click on its place goes there, the rest selects.
    private func hitRow(_ hit: Realigner.Hit) -> some View {
        SelectableText(hitText(hit), onLink: { _ in model.go(to: hit) })
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.swiftUICard, in: RoundedRectangle(cornerRadius: 5))
    }

    private func hitText(_ hit: Realigner.Hit) -> TextBuilder {
        let small = Fonts.system(9), code = Fonts.monospaced(9)
        var built = TextBuilder()
        built.paragraph = TextBuilder.paragraph(tabs: [196], after: 2)
        built.add(Coordinates.place(hit.contig, hit.position), Fonts.monospaced(11, .medium), value: true, link: "go")
        if hit.contig == read.contig, abs(hit.position - (read.position + 1)) < 50 {
            built.add("  ", small)
            built.add(" same place ", Fonts.system(8), background: Theme.healthy.withAlphaComponent(0.25))
        }
        built.add("\t", small)
        built.add(hit.kind, small, Theme.dimText, value: true)
        built.newline()
        built.paragraph = TextBuilder.paragraph(after: 2)
        let details = [hit.isReverse ? "reverse" : "forward", "MQ \(hit.mappingQualityText)",
                       "\(hit.matchedBases)/\(hit.queryLength) bp"]
            + [hit.editDistance.map { "NM \($0)" }, hit.alignmentScore.map { "AS \($0)" }].compactMap { $0 }
        for (index, detail) in details.enumerated() {
            if index > 0 { built.add("   ", small) }
            built.add(detail, small, Theme.dimText, value: true)
        }
        built.newline()
        built.addCigars(hit.cigar, code, Theme.dimText)
        for clip in [hit.leftClip > 0 ? "LC \(hit.leftClip)" : nil, hit.rightClip > 0 ? "RC \(hit.rightClip)" : nil] {
            guard let clip else { continue }
            built.add("   ", code)
            built.add(clip, code, Theme.dimText, value: true)
        }
        return built
    }
}

// MARK: - Problems

/// Everything that went wrong, with what to do about it.
struct ProblemsPanel: View {
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Problems",
                   trailing: { HStack(spacing: 6) {
                       if model.diagnostics.hasProblems {
                           CopyButton(value: model.diagnostics.copyable, label: "Copy every problem")
                           Button("Clear") { model.diagnostics.clear() }.uiControlSize(.small)
                       }
                   } }) {
            if !model.diagnostics.hasProblems {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Nothing has gone wrong", systemImage: "checkmark.circle")
                        .font(.ui(size: 11)).foregroundStyle(Theme.swiftUIText)
                    Text("Failures are recorded here rather than being swallowed, so an empty view always has an explanation.")
                        .panelNote()
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(model.diagnostics.problems) { problem in
                    problemRow(problem)
                }
            }
        }
    }

    private func problemRow(_ problem: Diagnostics.Problem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: problem.severity.symbol)
                    .font(.ui(size: 10))
                    .foregroundStyle(colour(problem.severity))
                Text(problem.what)
                    .font(.ui(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.swiftUIText)
                Spacer()
                Text(problem.time.formatted(date: .omitted, time: .standard))
                    .panelNote(size: 9, design: .monospaced)
                Button { model.diagnostics.dismiss(problem.id) } label: {
                    Image(systemName: "xmark").font(.ui(size: 9)).accessibilityLabel("Dismiss")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                .help("Dismiss this one")
            }

            Text(problem.detail)
                .font(.ui(size: 10))
                .foregroundStyle(Theme.swiftUIText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if !problem.remedy.isEmpty {
                Label(problem.remedy, systemImage: "wrench.and.screwdriver")
                    .panelNote()
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !problem.reference.isEmpty {
                HStack(spacing: 5) {
                    Text(problem.reference)
                        .panelNote(size: 9, design: .monospaced)
                        .cutShort(.middle, lines: 2)
                    CopyButton(value: problem.reference, label: "Copy path")
                }
            }
        }
        .namesASample()
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardChrome()
    }

    private func colour(_ severity: Diagnostics.Severity) -> Color {
        switch severity {
        case .failure: Theme.swiftUIFailing
        case .warning: Theme.swiftUIWarning
        case .note: Theme.swiftUIDim
        }
    }
}

/// A one-line banner for the newest failure, so a problem is noticed without
/// the panel being open.
struct ProblemBanner: View {
    @Perception.Bindable var model: BrowserModel
    let show: () -> Void

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        if let problem = model.diagnostics.banner {
            HStack(spacing: 8) {
                Image(systemName: problem.severity.symbol)
                    .font(.ui(size: 11))
                    .foregroundStyle(problem.severity == .failure ? Theme.swiftUIFailing : Theme.swiftUIWarning)
                Text(problem.what)
                    .font(.ui(size: 11, weight: .semibold))
                    .namesASample()
                Text(problem.detail)
                    .panelNote(size: 11)
                    .cutShort()
                    .namesASample()
                Spacer()
                Button("Details") { show() }.uiControlSize(.small)
                Button { model.diagnostics.dismissBanner() } label: {
                    Image(systemName: "xmark").font(.ui(size: 9)).accessibilityLabel("Hide the banner")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                .help("Hide the banner; the problem stays in Problems")
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background((problem.severity == .failure ? Theme.swiftUIFailing : Theme.swiftUIWarning).opacity(0.12))
        }
    }
}

// MARK: - Realignment library

/// A registered set of references, realigned over a selection in one go.
///
/// The answer becomes a layer rather than a one-off: once a run finishes, every
/// read carries a verdict the pileup is coloured by and the view can filter on.
struct LibraryPanel: View {
    @Perception.Bindable var model: BrowserModel
    @State private var showSequenceAligner = false

    /// Every reference found, then any added by hand from elsewhere, each
    /// once, whichever aligners can use it.
    private var choices: [(target: RealignmentTarget, added: Bool)] {
        let found = model.discoveredReferences
        var seen = Set(found.map(\.path))
        let added = model.library.targets.filter { seen.insert($0.path).inserted }
        return found.map { ($0, false) } + added.map { ($0, true) }
    }

    /// Why Realign cannot run yet, said beside it.
    private var blocker: String? {
        if model.library.enabled(for: model.realignTool).isEmpty { return "tick a reference \(model.realignTool.rawValue) can use" }
        if model.library.sources.isEmpty { return "tick what to send" }
        return nil
    }

    /// What tells same-named references for one aligner apart: as many of
    /// their trailing folder names as it takes for them to differ.
    private static func folderHints(_ targets: [RealignmentTarget]) -> [UUID: String] {
        var hints: [UUID: String] = [:]
        for group in Dictionary(grouping: targets, by: \.label).values
        where group.count > 1 {
            let folders = group.map { URL(fileURLWithPath: $0.path).deletingLastPathComponent().pathComponents }
            let deepest = folders.map(\.count).max() ?? 1
            for depth in 1...deepest {
                let tails = folders.map { $0.suffix(depth).joined(separator: "/") }
                guard Set(tails).count == tails.count || depth == deepest else { continue }
                for (target, tail) in zip(group, tails) { hints[target.id] = tail }
                break
            }
        }
        return hints
    }

    private func referenceRow(_ target: RealignmentTarget, added: Bool, folder: String?) -> some View {
        let isOn = model.library.targets.contains { $0.path == target.path && $0.isEnabled }
        let tool = model.realignTool
        let problem = target.problem(for: tool)
        let building = model.buildingAlignmentIndexes.contains(target.path + "|" + tool.rawValue)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button { model.setLibraryReference(target.path, enabled: !isOn) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isOn ? Theme.swiftUIChipText : Theme.swiftUIDim)
                        referenceName(target, folder: folder, bold: isOn)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(target.path)
                Spacer()
                if added {
                    Button { model.removeLibraryTarget(target.id) } label: {
                        Image(systemName: "xmark").font(.ui(size: 9)).accessibilityLabel("Take it off the list")
                    }
                    .buttonStyle(.plain)
                }
            }
            // A reference has no aligner of its own. Only a selected reference
            // needs preparation for the profile the person is about to run.
            if isOn {
                if building {
                    HStack(spacing: 6) {
                        ThinkingOrb(state: .working, size: 12)
                        Text("Building \(tool.rawValue) index…").font(.ui(size: 10))
                    }
                } else if let problem {
                    Text(problem).panelWarning(size: 9)
                    if target.exists, FileManager.default.fileExists(atPath: target.path + ".fai"),
                       Realigner.resolveExecutable(tool.executableName) != nil {
                        Button("Build \(tool.rawValue) Index") { model.buildAlignmentIndex(for: target.path) }
                            .uiControlSize(.small)
                        Text("Saved in the aligner index folder under Settings, Paths. Human genome indexes can take an hour and tens of GB.")
                            .panelNote(size: 9)
                    }
                } else if tool == .minimap2,
                          RealignmentIndexStore.reference(for: target.path, tool: tool) == target.path {
                    Text("minimap2 can use the FASTA directly, or keep an index for faster starts.")
                        .panelNote(size: 9)
                    Button("Build minimap2 Index") { model.buildAlignmentIndex(for: target.path) }
                        .uiControlSize(.small)
                }
            }
        }
    }

    private func referenceName(_ target: RealignmentTarget, folder: String?, bold: Bool) -> some View {
        HStack(spacing: 6) {
            Text(target.label)
                .font(.ui(size: 10, weight: bold ? .medium : .regular))
                .foregroundStyle(Theme.swiftUIText)
                .lineLimit(1).truncationMode(.middle)
            if let folder {
                Text(folder)
                    .panelNote(size: 9)
                    .lineLimit(1).truncationMode(.head)
            }
        }
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Realign",
                   trailing: { HStack(spacing: 6) {
                       Button("Align Sequence…") { showSequenceAligner = true }
                           .uiControlSize(.small)
                           .disabled(model.isAligningSequence)
                       if !model.realignments.isEmpty {
                           CopyButton(value: model.realignments.copyableTable,
                                      label: "Copy results as TSV")
                           Button("Clear") { model.clearLibraryResults() }.uiControlSize(.small)
                       }
                   } }) {
            Text("Realigns reads against the ticked references, and colours the pileup by what they find.")
                .panelNote()
                .fixedSize(horizontal: false, vertical: true)

            panelCard("Aligner profile") { AlignerProfileControls(model: model) }

            panelCard("References") {
                let choices = choices
                let folders = Self.folderHints(choices.map(\.target))
                if choices.isEmpty {
                    Text("Choose a reference FASTA to add it here.")
                        .panelNote()
                }
                ForEach(choices, id: \.target.id) { choice in
                    WithPerceptionTracking {
                        referenceRow(choice.target, added: choice.added, folder: folders[choice.target.id])
                    }
                }
                Button { addReference() } label: { Label("Add Another", systemImage: "plus") }
                    .buttonStyle(.plain).panelNote()
                    .help("Choose another reference; its aligner index can be built here")
            }

            panelCard("Send",
                      info: "Each ticked piece of every read goes as a query of its own. The full read and both clips make three per read, which is often what you want: the clips say where the read wanted to go, the full read where it settled. A short clip aligns anywhere and tells you nothing, and identical sequences are aligned once.") {
                FlowLayout(spacing: 4) {
                    ForEach(Realigner.SequenceSource.allCases, id: \.self) { source in
                        WithPerceptionTracking {
                            Toggle(source.rawValue, isOn: Binding(
                                get: { model.library.sources.contains(source) },
                                set: { _ in model.toggleLibrarySource(source) }))
                                .toggleStyle(ChipToggleStyle()).fixedSize()
                        }
                    }
                }
                HStack(spacing: 4) {
                    Text("Skip pieces under").panelNote()
                    TextField("20", value: Binding(
                        get: { model.library.minimumLength },
                        set: { model.library.minimumLength = $0 }), format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 44 * Theme.uiScale)
                        .font(.ui(size: 10, design: .monospaced))
                    Text("bp").panelNote()
                    Spacer()
                }
            }

            panelCard("Run") {
                ScopeBanner(model: model, scope: model.batchScope == .selection ? .selection : .view,
                            choices: [.view, .selection],
                            onChange: { model.batchScope = $0 == .selection ? .selection : .view })

                HStack(spacing: 6) {
                    Button { model.runLibraryBatch() } label: {
                        Label("Realign", systemImage: "play.fill")
                    }
                    .uiControlSize(.small)
                    .disabled(model.isRealigningBatch || !model.library.isRunnable(for: model.realignTool))
                    if model.isRealigningBatch {
                        ThinkingOrb(state: .solving, size: 12)
                    } else if let blocker {
                        Text(blocker).panelNote()
                    }
                    Spacer()
                }

                if !model.libraryStatus.isEmpty {
                    Text(model.libraryStatus)
                        .panelNote(size: 9)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !model.realignments.isEmpty {
                panelCard("Verdicts", info: "Where each piece's best hit landed, against where its read sits now: "
                          + "nearby within 1 kb, far within 1 Mb, very far beyond, or on another contig. "
                          + "MAPQ 0 is checked first, as ambiguous.") {
                    Toggle("Show only interesting reads",
                           isOn: $model.settings.onlyInterestingRealignments)
                        .uiControlSize(.small)
                    Text("Colour by is set to Realignment verdict, so the pileup shows this.")
                        .panelNote(size: 9)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(model.realignments.tallies, id: \.verdict) { tally in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color(nsColor: Theme.verdict(tally.verdict)))
                                .frame(width: 8, height: 8)
                            Text(tally.verdict.rawValue).font(.ui(size: 10))
                            Spacer()
                            Text("\(tally.count)")
                                .panelNote(size: 10, design: .monospaced)
                        }
                        .help(tally.verdict.meaning)
                    }
                }

                panelCard("Results") {
                    ForEach(Array(model.realignments.groupedByRead.prefix(60)), id: \.hash) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color(nsColor: Theme.verdict(group.verdict)))
                                    .frame(width: 7, height: 7)
                                Text(group.name)
                                    .namesASample()
                                    .font(.ui(size: 10, design: .monospaced))
                                    .cutShort(.middle)
                                Spacer()
                                CopyButton(value: group.name, label: "Copy read name")
                            }
                            ForEach(group.outcomes.prefix(6)) { outcome in
                                Button { model.go(toOutcome: outcome) } label: {
                                    HStack(spacing: 6) {
                                        Text([outcome.mate, outcome.source.short].filter { !$0.isEmpty }.joined(separator: " "))
                                            .font(.ui(size: 8, weight: .bold)).fixedSize()
                                            .frame(minWidth: 24 * Theme.uiScale, alignment: .leading)
                                            .foregroundStyle(Theme.swiftUIDim)
                                        Text("\(outcome.contig):\(coordinate(outcome.position - 1))")
                                            .font(.ui(size: 9, design: .monospaced))
                                        Text("MQ \(outcome.mappingQuality)")
                                            .panelNote(size: 8)
                                        Spacer()
                                        Text(outcome.targetLabel)
                                            .panelNote(size: 8)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            if group.outcomes.count > 6 {
                                Text("\(group.outcomes.count - 6) more. Copy for the rest.").panelNote(size: 8)
                            }
                        }
                        .padding(.vertical, 3)
                    }

                    if model.realignments.groupedByRead.count > 60 {
                        Text("Showing 60 of \(model.realignments.groupedByRead.count). Copy for the rest.")
                            .panelNote(size: 9)
                    }
                }
            }
        }
        .sheet(isPresented: $showSequenceAligner) {
            EnteredSequenceSheet(model: model)
        }
    }

    private func addReference() {
        let panel = NSOpenPanel()
        panel.message = "Choose a reference FASTA. It needs a .fai beside it."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.runOnREX { response in
            if response == .OK { for url in panel.urls { model.addLibraryTarget(path: url.path) } }
        }
    }
}

/// A separate run-and-results pane for a sequence supplied by the user.
struct EnteredSequenceSheet: View {
    @Perception.Bindable var model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var sequence = ""
    @State private var tool: Realigner.Tool = .bwaMem2
    @State private var referencePath = ""

    private var references: [RealignmentTarget] {
        var seen = Set<String>()
        return (model.discoveredReferences + model.library.targets).filter { seen.insert($0.path).inserted }
    }

    private var selectedReference: RealignmentTarget? {
        references.first { $0.path == referencePath }
    }

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        SheetFrame(title: "Align a Sequence", minimumHeight: 620, onClose: { dismiss() }, header: {
            HStack(spacing: 6) {
                if !model.sequenceAlignmentOutcomes.isEmpty {
                    CopyButton(value: copyableResults, label: "Copy sequence alignment results", title: "Copy Results")
                }
                Button("Clear Results") { model.clearEnteredSequenceResults() }
                    .uiControlSize(.small)
                    .disabled(model.isAligningSequence
                              || (model.sequenceAlignmentOutcomes.isEmpty
                                  && model.sequenceAlignmentFailures.isEmpty
                                  && model.sequenceAlignmentStatus.isEmpty))
            }
        }, content: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Picker("Aligner", selection: $tool) {
                        ForEach(Realigner.Tool.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .frame(width: 190 * Theme.uiScale)
                    Picker("Reference", selection: $referencePath) {
                        ForEach(references) { target in
                            Text(target.label + (target.problem(for: tool) == nil ? "" : " · setup needed"))
                                .tag(target.path)
                                .help(target.path)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(references.isEmpty)
                    Button("Choose…", action: chooseReference)
                        .uiControlSize(.small)
                }

                if let selectedReference, let problem = selectedReference.problem(for: tool) {
                    HStack(spacing: 8) {
                        Text(problem).panelWarning()
                        Spacer()
                        let isBuilding = model.buildingAlignmentIndexes.contains(referencePath + "|" + tool.rawValue)
                        if selectedReference.exists,
                           FileManager.default.fileExists(atPath: referencePath + ".fai"),
                           Realigner.resolveExecutable(tool.executableName) != nil,
                           tool.indexProblem(forReference: referencePath) != nil {
                            Button("Build \(tool.rawValue) Index") {
                                model.buildAlignmentIndex(for: referencePath, tool: tool)
                            }
                            .uiControlSize(.small).disabled(isBuilding)
                            if isBuilding { ThinkingOrb(state: .working, size: 12) }
                        }
                    }
                } else if selectedReference == nil {
                    Text("Choose a reference FASTA with a .fai file beside it.")
                        .panelNote()
                }
            }
            TextField("Name (optional)", text: $name).textFieldStyle(.roundedBorder)
            TextEditor(text: $sequence)
                .font(.ui(size: 11, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(minHeight: 100 * Theme.uiScale, maxHeight: 150 * Theme.uiScale)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.swiftUIGrid, lineWidth: 1))
                .overlay(alignment: .topLeading) {
                    if sequence.isEmpty {
                        Text("Enter or paste bases using A, C, G, T and N")
                            .font(.ui(size: 10)).foregroundStyle(.tertiary).padding(10).allowsHitTesting(false)
                    }
                }

            if !model.sequenceAlignmentFailures.isEmpty {
                ForEach(Array(model.sequenceAlignmentFailures.enumerated()), id: \.offset) { _, failure in
                    Text(failure).panelWarning()
                }
            }

            if !model.sequenceAlignmentOutcomes.isEmpty {
                HStack(spacing: 8) {
                    Text("Results").font(.ui(size: 11, weight: .semibold))
                    Spacer()
                    if let elapsed = model.sequenceAlignmentElapsed {
                        Text(String(format: "%.2f s", elapsed)).panelNote(size: 9)
                    }
                }
                HStack(spacing: 8) {
                    Text("REFERENCE").frame(maxWidth: .infinity, alignment: .leading)
                    Text("CONTIG:POSITION").frame(width: 150 * Theme.uiScale, alignment: .leading)
                    Text("MAPQ").frame(width: 45 * Theme.uiScale, alignment: .trailing)
                    Text("CIGAR").frame(width: 90 * Theme.uiScale, alignment: .leading)
                    Text("NM").frame(width: 35 * Theme.uiScale, alignment: .trailing)
                }
                .panelHeading(size: 8)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.sequenceAlignmentOutcomes) { outcome in
                            Button { model.go(toOutcome: outcome) } label: {
                                HStack(spacing: 8) {
                                    Text(outcome.targetLabel).frame(maxWidth: .infinity, alignment: .leading)
                                        .lineLimit(1).truncationMode(.middle)
                                    Text("\(outcome.contig):\(coordinate(outcome.position - 1))")
                                        .frame(width: 150 * Theme.uiScale, alignment: .leading).monospaced()
                                    Text("\(outcome.mappingQuality)").frame(width: 45 * Theme.uiScale, alignment: .trailing).monospaced()
                                    Text(CigarText.attributed(outcome.cigar))
                                        .frame(width: 90 * Theme.uiScale, alignment: .leading).monospaced()
                                    Text(outcome.editDistance.map(String.init) ?? "—")
                                        .frame(width: 35 * Theme.uiScale, alignment: .trailing).monospaced()
                                }
                                .font(.ui(size: 10))
                                .padding(.vertical, 4).padding(.horizontal, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(Theme.swiftUIGrid.opacity(0.22), in: RoundedRectangle(cornerRadius: 3))
                        }
                    }
                }
                .frame(minHeight: 120 * Theme.uiScale)
                .frame(maxHeight: 300 * Theme.uiScale)
            } else if !model.isAligningSequence,
                      !model.sequenceAlignmentStatus.isEmpty,
                      model.sequenceAlignmentFailures.isEmpty,
                      model.sequenceAlignmentStatus.hasPrefix("0 alignments") {
                Text("No alignments found.").panelNote()
            }
        }, footer: {
            HStack(spacing: 8) {
                Button { model.alignEnteredSequence(name: name, text: sequence, tool: tool, referencePath: referencePath) } label: {
                    Label("Align Sequence", systemImage: "play.fill")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isAligningSequence
                          || sequence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || selectedReference?.problem(for: tool) != nil)
                if model.isAligningSequence { ThinkingOrb(state: .solving, size: 13) }
                Text(model.sequenceAlignmentStatus)
                    .panelNote().cutShort(lines: 2)
            }
        })
        .onAppear {
            tool = model.realignTool
            referencePath = model.library.enabled(for: model.realignTool).first?.path
                ?? references.first?.path ?? ""
        }
        .onChange(of: tool) { _ in
            if referencePath.isEmpty { referencePath = references.first?.path ?? "" }
        }
    }

    private func chooseReference() {
        let panel = NSOpenPanel()
        panel.message = "Choose a reference FASTA. It needs a .fai beside it."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.runOnREX { response in
            guard response == .OK, let url = panel.url else { return }
            model.addLibraryTarget(path: url.path)
            referencePath = url.path
        }
    }

    private var copyableResults: String {
        var lines = ["sequence\treference\tcontig\tposition\tmapq\tcigar\tnm"]
        for outcome in model.sequenceAlignmentOutcomes {
            lines.append([outcome.readName, outcome.targetLabel, outcome.contig, "\(outcome.position)",
                          "\(outcome.mappingQuality)", outcome.cigar,
                          outcome.editDistance.map(String.init) ?? ""].joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Log

/// A running account along the bottom, collapsed to a single line until opened.
///
/// Diagnostics answers "what went wrong" and Activity answers "what is still
/// running". This answers "what is it doing", which needs the steps that worked
/// as much as the ones that did not.
struct LogDrawer: View {
    @Perception.Bindable var log: EventLog

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(spacing: 0) {
            Divider().overlay(Theme.swiftUIGrid)
            header
            if log.isOpen {
                Divider().overlay(Theme.swiftUIGrid)
                body_
            }
        }
        .background(Theme.swiftUIPanel)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                log.isOpen.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: log.isOpen ? "chevron.down" : "chevron.up")
                        .font(.ui(size: 9))
                    Text("Log").font(.ui(size: 10, weight: .medium))
                    if log.errorCount > 0 { CountBadge(count: log.errorCount, tint: Theme.swiftUIFailing) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.swiftUIText)

            // The newest line stays visible while collapsed, which is the point
            // of having it along the bottom rather than behind a button.
            if let latest = log.visible.last {
                Text(latest.message)
                    .font(.ui(size: 10, design: .monospaced))
                    .foregroundStyle(colour(latest.level))
                    .lineLimit(1).truncationMode(.middle)
                    .namesASample()
            }

            Spacer()

            if log.isOpen {
                Picker("", selection: $log.minimumLevel) {
                    ForEach(EventLog.Level.allCases, id: \.self) {
                        Text($0.rawValue.capitalized).tag($0)
                    }
                }
                .labelsHidden().uiControlSize(.mini).fixedSize()

                CopyButton(value: log.copyable, label: "Copy the log")
                Button("Clear") { log.clear() }.uiControlSize(.mini)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private var body_: some View {
        SelectableLog(entries: log.visible).frame(height: 160 * Theme.uiScale).namesASample()
    }

    private func colour(_ level: EventLog.Level) -> Color {
        switch level {
        case .detail: Theme.swiftUIDim
        case .info: Theme.swiftUIText
        case .warning: Theme.swiftUIWarning
        case .error: Theme.swiftUIFailing
        }
    }
}

/// Which shape the realignment hits are shown in.
enum RealignTableStyle: String, CaseIterable, Sendable, Codable {
    case rows, blat
}

/// The reporting flags, as controls rather than remembered flag spellings.
///
/// These exist because bwa only writes its XA tag when a read has fewer good
/// hits than the -h limit, so at bwa's own default of 5 a read sitting in a
/// repeat reports no alternatives at all and reads as unique despite MAPQ 0.
struct ReportingControls: View {
    @Perception.Bindable var model: BrowserModel
    @State private var open = false

    private var reporting: Binding<Realigner.Reporting> { $model.realignReporting }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 5) {
                Text("A low MAPQ means the aligner found other places the read fits. These decide how many of them it reports.")
                    .panelNote(size: 9)
                    .fixedSize(horizontal: false, vertical: true)

                stepper("XA hit limit", value: reporting.xaHitLimit, range: 1...500,
                        step: 5, flag: "-h", note: "bwa default 5, which reports none in a repeat")
                stepper("XA limit, low score", value: reporting.xaHitLimitLowScore,
                        range: 1...1000, step: 50, flag: "-h ,", note: "bwa default 200")
                stepper("Max seed occurrence", value: reporting.maxSeedOccurrence,
                        range: 10...20000, step: 500, flag: "-c", note: "bwa default 500")
                stepper("Min alignment score", value: reporting.minimumScore, range: 0...200,
                        step: 5, flag: "-T", note: "bwa default 30")

                Toggle(isOn: reporting.allAlignments) {
                    Text("Every alignment as its own record")
                        .font(.ui(size: 10))
                }
                .toggleStyle(.checkbox).uiControlSize(.small)
                Text("-a. Otherwise the alternatives arrive folded into the XA tag.")
                    .panelNote(size: 8, design: .monospaced)

                Toggle(isOn: reporting.expandTags) {
                    Text("Unfold XA and SA tags into hits")
                        .font(.ui(size: 10))
                }
                .toggleStyle(.checkbox).uiControlSize(.small)

                HStack {
                    Button("bwa defaults") {
                        model.realignReporting = Realigner.Reporting.toolDefaults
                    }
                    Button("REX defaults") {
                        model.realignReporting = Realigner.Reporting()
                    }
                }
                .uiControlSize(.small).font(.ui(size: 9))
            }
            .padding(.top, 4)
        } label: {
            Text("REPORTING")
                .panelHeading(size: 8)
        }
    }

    private func stepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>,
                         step: Int, flag: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Stepper(value: value, in: range, step: step) {
                HStack(spacing: 4) {
                    Text(title).font(.ui(size: 10))
                    Text("\(value.wrappedValue)")
                        .font(.ui(size: 10, weight: .medium, design: .monospaced))
                }
            }
            .uiControlSize(.small)
            Text("\(flag). \(note)")
                .panelNote(size: 8, design: .monospaced)
        }
    }
}

/// The hits in the shape IGV shows BLAT results: the query at the top, one row
/// per hit ordered by descending score, and the PSL columns under their own
/// names. Clicking a row goes to that alignment, as it does in IGV.
///
/// Two columns differ from BLAT by necessity. `rep. match` comes from repeat
/// masking, which an aligner does not report, so it stays a dash rather than a
/// zero that would read as "no repeats". MAPQ, AS and the CIGAR are added on
/// the end, because the whole reason for looking is that MAPQ was low.
struct BlatStyleTable: View {
    let hits: [Realigner.Hit]
    let query: String
    let onSelect: (Realigner.Hit) -> Void

    private struct Column: Identifiable {
        let id: String
        let width: CGFloat
        let value: (Realigner.Hit) -> String
    }

    private var columns: [Column] {
        [
            // Wide enough for an unplaced scaffold's name to stay readable.
            Column(id: "chr", width: 112) { $0.contig },
            Column(id: "start", width: 74) { Coordinates.grouped($0.position - 1) },
            Column(id: "end", width: 74) { Coordinates.grouped($0.endPosition - 1) },
            Column(id: "strand", width: 44) { $0.isReverse ? "-" : "+" },
            Column(id: "score", width: 46) { "\($0.pslScore)" },
            Column(id: "match", width: 46) { "\($0.matchCount)" },
            Column(id: "mis-match", width: 62) { "\($0.mismatchCount)" },
            Column(id: "rep. match", width: 62) { $0.repeatMatchCount.map(String.init) ?? "-" },
            Column(id: "N's", width: 36) { "\($0.ambiguousCount)" },
            Column(id: "Q gap count", width: 74) { "\($0.queryGapCount)" },
            Column(id: "Q gap bases", width: 74) { "\($0.queryGapBases)" },
            Column(id: "T gap count", width: 74) { "\($0.targetGapCount)" },
            Column(id: "T gap bases", width: 74) { "\($0.targetGapBases)" },
            Column(id: "MAPQ", width: 46) { $0.mappingQualityText },
            Column(id: "AS", width: 40) { $0.alignmentScore.map(String.init) ?? "-" },
            Column(id: "from", width: 76) { $0.kind },
            Column(id: "CIGAR", width: 120) { $0.cigar },
        ]
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !query.isEmpty {
                Text("Query, \(query.count) bp")
                    .panelHeading(size: 8)
                Text(query)
                    .panelNote(size: 8, design: .monospaced)
                    .textSelection(.enabled)
                    .cutShort(lines: 3)
            }
            Text("Click a place to go to the alignment")
                .panelNote(size: 8)

            // The table one text, so a drag takes rows, the header too, and
            // pastes as tab separated lines.
            SidewaysText(table, onLink: { link in
                if let index = Int(link), hits.indices.contains(index) { onSelect(hits[index]) }
            })
        }
    }

    private var table: TextBuilder {
        var stops: [CGFloat] = []
        for column in columns.dropLast() { stops.append((stops.last ?? 0) + column.width) }
        let heading = Fonts.system(9, .semibold), cell = Fonts.monospaced(9)
        var built = TextBuilder()
        built.paragraph = TextBuilder.paragraph(tabs: stops, after: 5)
        for (index, column) in columns.enumerated() {
            if index > 0 { built.add("\t", heading) }
            built.add(column.id, heading, Theme.dimText, value: true)
        }
        for (row, hit) in hits.enumerated() {
            built.newline()
            for (index, column) in columns.enumerated() {
                if index > 0 { built.add("\t", cell) }
                // Chromosome, start and end go to the alignment.
                if column.id == "CIGAR" {
                    built.addCigars(column.value(hit), cell)
                } else {
                    built.add(column.value(hit), cell, value: true, link: index < 3 ? "\(row)" : nil)
                }
            }
        }
        return built
    }
}

/// The log as real selectable text.
///
/// SwiftUI's textSelection only selects within one Text, so a log built from
/// a stack of them cannot be dragged across a line, let alone across several,
/// which is the whole reason for reading a log. A read only NSTextView gives
/// ordinary selection, select all and copy.
struct SelectableLog: NSViewRepresentable {
    let entries: [EventLog.Entry]

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let text = scroll.documentView as? NSTextView else { return scroll }
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 10, height: 6)
        text.isAutomaticQuoteSubstitutionEnabled = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }

        // Rebuilding drops any selection, so it only happens when the content
        // actually changed. Otherwise a redraw would clear a selection the
        // user is in the middle of making.
        let signature = entries.last?.id.uuidString ?? ""
        let stamp = "\(entries.count)|\(signature)"
        guard context.coordinator.stamp != stamp else { return }
        let wasAtBottom = context.coordinator.stamp.isEmpty
            || scroll.verticalScroller.map { $0.floatValue > 0.99 } ?? true
        context.coordinator.stamp = stamp

        let font = Fonts.monospaced(10, .regular)
        let built = NSMutableAttributedString()
        for entry in entries {
            let time = entry.time.formatted(.dateTime.hour().minute().second())
            let source = entry.source.padding(toLength: max(entry.source.count, 9),
                                              withPad: " ", startingAt: 0)
            let line = "\(time)  \(source)  \(entry.message)\n"
            built.append(NSAttributedString(string: line, attributes: [
                .font: font,
                .foregroundColor: colour(entry.level),
            ]))
        }
        text.textStorage?.setAttributedString(built)

        // Following the tail is what a log is for, but not at the cost of
        // yanking the view away from someone reading further up.
        if wasAtBottom { text.scrollToEndOfDocument(nil) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var stamp = "" }

    private func colour(_ level: EventLog.Level) -> NSColor {
        switch level {
        case .detail: Theme.dimText
        case .info: Theme.text
        case .warning: Theme.warning
        case .error: Theme.failing
        }
    }
}

/// A band stating the reads an operation will act on.
///
/// Every panel that does something to reads shows one, in the same place with
/// the same wording, so the answer to "what is this about to run on?" is
/// always in the same spot rather than inferred from which toggles happen to
/// be set elsewhere.
struct ScopeBanner: View {
    @Perception.Bindable var model: BrowserModel
    let scope: BrowserModel.ExportScope
    /// The BAM it acts on, when it is one of several.
    var source: BamSource?
    var choices = BrowserModel.ExportScope.allCases
    var onChange: ((BrowserModel.ExportScope) -> Void)?

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        // What it covers on a line of its own, under the choice, where beside
        // it the count and the region were cut off in the middle.
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "scope").font(.ui(size: 9))
                if let onChange {
                    Picker("", selection: Binding(get: { scope }, set: { onChange($0) })) {
                        ForEach(choices) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu).uiControlSize(.mini).fixedSize()
                } else {
                    Text(scope.rawValue).font(.ui(size: 10, weight: .medium))
                }
                Spacer(minLength: 0)
            }
            Text(model.scopeSentence(scope, of: source))
                .panelNote(size: 10, design: .monospaced)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(Theme.swiftUIChipFill, in: RoundedRectangle(cornerRadius: 5))
    }
}

/// `namesASample` when the text can name a sample, nothing when not.
struct SampleNameIf: ViewModifier {
    let names: Bool
    init(_ names: Bool) { self.names = names }
    func body(content: Content) -> some View {
        if names { content.namesASample() } else { content }
    }
}
