import SwiftUI
import Perception
import GBCore

/// Where a view's width sits on the zoom slider: the whole chromosome at the
/// left and the narrowest view at the right, as IGV lays out its zoom, each
/// tenfold the same distance along, and every width between, not IGV's
/// steps of two.
struct ZoomScale: Equatable {
    /// The narrowest view a zoom gives, as `Locus.zoomed` holds it.
    static let narrowest = 40
    let widest: Int

    private var top: Double { log(Double(max(widest, Self.narrowest + 1))) }
    private var bottom: Double { log(Double(Self.narrowest)) }

    /// From 0, the whole chromosome, to 1, the narrowest.
    func position(of width: Int) -> Double {
        min(1, max(0, (top - log(Double(max(1, width)))) / (top - bottom)))
    }

    func width(at position: Double) -> Int {
        Int(exp(top - min(1, max(0, position)) * (top - bottom)).rounded())
    }

    /// A drag's place along the track, held at an end within `snap` of it.
    /// The track's last point at the wide end spans 5% of a 172 kb contig and
    /// 11% of chr1, so a drag let go a point short of the end, the knob
    /// looking there, stopped at 95% of the contig.
    static func held(_ position: Double, snap: Double) -> Double {
        position <= snap ? 0 : position >= 1 - snap ? 1 : position
    }

    /// Where reads begin to show, zooming in: right of it, they do.
    var readsFrom: Double { position(of: BrowserModel.readSpanLimit) }

    /// Each power of ten between the two ends, for a mark on the track.
    var tenfolds: [Double] {
        var marks: [Double] = []
        var width = 100
        while width < widest {
            marks.append(position(of: width))
            width *= 10
        }
        return marks
    }

    /// A width as the knob says it, in three figures at most: 640 bp, 2 kb,
    /// 12.5 kb, 1.25 Mb.
    static func label(_ width: Int) -> String {
        guard width >= 1_000 else { return "\(width) bp" }
        let (value, unit) = width < 999_500 ? (Double(width) / 1e3, "kb") : (Double(width) / 1e6, "Mb")
        let rounded = value >= 100 ? value.rounded() : value >= 10 ? (value * 10).rounded() / 10 : (value * 100).rounded() / 100
        return (rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)) + " " + unit
    }
}

/// The toolbar's zoom, at its right as IGV's is: out on the left, in on the
/// right, and between them a track to drag or click along, whose knob, a
/// grey pill, says the view's width. The stretch of it where reads show is
/// darker, so how far out reads still show is seen before zooming there. A
/// drag reads the view once it rests, as a pinch.
struct ZoomSlider: View {
    let model: BrowserModel
    /// The view where a drag began, which every step of it zooms from.
    @State private var dragFrom: Locus?
    /// Where on the knob a drag took hold of it, kept under the pointer; 0
    /// for a press off the knob, which goes where it pressed.
    @State private var grabbed: CGFloat = 0
    private static let trackWidth: CGFloat = 196
    private static let knobWidth: CGFloat = 48
    /// How near an end, in points, a drag goes all the way to it.
    private static let endSnap: CGFloat = 3

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        let scale = ZoomScale(widest: model.contigs.first { $0.name == model.locus.contig }?.length
                              ?? model.locus.length)
        HStack(spacing: 5) {
            Button { model.zoomInPlace(by: 2.0) } label: {
                Image(systemName: "minus.magnifyingglass").accessibilityLabel("Zoom out")
            }
            .help("Zoom out" + KeyCommand.hint("zoomOut"))
            ViewThatFits(in: .horizontal) {
                track(scale)
                Color.clear.frame(width: 0, height: 0)
            }
            Button { model.zoomInPlace(by: 0.5) } label: {
                Image(systemName: "plus.magnifyingglass").accessibilityLabel("Zoom in")
            }
            .help("Zoom in" + KeyCommand.hint("zoomIn"))
        }
    }

    private func track(_ scale: ZoomScale) -> some View {
        let width = Self.trackWidth * Theme.uiScale
        let height = 18 * Theme.uiScale
        let knob = Self.knobWidth * Theme.uiScale
        // The knob's middle runs from half its width in from one end to as
        // far in from the other, so the pill stays on the track.
        let run = width - knob
        let x = { (position: Double) in knob / 2 + run * CGFloat(position) }
        let shown = scale.position(of: model.locus.length)
        let label = ZoomScale.label(model.locus.length)
        return Canvas { context, size in
            let mid = size.height / 2
            let bar = CGRect(x: 0, y: mid - 1.5, width: size.width, height: 3)
            context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(Theme.swiftUIGrid))
            // Where reads show.
            let from = x(scale.readsFrom)
            let reads = CGRect(x: from, y: mid - 1.5, width: size.width - from, height: 3)
            context.fill(Path(roundedRect: reads, cornerRadius: 1.5), with: .color(Theme.swiftUIDim.opacity(0.45)))
            // A mark at each tenfold: 100 bp, 1 kb, 10 kb and on.
            for mark in scale.tenfolds {
                context.fill(Path(CGRect(x: x(mark).rounded() - 0.5, y: mid - 3, width: 1, height: 6)),
                             with: .color(Theme.swiftUIDim.opacity(0.5)))
            }
            // The knob, grey between the bar's ground and its track, the width on it.
            let pill = CGRect(x: x(shown) - knob / 2, y: mid - 8 * Theme.uiScale, width: knob, height: 16 * Theme.uiScale)
            let shape = Path(roundedRect: pill, cornerRadius: pill.height / 2)
            context.fill(shape, with: .color(Theme.swiftUIPanel))
            context.fill(shape, with: .color(Theme.swiftUIGrid.opacity(0.5)))
            context.stroke(shape, with: .color(Theme.swiftUIDim.opacity(0.35)), lineWidth: 1)
            context.draw(Text(label).font(.ui(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(Theme.swiftUIText),
                         at: CGPoint(x: pill.midX, y: pill.midY))
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { drag in
                if dragFrom == nil {
                    dragFrom = model.locus
                    let held = drag.startLocation.x - x(shown)
                    grabbed = abs(held) <= knob / 2 ? held : 0
                }
                zoom(to: drag.location.x, scale: scale, run: run, knob: knob)
            }
            .onEnded { drag in
                // Where the button came up, which a step of the drag may not
                // have reached.
                zoom(to: drag.location.x, scale: scale, run: run, knob: knob)
                dragFrom = nil
                grabbed = 0
                model.zoomEnded(side: .left)
            })
        .help("Zoom: drag the knob, or click where to go, from the whole chromosome at the left to "
              + "\(ZoomScale.narrowest) bp at the right. The knob says the view's width. Reads show in the "
              + "darker stretch, below \(Coordinates.grouped(BrowserModel.readSpanLimit)) bp.")
        .accessibilityElement()
        .accessibilityLabel("Zoom")
        .accessibilityValue("\(Coordinates.grouped(model.locus.length)) bp")
        .accessibilityAdjustableAction { direction in
            model.zoomInPlace(by: direction == .increment ? 0.5 : 2.0)
        }
        .tourTarget("zoomSlider")
    }

    /// The view as wide as the knob, held under the pointer at `pointer`, says.
    private func zoom(to pointer: CGFloat, scale: ZoomScale, run: CGFloat, knob: CGFloat) {
        let position = ZoomScale.held(Double((pointer - grabbed - knob / 2) / run),
                                      snap: Double(Self.endSnap * Theme.uiScale / run))
        model.zoom(toWidth: scale.width(at: position), from: dragFrom ?? model.locus, gesture: true)
    }
}
