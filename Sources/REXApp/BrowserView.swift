import SwiftUI
import AppKit
import GBCore
import Perception

/// Right hand panels, reached from the icon rail.
/// In the rail's order: Filter first after the read, since it shapes what
/// every other panel shows, then Display, how the reads look.
enum SidePanel: String, CaseIterable, Identifiable {
    case read, filter, display, trace, multimap, homology, fusions, structural, tracks, coverage, selection, library
    case aggregate, export, problems, settings

    var id: String { rawValue }

    /// Taken out of the app for now, Multimap and Homology on 2026-09-30,
    /// Aggregate on 2026-10-01 and Trace on 2026-10-09, with their code kept
    /// for when they come back. FUNCTIONAL_SPEC.md has the note.
    static let parked: Set<SidePanel> = [.multimap, .homology, .aggregate, .trace]

    /// What the rail shows for a panel: three letters for most, a glyph of a
    /// read under the lens for the read, and the usual symbol for problems
    /// and settings.
    enum Icon {
        case letters(String)
        case glyph
        case symbol(String)
    }

    var icon: Icon {
        switch self {
        case .trace: .letters("TRC")
        case .homology: .letters("µH")
        case .fusions: .letters("FUS")
        case .structural: .letters("SVs")
        case .tracks: .letters("BED")
        case .coverage: .letters("COV")
        case .selection: .letters("SEL")
        case .filter: .letters("FIL")
        case .display: .letters("DIS")
        case .library: .letters("RAL")
        case .export: .letters("EXP")
        case .read, .multimap, .aggregate: .glyph
        case .problems: .symbol("exclamationmark.triangle")
        case .settings: .symbol("gearshape")
        }
    }

    var title: String {
        switch self {
        case .read: "Read"
        case .trace: "Trace"
        case .multimap: "Multimap"
        case .homology: "Homology"
        case .fusions: "Fusions"
        case .structural: "Structural variants"
        case .tracks: "Tracks"
        case .coverage: "Coverage"
        case .selection: "Selection"
        case .filter: "Filter"
        case .display: "Display"
        case .library: "Realign"
        case .aggregate: "Aggregate"
        case .export: "Export"
        case .problems: "Problems"
        case .settings: "Settings"
        }
    }
}

/// Hosts the tab strip and whichever tab is showing.
struct WorkspaceView: View {
    @Perception.Bindable var workspace: Workspace

    init(workspace: Workspace) {
        self.workspace = workspace
        Workspace.shared = workspace
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(spacing: 0) {
            if workspace.tabs.count > 1 {
                FirstClickTabs(workspace: workspace)
                Divider().overlay(Theme.swiftUIGrid)
            }
            BrowserView(model: workspace.active, workspace: workspace)
                .id(workspace.activeIndex)
            TerminalPane(terminal: TerminalPanel.shared)
        }
        // Theme.mode is a plain static, so SwiftUI has no way to know it
        // changed. Keying the tree on the mode forces a rebuild, which is what
        // makes the panels follow the toggle rather than keeping the colours
        // they were first drawn with.
        .id("\(workspace.active.settings.themeMode.rawValue)-\(workspace.active.settings.coordinateBase.rawValue)"
            + "-\(PreferencesStore.shared.preferences.interfaceSize.rawValue)")
        .background(Theme.swiftUIBackground)
        .preferredColorScheme(workspace.active.settings.themeMode.colorScheme)
        // Once the window is up, the first time REX starts here.
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            Onboarding.showOnFirstLaunch(model: workspace.active)
        }
    }
}

/// The tab strip in a view of its own that takes the first click: a click
/// on a tab while REX's window was not in front, as after the Colors window,
/// a gene's card or another app, only brought the window forward, so the tab
/// seemed not to answer.
private struct FirstClickTabs: NSViewRepresentable {
    let workspace: Workspace
    func makeNSView(context: Context) -> ClickThroughHost<TabStrip> {
        ClickThroughHost(rootView: TabStrip(workspace: workspace))
    }
    func updateNSView(_ view: ClickThroughHost<TabStrip>, context: Context) {
        view.rootView = TabStrip(workspace: workspace)
    }
    /// As tall as its tabs, however much room the stack offers.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ClickThroughHost<TabStrip>, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.fittingSize.width, height: nsView.fittingSize.height)
    }
}

private struct TabStrip: View {
    @Perception.Bindable var workspace: Workspace

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(workspace.tabs.map(ObjectIdentifier.init), id: \.self) { id in
                    WithPerceptionTracking {
                        if let index = workspace.tabs.firstIndex(where: { ObjectIdentifier($0) == id }) {
                            tab(at: index)
                        }
                    }
                }

                Button { workspace.addTab(duplicating: workspace.active) } label: {
                    Image(systemName: "plus").font(.ui(size: 10))
                        .padding(.horizontal, 9).padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.swiftUIDim)
                .disabled(!workspace.canAddTab)
                // It opens no BAM: reopening a large one unasked was a long wait.
                .help(workspace.canAddTab ? "New tab, with this one's view settings but no BAM open" + KeyCommand.hint("newTab")
                                          : "Nine tabs at most, one for each of ⌥1 to ⌥9")

                Spacer()
            }
        }
        .background(Theme.swiftUIPanel)
    }

    @ViewBuilder private func tab(at index: Int) -> some View {
        let tab = workspace.tabs[index]
        let isActive = index == workspace.activeIndex
        Button { if let at = workspace.index(of: tab) { workspace.activeIndex = at } } label: {
            HStack(spacing: 6) {
                // Its number, which ⌥ and the number goes to.
                Text("\(index + 1)")
                    .font(.ui(size: 9, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(isActive ? Theme.swiftUIChipText : Theme.swiftUIDim)
                    .frame(width: 15 * Theme.uiScale, height: 15 * Theme.uiScale)
                    .background(isActive ? Theme.swiftUIChipFill : Theme.swiftUIGrid.opacity(0.5),
                                in: RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(isActive ? Theme.swiftUIChipEdge : Theme.swiftUIGrid))
                VStack(alignment: .leading, spacing: 0) {
                    // A BAM's name, where a tab says one, can name a
                    // sample, so a screenshot covers it, as the toolbar's.
                    Text(workspace.title(for: index))
                        .font(.ui(size: 11, weight: isActive ? .semibold : .regular,
                                      design: .monospaced))
                        .foregroundStyle(Theme.swiftUIText)
                        .modifier(SampleNameIf(workspace.titleIsAName(for: index)))
                    Text(workspace.subtitle(for: index))
                        .panelNote(size: 9)
                        .lineLimit(1).truncationMode(.middle)
                        .modifier(SampleNameIf(!tab.sources.isEmpty))
                }
                if workspace.tabs.count > 1 {
                    Button { Task { @MainActor in workspace.close(tab) } } label: {
                        Image(systemName: "xmark").font(.ui(size: 8))
                            .accessibilityLabel("Close the tab")
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                    .help("Close the tab")
                    .tourTarget("closeTab:\(index + 1)")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: 220 * Theme.uiScale, alignment: .leading)
            .background(isActive ? Theme.swiftUIBackground : Theme.swiftUIPanel)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isActive ? Theme.swiftUIChipText : .clear)
                    .frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Tab \(index + 1) (⌥\(index + 1))")
        .tourTarget("tab:\(index + 1)")
        // A tab's own menu, as a browser's tabs have.
        .contextMenu {
            Button("New Tab") { workspace.addTab(duplicating: tab) }
                .disabled(!workspace.canAddTab)
            Divider()
            Button("Close Tab") { workspace.close(tab) }
                .disabled(workspace.tabs.count < 2)
            Button("Close Other Tabs") { if let at = workspace.index(of: tab) { workspace.closeTabs(except: at) } }
                .disabled(workspace.tabs.count < 2)
        }
    }
}

struct BrowserView: View {
    @Perception.Bindable var model: BrowserModel
    var workspace: Workspace?
    private var panel: SidePanel? {
        get { model.openPanel }
        nonmutating set { model.openPanel = newValue }
    }
    @State private var showOpenURL = false
    @State private var showReferenceURL = false
    @State private var showSlice = false
    @State private var showLocations = false
    @State private var shown = ShownHeights()
    /// The rail's panel under the pointer, named beside it at once.
    @State private var railHover: IconRail.Hover?
    /// Files dragged over the window, for it to say it takes them.
    @State private var dropTargeted = false
    /// REX Native only: its engine takes every core rather than its share.
    @AppStorage("NativeMaximumPerformance") private var everyCore = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(spacing: 0) {
            Toolbar(model: model) { panel = .problems }
            Divider().overlay(Theme.swiftUIGrid)
            ProblemBanner(model: model) { panel = .problems }

            // The rail and its panels beside the empty window too: Settings and
            // Problems were out of reach until a BAM opened, so a reference or
            // a resource folder could not be set first.
            HStack(spacing: 0) {
                if !model.showsTracks {
                    emptyState
                } else {
                    tracks
                        .overlay(alignment: .top) {
                            // Another BAM joining the ones on screen.
                            if let opening = model.opening.first {
                                OpeningStatus(opening: opening)
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(Theme.swiftUIPanel.opacity(0.95),
                                                in: RoundedRectangle(cornerRadius: 8))
                                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                                    .padding(.top, 28)
                            }
                        }
                }
                if let panel = shownPanel {
                    PanelDivider(width: $model.panelWidth).tourTarget("panel:divider")
                    panelContent(panel)
                        .frame(width: model.panelWidth)
                }
                RailDivider(width: $model.railWidth)
                IconRail(active: $model.openPanel,
                         badge: model.selectedNames.count,
                         problemCount: model.diagnostics.failureCount,
                         unavailable: unavailablePanels,
                         width: $model.railWidth,
                         hovering: { railHover = $0 })
                    .frame(width: model.railWidth)
            }
            .coordinateSpace(name: IconRail.space)
            // Over what is beside the rail, where the rail's own scroller cut
            // it off, and only while the rail shows no names of its own.
            .overlay(alignment: .topTrailing) {
                if let hover = railHover, model.railWidth < IconRail.labelThreshold {
                    Text(hover.title)
                        .font(.ui(size: 11, weight: .medium))
                        .foregroundStyle(Theme.swiftUIText)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Theme.swiftUIPanel, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.swiftUIGrid, lineWidth: 1))
                        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                        .offset(x: -(model.railWidth + 4), y: hover.middle - 11)
                        .allowsHitTesting(false)
                }
            }

            LogDrawer(log: model.log)
            Divider().overlay(Theme.swiftUIGrid)
            statusBar
        }
        .background(Theme.swiftUIBackground)
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            // A tour runs while someone else is using the machine, so it does
            // not take focus away from them.
            if !Tour.isActive { NSApp.activate(ignoringOtherApps: true) }
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
            openPendingFiles()
            model.updateInsertionColumns()
            Tour.startOnce(model: model)
        }
        .onChangeOf(model.settings.expandsInsertions) { _, _ in
            model.clearInsertionChoices()
            model.updateInsertionColumns()
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexClearSelection)) { _ in model.clearSelection() }
        .onReceive(NotificationCenter.default.publisher(for: .rexShowPanel)) { note in
            let wanted = note.object as? SidePanel
            if let wanted, SidePanel.parked.contains(wanted) { return }
            panel = wanted
        }
        // A click on a read shows it, whatever panel was open, and the read
        // pane goes when there is no read, rather than standing empty.
        .onChangeOf(model.inspections) { _, _ in
            if model.selectedRead != nil { panel = .read }
        }
        .onChangeOf(model.selectedRead == nil) { _, none in
            if none, panel == .read { panel = nil }
        }
        .sheet(isPresented: $showOpenURL) {
            OpenURLSheet(model: model) { showOpenURL = false }
        }
        .sheet(isPresented: $showReferenceURL) {
            ReferenceURLSheet(model: model) { showReferenceURL = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexLoadGenomeURL)) { _ in
            showReferenceURL = true
        }
        .sheet(isPresented: $showSlice) {
            SliceSheet(model: model) { showSlice = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexSlice)) { _ in
            showSlice = true
        }
        .sheet(isPresented: $showLocations) {
            LocationsSheet(model: model) { showLocations = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexOpenURL)) { _ in
            showOpenURL = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexLocations)) { _ in
            showLocations = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexLoadGenome)) { _ in
            chooseReference()
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexOpenFiles)) { _ in
            openAlignmentPanel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexOpenTrack)) { _ in
            openTrackPanel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexOpenPending)) { _ in
            openPendingFiles()
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    // A VCF, Isofox's fusions or any table, as the
                    // command line opens them: a table dropped did nothing.
                    Task { @MainActor in openFile(url.path) }
                }
            }
            return true
        }
        // While files are dragged over, the window shows it takes them.
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.swiftUIChipEdge, lineWidth: 3)
                    .background(Theme.swiftUIChipFill.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The pane to lay out: never the read pane with no read to show.
    private var shownPanel: SidePanel? {
        guard let panel, unavailablePanels[panel] == nil else { return nil }
        return panel
    }

    /// Panels with nothing to show yet, and what would give them something:
    /// with no BAM open, all but Settings, Problems and Tracks, where a BED
    /// opens without one, and the SV panel once a VCF is open.
    private var unavailablePanels: [SidePanel: String] { model.unavailablePanels }

    @ViewBuilder
    private func panelContent(_ panel: SidePanel) -> some View {
        switch panel {
        case .read:
            if let read = model.selectedRead {
                let sourceId = model.selectedReadSource
                let sourceName = sourceId.flatMap(model.source).map(model.shownName)
                let point = model.selectedReadPoint
                ReadInspector(read: read, sourceName: sourceName, sourceId: sourceId,
                              onClose: { model.selectedRead = nil },
                              onPopOut: { ReadWindows.open(read, sourceName: sourceName, sourceId: sourceId,
                                                           point: point, realignment: model.realignment, model: model) },
                              point: point,
                              realignment: model.realignment,
                              model: model)
            }
        case .trace:
            TracePanel(model: model)
        case .multimap:
            MultimapPanel(model: model)
        case .homology:
            HomologyPanel(model: model)
        case .fusions:
            FusionPanel(model: model)
        case .structural:
            StructuralVariantPanel(model: model)
        case .tracks:
            TrackGeneratorPanel(model: model)
        case .coverage:
            CoveragePanel(model: model)
        case .selection:
            SelectionPanel(model: model)
        case .filter:
            FilterPanel(model: model)
        case .display:
            DisplayPanel(model: model)
        case .library:
            LibraryPanel(model: model)
        case .aggregate:
            AggregatePanel(model: model)
        case .export:
            ExportPanel(model: model)
        case .problems:
            ProblemsPanel(model: model)
        case .settings:
            SettingsPanel(model: model)
        }
    }

    // MARK: - Track stack

    /// Which half of a split canvas a track is drawing.
    enum Side { case left, right }

    /// Lays a track out once, or twice with a draggable boundary when a
    /// second locus is open. Everything below the gutter goes through here,
    /// so the two halves stay in step down the whole stack.
    @ViewBuilder
    private func split<Content: View>(@ViewBuilder _ build: @escaping (Side) -> Content)
        -> some View {
        if model.isComparing {
            GeometryReader { geometry in
                WithPerceptionTracking {
                    let leftWidth = max(120, min(geometry.size.width - 120,
                                                 geometry.size.width * model.compareSplit))
                    // The half under the pointer is the one being worked in,
                    // whose box Go to Region goes to.
                    HStack(spacing: 0) {
                        build(.left).frame(width: leftWidth)
                            .onHover { if $0 { model.activeSide = .left } }
                        CompareDivider(fraction: $model.compareSplit, total: geometry.size.width)
                        build(.right)
                            .onHover { if $0 { model.activeSide = .right } }
                    }
                }
            }
        } else {
            build(.left)
        }
    }

    private var tracks: some View {
        TrackStack {
            // Two views at most, and each is a full one: where it is, its own
            // zoom, its own place in the file. The toolbar's belong to the left.
            if model.isComparing {
                HStack(spacing: 0) {
                    Color.clear.frame(width: model.gutterWidth + 1)
                    split { side in ViewHeader(model: model, side: side) }
                }
                .frame(height: 28 * Theme.uiScale)
            }
            // The chromosome in view, its bands and the view boxed on it, as
            // IGV's bar shows it, and beside it the band at the view's centre.
            HStack(spacing: 0) {
                chromosomeName
                    .frame(width: model.gutterWidth + 1, alignment: .leading)
                split { side in
                    let shown = side == .left ? model.renderedLocus : (model.compareRenderedLocus ?? model.renderedLocus)
                    ChromosomeBarRepresentable(
                        locus: shown,
                        length: model.contigs.first { $0.name == shown.contig }?.length ?? 0,
                        bands: ChromosomeBands.bands(of: shown.contig, build: model.build?.rawValue ?? 38),
                        onGo: { from, to in model.zoomToRange(from: from, to: to, side: side) })
                        .besideScrollingRows()
                        .tourTarget(side == .left ? "chromosomeBar" : "chromosomeBar:right")
                }
            }
            .frame(height: 18 * Theme.uiScale)
            HStack(spacing: 0) {
                Color.clear.frame(width: model.gutterWidth + 1)
                split { side in
                    CentreRepresentable(locus: side == .left
                        ? model.renderedLocus
                        : (model.compareRenderedLocus ?? model.renderedLocus),
                        onZoomToRange: { from, to in model.zoomToRange(from: from, to: to, side: side) })
                        .besideScrollingRows()
                }
            }
            .frame(height: 19 * Theme.uiScale)
            HStack(spacing: 0) {
                // The gutter, then the divider beside it, which lays out one
                // point wide: exactly what every track row puts before its
                // content, so the ruler's positions sit over theirs.
                Color.clear.frame(width: model.gutterWidth + 1)
                split { side in
                    let shown = side == .left
                        ? model.renderedLocus
                        : (model.compareRenderedLocus ?? model.renderedLocus)
                    RulerRepresentable(
                        locus: shown,
                        onZoomToRange: { from, to in
                            model.zoomToRange(from: from, to: to, side: side)
                        },
                        markers: model.markers(on: shown.contig),
                        onPinMarker: { model.pinMarker(at: $0, in: shown) },
                        onRemoveMarker: { model.removeMarker(at: $0, on: shown.contig) })
                        .besideScrollingRows()
                }
            }
            .frame(height: 20 * Theme.uiScale)

            ForEach(Array(model.settings.trackOrder.enumerated()), id: \.element.id) { index, kind in
                WithPerceptionTracking {
                    boundary(before: index)
                    HStack(spacing: 0) {
                        TrackGutter(title: gutterTitle(kind),
                                    titleNamesASample: kind.sourceId != nil || kind.variantId != nil
                                        || kind.featureId != nil,
                                    path: kind.sourceId.flatMap { model.source($0)?.location },
                                    detail: gutterDetail(kind),
                                    tooltip: gutterTooltip(kind),
                                    canMoveUp: index > 0,
                                    canMoveDown: index < model.settings.trackOrder.count - 1,
                                    move: { offset in model.moveTrack(kind, by: offset) },
                                    remove: kind.sourceId != nil || kind.variantId != nil || kind.featureId != nil
                                        ? { model.removeTrack(kind, rowOnly: NSEvent.modifierFlags.contains(.option)) } : nil,
                                    removeHelp: kind.sourceId != nil ? "Close the BAM, all its rows; ⌥-click removes this row alone"
                                        : "Remove the track",
                                    strand: kind == .sequence ? $model.showReverseStrand : nil,
                                    oneLine: kind.fixedHeight != nil && model.height(of: kind) < 32)
                            .frame(width: model.gutterWidth)
                        PanelDivider(width: Binding(
                            get: { model.gutterWidth },
                            set: { model.gutterWidth = min(BrowserModel.widestGutter, max(90, $0)) }),
                            invert: true)
                        split { side in content(for: kind, side: side) }
                    }
                    // Held to its height whatever its content would like, since
                    // the stack places the next track by the height it gave.
                    .frame(height: kind.fixedHeight == nil ? nil : model.height(of: kind))
                    .frame(maxHeight: kind.fixedHeight == nil ? .infinity : nil)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        shown.heights[kind.id] = height
                    }
                    // Outermost, or the stack cannot see it.
                    .layoutValue(key: TrackRole.self,
                                 value: kind.fixedHeight == nil
                                    ? .shared(model.share(of: kind))
                                    : .fixed(model.height(of: kind)))
                }
            }
        }
    }

    /// The line between two tracks. It stays under the pointer while it is
    /// dragged, and resizes the track on the far side of it from the reads,
    /// which take up the difference. So the edge above the gene track resizes
    /// the gene track, and the reference above it slides along unchanged.
    ///
    /// The top and bottom of the stack are plain lines. They are held by the
    /// window, so dragging them moved the far edges of the tracks instead,
    /// and every track can be resized from one of its inner edges.
    @ViewBuilder
    private func boundary(before index: Int) -> some View {
        let order = model.settings.trackOrder
        if index > 0, index < order.count {
            let (upper, lower) = Self.resized(by: index, in: order)
            TrackDivider(
                begin: { resize(upper, lower) },
                reset: { model.resetHeights(upper, lower) })
                .zIndex(1)
                .tourTarget("divider:\(order[index].id)")
                .tourTarget("divider:\(index)")
        } else {
            Rectangle().fill(Theme.swiftUIGrid).frame(height: 1)
        }
    }

    /// The two tracks a boundary resizes: one above it, which grows as it
    /// moves down, and one below, which shrinks by as much. Between a fixed
    /// track and reads, those are its neighbours. Between two fixed tracks
    /// on the same side of the reads, the one beyond the boundary resizes
    /// and the nearest reads take up the difference, since the neighbour on
    /// the reads' side is often the 20 point reference, with nothing to give.
    static func resized(by index: Int, in order: [TrackKind]) -> (TrackKind, TrackKind) {
        let above = order[index - 1]
        let below = order[index]
        guard above.fixedHeight != nil, below.fixedHeight != nil else { return (above, below) }
        let readsAbove = order[..<index].last { $0.fixedHeight == nil }
        let readsBelow = order[index...].first { $0.fixedHeight == nil }
        switch (readsAbove, readsBelow) {
        case (let reads?, nil): return (reads, below)
        case (nil, let reads?): return (above, reads)
        default: return (above, below)
        }
    }

    /// Starts a drag of a boundary. What it returns takes how far the pointer
    /// has moved since and resizes both tracks, measured from their heights
    /// on screen now, so a track that reaches its limit holds there and the
    /// boundary is back under the pointer as soon as the pointer returns.
    private func resize(_ upper: TrackKind, _ lower: TrackKind) -> (CGFloat) -> Void {
        let shown = self.shown.heights
        let startUpper = shown[upper.id] ?? model.height(of: upper)
        let startLower = shown[lower.id] ?? model.height(of: lower)
        func limits(_ kind: TrackKind) -> ClosedRange<CGFloat> {
            // Reads keep a few rows; a fixed track keeps its name legible.
            kind.fixedHeight == nil ? 40...CGFloat.greatestFiniteMagnitude : 16...600
        }
        let lowest = max(limits(upper).lowerBound - startUpper, startLower - limits(lower).upperBound)
        let highest = min(limits(upper).upperBound - startUpper, startLower - limits(lower).lowerBound)
        return { [model] translation in
            let moved = lowest <= highest ? min(highest, max(lowest, translation)) : 0
            model.resize(upper, to: startUpper + moved, lower, to: startLower - moved, shown: shown)
        }
    }

    /// Default only. Track names are file names, which overflow 132 points
    /// routinely, so the gutter drags wider.
    static let gutterWidth: CGFloat = 132

    @ViewBuilder
    private func content(for kind: TrackKind, side: Side = .left) -> some View {
        // The right half draws the compare locus from its own fetch. Panning
        // and zooming stay on the left, so the compare side holds still while
        // the main view moves; it is moved with its own locus box.
        let right = side == .right
        let shownLocus = right ? (model.compareRenderedLocus ?? model.renderedLocus)
                               : model.renderedLocus
        let bases = right ? model.compareReferenceBases : model.referenceBases
        let markers = model.markers(on: shownLocus.contig)

        switch kind {
        case .coverage(let id):
            CoverageRepresentable(window: right ? model.source(id)?.compareWindow
                                               : model.source(id)?.window,
                                  viewLocus: shownLocus, reference: bases, markers: markers,
                                  showsCursorLine: model.settings.showCursorLine,
                                  showsCounts: model.settings.showsDepthCounts,
                                  insertionCutoff: model.settings.insertionCutoff,
                                  alleleShare: Double(model.settings.alleleCutoff) / 100,
                                  estimate: right ? model.source(id)?.compareEstimate : model.source(id)?.estimate,
                                  onToggleInsertion: { model.toggleInsertion(at: $0, on: shownLocus.contig) },
                                  onPan: { right ? model.panCompare(by: $0) : model.pan(by: $0) },
                                  onPinMarker: { model.pinMarker(at: $0, in: shownLocus) },
                                  onRemoveMarker: { model.removeMarker(at: $0, on: shownLocus.contig) })
                .besideScrollingRows()
        case .alignments(let id):
            AlignmentRepresentable(
                window: right ? model.source(id)?.compareWindow : model.source(id)?.window,
                viewLocus: shownLocus,
                message: model.source(id).flatMap { model.canvasMessage(for: $0, side: side) },
                isFetching: model.source(id).map { model.isFetching($0, side: side) } ?? false,
                settings: model.settings,
                reference: bases,
                onPan: { right ? model.panCompare(by: $0) : model.pan(by: $0) },
                onZoomTo: { right ? model.zoomCompare(to: $0, shift: $1, gesture: true)
                                  : model.zoom(to: $0, shift: $1, gesture: true) },
                onStopReading: { model.stopReading(side: side) },
                onZoomEnded: { model.zoomEnded(side: side) },
                onInspect: { model.inspect(sourceId: id, index: $0, side: side, point: $1) },
                onCard: { await model.cardContent(sourceId: id, index: $0, side: side) },
                selectedRecord: model.selectedRead != nil && model.selectedReadSource == id ? model.selectedReadRecord : nil,
                selectedPoint: model.selectedReadPoint,
                onHoverSelected: { model.hoverSelected($0) },
                insertionColumns: model.insertionColumns[shownLocus] ?? [],
                onInsertion: { model.chooseInsertion(at: $0, on: shownLocus.contig, width: $1) },
                onToggleSelection: { model.toggleSelection(sourceId: id, index: $0, side: side) },
                onAddToSelection: { model.toggleSelection(sourceId: id, index: $0, side: side, adding: true) },
                scrollToTopToken: model.scrollToTopToken,
                ghost: model.ghost,
                markers: markers,
                onPinMarker: { model.pinMarker(at: $0, in: shownLocus) },
                onRemoveMarker: { model.removeMarker(at: $0, on: shownLocus.contig) },
                onSortByBase: { model.sortByBase(at: $0, in: shownLocus) },
                onMate: { model.showMate(sourceId: id, index: $0, side: side, beside: $1) })
                .overlay {
                    if let source = model.source(id), model.isFetching(source, side: side),
                       model.canvasMessage(for: source, side: side) == nil {
                        LoadingReads(progress: side == .right ? source.compareLoadProgress : source.loadProgress,
                                     stop: { model.stopReading(side: side) })
                    }
                }
        case .sequence:
            SequenceRepresentable(locus: shownLocus, onPan: { right ? model.panCompare(by: $0) : model.pan(by: $0) }, bases: bases,
                                  note: model.referenceNote(for: shownLocus),
                                  isReverseStrand: model.showReverseStrand,
                                  markers: markers)
                .besideScrollingRows()
        case .genes:
            GeneTrackRepresentable(locus: shownLocus,
                                   transcripts: right ? model.compareGenesInView
                                                      : model.genesInView,
                                   markers: markers,
                                   onPan: { right ? model.panCompare(by: $0) : model.pan(by: $0) },
                                   build: model.build?.rawValue ?? 38,
                                   referenceBases: { model.referenceBases(at: $0, on: shownLocus.contig) },
                                   basesLanded: model.codonBasesLanded,
                                   reference: bases.map { ReadReference(start: shownLocus.start, bases: $0) },
                                   alleles: (right ? model.sources.first?.compareWindow : model.sources.first?.window)?.alleles,
                                   onShowGene: { model.go(toGene: $0) },
                                   onPinEnds: { model.pinEnds(of: $0) },
                                   onPinMarker: { model.pinMarker(at: $0, in: shownLocus) },
                                   onRemoveMarker: { model.removeMarker(at: $0, on: shownLocus.contig) },
                                   expandsVdj: model.vdjGenes.isEmpty ? nil : model.settings.expandsVdjGenes,
                                   onExpandVdj: { model.setExpandsVdjGenes($0) })
        case .variants(let id):
            // Found for each half's own locus: a lookup, not a fetch. The
            // held list is the first half's, and drew it in the second too.
            VariantTrackRepresentable(locus: shownLocus,
                                      variants: model.variantTrack(id)?.variants(in: shownLocus) ?? [],
                                      onSelect: { model.selectVariant($0) },
                                      selected: model.selectedVariant,
                                      onOpen: { model.openVariant($0) },
                                      onShowInPanel: { variant in
                                          model.selectVariant(variant)
                                          panel = .structural
                                      },
                                      markers: markers,
                                      onPan: { right ? model.panCompare(by: $0) : model.pan(by: $0) },
                                      onPinMarker: { model.pinMarker(at: $0, in: shownLocus) },
                                      onRemoveMarker: { model.removeMarker(at: $0, on: shownLocus.contig) })
                .besideScrollingRows()
        case .features(let id):
            // Found for each half's own locus: a lookup, not a fetch.
            FeatureTrackRepresentable(locus: shownLocus,
                                      features: model.featureTrack(id)?.features(in: shownLocus) ?? [],
                                      selected: model.selectedFeature?.track == id ? model.selectedFeature?.feature.id : nil,
                                      onSelect: { model.selectFeature($0, in: id) },
                                      onPinEnds: { model.pinEnds(of: $0) },
                                      onShowInPanel: { feature in
                                          model.selectFeature(feature, in: id)
                                          panel = .tracks
                                      },
                                      rowOf: { model.featureRow($0, in: id) },
                                      trackName: model.featureTrack(id)?.name ?? "",
                                      labelHeading: model.featureTrack(id).flatMap { track in
                                          track.layout.label.flatMap { track.table.columns.indices.contains($0)
                                              ? track.table.columns[$0] : nil }
                                      } ?? "",
                                      markers: markers,
                                      onPan: { right ? model.panCompare(by: $0) : model.pan(by: $0) },
                                      onPinMarker: { model.pinMarker(at: $0, in: shownLocus) },
                                      onRemoveMarker: { model.removeMarker(at: $0, on: shownLocus.contig) })
                .besideScrollingRows()
        }
    }

    /// Per source tracks carry the file name, one BAM or several, so which
    /// BAM a track shows is read beside it rather than at the top of the
    /// window. A screenshot blacks it out with the other names.
    private func gutterTitle(_ kind: TrackKind) -> String {
        if let id = kind.variantId {
            guard let track = model.variantTrack(id) else { return kind.title }
            return model.trackNames[track.path] ?? track.name
        }
        if let id = kind.featureId { return model.featureTrack(id)?.name ?? kind.title }
        guard let id = kind.sourceId, let source = model.source(id) else { return kind.title }
        return model.trackNames[source.path] ?? source.fileName
    }

    /// The explanation behind a terse gutter line.
    private func gutterTooltip(_ kind: TrackKind) -> String {
        guard let id = kind.sourceId, let source = model.source(id) else { return "" }
        if let changed = source.changedOnDisk {
            return "\(source.fileName) changed on disk at \(BamSource.when(changed)), written over or replaced. This track "
                + "keeps the reads it had read and reads nothing more from the file. Open the file again to read the new "
                + "one as a track of its own.\n\n\(source.location)"
        }
        let reason = source.indexState.reason
        let about = reason.isEmpty ? source.location : reason
        guard case .coverage = kind else { return about }
        // The cut-off a column takes its bases' colours from, where they show.
        return about + "\n\nA column takes its bases' colours where \(model.settings.alleleCutoff)% "
            + "or more of its calls' quality is not the reference's, as set under Display, Bases"
    }

    private func gutterDetail(_ kind: TrackKind) -> String {
        switch kind {
        case .coverage(let id):
            guard let source = model.source(id) else { return "" }
            // The bars' own scale: the tallest column in view, as IGV labels it.
            if let window = source.window { return "[0, \(window.peakCoverage(in: model.renderedLocus))]" }
            if let estimate = source.estimate, model.renderedLocus.length > BrowserModel.readSpanLimit {
                return "≈[0, \(Int(estimate.peak(in: model.renderedLocus).rounded(.up)))], from the index"
            }
            return ""
        case .alignments(let id):
            guard let source = model.source(id) else { return "" }
            guard source.changedOnDisk == nil else { return source.summary }
            return [source.summary, source.indexSummary].filter { !$0.isEmpty }.joined(separator: ", ")
        case .sequence:
            guard !model.referenceName.isEmpty else { return "not loaded" }
            // Minus, which fits beside the name on the track's one line,
            // where negative was cut to negati...
            return "V\(model.build?.rawValue ?? 38)"
                + (model.showReverseStrand ? ", minus" : "")
        case .genes:
            if model.geneCatalogLoaded {
                return model.genesInView.isEmpty ? "none here" : "\(Set(model.genesInView.map(\.gene.id)).count) in view"
            }
            return "no data, set Ensembl"
        case .variants(let id):
            let shown = model.variantsInView[id]?.count ?? 0
            return "\(shown) in view"
        case .features(let id):
            return "\(model.featureTrack(id)?.features(in: model.renderedLocus).count ?? 0) in view"
        }
    }

    // MARK: - Chrome

    /// The chromosome in view and the band at its centre, as chr17 p13.1,
    /// beside the chromosome bar.
    private var chromosomeName: some View {
        let shown = model.renderedLocus
        let bands = ChromosomeBands.bands(of: shown.contig, build: model.build?.rawValue ?? 38)
        let band = Cytobands.band(at: shown.centre, in: bands)
        return Text(shown.contig + (band.map { " " + $0.name } ?? ""))
            .panelNote(size: 9, design: .monospaced)
            .lineLimit(1)
            .textSelection(.enabled)
            .padding(.horizontal, 7)
            .help("The chromosome in view and the band at its centre; the bar beside it shows where the view is, "
                  + "boxed in red. A click on the bar goes there, a drag across it zooms to what it crossed.")
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            WelcomeCard(model: model, workspace: workspace, dropTargeted: dropTargeted)
            if model.opening.isEmpty {
                ReferenceCard(model: model)
                    .padding(.top, 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.swiftUIBackground)
        .onAppear { model.lookForReference(forgettingLastSearch: true) }
    }

    /// Opens anything named on the command line, so REX can be launched
    /// straight into a view.
    private func openPendingFiles() {
        let files = AppDelegate.pendingFiles
        guard !files.isEmpty else { return }
        AppDelegate.pendingFiles = []
        files.forEach(openFile)
    }

    /// Opens BAMs and CRAMs chosen from a panel that lists no other file, and
    /// greys out one with no index beside it, which could show no reads.
    private func openAlignmentPanel() {
        let panel = NSOpenPanel()
        panel.message = "Choose BAMs or CRAMs. One without its index beside it, a .bai, .csi or .crai, cannot be chosen."
        panel.allowedContentTypes = AlignmentFiles.types
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        // The panel holds its delegate weakly: kept here until it closes.
        let indexed = AlignmentFiles.Indexed()
        panel.delegate = indexed
        panel.runOnREX { response in
            withExtendedLifetime(indexed) {}
            guard response == .OK else { return }
            panel.urls.map(\.path).forEach(openFile)
        }
    }

    /// Opens what is not alignments, chosen from a panel: variants, BEDs,
    /// tables, fusions, a reference FASTA or a session.
    private func openTrackPanel() {
        let panel = NSOpenPanel()
        panel.message = "Choose variants, BEDs, tables, fusions, a reference FASTA or a session."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.runOnREX { response in
            guard response == .OK else { return }
            panel.urls.map(\.path).forEach(openFile)
        }
    }

    private func openFile(_ path: String) {
        let name = String(path.prefix { $0 != "?" }).lowercased()
        if name.hasSuffix(".bam") || name.hasSuffix(".cram") {
            model.open(path: path)
        } else if [".fa", ".fasta", ".fna", ".fa.gz", ".fasta.gz", ".fna.gz"].contains(where: name.hasSuffix) {
            model.loadReference(path: path)
        } else if [".bai", ".csi", ".crai", ".tbi", ".fai", ".gzi"].contains(where: name.hasSuffix) {
            model.status = "Skipped an index: REX finds it beside its BAM, CRAM, VCF or FASTA"
        } else {
            openTable(path)
        }
    }

    /// What is not a BAM goes where it is read: a VCF to its track, an Isofox
    /// fusions file to the Fusions panel, any other table to the Tracks panel
    /// to be laid out.
    private func openTable(_ path: String) {
        let name = String(path.prefix { $0 != "?" }).lowercased()
        if name.hasSuffix("." + ViewRequest.fileExtension), let workspace {
            Sessions.openView(URL(fileURLWithPath: path), into: workspace)
        } else if name.hasSuffix("." + Session.fileExtension), let workspace {
            Sessions.open(URL(fileURLWithPath: path), into: workspace)
        } else if name.hasSuffix(".xml") || name.hasSuffix(".json"), IGVSession.isSession(path: path), let workspace {
            Sessions.openAny(URL(fileURLWithPath: path), into: workspace)
        } else if name.hasSuffix(".vcf") || name.hasSuffix(".vcf.gz") || name.hasSuffix(".vcf.bgz") || name.hasSuffix(".bcf") {
            model.openVariants(path: path)
        } else if name.hasSuffix("fusions.tsv") {
            model.loadFusions(path: path)
            panel = .fusions
        } else {
            model.stageFeatureTable(path: path)
            panel = .tracks
        }
    }

    private func chooseReference() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a reference FASTA. A .fai must sit beside it."
        panel.runOnREX { response in
            if response == .OK, let url = panel.url { model.loadReference(path: url.path) }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            RunnerIndicator(isBusy: model.activity.count > 0 || model.isLoading,
                            jobCount: model.activity.count)

            // What a vertical scroll over the reads does, in words, and a
            // click switches it. Held command does the other, so either is
            // always one key away.
            Button { model.setScrollZooms(!model.settings.scrollZooms) } label: {
                Label(model.settings.scrollZooms ? "Wheel zooms" : "Wheel scrolls",
                      systemImage: model.settings.scrollZooms ? "plus.magnifyingglass"
                                                              : "arrow.up.and.down")
            }
            .buttonStyle(ChipButtonStyle()).fixedSize()
            .help(model.settings.scrollZooms
                  ? "Scrolling zooms about the pointer. Hold ⌘ to move through the rows instead. "
                    + "Click to make scrolling move through the rows."
                  : "Scrolling moves through the rows. Hold ⌘ to zoom instead. "
                    + "Click to make scrolling zoom.")
            .tourTarget("scrollMode")

            // The threads REX's engine reads with, and a click gives it every
            // core for a Mac doing nothing else.
            if ReadEngine.preferred == .native {
                Button {
                    everyCore.toggle()
                    NativeThreads.maximumPerformance = everyCore
                } label: {
                    Label(everyCore ? "Every core" : "\(NativeThreads.interactive) threads", systemImage: "bolt")
                }
                .buttonStyle(ChipButtonStyle()).fixedSize()
                .help(everyCore
                      ? "REX reads with every core. Click to leave some for other apps."
                      : "REX reads with \(NativeThreads.interactive) threads, leaving the rest "
                        + "for other apps. Click to give it every core.")
                .onAppear { NativeThreads.maximumPerformance = everyCore }
            }

            // On one line, where in a narrow window it wrapped onto three,
            // and marked as the right half's, where a bare | read as a stray.
            if let beside = model.compareRenderedLocus {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.righthalf.inset.filled")
                        .panelNote()
                    Text(beside.displayString)
                        .font(.ui(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.swiftUIText)
                }
                .fixedSize()
                .help("Shown in the right half")
            }
            if let build = model.build {
                Text("V\(build.rawValue)")
                    .font(.ui(size: 10, weight: .medium))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Theme.swiftUIGrid, in: Capsule())
                    .foregroundStyle(Theme.swiftUIText)
            }
            Spacer()
            if let ghost = model.ghost {
                HStack(spacing: 4) {
                    Image(systemName: "square.dashed").font(.ui(size: 9))
                    Text(AttributedString("ghost \(ghost.origin) ") + CigarText.attributed(ghost.cigar))
                        .font(.ui(size: 10, design: .monospaced))
                    Button { model.clearGhost() } label: {
                        Image(systemName: "xmark.circle.fill").font(.ui(size: 10))
                    }
                    .buttonStyle(.plain)
                    .help("Stop drawing the candidate placement")
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Theme.swiftUISelection.opacity(0.22), in: Capsule())
                .foregroundStyle(Theme.swiftUIText)
            }
            if !model.selectedNames.isEmpty {
                HStack(spacing: 4) {
                    Text("\(model.selectedNames.count) selected")
                        .font(.ui(size: 10, weight: .medium))
                    Button { model.clearSelection() } label: {
                        Image(systemName: "xmark.circle.fill").font(.ui(size: 10))
                    }
                    .buttonStyle(.plain)
                    .help("Clear the command clicked reads")
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Theme.swiftUISelection.opacity(0.18), in: Capsule())
                .foregroundStyle(Theme.swiftUIText)
            }
            Button { chooseReference() } label: {
                Label(model.referenceName.isEmpty ? "Load reference" : model.referenceName,
                      systemImage: model.referenceName.isEmpty ? "exclamationmark.triangle" : "checkmark.seal")
                    .font(.ui(size: 10))
                    .lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.referenceName.isEmpty ? Theme.swiftUIWarning : Theme.swiftUIDim)
            .help("Choose a reference FASTA. It needs a .fai beside it.")
            Text(model.status).panelNote(size: 11)
                .cutShort()
                .namesASample()
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        // The status, the right half's place and the ghost's copy, as a
        // panel's words do; the chips and the reference keep their clicks.
        .textSelection(.enabled)
        .background(Theme.swiftUIPanel)
    }
}

// MARK: - Icon rail

/// Icon rail that widens into a labelled list when dragged out.
private struct IconRail: View {
    @Binding var active: SidePanel?
    let badge: Int
    let problemCount: Int
    /// Panels with nothing to show yet, and what would give them something.
    var unavailable: [SidePanel: String] = [:]
    @Binding var width: CGFloat
    /// The panel the pointer is on, by name and the middle of its row in
    /// `space`, or nil once it leaves the rail.
    var hovering: (Hover?) -> Void = { _ in }

    struct Hover: Equatable {
        let title: String
        let middle: CGFloat
    }

    /// Where a row's middle is measured from: the rail and what is beside it.
    static let space = "railAndPanel"

    @State private var hovered: SidePanel?
    @State private var rowFrames: [SidePanel: CGRect] = [:]

    static var collapsedWidth: CGFloat { 38 * Theme.uiScale }
    static var labelThreshold: CGFloat { 96 * Theme.uiScale }
    /// The rail with its panels' names, and the widest it is dragged to.
    static var labelledWidth: CGFloat { 150 * Theme.uiScale }
    static var widestWidth: CGFloat { 220 * Theme.uiScale }

    private var showsLabels: Bool { width >= Self.labelThreshold }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 3) {
            ForEach(SidePanel.allCases.filter { !SidePanel.parked.contains($0) }) { panel in
                Button { active = active == panel ? nil : panel } label: {
                    row(panel,
                        selected: active == panel,
                        badge: panel == .selection ? badge
                             : panel == .problems ? problemCount : 0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(panel.title)
                .disabled(unavailable[panel] != nil)
                .opacity(unavailable[panel] == nil ? 1 : 0.4)
                // The name shows at once beside it; the tip says only why one
                // is greyed out.
                .help(unavailable[panel] ?? "")
                .tourTarget("rail:\(panel.rawValue)")
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: RailRowFrames.self, value: [panel: proxy.frame(in: .named(Self.space))])
                })
                .onHover { inside in
                    if inside { hovered = panel } else if hovered == panel { hovered = nil }
                }
            }

            Button { width = showsLabels ? Self.collapsedWidth : Self.labelledWidth } label: {
                Text(showsLabels ? ">" : "<")
                    .panelNote(size: 12, weight: .medium)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .help(showsLabels ? "Hide panel names" : "Show panel names")
            .tourTarget("rail:expand")
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.swiftUIPanel)
        .onPreferenceChange(RailRowFrames.self) { rowFrames = $0 }
        .onChangeOf(hovered) { _, panel in tellHover(panel) }
        .onChangeOf(rowFrames) { _, _ in if hovered != nil { tellHover(hovered) } }
    }

    private func tellHover(_ panel: SidePanel?) {
        hovering(panel.flatMap { panel in
            rowFrames[panel].map { frame in
                // Its key beside its name, as the letters in bold show it.
                Hover(title: panel.title + (PanelKeys.key(for: panel).map { "  \($0.uppercased())" } ?? ""), middle: frame.midY)
            }
        })
    }

    private func row(_ panel: SidePanel, selected: Bool, badge: Int) -> some View {
        HStack(spacing: 7) {
            ZStack(alignment: .topTrailing) {
                Group {
                    switch panel.icon {
                    case .letters(let letters):
                        PanelKeys.code(letters, key: PanelKeys.key(for: panel))
                            .font(.ui(size: 9, weight: .heavy, design: .rounded))
                    case .glyph:
                        RailGlyph(panel: panel)
                    case .symbol(let name):
                        // Medium, to sit with the glyphs and the letters.
                        Image(systemName: name).font(.ui(size: 13, weight: .medium))
                    }
                }
                .frame(width: 24 * Theme.uiScale, height: 24 * Theme.uiScale)
                .foregroundStyle(selected || hovered == panel ? Theme.swiftUIText : Theme.swiftUIDim)
                if badge > 0 {
                    // Red for problems, as the log counts its errors; a
                    // selection's own colour for what is picked.
                    CountBadge(count: badge, tint: panel == .problems ? Theme.swiftUIFailing : Theme.swiftUISelection)
                        .offset(x: 5, y: -2)
                }
            }
            if showsLabels {
                PanelKeys.named(panel.title, key: PanelKeys.key(for: panel))
                    .font(.ui(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.swiftUIText : Theme.swiftUIDim)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, showsLabels ? 8 : 7)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.swiftUIGrid : hovered == panel ? Theme.swiftUIGrid.opacity(0.5) : .clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }
}

/// Each rail row's frame, for its name to show beside it.
private struct RailRowFrames: PreferenceKey {
    static let defaultValue: [SidePanel: CGRect] = [:]
    static func reduce(value: inout [SidePanel: CGRect], nextValue: () -> [SidePanel: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Drag handle for the rail. Snaps between icons only and a labelled list.
private struct RailDivider: View {
    @Binding var width: CGFloat
    @State private var hovering = false
    @State private var dragging = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        // One point wide always, lit by an overlay: grown to three on hover,
        // it moved the panel and the rail beside it.
        Rectangle()
            .fill(Theme.swiftUIGrid)
            .frame(width: 1)
            .overlay(Rectangle().fill(hovering || dragging ? Theme.swiftUIChipEdge : .clear).frame(width: 3))
            .overlay(Rectangle().fill(Color.clear).frame(width: 10 * Theme.uiScale).contentShape(Rectangle()))
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        dragging = true
                        width = min(IconRail.widestWidth, max(IconRail.collapsedWidth,
                                             width - value.translation.width))
                    }
                    .onEnded { _ in
                        dragging = false
                        // Settle on one of the two useful widths.
                        withAnimation(.easeOut(duration: 0.15)) {
                            width = width < IconRail.labelThreshold
                                ? IconRail.collapsedWidth : max(width, IconRail.labelledWidth)
                        }
                    }
            )
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Draggable edge for the side panel, which lights up under the pointer so the
/// grab target is obvious before the drag starts.
/// The horizontal twin of PanelDivider: drags the track above taller or
/// shorter, thickens and turns accent on hover, Reset Height on a right click
/// restores the default.
/// The boundary between the two loci. Same feel as the read pane's divider,
/// but it moves a fraction rather than a width, so the split survives a
/// window resize.
private struct CompareDivider: View {
    @Binding var fraction: CGFloat
    let total: CGFloat
    @State private var hovering = false
    @State private var dragging = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        Rectangle()
            .fill(Theme.swiftUIText.opacity(0.35))
            .frame(width: 2)
            .overlay(
                Rectangle()
                    .fill(hovering || dragging ? Theme.swiftUIChipEdge : .clear)
                    .frame(width: 4)
            )
            .overlay(
                Rectangle().fill(Color.clear).frame(width: 12 * Theme.uiScale).contentShape(Rectangle())
            )
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        dragging = true
                        guard total > 0 else { return }
                        fraction = min(0.85, max(0.15,
                                                 fraction + value.translation.width / total))
                    }
                    .onEnded { _ in dragging = false }
            )
            .contextMenu { Button("Even Up") { fraction = 0.5 } }
            .help("Drag to resize. Right-click to even them up.")
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// What an empty window shows: REX's mark, a place to drop files with the
/// three ways to open one and their keys, the last session, and whose REX it
/// is. The place to drop lights up while files are dragged over.
private struct WelcomeCard: View {
    let model: BrowserModel
    let workspace: Workspace?
    let dropTargeted: Bool

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                RexMark(height: 58, showsWordmark: true)
                RexExpansion(size: 11)
            }
            .padding(.bottom, 18)
            if let opening = model.opening.first {
                OpeningStatus(opening: opening)
                    .frame(maxWidth: .infinity, minHeight: 96)
            } else {
                dropPlace
                if SessionHistory.shared.hasLast, let workspace {
                    Button("Reopen Last Session") { Sessions.open(Sessions.last, into: workspace) }
                        .buttonStyle(ChipButtonStyle())
                        .help("The tabs as they were when REX last quit, or before a session took their place.")
                        .padding(.top, 14)
                }
            }
            Text("Hartwig Medical Foundation")
                .panelNote(size: 10)
                .padding(.top, 22)
        }
        .padding(24)
        .frame(width: 460 * Theme.uiScale)
    }

    private var dropPlace: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return VStack(spacing: 6) {
            Image(systemName: "arrow.down.doc")
                .font(.ui(size: 22))
                .foregroundStyle(Theme.swiftUIChipText)
            Text("Drop a file here")
                .font(.ui(size: 14, weight: .semibold))
                .foregroundStyle(Theme.swiftUIText)
                .padding(.bottom, 4)
            VStack(alignment: .leading, spacing: 6) {
                way("openAlignments", "A BAM or CRAM, its index beside it")
                way("openTrack", "Variants, BEDs, tables, fusions or a reference FASTA")
                way("openURL", "A file in a bucket or at a URL")
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(Theme.swiftUIChipFill.opacity(dropTargeted ? 0.7 : 0.3), in: shape)
        .overlay(shape.strokeBorder(Theme.swiftUIChipEdge,
                                    style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1.2, dash: dropTargeted ? [] : [5, 4])))
    }

    /// One way to open a file, its key as Keybindings has it now beside it.
    private func way(_ command: String, _ what: String) -> some View {
        HStack(spacing: 10) {
            Text(KeyCommand.named(command)?.shortcut?.description ?? "")
                .font(.ui(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.swiftUIText)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Theme.swiftUICard, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.swiftUIGrid))
                .frame(width: 52 * Theme.uiScale, alignment: .trailing)
            Text(what).panelNote(size: 11)
        }
    }
}

/// Says what is being opened and for how long, so a slow network open never
/// looks like a hang.
private struct OpeningStatus: View {
    let opening: BrowserModel.Opening

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        HStack(spacing: 10) {
            ThinkingOrb(state: .connecting)
            VStack(alignment: .leading, spacing: 2) {
                Text("Opening \(opening.name)")
                    .font(.ui(size: 13, weight: .medium)).foregroundStyle(Theme.swiftUIText)
                    .namesASample()
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Text("\(opening.progress.now.step), \(Self.elapsed(since: opening.started, now: context.date))")
                        .panelNote(size: 11)
                        .monospacedDigit()
                }
            }
        }
    }

    static func elapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }
}

/// Over a reads track while its reads are fetched: moving, so it is plainly
/// working rather than stuck, and saying the step the fetch is on, as it is
/// on it, so the wait shows its work.
private struct LoadingReads: View {
    let progress: LoadProgress?
    /// Stops the read, and the view goes back to the last it showed whole:
    /// a zoom out on a deep remote BAM could leave the card up for long.
    let stop: () -> Void

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        HStack(spacing: 7) {
            ThinkingOrb(state: .searching)
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                Text(progress?.line(at: context.date) ?? "Loading reads…").font(.ui(size: 11, weight: .medium))
                    .foregroundStyle(Theme.swiftUIText)
                    .monospacedDigit()
            }
            Button("Stop", action: stop)
                .buttonStyle(ChipButtonStyle())
                .help("Stop reading, and go back to the last view shown whole. Escape on the reads does too.")
                .tourTarget("stopReading")
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
        .background(Theme.swiftUIPanel.opacity(0.92), in: Capsule())
    }
}

/// A soft pill for the controls that switch a mode: the split, and what the
/// wheel does. Quiet while off, a light tint while on, and a shade darker
/// under the pointer, so it is plainly a thing to click.
struct ChipButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration, isOn: isOn)
    }

    private struct Chip: View {
        let configuration: ButtonStyleConfiguration
        let isOn: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View { WithPerceptionTracking { tracked } }

        @ViewBuilder private var tracked: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.ui(size: 11, weight: .medium))
                .foregroundStyle(isOn ? Theme.swiftUIChipText : Theme.swiftUIText)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(fill, in: Capsule())
                .overlay(Capsule().strokeBorder(isOn ? Theme.swiftUIChipEdge : Theme.swiftUIGrid))
                // Faded when it cannot be pressed, as a system button is.
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: isOn)
                .animation(.easeOut(duration: 0.12), value: hovering)
        }

        private var fill: Color {
            if configuration.isPressed {
                return isOn ? Theme.swiftUIChipEdge.opacity(0.5) : Theme.swiftUIGrid
            }
            if hovering && isEnabled {
                return isOn ? Theme.swiftUIChipEdge.opacity(0.35) : Theme.swiftUIGrid.opacity(0.45)
            }
            return isOn ? Theme.swiftUIChipFill : Theme.swiftUICard
        }
    }
}

/// A toggle drawn as a chip, tinted while on.
struct ChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(ChipButtonStyle(isOn: configuration.isOn))
    }
}

/// Above each half of a split view: where that half is, and its own zoom.
///
/// With the toolbar's controls moving only the left, the right half had no
/// zoom of its own, and no way to see or type where it was.
/// Shown while its row has room for it, and otherwise not at all.
private struct WhileRoom<Content: View>: View {
    var priority: Double = 0
    @ViewBuilder let content: Content

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        ViewThatFits(in: .horizontal) {
            content
            Color.clear.frame(width: 0, height: 0)
        }
        .layoutPriority(priority)
    }
}

private struct ViewHeader: View {
    @Perception.Bindable var model: BrowserModel
    let side: BrowserView.Side
    @State private var text = ""
    @FocusState private var editing: Bool

    private var locus: Locus {
        side == .right ? (model.compareLocus ?? model.locus) : model.locus
    }

    private var name: String { side == .left ? "view1" : "view2" }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        HStack(spacing: 6) {
            Text(side == .left ? "1" : "2")
                .panelNote(size: 10, weight: .bold)
                .help(side == .left ? "The first view: the toolbar moves this one"
                                    : "The second view")
                .fixedSize()
            // Half a narrow split cut off its buttons, Close among them. Now
            // the length goes first, then the zoom buttons, which the wheel
            // also does, and the box narrows; Swap and Close always stay.
            TextField("Gene or region", text: $text)
                .textFieldStyle(.roundedBorder).uiControlSize(.small)
                .font(.ui(size: 11, design: .monospaced))
                .focused($editing)
                .frame(minWidth: 50 * Theme.uiScale, maxWidth: 200 * Theme.uiScale)
                .tourTarget("\(name):locus")
                .onSubmit {
                    if side == .right { model.openCompare(text) } else { model.goToAnything(text) }
                    editing = false
                }
                .pasteReplacesAll(while: editing && model.preferences.pasteReplacesRegion && text == locus.displayString)
                .layoutPriority(3)
            WhileRoom {
                Text("\(Coordinates.grouped(locus.length)) bp")
                    .panelNote(size: 10, design: .monospaced)
                    .lineLimit(1).fixedSize()
            }
            Spacer(minLength: 4)
            WhileRoom(priority: 4) {
                HStack(spacing: 6) {
                    Button { zoom(by: 0.5) } label: { Image(systemName: "plus.magnifyingglass").accessibilityLabel("Zoom in") }
                        .help("Zoom in")
                        .tourTarget("\(name):zoomin")
                    Button { zoom(by: 2) } label: { Image(systemName: "minus.magnifyingglass").accessibilityLabel("Zoom out") }
                        .help("Zoom out")
                        .tourTarget("\(name):zoomout")
                }
            }
            if side == .right {
                Button { model.swapCompare() } label: { Image(systemName: "arrow.left.arrow.right").accessibilityLabel("Swap the two views") }
                    .help("Swap the two views")
                    .tourTarget("\(name):swap")
                Button { model.closeCompare() } label: { Image(systemName: "xmark").accessibilityLabel("Close this view") }
                    .help("Close this view")
                    .tourTarget("\(name):close")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.swiftUIPanel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.swiftUIGrid).frame(height: 1) }
        .onAppear { text = locus.displayString }
        .onChangeOf(locus) { _, value in
            if !editing { text = value.displayString }
        }
        .onChangeOf(editing) { _, isEditing in
            if isEditing, text == locus.displayString { selectAllOnceClicked(holding: text) }
        }
        // In a split, Go to Region gives the keyboard to the box of the half
        // being worked in, all it holds selected, as a first click does.
        .onReceive(NotificationCenter.default.publisher(for: .rexGoToRegion)) { _ in
            guard model.activeSide == side else { return }
            if editing { selectAllOnceClicked(holding: text) } else { editing = true }
        }
    }

    private func zoom(by factor: Double) {
        model.zoomInPlace(by: factor, side: side)
    }
}

struct TrackDivider: View {
    /// Called as a drag starts. What it returns is then called with how far
    /// the pointer has moved since the start, and does the resizing.
    let begin: () -> (CGFloat) -> Void
    let reset: () -> Void
    @State private var hovering = false
    @State private var drag: ((CGFloat) -> Void)?
    @State private var cursorShown = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        Rectangle()
            .fill(Theme.swiftUIGrid)
            .frame(height: 1)
            .overlay(
                Rectangle()
                    .fill(hovering || drag != nil ? Theme.swiftUIChipEdge : .clear)
                    .frame(height: 3)
            )
            .overlay(
                Rectangle().fill(Color.clear).frame(height: 10 * Theme.uiScale).contentShape(Rectangle())
            )
            .onHover { inside in
                hovering = inside
                showCursor(inside || drag != nil)
            }
            .gesture(
                // Measured in the window rather than on the divider. The
                // divider moves with the drag, and measured on itself the
                // pointer seemed to come back towards it, so it followed at
                // half the pointer's speed, a step every other event.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if drag == nil { drag = begin() }
                        showCursor(true)
                        drag?(value.translation.height)
                    }
                    .onEnded { _ in
                        drag = nil
                        showCursor(hovering)
                    }
            )
            .contextMenu { Button("Reset Height") { reset() } }
            .help("Drag to resize. Right-click to reset.")
            .animation(.easeOut(duration: 0.12), value: hovering)
    }

    /// The resize cursor stays for the whole drag, even where a track at its
    /// limit has left the pointer beyond the divider.
    private func showCursor(_ show: Bool) {
        guard show != cursorShown else { return }
        cursorShown = show
        if show { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
    }
}

/// The height each track is drawn at, as last laid out on screen, for a drag
/// to start from. A plain box rather than state, so that recording a height
/// does not lay the stack out again.
private final class ShownHeights { var heights: [String: CGFloat] = [:] }

/// How a track sits in the stack: at its own height, or sharing what the
/// fixed tracks leave with the other read tracks.
private enum TrackRole: LayoutValueKey {
    static let defaultValue: Role? = nil

    enum Role {
        case fixed(CGFloat)
        case shared(CGFloat)
    }
}

/// The track stack, top to bottom.
///
/// Anything that is not a track, such as the ruler and the lines between
/// tracks, takes its own height. Fixed tracks take theirs, and the read
/// tracks split the rest in proportion to their shares, so a boundary beside
/// one read track resizes that track alone. A VStack splits it evenly, which
/// left a boundary between two BAMs moving at a fraction of the pointer.
private struct TrackStack: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let roles = subviews.map { $0[TrackRole.self] }
        var own: [CGFloat] = []
        var shares: CGFloat = 0
        for (subview, role) in zip(subviews, roles) {
            switch role {
            case .fixed(let height): own.append(height)
            case .shared(let share): own.append(0); shares += share
            case nil: own.append(subview.sizeThatFits(ProposedViewSize(width: bounds.width,
                                                                       height: nil)).height)
            }
        }
        let left = max(0, bounds.height - own.reduce(0, +))
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            var height = own[index]
            if case .shared(let share)? = roles[index] {
                height = shares > 0 ? left * share / shares : 0
            }
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

private struct PanelDivider: View {
    @Binding var width: CGFloat
    /// The read pane grows as the divider moves left; the gutter grows as it
    /// moves right.
    var invert = false
    @State private var hovering = false
    @State private var dragging = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        Rectangle()
            .fill(Theme.swiftUIGrid)
            .frame(width: 1)
            .overlay(
                Rectangle()
                    .fill(hovering || dragging ? Theme.swiftUIChipEdge : .clear)
                    .frame(width: 3)
            )
            .overlay(
                Rectangle().fill(Color.clear).frame(width: 10 * Theme.uiScale).contentShape(Rectangle())
            )
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        dragging = true
                        let delta = invert ? value.translation.width : -value.translation.width
                        width = invert ? width + delta
                                       : min(700, max(260, width + delta))
                    }
                    .onEnded { _ in dragging = false }
            )
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Toolbar

private struct Toolbar: View {
    @Perception.Bindable var model: BrowserModel
    /// What the health square opens.
    var showProblems: () -> Void = {}
    @State private var locusQuery = ""
    @State private var readQuery = ""

    /// Genes and contigs in one list, so the box can be typed into without
    /// first deciding which kind of thing is being named.
    private var locusSuggestions: [Suggestion] {
        // The band first, as cytogenetics writes a place, then where it
        // starts, grouped as every other position: 17p13.1 · 7,661,779.
        let genes = model.geneSuggestions(locusQuery).prefix(6).map {
            Suggestion(id: $0.id, label: $0.name,
                       detail: $0.band.isEmpty ? "\($0.contig):\(Coordinates.grouped($0.start))"
                                               : "\($0.contig)\($0.band) · \(Coordinates.grouped($0.start))")
        }
        return Array(genes) + Array(contigSuggestions.prefix(6))
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        bar
            .onReceive(NotificationCenter.default.publisher(for: .rexTourType)) { note in
                guard let field = note.userInfo?["field"] as? String,
                      let text = note.userInfo?["text"] as? String else { return }
                switch field {
                case "locus": locusQuery = text
                case "read": readQuery = text
                default: break
                }
            }
    }

    // A narrower window gets a tighter bar, not one cut off at both ends.
    // By layout priority the bar gives up, first, the words on the Split
    // and Clear focus chips, then the open by URL button,
    // the file's name and the moves, all of which the menus also have, on
    // the same keys; the boxes narrow last, the read box first.
    private var bar: some View {
        HStack(spacing: 8) {
            // BAMs and CRAMs, and with ⌥ held or from its menu, the rest, as
            // File has them apart.
            Button {
                NotificationCenter.default.post(name: NSEvent.modifierFlags.contains(.option) ? .rexOpenTrack : .rexOpenFiles,
                                                object: nil)
            } label: { Image(systemName: "folder").accessibilityLabel("Open") }
                .tourTarget("open")
                .contextMenu {
                    Button("Open Track...") { NotificationCenter.default.post(name: .rexOpenTrack, object: nil) }
                }
                .help("Open a BAM or CRAM\(KeyCommand.hint("openAlignments")). Right-click, or hold ⌥, for variants, "
                      + "BEDs, tables, fusions or a reference\(KeyCommand.hint("openTrack")).")

            WhileRoom(priority: 3) {
                Button {
                    NotificationCenter.default.post(name: .rexOpenURL, object: nil)
                } label: { Image(systemName: "link").accessibilityLabel("Open a URL") }
                    .help("Open a BAM or CRAM by URL" + KeyCommand.hint("openURL"))
            }

            ViewThatFits(in: .horizontal) {
                fileName.frame(maxWidth: 200 * Theme.uiScale, alignment: .leading).fixedSize()
                fileName.frame(width: 80 * Theme.uiScale, alignment: .leading)
                Color.clear.frame(width: 0, height: 0)
            }
            // On the box, so whichever form of the name it shows is covered.
            .namesASample()
            .help(model.sources.map(\.name).joined(separator: "\n"))
            .layoutPriority(4)

            Divider().frame(height: 16 * Theme.uiScale)

            WhileRoom(priority: 6) {
                HStack(spacing: 8) {
                    Button { model.goBack() } label: { Image(systemName: "chevron.left").accessibilityLabel("Back") }
                        .disabled(!model.canGoBack).help("Back" + KeyCommand.hint("back"))
                    Button { model.goForward() } label: { Image(systemName: "chevron.right").accessibilityLabel("Forward") }
                        .disabled(!model.canGoForward).help("Forward" + KeyCommand.hint("forward"))
                    Divider().frame(height: 16 * Theme.uiScale)
                }
            }

            // Beside the box that names the region it copies.
            if model.showsTracks {
                CopyButton(value: model.locus.regionString, label: "Copy the region in view, as samtools takes it")
                    .tourTarget("copyRegion")
            }

            SearchField(title: "Gene or region", systemImage: "magnifyingglass",
                        placeholder: "TP53 or chr17:7,675,000-7,676,000",
                        shortPlaceholder: "TP53 or chr17:7,675,000",
                        help: "Gene or region" + KeyCommand.hint("goToRegion"),
                        text: $locusQuery,
                        current: model.showsTracks ? model.locus.displayString : nil,
                        width: 232, minimumWidth: 160,
                        goesToRegion: !model.isComparing,
                        pasteReplaces: model.preferences.pasteReplacesRegion,
                        suggestions: locusSuggestions,
                        onChoose: { id in
                            if let gene = model.geneSuggestions(locusQuery)
                                .first(where: { $0.id == id }) {
                                model.go(toGene: gene)
                            } else {
                                locusQuery = id + ":"
                            }
                        },
                        onSubmit: { model.goToAnything(locusQuery) })
                .layoutPriority(5.5)

            // Found in the background as the text changes; those for an earlier
            // text that no longer fit are not shown meanwhile.
            SearchField(title: "Read", systemImage: "barcode", placeholder: "read name",
                        text: $readQuery,
                        minimumWidth: 80,
                        suggestions: model.readSuggestions
                            .filter { $0.uppercased().hasPrefix(readQuery.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) }
                            .map { Suggestion(id: $0, label: $0, detail: "in view") },
                        onChoose: { id in readQuery = id; model.focus(onReadNamed: id, at: nil) },
                        onSubmit: { model.focus(onReadNamed: readQuery, at: nil) })
                .namesASample()
                .onChangeOf(readQuery) { _, query in model.suggestReads(query) }
                .layoutPriority(5)

            // A second view opens where the first is; its own header then
            // takes it anywhere. Pressed while the split is open.
            ViewThatFits(in: .horizontal) {
                splitToggle { Label("Split", systemImage: "rectangle.split.2x1") }
                splitToggle { Image(systemName: "rectangle.split.2x1").accessibilityLabel("Split") }
            }
            .disabled(!model.showsTracks)
            .layoutPriority(2)
            .help(model.isComparing ? "Close the second view"
                                    : "Split: a second view beside this one, that moves on its own")
            .tourTarget("split")

            // A card at the pointer for the read under it, as IGV's popup:
            // one read after another looked over without a click.
            ViewThatFits(in: .horizontal) {
                hoverToggle {
                    Label { PanelKeys.named("Hover", key: PanelKeys.hoverKey) } icon: { Image(systemName: "cursorarrow.rays") }
                }
                hoverToggle { Image(systemName: "cursorarrow.rays").accessibilityLabel("Hover") }
            }
            .disabled(!model.showsTracks)
            .layoutPriority(2)
            .help("Hover\(PanelKeys.hoverKey.map { ", \($0.uppercased())" } ?? ""): a card beside the pointer for the "
                  + "read it rests on, its MAPQ, strand, CIGAR, flags, mate, "
                  + "other alignments, tags, sequence and qualities, as IGV's popup")
            .tourTarget("hover")
            .contextMenu { WithPerceptionTracking { pointerSettings } }
            // What else the pointer does, beside the card.
            Menu { WithPerceptionTracking { pointerSettings } } label: {
                Image(systemName: "chevron.down").font(.ui(size: 9, weight: .semibold))
                    .accessibilityLabel("What the pointer does")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!model.showsTracks)
            .help("What the pointer does: the Read pane following it, depth counts and a line at it, and a mark on "
                  + "the selected read's base")
            .tourTarget("hoverMenu")

            // The region itself is in the box, as IGV's is, and only its
            // width here, where it was said twice side by side.
            ZStack(alignment: .leading) {
                // As wide as any whole chromosome's, so moving about leaves
                // the bar as it is instead of its parts coming and going.
                Text("000,000,000 bp").hidden()
                // With nothing open it gave a width nothing was shown at.
                if model.showsTracks {
                    Text("\(Coordinates.grouped(model.locus.length)) bp")
                        .foregroundStyle(Theme.swiftUIDim)
                }
            }
            .font(.ui(size: 10, design: .monospaced))
            .fixedSize()
            .help("Width of the region in view")

            Divider().frame(height: 16 * Theme.uiScale)

            if !model.settings.highlighted.isEmpty {
                // Not a cross, beside the read box's own, which only empties it.
                ViewThatFits(in: .horizontal) {
                    Button("Clear Focus", action: clearFocus)
                    Button(action: clearFocus) {
                        Image(systemName: "pin.slash").accessibilityLabel("Clear Focus")
                    }
                }
                .uiControlSize(.small)
                .help("Clear Focus: unpin the read searched for")
                .layoutPriority(2)
            }

            Spacer()

            // At the right, as IGV's zoom is, before the screenshot button.
            ZoomSlider(model: model)
                .disabled(!model.showsTracks)
                .layoutPriority(4.5)

            // Choosing Without Redacting, or holding ⌥, is the person's own
            // say that names may show, so nothing asks first.
            Button {
                model.takeScreenshot(of: NSApp.keyWindow, redacted: !NSEvent.modifierFlags.contains(.option))
            } label: { Image(systemName: "camera").accessibilityLabel("Screenshot") }
                .tourTarget("screenshot")
                .contextMenu {
                    Button("Screenshot Without Redacting") {
                        model.takeScreenshot(of: NSApp.keyWindow, redacted: false)
                    }
                }
                .help("Screenshot this window to Downloads and the clipboard, with sample names, files and paths "
                      + "blacked out as best REX can. Right-click, or hold ⌥, to keep them.")

            FrameRateLabel()
            HealthSquare(model: model, showProblems: showProblems)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.swiftUIPanel)
    }

    private var fileName: some View {
        Text(model.bamName.isEmpty ? "No file" : model.bamName)
            .font(.ui(size: 12, weight: .medium))
            .foregroundStyle(model.bamName.isEmpty ? Theme.swiftUIDim : Theme.swiftUIText)
            .lineLimit(1).truncationMode(.middle)
    }

    private func splitToggle<Content: View>(@ViewBuilder _ label: () -> Content) -> some View {
        Toggle(isOn: Binding(get: { model.isComparing },
                             set: { $0 ? model.openCompare(model.locus) : model.closeCompare() }),
               label: label)
            .toggleStyle(ChipToggleStyle())
    }

    private func hoverToggle<Content: View>(@ViewBuilder _ label: () -> Content) -> some View {
        Toggle(isOn: $model.settings.showsReadCard, label: label)
            .toggleStyle(ChipToggleStyle())
    }

    /// What the pointer does beside Hover's card, in the menu beside it and
    /// on its right click.
    @ViewBuilder private var pointerSettings: some View {
        Toggle("Read Pane Follows the Pointer", isOn: $model.settings.inspectsOnHover)
        Toggle("Depth Counts at the Pointer", isOn: $model.settings.showsDepthCounts)
        Toggle("Pointer Line", isOn: $model.settings.showCursorLine)
        Divider()
        Toggle("Mark the Selected Base", isOn: $model.highlights.selectedBase)
    }

    private func clearFocus() {
        model.clearFocus()
        readQuery = ""
    }


    private var contigSuggestions: [Suggestion] {
        let needle = locusQuery.split(separator: ":").first.map(String.init) ?? locusQuery
        guard !needle.isEmpty, !locusQuery.contains(":") else { return [] }
        return model.contigs
            .filter { $0.name.lowercased().hasPrefix(needle.lowercased()) }
            .prefix(8)
            .map { Suggestion(id: $0.name, label: $0.name, detail: "\($0.length) bp") }
    }
}

// MARK: - Search field

struct Suggestion: Identifiable, Hashable {
    let id: String
    let label: String
    let detail: String
}

private struct SearchField: View {
    let title: String
    let systemImage: String
    let placeholder: String
    /// What the box says instead while it is too narrow for `placeholder`.
    var shortPlaceholder: String?
    /// What the pointer over it shows, when more than `title`.
    var help: String?
    @Binding var text: String
    /// What the box says while it is not typed in, as IGV's says the region
    /// in view; nil leaves it as typed.
    var current: String?
    var width: CGFloat = 132
    /// How far the box may narrow when the bar is short of room.
    var minimumWidth: CGFloat?
    /// Whether Go to Region gives this box the keyboard.
    var goesToRegion = false
    /// Whether a paste into it, while it has the keyboard, replaces all it holds.
    var pasteReplaces = false
    let suggestions: [Suggestion]
    let onChoose: (String) -> Void
    let onSubmit: () -> Void

    @State private var showing = false
    /// The suggestion ↑ and ↓ have moved to, which Return chooses.
    @State private var highlighted: Int?
    /// Set as a suggestion is chosen: the text that puts in the box is not
    /// more typing, and opened the list again over the gene just gone to.
    @State private var chose = false
    /// Set as the box is submitted or a gene chosen from it: what was typed
    /// is done with, and the box follows the view again though it has focus.
    @State private var submitted = false
    @State private var frame: CGRect = .zero
    @State private var fieldWidth = CGFloat.infinity
    @FocusState private var focused: Bool

    /// Cut short, the long one read as broken: "chr17:7,676,(".
    private var shownPlaceholder: String {
        guard let shortPlaceholder else { return placeholder }
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        return fieldWidth >= (placeholder as NSString).size(withAttributes: [.font: font]).width
            ? placeholder : shortPlaceholder
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage).panelNote()
            TextField(shownPlaceholder, text: $text)
                .textFieldStyle(.plain)
                .font(.ui(size: 11, design: .monospaced))
                .focused($focused)
                .onSubmit {
                    if showing, let highlighted, suggestions.indices.contains(highlighted) {
                        choose(suggestions[highlighted].id)
                    } else {
                        showing = false
                        // Return on the region as it is shown stays put.
                        guard text != current else { return }
                        submitted = true
                        onSubmit()
                    }
                }
                .listKeys(active: focused && showing, up: { move(by: -1) }, down: { move(by: 1) })
                .onChangeOf(text) { _, new in
                    highlighted = nil
                    if chose { chose = false; return }
                    // The box following the view is not typing.
                    guard new != current else { showing = false; return }
                    submitted = false
                    // A tour types without focus, and shows what typing would.
                    showing = !new.isEmpty && (focused || Tour.isActive) && !suggestions.isEmpty
                }
                .onChangeOf(focused) { _, isFocused in
                    if isFocused {
                        if let current, text == current { selectAllOnceClicked(holding: current) }
                    } else {
                        showing = false
                        // Left, it says where the view is again.
                        if let current { text = current }
                    }
                }
                .onChangeOf(current) { old, new in
                    guard !focused || submitted || text == (old ?? "") else { return }
                    text = new ?? ""
                    submitted = false
                }
                .onAppear { if let current { text = current } }
                // Arriving, all it holds is selected, and a paste takes its
                // place; once typing has started, a paste goes in at the caret.
                .pasteReplacesAll(while: focused && pasteReplaces && !typedOver)
                .frame(minWidth: minimumWidth ?? width, idealWidth: width, maxWidth: width)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fieldWidth = $0 }
            if !text.isEmpty && text != current {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.ui(size: 10))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                .help("Clear")
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(Theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(focused ? Theme.swiftUIChipEdge : Theme.swiftUIGrid, lineWidth: focused ? 1.5 : 1))
        .help(help ?? title)
        .tourTarget("field:\(title)")
        // Given the keyboard, the box selects all it holds, as a first click
        // does; one already typed in has it all selected again.
        .onReceive(NotificationCenter.default.publisher(for: .rexGoToRegion)) { _ in
            guard goesToRegion else { return }
            if focused { selectAllOnceClicked(holding: text) } else { focused = true }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onChangeOf(showing) { _, _ in present() }
        .onChangeOf(suggestions) { _, _ in present() }
        .onChangeOf(highlighted) { _, _ in present() }
        .onDisappear { SuggestionsPanel.shared.hide(from: title) }
    }

    private func move(by step: Int) -> Bool {
        guard showing, !suggestions.isEmpty else { return false }
        highlighted = min(suggestions.count - 1, max(0, (highlighted ?? (step > 0 ? -1 : suggestions.count)) + step))
        return true
    }

    /// Whether what the box holds is typing, not where the view is.
    private var typedOver: Bool { current.map { text != $0 } ?? false }

    private func choose(_ id: String) {
        let before = text
        onChoose(id)
        // A gene chosen is gone to, and the box follows; a contig chosen is
        // put in the box to type on from.
        chose = text != before
        submitted = !chose
        showing = false
    }

    /// Puts the suggestions under the box, or takes them away.
    private func present() {
        // The box's window: key while it is typed in, and in a tour, which
        // never takes the keys, the one window it has.
        let window = NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil }
        guard showing, !suggestions.isEmpty, let window, let content = window.contentView else {
            SuggestionsPanel.shared.hide(from: title)
            return
        }
        let box = window.convertToScreen(content.convert(frame, to: nil))
        SuggestionsPanel.shared.show(suggestions, highlighted: highlighted, under: box, width: max(250, box.width),
                                     over: window, for: title) { choose($0) }
    }
}

/// Selects all of the region in the box just clicked into, as IGV's and
/// Safari's boxes do, so a gene typed replaces it; a second click puts the
/// caret in it. Run once the click is over, as the click's own tracking, in
/// its own run loop mode, puts the caret where it landed.
@MainActor
func selectAllOnceClicked(holding region: String) {
    RunLoop.main.perform(inModes: [.default]) {
        MainActor.assumeIsolated {
            let editors = NSApp.windows.lazy.compactMap { $0.firstResponder as? NSTextView }
            editors.first { $0.isFieldEditor && $0.string == region }?.selectAll(nil)
        }
    }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

extension View {
    /// While `active`, a paste into the box with the keyboard, by ⌘V, Edit,
    /// Paste or the box's own menu, replaces all it holds rather than going
    /// in at the caret: all of it is selected just before the paste lands,
    /// so Undo puts it back.
    func pasteReplacesAll(while active: Bool) -> some View {
        modifier(PasteReplacesAll(active: active))
    }
}

private struct PasteReplacesAll: ViewModifier {
    let active: Bool

    @MainActor private final class Watch {
        var observer: NSObjectProtocol?
        /// The box's window, key as the box took the keyboard.
        weak var window: NSWindow?
    }
    @State private var watch = Watch()

    func body(content: Content) -> some View {
        let watch = watch
        content
            .onChangeOf(active, initial: true) { _, on in
                if on, watch.observer == nil {
                    watch.window = NSApp.keyWindow
                    // Posted as a menu item's action is sent, chosen or by
                    // its key, so before the paste reaches the box.
                    watch.observer = NotificationCenter.default.addObserver(
                        forName: NSMenu.willSendActionNotification, object: nil, queue: nil) { note in
                        // Posted on the main thread, where the item is used.
                        nonisolated(unsafe) let item = note.userInfo?["MenuItem"] as? NSMenuItem
                        MainActor.assumeIsolated {
                            let action = item?.action
                            // Into the box alone, not a sheet's box typed in
                            // while this one keeps the keyboard of its window.
                            guard action == #selector(NSText.paste(_:)) || action == #selector(NSTextView.pasteAsPlainText(_:)),
                                  let window = watch.window, window.isKeyWindow,
                                  let editor = window.firstResponder as? NSTextView, editor.isFieldEditor
                            else { return }
                            editor.selectAll(nil)
                        }
                    }
                } else if !on, let observer = watch.observer {
                    NotificationCenter.default.removeObserver(observer)
                    watch.observer = nil
                }
            }
            .onDisappear {
                if let observer = watch.observer { NotificationCenter.default.removeObserver(observer) }
                watch.observer = nil
            }
    }
}

/// Suggestions under a search box, in a panel that never takes the keys. A
/// popover took keyboard focus from its box on some versions of macOS, so the
/// box could be neither typed in nor cleared.
@MainActor
final class SuggestionsPanel: NSPanel {
    static let shared = SuggestionsPanel()

    @MainActor @Perceptible final class Items {
        var suggestions: [Suggestion] = []
        var highlighted: Int?
        var choose: (String) -> Void = { _ in }
    }
    private let items = Items()
    /// The box it is showing for.
    private var owner: String?

    private init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = true
        contentView = ClickThroughHost(rootView: SuggestionList(items: items))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static var rowHeight: CGFloat { 24 * Theme.uiScale }

    func show(_ suggestions: [Suggestion], highlighted: Int?, under box: NSRect, width: CGFloat, over window: NSWindow,
              for owner: String, choose: @escaping (String) -> Void) {
        items.suggestions = suggestions
        items.highlighted = highlighted
        items.choose = choose
        self.owner = owner
        let height = CGFloat(suggestions.count) * Self.rowHeight + 8
        setFrame(NSRect(x: box.minX, y: box.minY - height - 3, width: width, height: height), display: true)
        if parent !== window {
            parent?.removeChildWindow(self)
            window.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
    }

    func hide(from owner: String) {
        guard self.owner == owner else { return }
        self.owner = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    /// Whether the list is up, what it holds and which is highlighted, and
    /// choosing one of it as a click on it does, for a tour.
    var isShowingList: Bool { isVisible && owner != nil }
    var shownLabels: [String] { items.suggestions.map(\.label) }
    var highlightedIndex: Int? { items.highlighted }
    func chooseShown(at index: Int) -> Bool {
        guard isShowingList, items.suggestions.indices.contains(index) else { return false }
        items.choose(items.suggestions[index].id)
        return true
    }
}

/// A hosting view a click goes straight through to, in a panel never key.
private final class ClickThroughHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct SuggestionList: View {
    @Perception.Bindable var items: SuggestionsPanel.Items

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                WithPerceptionTracking {
                    Button { items.choose(suggestion.id) } label: {
                        HStack {
                            Text(suggestion.label)
                                .font(.ui(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.swiftUIText)
                            Spacer()
                            Text(suggestion.detail)
                                .panelNote()
                        }
                        .padding(.horizontal, 8)
                        .frame(height: SuggestionsPanel.rowHeight)
                        .background(index == items.highlighted ? Theme.swiftUIChipFill : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { if $0 { items.highlighted = index } }
                }
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .cardChrome(cornerRadius: 7)
    }
}



extension Notification.Name {
    static let rexOpenFiles = Notification.Name("rex.openFiles")
    static let rexOpenTrack = Notification.Name("rex.openTrack")
    static let rexOpenURL = Notification.Name("rex.openURL")
    static let rexGoToRegion = Notification.Name("rex.goToRegion")
    static let rexSlice = Notification.Name("rex.slice")
    static let rexLocations = Notification.Name("rex.locations")
    static let rexClearSelection = Notification.Name("rex.clearSelection")
    static let rexShowPanel = Notification.Name("rex.showPanel")
    static let rexLoadGenome = Notification.Name("rex.loadGenome")
    static let rexLoadGenomeURL = Notification.Name("rex.loadGenomeURL")
    /// Files handed to REX while it runs, from Finder or its icon.
    static let rexOpenPending = Notification.Name("rex.openPending")
}

extension Array {
    /// Index that yields nil rather than trapping, for neighbour lookups.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension BrowserModel {
    /// The widest the name column goes, fitted or dragged.
    static let widestGutter: CGFloat = 480

    /// Widens the name column to show a BAM's whole name, up to where the
    /// reads would be left too little of the window.
    func fitGutter(to name: String) {
        let font = Fonts.system(11, .medium)
        // The name, its row's padding either side and the reorder controls.
        let wanted = ((name as NSString).size(withAttributes: [.font: font]).width + 40).rounded(.up)
        gutterWidth = max(gutterWidth, min(Self.widestGutter, wanted))
    }
}
