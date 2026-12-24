import Foundation
import Perception
import os
import GBCore

/// A count and its noun, the noun plural unless the count is one, where
/// a "(s)" made every message say "1 BAM(s)".
func counted(_ count: Int, _ noun: String) -> String {
    "\(Coordinates.grouped(count)) \(noun)\(count == 1 ? "" : "s")"
}

@MainActor
@Perceptible
final class BrowserModel {

    private(set) var sources: [BamSource] = []
    /// This tab's BAMs and CRAMs, and the indexes named for them.
    var ownFiles: [String] { sources.flatMap { [$0.path, $0.indexPath].compactMap { $0 } } }
    /// Every tab's, which nothing is ever written over: a writer that asked
    /// about its own tab's alone could replace a BAM open in another.
    var openFiles: [String] { ownFiles + (Workspace.shared?.tabs.filter { $0 !== self }.flatMap(\.ownFiles) ?? []) }
    private(set) var reference: ReferenceSequence?

    private(set) var referenceBases: [UInt8]?
    private(set) var renderedLocusValue: Locus?

    var window: AlignmentWindow? { sources.first?.window }
    /// The locus actually on screen, which lags `locus` while a fetch is in flight.
    var renderedLocus: Locus { renderedLocusValue ?? locus }

    func source(_ id: UUID) -> BamSource? { sources.first { $0.id == id } }

    /// A BAM's file name in a list of those open, with as much of its folder
    /// as tells it from another of the same name.
    func shownName(of source: BamSource) -> String {
        let name = source.isRemote ? source.fileName : source.name
        func folders(_ source: BamSource) -> [Substring] { Array(source.location.split(separator: "/").dropLast()) }
        let own = folders(source)
        let others = sources.filter { $0.id != source.id && $0.fileName == source.fileName }.map(folders).filter { $0 != own }
        guard !others.isEmpty else { return name }
        let enough = (1...max(1, own.count)).first { length in
            !others.contains { $0.suffix(length) == own.suffix(length) }
        } ?? own.count
        return (own.suffix(enough) + [Substring(name)]).joined(separator: "/")
    }

    private(set) var geneCatalog: GeneCatalog?
    private(set) var exonCatalog: ExonCatalog?
    /// IMGT's VDJ genes for the build, as CIDER uses them, when REX has them.
    private(set) var vdjGenes: [Gene] = []
    private(set) var build: GenomeBuild?
    private(set) var genesInView: [(gene: Gene, transcript: Transcript?)] = []
    private(set) var variantTracks: [UUID: VariantTrack] = [:]
    /// What an IGV session called a BAM or VCF, by its path, shown in the
    /// gutter in place of the file's name and kept by Save Session.
    var trackNames: [String: String] = [:]
    private(set) var variantsInView: [UUID: [Variant]] = [:]
    var selectedVariant: Variant?

    @PerceptionIgnored private var openingVariants: [String: Task<Void, Never>] = [:]

    /// Opens a VCF or BCF as a track beneath the alignments, off the main
    /// actor: an SV caller's runs to tens of thousands of events to join.
    @discardableResult
    func openVariants(path: String) -> Task<Void, Never>? {
        let shown = BamReader.isRemote(path) ? RemoteRequest.redacted(path) : URL(fileURLWithPath: path).lastPathComponent
        // Opened twice, every event would be listed twice.
        guard !variantTracks.values.contains(where: { $0.path == path }) else {
            status = "\(shown) is already open"
            return nil
        }
        if let pending = openingVariants[path] { return pending }
        let job = activity.begin("Reading variants", detail: shown)
        let task = Task {
            defer { self.openingVariants[path] = nil }
            let outcome: Result<VariantTrack, Error>
            do {
                try await self.authoriseCloud(path: path, indexPath: nil)
                outcome = .success(try await Task.detached(priority: .userInitiated) { try VariantTrack(path: path) }.value)
            } catch {
                outcome = .failure(error)
            }
            self.activity.end(job)
            switch outcome {
            case .success(let track):
                let id = UUID()
                self.variantTracks[id] = track
                self.settings.trackOrder.append(.variants(id))
                self.gatherStructuralVariants()
                self.showWithoutBam(track.contigs, at: track.first.map { Locus(contig: $0.contig, start: $0.start, end: $0.end) })
                self.refreshVariantsInView()
                let holds = track.holds("structural variant")
                self.log.info("variants", "opened, \(holds)")
                self.status = "\(track.name), \(holds)"
                if let read = track.damagedAfter {
                    self.diagnostics.record(.warning, what: "\(shown) is damaged part way, so the rest of it is missing",
                                            detail: "Read before that: \(counted(read, "record")).",
                                            remedy: "Copy or make the file again, then open it again.", reference: shown)
                }
            case .failure(let error):
                self.diagnostics.record(error, what: "Could not open \(shown)",
                                        remedy: "Check the file is a VCF or BCF and is readable.",
                                        reference: shown, hiding: [path])
                self.status = "Could not open that VCF"
            }
        }
        openingVariants[path] = task
        return task
    }

    /// A tab with neither BAM nor track left starts again: the next track
    /// opens on its own first feature, laid out by its own contig names.
    private func forgetContigsIfEmpty() {
        if !showsTracks, opening.isEmpty { contigs = [] }
    }

    /// Whether the tab lays out its tracks: once a BAM is open, or a BED,
    /// VCF or table is with none, over the reference and genes as IGV shows
    /// one.
    var showsTracks: Bool {
        !sources.isEmpty || !featureTracks.isEmpty || !variantTracks.isEmpty || fusionsFile != nil || !fusions.isEmpty || referenceOpened
    }

    private var referenceOpened = false

    private var annotationContigs: [(name: String, length: Int)] {
        featureTracks.values.flatMap(\.contigs) + variantTracks.values.flatMap(\.contigs)
            + fusions.flatMap { [($0.up.chromosome, $0.up.position), ($0.down.chromosome, $0.down.position)] }
    }

    /// A tab's first track with no BAM: the contigs of the build, of the
    /// reference in use or GRCh38, named as the track names them, the genes
    /// of that build, and the view on the track's first feature. A track
    /// added after it, or with a BAM open, leaves the view where it is.
    private func showWithoutBam(_ added: [(name: String, length: Int)], at first: Locus?) {
        guard sources.isEmpty else { return }
        let openingFirst = contigs.isEmpty
        if openingFirst {
            if !referenceOpened, let declared = GenomeBuild.infer(contigs: added),
               let current = reference.map({ GenomeBuild.infer(contigs: $0.contigs) }) ?? nil,
               declared != current {
                reference = nil
                referencePathInUse = ""
                referenceName = ""
            }
            let referenceContigs = reference?.contigs ?? []
            let built = GenomeBuild.infer(contigs: referenceContigs.isEmpty ? added : referenceContigs)
            contigs = referenceContigs.isEmpty
                ? (built ?? .v38).chromosomes(namedLike: first?.contig ?? added.first?.name ?? "chr1")
                : referenceContigs
            build = built ?? (referenceContigs.isEmpty ? .v38 : nil)
            if annotationBuild != (build ?? .v38).rawValue { loadAnnotations() }
        }
        for contig in added {
            let (padded, overflow) = contig.length.addingReportingOverflow(500)
            let length = overflow ? contig.length : padded
            if let index = contigs.firstIndex(where: { ContigNames.spellings(of: contig.name).contains($0.name) }) {
                if reference?.length(of: contigs[index].name) == nil, contig.length > contigs[index].length {
                    contigs[index].length = max(contigs[index].length, length)
                }
            } else {
                contigs.append((contig.name, length))
            }
        }
        settings.chromosomeOfTid = contigs.map { Int8(ContigNames.chromosome($0.name) ?? 0) }
        if openingFirst {
            if let first {
                let pad = max(500, first.length / 2)
                let (end, overflow) = first.end.addingReportingOverflow(pad)
                locus = clamp(Locus(contig: viewContig(first.contig), start: max(0, first.start - pad),
                                    end: overflow ? first.end : end))
            } else if let contig = contigs.first {
                locus = Locus(contig: contig.name, start: 0, end: min(1000, contig.length))
            }
            log.info("open", "tracks without a BAM")
        }
        reload()
        if openingFirst, reference == nil { attachReference(besideBam: nil) }
    }

    // MARK: - Feature tracks

    /// Tracks made from TSVs, each by the layout its columns were given.
    private(set) var featureTracks: [UUID: FeatureTrack] = [:]
    /// A TSV read and waiting in the Tracks panel for its layout.
    private(set) var stagedTable: FeatureTable?
    /// A feature clicked in its track, and which track.
    private(set) var selectedFeature: (track: UUID, feature: FeatureTrack.Feature)?

    func featureTrack(_ id: UUID) -> FeatureTrack? { featureTracks[id] }

    /// Reads a TSV for the Tracks panel to lay out: a path, gs:// with the
    /// gcloud login, or a signed https:// URL, plain or gzipped.
    func stageFeatureTable(path text: String) {
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        let shown = BamReader.isRemote(path) ? RemoteRequest.redacted(path) : URL(fileURLWithPath: path).lastPathComponent
        let job = activity.begin("Reading a table", detail: shown)
        Task {
            let outcome: Result<FeatureTable, Error>
            do {
                try await self.authoriseCloud(path: path, indexPath: nil)
                outcome = .success(try await Task.detached(priority: .userInitiated) { try FeatureTable.load(path) }.value)
            } catch {
                outcome = .failure(error)
            }
            self.activity.end(job)
            switch outcome {
            case .success(let table):
                self.stagedTable = table
                self.status = "\(shown): \(Coordinates.grouped(table.rows.count)) rows, \(table.columns.count) columns"
            case .failure(let error):
                self.diagnostics.record(error, what: "Could not read that table", reference: shown, hiding: [path])
            }
        }
    }

    /// Puts a staged table away without making a track of it.
    func clearStagedTable() { stagedTable = nil }

    /// Lays the staged table out as a track beneath the others, off the main
    /// actor: a table can run to a million rows.
    func addFeatureTrack(layout: FeatureLayout, name: String) {
        guard let table = stagedTable else { return }
        let name = name.trimmingCharacters(in: .whitespaces)
        // Made once: the sheet that laid it out closes.
        stagedTable = nil
        Task {
            let track = await Task.detached(priority: .userInitiated) {
                FeatureTrack(table: table, layout: layout, name: name.isEmpty ? nil : name)
            }.value
            let id = UUID()
            self.featureTracks[id] = track
            self.settings.trackOrder.append(.features(id))
            self.showWithoutBam(track.contigs, at: track.first.map { Locus(contig: $0.contig, start: $0.start, end: $0.end) })
            self.log.info("features", "\(track.count) features, \(track.skipped) rows without a place")
            self.status = "\(track.name): \(Coordinates.grouped(track.count)) features"
                + (track.skipped > 0 ? ", \(Coordinates.grouped(track.skipped)) rows without a place" : "")
        }
    }

    /// Reads a table and lays it out as a track at once, by a layout worked
    /// out from its columns, as a session does without the Tracks panel.
    /// Nil when it cannot be read or laid out.
    func addFeatureTrack(path: String, name: String,
                         layout: @escaping @Sendable (FeatureTable) -> FeatureLayout?) async -> UUID? {
        let shown = BamReader.isRemote(path) ? RemoteRequest.redacted(path) : URL(fileURLWithPath: path).lastPathComponent
        let job = activity.begin("Reading a table", detail: shown)
        defer { activity.end(job) }
        let made: FeatureTrack?
        do {
            try await authoriseCloud(path: path, indexPath: nil)
            made = try await Task.detached(priority: .userInitiated) { () -> FeatureTrack? in
                let table = try FeatureTable.load(path)
                return layout(table).map { FeatureTrack(table: table, layout: $0, name: name.isEmpty ? nil : name) }
            }.value
        } catch {
            diagnostics.record(error, what: "Could not read that table", reference: shown, hiding: [path])
            return nil
        }
        guard let made else {
            diagnostics.record(.warning, what: "Could not lay out \(shown)",
                               detail: "Its columns are not the ones the session laid out.",
                               remedy: "Lay it out again from the Tracks panel.", reference: shown)
            return nil
        }
        let id = UUID()
        featureTracks[id] = made
        settings.trackOrder.append(.features(id))
        showWithoutBam(made.contigs, at: made.first.map { Locus(contig: $0.contig, start: $0.start, end: $0.end) })
        log.info("features", "\(made.count) features")
        return id
    }

    /// A feature clicked in its track, or its row in the Tracks panel:
    /// selected, and nothing else moved.
    func selectFeature(_ feature: FeatureTrack.Feature, in track: UUID) {
        selectedFeature = (track, feature)
    }

    /// A line down every track at a feature's start, and at its end when it is
    /// a range: its card's Pin its ends.
    func pinEnds(of feature: FeatureTrack.Feature) {
        let contig = viewContig(feature.contig)
        markers = [Marker(contig: contig, position: feature.start)]
            + (feature.isPoint ? [] : [Marker(contig: contig, position: feature.end)])
    }

    /// Lines at a gene's two ends, as a feature's Pin Its Ends puts them: its
    /// first base and its last are Ensembl's, counted from one.
    func pinEnds(of gene: Gene) {
        let contig = viewContig(gene.contig)
        markers = [Marker(contig: contig, position: gene.start - 1), Marker(contig: contig, position: gene.end)]
    }

    /// A feature's row, column by column, as its table has it.
    func featureRow(_ feature: FeatureTrack.Feature, in track: UUID) -> [(heading: String, value: String)] {
        guard let table = featureTracks[track]?.table, table.rows.indices.contains(feature.id) else { return [] }
        let values = table.rows[feature.id]
        return table.columns.enumerated().map { index, heading in (heading, index < values.count ? values[index] : "") }
    }

    /// Every structural variant open, track by track as they are stacked. Held
    /// rather than worked out, since the SV table reads it again and again.
    private(set) var structuralVariants: [StructuralVariant] = [] { didSet { structuralVariantRows = nil } }
    /// The SV table's rows as last sorted, and what they were sorted by: the
    /// panel is made anew each time it opens, and sorting tens of thousands
    /// of events again each time was most of the wait.
    @PerceptionIgnored var structuralVariantRows: (key: AnyHashable, rows: [StructuralVariant])?

    private func gatherStructuralVariants() {
        structuralVariants = settings.trackOrder.compactMap(\.variantId).compactMap { variantTracks[$0] }
            .flatMap(\.structuralVariants)
    }

    /// A variant clicked in its track: selected, its card shown where it is,
    /// and the view left as it was. Jumping, and splitting for far ends, came
    /// unasked; now `openVariant` does it, from Open.
    func selectVariant(_ variant: Variant) {
        selectedVariant = variant
        if let structural = variant.structural { activeStructuralVariant = structural }
    }

    /// A structural variant opened where it can be seen whole.
    func openVariant(_ variant: Variant) {
        selectedVariant = variant
        if let structural = variant.structural { showStructuralVariant(structural) }
    }

    /// Ends this far apart, or nearer, share one view.
    static let structuralVariantInOneView = 5_000

    /// Opens a structural variant with a line at each junction: in one view
    /// when its ends are near enough to share one, as a short deletion's are,
    /// else across the split, the first end on the left and the other on the
    /// right.
    func showStructuralVariant(_ variant: StructuralVariant) {
        activeStructuralVariant = variant
        let first = viewContig(variant.start.contig)
        guard let end = variant.end else {
            markers = [Marker(contig: first, position: variant.start.edge)]
            closeCompare()
            jump(to: Locus.around(variant.start.edge, on: first, span: 1200))
            return
        }
        let second = viewContig(end.contig)
        markers = [Marker(contig: first, position: variant.start.edge), Marker(contig: second, position: end.edge)]
        if end.contig == variant.start.contig, abs(end.edge - variant.start.edge) <= Self.structuralVariantInOneView {
            closeCompare()
            let (low, high) = (min(variant.start.edge, end.edge), max(variant.start.edge, end.edge))
            jump(to: Locus(contig: first, start: max(0, low - 300), end: high + 300))
        } else {
            jump(to: Locus.around(variant.start.edge, on: first, span: 1200))
            openCompare(Locus.around(end.edge, on: second, span: 1200))
        }
        log.info("variants", "showing one")
    }

    /// The structural variant on screen, marked in its table.
    private(set) var activeStructuralVariant: StructuralVariant?

    func closeVariants(id: UUID) {
        variantTracks.removeValue(forKey: id)
        variantsInView.removeValue(forKey: id)
        settings.trackOrder.removeAll { $0.variantId == id }
        gatherStructuralVariants()
        // What was open from it goes with it, rather than a card left over
        // for a file no longer there.
        if let active = activeStructuralVariant, !structuralVariants.contains(active) { activeStructuralVariant = nil }
        if let selected = selectedVariant, !variantsInView.values.contains(where: { $0.contains(selected) }) {
            selectedVariant = nil
        }
    }

    func variantTrack(_ id: UUID) -> VariantTrack? { variantTracks[id] }

    private func refreshVariantsInView() {
        let target = renderedLocus
        for (id, track) in variantTracks {
            variantsInView[id] = track.variants(in: target)
        }
    }

    var locus = Locus(contig: "chr1", start: 0, end: 1000)
    var settings = ViewSettings() {
        didSet {
            // Colour by Consensus reads the view again with the tags it needs.
            if rules.colourTags != settings.colourBy.tags { rules.colourTags = settings.colourBy.tags }
            // A sort by base reads clipped bases only while they are shown.
            if settings.showSoftClips != oldValue.showSoftClips, rules.sortKey == .base { reloadBoth() }
            shareLook(from: Look(oldValue, rules))
        }
    }
    /// Problems worth telling the user about, rather than failing silently.
    let diagnostics = Diagnostics()
    /// Work running in the background, so a long job is visible.
    let activity = Activity()
    /// A track's height: what the user dragged it to, or its own default.
    func height(of kind: TrackKind) -> CGFloat {
        settings.trackHeights[kind.id] ?? kind.fixedHeight ?? 0
    }

    func setHeight(_ value: CGFloat, of kind: TrackKind) {
        settings.trackHeights[kind.id] = value
    }

    func resetHeight(of kind: TrackKind) {
        settings.trackHeights.removeValue(forKey: kind.id)
    }

    /// A read track's share of the space the fixed tracks leave. Even until
    /// one is dragged; a track opened after that gets the average.
    func share(of kind: TrackKind) -> CGFloat {
        if let share = settings.trackShares[kind.id] { return share }
        let others = settings.trackOrder.compactMap { settings.trackShares[$0.id] }
        return others.isEmpty ? 1 : others.reduce(0, +) / CGFloat(others.count)
    }

    /// Gives the two tracks a boundary resizes new heights.
    ///
    /// A read track has no height of its own, only a share of what is left,
    /// so it gets the share that comes to that height with every other read
    /// track held at `shown`, the heights on screen when the drag began.
    func resize(_ above: TrackKind, to aboveHeight: CGFloat,
                _ below: TrackKind, to belowHeight: CGFloat,
                shown: [String: CGFloat]) {
        if above.fixedHeight != nil { settings.trackHeights[above.id] = aboveHeight }
        if below.fixedHeight != nil { settings.trackHeights[below.id] = belowHeight }
        guard above.fixedHeight == nil || below.fixedHeight == nil else { return }
        var shares: [String: CGFloat] = [:]
        for kind in settings.trackOrder where kind.fixedHeight == nil {
            shares[kind.id] = shown[kind.id] ?? share(of: kind)
        }
        if above.fixedHeight == nil { shares[above.id] = aboveHeight }
        if below.fixedHeight == nil { shares[below.id] = belowHeight }
        settings.trackShares = shares
    }

    /// Back to the defaults: a fixed track's own height, an even split for
    /// read tracks.
    func resetHeights(_ kinds: TrackKind...) {
        for kind in kinds {
            if kind.fixedHeight == nil { settings.trackShares = [:] } else { resetHeight(of: kind) }
        }
    }

    // MARK: - Coverage

    /// What one BAM's index says: reads per contig, unmapped reads, and the
    /// read length its depths are estimated with.
    struct SourceCoverage: Identifiable, Sendable {
        let id: UUID
        let name: String
        let contigs: [CoverageSurvey.ContigCoverage]
        let unplaced: Int64
    }

    /// One per BAM open, in the order they are.
    private(set) var contigCoverage: [SourceCoverage] = []
    private(set) var coverageWorking = false
    @PerceptionIgnored private var coverageSurveys = 0

    /// Runs `survey` on every BAM open at once, each on a reader of its own,
    /// and gives back what they found in the order the BAMs are.
    private func surveyEach<Found: Sendable>(
        _ survey: @escaping @Sendable (BamSource.ID, String, BamReader) throws -> Found?) async -> [Found] {
        let bams = sources.map { (id: $0.id, name: $0.fileName, key: readerKey(for: $0)) }
        return await withTaskGroup(of: (Int, Found?).self) { group in
            for (order, bam) in bams.enumerated() {
                group.addTask {
                    (order, (try? ReaderPool.shared.withReader(bam.key) { try survey(bam.id, bam.name, $0) }) ?? nil)
                }
            }
            var found: [(Int, Found?)] = []
            for await result in group { found.append(result) }
            return found.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
    }

    /// Each exon of a transcript, measured over the exon alone in every BAM
    /// open: its mean depth and the share of its bases at 20x or more, by the
    /// reads the Filter panel shows. In the background, a region at a time.
    struct ExonDepth: Sendable {
        let rank: Int
        let start: Int
        let end: Int
        let mean: Double
        let atDepth: Double
    }

    /// One BAM's exons of a transcript, or why they could not be measured.
    struct MeasuredExons: Identifiable, Sendable {
        /// The BAM's.
        let id: UUID
        var exons: [ExonDepth] = []
        var problem: String?
    }

    var coverageDepths: [Int] {
        get { Array(Set(preferences.coverageDepths.filter { $0 > 0 })).sorted() }
        set { preferences.coverageDepths = newValue }
    }

    var lowQuality: Int {
        get { preferences.lowQuality }
        set { preferences.lowQuality = min(60, max(1, newValue)) }
    }

    var exonDepth: Int {
        get { max(1, preferences.exonDepth) }
        set { preferences.exonDepth = max(1, newValue) }
    }

    /// Stops when the task asking is cancelled, for another gene or filter.
    func measureExons(of transcript: Transcript, on contig: String) async -> [MeasuredExons] {
        let bams = sources.map { (id: $0.id, key: readerKey(for: $0)) }
        let filter = rules.filter
        let exons = transcript.exons.sorted { $0.rank < $1.rank }
        let atLeast = exonDepth
        let task = Task.detached(priority: .utility) { () -> [MeasuredExons] in
            bams.map { bam in
                do {
                    return MeasuredExons(id: bam.id, exons: try ReaderPool.shared.withReader(bam.key) { reader in
                        try exons.map { exon in
                            try Task.checkCancellation()
                            // Ensembl's exons run from 1, ends included.
                            let depth = try CoverageSurvey.interval(reader: reader, contig: contig, start: exon.start - 1,
                                                                    end: exon.end, filter: filter, atLeast: atLeast)
                            return ExonDepth(rank: exon.rank, start: exon.start, end: exon.end,
                                             mean: depth.meanDepth, atDepth: depth.fractionAtLeast)
                        }
                    })
                } catch {
                    return MeasuredExons(id: bam.id, problem: "\(error)")
                }
            }
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Whole genome read counts, which the index already holds. Cheap enough
    /// to do on open, but it still runs off the main thread because a remote
    /// index has to be fetched before it can be read.
    func surveyContigCoverage() {
        guard !sources.isEmpty else { return }
        coverageWorking = true
        coverageSurveys += 1
        let survey = coverageSurveys
        let job = activity.begin("Reading index coverage")
        let expected = sources.count

        Task {
            let found = await surveyEach { id, name, reader in
                return SourceCoverage(id: id, name: name, contigs: try CoverageSurvey.perContig(reader: reader),
                                      unplaced: (try? CoverageSurvey.unplaced(reader: reader)) ?? 0)
            }
            self.activity.end(job)
            // A later one, of the BAMs open by then, has started.
            guard survey == self.coverageSurveys else { return }
            self.coverageWorking = false
            if found.count < expected {
                self.diagnostics.record(.warning, what: "Could not read coverage",
                                        detail: "An index could not be read.")
            }
            // Less any BAM closed meanwhile.
            self.contigCoverage = found.filter { self.source($0.id) != nil }
            self.log.info("coverage", "\(counted(found.count, "BAM")) from the index")
        }
    }

    // MARK: - Compare locus

    /// A second locus shown beside the first.
    ///
    /// A discordant pair or a fusion puts the two halves of one observation
    /// in places that cannot be on screen together, so R1 and R2, or a
    /// primary and its supplementary, are never visible at once. This is the
    /// other half of the screen: any locus, usually the read's partner.
    private(set) var compareLocus: Locus?
    private(set) var compareRenderedLocus: Locus?
    private(set) var compareReferenceBases: [UInt8]?
    /// Fraction of the canvas the left side takes.
    var compareSplit: CGFloat = 0.5
    /// The half the pointer was last over, whose box Go to Region goes to.
    @PerceptionIgnored var activeSide: BrowserView.Side = .left

    var isComparing: Bool { compareLocus != nil }

    func openCompare(_ target: Locus) {
        compareLocus = clamp(target)
        log.info("compare", "second locus opened")
        reloadCompare()
    }

    func openCompare(_ text: String, base: CoordinateBase = Coordinates.base) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let gene = geneSuggestions(trimmed).first(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }), let target = gene.locus(padding: 2000, contigNamed: { self.bamContig(forEnsembl: $0) }) {
            openCompare(target)
            return
        }
        guard let parsed = Locus.parse(trimmed, base: base, contigLength: { name in
            self.contigs.first { $0.name == name }?.length
        }) else {
            log.warning("compare", "could not read what was given as a locus")
            status = "Could not read '\(text)' as a locus"
            return
        }
        openCompare(parsed)
    }

    /// The compare half moves on its own. Tying it to the main view defeats
    /// the point: the partner would slide away while the breakpoint is read.
    func panCompare(by bases: Int) {
        guard let current = compareLocus else { return }
        moveCompare(to: clamp(current.panned(by: bases)))
    }

    func zoomCompare(by factor: Double, around anchor: Int? = nil) {
        guard let current = compareLocus else { return }
        moveCompare(to: clamp(current.zoomed(by: factor, around: anchor)), zooming: true)
    }

    func zoomCompare(to target: Locus, shift: Double = 0, gesture: Bool = false) {
        guard compareLocus != nil else { return }
        let placed = clamp(target)
        ViewShift.set(placed == target ? shift : 0, for: placed)
        moveCompare(to: placed, zooming: true, gesture: gesture)
    }

    /// Moves the right half the way the left moves: within what is already
    /// fetched it only redraws, so panning there is as smooth as on the left,
    /// and zoomed out past it, what is read shows at once while the rest is.
    private func moveCompare(to target: Locus, zooming: Bool = false, gesture: Bool = false) {
        compareLocus = target
        guard windowsCover(target, in: \.compareWindow), target.length <= Self.readSpanLimit else {
            if zooming { showCompare(target, readingBases: false) }
            if gesture { readOnceRested(side: .right) } else { reloadCompare(afterMove: true) }
            return
        }
        showCompare(target)
    }

    private func showCompare(_ target: Locus, readingBases: Bool = true) {
        compareRenderedLocus = target
        updateInsertionColumns()
        compareReferenceBases = referenceSlice(for: target, readingLater: readingBases)
        refreshCompareGenes()
        if target.length <= Self.readSpanLimit, windowsCover(target, in: \.compareWindow) { compareWholeView = target }
    }

    func closeCompare() {
        compareFetchGeneration += 1
        compareFetchTask?.cancel()
        compareFetchTask = nil
        compareFetching = nil
        compareRestingRead?.cancel()
        compareRestingRead = nil
        compareGeneLookup?.cancel()
        compareGeneLookup = nil
        compareGenesInView = []
        compareWholeView = nil
        isCompareLoading = false
        compareLocus = nil
        compareRenderedLocus = nil
        compareReferenceBases = nil
        activeSide = .left
        for source in sources {
            source.compareWindow = nil
            source.heldCompareWindow = nil
        }
        updateInsertionColumns()
    }

    /// Swaps the two sides, for when the interesting one turns out to be right.
    func swapCompare() {
        guard let other = compareLocus else { return }
        let previous = locus
        compareLocus = previous
        locus = other
        recordHistory(from: previous)
        reload()
        reloadCompare()
    }

    /// View, Reload: both halves read again through readers opened afresh,
    /// for when the view is stuck, as on a fetch that never came back or a
    /// reader left in a bad way. What was read already is read again.
    func reloadFresh() {
        guard showsTracks else { return }
        for source in sources { ReaderPool.shared.evict(path: source.path) }
        log.info("fetch", "reloaded by hand")
        reloadBoth()
    }

    /// Both halves fetched again, for a change in what a window holds or how
    /// it is packed: a rule, the focus, pairs or the bases. The right half
    /// kept what it was fetched with until it moved, so a filter set with the
    /// split open left half the screen unfiltered.
    func reloadBoth() {
        reload()
        reloadCompare()
    }

    /// Reads the right half's view, `afterMove` as `reload` takes it.
    func reloadCompare(afterMove: Bool = false) {
        // A newer read replaces the one under way, which stops rather than
        // running to its end beside it.
        compareFetchTask?.cancel()
        compareFetchTask = nil
        compareFetching = nil
        compareRestingRead?.cancel()
        freezeChangedFiles()
        if !afterMove {
            compareWindowsCurrent = false
            for source in sources { source.heldCompareWindow = nil }
        }
        guard let target = compareLocus else { isCompareLoading = false; return }
        compareFetchGeneration += 1
        let generation = compareFetchGeneration
        if sources.isEmpty {
            isCompareLoading = false
            compareRenderedLocus = target
            compareReferenceBases = referenceSlice(for: target)
            refreshCompareGenes()
            updateInsertionColumns()
            return
        }

        // The same limit as the left: too wide to fetch, so it says so.
        if target.length > Self.readSpanLimit {
            for source in liveSources {
                if compareWindowsCurrent, let window = source.compareWindow { source.heldCompareWindow = window }
                source.compareWindow = nil
            }
            isCompareLoading = false
            compareRenderedLocus = target
            updateInsertionColumns()
            compareReferenceBases = nil
            refreshCompareGenes()
            estimateDepth(over: target, side: .right)
            return
        }
        // Zoomed back in to the reads kept, as the left is.
        let live = liveSources
        let kept = live.map(\.heldCompareWindow)
        for source in live { source.heldCompareWindow = nil }
        if kept.allSatisfy({ $0?.locus.contains(target) ?? false }) {
            for (source, window) in zip(live, kept) { source.compareWindow = window }
            isCompareLoading = false
            showCompare(target)
            findFusionSupport()
            return
        }
        // Fetched with a margin either side, as the left is, so a pan within
        // it needs nothing new.
        let fetched = fetchInterval(for: target)
        let fetch = windowFetch(fetched, sortAt: sortLine(in: target), junctions: junctionLines(in: target), side: .right)
        prefetchReference(for: target, fetching: fetched)
        refreshCompareGenes()
        isCompareLoading = true
        compareFetching = fetched

        compareFetchTask = Task {
            let results = await fetch()
            await self.awaitReference(for: target)
            // A newer compare fetch, or closing the half, made this one stale.
            guard generation == self.compareFetchGeneration, let shown = self.compareLocus else { return }
            self.compareFetching = nil
            // As on the left: where the half is now, or fetched again once it
            // has moved past.
            let landed = fetched.contains(shown) ? shown : target
            guard landed == shown else { self.reloadCompare(afterMove: true); return }
            self.isCompareLoading = false
            for (id, outcome) in results {
                if case .success(let window) = outcome {
                    self.sources.first { $0.id == id }?.compareWindow = window
                }
            }
            if results.allSatisfy({ (try? $0.1.get()) != nil }) { self.compareWindowsCurrent = true }
            self.compareReferenceBases = self.referenceSlice(for: landed)
            self.compareRenderedLocus = landed
            self.compareWholeView = landed
            self.updateInsertionColumns()
            self.findFusionSupport()
        }
    }

    // MARK: - Fusions

    /// Fusions from an Isofox file, most supported first, and the file.
    private(set) var fusions: [IsofoxFusion] = []
    private(set) var fusionsFile: String?
    /// The fusion on screen: its up breakend on the left, its down on the right.
    private(set) var activeFusion: IsofoxFusion?
    /// Per BAM, the fragments with a read at each breakend.
    private(set) var fusionSupport: [UUID: Int] = [:]
    @PerceptionIgnored private var fusionSupportPending = false
    /// Counted for a fusion a session marks, whose reads the session lights
    /// up itself, as they were when it was saved.
    @PerceptionIgnored private var fusionSupportOnlyCounts = false

    /// Reads an Isofox fusions file: a path, gs:// with the gcloud login, as
    /// a BAM there is read, or a signed https:// URL.
    @discardableResult
    func loadFusions(path text: String) -> Task<Void, Never>? {
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        let shown = BamReader.isRemote(path) ? RemoteRequest.redacted(path) : URL(fileURLWithPath: path).lastPathComponent
        let job = activity.begin("Reading fusions", detail: shown)
        return Task {
            let outcome: Result<[IsofoxFusion], Error>
            do {
                try await self.authoriseCloud(path: path, indexPath: nil)
                outcome = .success(try await Task.detached(priority: .userInitiated) { try IsofoxFusion.load(path) }.value)
            } catch {
                outcome = .failure(error)
            }
            self.activity.end(job)
            switch outcome {
            case .success(let found):
                self.fusions = found.sorted { $0.total > $1.total }
                self.fusionsFile = path
                let ends = found.flatMap { [$0.up, $0.down] }
                self.showWithoutBam(ends.map { ($0.chromosome, $0.position) },
                                    at: found.first.map { Locus.around($0.up.edge, on: $0.up.chromosome, span: 1200) })
                self.log.info("fusions", "\(found.count) read")
            case .failure(let error):
                self.diagnostics.record(error, what: "Could not read the fusions", reference: shown, hiding: [path])
            }
        }
    }

    /// Puts the fusions away: the file, the list and the one opened. The view
    /// stays where it is, with its lines, as closing any file leaves it.
    func closeFusions() {
        fusions = []
        fusionsFile = nil
        activeFusion = nil
        fusionSupport = [:]
        fusionSupportPending = false
        fusionSupportOnlyCounts = false
        forgetContigsIfEmpty()
        log.info("fusions", "closed")
    }

    /// A fusion made up by hand, listed first and opened at once, so the BAMs
    /// can be asked about one Isofox did not call.
    func addFabricatedFusion(up: (gene: String, chromosome: String, position: Int, orientation: Int),
                             down: (gene: String, chromosome: String, position: Int, orientation: Int)) {
        madeFusions += 1
        let fusion = IsofoxFusion.fabricated(number: madeFusions, up: up, down: down)
        fusions.insert(fusion, at: 0)
        showWithoutBam([(up.chromosome, up.position), (down.chromosome, down.position)],
                       at: Locus.around(fusion.up.edge, on: fusion.up.chromosome, span: 1200))
        showFusion(fusion)
    }
    @PerceptionIgnored private var madeFusions = 0

    /// Opens a fusion across the split: its up breakend on the left, its down
    /// on the right, each junction edge pinned. Once both halves hold their
    /// reads, the fragments reaching both are picked out.
    func showFusion(_ fusion: IsofoxFusion) {
        activeFusion = fusion
        fusionSupport = [:]
        fusionSupportPending = !sources.isEmpty
        fusionSupportOnlyCounts = false
        let up = Locus.around(fusion.up.edge, on: viewContig(fusion.up.chromosome), span: 1200)
        let down = Locus.around(fusion.down.edge, on: viewContig(fusion.down.chromosome), span: 1200)
        markers = [Marker(contig: up.contig, position: fusion.up.edge),
                   Marker(contig: down.contig, position: fusion.down.edge)]
        settings.highlighted = []
        pinnedRead = nil
        jump(to: up)
        openCompare(down)
        log.info("fusions", "showing one")
    }

    /// A contig as the BAM names it, with or without chr in front.
    private func viewContig(_ name: String) -> String {
        let names = Set(contigs.map(\.name))
        return ContigNames.spellings(of: name).first(where: { names.contains($0) }) ?? name
    }

    /// Every fragment with a read at each breakend, counted per BAM, then
    /// highlighted and pinned to the top rows of both halves: the split
    /// reads, the discordant pairs, and reads spliced across the junction.
    /// Found once per fusion, when both halves hold the reads around theirs.
    private func findFusionSupport() {
        guard fusionSupportPending, let fusion = activeFusion, isComparing else { return }
        func holds(_ window: AlignmentWindow?, _ breakend: IsofoxFusion.Breakend) -> Bool {
            guard let window else { return false }
            return window.locus.contig == viewContig(breakend.chromosome)
                && window.locus.start <= breakend.edge && breakend.edge < window.locus.end
        }
        let found = sources.compactMap { source -> (UUID, Set<UInt64>)? in
            guard holds(source.window, fusion.up), holds(source.compareWindow, fusion.down),
                  let left = source.window, let right = source.compareWindow else { return nil }
            return (source.id, Set(left.nameHash).intersection(right.nameHash))
        }
        guard found.count == sources.count else { return }
        fusionSupportPending = false
        fusionSupport = Dictionary(uniqueKeysWithValues: found.map { ($0.0, $0.1.count) })
        let shared = found.reduce(into: Set<UInt64>()) { $0.formUnion($1.1) }
        guard !shared.isEmpty, !fusionSupportOnlyCounts else { return }
        settings.highlighted = shared
        settings.focusMode = .isolate
        // Packed again, so they take the top rows on both sides.
        reload()
        reloadCompare()
    }

    private var compareFetchGeneration = 0
    /// The right half's reads are on their way.
    private(set) var isCompareLoading = false

    private(set) var compareGenesInView: [(gene: Gene, transcript: Transcript?)] = []

    /// A place a read could sit, drawn over the pileup without being in it.
    ///
    /// An XA alternative has no record at its target, so navigating there
    /// shows the pileup and nothing marking where the read would go. The
    /// ghost puts it on screen as an outline: hypothetical, never mistaken
    /// for a read that is actually in the BAM.
    struct GhostAlignment: Equatable, Sendable {
        let readName: String
        let contig: String
        /// 1-based, as the tags and the UI carry it.
        let position: Int
        let cigar: String
        let isReverse: Bool
        /// Where this came from, for the label: a BAM name or a tag.
        let origin: String

        /// Bases the CIGAR consumes from the reference.
        var referenceSpan: Int {
            var total = 0
            var number = 0
            for character in cigar {
                if let digit = character.wholeNumberValue, character.isNumber {
                    number = number * 10 + digit
                } else {
                    if "MDN=X".contains(character) { total += number }
                    number = 0
                }
            }
            return max(1, total)
        }
    }

    var ghost: GhostAlignment?

    /// Shows a candidate placement and goes to it, padded so the read has
    /// context around it rather than filling the view.
    func showGhost(_ ghost: GhostAlignment) {
        self.ghost = ghost
        let span = max(400, ghost.referenceSpan * 4)
        let centre = ghost.position - 1 + ghost.referenceSpan / 2
        jump(to: Locus(contig: ghost.contig, start: max(0, centre - span / 2), end: centre + span / 2))
        log.info("ghost", "\(ghost.origin) placement shown")
    }

    func clearGhost() { ghost = nil }

    /// A base marked from a right-click menu, Pin a Line Here, drawn down
    /// every row that shows it until Remove This Line takes it away. Sorting
    /// by base sorts on it; grouping by junction takes the edge before it.
    struct Marker: Hashable {
        let contig: String
        /// The base, 0-based.
        let position: Int
    }

    private(set) var markers: [Marker] = []

    /// Pins an edge in a pane showing `shown`, in place of any pinned there
    /// before: one line per pane.
    func pinMarker(at position: Int, in shown: Locus, resorting: Bool = true) {
        markers.removeAll { $0.contig == shown.contig && shown.start <= $0.position && $0.position <= shown.end }
        markers.append(Marker(contig: shown.contig, position: position))
        log.info("marker", "a line pinned")
        if resorting { resortAtLine() }
    }

    /// Rows sorted by the base at `position`, with a line pinned on it to
    /// show where: the reads' menu's Sort by Base Here.
    func sortByBase(at position: Int, in shown: Locus) {
        pinMarker(at: position, in: shown, resorting: false)
        if rules.sortKey == .base { resort() } else { rules.sortKey = .base }
    }

    func removeMarker(at position: Int, on contig: String) {
        markers.removeAll { $0 == Marker(contig: contig, position: position) }
        log.info("marker", "a line removed")
        resortAtLine()
    }

    /// Rows are put in order when a window is built, at the line or the
    /// view's centre: this builds them again where they are now, as choosing
    /// the same sort again does.
    func resort() {
        reloadBoth()
        log.info("sort", "rows sorted again by \(rules.sortKey.rawValue)")
    }

    /// A line moved or taken away puts rows sorted or grouped at it in order
    /// again, where they kept the order of the line before.
    private func resortAtLine() {
        if rules.sortKey == .base || rules.sortKey == .junction || rules.groupBy == .junction { reloadBoth() }
    }

    /// What a session puts back once its files are open: the lines pinned,
    /// the Selection list, and the SV or fusion opened from its table, marked
    /// there without moving the view, which the session sets itself.
    func restoreMarks(markers: [Marker], selection: [SelectedRead], selected: Set<UInt64>,
                      structuralVariant: Session.Event?, fusion: Session.Event?) {
        self.markers = markers
        selectedNames = selection
        settings.selected = selected
        settings.selectedRecords = Set(selection.compactMap(\.record))
        // In the order the tracks now stand.
        gatherStructuralVariants()
        if let wanted = structuralVariant {
            activeStructuralVariant = structuralVariants.first {
                $0.id == wanted.id && $0.start.contig == wanted.contig && $0.start.position == wanted.position
            }
        }
        if let wanted = fusion, let found = fusions.first(where: {
            $0.id == wanted.id && $0.up.chromosome == wanted.contig && $0.up.position == wanted.position
        }) {
            activeFusion = found
            fusionSupport = [:]
            fusionSupportPending = true
            fusionSupportOnlyCounts = true
            findFusionSupport()
        }
    }

    /// Pinned positions on one contig, for a row to draw.
    func markers(on contig: String) -> [Int] {
        markers.filter { $0.contig == contig }.map(\.position)
    }

    @PerceptionIgnored private var inspectGeneration = 0

    /// Where looking for a read's mate stands, for the Read pane to say.
    enum MateLookup {
        case looking
        /// The mate's own record.
        case found(ReadDetail)
        /// Not found, or not read, in a few words.
        case missing(String)

        /// What a search for the mate came to, in the pane's words.
        init(_ search: Result<(mate: ReadDetail?, stoppedShort: Bool), Error>) {
            switch search {
            case .success(let search):
                if let mate = search.mate {
                    self = .found(mate)
                } else if search.stoppedShort {
                    self = .missing("Mate not found among the first "
                                    + "\(Coordinates.grouped(BamReader.unplacedSearchLimit)) unplaced reads")
                } else {
                    self = .missing("Mate not found in this BAM")
                }
            case .failure:
                self = .missing("Could not load the mate")
            }
        }
    }

    /// The inspected read's mate, fetched when the read is inspected; nil
    /// for a read with no mate to look for.
    private(set) var mateLookup: MateLookup?
    /// Stopped when another read is inspected: a mate that did not map can
    /// be looked for through millions of unplaced records.
    @PerceptionIgnored private var mateSearch: Task<Void, Never>?

    func loadMate(for read: ReadDetail) {
        mateSearch?.cancel()
        mateLookup = nil
        guard read.flag & 1 != 0 else { return }
        let source = selectedReadSource
        let generation = inspectGeneration
        mateLookup = .looking
        mateSearch = Task {
            let found = await lookUpMate(of: read, from: source)
            guard !Task.isCancelled, self.inspectGeneration == generation,
                  self.selectedRead?.name == read.name, self.selectedRead?.flag == read.flag else { return }
            self.mateLookup = found
        }
    }

    /// Looks for a read's mate in the BAM it came from, off the main actor,
    /// until the task asking is cancelled. A read popped out into a window
    /// of its own asks for its own.
    func lookUpMate(of read: ReadDetail, from sourceId: UUID?) async -> MateLookup {
        guard let source = sourceId.flatMap({ self.source($0) }) ?? sources.first else {
            return .missing("Could not load the mate")
        }
        let key = readerKey(for: source)
        let search = Task.detached(priority: .userInitiated) {
            Result { try ReaderPool.shared.withReader(key) { try $0.mate(of: read, shouldStop: { Task.isCancelled }) } }
        }
        return MateLookup(await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() })
    }

    /// One sentence naming the reads an operation will act on.
    ///
    /// The first review of this app said the same thing twice: it is never
    /// clear what a given button operates on, because each panel described
    /// its own inputs in its own words, or not at all. Every panel that acts
    /// on reads asks this, so they all say it the same way.
    ///
    /// `source` is the BAM it acts on, when it acts on one alone: with
    /// several open, an export of one said the reads of them all.
    func scopeSentence(_ scope: ExportScope, of source: BamSource? = nil) -> String {
        switch scope {
        case .view:
            // Those the view shows, not the margin fetched either side of it,
            // which said 607 for an export of 375.
            let windows = (source.map { [$0] } ?? sources).compactMap(\.window)
            let total = windows.reduce(0) { $0 + $1.count(overlapping: renderedLocus) }
            return "\(counted(total, "read")) in view, \(renderedLocus.displayString)"
        case .selection:
            // Records when picked one by one, reads when with their mates.
            return selectedNames.isEmpty
                ? "nothing command clicked yet"
                : "\(counted(selectedNames.count, settings.selectionGrabsMates ? "read" : "record")) command clicked"
                    + (settings.selectionGrabsMates ? withoutNameIndex("their other records outside the view") : "")
        case .names:
            let count = exportNameList.count
            return count == 0 ? "no read names entered"
                : counted(count, "read name") + withoutNameIndex("records outside the view")
        }

        /// What of the reads named a BAM without a read-name index gives no
        /// way to find, as a remote one is: unsaid, the file looked whole.
        func withoutNameIndex(_ missed: String) -> String {
            guard let source, source.nameIndex == nil else { return "" }
            return ". This BAM has no read name index, so \(missed) are left out"
        }
    }

    /// Whether gene names can be resolved at all, as opposed to there being
    /// no genes at this locus. The two look identical without it.
    var geneCatalogLoaded: Bool { geneCatalog != nil }

    /// Width of the track name gutter. Names are file names.
    var gutterWidth: CGFloat = 132 * Theme.uiScale

    /// The side panel open, and how wide it and the rail are. Here, not in
    /// the view, so the rebuild a change of theme or coordinate base makes
    /// leaves them be: it closed the Settings panel the base was changed in.
    var openPanel: SidePanel?
    /// The panels the rail greys out, and why: most wait for a BAM, and the
    /// Read pane for a read clicked.
    var unavailablePanels: [SidePanel: String] {
        if sources.isEmpty {
            return Dictionary(uniqueKeysWithValues: SidePanel.allCases
                .filter { ![.settings, .display, .problems, .tracks, .structural, .fusions, .library].contains($0) }
                .map { ($0, "Open a BAM first") })
        }
        return selectedRead == nil ? [.read: "Click a read to inspect it"] : [:]
    }
    var panelWidth: CGFloat = 360 * Theme.uiScale
    var railWidth: CGFloat = 38 * Theme.uiScale  // IconRail.collapsedWidth

    /// Interface size, from Settings, with the gutter, rail and panel, as
    /// dragged, kept in proportion to the text they hold.
    func setInterfaceSize(_ size: InterfaceSize) {
        let ratio = size.scale / Theme.uiScale
        panelWidth *= ratio
        railWidth *= ratio
        gutterWidth *= ratio
        preferences.interfaceSize = size
    }

    /// Sequence track showing the negative strand, as IGV's flip arrow does.
    var showReverseStrand = false
    /// Whether hits show as compact rows or as the BLAT-shaped table.
    var realignTableStyle: RealignTableStyle = .blat
    /// Realignment outcomes, kept as a layer over the reads.
    let realignments = RealignmentResults()
    let unmappedStack = UnmappedMateStack()
    /// A running account of what REX is doing, including the steps that worked.
    let log = EventLog()

    @PerceptionIgnored private var transientPreferences: Preferences?

    init(preferences: Preferences? = nil) {
        transientPreferences = preferences
        activity.log = log
        diagnostics.log = log
        Coordinates.base = self.preferences.coordinateBase
        settings.coordinateBase = self.preferences.coordinateBase
        settings.scrollZooms = self.preferences.scrollZooms
        settings.highlights = self.preferences.highlights
        settings.readColours = self.preferences.readColours
        settings.rowHeight = .init(points: CGFloat(self.preferences.readHeight))
        settings.showUnmapped = self.preferences.showsUnmappedMates
        settings.insertLimits = self.preferences.insertLimits
        settings.insertionCutoff = self.preferences.insertionCutoff
        settings.alleleCutoff = self.preferences.alleleCutoff
        settings.mappingQualityShade = self.preferences.mappingQualityShade
        let info = Bundle.main.infoDictionary
        let name = info?["CFBundleName"] as? String ?? "REX"
        let version = info?["CFBundleShortVersionString"] as? String ?? "development"
        log.info("rex", "\(name) \(version) started")
    }
    /// Machine specific paths, remembered between launches: the one copy
    /// every tab shares.
    var preferences: Preferences {
        get { transientPreferences ?? PreferencesStore.shared.preferences }
        set {
            if transientPreferences != nil { transientPreferences = newValue }
            else { PreferencesStore.shared.preferences = newValue }
        }
    }

    /// The aligner a realignment runs, and how one read's reports, from
    /// Settings: one choice for the Read pane and the Realign panel alike.
    var realignTool: Realigner.Tool {
        get { preferences.aligners.activeProfile?.tool ?? preferences.aligners.tool }
        set {
            if let index = preferences.aligners.profiles.firstIndex(where: { $0.id == preferences.aligners.selectedProfileID }) {
                preferences.aligners.profiles[index].tool = newValue
            } else { preferences.aligners.tool = newValue }
        }
    }
    var realignReporting: Realigner.Reporting {
        get { preferences.aligners.activeProfile?.reporting ?? preferences.aligners.reporting }
        set {
            if let index = preferences.aligners.profiles.firstIndex(where: { $0.id == preferences.aligners.selectedProfileID }) {
                preferences.aligners.profiles[index].reporting = newValue
            } else { preferences.aligners.reporting = newValue }
        }
    }
    var realignProfileSelection: String {
        get { preferences.aligners.activeProfile?.id.uuidString ?? "default:" + realignTool.rawValue }
        set {
            if newValue.hasPrefix("default:"), let tool = Realigner.Tool(rawValue: String(newValue.dropFirst(8))) {
                preferences.aligners.selectedProfileID = nil
                preferences.aligners.tool = tool
            } else { preferences.aligners.selectedProfileID = UUID(uuidString: newValue) }
        }
    }

    func saveAlignerProfile() {
        let profile = AlignerProfile(name: "\(realignTool.rawValue) profile \(preferences.aligners.profiles.count + 1)",
            tool: realignTool, arguments: preferences.aligners.extra(for: realignTool), reporting: realignReporting)
        preferences.aligners.profiles.append(profile)
        preferences.aligners.selectedProfileID = profile.id
    }

    /// What the Read pane's Realign runs, BWA alone or BWA + TARS, as last picked.
    var realignRoute: TarsRun.Route {
        get { preferences.aligners.route }
        set { preferences.aligners.route = newValue }
    }
    /// Filters, ordering and tag colour rules, applied when a window is built.
    var rules = ReadRules() {
        didSet {
            if rules != oldValue { reloadBoth() }
            shareLook(from: Look(settings, oldValue))
        }
    }

    // MARK: - One look for every tab

    /// What every tab shows alike, from the Filter and Display panels: which
    /// reads, in what order, coloured and drawn how. Set in one tab, it is set
    /// in every tab, so a filter holds wherever the reads are: each tab had
    /// its own, a new tab started from none and REX view put it back. A tab's
    /// grouping stays its own, as it follows that tab's junction.
    struct Look: Equatable {
        var filter: ReadRules.Filter
        var sortKey: ReadRules.SortKey
        var sortTag: String
        var sortDescending: Bool
        var tagRules: [ReadRules.TagRule]
        var colourBy: ViewSettings.ColourBy
        var shadeBy: ViewSettings.ShadeBy
        var mappingQualityShade: MappingQualityShade
        var insertLimits: InsertLimits
        var insertionCutoff: InsertionCutoff
        var alleleCutoff: Int
        var readColours: ReadColourSettings
        var highlights: Highlights
        var baseDisplay: ViewSettings.BaseDisplay
        var mismatchStyle: ViewSettings.MismatchStyle
        var shadeByQuality: Bool
        var rowHeight: ViewSettings.RowHeight
        var viewAsPairs: Bool
        var showSoftClips: Bool
        var clipDetail: ViewSettings.ClipDetail
        var showUnmapped: Bool
        var showCursorLine: Bool
        var inspectsOnHover: Bool
        var showsReadCard: Bool
        var showsDepthCounts: Bool
        var expandsInsertions: Bool

        init(_ settings: ViewSettings, _ rules: ReadRules) {
            filter = rules.filter
            sortKey = rules.sortKey
            sortTag = rules.sortTag
            sortDescending = rules.sortDescending
            tagRules = rules.tagRules
            colourBy = settings.sharedColourBy
            shadeBy = settings.shadeBy
            mappingQualityShade = settings.mappingQualityShade
            insertLimits = settings.insertLimits
            insertionCutoff = settings.insertionCutoff
            alleleCutoff = settings.alleleCutoff
            readColours = settings.readColours
            highlights = settings.highlights
            baseDisplay = settings.baseDisplay
            mismatchStyle = settings.mismatchStyle
            shadeByQuality = settings.shadeByQuality
            rowHeight = settings.rowHeight
            viewAsPairs = settings.viewAsPairs
            showSoftClips = settings.showSoftClips
            clipDetail = settings.clipDetail
            showUnmapped = settings.showUnmapped
            showCursorLine = settings.showCursorLine
            inspectsOnHover = settings.inspectsOnHover
            showsReadCard = settings.showsReadCard
            showsDepthCounts = settings.showsDepthCounts
            expandsInsertions = settings.expandsInsertions
        }
    }

    var look: Look { Look(settings, rules) }

    /// While a tab takes another's look, its own changes go no further.
    private static var takingLook = false

    private func shareLook(from before: Look) {
        guard !Self.takingLook else { return }
        let now = look
        if now != before { Workspace.shared?.share(now, from: self) }
    }

    /// Takes a look here alone: what changes the reads a window holds reads
    /// the view again, as the panels' own controls do.
    func take(_ look: Look) {
        let before = self.look
        guard look != before else { return }
        let wasTaking = Self.takingLook
        Self.takingLook = true
        defer { Self.takingLook = wasTaking }
        var settings = self.settings
        // A tab's own Group or Realignment verdict stays, over what every
        // tab shares.
        if settings.colourBy.staysInItsTab {
            settings.colourBeneath = look.colourBy
        } else {
            settings.colourBy = look.colourBy
        }
        settings.shadeBy = look.shadeBy
        settings.mappingQualityShade = look.mappingQualityShade
        settings.insertLimits = look.insertLimits
        settings.insertionCutoff = look.insertionCutoff
        settings.alleleCutoff = look.alleleCutoff
        settings.readColours = look.readColours
        settings.highlights = look.highlights
        settings.baseDisplay = look.baseDisplay
        settings.mismatchStyle = look.mismatchStyle
        settings.shadeByQuality = look.shadeByQuality
        settings.rowHeight = look.rowHeight
        settings.viewAsPairs = look.viewAsPairs
        settings.showSoftClips = look.showSoftClips
        settings.clipDetail = look.clipDetail
        settings.showUnmapped = look.showUnmapped
        settings.showCursorLine = look.showCursorLine
        settings.inspectsOnHover = look.inspectsOnHover
        settings.showsReadCard = look.showsReadCard
        settings.showsDepthCounts = look.showsDepthCounts
        settings.expandsInsertions = look.expandsInsertions
        self.settings = settings
        var rules = self.rules
        rules.filter = look.filter
        rules.sortKey = look.sortKey
        rules.sortTag = look.sortTag
        rules.sortDescending = look.sortDescending
        rules.tagRules = look.tagRules
        // New rules read the view again themselves.
        let rulesChanged = rules != self.rules
        self.rules = rules
        if !rulesChanged, before.viewAsPairs != look.viewAsPairs || before.showUnmapped != look.showUnmapped
            || before.baseDisplay.loadsSequence != look.baseDisplay.loadsSequence {
            reloadBoth()
        }
        if before.expandsInsertions != look.expandsInsertions {
            clearInsertionChoices()
            updateInsertionColumns()
        } else if before.insertionCutoff != look.insertionCutoff {
            updateInsertionColumns()
        }
    }

    /// What Display's Reset puts back: every choice in the Display panel as
    /// REX starts, and the Filter panel's and the Hover menu's as they are.
    var displayDefaults: Look {
        var fresh = Look(ViewSettings(), ReadRules())
        fresh.filter = rules.filter
        fresh.showUnmapped = settings.showUnmapped
        fresh.showsReadCard = settings.showsReadCard
        fresh.inspectsOnHover = settings.inspectsOnHover
        fresh.showsDepthCounts = settings.showsDepthCounts
        fresh.showCursorLine = settings.showCursorLine
        fresh.highlights.selectedBase = settings.highlights.selectedBase
        return fresh
    }

    /// How many of the Display panel's choices are not as REX starts, which
    /// its Reset says.
    var displayChanges: Int {
        let now = look, fresh = displayDefaults
        let differs = [
            now.sortKey != fresh.sortKey || now.sortTag != fresh.sortTag, now.sortDescending != fresh.sortDescending,
            now.tagRules != fresh.tagRules, settings.colourBy != fresh.colourBy, now.shadeBy != fresh.shadeBy,
            now.mappingQualityShade != fresh.mappingQualityShade, now.insertLimits != fresh.insertLimits,
            now.readColours != fresh.readColours, now.highlights != fresh.highlights,
            now.baseDisplay != fresh.baseDisplay, now.mismatchStyle != fresh.mismatchStyle,
            now.shadeByQuality != fresh.shadeByQuality, now.rowHeight != fresh.rowHeight,
            now.viewAsPairs != fresh.viewAsPairs,
            now.showSoftClips != fresh.showSoftClips || now.clipDetail != fresh.clipDetail,
            now.expandsInsertions != fresh.expandsInsertions,
            now.insertionCutoff != fresh.insertionCutoff,
            now.alleleCutoff != fresh.alleleCutoff,
        ]
        return differs.filter { $0 }.count
    }

    /// How many reads in view take each MAPQ, 0 to 255, over every BAM and
    /// both halves of a split: what Shade by's range strip draws.
    var mappingQualitiesInView: [Int] {
        var counts = [Int](repeating: 0, count: 256)
        func count(_ window: AlignmentWindow?, over view: Locus?) {
            guard let window, let view, window.locus.contig == view.contig else { return }
            for i in 0..<window.count where !window.isUnmapped(i)
                && Int(window.start[i]) < view.end && Int(window.end[i]) > view.start {
                counts[Int(window.mapq[i])] += 1
            }
        }
        for source in sources {
            count(source.window, over: renderedLocus)
            if isComparing { count(source.compareWindow, over: compareRenderedLocus) }
        }
        return counts
    }

    /// Every BAM's window with the view over it, and both halves' in a
    /// split: what the Filter panel counts.
    var windowsInView: [(window: AlignmentWindow, view: Locus)] {
        var found: [(window: AlignmentWindow, view: Locus)] = []
        func add(_ window: AlignmentWindow?, over view: Locus?) {
            guard let window, let view, window.locus.contig == view.contig else { return }
            found.append((window, view))
        }
        for source in sources {
            add(source.window, over: renderedLocus)
            if isComparing { add(source.compareWindow, over: compareRenderedLocus) }
        }
        return found
    }

    /// How many of the Filter panel's choices are not as REX starts, which
    /// its Reset says. Downsample's depth counts only while it is on.
    var filterChanges: Int {
        let now = rules.filter, fresh = ReadRules.Filter()
        let startUnmapped: ReadRules.Filter.Choice = ViewSettings().showUnmapped ? .show : .hide
        let kinds = ReadRules.Filter.Kind.allCases.filter { kind in
            choice(for: kind) != (kind == .unmappedMate ? startUnmapped : fresh.choice(for: kind))
        }
        let differs = [
            now.minimumMappingQuality != fresh.minimumMappingQuality,
            now.minimumInsertSize != fresh.minimumInsertSize, now.maximumInsertSize != fresh.maximumInsertSize,
            now.minimumReadLength != fresh.minimumReadLength, now.maximumReadLength != fresh.maximumReadLength,
            now.onlyExpression != fresh.onlyExpression, now.motif != fresh.motif,
            now.downsample != fresh.downsample || now.downsample && now.downsampleDepth != fresh.downsampleDepth,
        ]
        return kinds.count + differs.filter { $0 }.count
    }

    /// A kind's choice in Filter: unmapped mates hidden or shown by the
    /// view's own Unmapped mates, and the only ones by the filter.
    func choice(for kind: ReadRules.Filter.Kind) -> ReadRules.Filter.Choice {
        if kind == .unmappedMate, rules.filter.choice(for: kind) != .only { return showUnmapped ? .show : .hide }
        return rules.filter.choice(for: kind)
    }

    func setChoice(_ choice: ReadRules.Filter.Choice, for kind: ReadRules.Filter.Kind) {
        if kind == .unmappedMate { showUnmapped = choice != .hide }
        rules.filter.set(choice, for: kind)
    }

    /// What Filter leaves out now, as the chips over its cards say it.
    enum FilterEffect: Hashable {
        case kind(ReadRules.Filter.Kind, ReadRules.Filter.Choice)
        case mapq(Int)
        case insert(Int, Int)
        case length(Int, Int)
        case motif(String, ReadRules.Filter.MotifPlace)
        case expression
        case downsample(Int)

        var title: String {
            switch self {
            case .kind(let kind, let choice): choice == .only ? "\(kind.title) only" : "\(kind.title) hidden"
            case .mapq(let least): "MAPQ ≥ \(least)"
            case .insert(let least, let most): "Insert " + Self.range(least, most)
            case .length(let least, let most): "Length " + Self.range(least, most)
            case .motif(let motif, let place): "Motif \(motif)" + (place == .anywhere ? "" : ", " + place.title.lowercased())
            case .expression: "Where"
            case .downsample(let depth): "Downsampled to \(depth)×"
            }
        }

        private static func range(_ least: Int, _ most: Int) -> String {
            least > 0 && most > 0 ? "\(least)–\(most) bp" : (least > 0 ? "≥ \(least) bp" : "≤ \(most) bp")
        }
    }

    var filterEffects: [FilterEffect] {
        let filter = rules.filter
        var effects = ReadRules.Filter.Kind.allCases.compactMap { kind -> FilterEffect? in
            let choice = choice(for: kind)
            return choice == .show ? nil : .kind(kind, choice)
        }
        if filter.minimumMappingQuality > 0 { effects.append(.mapq(filter.minimumMappingQuality)) }
        if filter.minimumInsertSize > 0 || filter.maximumInsertSize > 0 {
            effects.append(.insert(filter.minimumInsertSize, filter.maximumInsertSize))
        }
        if filter.minimumReadLength > 0 || filter.maximumReadLength > 0 {
            effects.append(.length(filter.minimumReadLength, filter.maximumReadLength))
        }
        if !filter.motif.isEmpty { effects.append(.motif(filter.motif, filter.motifPlace)) }
        if !filter.onlyExpression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { effects.append(.expression) }
        if filter.downsample { effects.append(.downsample(filter.downsampleDepth)) }
        return effects
    }

    func undo(_ effect: FilterEffect) {
        switch effect {
        case .kind(let kind, _): setChoice(.show, for: kind)
        case .mapq: rules.filter.minimumMappingQuality = 0
        case .insert:
            rules.filter.minimumInsertSize = 0
            rules.filter.maximumInsertSize = 0
        case .length:
            rules.filter.minimumReadLength = 0
            rules.filter.maximumReadLength = 0
        case .motif: rules.filter.motif = ""
        case .expression: rules.filter.onlyExpression = ""
        case .downsample: rules.filter.downsample = false
        }
    }

    /// Filter's Reset, in every tab.
    func resetFilter() {
        rules.filter = ReadRules.Filter()
        showUnmapped = ViewSettings().showUnmapped
    }

    /// Display's Reset, in every tab. The colours and images saved by name
    /// stay.
    func resetDisplay() {
        let fresh = displayDefaults
        take(fresh)
        if settings.colourBy.staysInItsTab { settings.colourBy = fresh.colourBy }
        Workspace.shared?.share(fresh, from: self)
        preferences.readHeight = Int(fresh.rowHeight.points)
        preferences.readColours = fresh.readColours
        preferences.highlights = fresh.highlights
        preferences.insertLimits = fresh.insertLimits
        preferences.insertionCutoff = fresh.insertionCutoff
        preferences.alleleCutoff = fresh.alleleCutoff
        preferences.mappingQualityShade = fresh.mappingQualityShade
    }
    var status = "Drop a BAM on the window, or press ⌘O."
    var bamName = ""
    var referenceName = ""
    private(set) var referencePathInUse = ""
    private(set) var referenceLooked = false
    private(set) var referenceSearchFolder: String?
    private(set) var referenceSearchResult: ResourcePaths.Found?
    var showsReferenceCard: Bool {
        sources.isEmpty && referenceLooked
            && (referencePathInUse.isEmpty || referenceSearchFolder != nil || referenceSearchResult != nil)
    }
    var annotationStatus = ""
    var contigs: [(name: String, length: Int)] = []
    var isLoading = false
    var selectedRead: ReadDetail? { didSet { if selectedRead == nil { selectedReadSource = nil; mateSearch?.cancel() } } }
    /// The BAM the selected read came from.
    private(set) var selectedReadSource: UUID?
    private(set) var selectedReadPoint: ReadPoint?
    private(set) var selectedReadRecord: AlignmentWindow.RecordKey?

    func hoverSelected(_ point: ReadPoint) {
        if point != selectedReadPoint { selectedReadPoint = point }
    }
    /// Counts reads opened by a click, so the pane shows each one, even one
    /// named as the last, as the same read in another BAM is.
    private(set) var inspections = 0

    /// Visited loci, so navigation can be stepped back and forward.
    private var backStack: [Locus] = []
    private var forwardStack: [Locus] = []
    private var suppressHistory = false

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// Moves the view somewhere new as a jump: clamped to its contig, pushed
    /// on the history so back returns here, and fetched. `afterMove` as
    /// `reload` takes it, for a jump that changes nothing but the view.
    func jump(to target: Locus, afterMove: Bool = false) {
        let previous = locus
        locus = clamp(target)
        recordHistory(from: previous)
        reload(afterMove: afterMove)
    }

    /// A jump centred on a 1-based position that keeps the current zoom, and
    /// is never narrower than 1,200 bp, so a read and its neighbours show.
    func jump(toPosition position: Int, contig: String) {
        jump(to: Locus.around(position - 1, on: contig, span: max(1200, locus.length)))
    }

    private func recordHistory(from previous: Locus) {
        guard !suppressHistory, previous != locus else { return }
        backStack.append(previous)
        if backStack.count > 200 { backStack.removeFirst() }
        forwardStack.removeAll()
    }

    func goBack() {
        guard let target = backStack.popLast() else { return }
        forwardStack.append(locus)
        suppressHistory = true
        locus = target
        suppressHistory = false
        reload()
    }

    func goForward() {
        guard let target = forwardStack.popLast() else { return }
        backStack.append(locus)
        suppressHistory = true
        locus = target
        suppressHistory = false
        reload()
    }

    private var fetchGeneration = 0
    /// The read of each half's view under way, stopped when a newer one
    /// replaces it or the person stops it, and the span it reads.
    @PerceptionIgnored private var fetchTask: Task<Void, Never>?
    @PerceptionIgnored private var compareFetchTask: Task<Void, Never>?
    @PerceptionIgnored private var fetching: Locus?
    @PerceptionIgnored private var compareFetching: Locus?
    /// A pinch's or the wheel's read of each half, waiting for it to rest.
    @PerceptionIgnored private var restingRead: Task<Void, Never>?
    @PerceptionIgnored private var compareRestingRead: Task<Void, Never>?
    /// Whether each half's windows were read with what a window holds now:
    /// false from a reload for a rule, the focus, pairs or a reference until
    /// the read it starts lands, so no window read before it is kept.
    @PerceptionIgnored private var windowsCurrent = true
    @PerceptionIgnored private var compareWindowsCurrent = true
    /// The last view of each half shown with every read in it, which a read
    /// stopped goes back to.
    @PerceptionIgnored private var wholeView: Locus?
    @PerceptionIgnored private var compareWholeView: Locus?
    /// The gene lookup under way for each side, dropped when its side moves on.
    private var geneLookup: Task<Void, Never>?
    private var compareGeneLookup: Task<Void, Never>?

    // MARK: - Opening

    /// Adds a BAM to the stack. The first one also sets up the reference,
    /// the annotation cache and the starting locus.
    /// Saved remote locations, so an address is typed once.
    var savedLocations: [SavedLocation] {
        get { preferences.savedLocations }
        set { preferences.savedLocations = newValue }
    }

    func addSavedLocation(label: String, base: String) {
        guard !base.isEmpty else { return }
        preferences.savedLocations.append(
            SavedLocation(label: label.isEmpty ? base : label, base: base))
    }

    func removeSavedLocation(_ id: UUID) {
        preferences.savedLocations.removeAll { $0.id == id }
    }

    /// Opens a BAM or CRAM over https.
    ///
    /// The index is named separately, because a signed URL's signature is
    /// good for its own object alone. Neither address is ever written to disk:
    /// a signed URL is a credential.
    func openRemote(_ request: RemoteRequest, at start: String = "", base startBase: CoordinateBase = .one) {
        guard request.isUsable else {
            diagnostics.record(.failure, what: "Cannot open that URL",
                               detail: "An https address and a separate index address are both needed.",
                               remedy: "Paste the URL of its .bai, .csi or .crai as well, or use a gs:// path.")
            return
        }
        let index = request.indexUrl.trimmingCharacters(in: .whitespaces)
        open(path: request.url.trimmingCharacters(in: .whitespaces),
             indexPath: index.isEmpty ? nil : index, at: start, base: startBase)
    }

    /// Opens a BAM or CRAM, local or remote, off the main actor with the work
    /// visible: a remote source fetches its header and index first, and a
    /// local one's first read of a folder can wait on a macOS permission
    /// prompt, either of which froze the window when done in place.
    @discardableResult
    func open(path: String, indexPath: String? = nil, at start: String = "",
              base startBase: CoordinateBase = .one) -> Task<Void, Never>? {
        // Open already, it is said so, unless its file changed on disk since:
        // then the one open keeps the reads it had, and the new file opens as
        // a track of its own beside it, as IGV loads a file again.
        if let open = liveSources.first(where: { $0.path == path }), !freezeIfChanged(open, reopening: true) {
            status = "\(URL(fileURLWithPath: path).lastPathComponent) is already open"
            return nil
        }
        if opening.contains(where: { $0.path == path }) {
            status = "\(URL(fileURLWithPath: path).lastPathComponent) is already open"
            return nil
        }
        let remote = BamReader.isRemote(path)
        let shown = remote ? RemoteRequest.redacted(path) : URL(fileURLWithPath: path).lastPathComponent
        openRequests += 1
        let entry = Opening(name: shown, path: path, indexPath: indexPath,
                            startAt: start.trimmingCharacters(in: .whitespacesAndNewlines), startBase: startBase,
                            order: openRequests)
        opening.append(entry)
        let job = activity.begin("Opening", file: shown, detail: "reading the header and index")
        status = "Opening \(shown)..."

        // CRAM cannot decode a record without a reference, so a local one is
        // given one before it opens. A BAM decodes without one, so only a CRAM
        // waits for the search.
        let loaded = loadedReference
        let preferences = preferences
        let cram = !remote && path.lowercased().hasSuffix(".cram")
        let reference: @Sendable () -> String? = {
            if remote { return loaded }
            guard cram else { return nil }
            return loaded ?? preferences.referenceCandidates(besideBam: path)
                .first(where: ReferenceFiles.isIndexed)
        }

        let task = Task {
            let outcome: Result<BamSource.Opened, Error>
            do {
                @MainActor func step(_ text: String) {
                    entry.progress.step(text)
                    self.activity.update(job, detail: text.prefix(1).lowercased() + text.dropFirst())
                }
                if CloudStorage.isS3(path) { step("Getting AWS credentials for the bucket") }
                else if CloudStorage.isCloud(path) { step("Getting a gcloud token for the bucket") }
                try await self.authoriseCloud(path: path, indexPath: indexPath)
                step(remote ? "Fetching the header and the index over the network" : "Reading the header and the index")
                outcome = .success(try await BamSource.open(path: path, indexPath: indexPath,
                                                            reference: reference))
            } catch {
                outcome = .failure(error)
            }
            self.activity.end(job)
            // Given up on already: what it opened is let go.
            guard self.opening.contains(where: { $0.id == entry.id }) else { return }
            var remedy = ""
            if case .failure = outcome {
                if CloudStorage.isS3(path) {
                    let account = await CloudStorage.shared.awsAccount
                    let endpoint = await CloudStorage.shared.s3Endpoint
                    remedy = "Check that \(account ?? "your AWS login") can read the object, and that its index sits beside "
                        + "it. A private bucket needs an AWS login: aws sso login, or the profile in Settings, AWS"
                        + (endpoint.map { ". Reads went through the endpoint \($0.host)." }
                           ?? ", and one behind a private endpoint its URL there too.")
                } else if CloudStorage.isCloud(path) {
                    let account = await CloudStorage.shared.account
                    remedy = "Check that \(account ?? "your account") can read the object, "
                        + "and that its index sits beside it."
                } else if remote {
                    remedy = "Check the URL and its index, and that any signature has not expired."
                } else {
                    remedy = "Check the file exists and has its index beside it."
                }
            }
            self.finishOpening(entry.id, outcome, remedy: remedy)
        }

        // A bucket or URL that never answers would show "Opening" for good.
        guard remote else { return task }
        Task { [weak self] in
            try? await Task.sleep(for: Self.remoteOpenLimit)
            guard let self, self.opening.contains(where: { $0.id == entry.id }) else { return }
            self.activity.end(job)
            self.finishOpening(entry.id, .failure(HtsError.openFailed("\(shown): no answer in 60 seconds")),
                               remedy: "Check the network, and that the file and its index can be read.")
        }
        return task
    }

    /// Lands an open as soon as it is done. Waiting for the ones asked for
    /// before it meant one slow to answer, a bucket over a bad network, held
    /// up every BAM opened after it, local ones too, and nothing showed. Each
    /// still stacks in the order it was asked for, wherever it lands.
    private func finishOpening(_ id: UUID, _ outcome: Result<BamSource.Opened, Error>,
                               remedy: String) {
        guard let index = opening.firstIndex(where: { $0.id == id }) else { return }
        let first = opening.remove(at: index)
        switch outcome {
        case .success(let opened):
            let source = BamSource(path: first.path, indexPath: first.indexPath, opened: opened)
            source.openOrder = first.order
            adopt(source, at: first.startAt, base: first.startBase)
        case .failure(let error):
            // Recorded, and so logged, with a signed URL's signature hidden.
            let remote = BamReader.isRemote(first.path)
            status = remote ? "Could not open that URL" : "Could not open that BAM"
            diagnostics.record(error, what: remote ? "Could not open that URL"
                                                   : "Could not open \(first.name)",
                               remedy: remedy, reference: remote ? first.name : first.path,
                               hiding: remote ? [first.path, first.indexPath ?? ""] : [])
        }
    }

    /// Removes a row: a BAM's closes the BAM, every row of it, unless only
    /// the row is asked for. A BAM with no rows left is closed, since nothing
    /// is showing it any more.
    func removeTrack(_ kind: TrackKind, rowOnly: Bool = false) {
        if !rowOnly, let id = kind.sourceId {
            close(sourceId: id)
            return
        }
        settings.trackOrder.removeAll { $0 == kind }
        if let id = kind.variantId {
            closeVariants(id: id)
            forgetContigsIfEmpty()
            return
        }
        if let id = kind.featureId {
            featureTracks[id] = nil
            if selectedFeature?.track == id { selectedFeature = nil }
            forgetContigsIfEmpty()
            return
        }
        guard let id = kind.sourceId else { return }
        if !settings.trackOrder.contains(where: { $0.sourceId == id }) {
            close(sourceId: id)
        }
    }

    func close(sourceId: UUID) {
        let closed = source(sourceId)
        let called = closed.map { [$0.name, shownName(of: $0)] } ?? []
        // A file opened again after it changed on disk is open twice: the
        // other's readers stay.
        if let closed, !sources.contains(where: { $0.id != sourceId && $0.path == closed.path }) {
            ReaderPool.shared.evict(path: closed.path)
        }
        sources.removeAll { $0.id == sourceId }
        settings.trackOrder.removeAll { $0.sourceId == sourceId }
        bamName = sources.map(\.name).joined(separator: ", ")
        if selectedReadSource == sourceId { selectedRead = nil }
        if exportSourceId == sourceId { exportSourceId = nil }
        contigCoverage.removeAll { $0.id == sourceId }
        // Its picked reads go with it. Those a session brought back know their
        // BAM by its name alone, which another still open may have.
        let stillCalled = sources.flatMap { [$0.name, shownName(of: $0)] }
        let kept = selectedNames.filter {
            $0.sourceID.map { $0 != sourceId } ?? (!called.contains($0.source) || stillCalled.contains($0.source))
        }
        if kept.count < selectedNames.count {
            selectedNames = kept
            settings.selected = Set(selectedNames.map(\.hash))
            settings.selectedRecords = Set(selectedNames.compactMap(\.record))
        }
        if sources.isEmpty {
            referenceSearch += 1
            clearReferenceWarning()
            referenceBases = nil
            renderedLocusValue = nil
            trace = nil
            // Tracks left without a BAM stay in view, over the reference.
            if showsTracks {
                showWithoutBam(annotationContigs, at: nil)
                reloadCompare()
            } else { forgetContigsIfEmpty() }
        }
        updateInsertionColumns()
    }

    /// Alignment and coverage rows for a new source go above the shared
    /// reference and gene tracks, keeping BAMs grouped at the top.
    /// Everything that happens once a source exists, shared by the local and
    /// remote paths so the two cannot drift apart.
    /// Adds an opened BAM. The first sets the contigs, and opens `at` a region
    /// when one is given, rather than looking for the first read: over a
    /// network that search is a query or two nobody wanted.
    private func adopt(_ source: BamSource, at start: String = "", base startBase: CoordinateBase = .one) {
        if !sources.isEmpty, let mismatch = mismatch(of: source) {
            diagnostics.record(.warning, what: "Not opened in this tab", detail: mismatch + ".",
                               remedy: "Open it in a new tab\(KeyCommand.hint("newTab")), where it gets a reference "
                                   + "and genes of its own.")
            status = mismatch + ": open it in a new tab"
            return
        }
        let path = source.path
        let isFirst = sources.isEmpty
        sources.insert(source, at: sources.firstIndex { $0.openOrder > source.openOrder } ?? sources.count)
        fitGutter(to: source.fileName)

        settings.trackOrder = trackOrder(adding: source)

        if isFirst {
            // Tracks opened before it keep their place, where the BAM has it.
            let shown = contigs.isEmpty ? nil : locus
            contigs = source.contigs
            settings.chromosomeOfTid = contigs.map { Int8(ContigNames.chromosome($0.name) ?? 0) }
            build = GenomeBuild.infer(contigs: contigs)
            attachReference(besideBam: path)
            if annotationBuild != (build ?? .v38).rawValue { loadAnnotations() }
            if !start.isEmpty, let asked = Locus.parse(start, base: startBase, contigLength: { name in
                self.contigs.first { $0.name == name }?.length
            }) {
                locus = clamp(asked)
                log.info("open", "opened at the region asked for")
            } else if let shown, case let contig = viewContig(ensemblContig(forBam: shown.contig)),
                      contigs.contains(where: { $0.name == contig }) {
                locus = clamp(Locus(contig: contig, start: shown.start, end: shown.end))
            } else {
                jumpToFirstRead()
                if !start.isEmpty {
                    pendingStart = start
                    if !isLoadingAnnotations { goToPendingStart() }
                }
            }
        }

        bamName = sources.map(\.name).joined(separator: ", ")
        let opened = "a \(source.isCram ? "CRAM" : "BAM"), \(source.contigs.count) contigs" + (source.isRemote ? ", remote" : "")
        if let host = Ping.host(of: source.path) {
            Task { self.log.info("open", opened + ((await Ping.shared.slowest(of: [host])).map { ", ping \($0) ms" } ?? "")) }
        } else {
            log.info("open", opened)
        }
        if let reference = source.referenceFasta {
            log.detail("open", "reference \(URL(fileURLWithPath: reference).lastPathComponent)")
        }
        source.buildNameIndexIfNeeded(activity: activity, diagnostics: diagnostics, log: log)
        if source.isCram, source.referenceFasta == nil {
            diagnostics.record(.warning, what: "CRAM opened without a reference",
                           detail: "Records can only be decoded if the CRAM names a reference that still exists.",
                           remedy: "Set a reference from the status bar, then reopen.",
                           reference: path)
        }
        if source.isRemote {
            diagnostics.record(.note, what: source.isCram ? "Opened a remote CRAM" : "Opened a remote BAM",
                           detail: "Region queries work. Read name search and export need a local copy.",
                           reference: RemoteRequest.redacted(path))
        }
        reload()
    }

    /// Opens on the first read rather than the first base.
    ///
    /// The start of contig one is telomeric N with nothing aligned to it, so
    /// a newly opened BAM showed an empty view and looked broken.
    private func jumpToFirstRead() {
        guard let source = sources.first else { return }
        if let first = contigs.first {
            locus = Locus(contig: first.name, start: 0, end: min(first.length, 20_000))
        }
        let key = readerKey(for: source)
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                try? ReaderPool.shared.withReader(key) { CoverageSurvey.firstRead(reader: $0) }
            }.value
            guard let found = found ?? nil else { return }
            // The user may already have navigated while this was running.
            guard self.locus.start == 0, self.locus.contig == self.contigs.first?.name else {
                return
            }
            self.locus = self.clamp(Locus(contig: found.contig,
                                          start: max(0, found.position - 500),
                                          end: found.position + 1_500))
            self.log.info("open", "opened at the first read")
            self.reload()
        }
    }

    /// Keeps gs:// tokens and AWS keys fresh while a gs:// or s3:// source is open.
    private var cloudRenewal: Task<Void, Never>?

    /// A remote source on its way in. Opening one means fetching its header
    /// and whole index over the network, which can take a while, and the
    /// window says so rather than sitting empty.
    struct Opening: Identifiable {
        let id = UUID()
        let name: String
        /// What is being opened, so a second open of it waits for the first.
        let path: String
        let indexPath: String?
        /// A region to open at, or empty for the first read.
        let startAt: String
        /// What its positions count from: a session's from 1, one typed from
        /// the base positions are shown in.
        let startBase: CoordinateBase
        /// When it was asked for, among every open.
        let order: Int
        let started = Date()
        /// What opening it is doing now, for the screen to say.
        let progress = LoadProgress("Reading the header and index")
    }
    private(set) var opening: [Opening] = []
    private var openRequests = 0
    /// How long a remote BAM has to answer before its open is given up.
    static let remoteOpenLimit: Duration = .seconds(60)

    /// Puts a token in place for a gs:// source, and for its index if that
    /// is somewhere else, before htslib reads either. Nothing otherwise.
    private func authoriseCloud(path: String, indexPath: String?) async throws {
        let paths = [path, indexPath].compactMap { $0 }.filter(CloudStorage.isCloud)
        guard !paths.isEmpty else { return }
        var account = ""
        for cloud in paths { account = try await CloudStorage.shared.authorise(cloud) }
        if CloudStorage.isS3(path) {
            log.info("s3", "opening from a bucket with " + (account == CloudStorage.unsigned ? account : "the AWS login"))
        } else {
            log.info("gcs", "opening from a bucket with the gcloud login"
                     + (RequesterPays.project(for: path) == nil ? "" : ", its reads billed, as it is requester pays"))
        }
        startCloudRenewal()
    }

    /// A token lasts an hour, and gcloud hands out a new one once fewer than
    /// about four minutes remain, so asking every three keeps one valid.
    private func startCloudRenewal() {
        guard cloudRenewal == nil else { return }
        cloudRenewal = Task { [weak self] in
            var told = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(180))
                guard let self else { return }
                guard self.sources.contains(where: { CloudStorage.isCloud($0.path) }) else {
                    self.cloudRenewal = nil
                    return
                }
                do {
                    try await CloudStorage.shared.renew()
                    told = false
                    self.log.detail("gcs", "token renewed")
                } catch {
                    // Its reason can name the account, which the log does not,
                    // and is told once, not at every try.
                    self.log.warning("gcs", "token renewal failed")
                    if !told {
                        self.diagnostics.record(.note, what: "Could not renew the cloud login",
                                                detail: error.localizedDescription)
                    }
                    told = true
                }
            }
        }
    }

    private func trackOrder(adding source: BamSource) -> [TrackKind] {
        var order = settings.trackOrder
        // Before any BAM asked for after it that opened first, else with the
        // rest, ahead of the tracks every BAM shares.
        let later = order.firstIndex { kind in
            kind.sourceId.flatMap { self.source($0) }.map { $0.openOrder > source.openOrder } ?? false
        }
        let at = later ?? order.firstIndex { $0.sourceId == nil } ?? order.count
        order.insert(contentsOf: [.coverage(source.id), .alignments(source.id)], at: at)
        return order
    }

    private func sharesContigs(with source: BamSource) -> Bool {
        guard let first = contigs.first, let other = source.contigs.first else { return true }
        return first.name == other.name && first.length == other.length
    }

    private func mismatch(of source: BamSource) -> String? {
        if let build, let theirs = GenomeBuild.infer(contigs: source.contigs), theirs != build {
            return "This BAM is GRCh\(theirs.rawValue) and this tab's are GRCh\(build.rawValue)"
        }
        return sharesContigs(with: source) ? nil : "This BAM's contigs differ from this tab's"
    }

    var readHeight: Int {
        get { Int(settings.rowHeight.points) }
        set {
            settings.rowHeight = .init(points: CGFloat(newValue))
            preferences.readHeight = Int(settings.rowHeight.points)
        }
    }

    var readColours: ReadColourSettings {
        get { settings.readColours }
        set { settings.readColours = newValue; preferences.readColours = newValue }
    }
    var showUnmapped: Bool {
        get { settings.showUnmapped }
        set {
            guard newValue != settings.showUnmapped else { return }
            settings.showUnmapped = newValue
            preferences.showsUnmappedMates = newValue
            // The unmapped halves are part of the window, so it is built again.
            reloadBoth()
        }
    }

    var insertLimits: InsertLimits {
        get { settings.insertLimits }
        set {
            settings.insertLimits = newValue
            preferences.insertLimits = newValue
        }
    }

    /// Kept between launches, as the insertion cut-off is.
    var alleleCutoff: Int {
        get { settings.alleleCutoff }
        set {
            let cutoff = min(100, max(1, newValue))
            guard cutoff != settings.alleleCutoff else { return }
            settings.alleleCutoff = cutoff
            preferences.alleleCutoff = cutoff
        }
    }

    /// Kept between launches, as the insert size limits are; the columns
    /// open again under it.
    var insertionCutoff: InsertionCutoff {
        get { settings.insertionCutoff }
        set {
            let cutoff = newValue.clamped
            guard cutoff != settings.insertionCutoff else { return }
            settings.insertionCutoff = cutoff
            preferences.insertionCutoff = cutoff
            updateInsertionColumns()
        }
    }

    /// Kept between launches, as the insert size limits are.
    var mappingQualityShade: MappingQualityShade {
        get { settings.mappingQualityShade }
        set {
            settings.mappingQualityShade = newValue
            preferences.mappingQualityShade = newValue
        }
    }

    var highlights: Highlights {
        get { settings.highlights }
        set {
            settings.highlights = newValue
            preferences.highlights = newValue
        }
    }

    /// Chooses what a vertical scroll over the reads does, and remembers it.
    func setScrollZooms(_ zooms: Bool) {
        settings.scrollZooms = zooms
        preferences.scrollZooms = zooms
        log.info("display", zooms ? "scrolling zooms" : "scrolling moves through rows")
    }

    /// Switches between counting positions from zero and from one.
    func setCoordinateBase(_ base: CoordinateBase) {
        settings.coordinateBase = base
        Coordinates.base = base
        preferences.coordinateBase = base
        log.info("display", "coordinates shown \(base.rawValue)")
    }

    func lookForReference(forgettingLastSearch: Bool = false) {
        if annotationBuild == nil { loadAnnotations() }
        if forgettingLastSearch { referenceSearchResult = nil }
        guard sources.isEmpty, referenceSearchFolder == nil else { return }
        let job = activity.begin("Looking for a reference", background: true)
        let lookup = attachReference(besideBam: nil)
        Task {
            await lookup.value
            self.referenceLooked = true
            self.activity.end(job)
        }
    }

    func findReference(in folder: String) {
        let build = (self.build ?? .v38).rawValue
        referenceSearchFolder = folder
        referenceSearchResult = nil
        let job = activity.begin("Looking for a reference", detail: "in the folder chosen")
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                ResourcePaths.search(in: folder, build: build)
            }.value
            found.apply(to: &self.preferences)
            if self.sources.isEmpty || self.reference == nil {
                await self.attachReference(besideBam: self.sources.first?.path).value
            }
            self.referenceSearchFolder = nil
            self.referenceSearchResult = found
            self.referenceLooked = true
            self.activity.end(job)
            self.log.info("reference", found.reference.path.map {
                "found \(URL(fileURLWithPath: $0).lastPathComponent) in the folder chosen"
            } ?? "no reference in the folder chosen")
        }
    }

    /// Sets the ensembl cache directory and reloads annotations.
    func setEnsemblDirectory(_ path: String) {
        guard GeneCatalog.isCacheDirectory(path) else {
            status = "No ensembl_gene_data.csv in that folder"
            return
        }
        preferences.ensemblDirectory = path
        loadAnnotations()
    }

    func setDriverPanel(_ path: String) {
        preferences.driverPanelPath = path
        loadAnnotations()
    }

    /// Loads a reference chosen by the user, overriding what was detected.
    func loadReference(path: String, remember: Bool = true) {
        if BamReader.isRemote(path) {
            loadRemoteReference(path, remember: remember)
            return
        }
        // Reads picked where a reference was asked for: what was meant is not
        // in doubt, so they are opened as reads and the reference is left as
        // it was, rather than indexing a BAM as though it were a FASTA.
        let lowered = path.lowercased()
        if lowered.hasSuffix(".bam") || lowered.hasSuffix(".cram") {
            log.info("reference", "the file chosen holds reads, so it was opened as a BAM and the reference is unchanged")
            open(path: path)
            return
        }
        guard FileManager.default.fileExists(atPath: path + ".fai") else {
            diagnostics.record(.failure,
                               what: "Reference has no index",
                               detail: "No .fai sits beside \(URL(fileURLWithPath: path).lastPathComponent).",
                               remedy: "Build one with: samtools faidx \(path)",
                               reference: path)
            status = "That FASTA has no .fai"
            return
        }
        guard let loaded = try? ReferenceSequence(path: path) else {
            diagnostics.record(.failure,
                               what: "Could not open reference",
                               detail: "htslib refused \(URL(fileURLWithPath: path).lastPathComponent).",
                               remedy: "Check the file is a FASTA and is readable.",
                               reference: path)
            status = "Could not open that reference"
            return
        }
        use(loaded, path: path, lengths: ReferenceFiles.contigLengths(ofIndexed: path), remember: remember)
    }

    /// A reference in a bucket or at a URL, as IGV's Load Genome from URL
    /// loads one: its .fai read over the network, then its bases a view at a
    /// time. A gs:// folder is looked in for a FASTA with its .fai beside it,
    /// and a signed URL comes with its .fai's own signed URL.
    func loadRemoteReference(_ url: String, indexUrl: String? = nil, remember: Bool = true) {
        referenceSearch += 1
        let search = referenceSearch
        let shown = Self.fileName(of: url)
        let job = activity.begin("Loading a reference", detail: shown)
        status = "Loading \(shown)…"
        Task {
            let outcome: Result<(path: String, sequence: ReferenceSequence), Error>
            do {
                var path = url
                if CloudStorage.isCloud(url) {
                    self.activity.update(job, detail: "\(shown): getting "
                                         + (CloudStorage.isS3(url) ? "AWS credentials" : "a gcloud token") + " for the bucket")
                    _ = try await CloudStorage.shared.authorise(url)
                    if !ReferenceFiles.suffixes.contains(where: url.hasSuffix) {
                        self.activity.update(job, detail: "\(shown): listing the folder for a FASTA with its .fai")
                        guard let fasta = ReferenceFiles.indexedFasta(in: try await CloudStorage.shared.list(url)) else {
                            throw HtsError.openFailed("no FASTA with a .fai beside it in \(shown)")
                        }
                        path = fasta
                    }
                }
                let found = path
                self.activity.update(job, detail: "\(Self.fileName(of: found)): reading its .fai, the length of each contig")
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try ReferenceSequence(path: found, indexPath: indexUrl)
                }.value
                outcome = .success((found, loaded))
            } catch {
                outcome = .failure(error)
            }
            self.activity.end(job)
            guard search == self.referenceSearch else { return }
            switch outcome {
            case .success(let found):
                let lengths = Dictionary(found.sequence.contigs.map { ($0.name, $0.length) }, uniquingKeysWith: { first, _ in first })
                self.use(found.sequence, path: found.path, lengths: lengths, remember: remember)
            case .failure(let error):
                self.diagnostics.record(.failure,
                                        what: "Could not load that reference",
                                        detail: "\(error)",
                                        remedy: "Give a gs:// or s3:// FASTA or folder with a .fai beside the FASTA, or a "
                                            + "signed URL with its .fai's own signed URL. For gs://, sign in with gcloud auth "
                                            + "login; for a private s3:// bucket, with aws sso login.",
                                        reference: shown)
                self.status = "Could not load \(shown)"
            }
        }
    }

    /// A reference's file name, for a URL without its query, which is where a
    /// signed URL keeps its signature.
    static func fileName(of path: String) -> String {
        BamReader.isRemote(path) ? URL(string: path)?.lastPathComponent ?? "the reference"
                                 : URL(fileURLWithPath: path).lastPathComponent
    }

    /// Makes a loaded reference the one in use, for every BAM open and those
    /// opened after of its build.
    private func use(_ loaded: ReferenceSequence, path: String, lengths: [String: Int], remember: Bool) {
        let suits = sources.isEmpty || ContigNames.agree(contigs, with: { lengths[$0] })
        if !suits {
            diagnostics.record(.warning,
                               what: "That reference is not this BAM's genome",
                               detail: "Its contigs differ from the BAM's in name or length, so bases will be missing or wrong.",
                               remedy: "Choose the FASTA the BAM was aligned to.",
                               reference: Session.canKeep(path) ? path : Self.fileName(of: path))
        }
        clearReferenceWarning()
        referenceSearch += 1
        reference = loaded
        referenceName = Self.fileName(of: path)
        referencePathInUse = path
        referenceOpened = true
        if sources.isEmpty {
            let shown = contigs.isEmpty ? nil : locus
            contigs = loaded.contigs
            build = GenomeBuild.infer(contigs: contigs)
            if annotationBuild != (build ?? .v38).rawValue { loadAnnotations() }
            showWithoutBam(annotationContigs, at: nil)
            if let shown, let name = ContigNames.spellings(of: shown.contig).first(where: { name in contigs.contains { $0.name == name } }) {
                locus = clamp(Locus(contig: name, start: shown.start, end: shown.end))
            } else if let contig = contigs.first {
                locus = Locus(contig: contig.name, start: 0, end: min(1000, contig.length))
            }
        }
        log.info("reference", "using \(referenceName)")
        status = "Using \(referenceName)"
        // Remembered for its build, so the choice survives a restart and other
        // BAMs of that build use it; a signed URL never is, as its signature is
        // a credential, and lapses.
        if remember, Session.canKeep(path) {
            preferences.rememberReference(path, build: suits && !contigs.isEmpty ? build?.rawValue
                                                    : BamReader.isRemote(path) ? GenomeBuild.infer(contigs: loaded.contigs)?.rawValue
                                                                               : ResourcePaths.genomeBuild(ofFasta: path))
        }
        // A CRAM already open was decoding against whatever it could find, or
        // nothing at all, so it is re-pointed here.
        for source in sources where source.isCram {
            source.useReference(path)
        }
        // Pooled readers hold the old reference, so they are dropped.
        ReaderPool.shared.evictAll()
        reloadBoth()
    }

    /// Bumped by every reference choice, so a search still running when one
    /// is picked cannot replace it with whatever the search found.
    private var referenceSearch = 0
    private var referenceWarning: UUID?

    private func clearReferenceWarning() {
        if let referenceWarning, diagnostics.banner?.id == referenceWarning {
            diagnostics.dismissBanner()
        }
        referenceWarning = nil
    }

    /// Carries a loaded reference from the search to the main actor.
    private struct FoundReference: @unchecked Sendable {
        let path: String
        let sequence: ReferenceSequence
    }

    /// Configured reference first, then a FASTA beside the BAM, then the
    /// standard local paths. Each needs a .fai to be usable.
    ///
    /// Searched off the main actor. Listing a folder on a network or cloud
    /// synced volume can take minutes, and done in place it froze the window,
    /// spinning pointer and nothing drawn, before a single read was shown.
    @discardableResult
    private func attachReference(besideBam path: String?) -> Task<Void, Never> {
        referenceSearch += 1
        let search = referenceSearch
        let preferences = self.preferences
        let contigs = self.contigs
        let build = self.build?.rawValue
        let inUse = contigs.isEmpty || referencePathInUse.isEmpty ? nil : referencePathInUse
        // A remote BAM has no folder of its own to look in.
        let beside: String? = path.flatMap { BamReader.isRemote($0) ? nil : $0 }
        let job = activity.begin("Finding a reference", detail: "searching the reference folders",
                                 background: true)
        return Task {
            let (found, mismatch) = await Task.detached(priority: .userInitiated) { () async -> (FoundReference?, String?) in
                var mismatch: String?
                let candidates = ResourcePaths.references(for: contigs, build: build, besideBam: beside,
                                                          preferences: preferences, preferring: inUse) { file, lengths in
                    guard mismatch == nil else { return }
                    let name = URL(fileURLWithPath: file).lastPathComponent
                    mismatch = "The contigs in this BAM do not match \(name)."
                    for contig in contigs {
                        let sizes = ContigNames.spellings(of: contig.name).compactMap { lengths[$0] }
                        if let size = sizes.first, !sizes.contains(contig.length) {
                            mismatch = "\(contig.name) is \(contig.length.formatted()) bp in this BAM and \(size.formatted()) bp in \(name)."
                            break
                        }
                    }
                }
                for candidate in candidates {
                    // A remote one, loaded from a URL before, needs its
                    // bucket's token first, and is held to the BAM's contigs
                    // once its .fai is read.
                    if BamReader.isRemote(candidate) {
                        if CloudStorage.isCloud(candidate), (try? await CloudStorage.shared.authorise(candidate)) == nil { continue }
                        guard let loaded = try? ReferenceSequence(path: candidate) else { continue }
                        let lengths = Dictionary(loaded.contigs.map { ($0.name, $0.length) }, uniquingKeysWith: { first, _ in first })
                        guard contigs.isEmpty || ContigNames.agree(contigs, with: { lengths[$0] }) else { continue }
                        return (FoundReference(path: candidate, sequence: loaded), nil)
                    }
                    if let loaded = try? ReferenceSequence(path: candidate) {
                        return (FoundReference(path: candidate, sequence: loaded), nil)
                    }
                }
                return (nil, mismatch)
            }.value
            self.activity.end(job)
            guard search == self.referenceSearch else { return }
            self.clearReferenceWarning()
            guard let found else {
                self.referenceBases = nil
                self.compareReferenceBases = nil
                self.referenceOpened = false
                self.reference = nil
                self.referenceName = ""
                self.referencePathInUse = ""
                guard path != nil else { return }
                let genome = build.map { "GRCh\($0) " } ?? ""
                let title = mismatch == nil ? "No \(genome)reference genome" : "Reference genome mismatch"
                self.diagnostics.record(.warning, what: title,
                                        detail: mismatch ?? "No readable, indexed FASTA was found for this BAM.",
                                        remedy: "Choose the indexed FASTA used to align this BAM from the status bar.")
                self.referenceWarning = self.diagnostics.banner?.id
                self.status = "\(title). Choose a matching FASTA from the status bar."
                return
            }
            self.reference = found.sequence
            self.referenceName = Self.fileName(of: found.path)
            self.referencePathInUse = found.path
            for source in self.sources where source.isCram {
                source.useReference(found.path)
            }
            // The reads may already be on screen, drawn without it, and a
            // CRAM's could not even be read without it, so those are fetched
            // again. A BAM's only need the bases to compare against.
            if self.sources.contains(where: \.isCram) {
                self.reload()
                self.reloadCompare()
            } else if self.showsTracks {
                self.referenceBases = self.referenceSlice(for: self.renderedLocus)
                if let compare = self.compareRenderedLocus {
                    self.compareReferenceBases = self.referenceSlice(for: compare)
                }
            }
        }
    }

    /// Gene names load quickly; the exon index is a 200 MB scan, so it arrives
    /// afterwards and the gene track fills in when it does.
    private func loadAnnotations() {
        let preferences = self.preferences
        let build = (self.build ?? .v38).rawValue
        annotationBuild = build
        isLoadingAnnotations = true
        annotationStatus = "loading genes…"
        let job = activity.begin("Loading gene annotation", detail: "build \(build)", background: true)
        Task {
            defer { self.activity.end(job) }
            // Found, read and marked up off the main actor: the folder checks
            // touch the same volumes as the reference search.
            let loaded = await Task.detached(priority: .userInitiated) { () -> LoadedGenes? in
                guard let directory = preferences.ensemblCandidate(build: build) else { return nil }
                let genes = try? GeneCatalog(directory: directory)
                if let genes, let panel = preferences.driverPanelCandidate(build: build) {
                    genes.applyDriverPanel(path: panel)
                }
                let vdj = [directory, ResourcePaths.builtInGenes(build: build)].compactMap { $0.map { $0 + "/igtcr_gene.tsv" } }
                    .first { FileManager.default.fileExists(atPath: $0) }
                    .flatMap { try? VdjGenes.load(path: $0) } ?? []
                return LoadedGenes(directory: directory, genes: genes, vdj: vdj)
            }.value
            guard build == self.annotationBuild else { return }
            self.isLoadingAnnotations = false
            guard let loaded else {
                self.geneCatalog = nil
                self.exonCatalog = nil
                self.vdjGenes = []
                self.refreshGenesInView()
                self.annotationStatus = "no ensembl cache"
                self.diagnostics.record(.warning,
                                        what: "No gene annotation",
                                        detail: "No ensembl_data_cache folder was found for build \(build).",
                                        remedy: "Point Settings, Paths, Ensembl at a folder containing ensembl_gene_data.csv.")
                self.goToPendingStart()
                return
            }
            let directory = loaded.directory
            let genes = loaded.genes
            self.geneCatalog = genes
            self.vdjGenes = loaded.vdj
            self.exonCatalog = nil
            self.goToPendingStart()
            if genes == nil {
                self.diagnostics.record(.failure,
                                        what: "Gene cache would not load",
                                        detail: "ensembl_gene_data.csv could not be read or parsed.",
                                        remedy: "Check the folder is an ensembl_data_cache directory.",
                                        reference: directory)
            }
            self.annotationStatus = genes.map {
                $0.driverCount > 0 ? "\($0.count) genes, \($0.driverCount) drivers" : "\($0.count) genes"
            } ?? "gene load failed"
            self.refreshGenesInView()

            // REX packs MANE's statuses with its GRCh38 genes; a cache of
            // one's own takes them from there.
            let mane = [directory, ResourcePaths.builtInGenes(build: build)].compactMap { $0.map { $0 + "/mane.tsv" } }
                .first { FileManager.default.fileExists(atPath: $0) }
            let exons = await Task.detached(priority: .utility) {
                try? ExonCatalog(directory: directory, mane: mane)
            }.value
            guard build == self.annotationBuild else { return }
            self.exonCatalog = exons
            if exons != nil { self.annotationStatus += " · exons" }
            self.refreshGenesInView()
        }
    }

    @PerceptionIgnored private var annotationBuild: Int?
    @PerceptionIgnored private var isLoadingAnnotations = false
    @PerceptionIgnored private var pendingStart: String?

    private func goToPendingStart() {
        guard let start = pendingStart else { return }
        pendingStart = nil
        if let gene = geneSuggestions(start).first(where: { $0.name.caseInsensitiveCompare(start) == .orderedSame }) {
            go(toGene: gene)
            log.info("open", "opened at the gene asked for")
            return
        }
        diagnostics.record(.warning, what: "Could not open at '\(start)'",
                           detail: "It is neither a region of this BAM nor a gene, so it opened on the first read.",
                           remedy: "Give a gene such as TP53, or a region such as chr17:7,668,000-7,688,000.")
    }

    /// Carries a loaded gene catalogue from its task to the main actor.
    private struct LoadedGenes: @unchecked Sendable {
        let directory: String
        let genes: GeneCatalog?
        let vdj: [Gene]
    }

    // MARK: - Contig naming

    /// Ensembl writes `11`; a BAM usually writes `chr11`.
    func bamContig(forEnsembl name: String) -> String? {
        Self.bamContig(forEnsembl: name, among: Set(contigs.map(\.name)))
    }

    /// A BAM's name for an Ensembl contig, which the BAM may or may not write
    /// with chr in front.
    nonisolated static func bamContig(forEnsembl name: String, among names: Set<String>) -> String? {
        names.contains(name) ? name : names.contains("chr" + name) ? "chr" + name : nil
    }

    private func ensemblContig(forBam name: String) -> String {
        name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
    }

    // MARK: - Navigation

    /// One entry point for anything that names a place: a gene, a region, a
    /// bare contig, a position. Two boxes meant typing a region into the gene
    /// box and watching nothing happen, with no hint as to why.
    func goToAnything(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // A pasted gs:// path is a BAM to open, not somewhere to go.
        if CloudStorage.isCloud(trimmed) {
            open(path: trimmed)
            return
        }

        // A locus wins when it parses, because a gene whose name happens to
        // look like a contig is far rarer than a pasted coordinate.
        if Locus.parse(trimmed, base: Coordinates.base, contigLength: { name in
            self.contigs.first { $0.name == name }?.length
        }) != nil {
            go(to: trimmed)
            return
        }
        if let gene = geneSuggestions(trimmed).first(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) ?? geneSuggestions(trimmed).first {
            go(toGene: gene)
            return
        }
        if geneCatalog == nil {
            diagnostics.record(.warning, what: "Cannot look up '\(trimmed)'",
                               detail: "No Ensembl gene cache is loaded, so gene names cannot be resolved.",
                               remedy: "Set the Ensembl path in Settings, or type a region such as chr17:7,668,000-7,688,000.")
            status = "No gene data loaded, so '\(trimmed)' could not be resolved"
            return
        }
        // A region on a contig the BAM lacks says so, and how its contigs are
        // named: it read as neither a gene nor a region, as nonsense does.
        if let colon = trimmed.firstIndex(of: ":"), colon != trimmed.startIndex,
           trimmed[trimmed.index(after: colon)...].first?.isNumber == true, !contigs.isEmpty {
            let name = String(trimmed[..<colon])
            let named = contigs.prefix(3).map(\.name).joined(separator: ", ")
            diagnostics.record(.warning, what: "Cannot go to '\(trimmed)'",
                               detail: "This BAM has no contig \(name).",
                               remedy: "Its contigs are named as \(named), and so on.")
            status = "This BAM has no contig \(name)"
            return
        }
        // A gene a typo away is offered, as TP53 for TP35.
        if let meant = geneCatalog?.nearestNames(to: trimmed), !meant.isEmpty {
            let options = meant.joined(separator: " or ")
            diagnostics.record(.warning, what: "Cannot go to '\(trimmed)'",
                               detail: "No gene or region is called that.",
                               remedy: "Did you mean \(options)?")
            status = "No gene \(trimmed). Did you mean \(options)?"
            return
        }
        diagnostics.record(.warning, what: "Cannot go to '\(trimmed)'",
                           detail: "It is neither a gene in the loaded cache nor a region this BAM has.",
                           remedy: "Try a region such as chr17:7,668,000-7,688,000.")
        status = "'\(trimmed)' is not a known gene or region"
    }

    func go(to text: String) {
        guard let parsed = Locus.parse(text, base: Coordinates.base, contigLength: { name in
            self.contigs.first { $0.name == name }?.length
        }) else {
            log.warning("navigate", "could not read what was given as a locus")
            status = "Could not read '\(text)' as a locus"
            return
        }
        jump(to: parsed)
        log.detail("navigate", "went to the region given")
    }

    /// Bumped as a remote reference's bases the gene track asked for land,
    /// so it draws their codons.
    private(set) var codonBasesLanded = 0
    @PerceptionIgnored private var codonReads: Set<String> = []

    /// The reference at 1-based positions on a contig, as for a codon. A
    /// remote reference's not held yet are read off the main thread, nil until
    /// they land: asked as the gene track drew, they were fetched over the
    /// network on the main thread, and the window stalled.
    func referenceBases(at positions: [Int], on contig: String) -> [UInt8]? {
        guard let reference, let contig = referenceContig(contig) else { return nil }
        if reference.isRemote, let first = positions.min(), let last = positions.max(),
           !reference.holds(contig: contig, start: first - 1, end: last) {
            let key = "\(contig):\(first)-\(last)"
            if codonReads.insert(key).inserted {
                Task {
                    await Task.detached(priority: .userInitiated) {
                        reference.prefetch(contig: contig, start: first - 1, end: last)
                    }.value
                    self.codonReads.remove(key)
                    if reference === self.reference { self.codonBasesLanded += 1 }
                }
            }
            return nil
        }
        var bases: [UInt8] = []
        for position in positions {
            guard let base = reference.bases(contig: contig, start: position - 1, end: position)?.first else { return nil }
            bases.append(base)
        }
        return bases
    }

    func go(toGene gene: Gene) {
        guard let target = gene.locus(padding: 2000, contigNamed: { self.bamContig(forEnsembl: $0) }) else {
            status = "\(gene.name) is on \(gene.contig), which this BAM does not have"
            return
        }
        jump(to: target)
    }

    /// Panning and zooming do not push history; only jumps do, which is what
    /// makes back and forward useful rather than a per-scroll undo.
    func pan(by bases: Int) {
        suppressHistory = true
        locus = clamp(locus.panned(by: bases))
        suppressHistory = false
        if windowsCover(locus, in: \.window) { showWithoutFetching(locus) } else { reload(afterMove: true) }
    }

    /// Zooms to a range swept out on the ruler.
    func zoomToRange(from: Int, to: Int, side: BrowserView.Side = .left) {
        let contig = side == .right ? (compareRenderedLocus ?? renderedLocus).contig
                                    : renderedLocus.contig
        // A handful of bases is a misclick, not a request for a 3 bp view.
        guard to - from >= 20 else { return }
        let target = clamp(Locus(contig: contig, start: from, end: to))
        if side == .right {
            moveCompare(to: target)
        } else {
            jump(to: target, afterMove: true)
        }
    }

    /// Zoom In and Zoom Out from the keys, a menu or a button. The base under
    /// the pointer stays where it is while the pointer is on the tracks, as a
    /// pinch keeps it; else a line pinned in view does; else the view zooms
    /// about its centre. In a split, the keys zoom the half under the
    /// pointer, a half's own buttons that half, and the toolbar's the first.
    func zoomInPlace(by factor: Double, side: BrowserView.Side? = nil) {
        let right = side.map { $0 == .right } ?? (isComparing && activeSide == .right && PointedBase.isOver)
        if right, let target = compareLocus {
            zoomCompare(by: factor, around: zoomAnchor(in: target))
        } else {
            zoom(by: factor, around: zoomAnchor(in: locus))
        }
    }

    private func zoomAnchor(in view: Locus) -> Int? {
        if PointedBase.isOver, let pointed = PointedBase.current, pointed.contig == view.contig,
           view.start <= pointed.position, pointed.position < view.end {
            return pointed.position
        }
        return markers.first { $0.contig == view.contig && view.start <= $0.position && $0.position < view.end }?.position
    }

    func zoom(by factor: Double, around anchor: Int? = nil) {
        zoom(to: locus.zoomed(by: factor, around: anchor))
    }

    /// The zoom slider's: the view `width` wide, zoomed from `start`, where
    /// its drag began, about a line pinned in it or else its centre.
    func zoom(toWidth width: Int, from start: Locus? = nil, gesture: Bool = false) {
        let from = start ?? locus
        guard width != locus.length else { return }
        zoom(to: from.zoomed(toLength: width, around: zoomAnchor(in: from)), gesture: gesture)
    }

    /// The view put at `target`, as a pinch or the wheel works it out from
    /// where its gesture began, `shift` into its first base.
    ///
    /// Zoomed out past what is read, the reads that are show at once at the
    /// new scale and the rest are read: for a pinch or the wheel, a
    /// `gesture`, once it rests. Read at every step, each step's read ran to
    /// its end on a reader of its own, and the last waited behind them all.
    func zoom(to target: Locus, shift: Double = 0, gesture: Bool = false) {
        suppressHistory = true
        locus = clamp(target)
        suppressHistory = false
        // Part way into a base only where it was put: one held at a contig's
        // end starts on its base.
        ViewShift.set(locus == target ? shift : 0, for: locus)
        // Zooming in stays inside the loaded window, so the rows hold still.
        if windowsCover(locus, in: \.window) { showWithoutFetching(locus); return }
        // Bases a remote reference does not hold yet come with the reads.
        showWithoutFetching(locus, readingBases: false)
        if gesture { readOnceRested(side: .left) } else { reload(afterMove: true) }
    }

    /// How long a pinch or the wheel rests before the view it rests on is
    /// read. A trackpad says when its fingers lift, and is read then; a
    /// wheel never says it has stopped.
    static let zoomRest: Duration = .milliseconds(150)

    /// Reads the view a pinch or the wheel zoomed a half to once it rests.
    private func readOnceRested(side: BrowserView.Side) {
        let right = side == .right
        (right ? compareRestingRead : restingRead)?.cancel()
        let waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.zoomRest)
            guard !Task.isCancelled, let self else { return }
            self.readZoomedView(side: side)
        }
        if right { compareRestingRead = waiting } else { restingRead = waiting }
    }

    /// A pinch or a trackpad's zoom ended, its fingers lifted: the view it
    /// ended on is read at once, not after a rest.
    func zoomEnded(side: BrowserView.Side) {
        guard let waiting = side == .right ? compareRestingRead : restingRead else { return }
        waiting.cancel()
        readZoomedView(side: side)
    }

    /// Reads a half's view, zoomed to, unless what is read, or being read,
    /// holds it.
    private func readZoomedView(side: BrowserView.Side) {
        if side == .right {
            compareRestingRead = nil
            guard let view = compareLocus,
                  !(windowsCover(view, in: \.compareWindow) && view.length <= Self.readSpanLimit),
                  !(compareFetching?.contains(view) ?? false) else { return }
            reloadCompare(afterMove: true)
        } else {
            restingRead = nil
            guard !windowsCover(locus, in: \.window), !(fetching?.contains(locus) ?? false) else { return }
            reload(afterMove: true)
        }
    }

    /// Stops the read of a half's view under way, from Escape on its reads
    /// or the Stop on its card: the half goes back to the last view it
    /// showed with every read in it.
    func stopReading(side: BrowserView.Side) {
        if side == .right {
            guard isCompareLoading else { return }
            compareFetchGeneration += 1
            compareFetchTask?.cancel()
            compareFetchTask = nil
            compareFetching = nil
            compareRestingRead?.cancel()
            isCompareLoading = false
            if let back = compareWholeView, back.contig == compareLocus?.contig {
                compareLocus = back
                showCompare(back)
            }
        } else {
            guard sources.contains(where: \.isLoading) else { return }
            fetchGeneration += 1
            fetchTask?.cancel()
            fetchTask = nil
            fetching = nil
            restingRead?.cancel()
            isLoading = false
            for source in sources { source.isLoading = false }
            if let back = wholeView, back.contig == locus.contig {
                suppressHistory = true
                locus = back
                suppressHistory = false
                showWithoutFetching(back)
            }
        }
        log.info("fetch", "stopped by hand")
    }

    private func clamp(_ candidate: Locus) -> Locus {
        guard let length = contigs.first(where: { $0.name == candidate.contig })?.length else {
            return candidate
        }
        return candidate.clamped(to: length)
    }

    // MARK: - Suggestions

    func geneSuggestions(_ prefix: String) -> [Gene] {
        geneCatalog?.suggestions(prefix: prefix, limit: 8) ?? []
    }

    /// Read names from the current window that start with what has been typed.
    private(set) var readSuggestions: [String] = []
    @PerceptionIgnored private var readSuggestionLookup: Task<Void, Never>?

    /// Looks them up off the main actor, in one pass over the window's reads.
    /// The window keeps hashes, not names, and asking the BAM for them a read
    /// at a time, from the toolbar's body, froze the window on a large BAM.
    func suggestReads(_ prefix: String) {
        let prefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        readSuggestionLookup?.cancel()
        guard let source = sources.first, let window = source.window, prefix.count >= 2 else {
            readSuggestions = []
            return
        }
        let key = readerKey(for: source)
        let wanted = prefix.uppercased()
        readSuggestionLookup = Task {
            let lookup = Task.detached(priority: .userInitiated) {
                // Only reads the window holds: some in the BAM are filtered out of it.
                let shown = Set(window.nameHash)
                return try? ReaderPool.shared.withReader(key) { reader in
                    try reader.readNames(in: window.locus.regionString, limit: 8,
                                         shouldStop: { Task.isCancelled }) {
                        $0.uppercased().hasPrefix(wanted) && shown.contains(NameHash.of($0))
                    }
                }
            }
            let names = await withTaskCancellationHandler { await lookup.value } onCancel: { lookup.cancel() }
            guard !Task.isCancelled else { return }
            self.readSuggestions = names ?? []
        }
    }

    // MARK: - Fetch

    /// The interval actually fetched: the view with a margin either side.
    ///
    /// Packing is a greedy left to right fill over whatever is in the window,
    /// so fetching exactly the view meant every pan repacked from a different
    /// starting set and the whole pile jumped. With a margin, panning inside
    /// it reuses the packed window and the rows hold still.
    private func fetchInterval(for view: Locus) -> Locus {
        let margin = min(max(view.length, 2_000), 50_000)
        return clamp(Locus(contig: view.contig,
                           start: max(0, view.start - margin),
                           end: view.end + margin))
    }

    /// True when `view` is already inside what every source holds for that
    /// half, so nothing has to be read again.
    private func windowsCover(_ view: Locus, in held: KeyPath<BamSource, AlignmentWindow?>) -> Bool {
        !sources.isEmpty && liveSources.allSatisfy { $0[keyPath: held]?.locus.contains(view) ?? false }
    }

    /// The sources still read from their files: all but those whose file
    /// changed on disk since they opened it, which keep what they had.
    var liveSources: [BamSource] { sources.filter { $0.changedOnDisk == nil } }

    /// Stops reading a local source whose file or index changed on disk since
    /// it was opened: written over, replaced or gone. Read again, an open
    /// reader takes the old index's offsets into the new bytes, and a new one
    /// a file its window was never built from. It keeps the reads it has and
    /// says so under its name and in Problems, a warning when found by a read
    /// and a note when it is being opened again. True when it had changed.
    @discardableResult
    private func freezeIfChanged(_ source: BamSource, reopening: Bool = false) -> Bool {
        guard source.changedOnDisk == nil, let stamp = source.stamp else { return false }
        let now = FileStamp.of(path: source.path, indexPath: source.indexPath)
        guard now != stamp else { return false }
        // Kept while zoomed out past the reads: what it had is what it keeps.
        if source.window == nil { source.window = source.heldWindow }
        if source.compareWindow == nil { source.compareWindow = source.heldCompareWindow }
        source.heldWindow = nil
        source.heldCompareWindow = nil
        let file = source.name
        source.markChanged(at: now?.modified ?? Date())
        // Its idle readers hold the old file open, and nothing lends them again.
        ReaderPool.shared.evict(path: source.path)
        // Said where it stays: the status line is the next read's.
        diagnostics.record(reopening ? .note : .warning, what: "\(file) changed on disk",
                           detail: "It was written over or replaced since it was opened. Its track, now \(source.name), "
                               + "keeps the reads it had read and reads nothing more from it.",
                           remedy: reopening ? "" : "Open it again to read the new file as a track of its own.")
        status = "\(file) changed on disk. It keeps the reads it had; open it again for the new file"
        return true
    }

    /// Stops reading every local source whose file changed on disk since it
    /// was opened, before a fetch can read it.
    private func freezeChangedFiles() {
        for source in liveSources { freezeIfChanged(source) }
    }

    /// The reference that is loaded, for a source that has none of its own.
    private var loadedReference: String? { referencePathInUse.isEmpty ? nil : referencePathInUse }

    /// The pooled reader a source is read through. Every read of a source goes
    /// through this one key, so a CRAM decodes with the loaded reference
    /// everywhere, and a remote BAM's header and index are fetched once.
    ///
    /// Only a CRAM needs the reference to decode, so only a CRAM's key holds
    /// it: a BAM keeps its reader when one is found later, which for a remote
    /// BAM is a header and index already downloaded.
    func readerKey(for source: BamSource) -> ReaderPool.Key {
        ReaderPool.Key(path: source.path, indexPath: source.indexPath,
                       referenceFasta: source.isCram ? reference(for: source) : nil, stamp: source.stamp)
    }

    /// A source's own reference, or the loaded one when it has none.
    private func reference(for source: BamSource) -> String? {
        source.referenceFasta ?? loadedReference
    }

    typealias FetchedWindows = [(UUID, Result<AlignmentWindow, Error>)]

    /// Reads `target` from every source, each on its own reader so they run in
    /// parallel. Both halves fetch through here, so they fetch alike. What it
    /// reads with is taken now, when asked, not when the fetch gets to run.
    /// Where rows are put in order and reads grouped: a line pinned in the
    /// view, as a junction's is, or else the view's centre, as IGV sorts.
    private func sortLine(in view: Locus) -> Int {
        markers.first { $0.contig == view.contig && view.start <= $0.position && $0.position <= view.end }?.position
            ?? view.centre
    }

    /// Every line pinned in the view: both ends of a short deletion, so a read
    /// split at either is grouped by it.
    private func junctionLines(in view: Locus) -> [Int] {
        markers.filter { $0.contig == view.contig && view.start <= $0.position && $0.position <= view.end }.map(\.position)
    }

    private func windowFetch(_ target: Locus, sortAt line: Int,
                             junctions: [Int], side: BrowserView.Side) -> @Sendable () async -> FetchedWindows {
        let junction = junctionContext()
        let pairs = settings.viewAsPairs
        let pinned = settings.highlighted
        let loadSequence = settings.baseDisplay.loadsSequence
        let activeRules = rules
        let lowQuality = self.lowQuality
        // Sorting by base puts calls other than the reference first, so it
        // needs the reference's own base at the line.
        let sortReference = activeRules.sortKey == .base ? referenceBases(at: [line + 1], on: target.contig)?.first : nil
        let softClipsShown = settings.showSoftClips
        let includeUnmapped = settings.showUnmapped
        // Each BAM's own steps, which the overlay over its reads says.
        let requests = liveSources.map { source -> (UUID, ReaderPool.Key, LoadProgress) in
            let progress = LoadProgress("Starting to read the reads in view")
            if side == .right { source.compareLoadProgress = progress } else { source.loadProgress = progress }
            return (source.id, readerKey(for: source), progress)
        }
        return {
            await withTaskGroup(of: (UUID, Result<AlignmentWindow, Error>).self) { group in
                for (id, key, progress) in requests {
                    group.addTask {
                        (id, await Self.loadWindow(key, locus: target, junction: junction, viewAsPairs: pairs,
                                                   pinned: pinned, loadSequence: loadSequence,
                                                   rules: activeRules, sortAt: line, sortReference: sortReference,
                                                   softClipsShown: softClipsShown,
                                                   includeUnmapped: includeUnmapped, junctions: junctions,
                                                   lowQuality: lowQuality, progress: progress))
                    }
                }
                var collected: FetchedWindows = []
                for await result in group { collected.append(result) }
                return collected
            }
        }
    }

    /// What the opened SV tells grouping by junction evidence: a tolerance
    /// widened by its homology and its confidence window, and each end's
    /// other end, so a pair counts as discordant only with its mate there.
    private func junctionContext() -> ReadRules.JunctionContext {
        guard let variant = activeStructuralVariant else { return .init() }
        let window = (variant.field("CIPOS") ?? "").split(separator: ",").compactMap { Int($0) }.map(abs).max() ?? 0
        var context = ReadRules.JunctionContext(tolerance: 3 + max(variant.homology.count, window))
        if let end = variant.end {
            context.partners[variant.start.edge] = .init(contig: viewContig(end.contig), position: end.edge)
            context.partners[end.edge] = .init(contig: viewContig(variant.start.contig), position: variant.start.edge)
        }
        return context
    }

    /// Moves the view without refetching, when the data is already loaded.
    /// Everything that changes what is stored calls reload instead.
    func showWithoutFetching(_ view: Locus, readingBases: Bool = true) {
        renderedLocusValue = view
        updateInsertionColumns()
        referenceBases = referenceSlice(for: view, readingLater: readingBases)
        if windowsCover(view, in: \.window) { wholeView = view }
        refreshGenesInView()
        refreshVariantsInView()
        if !sources.isEmpty {
            status = "\(sources.compactMap(\.window).reduce(0) { $0 + $1.count }) reads in window"
        }
    }

    /// Reads are fetched up to this span. A whole chromosome is tens of
    /// millions of records, and fetching them anyway made zooming out stall
    /// with nothing on screen to say why. Past it the view says to zoom in.
    nonisolated static let readSpanLimit = 150_000
    /// Reference bases are read as far as reads are, for their mismatches and
    /// the depth histogram's alleles zoomed out. The slice was read for any
    /// span, on the main actor, so a chromosome-wide view read the whole
    /// chromosome from disk before it could draw.
    static let baseSpanLimit = readSpanLimit

    /// `readingLater` false leaves bases a remote reference does not hold
    /// unread: a zoom past what is read reads them with the reads, once it
    /// rests, where at each of its steps it read the whole view's again.
    func referenceSlice(for view: Locus, readingLater: Bool = true) -> [UInt8]? {
        guard view.length <= Self.baseSpanLimit, let contig = referenceContig(view.contig), let reference else { return nil }
        // A remote reference's bases not yet read are read off the main
        // thread, and the view is given them when they land.
        guard reference.holds(contig: contig, start: view.start, end: view.end) else {
            if readingLater { readReferenceLater(view, contig: contig) }
            return nil
        }
        return reference.bases(contig: contig, start: view.start, end: view.end)
    }

    /// Reads a remote reference's bases for a view off the main thread, then
    /// gives them to each half still showing it. A gs:// one's token can lapse
    /// while the Mac sleeps, so a read that fails is tried once more with a
    /// new one, as the reads' is. Failing again, the view is left without
    /// bases, and says so, rather than asking on and on.
    private func readReferenceLater(_ view: Locus, contig: String) {
        guard let reference else { return }
        unreadReference = nil
        Task {
            func read() async -> Bool {
                await Task.detached(priority: .userInitiated) {
                    reference.prefetch(contig: contig, start: view.start, end: view.end)
                }.value
                return reference.holds(contig: contig, start: view.start, end: view.end)
            }
            var held = await read()
            if !held, CloudStorage.isCloud(reference.path),
               (try? await CloudStorage.shared.renew(ifOlderThan: 0)) != nil { held = await read() }
            guard reference === self.reference else { return }
            guard held else {
                self.unreadReference = view
                self.log.warning("reference", "its bases for the view could not be read")
                return
            }
            let bases = reference.bases(contig: contig, start: view.start, end: view.end)
            if self.renderedLocus == view { self.referenceBases = bases }
            if self.compareRenderedLocus == view { self.compareReferenceBases = bases }
        }
    }

    /// A view whose bases a remote reference could not be read for.
    private(set) var unreadReference: Locus?

    /// Starts reading a remote reference's bases over the span a view's reads
    /// are fetched for, alongside them. A local reference's are read as the
    /// view is drawn.
    private func prefetchReference(for view: Locus, fetching span: Locus) {
        guard let reference, reference.isRemote, view.length <= Self.baseSpanLimit,
              let contig = referenceContig(span.contig) else { return }
        Task.detached(priority: .userInitiated) {
            reference.prefetch(contig: contig, start: span.start, end: span.end)
        }
    }

    /// Gives a remote reference's bases for a view a moment to come, so it
    /// usually lands with them. Past that its reads land without them and
    /// the bases follow, rather than the reads waiting on the network: a
    /// jump to another chromosome took over a second on a bucket.
    private func awaitReference(for view: Locus) async {
        guard let reference, reference.isRemote, view.length <= Self.baseSpanLimit,
              let contig = referenceContig(view.contig) else { return }
        if !reference.holds(contig: contig, start: view.start, end: view.end) {
            for source in sources {
                for progress in [source.loadProgress, source.compareLoadProgress] {
                    progress?.step("Fetching the reference's bases for the view over the network")
                }
            }
        }
        var waited = 0
        while waited < 300, !reference.holds(contig: contig, start: view.start, end: view.end) {
            try? await Task.sleep(for: .milliseconds(20))
            waited += 20
        }
    }

    private(set) var insertionColumns: [Locus: [InsertionColumn]] = [:]
    nonisolated static let insertionSpanLimit = 2_000

    /// One insertion site opened or closed by hand, over what Expand
    /// insertions says: from its mark on the depth histogram, as wide as its
    /// longest insertion, or from a read's menu, as wide as that read's.
    enum InsertionChoice: Equatable {
        case open(width: Int?)
        case closed
    }
    private(set) var insertionChoices: [String: [Int: InsertionChoice]] = [:]

    func isInsertionOpen(at site: Int, on contig: String) -> Bool {
        insertionColumns.contains { $0.key.contig == contig && $0.value.contains { $0.position == site } }
    }

    /// A mark clicked: its site's column opens, or closes.
    func toggleInsertion(at site: Int, on contig: String) {
        insertionChoices[contig, default: [:]][site] = isInsertionOpen(at: site, on: contig) ? .closed : .open(width: nil)
        updateInsertionColumns()
    }

    /// A read's insertion opened as wide as it is, or its site closed.
    func chooseInsertion(at site: Int, on contig: String, width: Int?) {
        insertionChoices[contig, default: [:]][site] = width.map { .open(width: $0) } ?? .closed
        updateInsertionColumns()
    }

    /// Expand insertions turned on or off speaks for every site again.
    func clearInsertionChoices() {
        insertionChoices = [:]
    }

    func updateInsertionColumns() {
        var columns: [Locus: [InsertionColumn]] = [:]
        let views: [(Locus?, [AlignmentWindow])] = [(renderedLocus, sources.compactMap(\.window)),
                                                   (compareRenderedLocus, sources.compactMap(\.compareWindow))]
        for case let (view?, windows) in views where view.length <= Self.insertionSpanLimit {
            let chosen = (insertionChoices[view.contig] ?? [:]).filter { view.start < $0.key && $0.key < view.end }
            guard settings.expandsInsertions || !chosen.isEmpty else { continue }
            // Every site's longest insertion, and the sites that recur, which
            // are the ones Expand insertions opens and a mark sits over.
            var widths: [Int: Int] = [:]
            var recurring = Set<Int>()
            let cutoff = settings.insertionCutoff
            let share = Double(cutoff.percent) / 100
            for window in windows {
                for site in window.insertionCounts(in: view) {
                    widths[site.position] = max(widths[site.position] ?? 0, site.width)
                    if AlignmentWindow.recurs(reads: site.reads, depth: site.depth,
                                              minimumReads: cutoff.reads, share: share) {
                        recurring.insert(site.position)
                    }
                }
            }
            let open = widths.compactMap { site, longest -> InsertionColumn? in
                switch chosen[site] {
                case .closed: return nil
                case .open(let width): return InsertionColumn(position: site, width: width ?? longest)
                case nil: return settings.expandsInsertions && recurring.contains(site)
                    ? InsertionColumn(position: site, width: longest) : nil
                }
            }
            if !open.isEmpty { columns[view] = open.sorted { $0.position < $1.position } }
        }
        if columns != insertionColumns { insertionColumns = columns }
        if Workspace.shared.map({ $0.active === self }) ?? true { InsertionColumns.replace(columns) }
    }

    /// The reference under a read, read off the main thread first where it
    /// is remote and its chunks there are not held yet.
    func loadReadReference(for read: ReadDetail) async -> ReadReference? {
        let start = max(0, read.position - read.leadingSoftClip)
        let end = read.endPosition + read.trailingSoftClip
        if let reference, end > start, let contig = referenceContig(read.contig),
           !reference.holds(contig: contig, start: start, end: end) {
            await Task.detached(priority: .userInitiated) {
                reference.prefetch(contig: contig, start: start, end: end)
            }.value
        }
        return readReference(for: read)
    }

    func readReference(for read: ReadDetail) -> ReadReference? {
        let start = max(0, read.position - read.leadingSoftClip)
        let end = read.endPosition + read.trailingSoftClip
        guard let reference, end > start, let contig = referenceContig(read.contig),
              let bases = reference.bases(contig: contig, start: start, end: end) else { return nil }
        return ReadReference(start: start, bases: bases)
    }

    func referenceContig(_ contig: String) -> String? {
        guard let reference else { return nil }
        guard let length = contigs.first(where: { $0.name == contig })?.length else {
            return reference.length(of: contig) == nil ? nil : contig
        }
        return ContigNames.match(contig, length: length, in: reference.length(of:))
    }

    /// What the reference track says when it has no bases to draw.
    func referenceNote(for view: Locus) -> String {
        guard let reference else { return "Reference not loaded" }
        // A GRCh37 BAM against a GRCh38 reference asks for "1" from a file
        // that only has "chr1", which zooming in would never fix.
        if referenceContig(view.contig) == nil {
            return ContigNames.spellings(of: view.contig).contains { reference.length(of: $0) != nil }
                ? "The loaded reference's \(view.contig) is not this BAM's: another genome build"
                : "The loaded reference has no contig \(view.contig)"
        }
        // A remote reference's bases on their way over the network.
        if reference.isRemote, view.length <= Self.baseSpanLimit, let contig = referenceContig(view.contig),
           !reference.holds(contig: contig, start: view.start, end: view.end) {
            return unreadReference == view ? "Could not read the reference's bases. Reload\(KeyCommand.hint("reload")) tries again"
                                           : "Reading the reference's bases"
        }
        // The track's name says it is the reference.
        return "Zoom in to read bases"
    }

    /// What the reads track should say when it has nothing it can draw.
    /// Whether a half's reads are still being fetched.
    func isFetching(_ source: BamSource, side: BrowserView.Side) -> Bool {
        side == .right ? isCompareLoading : source.isLoading
    }

    func canvasMessage(for source: BamSource, side: BrowserView.Side = .left) -> String? {
        let shown = side == .right ? (compareRenderedLocus ?? renderedLocus) : renderedLocus
        if shown.length > Self.readSpanLimit {
            return "Zoom in to see reads: this view is \(Coordinates.grouped(shown.length)) bp, "
                + "reads show below \(Coordinates.grouped(Self.readSpanLimit)) bp"
        }
        return nil
    }

    /// Depth over a view too wide for reads, estimated from each BAM's index,
    /// for its coverage track; dropped if the view moves on before it lands.
    /// The tags the reads in view carry, with their types and the values
    /// seen, for the list of what Where and the colour rules can name.
    private(set) var tagsInView: [TagSummary] = []
    private(set) var tagsLookedAt = 0

    /// Looks again at the first reads in view, each time Filter or the
    /// colour rules open: tags differ from one BAM to the next.
    func surveyTags() {
        guard let source = sources.first else {
            tagsInView = []
            tagsLookedAt = 0
            return
        }
        let key = readerKey(for: source)
        let view = locus
        Task {
            let found = await Task.detached(priority: .utility) { () -> (tags: [TagSummary], reads: Int)? in
                try? ReaderPool.shared.withReader(key) { reader in try TagSummary.survey(reader: reader, locus: view) }
            }.value
            guard let found else { return }
            self.tagsInView = found.tags
            self.tagsLookedAt = found.reads
        }
    }

    private func estimateDepth(over view: Locus, side: BrowserView.Side) {
        let generation = side == .right ? compareFetchGeneration : fetchGeneration
        for source in liveSources {
            let key = readerKey(for: source)
            Task {
                let made = await Task.detached(priority: .userInitiated) { () -> DepthEstimate? in
                    try? ReaderPool.shared.withReader(key) { reader in
                        try DepthEstimate.estimate(reader: reader, over: view)
                    }
                }.value
                guard generation == (side == .right ? self.compareFetchGeneration : self.fetchGeneration) else { return }
                if side == .right { source.compareEstimate = made } else { source.estimate = made }
            }
        }
    }

    /// Reads the view. `afterMove` says only the view moved, so the reads
    /// kept while it was zoomed out past what is read come back when they
    /// cover it; any other reload drops them.
    func reload(afterMove: Bool = false) {
        // A newer read replaces the one under way, which stops rather than
        // running to its end beside it.
        fetchTask?.cancel()
        fetchTask = nil
        fetching = nil
        restingRead?.cancel()
        freezeChangedFiles()
        if !afterMove {
            windowsCurrent = false
            for source in sources { source.heldWindow = nil }
        }
        guard !sources.isEmpty else {
            fetchGeneration += 1
            isLoading = false
            // Tracks without a BAM have nothing to fetch, so the view moves at once.
            if showsTracks { showWithoutFetching(locus) }
            return
        }
        fetchGeneration += 1
        let generation = fetchGeneration
        let view = locus

        // Too wide to fetch: say so straight away rather than trying.
        if view.length > Self.readSpanLimit {
            for source in liveSources {
                if windowsCurrent, let window = source.window { source.heldWindow = window }
                source.window = nil
                source.isLoading = false
            }
            isLoading = false
            renderedLocusValue = view
            wholeView = view
            updateInsertionColumns()
            referenceBases = nil
            refreshGenesInView()
            refreshVariantsInView()
            status = "Zoom in to see reads"
            estimateDepth(over: view, side: .left)
            return
        }

        // Zoomed back in to the reads kept: shown again, not read again,
        // which took 40 s at 20,000x.
        let live = liveSources
        let kept = live.map(\.heldWindow)
        for source in live { source.heldWindow = nil }
        if kept.allSatisfy({ $0?.locus.contains(view) ?? false }) {
            for (source, window) in zip(live, kept) {
                source.window = window
                source.isLoading = false
            }
            isLoading = false
            showWithoutFetching(view)
            findFusionSupport()
            log.detail("fetch", "shown from the reads kept while zoomed out")
            return
        }

        let target = fetchInterval(for: view)
        let fetch = windowFetch(target, sortAt: sortLine(in: view), junctions: junctionLines(in: view), side: .left)
        prefetchReference(for: view, fetching: target)
        let loadSequence = settings.baseDisplay.loadsSequence

        isLoading = true
        fetching = target
        refreshGenesInView()

        let startedAt = Date()
        for source in liveSources { source.isLoading = true }
        // How soon the buckets answer, taken while the reads come, for the log.
        let hosts = Set(sources.compactMap { Ping.host(of: $0.path) })
        let pinging = hosts.isEmpty ? nil : Task { await Ping.shared.slowest(of: hosts) }

        fetchTask = Task {
            let results = await fetch()
            await self.awaitReference(for: view)

            guard generation == self.fetchGeneration else { return }
            self.fetching = nil

            // A pan inside what was already there draws without a fetch, so
            // the view can have moved while this one was on its way. It lands
            // where the view is now, or fetches that once it has moved past.
            let shown = target.contains(self.locus) ? self.locus : view
            guard shown == self.locus else { self.reload(afterMove: true); return }

            // Reference slice and every window land in the same update, so no
            // frame can pair new bases with an old locus.
            self.referenceBases = self.referenceSlice(for: shown)
            self.renderedLocusValue = shown
            self.wholeView = shown
            self.refreshVariantsInView()
            let elapsed = Date().timeIntervalSince(startedAt)
            let fetchedCount = results.compactMap { try? $0.1.get() }.reduce(0) { $0 + $1.count }
            let line = "\(fetchedCount) reads over \(target.length) bases in \(Int(elapsed * 1000)) ms"
            if let pinging, results.allSatisfy({ (try? $0.1.get()) != nil }) {
                // Logged once the ping is back, all but always before the reads
                // are; they land meanwhile, without waiting for it.
                Task { self.log.detail("fetch", line + ((await pinging.value).map { ", ping \($0) ms" } ?? "")) }
            } else {
                self.log.detail("fetch", line)
            }
            for (id, fetched) in results {
                guard let source = self.source(id) else { continue }
                if case .success(let window) = fetched {
                    source.window = window
                    source.renderedLocus = shown
                    if source.topQuality == nil { source.topQuality = window.topQuality }
                }
                source.isLoading = false
            }
            if results.allSatisfy({ (try? $0.1.get()) != nil }) { self.windowsCurrent = true }
            self.isLoading = false
            self.updateInsertionColumns()
            self.findFusionSupport()

            for (id, fetched) in results {
                guard case .failure(let error) = fetched else { continue }
                let source = self.source(id)
                let name = source?.name ?? "a BAM"
                // An error quotes the address, and a signed URL's, signature
                // and all, is a credential: shown as its host and name. The
                // index first, whose address can begin with the file's.
                let hidden = [source?.indexPath, source?.path].compactMap { $0 }.filter(BamReader.isRemote)
                self.diagnostics.record(error,
                                        what: "Could not read \(name)",
                                        reference: target.regionString,
                                        hiding: hidden)
            }

            let windows = results.compactMap { try? $0.1.get() }
            let total = windows.reduce(0) { $0 + $1.count }
            let bytes = windows.reduce(0) { $0 + $1.approximateBytes }
            var parts = ["\(counted(total, "read")) across \(counted(self.sources.count, "BAM"))"]
            let hidden = windows.reduce(0) { $0 + $1.hiddenByDownsampling }
            if hidden > 0 { parts.append("\(hidden) hidden by downsampling") }
            if !loadSequence { parts.append("bases off") }
            if self.reference == nil { parts.append("no reference") }
            parts.append(formatBytes(bytes))
            self.status = parts.joined(separator: ", ")
        }
    }

    /// Borrowed rather than opened: for a remote source, opening means
    /// downloading the header and the whole index again on every pan.
    private nonisolated static func loadWindow(_ key: ReaderPool.Key,
                                               locus: Locus, junction: ReadRules.JunctionContext, viewAsPairs: Bool,
                                               pinned: Set<UInt64>, loadSequence: Bool,
                                               rules: ReadRules, sortAt line: Int, sortReference: UInt8?,
                                               softClipsShown: Bool,
                                               includeUnmapped: Bool, junctions: [Int], lowQuality: Int,
                                               progress: LoadProgress? = nil)
        async -> Result<AlignmentWindow, Error> {
        // On a GCD thread, not Swift's cooperative pool, which a zoom out
        // filled with reads waiting on the engine until all of REX's
        // background work stood still; and stopped, cancelled with the fetch
        // it is part of, when a newer one replaces it.
        @Sendable func attempt() async -> Result<AlignmentWindow, Error> {
            await offThePool { stopped in
                // The thrown error is carried out rather than discarded.
                // Reporting a guess in its place sends people to rebuild an
                // index that was never the problem.
                Result {
                    try ReaderPool.shared.withReader(key) { reader in
                        try AlignmentWindow.fetch(reader: reader, locus: locus,
                                                  viewAsPairs: viewAsPairs,
                                                  pinned: pinned, loadSequence: loadSequence,
                                                  rules: rules, sortAt: line, sortReference: sortReference,
                                                  softClipsShown: softClipsShown,
                                                  includeUnmapped: includeUnmapped, junctions: junctions,
                                                  junction: junction, alleleMinimumQuality: lowQuality,
                                                  progress: progress, shouldStop: stopped)
                    }
                }
            }
        }
        let first = await attempt()
        // A gs:// token can lapse while the Mac sleeps, before the next
        // renewal: renew it and try once more, on new handles.
        guard case .failure(let error) = first, !(error is CancellationError), !Task.isCancelled,
              CloudStorage.isCloud(key.path) else { return first }
        progress?.step("Renewing the gcloud token, which lapsed, and asking again")
        do { try await CloudStorage.shared.renew(ifOlderThan: 0) } catch { return .failure(error) }
        ReaderPool.shared.evict(path: key.path, keepingFile: true)
        return await attempt()
    }

    private func refreshGenesInView() { refreshGenes(at: locus, compare: false) }

    /// The gene track's Expand VDJ Genes: IMGT's IG and TR genes added to
    /// Ensembl's, in both halves of a split.
    func setExpandsVdjGenes(_ on: Bool) {
        settings.expandsVdjGenes = on
        refreshGenesInView()
        refreshCompareGenes()
    }

    private func refreshCompareGenes() {
        guard let target = compareLocus else { compareGenesInView = []; return }
        refreshGenes(at: target, compare: true)
    }

    /// Both halves of a split need their own gene list, and a fusion is the
    /// case where the two sides land in different genes, so this is the point.
    ///
    /// Each side drops only its own earlier lookup: one count for both sides
    /// had a split's right side throw away the genes found for its left.
    private func refreshGenes(at locus: Locus, compare: Bool) {
        if compare { compareGeneLookup?.cancel() } else { geneLookup?.cancel() }
        guard let geneCatalog else {
            if compare { compareGenesInView = [] } else { genesInView = [] }
            return
        }
        let contig = ensemblContig(forBam: locus.contig)
        let target = locus
        let exons = exonCatalog
        let vdj = settings.expandsVdjGenes ? vdjGenes : []

        let lookup = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            let hits = geneCatalog.genes(overlapping: Locus(contig: contig, start: target.start, end: target.end))
            // Every gene in view, which the track packs into rows. Only the
            // first six were kept, so a busy view lost the rest without a word.
            // Each is its MANE Select or canonical transcript, then its MANE
            // Plus Clinical ones, in order of where the first starts.
            var resolved: [[(gene: Gene, transcript: Transcript?)]] = []
            for gene in hits {
                // A whole chromosome is thousands of lookups, wasted once the view moves on.
                if Task.isCancelled { return }
                let shown = exons?.shownTranscripts(forGene: gene.id) ?? []
                resolved.append(shown.isEmpty ? [(gene, nil)] : shown.map { (gene, $0) })
            }
            // IMGT's VDJ genes, when asked for, where Ensembl has none of the
            // same name there.
            for gene in vdj where gene.contig == contig && gene.overlaps(target) && !hits.contains(where: {
                VdjGenes.sameName($0.name, gene.name) && $0.start <= gene.end && gene.start <= $0.end
            }) {
                resolved.append([(gene, VdjGenes.block(gene))])
            }
            let found = resolved.sorted { ($0[0].transcript?.start ?? $0[0].gene.start)
                                          < ($1[0].transcript?.start ?? $1[0].gene.start) }.flatMap { $0 }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                if compare { self.compareGenesInView = found } else { self.genesInView = found }
            }
        }
        if compare { compareGeneLookup = lookup } else { geneLookup = lookup }
    }

    // MARK: - Inspection

    /// Hover's card for a read: its record read as a click reads it, opening
    /// nothing, the last few kept as the pointer goes back and forth.
    func cardContent(sourceId: UUID, index: Int, side: BrowserView.Side) async -> ReadCard.Content? {
        let right = side == .right
        guard let source = source(sourceId), let window = right ? source.compareWindow : source.window,
              index >= 0, index < window.count else { return nil }
        let contig = right ? (compareRenderedLocus ?? renderedLocus).contig : renderedLocus.contig
        let record = window.recordKey(index)
        let detail: ReadDetail
        if let kept = cardDetails.first(where: { $0.source == sourceId && $0.record == record })?.detail {
            detail = kept
        } else {
            let key = readerKey(for: source)
            let found = await Task.detached(priority: .userInitiated) {
                try? ReaderPool.shared.withReader(key) { try $0.detail(contig: contig, record: record) }
            }.value
            guard let found = found ?? nil else { return nil }
            detail = found
            cardDetails.append((sourceId, record, found))
            if cardDetails.count > 16 { cardDetails.removeFirst() }
        }
        return ReadCard.Content(detail: detail, reference: readReference(for: detail), lowQuality: lowQuality,
                                topQuality: source.topQuality ?? 41)
    }

    @PerceptionIgnored private var cardDetails: [(source: UUID, record: AlignmentWindow.RecordKey, detail: ReadDetail)] = []

    func inspect(sourceId: UUID, index: Int, side: BrowserView.Side = .left, point: ReadPoint? = nil) {
        let right = side == .right
        let target = right ? source(sourceId)?.compareWindow : source(sourceId)?.window
        let contig = right ? (compareRenderedLocus ?? renderedLocus).contig
                           : renderedLocus.contig
        guard index >= 0, let source = source(sourceId), let window = target,
              index < window.count else {
            selectedRead = nil
            return
        }
        // Reading one record can mean a network round trip on a remote source,
        // and doing that on the main actor froze the whole window on a click.
        let record = window.recordKey(index)
        let key = readerKey(for: source)
        if selectedReadSource == sourceId, selectedReadRecord == record,
           selectedRead?.contig == contig {
            selectedReadPoint = point
            return
        }
        selectedReadSource = sourceId
        selectedReadRecord = record
        selectedReadPoint = point
        // The last read's mate is no longer wanted, however far its search has got.
        mateSearch?.cancel()
        mateLookup = nil
        inspectGeneration += 1
        let generation = inspectGeneration
        let job = activity.begin("Reading a record")

        Task {
            let found = await Task.detached(priority: .userInitiated) {
                Result { try ReaderPool.shared.withReader(key) { try $0.detail(contig: contig, record: record) } }
            }.value
            self.activity.end(job)
            // A later click has already been made.
            guard generation == self.inspectGeneration else { return }
            self.selectedRead = try? found.get()
            self.realignment = ReadRealignment()
            switch found {
            case .success(.some): break
            case .success(nil):
                self.diagnostics.record(.warning, what: "That read was not found again",
                                        detail: "\(self.shownName(of: source)) no longer has it at \(contig):\(coordinate(Int(record.position))).",
                                        remedy: "Reload, in the View menu, reads the view again.")
            case .failure(let error):
                self.diagnostics.record(error, what: "Could not open that read", remedy: "Click it again to try again.",
                                        reference: self.shownName(of: source), hiding: [source.path])
            }
            if let read = self.selectedRead {
                self.selectedReadSource = sourceId
                self.inspections += 1
                self.loadMate(for: read)
                if self.sources.count > 1 { self.buildTrace(forReadNamed: read.name) }
            }
        }
        supplementaryCursor = 0
    }

    // MARK: - Focus

    /// Pins a read, and jumps to it when its location can be resolved.
    ///
    /// The window is widened to take in the mate and any supplementary
    /// alignments nearby, so they are pinned alongside the read itself.
    func focus(onReadNamed name: String, at text: String?) {
        // A read name holds no spaces: any around a pasted one are slips.
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let hash = NameHash.of(name)
        let (pinned, mode, read) = (settings.highlighted, settings.focusMode, pinnedRead)
        log.info("focus", "pinning a read")
        pin(hash)

        // Not found: the pin is undone, so nothing dims for a read not there,
        // and the word stays, where the reload put its own over it at once.
        func missed(_ message: String) {
            settings.highlighted = pinned
            settings.focusMode = mode
            pinnedRead = read
            log.warning("focus", "the read was not found")
            status = message
        }

        buildTrace(forReadNamed: name)

        if let text, !text.isEmpty {
            go(to: text)
            reloadCompare()
            status = "Pinned \(name)"
            return
        }

        // Where its records start: from the window when it holds the read, else
        // from the name index. Either way the view is then centred on it; left
        // where it was, a read already fetched sat at an edge, or just off
        // screen in the margin the window keeps either side.
        let contig: String
        let records: [(start: Int, end: Int, isPrimary: Bool)]
        var elsewhere = 0
        // The records already loaded come first, in any BAM open.
        let loaded = sources.lazy.compactMap(\.window)
            .map { (window: $0, records: $0.records(ofRead: hash)) }
            .first { !$0.records.isEmpty }
        if let loaded {
            contig = loaded.window.locus.contig
            records = loaded.records
        } else {
            // Then every BAM's name index, the first's before the others'. A
            // file changed on disk is read no more, nor is an index of it.
            let live = sources.filter { $0.changedOnDisk == nil }
            let indexed = live.compactMap { source in source.nameIndex.map { (source: source, index: $0) } }
            let found = indexed.lazy.map { (reader: $0.source.reader, hits: $0.index.candidates(for: hash)) }
                .first { !$0.hits.isEmpty }
            guard let (reader, hits) = found else {
                let indexing = live.contains { if case .building = $0.indexState { true } else { false } }
                missed(indexing ? "\(name) is not in view yet, still indexing"
                    : indexed.isEmpty ? "\(name) is not in view"
                    : "No read named \(name) in " + (sources.count == 1 ? "this BAM"
                        : indexed.count == sources.count ? "these BAMs" : "view, or in the BAMs with a read name index"))
                lookAmongUnaligned(name, in: indexed.map(\.source))
                return
            }
            let contigId = hits[0].tid
            guard let named = reader.referenceName(contigId) else {
                reloadBoth()
                return
            }
            contig = named
            // The index knows where each record starts, not where it ends.
            records = hits.filter { $0.tid == contigId }.map { (Int($0.position), Int($0.position) + 150, true) }
                .sorted { $0.start < $1.start }
            elsewhere = hits.count - records.count
        }

        // Centred on the pair when it fits a read-sized view, else on the read
        // alone, and a read spliced wider than that shown whole, so neither a
        // far mate nor a long intron leaves the read at the edge. Anything
        // further is reachable from the trace panel.
        let primary = records.filter(\.isPrimary)
        let shown = primary.isEmpty ? records : primary
        guard let first = shown.first, let start = shown.map(\.start).min(),
              let end = shown.map(\.end).max() else {
            reloadBoth()
            return
        }
        let target = end - start + 600 <= 20_000 ? (start: start, end: end) : (start: first.start, end: first.end)
        let span = min(max(1200, target.end - target.start + 600), Self.readSpanLimit)
        let centre = (target.start + target.end) / 2
        jump(to: Locus(contig: contig, start: max(0, centre - span / 2), end: centre + span / 2))
        // The right half's rows were put in order before the pin, so it is
        // read again too: a fusion's read was pinned and lit on the left alone.
        reloadCompare()

        status = elsewhere > 0
            ? "Pinned \(name), \(records.count) here, \(elsewhere) on other contigs"
            : "Pinned \(name), \(counted(records.count, "alignment"))"
    }

    /// Whether a read no name index has is in one of its BAMs unaligned: they
    /// index aligned records alone, so it read as not in the BAM at all.
    /// Looked for in the background among the records with no place, and said
    /// in place of the miss, while that still shows.
    private func lookAmongUnaligned(_ name: String, in bams: [BamSource]) {
        let bams = bams.map { (name: shownName(of: $0), key: readerKey(for: $0)) }
        let missed = status
        guard !bams.isEmpty else { return }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                bams.first { bam in
                    (try? ReaderPool.shared.withReader(bam.key) { try $0.holdsUnplaced(readNamed: name) }) ?? false
                }?.name
            }.value
            guard let found, self.status == missed else { return }
            self.status = "\(name) is in \(found) but did not align, so it has no place to show"
            self.log.info("focus", "found among the unaligned reads")
        }
    }

    /// Every record of a read, its mate's among them, lifted to the top rows
    /// and lit, as the read box pins a read.
    private func pin(_ hash: UInt64) {
        settings.highlighted = [hash]
        if settings.focusMode == .normal { settings.focusMode = .highlight }
        pinnedRead = hash
        scrollToTopToken += 1
    }

    /// The read last pinned by name, as the read box pins one.
    private(set) var pinnedRead: UInt64?

    /// Whether a read is pinned: the one pinned by name, lit alone. A fusion
    /// lights its read among every fragment reaching both breakends, which
    /// read as pinned before anything was.
    func isPinned(_ name: String) -> Bool {
        let hash = NameHash.of(name)
        return pinnedRead == hash && settings.highlighted == [hash]
    }

    /// To a read's mate with the pair pinned, so the mate is the read on top
    /// where the view lands, not one row somewhere in the pile.
    func goToMate(of read: ReadDetail) {
        guard let mate = read.mappedMate else { return }
        pin(NameHash.of(read.name))
        jump(toPosition: mate.position + 1, contig: mate.contig)
        // A split's right half takes the pin too, as its rows are put in order when read.
        reloadCompare()
    }

    /// The mate's locus in the right half, the pair pinned in both.
    func openMateBeside(of read: ReadDetail) {
        guard let mate = read.mappedMate else { return }
        pin(NameHash.of(read.name))
        openCompare(Locus.around(mate.position, on: mate.contig, span: 1200))
    }

    var scrollToTopToken = 0
    private(set) var trace: ReadTrace?
    /// The realignment of the read open in the Read pane.
    private(set) var realignment = ReadRealignment()
    var realignSource: Realigner.SequenceSource = .fullRead
    /// The lowest alignment score the Read pane's Realign card reports:
    /// bwa's -T, with -k set to seed a match that short. A base matched
    /// scores 1, so 20 places an exact 20 bp clip; 30 is bwa's own.
    var realignMinScore = 20
    /// Whether the Realign card aligns the whole read with its mate, as a
    /// pair bwa scores up when concordant.
    var realignWithMate = false

    /// The library's insert size, as bwa takes it to pair one read: the
    /// median and spread of TLEN over the proper pairs in view, each counted
    /// once by its leftmost read. Nil with fewer than ten.
    func insertSizeInView(of sourceId: UUID?) -> (mean: Int, deviation: Int)? {
        guard let window = (sourceId.flatMap { source($0) } ?? sources.first)?.window else { return nil }
        var sizes: [Int] = []
        for i in 0..<window.count where window.flag[i] & 0x2 != 0 && window.insertSize[i] > 0 {
            sizes.append(Int(window.insertSize[i]))
        }
        guard sizes.count >= 10 else { return nil }
        sizes.sort()
        let median = sizes[sizes.count / 2]
        let spread = sizes.map { abs($0 - median) }.sorted()[sizes.count / 2]
        return (median, max(10, Int((Double(spread) * 1.4826).rounded())))
    }

    /// References the chosen aligner could use right now.
    /// Scanning for indexes stats a few dozen files, so the answer is held
    /// until something that could change it changes. It is read from view
    /// bodies, which run far more often than the filesystem moves.
    @PerceptionIgnored private var referenceCache: (key: String, value: [String])?

    var realignableReferences: [String] {
        let key = "\(realignTool.rawValue)|\(preferences.resourceRoot)|"
            + "\(reference?.path ?? "")|\(library.targets.count)|\(build?.rawValue ?? 0)"
        if let referenceCache, referenceCache.key == key { return referenceCache.value }
        let value = scanReferences()
        referenceCache = (key, value)
        return value
    }

    /// Keep the reference choice independent of the aligner. A missing index
    /// is prepared for this choice rather than silently choosing another FASTA.
    var effectiveRealignReference: String {
        get {
            let remembered = settings.realignReference
            if !remembered.isEmpty,
               ReferenceFiles.isIndexed(remembered) {
                return remembered
            }
            return realignableReferences.first ?? ""
        }
        set { settings.realignReference = newValue }
    }

    /// Where references are looked for: the resource folders, and the loaded
    /// reference's own folder, so a hand picked one is offered.
    private func referenceDirectories() -> [String] {
        var directories = ResourcePaths.referenceDirectories(
            configuredRoot: preferences.resourceRoot)
        if let reference {
            directories.insert(URL(fileURLWithPath: reference.path)
                .deletingLastPathComponent().path, at: 0)
        }
        // Deduplicated in order. Through a Set the order changed on every
        // launch, and so did which reference realignment defaulted to.
        var seen = Set<String>()
        return directories.filter { seen.insert($0).inserted }
    }

    /// Every reference each aligner could use right now, so the library lists
    /// them all rather than waiting for each to be added by hand. Held like
    /// the references above, since finding them stats many files.
    @PerceptionIgnored private var discoveredCache: (key: String, value: [RealignmentTarget])?

    var discoveredReferences: [RealignmentTarget] {
        let key = "\(preferences.resourceRoot)|\(reference?.path ?? "")"
        if let discoveredCache, discoveredCache.key == key { return discoveredCache.value }
        let directories = referenceDirectories()
        // Each reference once, whichever aligners it has an index for.
        var seen = Set<String>()
        let value = directories.flatMap(ReferenceFiles.fastas(in:)).filter(ReferenceFiles.isIndexed)
            .filter { seen.insert($0).inserted }
            .map { RealignmentTarget(path: $0) }
        discoveredCache = (key, value)
        return value
    }

    private func scanReferences() -> [String] {
        var found = referenceDirectories().flatMap(ReferenceFiles.fastas(in:)).filter(ReferenceFiles.isIndexed)

        // A reference registered in the library is one the user has already
        // pointed at, so it belongs here too even if it sits outside the
        // conventional layout.
        for target in library.targets.reversed()
        where ReferenceFiles.isIndexed(target.path) {
            found.removeAll { $0 == target.path }
            found.insert(target.path, at: 0)
        }

        // A reference of a different build answers a different question: a
        // GRCh38 read realigned against GRCh37 lands on 37 coordinates and
        // agrees with nothing on screen. The first sound index found used to
        // win whatever build it was, so the BAM's own build now goes first.
        // Mismatches stay available, last, for anyone who wants one on purpose.
        guard let build else { return found }
        let builds = Dictionary(uniqueKeysWithValues: found.map {
            ($0, Realigner.referenceBuild(forReference: $0))
        })
        func rank(_ path: String) -> Int {
            switch builds[path] ?? nil {
            case .some(let b) where b == build: 0
            case .none: 1
            default: 2
            }
        }
        return found.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    // MARK: - bwa-mem2, alone or with TARS

    /// The read of the last bwa-mem2 or bwa-mem2 + TARS run, whether it is
    /// still under way, and how it went.
    private(set) var tarsRead: String?
    /// The read of the last run and its BAM, to run again with other settings.
    @PerceptionIgnored private var tarsLast: (read: ReadDetail, source: UUID?)?
    private(set) var isRunningTars = false
    /// What the read's alignment is doing now, for its dialog to say.
    @PerceptionIgnored private(set) var tarsProgress: LoadProgress?
    private(set) var tarsOutcome: Result<TarsRun.Result, Error>?

    /// Runs the last run's read again, by the route picked, with bwa-mem2's
    /// -T and -h as given.
    func rerunTars(minimumScore: Int, xaLimit: Int) {
        guard let last = tarsLast else { return }
        runTars(last.read, from: last.source, minimumScore: minimumScore, xaLimit: xaLimit)
    }

    /// A supplementary is hard clipped to its own part, and a secondary may
    /// carry no bases: neither is the read as it was sequenced.
    private nonisolated static func holdsWholeRead(_ record: ReadDetail) -> Bool {
        !record.sequence.isEmpty && !record.cigar.contains("H")
    }

    /// Runs a read, and its mate from the same BAM, through bwa-mem2 alone as
    /// the DNA pipeline does, or bwa-mem2 and TARS as the RNA pipeline does,
    /// by the route picked.
    func runTars(_ read: ReadDetail, from sourceId: UUID?, minimumScore: Int? = nil, xaLimit: Int? = nil) {
        let route = realignRoute
        // Locked to the pipeline's command: its -T and -h for the route.
        let minimumScore = minimumScore ?? route.minimumScore
        let xaLimit = xaLimit ?? route.xaLimit
        guard !isRunningTars else { return }
        tarsRead = read.name
        tarsLast = (read, sourceId)
        tarsOutcome = nil
        guard Self.holdsWholeRead(read) else {
            tarsOutcome = .failure(TarsRun.Problem(
                description: "This record holds only part of the read. Select its primary alignment."))
            return
        }
        let mateKey = (sourceId.flatMap { source($0) } ?? sources.first).map { readerKey(for: $0) }
        isRunningTars = true
        let build = build
        let jar = Bundle.main.path(forResource: "tars", ofType: "jar")
        let sources = openFiles
        let job = activity.begin(route == .bwa ? "bwa" : "bwa-mem2 + TARS", detail: "one read")
        let progress = LoadProgress(read.mappedMate == nil ? "Finding the genome and its index"
                                                           : "Reading the mate, to align the pair")
        tarsProgress = progress
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result {
                    let mate = read.mappedMate == nil ? nil
                        : mateKey.flatMap { key in try? ReaderPool.shared.withReader(key) { try $0.mate(of: read).mate } } ?? nil
                    let tools = try TarsRun.lockedTools(for: route, build: build, jar: jar)
                    return try TarsRun.run(TarsRun.Read(read),
                                           mate: mate.flatMap { Self.holdsWholeRead($0) ? TarsRun.Read($0) : nil },
                                           tools: tools, sources: sources,
                                           minimumScore: minimumScore, xaLimit: xaLimit, extraArguments: "", reporting: nil,
                                           progress: progress)
                }
            }.value
            self.activity.end(job)
            self.isRunningTars = false
            self.tarsOutcome = outcome
            switch outcome {
            case .success(let result):
                self.log.info("tars", "\(counted((result.route == .bwa ? result.aligned : result.lifted).count, "record")) in "
                              + String(format: "%.1f s", result.elapsedSeconds))
            case .failure:
                self.log.warning("tars", "the read could not be aligned")
            }
        }
    }

    /// The build of a candidate reference, for the picker and the warning.
    func realignReferenceBuild(_ path: String) -> GenomeBuild? {
        Realigner.referenceBuild(forReference: path)
    }

    var availableAligners: [Realigner.Tool] { Realigner.availableTools }

    var realignExecutableFound: Bool {
        Realigner.resolveExecutable(realignTool.executableName) != nil
    }

    /// Why realignment cannot run, or nil when it can.
    var realignBlocker: String? {
        guard let spec = realignIndex else {
            return "REX could not tell this BAM's genome build from its contigs, so it has no index to align with."
        }
        guard case .ready = AlignerDownloads.shared.state(of: spec) else {
            return "\(spec.title) needs the pipeline's index, downloaded once: "
                + ByteCountFormatter.string(fromByteCount: spec.bytes, countStyle: .file) + "."
        }
        return nil
    }

    /// The pipeline's genome index the Read pane's Realign card aligns with, for the
    /// BAM's build.
    var realignIndex: AlignerIndexes.Spec? { build.flatMap { AlignerIndexes.spec($0, .genome) } }

    /// A note when the realignment reference is not the BAM's build. Not a
    /// blocker, because comparing builds can be the point, but never silent.
    var realignBuildWarning: String? {
        let chosen = effectiveRealignReference
        guard !chosen.isEmpty, let build,
              let theirs = Realigner.referenceBuild(forReference: chosen), theirs != build
        else { return nil }
        return "This reference is GRCh\(theirs.rawValue) and the BAM is GRCh\(build.rawValue), "
            + "so hits will be in \(theirs.rawValue) coordinates."
    }

    /// Runs bwa on a read of `sourceId`, open in the Read pane or in a window
    /// of its own, and keeps the result in `realignment`, that read's own.
    func realign(_ read: ReadDetail, from sourceId: UUID?, mate lookup: MateLookup?, into realignment: ReadRealignment) {
        guard !realignment.isRunning else { return }
        realignment.clear()

        // Locked: bwa as packed in REX against the pipeline's genome index REX
        // downloaded for the BAM's build.
        guard realignBlocker == nil, let spec = realignIndex, let bwa = AlignerIndexes.executable("bwa") else {
            realignment.error = realignBlocker ?? "bwa is not packed in this build of REX."
            return
        }
        let reference = AlignerIndexes.prefix(of: spec)
        // A short soft clip went unplaced at bwa's own -T 30: the minimum
        // score is the card's, 20 unless changed, with -k to seed it.
        let minimumScore = min(max(realignMinScore, 10), 200)
        var reporting = Realigner.Reporting.toolDefaults
        reporting.minimumScore = minimumScore

        // With its mate: the whole read and its mate as sequenced, a pair
        // bwa scores up when concordant, the insert size from the pairs in view.
        var mateSequence: String?
        var insert: (mean: Int, deviation: Int)?
        if realignWithMate {
            guard realignSource == .fullRead else {
                realignment.error = "Use mate aligns the whole read with its mate: choose Full read."
                return
            }
            guard case .found(let mate)? = lookup, mate.isMate(of: read), !mate.sequence.isEmpty else {
                realignment.error = "The mate's record is not read, so the read cannot be aligned as a pair."
                return
            }
            guard let size = insertSizeInView(of: sourceId) else {
                realignment.error = "Too few proper pairs in view to tell the library's insert size, which bwa needs to pair one read."
                return
            }
            mateSequence = mate.sequenced
            insert = size
        }
        log.info("realign", "bwa against \(spec.title)'s index, -T \(minimumScore)"
                 + (insert.map { ", with its mate, insert \($0.mean) ± \($0.deviation)" } ?? ""))

        let configuration = Realigner.Configuration(
            tool: .bwa,
            executable: bwa,
            referencePath: reference,
            extraArguments: "-k \(Realigner.seedLength(forShortest: minimumScore))",
            includeMate: mateSequence != nil,
            insertSize: insert,
            reporting: reporting)

        let chosen = mateSequence != nil ? read.sequenced : Realigner.sequence(for: realignSource, of: read)
        guard let sequence = chosen, !sequence.isEmpty else {
            realignment.error = "This read has no \(realignSource.rawValue.lowercased())."
            return
        }
        realignment.isRunning = true
        realignment.query = sequence
        let job = activity.begin("Realigning with bwa", detail: read.name.isEmpty ? "" : "one read")
        let mateBases = mateSequence

        Task {
            defer { self.activity.end(job) }
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try Realigner.run(read: read, sequence: sequence,
                                           mateSequence: mateBases, configuration: configuration) }
            }.value

            realignment.isRunning = false
            switch outcome {
            case .success(let result):
                realignment.result = result
                self.log.info("realign", "\(counted(result.hits.count, "hit")) in \(String(format: "%.2f", result.elapsedSeconds))s")
                realignment.error = result.hits.isEmpty ? "Aligner returned no alignments" : nil
            case .failure(let error):
                let message = (error as? Realigner.Failure)?.description ?? "\(error)"
                realignment.error = message
                self.diagnostics.record(.failure, what: "Realignment failed", detail: message,
                                        remedy: "", reference: reference)
            }
        }
    }

    func go(to hit: Realigner.Hit) {
        jump(to: hit.locus(span: max(1200, locus.length)))
    }

    /// Jumps to a supplementary alignment of `read`, cycling through them
    /// when there is more than one. With `isMate`, `read` is the mate's own
    /// record, of a read inspected that has no SA tag of its own.
    func goToNextSupplementary(of read: ReadDetail, isMate: Bool = false) {
        let others = read.supplementaryAlignments
        guard !others.isEmpty else { return }
        let target = others[supplementaryCursor % others.count]
        supplementaryCursor += 1

        jump(toPosition: target.position, contig: target.contig)
        let place = (supplementaryCursor - 1) % others.count
        if isMate {
            status = others.count > 1 ? "Mate's supplementary \(place + 1) of \(others.count)" : "Mate's supplementary alignment"
        } else if read.isSupplementary {
            // A supplementary's SA lists the rest of the read, its primary first.
            status = place == 0 ? "Primary alignment" : "Supplementary \(place) of \(others.count - 1)"
        } else {
            status = others.count > 1 ? "Supplementary \(place + 1) of \(others.count)" : "Supplementary alignment"
        }
    }

    private var supplementaryCursor = 0

    /// Assembles the trace for whatever read is currently pinned.
    /// A read's trace: at once from the records already loaded, then in full,
    /// off the main actor. Reading a record again is a round trip on a remote
    /// BAM, and doing that first held the window still while a search waited
    /// on reads it already had.
    func buildTrace(forReadNamed name: String) {
        traceGeneration += 1
        traceHidden = 0
        traceHiddenBySource = [:]
        traceIsFull = false
        guard !sources.isEmpty else { trace = nil; return }
        // A file changed on disk is read no more, and has what it was read of.
        let inView = sources.map { source in
            (part: ReadTracer.inView(name: name, in: source.id, window: source.window, contigs: source.contigs.map(\.name),
                                     indexed: source.nameIndex != nil && source.changedOnDisk == nil),
             key: source.changedOnDisk == nil ? readerKey(for: source) : nil, index: source.nameIndex, window: source.window)
        }
        trace = ReadTracer.trace(name: name, parts: inView.map(\.part))
        let generation = traceGeneration
        Task {
            let full = await Task.detached(priority: .userInitiated) { () -> ReadTrace in
                var parts: [ReadTracer.Part] = [], unread: [UUID: String] = [:]
                for bam in inView {
                    guard let key = bam.key else { parts.append(bam.part); continue }
                    do {
                        parts.append(try ReaderPool.shared.withReader(key) {
                            try ReadTracer.part(of: name, in: bam.part.source, reader: $0, index: bam.index, window: bam.window)
                        })
                    } catch {
                        // The others are looked in all the same.
                        parts.append(bam.part)
                        unread[bam.part.source] = "\(error)"
                    }
                }
                return ReadTracer.trace(name: name, parts: parts, unread: unread)
            }.value
            // A later search has started.
            guard generation == self.traceGeneration else { return }
            self.traceIsFull = true
            // Read in full from the name index, it holds what the view's
            // filters leave out, so they are applied here as at a fetch.
            let shown = full.following(self.rules.filter)
            self.trace = shown.trace
            self.traceHidden = shown.hidden
            self.traceHiddenBySource = Dictionary(grouping: full.entries, by: \.source)
                .mapValues { $0.count - shown.trace.entries(from: $0[0].source).count }
                .filter { $0.value > 0 }
        }
    }
    @PerceptionIgnored private var traceGeneration = 0
    /// Alignments of the traced read the Filter panel hides.
    private(set) var traceHidden = 0
    private(set) var traceHiddenBySource: [UUID: Int] = [:]
    private(set) var traceIsFull = false

    func go(to entry: ReadTraceEntry) {
        scrollToTopToken += 1
        jump(to: entry.locus(span: max(1200, locus.length)))
    }

    /// Applying a base-display change: `off` changes what is stored, so it needs
    /// a refetch; the other two are a redraw.
    func apply(baseDisplay: ViewSettings.BaseDisplay) {
        let wasLoading = settings.baseDisplay.loadsSequence
        settings.baseDisplay = baseDisplay
        if wasLoading != baseDisplay.loadsSequence { reloadBoth() }
    }

    /// Moves a track up or down the stack.
    func moveTrack(_ kind: TrackKind, by offset: Int) {
        guard let from = settings.trackOrder.firstIndex(of: kind) else { return }
        let to = from + offset
        guard to >= 0, to < settings.trackOrder.count else { return }
        settings.trackOrder.swapAt(from, to)
    }

    // MARK: - Selection buffer

    /// Command click collects reads into a buffer, for pasting elsewhere: the
    /// one record clicked, or, with `selectionGrabsMates`, the read with its
    /// mate and its other alignments. `adding` only ever adds, as a sweep does.
    /// A record's mate, gone to, or opened beside, from a read's own menu:
    /// what the Read pane's Mate buttons do, without opening the read first.
    func showMate(sourceId: UUID, index: Int, side: BrowserView.Side, beside: Bool) {
        guard let source = source(sourceId),
              let window = side == .right ? source.compareWindow : source.window,
              index >= 0, index < window.count, window.hasMappedMate(index),
              source.contigs.indices.contains(Int(window.mateTid[index])) else { return }
        // Its BAM's own contigs: a mate's tid counts in its header's order.
        let contig = source.contigs[Int(window.mateTid[index])].name
        let position = Int(window.matePosition[index])
        pin(window.nameHash[index])
        if beside {
            openCompare(Locus.around(position, on: contig, span: 1200))
        } else {
            jump(toPosition: position + 1, contig: contig)
        }
    }

    func toggleSelection(sourceId: UUID, index: Int,
                         side: BrowserView.Side = .left, adding: Bool = false) {
        let target = side == .right ? source(sourceId)?.compareWindow : source(sourceId)?.window
        // A click on the compare half resolves against that half's locus, or
        // the read is looked up on the wrong contig entirely.
        let contig = side == .right ? (compareRenderedLocus ?? renderedLocus).contig
                                    : renderedLocus.contig
        guard let source = source(sourceId), let window = target,
              index >= 0, index < window.count else { return }
        let hash = window.nameHash[index]
        let record: AlignmentWindow.RecordKey? = settings.selectionGrabsMates ? nil : window.recordKey(index)

        if settings.picks(index, of: window) {
            guard !adding else { return }
            if let record {
                settings.selectedRecords.subtract([record, record.anyCigar])
                selectedNames.removeAll { $0.record == record || $0.record == record.anyCigar }
                if !settings.selectedRecords.contains(where: { $0.nameHash == hash }) { settings.selected.remove(hash) }
            } else {
                settings.selected.remove(hash)
                selectedNames.removeAll { $0.hash == hash }
            }
        } else {
            settings.selected.insert(hash)
            if let record { settings.selectedRecords.insert(record) }
            let position = Int(window.start[index])
            var places = [Locus(contig: contig, start: position, end: position + 1)]
            if record == nil, window.hasMappedMate(index), source.contigs.indices.contains(Int(window.mateTid[index])) {
                let mate = Int(window.matePosition[index])
                places.append(Locus(contig: source.contigs[Int(window.mateTid[index])].name, start: mate, end: mate + 1))
            }
            let entry = SelectedRead(hash: hash, name: "", source: shownName(of: source), record: record,
                                     sourceID: source.id, places: places)
            selectedNames.append(entry)
            nameSelected(entry, key: readerKey(for: source), contig: contig, position: position)
        }
        log.detail("select", "\(selectedNames.count) selected")
        status = "\(selectedNames.count) selected"
    }

    /// Takes reads one by one, or with their mates and other alignments.
    /// What was picked is kept across the switch, where it was cleared
    /// unasked: records become their reads, and reads the records of them in
    /// view, the ones outlined. A read with none in view is let go, and said.
    func setSelectionGrabsMates(_ grabs: Bool) {
        guard grabs != settings.selectionGrabsMates else { return }
        if grabs {
            var seen = Set<UInt64>()
            selectedNames = selectedNames.compactMap { entry -> SelectedRead? in
                guard seen.insert(entry.hash).inserted else { return nil }
                var read = entry
                read.record = nil
                return read
            }
            settings.selectedRecords = []
            settings.selected = seen
        } else {
            var kept: [SelectedRead] = []
            var records = Set<AlignmentWindow.RecordKey>()
            for entry in selectedNames {
                for (source, window) in sources.flatMap({ source in
                    [source.window, source.compareWindow].compactMap { $0 }.map { (source, $0) }
                }) {
                    for i in 0..<window.count where window.nameHash[i] == entry.hash {
                        let key = window.recordKey(i)
                        guard records.insert(key).inserted else { continue }
                        let start = Int(window.start[i])
                        kept.append(SelectedRead(hash: entry.hash, name: entry.name, source: shownName(of: source),
                                                 record: key, sourceID: source.id,
                                                 places: [Locus(contig: window.locus.contig, start: start, end: start + 1)]))
                    }
                }
            }
            let letGo = Set(selectedNames.map(\.hash)).subtracting(kept.map(\.hash)).count
            selectedNames = kept
            settings.selectedRecords = records
            settings.selected = Set(kept.map(\.hash))
            if letGo > 0 { log.info("select", "\(counted(letGo, "read")) not in view let go") }
            status = "\(kept.count) selected" + (letGo > 0 ? ", \(counted(letGo, "read")) not in view let go" : "")
        }
        if grabs { status = "\(selectedNames.count) selected" }
        settings.selectionGrabsMates = grabs
    }

    struct SelectedRead: Identifiable, Hashable {
        let hash: UInt64
        var name: String
        var nameError: String? = nil
        var isNaming: Bool { name.isEmpty && nameError == nil }
        /// Where it was picked, as chr:position: nothing for a read added by its name.
        @MainActor var locus: String { places.first.map { "\($0.contig):\(Coordinates.format($0.start))" } ?? "" }
        let source: String
        /// The one record, when it was picked without its mate.
        var record: AlignmentWindow.RecordKey?
        var sourceID: UUID? = nil
        /// Where its records start, as far as REX saw: its own, and its mate's
        /// when picked with its mates. An export looks there as well as in
        /// view, so a read picked before a pan or a zoom still goes.
        var places: [Locus] = []
        var id: String { record.map { "\($0.nameHash)-\($0.position)-\($0.flag)-\($0.cigar)" } ?? "\(hash)" }
    }

    private(set) var selectedNames: [SelectedRead] = []

    private func nameSelected(_ entry: SelectedRead, key: ReaderPool.Key, contig: String, position: Int) {
        let hash = entry.hash
        Task {
            let named = await Task.detached(priority: .userInitiated) { () -> Result<String?, Error> in
                Result { try ReaderPool.shared.withReader(key) { try $0.detail(contig: contig, position: position, nameHash: hash, flag: entry.record?.flag)?.name } }
            }.value
            // By the name's hash: With mates may have been switched meanwhile,
            // which makes a record its read, or a read its records.
            let unnamed = self.selectedNames.indices.filter { self.selectedNames[$0].hash == hash && self.selectedNames[$0].name.isEmpty }
            guard !unnamed.isEmpty else { return }
            switch named {
            case .success(let name?):
                for at in unnamed { self.selectedNames[at].name = name }
            case .success(nil):
                for at in unnamed { self.selectedNames[at].nameError = "Read not found; select it again" }
                self.diagnostics.record(.warning, what: "A selected read was not found again",
                                        detail: "No record at \(entry.locus) has its name.", remedy: "Select it again.")
            case .failure(let error):
                for at in unnamed { self.selectedNames[at].nameError = "Could not load the name; select it again" }
                self.diagnostics.record(error, what: "Could not read a selected read's name", remedy: "Select it again.")
            }
        }
    }

    /// Drops one read from the selection, by name.
    func removeSelection(named name: String) {
        let hash = NameHash.of(name)
        settings.selected.remove(hash)
        settings.selectedRecords = settings.selectedRecords.filter { $0.nameHash != hash }
        settings.highlighted.remove(hash)
        selectedNames.removeAll { $0.hash == hash }
        if settings.highlighted.isEmpty, settings.focusMode == .isolate {
            settings.focusMode = .normal
        }
        log.detail("select", "dropped 1 read, \(selectedNames.count) left")
    }

    /// Adds reads by name, for names arriving from outside the canvas: a drop,
    /// a paste, a list from another tool. Where a read sits is not known until
    /// it is looked up, so it is given no place rather than a guess.
    func addSelection(names: [String]) {
        var added = 0
        for name in names {
            let hash = NameHash.of(name)
            guard !selectedNames.contains(where: { $0.hash == hash }) else { continue }
            selectedNames.append(SelectedRead(hash: hash, name: name, source: "dropped"))
            added += 1
        }
        guard added > 0 else { return }
        log.info("selection", "added \(counted(added, "read name"))")
    }

    func clearSelection() {
        settings.selected.removeAll()
        settings.selectedRecords.removeAll()
        selectedNames.removeAll()
    }

    func remove(selected read: SelectedRead) {
        if let record = read.record {
            settings.selectedRecords.remove(record)
            selectedNames.removeAll { $0.record == record }
            if !settings.selectedRecords.contains(where: { $0.nameHash == read.hash }) { settings.selected.remove(read.hash) }
        } else {
            settings.selected.remove(read.hash)
            selectedNames.removeAll { $0.hash == read.hash }
        }
    }

    /// Pins every selected read at once, so a collected set can be inspected together.
    func pinSelection() {
        guard !settings.selected.isEmpty else { return }
        settings.highlighted = settings.selected
        if settings.focusMode == .normal { settings.focusMode = .highlight }
        scrollToTopToken += 1
        reloadBoth()
    }

    // MARK: - Export and aggregate

    /// BAM and TSV answer different questions and need different controls, so
    /// they are separate modes rather than one long pane where half the
    /// options are irrelevant to whatever you are doing. Here, not in the
    /// panel, so a change of theme leaves it as it was.
    enum ExportFormat: String, CaseIterable, Identifiable {
        case bam = "BAM"
        case table = "TSV"
        var id: String { rawValue }
    }
    var exportFormat = ExportFormat.bam {
        // How the last export went is said for its own format only: a BAM's
        // Show in Finder under the table's button showed the BAM.
        didSet { if exportFormat != oldValue, !isWorking { exportStatus = ""; lastExport = nil } }
    }

    /// The folder exports go to: the last one chosen, else Downloads.
    var exportFolder = Tour.defaults.string(forKey: "ExportFolder")
        ?? NSString(string: "~/Downloads").expandingTildeInPath {
        didSet { Tour.defaults.set(exportFolder, forKey: "ExportFolder") }
    }
    /// The file's name as typed, without its extension; empty for the default.
    var exportName = ""
    /// A table's extension: tsv, or txt for what opens files by theirs.
    var exportTableExtension = "tsv"
    /// The file the last export wrote, for Show in Finder.
    private(set) var lastExport: URL?
    /// How far the export under way is, 0 to 1, for a bar that moves.
    private(set) var exportProgress = 0.0
    var exportIncludeSupplementary = true
    var exportIncludeSecondary = true
    /// What an export covers. One choice, because the three were a toggle and
    /// a text box whose interaction nobody could predict.
    enum ExportScope: String, CaseIterable, Identifiable {
        case view = "Everything in view"
        case selection = "Command clicked reads"
        case names = "A list of read names"
        var id: String { rawValue }
    }

    var exportScope: ExportScope = .view
    var exportPastedNames = ""
    var exportColumns: [Exporter.Column] = Exporter.defaultColumns
    var exportTags: [String] = []
    private(set) var exportAvailableTags: [String] = []
    private(set) var exportStatus = ""
    private(set) var aggregate: ReadAggregate?
    var isWorking = false

    /// Names to export: pasted list first, then the command click selection.
    var exportNameList: [String] {
        exportPastedNames
            .split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map(String.init)
    }

    private var exportNameHashes: Set<UInt64> {
        switch exportScope {
        case .view: return []
        case .selection: return settings.selected
        case .names: return Set(exportNameList.map { NameHash.of($0) })
        }
    }

    var exportSelection: Exporter.Selection {
        // Everything in view goes by all of Filter, as the view does. Reads
        // picked or named are asked for whatever else hides them, so of it
        // only duplicates and MAPQ hold: by the time a read is exported,
        // whether those show has been settled there.
        let inView = exportScope == .view
        var filter = inView ? rules.filter : ReadRules.Filter()
        filter.hideDuplicates = rules.filter.hideDuplicates
        filter.minimumMappingQuality = rules.filter.minimumMappingQuality
        return Exporter.Selection(names: exportNameHashes,
                                  regions: [renderedLocus] + exportPlaces,
                                  includeSupplementary: exportIncludeSupplementary,
                                  includeSecondary: exportIncludeSecondary,
                                  includeUnmapped: !inView || settings.showUnmapped,
                                  filter: filter,
                                  pinned: inView ? settings.highlighted : [],
                                  // Picked one by one, a selection exports those records alone.
                                  records: exportScope == .selection && !settings.selectionGrabsMates
                                      ? settings.selectedRecords : nil)
    }

    /// Where the command clicked reads were seen, outside the view: without
    /// these, a read picked before a pan or a zoom was left out unsaid.
    private var exportPlaces: [Locus] {
        guard exportScope == .selection else { return [] }
        var seen = Set<Locus>()
        return selectedNames.flatMap(\.places).filter { !renderedLocus.contains($0) && seen.insert($0).inserted }
    }

    /// The BAM chosen to export from, when more than one is open.
    var exportSourceId: UUID?

    /// What export reads: the BAM chosen, else the one the selected read came
    /// from, else the first. Always the first, a read from another BAM was
    /// looked for where it is not.
    var exportSource: BamSource? {
        exportSourceId.flatMap { source($0) } ?? selectedReadSource.flatMap { source($0) } ?? sources.first
    }

    var defaultExportName: String {
        // By file name alone: a remote BAM's display name has its host and
        // folders in it, which as a path named folders that are not there.
        let base = exportSource.map { URL(fileURLWithPath: $0.fileName).deletingPathExtension().lastPathComponent }
            ?? "reads"
        // The whole region, as a slice names its file: chr2-29415640-29446394.
        let place = "\(renderedLocus.contig)-\(renderedLocus.start + 1)-\(renderedLocus.end)"
        return "\(base)_\(place)_subset"
    }

    /// Why Export cannot run as things are, or nil when it can. With nothing
    /// picked it wrote every read in view: no names meant no name filter.
    var exportBlocker: String? {
        guard exportSource != nil else { return "Open a BAM first" }
        switch exportScope {
        // Too wide for reads, the view said none were in it, and the export
        // swept every read of a region perhaps millions of bases long.
        case .view: return sources.contains { $0.window != nil }
            ? nil : "Zoom in until reads show. File, Slice a BAM... cuts out wider regions"
        // A name that could not be read stays empty; the export goes by the
        // reads themselves, so only one still being read holds it up.
        case .selection: return selectedNames.isEmpty ? "Command click reads to export them"
            : selectedNames.contains { $0.isNaming } ? "Reading the selected reads' names" : nil
        case .names: return exportNameList.isEmpty ? "Enter the read names to export" : nil
        }
    }

    /// The file an export writes: the BAM, its index beside it, or the table.
    func exportOutput(table: Bool) -> String {
        exportPrefixInUse + (table ? ".\(exportTableExtension)" : ".bam")
    }

    /// The samtools line that writes the reads Export does, nil when there is
    /// none, and what to know of it.
    var exportSamtools: (command: String?, notes: [String]) {
        guard let source = exportSource else { return (nil, []) }
        do {
            // Its location, without a signed URL's query, which is a credential.
            let command = try Exporter.samtoolsCommand(sourcePath: source.location, selection: exportSelection,
                                                       outputPath: exportPrefixInUse + ".bam",
                                                       namesFile: exportNameHashes.isEmpty ? nil : exportNamesFile,
                                                       hasNameIndex: source.nameIndex != nil)
            var notes = ["Copy this to apply the same selection to other BAMs."]
            if source.location != source.path {
                notes.append("The address is without its signature, which lets anyone read the file: put a signed one in its place.")
            }
            if exportScope == .view, !settings.highlighted.isEmpty {
                notes.append("The reads pinned to the top are exported whatever Filter hides. This line goes by Filter alone.")
            }
            return (command, notes)
        } catch {
            return (nil, ["No samtools line writes the same reads: \(error)."])
        }
    }

    /// Where the names the samtools line looks for are written, beside the BAM.
    private var exportNamesFile: String { exportPrefixInUse + ".readnames.txt" }

    /// What export writes to, less the extension the writer adds: the name
    /// given, or the default, in the folder chosen.
    var exportPrefixInUse: String {
        let typed = exportName.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        let name = typed.isEmpty ? defaultExportName : typed
        // One typed would be doubled: reads.bam.bam.
        let bare = ["bam", "tsv", "txt"].contains((name as NSString).pathExtension.lowercased())
            ? (name as NSString).deletingPathExtension : name
        return (exportFolder as NSString).appendingPathComponent(bare)
    }

    /// Export work off the main actor, shown in the runner while it runs.
    /// `finish` runs back here with how it went.
    private func runExport<T: Sendable>(_ title: String, detail: String = "",
                                        _ work: @escaping @Sendable (_ shouldStop: @escaping @Sendable () -> Bool) throws -> T,
                                        finish: @escaping (Result<T, Error>) -> Void) {
        let stop = OSAllocatedUnfairLock(initialState: false)
        exportStop = stop
        let job = activity.begin(title, detail: detail, stop: { [weak self] in self?.stopExport() })
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try work { stop.withLock { $0 } } }
            }.value
            self.activity.end(job)
            finish(outcome)
        }
    }

    /// The flag the export under way checks as it goes.
    @PerceptionIgnored private var exportStop: OSAllocatedUnfairLock<Bool>?

    /// Stops the export under way. Nothing is written.
    func stopExport() {
        exportStop?.withLock { $0 = true }
        if isWorking { exportStatus = "Stopping..." }
    }

    func refreshExportTags() {
        guard let source = exportSource else { return }
        let selection = exportSelection
        let path = source.path
        let indexPath = source.indexPath
        let reference = reference(for: source)
        let index = source.nameIndex
        runExport("Reading tags") { _ in
            try Exporter.availableTags(sourcePath: path, indexPath: indexPath,
                                       referenceFasta: reference,
                                       index: index, selection: selection)
        } finish: { outcome in
            switch outcome {
            case .success(let tags):
                self.exportAvailableTags = tags
                self.log.info("export", "found \(counted(tags.count, "tag"))")
                if tags.isEmpty {
                    self.status = "No tags found on the records that were looked at"
                }
            case .failure(let error):
                self.diagnostics.record(error, what: "Could not read tags")
            }
        }
    }

    /// The read names the samtools line looks for: none when it goes by the
    /// view, and none picked one by one, which it has no line for.
    private var exportNamesListed: [String] {
        switch exportScope {
        case .view: []
        case .selection: settings.selectionGrabsMates ? selectedNames.map(\.name).filter { !$0.isEmpty } : []
        case .names: exportNameList
        }
    }

    /// Writes the read name list the samtools line refers to, once its export
    /// is written.
    ///
    /// Without it the line shown could be copied but not run, which is worse
    /// than not showing one.
    private func writeNameList(_ names: [String], to path: String) {
        guard !names.isEmpty else { return }
        do {
            try ReadOnly.write(Data((names.joined(separator: "\n") + "\n").utf8), to: path,
                               against: openFiles)
            log.info("export", "wrote \(counted(names.count, "read name"))")
        } catch {
            diagnostics.record(error, what: "Could not write the read name list", reference: path)
        }
    }

    func exportBam() {
        guard let source = exportSource else { return }
        let (names, namesFile) = (exportNamesListed, exportNamesFile)
        let prefix = exportPrefixInUse
        let selection = exportSelection
        let path = source.path
        let indexPath = source.indexPath
        let index = source.nameIndex
        let reference = reference(for: source)
        let open = openFiles
        isWorking = true
        lastExport = nil
        exportProgress = 0
        exportStatus = "Writing..."

        runExport("Exporting BAM", detail: URL(fileURLWithPath: prefix).lastPathComponent) { [weak self] shouldStop in
            var last = -1.0
            return try Exporter.exportBam(sourcePath: path, indexPath: indexPath, index: index,
                                          selection: selection, outputPrefix: prefix,
                                          referenceFasta: reference, protecting: open, shouldStop: shouldStop) { fraction in
                // A step a percent apart, not a hop to the main thread a record.
                guard fraction - last >= 0.01 else { return }
                last = fraction
                Task { @MainActor in self?.exportProgress = fraction }
            }
        } finish: { outcome in
            self.isWorking = false
            switch outcome {
            case .failure(is Stopped):
                self.exportStatus = "Stopped. Nothing was written."
            case .success(let summary):
                self.log.info("export", "wrote \(counted(summary.recordsWritten, "record"))")
                self.exportStatus = "Wrote \(counted(summary.recordsWritten, "record"))"
                    + (summary.indexPath == nil ? ", but could not write its index" : "")
                self.lastExport = URL(fileURLWithPath: summary.outputPath)
                self.writeNameList(names, to: namesFile)
            case .failure(let error):
                self.exportStatus = "Export failed: \(error.localizedDescription)"
                self.diagnostics.record(error, what: "BAM export failed",
                                        remedy: "Check the output folder is writable.",
                                        reference: prefix)
            }
        }
    }

    func exportTable() {
        guard let source = exportSource else { return }
        let output = exportOutput(table: true)
        let selection = exportSelection
        let path = source.path
        let indexPath = source.indexPath
        let reference = reference(for: source)
        let label = source.fileName
        let index = source.nameIndex
        let columns = exportColumns
        let tags = exportTags
        let open = openFiles
        isWorking = true
        lastExport = nil
        exportProgress = 0
        exportStatus = "Writing..."

        runExport("Exporting table", detail: URL(fileURLWithPath: output).lastPathComponent) { [weak self] shouldStop in
            var last = -1.0
            return try Exporter.exportTable(sourcePath: path, indexPath: indexPath,
                                            referenceFasta: reference, sourceLabel: label,
                                            index: index, selection: selection,
                                            columns: columns, tags: tags, outputPath: output,
                                            protecting: open, shouldStop: shouldStop) { fraction in
                guard fraction - last >= 0.01 else { return }
                last = fraction
                Task { @MainActor in self?.exportProgress = fraction }
            }
        } finish: { outcome in
            self.isWorking = false
            switch outcome {
            case .failure(is Stopped):
                self.exportStatus = "Stopped. Nothing was written."
            case .success(let summary):
                self.log.info("export", "wrote \(counted(summary.recordsWritten, "row"))")
                self.exportStatus = "Wrote \(counted(summary.recordsWritten, "row"))"
                self.lastExport = URL(fileURLWithPath: summary.outputPath)
            case .failure(let error):
                self.exportStatus = "Export failed: \(error.localizedDescription)"
                self.diagnostics.record(error, what: "Table export failed",
                                        remedy: "Check the output folder is writable.",
                                        reference: output)
            }
        }
    }

    var exportHeaderPreview: String {
        Exporter.header(columns: exportColumns, tags: exportTags)
    }

    func computeAggregate() {
        guard let source = sources.first else { return }
        let selection = Exporter.Selection(names: settings.selected,
                                           regions: [renderedLocus],
                                           includeSupplementary: true,
                                           includeSecondary: true)
        let path = source.path
        let indexPath = source.indexPath
        let reference = reference(for: source)
        let index = source.nameIndex
        isWorking = true

        runExport("Computing aggregate") { _ in
            try Aggregator.summarise(sourcePath: path, indexPath: indexPath,
                                     referenceFasta: reference, index: index, selection: selection)
        } finish: { outcome in
            self.isWorking = false
            switch outcome {
            case .success(let result):
                self.aggregate = result
                if result.readCount == 0 {
                    self.status = "Nothing to aggregate: no reads matched"
                    self.diagnostics.record(.note, what: "Aggregate found nothing",
                                            detail: "No reads matched. With nothing command clicked it covers the reads in view.")
                }
            case .failure(let error):
                self.aggregate = nil
                self.diagnostics.record(error, what: "Could not compute the aggregate")
            }
        }
    }

    // MARK: - Slicing

    /// Why a slice could not be cut, in words.
    struct SliceProblem: Error, CustomStringConvertible {
        let description: String
    }

    /// How far a slice has got, while one runs.
    private(set) var sliceProgress: (fraction: Double, text: String)?
    /// How the last slice went.
    private(set) var sliceOutcome: Result<Slicer.Summary, Error>?
    /// The slice under way: its activity job, and the flag it checks as it goes.
    @PerceptionIgnored private var runningSlice: (job: UUID, stop: OSAllocatedUnfairLock<Bool>)?

    /// Stops the slice under way. Nothing is written.
    func stopSlice() {
        guard let runningSlice, let progress = sliceProgress else { return }
        runningSlice.stop.withLock { $0 = true }
        sliceProgress = (progress.fraction, "stopping...")
        activity.update(runningSlice.job, detail: "stopping...")
    }

    /// Cuts regions out of a BAM, local or remote, into one small indexed BAM:
    /// every record over them, and the rest of each read whose primary is
    /// there, so it can be worked on without the whole file.
    func slice(source: String, indexPath: String?, regions text: String, to output: String) {
        let base = Coordinates.base
        let entries = Slicer.entries(in: text)
        guard !entries.isEmpty else {
            sliceOutcome = .failure(SliceProblem(description: "Give at least one region."))
            return
        }
        let shown = BamReader.isRemote(source) ? RemoteRequest.redacted(source)
            : URL(fileURLWithPath: source).lastPathComponent
        sliceOutcome = nil
        sliceProgress = (0, "opening \(shown)")
        let stop = OSAllocatedUnfairLock(initialState: false)
        let job = activity.begin("Slicing", file: shown, detail: entries.joined(separator: "; "),
                                 stop: { [weak self] in self?.stopSlice() })
        runningSlice = (job, stop)
        let reference = loadedReference
        let open = openFiles

        Task {
            let outcome: Result<Slicer.Summary, Error>
            do {
                try await self.authoriseCloud(path: source, indexPath: indexPath)
                // Behind what is on screen: at the views' own priority, its
                // sixteen workers took the cores the views draw with.
                outcome = .success(try await Task.detached(priority: .utility) {
                    try Self.cutSlice(source: source, indexPath: indexPath, entries: entries, base: base,
                                      output: output, reference: reference, protecting: open,
                                      shouldStop: { stop.withLock { $0 } }) { fraction, step in
                        Task { @MainActor in
                            guard self.sliceProgress != nil, !stop.withLock({ $0 }) else { return }
                            self.sliceProgress = (fraction, step)
                            self.activity.update(job, detail: step, fraction: fraction)
                        }
                    }
                }.value)
            } catch {
                outcome = .failure(error)
            }
            self.activity.end(job)
            self.sliceProgress = nil
            self.runningSlice = nil
            self.sliceOutcome = outcome
            switch outcome {
            case .success(let summary):
                self.log.info("slice", "\(summary.recordsWritten) records for \(summary.reads) reads")
                // Said here too, for when the dialog was closed while it cut.
                self.status = "Slice written: \(Coordinates.grouped(summary.recordsWritten)) records · "
                    + URL(fileURLWithPath: summary.outputPath).lastPathComponent
                    + (summary.indexPath == nil ? ", without its index, which could not be written" : "")
            case .failure(is Stopped):
                self.log.info("slice", "stopped")
                self.status = "Slice stopped"
            case .failure(let error):
                self.diagnostics.record(error, what: "Could not slice \(shown)",
                                        hiding: [source, indexPath ?? ""])
            }
        }
    }

    /// The cut itself, off the main actor: the regions read against the BAM's
    /// own contigs, then the slice.
    private nonisolated static func cutSlice(source: String, indexPath: String?, entries: [String],
                                             base: CoordinateBase,
                                             output: String, reference: String?, protecting open: [String?],
                                             shouldStop: @escaping @Sendable () -> Bool,
                                             progress: @escaping @Sendable (Double, String) -> Void)
        throws -> Slicer.Summary {
        let reader = try BamReader(path: source, indexPath: indexPath, threads: 4,
                                   referenceFasta: reference)
        var regions: [Locus] = []
        var unread: [String] = []
        for entry in entries {
            if let region = Locus.parse(entry, rangeOnly: true, base: base, contigLength: { name in
                reader.referenceId(name).map { reader.referenceLength($0) }
            }) {
                regions.append(region)
            } else {
                unread.append(entry)
            }
        }
        guard unread.isEmpty else {
            throw SliceProblem(description: "Not regions of this BAM: " + unread.joined(separator: "; ")
                               + ". Each is a contig it has, a start and an end, as chr2:29,415,640-29,446,394.")
        }
        // A local BAM's own read-name sidecar, when current, finds every record.
        let nameIndex = BamReader.isRemote(source) ? nil
            : NameIndexStore.existing(forBam: source).flatMap { try? NameIndexReader(path: $0) }
                .flatMap { $0.isCurrent(forBam: source) ? $0 : nil }
        return try Slicer.slice(from: reader, sourcePath: source, indexPath: indexPath,
                                nameIndex: nameIndex, regions: regions, outputPath: output,
                                protecting: open, shouldStop: shouldStop, progress: progress)
    }

    // MARK: - Realignment library

    var libraryStatus = ""
    var isRealigningBatch = false
    var isAligningSequence = false
    var sequenceAlignmentOutcomes: [BatchRealigner.Outcome] = []
    var sequenceAlignmentFailures: [String] = []
    var sequenceAlignmentStatus = ""
    var sequenceAlignmentElapsed: Double?
    /// What the batch should cover.
    enum BatchScope: String, CaseIterable {
        case selection = "Selected reads"
        case view = "Reads in view"
    }
    var batchScope: BatchScope = .selection

    var library: ReferenceLibrary {
        get { preferences.library }
        set { preferences.library = newValue }
    }

    func addLibraryTarget(path: String) {
        guard ReferenceFiles.isIndexed(path) else {
            diagnostics.record(.failure, what: "Cannot register that reference",
                               detail: "It needs a .fai beside it.",
                               remedy: "Run: samtools faidx \(path)", reference: path)
            return
        }
        preferences.library.add(path: path, tool: realignTool)
        libraryStatus = "Added \(URL(fileURLWithPath: path).lastPathComponent)"
    }

    private(set) var buildingAlignmentIndexes: Set<String> = []

    /// Where aligner indexes are looked for, under their reference's name,
    /// and built: a folder of the person's, or REX's own when empty.
    func setAlignmentIndexFolder(_ path: String) {
        preferences.alignmentIndexFolder = path
        referenceCache = nil
        discoveredCache = nil
        status = path.isEmpty ? "Aligner indexes go in REX's own folder"
            : "Aligner indexes are looked for and built in \(URL(fileURLWithPath: path).lastPathComponent)"
    }

    /// Indexes picked by any of their files, or the FASTA they sit beside:
    /// each whole index is kept, once; a file of none is said.
    func pickIndexes(_ paths: [String]) {
        var picked = preferences.pickedIndexes
        var missed: [String] = []
        for path in paths {
            guard let index = RealignmentIndexStore.PickedIndex.from(file: path) else {
                missed.append((path as NSString).lastPathComponent)
                continue
            }
            if !picked.contains(index) { picked.append(index) }
        }
        preferences.pickedIndexes = picked
        status = missed.isEmpty
            ? "Aligner indexes: \(picked.count) picked"
            : "No whole bwa-mem2 or bwa index at \(missed.joined(separator: ", "))"
    }

    func forgetIndex(_ index: RealignmentIndexStore.PickedIndex) {
        preferences.pickedIndexes.removeAll { $0 == index }
    }

    /// The reference a route aligns the read to, indexed or not, for a run
    /// that found no index to offer to build one.
    func alignmentCandidate(for route: TarsRun.Route) -> String? {
        TarsRun.candidate(for: route, among: discoveredReferences.map(\.path), build: build)
    }

    func isBuildingAlignmentIndex(for path: String, tool: Realigner.Tool) -> Bool {
        buildingAlignmentIndexes.contains(path + "|" + tool.rawValue)
    }

    func buildAlignmentIndex(for path: String) {
        let tool = realignTool
        buildAlignmentIndex(for: path, tool: tool, enableInLibrary: true)
    }

    func buildAlignmentIndex(for path: String, tool: Realigner.Tool) {
        buildAlignmentIndex(for: path, tool: tool, enableInLibrary: false)
    }

    private func buildAlignmentIndex(for path: String, tool: Realigner.Tool, enableInLibrary: Bool) {
        let key = path + "|" + tool.rawValue
        guard buildingAlignmentIndexes.insert(key).inserted else { return }
        let job = activity.begin("Building \(tool.rawValue) index", detail: URL(fileURLWithPath: path).lastPathComponent,
                                 background: true)
        Task {
            let result = await Task.detached(priority: .utility) {
                Result { try RealignmentIndexStore.build(reference: path, tool: tool) }
            }.value
            buildingAlignmentIndexes.remove(key)
            activity.end(job)
            referenceCache = nil
            discoveredCache = nil
            switch result {
            case .success:
                libraryStatus = "\(tool.rawValue) index ready"
                if enableInLibrary {
                    setLibraryReference(path, enabled: true)
                } else if !preferences.library.targets.contains(where: { $0.path == path }) {
                    preferences.library.add(path: path, tool: tool)
                }
                if !enableInLibrary { sequenceAlignmentStatus = "\(tool.rawValue) index ready" }
            case .failure(let error):
                if !enableInLibrary { sequenceAlignmentStatus = "Could not build index: \(error)" }
                diagnostics.record(error, what: "Could not build the \(tool.rawValue) index")
            }
        }
    }

    func removeLibraryTarget(_ id: UUID) {
        preferences.library.remove(id)
    }

    /// Ticks or unticks a reference for Realign's runs, registering it the
    /// first time it is ticked. A reference is ticked for itself: the run
    /// takes it with whichever aligner Settings has.
    func setLibraryReference(_ path: String, enabled: Bool) {
        let matching = preferences.library.targets.indices.filter { preferences.library.targets[$0].path == path }
        if matching.isEmpty {
            if enabled { preferences.library.add(path: path, tool: realignTool) }
        } else {
            for index in matching { preferences.library.targets[index].isEnabled = enabled }
        }
    }

    func toggleLibrarySource(_ source: Realigner.SequenceSource) {
        if let index = preferences.library.sources.firstIndex(of: source) {
            preferences.library.sources.remove(at: index)
        } else {
            preferences.library.sources.append(source)
        }
    }

    /// A read for the batch to send, by where it starts: the one record, or
    /// those its name has there.
    struct BatchPick: Sendable {
        let place: Locus
        let hash: UInt64
        let record: AlignmentWindow.RecordKey?
    }

    /// The reads a batch sends of one BAM.
    struct BatchRequest: Sendable {
        let key: ReaderPool.Key
        let picks: [BatchPick]
    }

    /// The most reads a batch sends. Each is read again by its place, which on
    /// a remote BAM is a round trip.
    nonisolated static let batchLimit = 2_000

    /// The reads the batch will cover in every BAM, the first `batchLimit` of
    /// `total`: each end of each read in view, or those picked, wherever.
    func batchPicks() -> (requests: [BatchRequest], total: Int) {
        var total = 0
        let requests = sources.map { source -> BatchRequest in
            let picks: [BatchPick]
            switch batchScope {
            case .selection:
                picks = selectedNames(in: source).flatMap { entry in
                    entry.places.map { BatchPick(place: $0, hash: entry.hash, record: entry.record) }
                }
            case .view:
                guard let window = source.window, window.locus.contig == renderedLocus.contig else { picks = []; break }
                let shown = (0..<window.count).filter {
                    Int(window.start[$0]) < renderedLocus.end && Int(window.end[$0]) > renderedLocus.start
                }
                picks = BatchRealigner.oneForEachEnd(shown) { (window.nameHash[$0], window.flag[$0]) }.map {
                    let start = Int(window.start[$0])
                    return BatchPick(place: Locus(contig: window.locus.contig, start: start, end: start + 1),
                                     hash: window.nameHash[$0], record: window.recordKey($0))
                }
            }
            defer { total += picks.count }
            return BatchRequest(key: readerKey(for: source), picks: Array(picks.prefix(max(0, Self.batchLimit - total))))
        }
        return (requests, total)
    }

    /// The records a batch sends, read off the main actor, as a click reads
    /// one. A read two BAMs hold in one place goes once.
    nonisolated static func batchReads(_ requests: [BatchRequest]) throws -> [ReadDetail] {
        var sent = Set<[String]>()
        return try requests.filter { !$0.picks.isEmpty }.flatMap { request in
            try ReaderPool.shared.withReader(request.key) { reader in
                let single = try request.picks.compactMap { pick in
                    try pick.record.flatMap { try reader.detail(contig: pick.place.contig, record: $0) }
                }
                // Picked with its mates, a read's records there are any of its.
                let named = try request.picks.filter { $0.record == nil }.flatMap {
                    try reader.details(contig: $0.place.contig, position: $0.place.start, nameHash: $0.hash)
                }
                return single + BatchRealigner.oneForEachEnd(named) { (NameHash.of($0.name), $0.flag) }
            }
        }.filter { sent.insert([$0.name, $0.pairEnd, $0.contig, "\($0.position)", $0.cigar]).inserted }
    }

    /// The reads picked in a BAM. One a session brought back knows its BAM by name.
    func selectedNames(in source: BamSource) -> [SelectedRead] {
        selectedNames.filter { entry in
            entry.sourceID.map { $0 == source.id } ?? (entry.source.isEmpty || entry.source == source.name)
        }
    }

    /// What the batch is doing, ticked with the seconds it has taken.
    private var batchSaid = ""

    /// Realigns every registered reference over the chosen reads.
    func runLibraryBatch() {
        guard !isRealigningBatch else { return }
        guard library.isRunnable(for: realignTool) else {
            libraryStatus = "Register at least one ready reference and one piece to send."
            return
        }
        let batch = batchPicks()
        guard batch.total > 0 else {
            libraryStatus = batchScope == .selection
                ? "Nothing selected. Command click some reads first."
                : "No reads in view."
            return
        }

        let currentLibrary = library
        let tool = realignTool
        let extra = preferences.aligners.extra(for: tool)
        let reporting = realignReporting
        let reading = batch.total > Self.batchLimit
            ? "the first \(Coordinates.grouped(Self.batchLimit)) of \(Coordinates.grouped(batch.total)) reads" : counted(batch.total, "read")
        isRealigningBatch = true
        batchSaid = "Reading \(reading)"
        libraryStatus = batchSaid
        let job = activity.begin("Realigning reads",
                                 detail: "\(reading) over \(counted(currentLibrary.enabled(for: tool).count, "reference"))")
        let started = Date()
        // An aligner reading its index says nothing for a while, so the
        // status counts the seconds to show the run is going.
        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isRealigningBatch else { return }
                self.libraryStatus = "\(self.batchSaid), \(Int(Date().timeIntervalSince(started))) s"
            }
        }

        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { () -> (run: BatchRealigner.Run, reads: Int, queries: Int) in
                    let reads = try Self.batchReads(batch.requests)
                    let queries = BatchRealigner.queries(for: reads, library: currentLibrary)
                    guard !queries.isEmpty else {
                        return (BatchRealigner.Run(outcomes: [], failures: []), reads.count, 0)
                    }
                    let run = try BatchRealigner.run(queries: queries, library: currentLibrary, tool: tool,
                                                     extraArguments: extra, reporting: reporting) { progress in
                        Task { @MainActor in
                            self.activity.update(job,
                                detail: progress.target.isEmpty
                                    ? progress.detail
                                    : "\(progress.target): \(progress.detail)")
                            self.batchSaid = "\(progress.completed)/\(progress.total) references, \(progress.detail)"
                            self.libraryStatus = self.batchSaid
                        }
                    }
                    return (run, reads.count, queries.count)
                }
            }.value

            ticker.cancel()
            self.activity.end(job)
            self.isRealigningBatch = false

            switch outcome {
            case .success(let done) where done.queries == 0:
                self.libraryStatus = done.reads == 0 ? "None of those reads was found again."
                    : "None of those \(done.reads) reads has a piece of \(currentLibrary.minimumLength) bp or more."
            case .success(let done):
                let results = done.run.outcomes
                self.log.info("library",
                              "\(results.count) alignments over \(currentLibrary.enabled(for: tool).count) references "
                              + "in \(Int(Date().timeIntervalSince(started))) s")
                self.realignments.replace(with: results, queries: done.queries)
                self.settings.realignmentVerdicts = self.realignments.verdictByRead
                self.settings.colourBy = .realignment
                self.libraryStatus =
                    "\(results.count) alignments over \(self.realignments.readCount) reads, "
                    + "\(self.realignments.interestingCount) worth a look"
                    + (batch.total > Self.batchLimit ? ". Only \(reading) went" : "")
                // A reference that gave nothing says why, rather than
                // dropping out of the tallies unnoticed.
                for failure in done.run.failures {
                    self.diagnostics.record(.warning, what: "\(failure.reference) gave no alignments",
                                            detail: failure.reason,
                                            remedy: "Check the aligner is installed and the reference's index is whole.")
                }
            case .failure(let error):
                self.libraryStatus = "Failed"
                self.diagnostics.record(error, what: "Realigning reads failed")
            }
        }
    }

    /// Aligns one user-entered sequence against one reference, apart from any
    /// reads selected for the library run.
    func alignEnteredSequence(name: String, text: String, tool: Realigner.Tool, referencePath: String) {
        guard !isAligningSequence, !isRealigningBatch else { return }
        let sequence = text.uppercased().filter { !$0.isWhitespace && !$0.isNewline }
        guard !sequence.isEmpty else {
            sequenceAlignmentStatus = "Enter a sequence to align."
            return
        }
        guard sequence.allSatisfy("ACGTN".contains) else {
            sequenceAlignmentStatus = "Use only A, C, G, T and N in the sequence."
            return
        }
        let target = RealignmentTarget(path: referencePath, tool: tool)
        if let problem = target.problem(for: tool) {
            sequenceAlignmentStatus = problem
            return
        }
        var currentLibrary = ReferenceLibrary()
        currentLibrary.targets = [target]
        let libraryForRun = currentLibrary
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = BatchRealigner.Query(
            readName: displayName.isEmpty ? "Entered sequence" : displayName,
            nameHash: NameHash.of("Entered sequence \(UUID().uuidString)"),
            source: .fullRead, sequence: sequence, originContig: "", originPosition: 0)
        let extra = preferences.aligners.extra(for: tool)
        let reporting = preferences.aligners.activeProfile.flatMap { $0.tool == tool ? $0.reporting : nil }
            ?? preferences.aligners.reporting
        isAligningSequence = true
        sequenceAlignmentOutcomes = []
        sequenceAlignmentFailures = []
        sequenceAlignmentElapsed = nil
        sequenceAlignmentStatus = "Aligning against \(target.label)…"
        let job = activity.begin("Aligning entered sequence", detail: "\(sequence.count) bases against \(target.label)")
        let started = Date()

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try BatchRealigner.run(queries: [query], library: libraryForRun, tool: tool,
                                           extraArguments: extra, reporting: reporting) { progress in
                        Task { @MainActor in
                            let detail = progress.target.isEmpty ? progress.detail : "\(progress.target): \(progress.detail)"
                            self.sequenceAlignmentStatus = detail
                            self.activity.update(job, detail: detail)
                        }
                    }
                }
            }.value

            self.activity.end(job)
            self.isAligningSequence = false
            self.sequenceAlignmentElapsed = Date().timeIntervalSince(started)
            switch result {
            case .success(let run):
                self.sequenceAlignmentOutcomes = run.outcomes
                self.sequenceAlignmentFailures = run.failures.map { "\($0.reference): \($0.reason)" }
                self.sequenceAlignmentStatus = "\(counted(run.outcomes.count, "alignment")) in "
                    + String(format: "%.2f s", self.sequenceAlignmentElapsed ?? 0)
            case .failure(let error):
                self.sequenceAlignmentStatus = "Alignment failed: \(error)"
            }
        }
    }

    func clearEnteredSequenceResults() {
        sequenceAlignmentOutcomes = []
        sequenceAlignmentFailures = []
        sequenceAlignmentStatus = ""
        sequenceAlignmentElapsed = nil
    }

    /// Navigates to where a piece of a read realigned.
    func go(toOutcome outcome: BatchRealigner.Outcome) {
        jump(toPosition: outcome.position, contig: outcome.contig)
        status = "\(outcome.readName) \(outcome.source.short) landed here on \(outcome.targetLabel)"
    }

    func clearLibraryResults() {
        realignments.clear()
        settings.realignmentVerdicts = [:]
        if settings.colourBy == .realignment { settings.colourBy = settings.colourBeneath }
        settings.onlyInterestingRealignments = false
        libraryStatus = ""
    }

    func clearFocus() {
        settings.highlighted = []
        settings.focusMode = .normal
        pinnedRead = nil
        reloadBoth()
    }

    /// The next theme round, as ⌘⇧D goes.
    func nextTheme() { setTheme(settings.themeMode.next) }

    /// A theme, as Settings picks it.
    func setTheme(_ mode: ThemeMode) {
        settings.themeMode = mode
        Theme.mode = mode
    }
}
