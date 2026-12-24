import SwiftUI
import GBCore
import Perception

/// One BAM's spliced reads in a view: its coverage in columns and every
/// junction its reads cross.
private struct SashimiPlot: Identifiable, Sendable {
    let id: UUID
    let name: String
    let view: Locus
    let depth: [Int32]
    let junctions: [AlignmentWindow.Junction]
}

/// The spliced reads in view as a sashimi plot draws them, for each BAM with
/// any: its coverage, and each junction as an arc over it, from the end of
/// one exon to the start of the next, labelled with the reads across it,
/// filtered by how many and by strand; then the junctions as a list, a click
/// going to one. A view too wide for reads has none.
struct SashimiCard: View {
    @Perception.Bindable var model: BrowserModel
    @AppStorage("SashimiMinimumReads", store: Tour.defaults) private var minimum = 1
    @AppStorage("SashimiStrand", store: Tour.defaults) private var strand = Strand.both
    @State private var plots: [SashimiPlot] = []

    enum Strand: String, CaseIterable, Identifiable {
        case both = "Both", forward = "+", reverse = "−"
        var id: String { rawValue }
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        // A stack even when empty, where a group with nothing in it never
        // ran its task.
        VStack(alignment: .leading, spacing: 0) {
            if !plots.isEmpty { card }
        }
        // Counted again for a new view or a new window, off the main thread:
        // a window can hold a hundred thousand reads.
        .task(id: key) { await measure() }
    }

    private var key: String {
        model.renderedLocus.displayString
            + model.sources.map { "|\($0.id)|\($0.window?.serial ?? -1)" }.joined()
    }

    private func measure() async {
        let view = model.renderedLocus
        let windows = model.sources.compactMap { source in source.window.map { (source.id, model.shownName(of: source), $0) } }
        let columns = 360
        let measured = await Task.detached(priority: .userInitiated) {
            windows.compactMap { id, name, window -> SashimiPlot? in
                let junctions = window.junctions(over: view)
                guard !junctions.isEmpty else { return nil }
                return SashimiPlot(id: id, name: name, view: view, depth: window.depth(over: view, columns: columns),
                                   junctions: junctions)
            }
        }.value
        // The view has moved on, and its own are being counted.
        guard !Task.isCancelled else { return }
        plots = measured
    }

    /// A plot's junctions with as many reads as asked for on the strand asked
    /// for, and that many.
    private func shown(_ plot: SashimiPlot) -> [(junction: AlignmentWindow.Junction, reads: Int)] {
        plot.junctions.map { junction in
            (junction, strand == .both ? junction.count : strand == .forward ? junction.forward : junction.reverse)
        }
        .filter { $0.reads >= max(1, minimum) }
    }

    private var card: some View {
        panelCard("Sashimi",
                  info: "The spliced reads in view, as a sashimi plot draws them: the coverage, and each junction as "
                    + "an arc from one exon to the next, thicker for more reads and labelled with how many cross it, "
                    + "from the reads the Filter panel shows. A read's strand is its pair's first read's, the strand "
                    + "a stranded library's transcript is on. A click on a junction in the list goes to it.",
                  copyValue: { tsv }) {
            HStack(spacing: 6) {
                Stepper("At least \(max(1, minimum)) read\(max(1, minimum) == 1 ? "" : "s")",
                        value: $minimum, in: 1...100_000)
                    .font(.ui(size: 10)).uiControlSize(.small).fixedSize()
                    .help("Leaves out junctions fewer reads cross")
                    .tourTarget("sashimiMinimum")
                Spacer()
                Picker("", selection: $strand) {
                    ForEach(Strand.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().uiControlSize(.small).fixedSize()
                .help("Junctions of reads on either strand, or on one, by the strand of the first of each pair")
                .tourTarget("sashimiStrand")
            }
            ForEach(plots) { plot in
                WithPerceptionTracking {
                    if plots.count > 1 { heading(plot.name) }
                    let junctions = shown(plot)
                    canvas(plot, junctions)
                    if junctions.isEmpty {
                        Text("No junction has \(max(1, minimum)) or more reads\(strand == .both ? "" : " on that strand").")
                            .panelNote()
                    } else {
                        SelectableText(list(junctions, on: plot.view.contig), onLink: { link in
                            guard let index = Int(link), junctions.indices.contains(index) else { return }
                            let junction = junctions[index].junction
                            let pad = max(50, junction.length / 10)
                            model.jump(to: Locus(contig: plot.view.contig, start: max(0, junction.start - pad),
                                                 end: junction.end + pad))
                        })
                        .tourTarget("sashimiList")
                    }
                }
            }
        }
    }

    /// The coverage in grey, each junction's arc as SashimiGeometry places
    /// it, and beneath them the exons of the genes in view.
    private func canvas(_ plot: SashimiPlot, _ junctions: [(junction: AlignmentWindow.Junction, reads: Int)]) -> some View {
        let exons = model.genesInView.filter { $0.transcript?.mane != .plusClinical }.compactMap(\.transcript)
        let arcColour = strand == .both ? Theme.swiftUIText.opacity(0.55)
            : Color(nsColor: strand == .forward ? Theme.forwardRead : Theme.reverseRead)
        return Canvas { context, size in
            let baseline = size.height - 16, band: CGFloat = 52
            let deepest = CGFloat(max(1, plot.depth.max() ?? 1))
            let column = size.width / CGFloat(max(1, plot.depth.count))
            func x(_ position: Int) -> CGFloat { SashimiGeometry.x(position, view: plot.view, width: size.width) }

            var coverage = Path()
            for (index, depth) in plot.depth.enumerated() where depth > 0 {
                let height = CGFloat(depth) / deepest * band
                coverage.addRect(CGRect(x: CGFloat(index) * column, y: baseline - height, width: column + 0.5, height: height))
            }
            context.fill(coverage, with: .color(Color(nsColor: Theme.coverage)))

            // A count goes on its arc where it has room, the most read first.
            let font = Font.ui(size: 9, weight: .semibold, design: .monospaced)
            func label(_ text: String) -> GraphicsContext.ResolvedText {
                context.resolve(Text(text).font(font).foregroundColor(Theme.swiftUIText))
            }
            let shapes = SashimiGeometry.shapes(view: plot.view, depth: plot.depth, junctions: junctions,
                                                width: size.width, height: size.height) { text in
                label(text).measure(in: CGSize(width: 200, height: 20))
            }
            for shape in shapes {
                var arc = Path()
                arc.move(to: shape.from)
                arc.addQuadCurve(to: shape.to, control: shape.control)
                context.stroke(arc, with: .color(arcColour), lineWidth: shape.width)
                guard let count = shape.label else { continue }
                context.fill(Path(roundedRect: count.backing, cornerRadius: 2), with: .color(Theme.swiftUICard.opacity(0.85)))
                context.draw(label(count.text), at: count.at)
            }

            let axis = size.height - 6
            for transcript in exons where transcript.end > plot.view.start && transcript.start <= plot.view.end {
                context.fill(Path(CGRect(x: x(transcript.start - 1), y: axis - 0.5,
                                         width: x(transcript.end) - x(transcript.start - 1), height: 1)),
                             with: .color(Theme.swiftUIDim))
                for exon in transcript.exons {
                    context.fill(Path(CGRect(x: x(exon.start - 1), y: axis - 4,
                                             width: max(1, x(exon.end) - x(exon.start - 1)), height: 8)),
                                 with: .color(Color(nsColor: Theme.forwardRead)))
                }
            }
        }
        .frame(height: 132 * Theme.uiScale)
        .tourTarget("sashimi")
    }

    /// Each junction, the most reads first: the intron's first and last base,
    /// its length and the reads across it, by strand when both are counted.
    private func list(_ junctions: [(junction: AlignmentWindow.Junction, reads: Int)], on contig: String) -> TextBuilder {
        let font = Fonts.monospaced(10), dim = Fonts.system(9)
        var built = TextBuilder()
        built.paragraph = TextBuilder.paragraph(tabs: [150, 210], after: 2)
        let ordered = junctions.enumerated().sorted { $0.element.reads > $1.element.reads }
        for (row, entry) in ordered.prefix(Self.listed).enumerated() {
            let junction = entry.element.junction
            if row > 0 { built.newline() }
            built.add("\(coordinate(junction.start))–\(coordinate(junction.end - 1))", font, value: true,
                      link: "\(entry.offset)")
            built.add("\t", font)
            built.add(Coordinates.grouped(junction.length) + " bp", dim, Theme.dimText, value: true)
            built.add("\t", font)
            built.add("\(entry.element.reads)", font, value: true)
            if strand == .both {
                built.add("  \(junction.forward)+ \(junction.reverse)−", dim, Theme.dimText, value: true)
            }
        }
        if ordered.count > Self.listed {
            built.newline()
            built.add("\(ordered.count - Self.listed) more with fewer reads, which the copy button takes too", dim, Theme.dimText)
        }
        return built
    }

    /// The junctions listed under a plot, the most read first.
    private static let listed = 20

    /// Every junction shown, as a table.
    private var tsv: String {
        var lines = ["bam\tcontig\tintron_start\tintron_end\tlength\treads\tforward\treverse"]
        for plot in plots {
            for (junction, reads) in shown(plot) {
                lines.append([plot.name, plot.view.contig, String(junction.start + 1), String(junction.end),
                              String(junction.length), String(reads), String(junction.forward),
                              String(junction.reverse)].joined(separator: "\t"))
            }
        }
        return lines.joined(separator: "\n")
    }

    private func heading(_ name: String) -> some View {
        Text(name)
            .panelHeading()
            .cutShort(.middle)
            .namesASample()
            .padding(.top, 6)
    }
}

/// Where a sashimi plot puts each junction, the most read first. With both
/// ends in view, an arc rising from the coverage at each end, its count at the
/// top. With one end past the edge, the arc rises from the end in view to the
/// edge it leaves by, its count there with an arrow, rather than running off
/// the plot with its count out of sight. One crossing the whole view has no
/// end in it to draw from: it is in the list alone.
enum SashimiGeometry {
    /// One junction as the plot draws it: a curve, its thickness for its
    /// reads, and its count where that has room.
    struct Shape {
        let from: CGPoint
        let control: CGPoint
        let to: CGPoint
        let width: CGFloat
        var label: Label?
    }

    struct Label {
        let text: String
        let at: CGPoint
        let backing: CGRect
    }

    static func x(_ position: Int, view: Locus, width: CGFloat) -> CGFloat {
        CGFloat(position - view.start) / CGFloat(max(1, view.length)) * width
    }

    /// `measure` gives a count's text its size as the plot draws it.
    static func shapes(view: Locus, depth: [Int32], junctions: [(junction: AlignmentWindow.Junction, reads: Int)],
                       width: CGFloat, height: CGFloat, measure: (String) -> CGSize) -> [Shape] {
        let baseline = height - 16, band: CGFloat = 52
        let deepest = CGFloat(max(1, depth.max() ?? 1))
        let column = width / CGFloat(max(1, depth.count))
        func x(_ position: Int) -> CGFloat { Self.x(position, view: view, width: width) }
        func top(_ position: Int) -> CGFloat {
            let index = Int(x(position) / column)
            guard depth.indices.contains(index) else { return baseline }
            return baseline - CGFloat(depth[index]) / deepest * band
        }
        func inView(_ at: CGFloat) -> Bool { at >= 0 && at <= width }

        let most = CGFloat(junctions.map(\.reads).max() ?? 1)
        var labels: [CGRect] = [], shapes: [Shape] = []
        for (junction, reads) in junctions.sorted(by: { $0.reads > $1.reads }) {
            let x0 = x(junction.start), x1 = x(junction.end)
            let left = inView(x0), right = inView(x1)
            guard left || right else { continue }
            let lineWidth = 0.75 + 2.5 * CGFloat(reads) / most
            var shape: Shape, label: Label
            if left && right {
                let y0 = top(junction.start - 1), y1 = top(junction.end)
                let rise = max(8, min((x1 - x0) * 0.4, min(y0, y1) - 14))
                let apex = min(y0, y1) - rise
                shape = Shape(from: CGPoint(x: x0, y: y0), control: CGPoint(x: (x0 + x1) / 2, y: 2 * apex - (y0 + y1) / 2),
                              to: CGPoint(x: x1, y: y1), width: lineWidth)
                let text = "\(reads)", measured = measure(text)
                let at = CGPoint(x: (x0 + x1) / 2, y: apex - 1)
                label = Label(text: text, at: at, backing: CGRect(x: at.x - measured.width / 2 - 2, y: at.y - measured.height / 2,
                                                                  width: measured.width + 4, height: measured.height))
            } else {
                let end = left ? x0 : x1, y = left ? top(junction.start - 1) : top(junction.end), edge = left ? width : 0
                let apex = y - max(8, min((x1 - x0) * 0.4, y - 14))
                shape = Shape(from: CGPoint(x: end, y: y), control: CGPoint(x: end, y: apex),
                              to: CGPoint(x: edge, y: apex), width: lineWidth)
                let text = left ? "\(reads) \u{203A}" : "\u{2039} \(reads)", measured = measure(text)
                let w = measured.width + 4
                // Laid against the edge from it, so it is never a rounding past.
                let backing = CGRect(x: left ? width - w : 0, y: apex - 1 - measured.height / 2, width: w, height: measured.height)
                label = Label(text: text, at: CGPoint(x: backing.midX, y: apex - 1), backing: backing)
            }
            if label.backing.minX >= 0, label.backing.maxX <= width,
               !labels.contains(where: { $0.intersects(label.backing) }) {
                labels.append(label.backing)
                shape.label = label
            }
            shapes.append(shape)
        }
        return shapes
    }
}
