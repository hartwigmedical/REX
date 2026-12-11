import AppKit
import SwiftUI
import GBCore

/// The features of a track made from a TSV: a range as a bar and a point as
/// a tick, each with its label where there is room, stacked into lanes where
/// they would overlap. A click picks one.
final class FeatureTrackView: NSView {
    var locus = Locus(contig: "chr1", start: 0, end: 1000) { didSet { needsDisplay = true } }
    var features: [FeatureTrack.Feature] = [] { didSet { needsDisplay = true } }
    var selected: Int? { didSet { if selected != oldValue { needsDisplay = true } } }
    var onSelect: ((FeatureTrack.Feature) -> Void)?
    var onPinEnds: ((FeatureTrack.Feature) -> Void)?
    var onShowInPanel: ((FeatureTrack.Feature) -> Void)?
    /// A feature's row, column by column, for its card.
    var rowOf: ((FeatureTrack.Feature) -> [(heading: String, value: String)])?
    var trackName = ""
    var labelHeading = ""
    var markers: [Int] = [] { didSet { if markers != oldValue { needsDisplay = true } } }
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?

    /// A feature's own menu: what its card offers, without the card first;
    /// then a line, as on every track. The track had no menu at all.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let feature = drawn.last(where: { $0.rect.contains(point) })?.feature
        if let feature {
            if let onPinEnds {
                menu.addItem(ActionItem(feature.isPoint ? "Pin a Line Here" : "Pin Its Ends",
                                        tip: "A line down every track at its \(feature.isPoint ? "place" : "start and end")") {
                    onPinEnds(feature)
                })
            }
            if let onShowInPanel { menu.addItem(ActionItem("Show in Tracks") { onShowInPanel(feature) }) }
            if let row = rowOf?(feature), !row.isEmpty {
                menu.addItem(ActionItem("Copy the Row") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.map(\.value).joined(separator: "\t"), forType: .string)
                })
            }
            menu.addItem(.separator())
        }
        // Over a feature its own pin stands in for one here, which beside
        // Pin a Line at It said nearly the same; a line there still comes away.
        if let line = lineItem(at: point.x, on: locus, markers: markers,
                               pin: feature == nil ? onPinMarker : nil, remove: onRemoveMarker) {
            menu.addItem(line)
        }
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        return menu.items.isEmpty ? nil : menu
    }
    private var card: NSPopover?

    private static var laneHeight: CGFloat { 13 * Theme.uiScale }
    private static var font: NSFont { Fonts.system(9) }
    /// Where each feature was drawn, for a click to find.
    private var drawn: [(feature: FeatureTrack.Feature, rect: NSRect)] = []

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        defer { drawMarkers(markers, on: locus) }
        Theme.background.setFill()
        bounds.fill()
        drawn = []

        guard !features.isEmpty else {
            let text = "No features here" as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Theme.dimText]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: 6), withAttributes: attributes)
            return
        }

        let scale = Scale(locus: locus, in: self)
        // Labelled lanes while they hold every feature. Past that, zoomed out
        // over many, thin lanes with no labels, as the variant track and
        // IGV's squished tracks go, where all the rest piled into the last.
        let labelled = lanes(scale: scale, laneHeight: Self.laneHeight, labels: true)
        let compact = labelled.overflowed
        let laneHeight = compact ? Self.compactLaneHeight : Self.laneHeight
        let placed = compact ? lanes(scale: scale, laneHeight: laneHeight, labels: false).lanes : labelled.lanes
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Theme.text]

        for (feature, lane) in zip(features, placed) {
            let x0 = scale.x(feature.start)
            let x1 = max(scale.x(feature.end), x0 + 2)
            let y = 2 + CGFloat(lane) * laneHeight
            let colour = feature.id == selected ? Theme.highlight : Theme.feature

            let mark: NSRect
            colour.setFill()
            if compact {
                mark = NSRect(x: x0, y: y, width: x1 - x0, height: laneHeight - 1)
                mark.fill()
            } else if feature.isPoint {
                // A point is a tick with a head, so it reads at any zoom.
                mark = NSRect(x: x0 - 3, y: y, width: 6, height: laneHeight - 2)
                NSRect(x: x0 - 0.75, y: y, width: 1.5, height: laneHeight - 2).fill()
                NSBezierPath(ovalIn: NSRect(x: x0 - 2.5, y: y, width: 5, height: 5)).fill()
            } else {
                mark = NSRect(x: x0, y: y + 2, width: x1 - x0, height: laneHeight - 6)
                NSBezierPath(roundedRect: mark, xRadius: 2, yRadius: 2).fill()
            }
            if !compact, !feature.label.isEmpty {
                (feature.label as NSString).draw(at: NSPoint(x: (feature.isPoint ? x0 + 4 : x1 + 3), y: y - 0.5),
                                                 withAttributes: attributes)
            }
            drawn.append((feature, mark.insetBy(dx: -3, dy: -1)))
        }
    }

    private static let compactLaneHeight: CGFloat = 5

    /// Each feature's lane: the first free by its start, label included when
    /// labels show. Labelled, it stops at the first that finds no lane, so a
    /// crowded view does not measure thousands of labels it will not draw.
    private func lanes(scale: Scale, laneHeight: CGFloat, labels: Bool) -> (lanes: [Int], overflowed: Bool) {
        let count = max(1, Int((bounds.height - 4) / laneHeight))
        var free = [CGFloat](repeating: -.infinity, count: count)
        var lanes: [Int] = []
        lanes.reserveCapacity(features.count)
        var overflowed = false
        for feature in features {
            let x0 = scale.x(feature.start)
            let x1 = max(scale.x(feature.end), x0 + 2)
            let labelWidth = labels && !feature.label.isEmpty
                ? (feature.label as NSString).size(withAttributes: [.font: Self.font]).width + 4 : 0
            guard let lane = free.firstIndex(where: { $0 < x0 - 2 }) else {
                overflowed = true
                if labels { return (lanes, true) }
                lanes.append(count - 1)
                continue
            }
            free[lane] = max(free[lane], x1 + labelWidth)
            lanes.append(lane)
        }
        return (lanes, overflowed)
    }

    let panning = DragPan()
    override func mouseDown(with event: NSEvent) { panning.press(at: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) {
        panning.drag(to: convert(event.locationInWindow, from: nil), locus: locus, in: self)
    }
    override func scrollWheel(with event: NSEvent) {
        if !panning.scroll(event, locus: locus, in: self) { super.scrollWheel(with: event) }
    }
    /// A click selects a feature and shows its row in a card beside it, as a
    /// gene's card shows a gene; pinning its ends, which a click did, is a
    /// button on the card.
    override func mouseUp(with event: NSEvent) {
        guard panning.release() else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let feature = drawn.last(where: { $0.rect.contains(point) })?.feature else { return }
        onSelect?(feature)
        card?.close()
        let shown = NSPopover()
        shown.behavior = .transient
        let host = NSHostingController(rootView: FeatureCard(
            feature: feature, track: trackName, labelHeading: labelHeading, row: rowOf?(feature) ?? [],
            pinEnds: { [weak self] in
                self?.card?.close()
                self?.onPinEnds?(feature)
            },
            showInPanel: { [weak self] in
                self?.card?.close()
                self?.onShowInPanel?(feature)
            }))
        host.sizingOptions = .preferredContentSize
        shown.contentViewController = host
        shown.show(relativeTo: NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: self, preferredEdge: .minY)
        card = shown
    }
}

struct FeatureTrackRepresentable: NSViewRepresentable {
    let locus: Locus
    let features: [FeatureTrack.Feature]
    let selected: Int?
    let onSelect: (FeatureTrack.Feature) -> Void
    var onPinEnds: ((FeatureTrack.Feature) -> Void)?
    var onShowInPanel: ((FeatureTrack.Feature) -> Void)?
    var rowOf: ((FeatureTrack.Feature) -> [(heading: String, value: String)])?
    var trackName = ""
    var labelHeading = ""
    var markers: [Int] = []
    var onPan: ((Int) -> Void)?
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?

    func makeNSView(context: Context) -> FeatureTrackView {
        let view = FeatureTrackView()
        // A range begun off to the left is drawn from a negative x, which
        // otherwise lands over the track names beside it.
        view.clipsToBounds = true
        return view
    }
    func updateNSView(_ view: FeatureTrackView, context: Context) {
        view.locus = locus
        view.features = features
        view.selected = selected
        view.onSelect = onSelect
        view.onPinEnds = onPinEnds
        view.onShowInPanel = onShowInPanel
        view.rowOf = rowOf
        view.trackName = trackName
        view.labelHeading = labelHeading
        view.markers = markers
        view.panning.onPan = onPan
        view.onPinMarker = onPinMarker
        view.onRemoveMarker = onRemoveMarker
    }
}
