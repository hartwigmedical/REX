import AppKit
import Perception
import UniformTypeIdentifiers
import GBCore

// MARK: - A tab as a session keeps it

extension BrowserModel {
    /// This tab as a session keeps it, and what had to be left out: a signed
    /// URL is a credential, so it is never written to disk.
    func sessionTab() -> (tab: Session.Tab, leftOut: [String]) {
        var tab = Session.Tab()
        var leftOut: [String] = []
        func kept(_ path: String, _ index: String? = nil) -> Bool {
            guard Session.canKeep(path), index.map(Session.canKeep) ?? true else {
                leftOut.append(RemoteRequest.redacted(path))
                return false
            }
            return true
        }

        // Each track by a name that outlives the run, its file's place in
        // the session's lists.
        var keys: [TrackKind: String] = [.sequence: "sequence", .genes: "genes"]
        var bams: [UUID: Int] = [:]
        // A file written over since it was opened is kept as the new file,
        // which opening the session reads, not as the reads it had.
        for source in sources where source.changedOnDisk == nil && kept(source.path, source.indexPath) {
            bams[source.id] = tab.bams.count
            keys[.coverage(source.id)] = "coverage \(tab.bams.count)"
            keys[.alignments(source.id)] = "alignments \(tab.bams.count)"
            var file = Session.File(path: source.path, index: source.indexPath)
            file.name = trackNames[source.path]
            tab.bams.append(file)
        }
        for id in settings.trackOrder.compactMap(\.variantId) {
            guard let track = variantTracks[id], kept(track.path) else { continue }
            keys[.variants(id)] = "variants \(tab.variants.count)"
            var file = Session.File(path: track.path)
            file.name = trackNames[track.path]
            tab.variants.append(file)
        }
        for id in settings.trackOrder.compactMap(\.featureId) {
            guard let track = featureTracks[id], kept(track.table.path) else { continue }
            keys[.features(id)] = "table \(tab.tables.count)"
            tab.tables.append(Session.Table(file: Session.File(path: track.table.path), name: track.name,
                                            layout: track.layout, columns: track.table.columns))
        }
        if let fusionsFile, kept(fusionsFile) { tab.fusions = Session.File(path: fusionsFile) }
        if showsTracks, !referencePathInUse.isEmpty { tab.reference = Session.File(path: referencePathInUse) }

        tab.tracks = settings.trackOrder.compactMap { keys[$0] }
        for kind in settings.trackOrder {
            guard let key = keys[kind] else { continue }
            if let height = settings.trackHeights[kind.id] { tab.heights[key] = Double(height) }
            if let share = settings.trackShares[kind.id] { tab.shares[key] = Double(share) }
        }

        if !sources.isEmpty { tab.locus = locus }
        tab.build = build?.rawValue
        tab.compare = compareLocus
        tab.compareSplit = compareLocus == nil ? nil : Double(compareSplit)
        tab.structuralVariant = activeStructuralVariant.map {
            Session.Event(id: $0.id, contig: $0.start.contig, position: $0.start.position)
        }
        // One made up by hand is in no file to be found again.
        tab.fusion = activeFusion.flatMap {
            $0.isFabricated ? nil : Session.Event(id: $0.id, contig: $0.up.chromosome, position: $0.up.position)
        }
        tab.markers = markers.map { Session.Marker(contig: $0.contig, position: $0.position) }
        tab.display = sessionDisplay
        tab.rules = rules
        tab.highlighted = settings.highlighted.sorted().map(Session.hex)
        tab.selection = selectedNames.filter { !$0.name.isEmpty }.map {
            Session.Pick(name: $0.name, locus: $0.places.first.map { "\($0.contig):\(Coordinates.grouped($0.start + 1))" } ?? "",
                         bam: $0.source,
                         position: $0.record.map { Int($0.position) }, flag: $0.record.map { Int($0.flag) },
                         cigar: $0.record?.cigar)
        }
        tab.selected = settings.selected.sorted().map(Session.hex)
        tab.selectionGrabsMates = settings.selectionGrabsMates
        if let read = selectedRead, let source = selectedReadSource, let bam = bams[source] {
            tab.read = Session.Read(bam: bam, name: read.name, position: read.position, flag: Int(read.flag),
                                    cigar: selectedReadRecord?.cigar)
        }
        tab.trace = trace?.name
        tab.panel = openPanel?.caseName
        tab.panelWidth = Double(panelWidth)
        tab.railWidth = Double(railWidth)
        tab.gutterWidth = Double(gutterWidth)
        tab.realignReference = settings.realignReference.isEmpty ? nil : settings.realignReference
        return (tab, leftOut)
    }

    private var sessionDisplay: Session.Display {
        var display = Session.Display()
        display.bases = settings.baseDisplay.caseName
        display.mismatches = settings.mismatchStyle.caseName
        display.shadeByQuality = settings.shadeByQuality
        display.shadeBy = settings.shadeBy.caseName
        // For a REX from before Shade by, whose shading was a switch.
        display.shadeByMappingQuality = settings.shadesByMappingQuality
        display.inspectsOnHover = settings.inspectsOnHover
        display.readCard = settings.showsReadCard
        display.depthCounts = settings.showsDepthCounts
        display.expandsInsertions = settings.expandsInsertions
        display.expandsVdjGenes = settings.expandsVdjGenes
        display.colourBy = settings.colourBy.caseName
        display.rowHeight = settings.rowHeight.caseName
        display.focus = settings.focusMode.caseName
        display.pairs = settings.viewAsPairs
        display.softClips = settings.showSoftClips
        display.clipDetail = settings.clipDetail.caseName
        display.cursorLine = settings.showCursorLine
        display.reverseStrand = showReverseStrand
        return display
    }

    /// How a saved tab drew its reads. A choice this REX does not know keeps
    /// its default.
    private func apply(_ display: Session.Display) {
        if let value = ViewSettings.BaseDisplay.caseNamed(display.bases) { settings.baseDisplay = value }
        if let value = ViewSettings.MismatchStyle.caseNamed(display.mismatches) { settings.mismatchStyle = value }
        if let value = display.shadeByQuality { settings.shadeByQuality = value }
        if let value = display.inspectsOnHover { settings.inspectsOnHover = value }
        if let value = display.readCard { settings.showsReadCard = value }
        if let value = display.depthCounts { settings.showsDepthCounts = value }
        if let value = display.expandsInsertions { settings.expandsInsertions = value }
        if let value = display.expandsVdjGenes { settings.expandsVdjGenes = value }
        if let value = ViewSettings.ColourBy.caseNamed(display.colourBy) { settings.colourBy = value }
        // Mapping quality was a Colour by until Shade by took it over: the
        // strand colours, shaded, as it drew.
        let colouredByQuality = display.colourBy == "mappingQuality"
        if colouredByQuality { settings.colourBy = .strand }
        if let value = ViewSettings.ShadeBy.caseNamed(display.shadeBy) {
            settings.shadeBy = value
        } else if let shaded = display.shadeByMappingQuality {
            settings.shadeBy = shaded || colouredByQuality ? .mappingQuality : .none
        }
        if let value = ViewSettings.RowHeight.caseNamed(display.rowHeight) { settings.rowHeight = value }
        if let value = ViewSettings.FocusMode.caseNamed(display.focus) { settings.focusMode = value }
        if let value = display.pairs { settings.viewAsPairs = value }
        if let value = display.softClips { settings.showSoftClips = value }
        if let value = ViewSettings.ClipDetail.caseNamed(display.clipDetail) { settings.clipDetail = value }
        if let value = display.cursorLine { settings.showCursorLine = value }
        if let value = display.reverseStrand { showReverseStrand = value }
    }

    /// A view `REX view` asked for: how it draws first, so the reads come as
    /// asked, then its files, opened at its place, then its reference and its
    /// line, on the BAM's own name for the contig, once the first is open. In
    /// a tab showing its BAMs already, it goes to its place instead.
    ///
    /// Only what it names changes, for every tab: what was set in REX stays,
    /// where every call put the filter, order and colour rules back to their
    /// defaults.
    func apply(_ request: ViewRequest, asker: String = "REX view") {
        var asked = rules
        if let key = request.sortKey { asked.sortKey = key }
        if let tag = request.sortTag { asked.sortTag = tag }
        if let group = request.groupBy { asked.groupBy = group }
        if let mapq = request.minimumMappingQuality { asked.filter.minimumMappingQuality = mapq }
        if let shown = request.showsDuplicates { asked.filter.hideDuplicates = !shown }
        if let tagRules = request.tagRules { asked.tagRules = tagRules }
        rules = asked
        if let scheme = request.colourBy.flatMap({ CommandLineView.colours[$0] }) { settings.colourBy = scheme }
        if let shade = request.shadeBy.flatMap({ CommandLineView.shades[$0] }) { settings.shadeBy = shade }
        if let pairs = request.viewAsPairs { settings.viewAsPairs = pairs }
        if let height = request.rowHeight.flatMap(ViewSettings.RowHeight.caseNamed) { settings.rowHeight = height }
        var first: Task<Void, Never>?
        for file in request.files {
            if CommandLineView.isVariants(file) {
                if !variantTracks.values.contains(where: { $0.path == file }) { openVariants(path: file) }
            } else if !liveSources.contains(where: { $0.path == file }) {
                let task = open(path: file, indexPath: request.indexes[file], at: request.locus ?? "", base: .one)
                if first == nil { first = task }
            }
        }
        if first == nil, !contigs.isEmpty, let locus = request.locus { goCountingFromOne(to: locus) }
        log.info("view", "opened by \(asker), \(counted(request.files.count, "file"))")
        Task {
            await first?.value
            if let reference = request.reference, reference != self.referencePathInUse {
                self.loadReference(path: reference)
            }
            if let asked = request.build, let build = self.build, build.rawValue != asked {
                self.diagnostics.record(.warning, what: "Not the genome \(asker) named",
                                        detail: "It named GRCh\(asked), and the reads are on GRCh\(build.rawValue).",
                                        remedy: "They are shown against GRCh\(build.rawValue), the build their contigs match.")
            }
            if let compare = request.compare { self.openCompare(compare, base: .one) }
            // Each line on its own base, so lines a base apart all stay.
            for line in [request.line].compactMap({ $0 }) + (request.lines ?? []) {
                guard let colon = line.lastIndex(of: ":"), let position = Int(line[line.index(after: colon)...]),
                      position > 0 else { continue }
                let named = String(line[..<colon])
                let contig = ContigNames.spellings(of: named).first { name in self.contigs.contains { $0.name == name } }
                    ?? named
                self.pinMarker(at: position - 1, in: Locus(contig: contig, start: position - 1, end: position))
            }
        }
    }

    /// Whether these BAMs and CRAMs, and no others, are open here, none
    /// still opening: a tab REX view goes to rather than opening them again.
    func showsOnly(_ reads: Set<String>) -> Bool {
        !reads.isEmpty && opening.isEmpty && Set(sources.map(\.path)) == reads
    }

    /// A region or a position counted from 1, as REX view counts them, or
    /// else a gene, as the region box takes one.
    private func goCountingFromOne(to text: String) {
        if let asked = Locus.parse(text, base: .one, contigLength: { name in
            self.contigs.first { $0.name == name }?.length
        }) {
            jump(to: asked)
        } else {
            goToAnything(text)
        }
    }

    /// Fills this tab, new and empty, from a saved one: how it draws first,
    /// then its files, then where it stood and what it marked. A file no
    /// longer where the session says is reported in Problems, as any open is.
    func restore(_ tab: Session.Tab, from folder: String) async {
        apply(tab.display)
        rules = tab.rules
        settings.highlighted = Set(tab.highlighted.compactMap(Session.hash))
        settings.selectionGrabsMates = tab.selectionGrabsMates
        settings.realignReference = tab.realignReference ?? ""
        if let width = tab.panelWidth { panelWidth = CGFloat(width) }
        if let width = tab.railWidth { railWidth = CGFloat(width) }

        // The reference before the reads, so a CRAM decodes against it. The
        // one Settings names is found by the first BAM's open, so only another
        // is loaded here. A session's choice belongs to this tab alone.
        if let reference = tab.reference?.located(from: folder).path, reference != referencePathInUse,
           tab.bams.isEmpty || (reference != preferences.referencePath && !preferences.referencePaths.values.contains(reference)) {
            if BamReader.isRemote(reference) || FileManager.default.fileExists(atPath: reference) {
                loadReference(path: reference, remember: false)
            } else {
                diagnostics.record(.warning, what: "The session's reference is not on this Mac",
                                   detail: "\(URL(fileURLWithPath: reference).lastPathComponent) is not where the session says.",
                                   remedy: "Load the genome from the File menu.", reference: reference)
            }
        }

        let bams = tab.bams.map { $0.located(from: folder) }
        let start = tab.locus?.regionString ?? ""
        for (bam, saved) in zip(bams, tab.bams) {
            if let name = saved.name { trackNames[bam.path] = name }
            open(path: bam.path, indexPath: bam.index, at: start)
        }
        for saved in tab.variants { if let name = saved.name { trackNames[saved.located(from: folder).path] = name } }
        let variants = tab.variants.map { $0.located(from: folder).path }
        let loads = variants.compactMap { openVariants(path: $0) }
            + [tab.fusions.flatMap { loadFusions(path: $0.located(from: folder).path) }].compactMap { $0 }
        var tables: [UUID?] = []
        for table in tab.tables {
            tables.append(await addFeatureTrack(path: table.file.located(from: folder).path, name: table.name) {
                table.layout(over: $0.columns)
            })
        }
        for load in loads { await load.value }
        // Each open gives up on its own, a URL after a minute.
        await wait(seconds: 120) { self.opening.isEmpty }

        // The tracks in their saved order, each file's by what it is now.
        var kinds: [String: TrackKind] = ["sequence": .sequence, "genes": .genes]
        for (index, bam) in bams.enumerated() {
            guard let source = sources.first(where: { $0.path == bam.path }) else { continue }
            kinds["coverage \(index)"] = .coverage(source.id)
            kinds["alignments \(index)"] = .alignments(source.id)
        }
        for (index, path) in variants.enumerated() {
            if let id = variantTracks.first(where: { $0.value.path == path })?.key { kinds["variants \(index)"] = .variants(id) }
        }
        for (index, id) in tables.enumerated() {
            if let id { kinds["table \(index)"] = .features(id) }
        }
        var seen = Set<TrackKind>()
        let saved = tab.tracks.compactMap { kinds[$0] }.filter { seen.insert($0).inserted }
        if !saved.isEmpty {
            // A track the session left out, as a coverage row taken away, stays out.
            let named = Set(kinds.values)
            settings.trackOrder = saved + settings.trackOrder.filter { !named.contains($0) }
        }
        func byTrack(_ saved: [String: Double]) -> [String: CGFloat] {
            Dictionary(saved.compactMap { key, value in kinds[key].map { ($0.id, CGFloat(value)) } },
                       uniquingKeysWith: { first, _ in first })
        }
        settings.trackHeights = byTrack(tab.heights)
        settings.trackShares = byTrack(tab.shares)
        // After the opens, which fit it to the names.
        if let width = tab.gutterWidth { gutterWidth = CGFloat(width) }

        let picks = tab.selection.map { pick -> SelectedRead in
            let hash = NameHash.of(pick.name)
            let record = pick.position.flatMap { position in
                pick.flag.map { AlignmentWindow.RecordKey(nameHash: hash, position: Int32(clamping: position),
                                                          flag: UInt16(clamping: $0), cigar: pick.cigar ?? 0) }
            }
            return SelectedRead(hash: hash, name: pick.name, source: pick.bam, record: record,
                                places: Locus.base(pick.locus).map { [$0] } ?? [])
        }
        restoreMarks(markers: tab.markers.map { Marker(contig: $0.contig, position: $0.position) },
                     selection: picks, selected: Set(tab.selected.compactMap(Session.hash)),
                     structuralVariant: tab.structuralVariant, fusion: tab.fusion)
        guard showsTracks else { return }

        // Packed again with what the session lights up, at the place it stood.
        if let saved = tab.locus, locus != saved { jump(to: saved) } else { reload() }
        // Opened after the marks, so the right half packs with them too.
        if let compare = tab.compare {
            compareSplit = CGFloat(tab.compareSplit ?? 0.5)
            openCompare(compare)
        }

        let inspected = inspections
        if let read = tab.read, bams.indices.contains(read.bam),
           let source = sources.first(where: { $0.path == bams[read.bam].path }) {
            await wait(seconds: 60) { !self.isLoading && self.renderedLocus == self.locus }
            await wait(seconds: 60) { self.compareLocus == nil || self.compareRenderedLocus == self.compareLocus }
            let hash = NameHash.of(read.name)
            func find(_ window: AlignmentWindow?) -> Int? {
                guard let window else { return nil }
                let named = (0..<window.count).filter { window.nameHash[$0] == hash && Int(window.flag[$0]) == read.flag }
                let there = named.filter { Int(window.start[$0]) == read.position }
                return there.first { window.recordKey($0).cigar == read.cigar } ?? there.first ?? named.first
            }
            if let index = find(source.window) {
                inspect(sourceId: source.id, index: index)
            } else if let index = find(source.compareWindow) {
                inspect(sourceId: source.id, index: index, side: .right)
            }
        }
        if let name = tab.trace { buildTrace(forReadNamed: name) }

        // The panel last, once the read is in: opening one shows the Read pane.
        if tab.read != nil {
            await wait(seconds: 30) { self.inspections != inspected }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let panel = SidePanel.caseNamed(tab.panel)
        openPanel = panel.flatMap { SidePanel.parked.contains($0) || ($0 == .read && selectedRead == nil) ? nil : $0 }
    }

    /// Until `done`, or for `seconds` at most.
    private func wait(seconds: Double, until done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

// MARK: - The workspace as a session

extension Workspace {
    /// Every tab as a session keeps it, and what had to be left out.
    func session() -> (session: Session, leftOut: [String]) {
        let parts = tabs.map { $0.sessionTab() }
        return (Session(activeTab: activeIndex, tabs: parts.map(\.tab)), parts.flatMap(\.leftOut))
    }

    /// Opens a session in place of the tabs open, each tab made anew and
    /// filled from it, all at once. Done when every tab is.
    func open(_ session: Session, from folder: String) -> Task<Void, Never>? {
        guard !session.tabs.isEmpty else { return nil }
        // The theme is the person's, not the session's.
        let theme = active.settings.themeMode
        // Every tab with the front tab's look, as one look holds for every
        // tab: a session saved before that gave each its own.
        let tabs = Array(session.tabs.prefix(Self.most))
        let front = tabs[min(max(0, session.activeTab), tabs.count - 1)]
        let saved = tabs.map { Self.alike($0, front) }
        let made = saved.map { _ in BrowserModel() }
        for tab in made { tab.settings.themeMode = theme }
        replaceTabs(with: made, active: session.activeTab)
        return Task {
            await withTaskGroup(of: Void.self) { group in
                for (tab, saved) in zip(made, saved) {
                    group.addTask { await tab.restore(saved, from: folder) }
                }
            }
        }
    }

    /// A saved tab with another's look, BrowserModel.Look as a session keeps
    /// it, and its own place, files, focus and grouping.
    private static func alike(_ tab: Session.Tab, _ front: Session.Tab) -> Session.Tab {
        var alike = tab
        alike.display = front.display
        alike.display.expandsVdjGenes = tab.display.expandsVdjGenes
        alike.display.focus = tab.display.focus
        alike.display.reverseStrand = tab.display.reverseStrand
        alike.rules = front.rules
        alike.rules.groupBy = tab.rules.groupBy
        return alike
    }
}

// MARK: - Session files

/// Sessions saved where the person chooses, and the one REX keeps for itself:
/// the tabs as they were when it last quit, or before a session took their
/// place.
@MainActor
enum Sessions {
    static let type = UTType(filenameExtension: Session.fileExtension, conformingTo: .json) ?? .json

    static var last: URL {
        URL.applicationSupportDirectory.appendingPathComponent("REX/Sessions/Last.\(Session.fileExtension)")
    }

    /// Save Session: where these tabs were last saved or opened from, or
    /// else a new file. A .rexsession opened from before stays as it was, and
    /// the session goes to an .xml, which IGV opens too.
    static func save(_ workspace: Workspace) {
        if let path = workspace.sessionPath, (path as NSString).pathExtension.lowercased() == Session.sharedExtension {
            save(workspace, to: URL(fileURLWithPath: path))
        } else {
            saveAs(workspace)
        }
    }

    static func saveAs(_ workspace: Workspace) {
        let panel = NSSavePanel()
        panel.title = "Save Session"
        panel.message = "An IGV session: IGV opens the tab in front, on any computer, and REX every tab with its "
            + "files, place, tracks and settings. Signed URLs are left out."
        panel.allowedContentTypes = [.xml]
        panel.canCreateDirectories = true
        // A time, never a BAM's name, which can be a sample's.
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm"
        panel.nameFieldStringValue = "REX session \(stamp.string(from: Date())).\(Session.sharedExtension)"
        if let path = workspace.sessionPath {
            panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent()
        }
        panel.runOnREX { response in
            guard response == .OK, let url = panel.url else { return }
            save(workspace, to: url)
        }
    }

    static func save(_ workspace: Workspace, to url: URL) {
        let (session, leftOut) = workspace.session()
        let model = workspace.active
        do {
            try session.write(to: url.path)
        } catch {
            model.diagnostics.record(error, what: "Could not save the session", reference: url.lastPathComponent)
            return
        }
        workspace.sessionPath = url.path
        SessionHistory.shared.remember(url.path)
        model.log.info("session", "saved \(url.lastPathComponent), \(counted(session.tabs.count, "tab"))")
        model.status = "Saved \(url.lastPathComponent)"
        if !leftOut.isEmpty {
            model.diagnostics.record(.note, what: "Left out of the session: \(counted(leftOut.count, "signed URL"))",
                                     detail: "A signed URL's signature is a credential, so it is never written to disk.",
                                     remedy: "Open it again from Open URL once the session is open.")
        }
    }

    static func choose(into workspace: Workspace) {
        let panel = NSOpenPanel()
        panel.message = "Choose a session: one REX saved, or IGV's, its desktop .xml or IGV-Web's .json."
        panel.allowedContentTypes = [type, .xml, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.runOnREX { response in
            guard response == .OK, let url = panel.url else { return }
            openAny(url, into: workspace)
        }
    }

    /// Whether a file is IGV's session without REX's part in it, such as
    /// a portal hands out, which opens as a tab of its own.
    static func isIGVsOwn(_ url: URL) -> Bool {
        IGVSession.isSession(path: url.path) && (try? IGVSession.read(from: url.path))?.rex == nil
    }

    /// Opens a session of either kind: one REX saved, an .xml or a
    /// .rexsession, in place of the tabs open, every tab as it was; or IGV's
    /// own .xml as a tab of its own.
    @discardableResult
    static func openAny(_ url: URL, into workspace: Workspace) -> Task<Void, Never>? {
        guard !isIGVsOwn(url) else {
            openIGV(url, into: workspace)
            return nil
        }
        return open(url, into: workspace)
    }

    /// Opens a session in place of the tabs open, which are kept first as the
    /// last session, so Reopen Last Session brings them back.
    @discardableResult
    static func open(_ url: URL, into workspace: Workspace) -> Task<Void, Never>? {
        let session: Session
        do {
            session = try Session.read(from: url.path)
        } catch {
            workspace.active.diagnostics.record(error, what: "Could not open \(url.lastPathComponent)",
                                                remedy: "Check it is a session REX saved.")
            return nil
        }
        guard !session.tabs.isEmpty else {
            workspace.active.status = "\(url.lastPathComponent) holds no tabs"
            return nil
        }
        // Read before the last session is written, as reopening it writes it.
        saveLast(workspace)
        let isLast = url.standardizedFileURL == last.standardizedFileURL
        let task = workspace.open(session, from: url.deletingLastPathComponent().path)
        // Save Session writes a file the person chose, never REX's own.
        workspace.sessionPath = isLast ? nil : url.path
        if !isLast { SessionHistory.shared.remember(url.path) }
        let model = workspace.active
        model.log.info("session", "opened \(isLast ? "the last session" : url.lastPathComponent), "
                       + counted(session.tabs.count, "tab"))
        if session.version > Session.currentVersion {
            model.diagnostics.record(.note, what: "This session was saved by a newer REX",
                                     detail: "What this REX does not know of it is left out.",
                                     remedy: "Update REX from the REX menu.")
        }
        return task
    }

    /// What `REX view` asked for: in the tab showing its BAMs and no others,
    /// the one in front first, else in this tab while it is empty, else in a
    /// new one. The request is REX's own, in its own folder, and goes once read.
    static func openView(_ url: URL, into workspace: Workspace) {
        let request: ViewRequest
        do {
            request = try ViewRequest.read(from: url.path)
        } catch {
            workspace.active.diagnostics.record(error, what: "Could not open \(url.lastPathComponent)",
                                                remedy: "Run REX view again.")
            return
        }
        if url.deletingLastPathComponent().standardizedFileURL.path == ViewRequest.folder.standardizedFileURL.path {
            try? FileManager.default.removeItem(at: url)
        }
        guard showTab(for: request, in: workspace, asker: "REX view") else { return }
        workspace.active.apply(request)
    }

    /// An IGV session, IGV desktop's .xml or IGV-Web's .json: its BAMs, CRAMs
    /// and VCFs open as REX view opens them, and in the tab it would, at its
    /// locus and its second beside it, its BEDs and tables as tracks, each
    /// named as the session names it, its regions as lines and its reads
    /// drawn as it drew them. Problems says what in it REX does not read or
    /// draw.
    static func openIGV(_ url: URL, into workspace: Workspace) {
        let session: IGVSession
        do {
            session = try IGVSession.read(from: url.path)
        } catch {
            workspace.active.diagnostics.record(error, what: "Could not open \(url.lastPathComponent)",
                                                remedy: "Check it is a session IGV saved.")
            return
        }
        let request = session.viewRequest
        if !session.withoutPath.isEmpty {
            workspace.active.diagnostics.record(.note, what: "The IGV session gives no path for "
                                                    + session.withoutPath.joined(separator: ", "),
                                                detail: "It names the file, or only its index, without its path or URL, "
                                                    + "so neither REX nor IGV can open it.",
                                                remedy: "Download the session again, or ask whoever made it for one "
                                                    + "with the file's URL in it.")
        }
        guard !request.files.isEmpty || !session.featureTracks.isEmpty else {
            workspace.active.status = "\(url.lastPathComponent) opens no BAM, CRAM, VCF, BED or table"
            return
        }
        guard showTab(for: request, in: workspace, asker: "the IGV session") else { return }
        let model = workspace.active
        if request.locus != nil, request.compare == nil, model.compareLocus != nil {
            model.closeCompare()
        }
        model.trackNames.merge(session.names) { _, named in named }
        model.apply(request, asker: "the IGV session")
        for track in session.featureTracks {
            Task { await model.addFeatureTrack(path: track.path, name: track.name ?? "") { FeatureLayout.guess(for: $0) } }
        }
        if !session.skipped.isEmpty {
            let names = session.skipped.map { BamReader.isRemote($0.path) ? RemoteRequest.redacted($0.path)
                                                                       : URL(fileURLWithPath: $0.path).lastPathComponent }
            model.diagnostics.record(.note, what: "The IGV session names files REX does not read",
                                     detail: names.joined(separator: ", "),
                                     remedy: "REX opens a session's BAMs, CRAMs, VCFs, BEDs and tables, not bigWig, "
                                         + "bigBed, TDF or wig.")
        }
        if !session.notShown.isEmpty {
            model.diagnostics.record(.note, what: "The IGV session asks for what REX does not show",
                                     detail: session.notShown.joined(separator: "; "),
                                     remedy: "The reads are drawn as REX last drew them for these.")
        }
    }

    /// The tab a view's files go to: the one showing those BAMs and no others,
    /// the one in front first, else this tab while it is empty, else a new
    /// one. False when every tab is taken.
    private static func showTab(for request: ViewRequest, in workspace: Workspace, asker: String) -> Bool {
        let reads = Set(request.files.filter { !CommandLineView.isVariants($0) })
        let showing = workspace.tabs.indices.filter { workspace.tabs[$0].showsOnly(reads) }
        if let tab = showing.first(where: { $0 == workspace.activeIndex }) ?? showing.first {
            workspace.activeIndex = tab
        } else if !workspace.active.sources.isEmpty || !workspace.active.opening.isEmpty {
            guard workspace.canAddTab else {
                workspace.active.status = "\(Workspace.most) tabs are open: close one for the view \(asker) asked for"
                return false
            }
            workspace.addTab(duplicating: workspace.active)
        }
        return true
    }

    /// Keeps the tabs as REX's own last session, when anything is open in
    /// them: at quit, and before a session takes their place. Never in a
    /// tour, which runs while someone else is using the machine.
    static func saveLast(_ workspace: Workspace) {
        guard !Tour.isActive, workspace.tabs.contains(where: { !$0.sources.isEmpty }) else { return }
        try? FileManager.default.createDirectory(at: last.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? workspace.session().session.write(to: last.path)) != nil else { return }
        SessionHistory.shared.hasLast = true
    }
}

/// The sessions the File menu offers again, observed so the menu follows.
/// Kept in the tour's own defaults during a tour.
@MainActor
@Perceptible
final class SessionHistory {
    static let shared = SessionHistory()
    private static let key = "RecentSessions"
    private static let most = 8

    private(set) var recent: [String]
    var hasLast: Bool

    private init() {
        recent = Tour.defaults.stringArray(forKey: Self.key) ?? []
        hasLast = !Tour.isActive && FileManager.default.fileExists(atPath: Sessions.last.path)
    }

    /// The ones still there.
    var available: [String] { recent.filter { FileManager.default.fileExists(atPath: $0) } }

    func remember(_ path: String) {
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        recent = Array(recent.prefix(Self.most))
        Tour.defaults.set(recent, forKey: Self.key)
    }

    func clear() {
        recent = []
        Tour.defaults.removeObject(forKey: Self.key)
    }
}
