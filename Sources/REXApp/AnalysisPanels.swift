import SwiftUI
import AppKit
import GBCore
import Perception

// MARK: - Multimap

/// Every alignment of the selected reads, grouped by read and by source.
///
/// This is the view the locus browser cannot give you: a read's alignments are
/// scattered across contigs, so there is no single window that contains them.
struct MultimapContent: View {
    @Perception.Bindable var model: BrowserModel
    /// Narrow layout for the side panel, where the columns will not fit.
    var compact = false
    @State private var includeAlternatives = true
    @State private var disagreementsOnly = false
    @State private var dropTargeted = false
    @State private var expanded: Set<UUID> = []
    @State private var rows: [MultimapRow] = []
    @State private var working = false

    struct MultimapRow: Identifiable {
        let id = UUID()
        let readName: String
        let entries: [Entry]

        struct Entry: Identifiable {
            let id = UUID()
            let source: String
            let contig: String
            let position: Int
            let mappingQuality: Int
            let cigar: String
            let isReverse: Bool
            let kind: String
            let editDistance: Int?
        }

        var contigs: [String] {
            var seen: [String] = []
            for entry in entries where !seen.contains(entry.contig) { seen.append(entry.contig) }
            return seen
        }

        /// Alignments that came from a record rather than an XA tag.
        var records: [Entry] { entries.filter { $0.kind != "XA" } }

        /// The alignment a BAM actually chose for this read.
        func primary(in source: String) -> Entry? {
            let mine = records.filter { $0.source == source }
            return mine.first { $0.kind == "primary" } ?? mine.first
        }

        func supplementaryCount(in source: String) -> Int {
            records.filter { $0.source == source && $0.kind == "supplementary" }.count
        }

        /// Distinct places this read can sit, counting tag alternatives.
        var distinctPlaces: Int {
            Set(entries.map { "\($0.contig):\($0.position / 50)" }).count
        }

        /// What the BAMs said about this read, relative to each other.
        ///
        /// This is the question being asked when two runs of the same sample
        /// are open: not "where did it go" but "did they agree". A verdict per
        /// read makes a list of hundreds skimmable, which the raw alignments
        /// never were.
        enum Verdict: Int, Comparable {
            case missing = 0, movedContig, moved, splitDiffers, mapqOnly, agree, ambiguous, unique

            static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }

            var label: String {
                switch self {
                case .missing: "missing"
                case .movedContig: "other contig"
                case .moved: "moved"
                case .splitDiffers: "split differs"
                case .mapqOnly: "MAPQ only"
                case .agree: "agree"
                case .ambiguous: "ambiguous"
                case .unique: "unique"
                }
            }

            /// Whether this is something to look at rather than skip past.
            var isDisagreement: Bool { rawValue <= Verdict.mapqOnly.rawValue }
        }

        /// Two aligners routinely differ by a base or two where a read is
        /// clipped, which is not a disagreement worth flagging.
        static let sameLocusTolerance = 10

        func verdict(across sources: [String]) -> Verdict {
            // With one BAM open there is nothing to compare against, so the
            // useful question becomes how ambiguous the read is on its own.
            guard sources.count > 1 else {
                return distinctPlaces > 1 ? .ambiguous : .unique
            }
            let primaries = sources.map { primary(in: $0) }
            guard primaries.allSatisfy({ $0 != nil }) else { return .missing }
            let found = primaries.compactMap { $0 }

            if Set(found.map(\.contig)).count > 1 { return .movedContig }
            let positions = found.map(\.position)
            if let low = positions.min(), let high = positions.max(),
               high - low > MultimapRow.sameLocusTolerance {
                return .moved
            }
            if Set(sources.map { supplementaryCount(in: $0) }).count > 1 { return .splitDiffers }
            if Set(found.map(\.mappingQuality)).count > 1 { return .mapqOnly }
            return .agree
        }

        /// How far the primaries sit apart, for sorting the worst first.
        func spread(across sources: [String]) -> Int {
            let positions = sources.compactMap { primary(in: $0)?.position }
            guard let low = positions.min(), let high = positions.max() else { return 0 }
            return high - low
        }
    }

    private var subjectNames: [String] {
        model.selectedNames.isEmpty
            ? (model.selectedRead.map { [$0.name] } ?? [])
            : model.selectedNames.map(\.name).filter { !$0.isEmpty }
    }

    /// The BAMs being compared, in a stable order so the columns do not move.
    private var sourceNames: [String] { model.sources.map(\.name) }

    private var ranked: [MultimapRow] {
        rows.sorted {
            let left = $0.verdict(across: sourceNames)
            let right = $1.verdict(across: sourceNames)
            if left != right { return left < right }
            return $0.spread(across: sourceNames) > $1.spread(across: sourceNames)
        }
    }

    private var shown: [MultimapRow] {
        guard disagreementsOnly else { return ranked }
        return ranked.filter { $0.verdict(across: sourceNames).isDisagreement }
    }

    private var tally: [(MultimapRow.Verdict, Int)] {
        Dictionary(grouping: rows) { $0.verdict(across: sourceNames) }
            .map { ($0.key, $0.value.count) }
            .sorted { $0.0 < $1.0 }
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 0) {
            controls
            Divider().overlay(Theme.swiftUIGrid)
            if rows.isEmpty {
                VStack(spacing: 6) {
                    Text("Command click reads, or drop read names here.")
                        .panelNote(size: 11)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)
            } else {
                summaryBar
                Divider().overlay(Theme.swiftUIGrid)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(shown) { row in readBlock(row) }
                        if shown.isEmpty {
                            Text("Every read agreed across the loaded BAMs.")
                                .panelNote(size: 11)
                                .padding(14)
                        }
                    }
                    .padding(compact ? 8 : 14)
                }
            }
        }
        // Dropping read names in is the quickest way to build a comparison
        // list from somewhere else: a spreadsheet, a log, another tool.
        .onDrop(of: [.plainText, .utf8PlainText], isTargeted: $dropTargeted) { providers in
            accept(providers)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Theme.swiftUISelection, lineWidth: dropTargeted ? 2 : 0)
                .padding(2)
        )
        .onAppear { load() }
        .onChangeOf(model.selectedNames.count) { _, _ in load() }
        .onDisappear { if isolating { applyFocus(false) } }
    }

    /// Reads dropped as text, one per line or comma separated.
    private func accept(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.canLoadObject(ofClass: NSString.self) {
            handled = true
            _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                guard let text = value as? String else { return }
                let names = text
                    .split(whereSeparator: { $0.isNewline || $0 == "," || $0 == "\t" })
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                Task { @MainActor in
                    self.model.addSelection(names: names)
                    load()
                }
            }
        }
        return handled
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Toggle("Only these reads", isOn: Binding(
                get: { isolating },
                set: { applyFocus($0) }))
                .tourTarget("isolate")
                .toggleStyle(.button).uiControlSize(.small)
                .help("Grey out every other read in the main view")
            if sourceNames.count > 1 {
                Toggle("Differences", isOn: $disagreementsOnly)
                    .toggleStyle(.button).uiControlSize(.small)
                    .help("Only reads the BAMs placed differently")
            }
            Toggle("XA", isOn: $includeAlternatives)
                .toggleStyle(.button).uiControlSize(.small)
                .help("Include bwa alternative hits from the XA tag")
            Spacer()
            if working { ThinkingOrb(state: .searching, size: 12) }
            Button("Refresh") { load() }.uiControlSize(.small).disabled(working)
            if !rows.isEmpty {
                Button("Clear") { model.clearSelection(); rows = [] }.uiControlSize(.small)
            }
        }
        .font(.ui(size: 10))
        .padding(.horizontal, compact ? 8 : 14).padding(.vertical, 6)
    }

    private var isolating: Bool {
        model.settings.focusMode == .isolate && !model.settings.highlighted.isEmpty
    }

    /// Isolate mode in the main view, limited to the reads listed here.
    private func applyFocus(_ on: Bool) {
        guard on else {
            model.settings.focusMode = .normal
            model.settings.highlighted.removeAll()
            return
        }
        model.settings.highlighted = Set(rows.map { NameHash.of($0.readName) })
        model.settings.focusMode = .isolate
    }

    /// The headline: how the selection broke down, before any row is read.
    private var summaryBar: some View {
        HStack(spacing: 8) {
            ForEach(tally, id: \.0) { verdict, count in
                HStack(spacing: 4) {
                    Circle().fill(colour(verdict)).frame(width: 6, height: 6)
                    Text("\(count) \(verdict.label)").font(.ui(size: 10))
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Theme.swiftUIPanel, in: Capsule())
            }
            Spacer()
            if sourceNames.count == 1 {
                Text("One BAM loaded, so these rank by ambiguity. Load a second to compare.")
                    .panelNote(size: 9)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    private func colour(_ verdict: MultimapRow.Verdict) -> Color {
        switch verdict {
        case .missing, .movedContig: Theme.swiftUIFailing
        case .moved: Theme.swiftUIWarning
        case .splitDiffers, .mapqOnly: .yellow
        case .ambiguous: Theme.swiftUIWarning
        case .agree, .unique: Theme.swiftUIHealthy
        }
    }

    /// One read per row, the BAMs side by side, so a disagreement is read
    /// across rather than reconstructed from two separate lists.
    private func readBlock(_ row: MultimapRow) -> some View {
        let verdict = row.verdict(across: sourceNames)
        let isOpen = expanded.contains(row.id)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Button {
                    if isOpen { expanded.remove(row.id) } else { expanded.insert(row.id) }
                } label: {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.ui(size: 8)).frame(width: 10 * Theme.uiScale)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)

                Text(verdict.label)
                    .font(.ui(size: 9, weight: .medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(colour(verdict).opacity(0.22), in: Capsule())
                    .frame(width: 86 * Theme.uiScale, alignment: .leading)

                Text(row.readName)
                    .namesASample()
                    .font(.ui(size: 10, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 220 * Theme.uiScale, alignment: .leading)
                CopyButton(value: row.readName, label: "Copy read name")

                Spacer(minLength: 8)

                if verdict == .moved, row.spread(across: sourceNames) > 0 {
                    Text("\(grouped(row.spread(across: sourceNames))) bp apart")
                        .panelNote(size: 9)
                }
                Text("\(row.distinctPlaces) place(s)")
                    .panelNote(size: 9)
                Button {
                    model.removeSelection(named: row.readName)
                    rows.removeAll { $0.id == row.id }
                    if isolating { applyFocus(true) }
                } label: {
                    Image(systemName: "xmark").font(.ui(size: 8))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.swiftUIDim)
                .help("Drop this read from the list")
            }

            // A cell per BAM, so the eye compares across one line.
            HStack(alignment: .top, spacing: 6) {
                ForEach(sourceNames, id: \.self) { source in
                    sourceCell(row, source: source, verdict: verdict)
                }
            }
            .padding(.leading, 18)

            if isOpen { detail(row) }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tourTarget("multimapRow")
        .background(Theme.swiftUIPanel, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .stroke(verdict.isDisagreement ? colour(verdict).opacity(0.45) : Theme.swiftUIGrid,
                    lineWidth: 1))
    }

    private func sourceCell(_ row: MultimapRow, source: String,
                            verdict: MultimapRow.Verdict) -> some View {
        let entry = row.primary(in: source)
        let supplementaries = row.supplementaryCount(in: source)
        return VStack(alignment: .leading, spacing: 1) {
            Text(source.uppercased())
                .panelHeading(size: 8)
                .lineLimit(1).truncationMode(.middle)
            if let entry {
                Button { jump(entry, readName: row.readName) } label: {
                    Text("\(entry.contig):\(grouped(entry.position))")
                        .font(.ui(size: 10, design: .monospaced))
                        .lineLimit(1)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.swiftUIText)
                HStack(spacing: 5) {
                    Text("MQ \(entry.mappingQuality)")
                    Text(entry.isReverse ? "-" : "+")
                    if supplementaries > 0 { Text("+\(supplementaries) supp") }
                }
                .panelNote(size: 9)
            } else {
                Text("not here").font(.ui(size: 10)).foregroundStyle(Theme.swiftUIFailing)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.swiftUICard, in: RoundedRectangle(cornerRadius: 5))
    }

    /// Every place this read can sit, listed once, with the BAMs that put it
    /// there. Location major, because the same locus appearing under two
    /// separate BAM headings was the thing that made this hard to read.
    private func detail(_ row: MultimapRow) -> some View {
        let places = Dictionary(grouping: row.entries) {
            "\($0.contig):\($0.position / 50)"
        }
        .values
        .compactMap { group -> (MultimapRow.Entry, [MultimapRow.Entry])? in
            guard let first = group.min(by: { $0.position < $1.position }) else { return nil }
            return (first, group)
        }
        .sorted { $0.0.contig == $1.0.contig
            ? $0.0.position < $1.0.position : $0.0.contig < $1.0.contig }

        return VStack(alignment: .leading, spacing: 2) {
            Divider().overlay(Theme.swiftUIGrid).padding(.vertical, 2)
            ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                let (representative, group) = place
                HStack(spacing: 8) {
                    Button { jump(representative, readName: row.readName) } label: {
                        Text("\(representative.contig):\(grouped(representative.position))")
                            .font(.ui(size: 10, design: .monospaced))
                            .frame(width: 150 * Theme.uiScale, alignment: .leading)
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.swiftUIText)

                    ForEach(sourceNames, id: \.self) { source in
                        let mine = group.filter { $0.source == source }
                        Text(mine.isEmpty ? "\u{2013}" : mark(mine))
                            .font(.ui(size: 9, design: .monospaced))
                            .foregroundStyle(mine.isEmpty ? Theme.swiftUIDim : Theme.swiftUIText)
                            .frame(width: 92 * Theme.uiScale, alignment: .leading)
                            .help(source)
                    }
                    Text(CigarText.attributed(representative.cigar))
                        .panelNote(size: 9, design: .monospaced)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .padding(.vertical, 1)
            }
        }
        .padding(.leading, 18)
    }

    /// What a BAM says about one place: the kind, and a MAPQ when it has one.
    private func mark(_ entries: [MultimapRow.Entry]) -> String {
        guard let best = entries.first(where: { $0.kind == "primary" }) ?? entries.first else {
            return "\u{2013}"
        }
        let quality = best.mappingQuality >= 0 ? " MQ \(best.mappingQuality)" : ""
        return "\(kindSymbol(best.kind)) \(best.kind)\(quality)"
    }

    private func kindSymbol(_ kind: String) -> String {
        switch kind {
        case "primary": "●"
        case "supplementary": "◆"
        case "secondary": "○"
        default: "◇"
        }
    }

    /// Goes to a placement and draws it over the pileup.
    ///
    /// An XA entry has no record at its target, so without the ghost you
    /// arrive somewhere that looks unrelated to the read you were following.
    private func jump(_ entry: MultimapRow.Entry, readName: String = "") {
        // A placement that came from a record is already drawn there as a
        // read. Ghosting it would put a dotted outline on top of the very
        // read it is describing. Only a tag entry, which has no record at its
        // target, needs one.
        guard entry.kind == "XA" else {
            model.clearGhost()
            model.jump(toPosition: entry.position, contig: entry.contig)
            return
        }
        model.showGhost(BrowserModel.GhostAlignment(
            readName: readName,
            contig: entry.contig,
            position: entry.position,
            cigar: entry.cigar,
            isReverse: entry.isReverse,
            origin: "XA"))
    }

    private func load() {
        let names = subjectNames
        guard !names.isEmpty, !model.sources.isEmpty else { rows = []; return }
        working = true

        // Gathering hits a BAI query per alignment, so it runs off the main
        // thread. Each source opens its own reader, since htslib handles are
        // not shareable.
        let requests = model.sources.map {
            (name: $0.name, path: $0.path, indexPath: $0.indexPath,
             reference: $0.referenceFasta, index: $0.nameIndex)
        }
        let fallbackContig = model.renderedLocus.contig
        let windows = model.sources.map { ($0.name, $0.window) }
        let wantAlternatives = includeAlternatives

        Task {
            let built = await Task.detached(priority: .userInitiated) {
                gather(names: names, requests: requests, windows: windows,
                       fallbackContig: fallbackContig, includeAlternatives: wantAlternatives)
            }.value
            self.rows = built
            self.working = false
        }
    }

}

/// Collects every alignment of the named reads, for the multimap window.
///
/// Free of the view so it can run off the main thread; nothing it touches is
/// tied to the UI.
private func gather(names: [String],
                    requests: [(name: String, path: String, indexPath: String?,
                                reference: String?, index: NameIndexReader?)],
                    windows: [(String, AlignmentWindow?)],
                    fallbackContig: String,
                    includeAlternatives: Bool) -> [MultimapContent.MultimapRow] {
    var built: [MultimapContent.MultimapRow] = []

    for name in names {
        var entries: [MultimapContent.MultimapRow.Entry] = []
        let hash = NameHash.of(name)

        for request in requests {
            guard let reader = try? BamReader(path: request.path, indexPath: request.indexPath,
                                              threads: 2, referenceFasta: request.reference)
            else { continue }

            var positions: [(String, Int)] = []
            if let index = request.index {
                for candidate in index.candidates(for: hash) {
                    if let contig = reader.referenceName(candidate.tid) {
                        positions.append((contig, Int(candidate.position)))
                    }
                }
            } else if let window = windows.first(where: { $0.0 == request.name })?.1 {
                for i in 0..<window.count where window.nameHash[i] == hash {
                    positions.append((fallbackContig, Int(window.start[i])))
                }
            }

            for (contig, position) in positions {
                guard let detail = try? reader.detail(contig: contig, position: position,
                                                      nameHash: hash) else { continue }
                let kind = detail.flagDescriptions.contains("supplementary") ? "supplementary"
                         : detail.flagDescriptions.contains("secondary") ? "secondary"
                         : "primary"
                entries.append(MultimapContent.MultimapRow.Entry(
                    source: request.name, contig: detail.contig, position: detail.position + 1,
                    mappingQuality: detail.mappingQuality, cigar: detail.cigar,
                    isReverse: detail.isReverse, kind: kind,
                    editDistance: detail.tags.first { $0.0 == "NM" }.flatMap { Int($0.1) }))

                if includeAlternatives {
                    for alternative in detail.alternativeAlignments {
                        entries.append(MultimapContent.MultimapRow.Entry(
                            source: request.name, contig: alternative.contig,
                            position: alternative.position, mappingQuality: -1,
                            cigar: alternative.cigar, isReverse: alternative.isReverse,
                            kind: "XA", editDistance: alternative.editDistance))
                    }
                }
            }
        }

        if !entries.isEmpty {
            built.append(MultimapContent.MultimapRow(readName: name, entries: entries))
        }
    }
    return built
}

// MARK: - Homology

/// Microhomology at the junctions a split read crosses.
struct HomologyContent: View {
    @Perception.Bindable var model: BrowserModel
    var compact = false
    @State private var window = 40
    @State private var results: [HomologyResult] = []
    @State private var message = ""

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Window").panelNote()
                Stepper("\(window) bp", value: $window, in: 10...200, step: 10)
                    .uiControlSize(.small).fixedSize()
                Spacer()
                Button("Analyse") { analyse() }.uiControlSize(.small)
            }
            .padding(.horizontal, compact ? 8 : 14).padding(.vertical, 6)
            if !message.isEmpty {
                Text(message).panelNote(size: 9)
                    .padding(.horizontal, compact ? 8 : 14).padding(.bottom, 4)
            }
            Divider().overlay(Theme.swiftUIGrid)
            if results.isEmpty {
                Text(model.selectedRead == nil
                     ? "Select a read with a supplementary alignment, then press Analyse."
                     : "No junctions found. This read has no supplementary alignment.")
                    .panelNote(size: 11)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(14)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                            junctionBlock(result)
                        }
                    }
                    .padding(compact ? 8 : 14)
                }
            }
        }
        .onChangeOf(model.selectedRead?.name) { _, _ in
            if compact, model.selectedRead != nil { analyse() }
        }
    }

    private func junctionBlock(_ result: HomologyResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(result.leftLocus)  to  \(result.rightLocus)")
                    .font(.ui(size: 11, weight: .semibold, design: .monospaced))
                Spacer()
                Text(result.summary)
                    .font(.ui(size: 10))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(result.homologyLength > 0
                                ? Theme.swiftUIWarning.opacity(0.25) : Theme.swiftUIGrid,
                                in: Capsule())
            }

            if result.homologyLength > 0 {
                HStack(spacing: 6) {
                    Text("Shared").panelNote(size: 9)
                    Text(result.homologySequence)
                        .font(.ui(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.swiftUIWarning)
                        .textSelection(.enabled)
                    CopyButton(value: result.homologySequence, label: "Copy homology")
                }
            }

            contextLine("Left", result.leftContext, result.leftHomologyOffset, result.homologyLength)
            contextLine("Right", result.rightContext, result.rightHomologyOffset, result.homologyLength)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.swiftUIPanel, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.swiftUIGrid, lineWidth: 1))
    }

    /// Reference either side, with the junction marked and the shared run tinted.
    private func contextLine(_ label: String, _ context: String,
                             _ offset: Int, _ length: Int) -> some View {
        let characters = Array(context)
        return VStack(alignment: .leading, spacing: 1) {
            Text(label).panelNote(size: 9)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Array(characters.enumerated()), id: \.offset) { index, character in
                        Text(String(character))
                            .font(.ui(size: 10, design: .monospaced))
                            .foregroundStyle(index < offset ? Theme.swiftUIDim : Theme.swiftUIText)
                            .background(index >= offset && index < offset + length
                                        ? Theme.swiftUIWarning.opacity(0.35) : .clear)
                            .overlay(alignment: .leading) {
                                if index == offset {
                                    Rectangle().fill(Theme.swiftUISelection).frame(width: 1)
                                }
                            }
                    }
                }
            }
        }
    }

    private func analyse() {
        guard let read = model.selectedRead else {
            message = "No read selected"
            return
        }
        guard let reference = model.reference else {
            message = "No reference loaded"
            return
        }

        let junctions = Homology.junctions(from: read)
        guard !junctions.isEmpty else {
            results = []
            message = "This read has no supplementary alignment, so it crosses no junction."
            return
        }

        results = junctions.compactMap { junction in
            Homology.analyse(reference: reference,
                             leftContig: junction.leftContig, leftEnd: junction.leftEnd,
                             leftIsReverse: junction.leftIsReverse,
                             rightContig: junction.rightContig, rightStart: junction.rightStart,
                             rightIsReverse: junction.rightIsReverse,
                             window: window)
        }
        message = "\(results.count) junction(s), window \(window) bp"
    }
}

/// The multimap view as an analysis window, for when it should float free of

/// The same view docked on the right, where it sits beside the pileup it is
/// describing. Clicking a placement there can then ghost it into the canvas.
struct MultimapPanel: View {
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Multimap") {
            MultimapContent(model: model, compact: true)
        }
    }
}


/// Homology beside the pileup, where the junction it describes is on screen.
struct HomologyPanel: View {
    @Perception.Bindable var model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Homology") {
            HomologyContent(model: model, compact: true)
        }
    }
}
