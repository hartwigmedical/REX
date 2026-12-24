import SwiftUI
import GBCore
import Perception

/// Depth over the view, from the coverage the track draws, and mapped reads
/// per chromosome, read straight out of the index: no record is decoded, so
/// the whole genome lands in milliseconds.
struct CoveragePanel: View {
    @Perception.Bindable var model: BrowserModel
    /// The base last under the pointer over the reads, which the counts are of.
    @State private var pointed: (contig: String, position: Int)?
    /// Each BAM's exons of the gene the exon card is of, once measured.
    @State private var exonDepths: [BrowserModel.MeasuredExons] = []
    @State private var measuring = false
    @State private var depthsText = ""
    /// The gene its card is of, by id, while it is in view.
    @State private var pickedGene: String?

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Coverage",
                   trailing: { HStack(spacing: 6) {
                       if model.coverageWorking {
                           ThinkingOrb(state: .working, size: 12)
                       }
                       InfoButton(text: "Mapped reads on each chromosome, counted straight from the index, so no record is read. Other adds up every other contig on the reference: alts, decoys, unplaced scaffolds and HLA. Unmapped is the reads that did not align. Hover a bar for its count.")
                       Button("Refresh") { model.surveyContigCoverage() }.uiControlSize(.small)
                   } }) {
            inView
            geneCard
            atPosition
            SashimiCard(model: model)
            exonsCard
            contigs
        }
        // A BAM opened while the panel was closed is counted too.
        .onAppear { if model.contigCoverage.map(\.id) != model.sources.map(\.id) { model.surveyContigCoverage() } }
        .onReceive(NotificationCenter.default.publisher(for: .rexPointedBase)) { _ in pointed = PointedBase.current }
        // Measured again for another gene, transcript, BAM or filter.
        .task(id: exonKey) {
            guard let shown = exonGene else { exonDepths = []; measuring = false; return }
            measuring = true
            let measured = await model.measureExons(of: shown.transcript, on: model.renderedLocus.contig)
            // Another gene, BAM or filter is being measured by now, and
            // landing after it, these were shown as its exons.
            guard !Task.isCancelled else { return }
            exonDepths = measured
            measuring = false
        }
        .onChangeOf(model.sources.count) { _, count in
            if count > 0 { model.surveyContigCoverage() }
        }
    }

    /// Mean and median depth over the bases in view, and the share at each
    /// depth or more, for each BAM with reads there.
    @ViewBuilder
    private var inView: some View {
        let view = model.renderedLocus
        let thresholds = model.coverageDepths
        let depths = model.sources.compactMap { source in
            source.window?.depth(over: view, thresholds: thresholds).map { (source, $0) }
        }
        if !depths.isEmpty {
            panelCard("This view", info: "Depth over the bases in view, as the coverage track counts it: the reads "
                      + "the Filter panel shows, duplicates left out unless they show. A view too wide for reads has none.") {
                ForEach(depths, id: \.0.id) { source, depth in
                    WithPerceptionTracking {
                        if depths.count > 1 { heading(source) }
                        SelectableFields(rows: Self.depthRows(depth, at: thresholds))
                    }
                }
                HStack(spacing: 6) {
                    Text("Depths").panelNote()
                    TextField("1, 10, 20, 30", text: $depthsText)
                        .font(.ui(size: 10, design: .monospaced))
                        .textFieldStyle(.roundedBorder).uiControlSize(.small)
                        .onSubmit {
                            let asked = depthsText.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Int($0) }
                            if !asked.isEmpty { model.coverageDepths = asked }
                            depthsText = model.coverageDepths.map(String.init).joined(separator: ", ")
                        }
                        .onAppear { depthsText = model.coverageDepths.map(String.init).joined(separator: ", ") }
                        .help("The depths each BAM's share of bases is given at, kept between launches")
                        .tourTarget("coverageDepths")
                }
            }
        }
    }

    static func depthRows(_ depth: CoverageSurvey.Depth, at thresholds: [Int]) -> [SelectableFields.Row] {
        [.init(label: "Depth", value: String(format: "%.1f× mean, %d× median", depth.mean, depth.median))]
            + thresholds.map { threshold in
                .init(label: "At \(threshold)× or more",
                      value: String(format: "%.1f%% of bases", (depth.atLeast[threshold] ?? 0) * 100))
            }
    }

    /// One gene's depth over its whole span in view, introns and all, from
    /// the reads already read: the gene over the middle of the view, or the
    /// one picked when several are in view.
    @ViewBuilder
    private var geneCard: some View {
        let view = model.renderedLocus
        let genes = Self.genes(model.genesInView)
        if let gene = Self.gene(of: genes, picked: pickedGene, in: view) {
            let span = Self.span(of: gene, in: view)
            let thresholds = model.coverageDepths
            let depths = model.sources.compactMap { source in
                source.window?.depth(over: span, thresholds: thresholds).map { (source, $0) }
            }
            if !depths.isEmpty {
                panelCard("Gene in view", info: "Depth over the gene's whole span in view, introns and all, as the "
                          + "coverage track counts it, from the reads already read: nothing is read again. With "
                          + "several genes in view, pick one.") {
                    if genes.count > 1 {
                        Picker("Gene", selection: Binding(get: { gene.id }, set: { pickedGene = $0 })) {
                            ForEach(genes) { Text($0.name).tag($0.id) }
                        }
                        .uiControlSize(.small)
                        .pickerLabel("Gene")
                        .tourTarget("coverageGene")
                    } else {
                        panelField("Gene", gene.name)
                    }
                    Text("\(Coordinates.grouped(span.length)) of its \(Coordinates.grouped(gene.end - gene.start + 1)) bp in view")
                        .panelNote()
                    ForEach(depths, id: \.0.id) { source, depth in
                        WithPerceptionTracking {
                            if depths.count > 1 { heading(source) }
                            SelectableFields(rows: Self.depthRows(depth, at: thresholds))
                        }
                    }
                }
            }
        }
    }

    /// Each gene in view once, in the gene track's order: a gene drawn with
    /// several transcripts is listed with each.
    static func genes(_ shown: [(gene: Gene, transcript: Transcript?)]) -> [Gene] {
        var seen = Set<String>()
        return shown.map(\.gene).filter { seen.insert($0.id).inserted }
    }

    /// The gene the card is of: the one picked while it is in view, else the
    /// one over the middle of the view, else the first.
    static func gene(of genes: [Gene], picked: String?, in view: Locus) -> Gene? {
        if let picked, let gene = genes.first(where: { $0.id == picked }) { return gene }
        let middle = (view.start + view.end) / 2 + 1
        return genes.first { $0.start <= middle && middle <= $0.end } ?? genes.first
    }

    /// A gene's whole span within the view, introns and all. A gene's ends
    /// count from 1, both in it.
    static func span(of gene: Gene, in view: Locus) -> Locus {
        Locus(contig: view.contig, start: max(view.start, gene.start - 1), end: min(view.end, gene.end))
    }

    /// The base the counts are of: the one last under the pointer, in either
    /// half of a split, else the middle of the view; and whether it is in the
    /// split's second half.
    private var countedAt: (contig: String, position: Int, compare: Bool) {
        let view = model.renderedLocus
        if let pointed {
            if pointed.contig == view.contig, view.start <= pointed.position, pointed.position < view.end {
                return (pointed.contig, pointed.position, false)
            }
            if let compare = model.compareLocus, pointed.contig == compare.contig,
               compare.start <= pointed.position, pointed.position < compare.end {
                return (pointed.contig, pointed.position, true)
            }
        }
        return (view.contig, (view.start + view.end) / 2, false)
    }

    /// What the reads call at one base, as IGV's coverage track counts it.
    @ViewBuilder
    private var atPosition: some View {
        let at = countedAt
        let counted = model.sources.compactMap { source -> (source: BamSource, counts: AlignmentWindow.BaseCounts)? in
            guard let window = at.compare ? source.compareWindow : source.window,
                  let counts = window.baseCounts(at: at.position) else { return nil }
            return (source, counts)
        }
        if !counted.isEmpty {
            panelCard("At \(at.contig):\(coordinate(at.position))",
                      info: "What the reads call at the base last under the pointer, or at the middle of the view: "
                      + "each base, forward and reverse apart, a deletion over it and an insertion just after it, "
                      + "from the reads the Filter panel shows. The depth counts the bases and the deletions.") {
                let reference = at.compare ? nil : referenceBase(at: at.position)
                ForEach(counted, id: \.source.id) { source, counts in
                    WithPerceptionTracking {
                        if counted.count > 1 { heading(source) }
                        SelectableFields(rows: Self.rows(counts, reference: reference))
                    }
                }
            }
        }
    }

    private func referenceBase(at position: Int) -> UInt8? {
        let view = model.renderedLocus
        guard let bases = model.referenceBases, position >= view.start, position - view.start < bases.count else {
            return nil
        }
        return bases[position - view.start] & 0xDF
    }

    static func rows(_ counts: AlignmentWindow.BaseCounts, reference: UInt8?) -> [SelectableFields.Row] {
        let kinds = AlignmentWindow.BaseCounts.kinds
        let depth = counts.depth
        let referenceKind = reference.flatMap { letter in kinds.prefix(4).firstIndex(of: String(UnicodeScalar(letter))) }
        func share(_ count: Int) -> String {
            depth > 0 ? String(format: "%.0f%%", Double(count) / Double(depth) * 100) : "0%"
        }
        var rows: [SelectableFields.Row] = [.init(label: "Depth", value: "\(depth)" + (referenceKind.map { kind in
            ", \(share(depth - counts.count(kind))) not \(kinds[kind])"
        } ?? ""))]
        for kind in kinds.indices where kind < 4 || counts.count(kind) > 0 {
            let count = counts.count(kind)
            let label = kinds[kind] + (kind == referenceKind ? " (ref)" : "")
            let value = count == 0 ? "0"
                : "\(count)   \(counts.forward[kind])+ \(counts.reverse[kind])−" + (kind < 6 ? "   \(share(count))" : "")
            rows.append(.init(label: label, value: value))
        }
        return rows
    }

    /// The gene the exon card is of: the one over the middle of the view,
    /// else the first in it, with the transcript the gene track draws.
    private var exonGene: (gene: Gene, transcript: Transcript)? {
        let view = model.renderedLocus
        let middle = (view.start + view.end) / 2 + 1
        let shown = model.genesInView.filter { $0.gene.imgt == nil }
            .compactMap { entry in entry.transcript.map { (gene: entry.gene, transcript: $0) } }
        return shown.first { $0.gene.start <= middle && middle <= $0.gene.end } ?? shown.first
    }

    private var exonKey: String {
        guard let shown = exonGene else { return "" }
        return [shown.transcript.name, model.renderedLocus.contig, "\(model.rules.filter)", "\(model.exonDepth)"]
            .joined(separator: "|") + model.sources.map { "|\($0.id)" }.joined()
    }

    /// Each exon's depth, so one covered thinly stands out, a click going to it.
    @ViewBuilder
    private var exonsCard: some View {
        if let shown = exonGene {
            panelCard("Exons of \(shown.gene.name)",
                      info: "Each exon of \(shown.transcript.name), the transcript the gene track draws: its mean "
                      + "depth and the share of its bases at \(model.exonDepth)x or more, by the reads the Filter panel shows, "
                      + "measured over the exons themselves, in view or not. A click on an exon goes to it.") {
                Stepper("Share at \(model.exonDepth)× or more", value: $model.exonDepth, in: 1...10_000)
                    .font(.ui(size: 10)).uiControlSize(.small)
                    .help("The depth an exon's share of bases is given at, and below 95% of which its depth shows amber")
                if exonDepths.isEmpty || measuring {
                    Text("Measuring \(shown.transcript.exons.count) exons...")
                        .panelNote()
                } else {
                    let contig = model.renderedLocus.contig
                    ForEach(exonDepths) { measured in
                        WithPerceptionTracking {
                            if exonDepths.count > 1, let source = model.source(measured.id) { heading(source) }
                            if let problem = measured.problem {
                                Text("Could not measure this BAM: \(problem)")
                                    .panelWarning().fixedSize(horizontal: false, vertical: true)
                            } else {
                                exonList(measured.exons, of: shown.transcript.exons.count, on: contig)
                            }
                        }
                    }
                }
            }
        }
    }

    /// One BAM's exons, a click on one going to it.
    private func exonList(_ exons: [BrowserModel.ExonDepth], of total: Int, on contig: String) -> some View {
        SelectableText(Self.exonText(exons, of: total, at: model.exonDepth), onLink: { link in
            guard let rank = Int(link), let exon = exons.first(where: { $0.rank == rank }) else { return }
            let pad = max(20, (exon.end - exon.start) / 10)
            model.jump(to: Locus(contig: contig, start: max(0, exon.start - 1 - pad), end: exon.end + pad))
        })
    }

    static func exonText(_ exons: [BrowserModel.ExonDepth], of total: Int, at depth: Int) -> TextBuilder {
        let label = Fonts.system(10), value = Fonts.monospaced(11)
        var built = TextBuilder()
        built.paragraph = TextBuilder.paragraph(tabs: [62, 142, 236], after: 3)
        for (index, exon) in exons.enumerated() {
            if index > 0 { built.newline() }
            built.add("Exon \(exon.rank)", label, value: true, link: "\(exon.rank)")
            built.add("\t", label)
            built.add(String(format: "%.1f×", exon.mean), value, exon.atDepth < 0.95 ? Theme.warning : Theme.text,
                      value: true)
            built.add("\t", value)
            built.add(String(format: "%.0f%% at \(depth)×", exon.atDepth * 100), value, Theme.dimText, value: true)
            built.add("\t", value)
            built.add("\(exon.end - exon.start + 1) bp", value, Theme.dimText, value: true)
        }
        return built
    }

    private var contigs: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.contigCoverage.isEmpty {
                Text(model.sources.isEmpty
                     ? "Open a BAM to see its coverage."
                     : model.coverageWorking ? "Reading the index..."
                                             : "Press Refresh.")
                    .panelNote()
            } else {
                // One chart per BAM, as the rows are: each is its own sample.
                ForEach(model.contigCoverage) { bam in
                    WithPerceptionTracking {
                        if model.contigCoverage.count > 1, let source = model.source(bam.id) { heading(source) }
                        ChromosomeChart(
                            bars: CoverageSurvey.chromosomeBars(bam.contigs, unplaced: bam.unplaced),
                            onSelect: { bar in
                                model.jump(to: Locus(contig: bar.name, start: 0, end: bar.length))
                            })
                    }
                }
            }
        }
    }

    private func heading(_ source: BamSource) -> some View {
        Text(model.shownName(of: source))
            .panelHeading()
            .cutShort(.middle)
            .namesASample()
            .padding(.top, 6)
    }

}


/// Mapped reads per chromosome, as bars with only the surface between them,
/// then Other and Unmapped in a neutral, over a count axis in whichever of
/// reads, thousands or millions suits the largest bar.
private struct ChromosomeChart: View {
    let bars: [CoverageSurvey.ChromosomeBar]
    let onSelect: (CoverageSurvey.ChromosomeBar) -> Void
    @State private var hovered: String?

    private static var rowHeight: CGFloat { 13 * Theme.uiScale }
    /// Two points short of the row, which is the gap between bars.
    private static var barHeight: CGFloat { rowHeight - 2 }
    private static var labelWidth: CGFloat { 60 * Theme.uiScale }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        let axis = CountAxis(largest: bars.map(\.reads).max() ?? 0)
        VStack(alignment: .leading, spacing: 6) {
            Text(readout)
                .font(.ui(size: 10)).foregroundStyle(Theme.swiftUIText)
                .cutShort(lines: 2).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(bars) { bar in
                        Text(bar.name)
                            .font(.ui(size: 9.5, design: .monospaced))
                            .foregroundStyle(hovered == bar.id ? Theme.swiftUIText : Theme.swiftUIDim)
                            .lineLimit(1)
                            .frame(height: Self.rowHeight)
                            .contentShape(Rectangle())
                            // A click picks the chromosome, not a selection.
                            .textSelection(.disabled)
                            .onTapGesture { if bar.kind == .chromosome { onSelect(bar) } }
                    }
                }
                .frame(width: Self.labelWidth, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    GeometryReader { geometry in
                        ZStack(alignment: .topLeading) {
                            // Hairline gridlines at the ticks, behind the bars.
                            ForEach(axis.ticks, id: \.self) { tick in
                                Rectangle().fill(Theme.swiftUIGrid)
                                    .frame(width: 1, height: geometry.size.height)
                                    .offset(x: axis.fraction(ofTick: tick) * geometry.size.width)
                            }
                            VStack(spacing: 0) {
                                ForEach(bars) { bar in row(bar, width: geometry.size.width, axis: axis) }
                            }
                        }
                    }
                    .frame(height: Self.rowHeight * CGFloat(bars.count))
                    axisLabels(axis)
                }
            }
        }
    }

    private func row(_ bar: CoverageSurvey.ChromosomeBar, width: CGFloat, axis: CountAxis) -> some View {
        let length = axis.fraction(ofReads: bar.reads) * width
        let colour = bar.kind == .chromosome ? Theme.swiftUIChartBar : Theme.swiftUIChartMuted
        return ZStack(alignment: .leading) {
            Color.clear
            // Square where it starts, rounded where the value ends.
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 3, topTrailingRadius: 3)
                .fill(colour.opacity(hovered == nil || hovered == bar.id ? 1 : 0.55))
                .frame(width: bar.reads > 0 ? max(1, length) : 0, height: Self.barHeight)
                // Only the bar and its name go there, a short one with room to
                // hit: a click in the empty part of a row moved the view unasked.
                .frame(width: bar.reads > 0 ? max(12, length) : 0, height: Self.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if bar.kind == .chromosome { onSelect(bar) } }
                .tourTarget("chartbar:\(bar.name)")
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .tourTarget("chartrow:\(bar.name)")
        .onHover { inside in
            if inside { hovered = bar.id } else if hovered == bar.id { hovered = nil }
        }
    }

    private func axisLabels(_ axis: CountAxis) -> some View {
        let width = 40 * Theme.uiScale, height = 12 * Theme.uiScale
        return GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(axis.ticks, id: \.self) { tick in
                    let last = tick == axis.ticks.last
                    Text(axis.label(tick))
                        .panelNote(size: 9, design: .monospaced)
                        .fixedSize()
                        .frame(width: width, alignment: last ? .trailing : .leading)
                        .offset(x: axis.fraction(ofTick: tick) * geometry.size.width - (last ? width : 0))
                }
            }
        }
        .frame(height: height)
        .overlay(alignment: .bottomTrailing) {
            Text(axis.title).panelNote(size: 9).offset(y: height)
        }
        .padding(.bottom, height)
    }

    /// What the hovered bar means, in words, or the whole file's totals.
    private var readout: String {
        guard let bar = bars.first(where: { $0.id == hovered }) else {
            let mapped = bars.filter { $0.kind != .unmapped }.reduce(0) { $0 + $1.reads }
            let unmapped = bars.first { $0.kind == .unmapped }?.reads ?? 0
            return "\(CountAxis.text(mapped)) reads mapped, \(CountAxis.text(unmapped)) unmapped. "
                + "Hover a bar for more."
        }
        switch bar.kind {
        case .chromosome:
            return "\(bar.name): \(CountAxis.text(bar.reads)) reads. Click to go there."
        case .other:
            return "Other: \(CountAxis.text(bar.reads)) reads on \(Coordinates.grouped(bar.contigs)) "
                + "contigs: alts, decoys, unplaced scaffolds and HLA."
        case .unmapped:
            return "Unmapped: \(CountAxis.text(bar.reads)) reads that did not align."
        }
    }
}

/// A count axis in whichever of reads, thousands or millions suits its largest
/// value, running to a round number in steps of 1, 2 or 5 of a power of ten.
private struct CountAxis {
    let divisor: Double
    let title: String
    let top: Double
    let ticks: [Double]

    init(largest: Int64) {
        let value = Double(largest)
        (divisor, title) = value >= 1_000_000 ? (1_000_000, "millions of reads")
            : value >= 1_000 ? (1_000, "thousands of reads") : (1, "reads")
        let scaled = max(1, value / divisor)
        let rough = scaled / 4
        let power = pow(10, floor(log10(rough)))
        let step = [1.0, 2, 5, 10].map { $0 * power }.first { $0 >= rough } ?? power * 10
        top = (scaled / step).rounded(.up) * step
        ticks = Array(stride(from: 0, through: top, by: step))
    }

    /// Where a read count sits along the axis.
    func fraction(ofReads reads: Int64) -> CGFloat { fraction(ofTick: Double(reads) / divisor) }

    /// Where a tick, in the axis's own unit, sits along it.
    func fraction(ofTick tick: Double) -> CGFloat {
        top > 0 ? CGFloat(min(1, tick / top)) : 0
    }

    func label(_ tick: Double) -> String {
        tick == tick.rounded() ? String(Int(tick)) : String(format: "%.1f", tick)
    }

    /// A read count as a person would say it: 61.0 M, 12.5 K, 840.
    static func text(_ reads: Int64) -> String {
        let value = Double(reads)
        if value >= 1_000_000 { return String(format: "%.1f M", value / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1f K", value / 1_000) }
        return String(reads)
    }
}
