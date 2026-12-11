import AppKit
import SwiftUI
import Perception
import GBCore

@MainActor @Perceptible
final class UnmappedMateStack {
    struct Entry: Identifiable {
        let id: String
        let read: ReadDetail
        let source: String
        var offset = 0
        var reverse = false
        var sequence: String { reverse ? Homology.reverseComplement(read.sequence) : read.sequence }

    }
    var entries: [Entry] = []
    private(set) var isLoading = false
    private(set) var status = "Select mapped reads, or bring some into view, then collect their unmapped mates."

    /// The most reads one collection looks for the mates of, as many as
    /// Realign's batch takes: each is its record read again, then its mate.
    static let pickLimit = 2_000
    /// The entries drawn, each a row of controls and a line of bases. Copy
    /// All as FASTA takes every one.
    static let shownLimit = 300

    /// A read to look for the mate of, by its record's place, name and flags.
    struct Pick: Sendable {
        let contig: String
        let position: Int
        let hash: UInt64
        /// Nil for a read selected with its mate, found by place and name.
        let flag: UInt16?
    }

    /// One BAM's part: the reads picked in it, or the views to pick them in,
    /// which is left to the lookups, off the main actor.
    private struct Request: Sendable {
        let id: UUID
        let name: String
        let key: ReaderPool.Key
        var picks: [Pick] = []
        var views: [(Locus, AlignmentWindow)] = []
    }

    /// Every mate collected, as samtools fasta writes it.
    var fasta: String { entries.map(\.read.fasta).joined() }

    func clear() {
        entries.removeAll()
        status = "Stack cleared."
    }

    func move(_ id: String, offset: Int, to destination: Int) {
        guard let current = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[current].offset = offset
        let target = min(entries.count - 1, max(0, destination))
        guard target != current else { return }
        entries.insert(entries.remove(at: current), at: target)
    }

    func reverseComplement(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].reverse.toggle()
    }

    func collect(from model: BrowserModel) {
        guard !isLoading else { return }
        let selection = model.selectedNames.filter { !$0.isNaming && !$0.name.isEmpty }
        guard !selection.isEmpty else { status = "Select mapped reads first."; return }
        // Capture source identity and reader settings before leaving the UI.
        let requests = model.sources.compactMap { source -> Request? in
            let picks = selection.filter { entry in
                entry.sourceID.map { $0 == source.id } ?? (entry.source.isEmpty || entry.source == source.name)
            }.compactMap { entry -> Pick? in
                // A selected read keeps where it was clicked only as the text of its locus.
                guard let colon = entry.locus.lastIndex(of: ":"),
                      let position = Int(entry.locus[entry.locus.index(after: colon)...].replacingOccurrences(of: ",", with: ""))
                else { return nil }
                return Pick(contig: String(entry.locus[..<colon]), position: position - 1, hash: entry.hash,
                            flag: entry.record?.flag)
            }
            return picks.isEmpty ? nil
                : Request(id: source.id, name: source.name, key: model.readerKey(for: source), picks: picks)
        }
        collect(requests, none: "None of the selected reads is in an open BAM.")
    }

    /// The mates of the reads in view whose mate did not map, in every BAM
    /// and both halves of a split view.
    func collectInView(from model: BrowserModel) {
        guard !isLoading else { return }
        let requests = model.sources.map { source -> Request in
            var views: [(Locus, AlignmentWindow)] = []
            if let window = source.window { views.append((model.renderedLocus, window)) }
            if let view = model.compareRenderedLocus, let window = source.compareWindow { views.append((view, window)) }
            return Request(id: source.id, name: source.name, key: model.readerKey(for: source), views: views)
        }
        collect(requests, none: "No read in view has a mate that did not map.")
    }

    /// Reads each BAM's picks again and looks for their mates, the first
    /// `pickLimit` of them, off the main actor. A read not found again is
    /// counted and passed over: one used to lose its BAM every other mate.
    private func collect(_ requests: [Request], none: String) {
        isLoading = true
        status = "Collecting unmapped mates…"
        let limit = Self.pickLimit
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                let picked = requests.map { request -> (request: Request, picks: [Pick]) in
                    // A record in both halves of a split view is taken once.
                    var seen = Set<AlignmentWindow.RecordKey>()
                    let inView: [Pick] = request.views.flatMap { view, window in
                        window.recordsWithUnmappedMates(overlapping: view).filter { seen.insert($0).inserted }.map {
                            Pick(contig: view.contig, position: Int($0.position), hash: $0.nameHash, flag: $0.flag)
                        }
                    }
                    return (request, request.picks + inView)
                }
                var entries: [Entry] = [], failures: [String] = []
                var expected = 0, missed = 0, stoppedShort = false
                var room = limit
                for (request, picks) in picked where room > 0 && !picks.isEmpty {
                    let taken = picks.prefix(room)
                    room -= taken.count
                    do {
                        let (found, wanted) = try ReaderPool.shared.withReader(request.key) { reader in
                            var reads: [ReadDetail] = []
                            for pick in taken {
                                guard let read = try? reader.detail(contig: pick.contig, position: pick.position,
                                                                    nameHash: pick.hash, flag: pick.flag) else {
                                    missed += 1
                                    continue
                                }
                                reads.append(read)
                            }
                            return (try reader.unmappedMates(of: reads), reads.filter { $0.flag & 8 != 0 }.count)
                        }
                        expected += wanted
                        stoppedShort = stoppedShort || found.stoppedShort
                        entries += found.mates.map {
                            Entry(id: "\(request.id)|\($0.name)|\($0.flag)", read: $0, source: request.name)
                        }
                    } catch { failures.append("\(request.name): \(error)") }
                }
                return (entries: entries, picked: picked.reduce(0) { $0 + $1.picks.count }, expected: expected,
                        missed: missed, stoppedShort: stoppedShort, failures: failures)
            }.value
            self.entries = result.entries
            self.isLoading = false
            guard result.picked > 0 else {
                self.status = none
                return
            }
            var said = "\(result.entries.count) unmapped mates collected, \(result.expected) expected."
            if result.picked > limit {
                said += " Only the first \(grouped(limit)) of \(grouped(result.picked)) reads were looked up."
            }
            if result.missed > 0 { said += " \(counted(result.missed, "read")) not found again." }
            if result.stoppedShort {
                said += " The rest are not among the first \(grouped(BamReader.unplacedSearchLimit)) unplaced reads."
            }
            self.status = said + (result.failures.isEmpty ? "" : " " + result.failures.joined(separator: "; "))
        }
    }
}

/// A separate workspace for arranging reads without genomic coordinates.
struct UnmappedMatesPanel: View {
    @Perception.Bindable var model: BrowserModel
    @Perception.Bindable var stack: UnmappedMateStack

    private var labelWidth: CGFloat { 190 * Theme.uiScale }
    private var cellWidth: CGFloat { 16 * Theme.uiScale }
    private var rowHeight: CGFloat { 25 * Theme.uiScale }
    private var rulerHeight: CGFloat { 34 * Theme.uiScale }

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Button("Collect from Selection") { stack.collect(from: model) }
                    .disabled(model.selectedNames.isEmpty || stack.isLoading)
                Button("Collect Everything in View") { stack.collectInView(from: model) }
                    .help("Collect unmapped mates for reads in the current view")
                    .disabled(stack.isLoading)
                CopyButton(label: "Copy every collected mate as FASTA", title: "Copy All as FASTA") { stack.fasta }
                    .disabled(stack.entries.isEmpty || stack.isLoading)
                Button("Clear") { stack.clear() }
                    .disabled(stack.entries.isEmpty || stack.isLoading)
                if stack.isLoading { ThinkingOrb(state: .searching, size: 14) }
                Spacer()
                Text(stack.status).panelNote().cutShort(lines: 2).namesASample()
                    .textSelection(.enabled)
            }
            Text("Drag a read horizontally to change its relative position, or vertically to reorder it. Right-click a read to reverse-complement it.")
                .panelNote(size: 11)
            if stack.entries.isEmpty && !stack.isLoading {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.left.arrow.right").font(.ui(size: 28)).foregroundStyle(Theme.swiftUIDim)
                    Text("No unmapped mates yet").font(.ui(size: 14, weight: .medium))
                    Text("Collect mates from the current selection or view to arrange their sequences here.")
                        .panelNote(size: 11)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Spacer()
            } else {
                let shown = Array(stack.entries.prefix(UnmappedMateStack.shownLimit))
                let minimum = (shown.map(\.offset).min() ?? 0) - 3
                let maximum = (shown.map { $0.offset + $0.sequence.count }.max() ?? 0) + 3
                let count = max(1, maximum - minimum + 1)
                // Read here, in the body: read in a row, built after it, a
                // change of base colours never reached the rows on macOS 13.
                let colours = model.readColours
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ruler(minimum: minimum, count: count)
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                                UnmappedSequenceRow(entry: entry, index: index, minimum: minimum, count: count,
                                    labelWidth: labelWidth, cellWidth: cellWidth, rowHeight: rowHeight,
                                    colours: colours,
                                    onMove: { offset, row in stack.move(entry.id, offset: offset, to: row) },
                                    onReverse: { stack.reverseComplement(entry.id) })
                            }
                        }
                    }
                }
                .background(Color(nsColor: Theme.background))
                .overlay(alignment: .topLeading) {
                    if stack.entries.count > UnmappedMateStack.shownLimit {
                        Text("Showing first \(UnmappedMateStack.shownLimit) of \(grouped(stack.entries.count))")
                            .font(.ui(size: 10)).padding(5).background(.regularMaterial)
                    }
                }
            }
        }
        .padding(14)
        .frame(minWidth: 720 * Theme.uiScale, minHeight: 380 * Theme.uiScale)
        .background(Color(nsColor: Theme.background))
    }

    private func ruler(minimum: Int, count: Int) -> some View {
        Canvas { context, _ in
            let width = labelWidth + CGFloat(count) * cellWidth
            context.fill(Path(CGRect(x: 0, y: 0, width: width, height: rulerHeight)),
                         with: .color(Theme.swiftUIPanel))
            let strideValue = count <= 60 ? 1 : 5
            for relative in 0..<count {
                let position = minimum + relative
                let x = labelWidth + CGFloat(relative) * cellWidth + cellWidth / 2
                var tick = Path(); tick.move(to: CGPoint(x: x, y: rulerHeight - 8)); tick.addLine(to: CGPoint(x: x, y: rulerHeight))
                context.stroke(tick, with: .color(Theme.swiftUIDim.opacity(0.45)), lineWidth: 1)
                if position % strideValue == 0 {
                    let ink = position == 0 ? Theme.selection : Theme.dimText
                    let text = Text("\(position)").font(.ui(size: 9, design: .monospaced)).foregroundColor(Color(nsColor: ink))
                    context.draw(text, at: CGPoint(x: x, y: 10))
                }
            }
            context.draw(Text("Read · relative base position").font(.ui(size: 10, weight: .medium)),
                         at: CGPoint(x: labelWidth / 2, y: rulerHeight / 2))
        }
        .frame(width: labelWidth + CGFloat(count) * cellWidth, height: rulerHeight)
    }
}

private struct UnmappedSequenceRow: View {
    let entry: UnmappedMateStack.Entry
    let index: Int
    let minimum: Int
    let count: Int
    let labelWidth: CGFloat
    let cellWidth: CGFloat
    let rowHeight: CGFloat
    let colours: ReadColourSettings
    let onMove: (Int, Int) -> Void
    let onReverse: () -> Void
    @State private var start: (offset: Int, index: Int)?

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
            HStack(spacing: 0) {
                Text(entry.read.name + " · " + entry.source)
                    .font(.ui(size: 10, design: .monospaced)).cutShort(.middle).namesASample()
                    .frame(width: labelWidth, alignment: .leading).padding(.horizontal, 5)
                Canvas { context, _ in
                    if index.isMultiple(of: 2) {
                        context.fill(Path(CGRect(x: 0, y: 0, width: CGFloat(count) * cellWidth, height: rowHeight)),
                                      with: .color(Theme.swiftUIGrid.opacity(0.25)))
                    }
                    for (baseIndex, base) in entry.sequence.enumerated() {
                        let x = CGFloat(entry.offset - minimum + baseIndex) * cellWidth
                        let text = Text(String(base)).font(.ui(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(Color(nsColor: colours.base(base.asciiValue ?? 78)))
                        context.draw(text, at: CGPoint(x: x + cellWidth / 2, y: rowHeight / 2))
                    }
                    if minimum <= 0 && minimum + count > 0 {
                        let x = CGFloat(-minimum) * cellWidth + cellWidth / 2
                        var anchor = Path()
                        anchor.move(to: CGPoint(x: x, y: 0))
                        anchor.addLine(to: CGPoint(x: x, y: rowHeight))
                        context.stroke(anchor, with: .color(Theme.swiftUISelection.opacity(0.24)), lineWidth: 1)
                    }
                }
                .frame(width: CGFloat(count) * cellWidth, height: rowHeight)
            }
            .frame(height: rowHeight)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { value in
                    if start == nil { start = (entry.offset, index) }
                    guard let start else { return }
                    let movedBases = Int((value.translation.width / cellWidth).rounded())
                    let movedRows = Int((value.translation.height / rowHeight).rounded())
                    onMove(start.offset + movedBases, start.index + movedRows)
                }
                .onEnded { _ in start = nil })
            .contextMenu {
                Button(entry.reverse ? "Use stored orientation" : "Reverse complement", action: onReverse)
                Button("Reset horizontal position") { onMove(0, index) }
                Divider()
                // A row drags, so its name and bases copy from here, not by
                // selecting them.
                Button("Copy Sequence") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.sequence, forType: .string)
                }
                Button("Copy Read Name") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.read.name, forType: .string)
                }
            }
            .help("Drag to arrange this sequence. Right-click for orientation options.")
    }
}

@MainActor
enum UnmappedMatesWindow {
    private static var windows: [ObjectIdentifier: NSWindow] = [:]
    private static let closer = Closer()

    private final class Closer: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            guard let closed = notification.object as? NSWindow else { return }
            windows = windows.filter { $0.value !== closed }
        }
    }

    static func open(model: BrowserModel) {
        let key = ObjectIdentifier(model.unmappedStack)
        if let window = windows[key], window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Unmapped Mates"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: UnmappedMatesPanel(model: model, stack: model.unmappedStack))
        window.center()
        window.delegate = closer
        windows[key] = window
        window.makeKeyAndOrderFront(nil)
    }
}

/// Copies a mate that did not map, its bases as sequenced, 5′ to 3′, with a
/// menu beside it for the other ways they are wanted; until its record is
/// read, disabled, saying why.
struct MateSequenceCopy: View {
    let lookup: BrowserModel.MateLookup?
    @State private var copied = false

    private var mate: ReadDetail? {
        if case .found(let mate) = lookup { return mate }
        return nil
    }

    /// Why there is nothing to copy, yet or at all.
    private var unavailable: String {
        if case .missing(let why) = lookup { return why }
        return "Looking for the mate"
    }

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        HStack(spacing: 4) {
            CopyButton(value: mate?.sequenced ?? "",
                       label: mate == nil ? unavailable : "Copy the mate's bases as sequenced, 5′ to 3′",
                       title: "Copy Mate Sequence")
            Menu {
                Button("Sequence as Sequenced") { copy(mate?.sequenced) }
                Button("Sequence as Stored") { copy(mate?.sequence) }
                Button("FASTA") { copy(mate?.fasta) }
                Button("FASTQ") { copy(mate?.fastq) }
                    .disabled(mate?.fastq == nil)
            } label: {
                Image(systemName: copied ? "checkmark" : "chevron.down")
                    .font(.ui(size: 9, weight: .semibold))
                    .foregroundStyle(copied ? Theme.swiftUIHealthy : Theme.swiftUIDim)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Copy the mate's bases as stored, or as FASTA or FASTQ")
        }
        .disabled(mate == nil)
    }

    private func copy(_ text: String?) {
        guard let text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}
