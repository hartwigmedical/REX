import AppKit
import SwiftUI
import GBCore

/// The chromosome in view as IGV's bar draws it: its bands, the centromere
/// pinched, and the view boxed in red, so where on the chromosome the view
/// is shows at a glance. A click goes there, keeping the view's width; a
/// drag across it zooms to what it crossed. A contig with no bands, chrM or
/// an alt, is a plain bar.
final class ChromosomeBarView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { true }

    var locus = Locus(contig: "chr1", start: 0, end: 1_000) { didSet { if locus != oldValue { needsDisplay = true } } }
    /// The contig's length, 0 when it is not known.
    var length = 0 { didSet { if length != oldValue { needsDisplay = true } } }
    var bands: [Cytobands.Band] = [] { didSet { if bands != oldValue { needsDisplay = true } } }
    /// Goes to a span, counted from 0, the end not in it.
    var onGo: ((Int, Int) -> Void)?

    private var dragFrom: CGFloat?
    private var dragTo: CGFloat?

    /// The bar, inset from the view's edges, with room for the box around the view.
    var bar: NSRect { NSRect(x: 2, y: 4, width: max(0, bounds.width - 4), height: max(4, bounds.height - 8)) }

    func x(_ position: Int) -> CGFloat { bar.minX + bar.width * CGFloat(position) / CGFloat(max(1, length)) }

    func position(_ x: CGFloat) -> Int {
        min(length, max(0, Int(((x - bar.minX) / max(1, bar.width) * CGFloat(length)).rounded())))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        dragFrom = convert(event.locationInWindow, from: nil).x
        dragTo = dragFrom
    }

    override func mouseDragged(with event: NSEvent) {
        dragTo = convert(event.locationInWindow, from: nil).x
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragFrom = nil; dragTo = nil; needsDisplay = true }
        guard length > 0, let from = dragFrom, let to = dragTo else { return }
        if abs(to - from) > 3 {
            onGo?(position(min(from, to)), position(max(from, to)))
        } else {
            let start = position(to) - locus.length / 2
            onGo?(start, start + locus.length)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panelBackground.setFill()
        bounds.fill()
        guard length > 0 else { return }
        let bar = self.bar
        let outline = NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2)

        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        Theme.band(0).setFill()
        bar.fill()
        for band in bands {
            let left = x(band.start), width = max(0.5, x(band.end) - x(band.start))
            switch band.stain {
            case .band(let darkness) where darkness > 0:
                Theme.band(darkness).setFill()
                NSRect(x: left, y: bar.minY, width: width, height: bar.height).fill()
            case .variable:
                Theme.band(1).setFill()
                NSRect(x: left, y: bar.minY, width: width, height: bar.height).fill()
            case .stalk:
                // A stalk is thin, as IGV draws it.
                Theme.band(0.4).setFill()
                NSRect(x: left, y: bar.midY - 1, width: width, height: 2).fill()
            default:
                break
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        Theme.gridLine.setStroke()
        outline.lineWidth = 1
        outline.stroke()

        // The centromere pinched: its p arm's band narrowing to the middle,
        // its q arm's widening from it, the outline taken out between.
        for (index, band) in bands.filter({ $0.stain == .centromere }).enumerated() {
            let left = x(band.start), right = x(band.end)
            Theme.panelBackground.setFill()
            NSRect(x: left, y: bar.minY - 1, width: right - left, height: bar.height + 2).fill()
            let pinch = NSBezierPath()
            if index == 0 {
                pinch.move(to: NSPoint(x: left, y: bar.minY))
                pinch.line(to: NSPoint(x: right, y: bar.midY))
                pinch.line(to: NSPoint(x: left, y: bar.maxY))
            } else {
                pinch.move(to: NSPoint(x: right, y: bar.minY))
                pinch.line(to: NSPoint(x: left, y: bar.midY))
                pinch.line(to: NSPoint(x: right, y: bar.maxY))
            }
            pinch.close()
            Theme.centromere.setFill()
            pinch.fill()
        }

        // The view, boxed, at least wide enough to see.
        let left = x(locus.start), right = max(x(locus.end), left + 2)
        let box = NSBezierPath(rect: NSRect(x: left, y: bar.minY - 2.5, width: right - left, height: bar.height + 5))
        box.lineWidth = 1.5
        Theme.viewBox.setStroke()
        box.stroke()

        if let from = dragFrom, let to = dragTo, abs(to - from) > 1 {
            Theme.selection.withAlphaComponent(0.22).setFill()
            NSRect(x: min(from, to), y: 0, width: abs(to - from), height: bounds.height).fill()
        }
    }
}

struct ChromosomeBarRepresentable: NSViewRepresentable {
    let locus: Locus
    let length: Int
    let bands: [Cytobands.Band]
    var onGo: ((Int, Int) -> Void)?

    func makeNSView(context: Context) -> ChromosomeBarView {
        let view = ChromosomeBarView()
        // Views stopped clipping to their bounds by default in macOS 14.
        view.clipsToBounds = true
        return view
    }

    func updateNSView(_ view: ChromosomeBarView, context: Context) {
        view.locus = locus
        view.length = length
        view.bands = bands
        view.onGo = onGo
    }
}

/// The bands REX carries for each build, from hmftools' tables, read once.
@MainActor
enum ChromosomeBands {
    private static var tables: [Int: [String: [Cytobands.Band]]] = [:]

    static func table(build: Int) -> [String: [Cytobands.Band]] {
        if let table = tables[build] { return table }
        let table = ResourcePaths.builtInGenes(build: build)
            .flatMap { try? Cytobands.load(path: $0 + "/cytobands.tsv") } ?? [:]
        tables[build] = table
        return table
    }

    static func bands(of contig: String, build: Int) -> [Cytobands.Band] {
        Cytobands.bands(of: contig, in: table(build: build)) ?? []
    }
}
