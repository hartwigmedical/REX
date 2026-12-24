import AppKit
import SwiftUI
import GBCore
import os

// MARK: - Shared geometry

extension NSView {
    /// Backing scale of the screen this view is on, defaulting to Retina.
    var pixelScale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Follows the pointer over the whole view, whether or not REX is in front.
    func trackHover(replacing existing: NSTrackingArea?) -> NSTrackingArea {
        if let existing { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        return area
    }
}

/// The base under the pointer, framed by two lines down every row, rather
/// than in the reads alone.
@MainActor
enum HoverEdge {
    /// `insertion` when the pointer is in the column opened before `position`.
    private(set) static var current: (contig: String, position: Int, insertion: Bool)?
    /// Every row that draws edges, to redraw when the edge moves.
    private static let rows = NSHashTable<NSView>.weakObjects()

    static func set(_ edge: (contig: String, position: Int, insertion: Bool)?) {
        guard edge?.contig != current?.contig || edge?.position != current?.position
                || edge?.insertion != current?.insertion else { return }
        current = edge
        for row in rows.allObjects { row.needsDisplay = true }
    }

    static func register(_ row: NSView) { rows.add(row) }
}

/// Where an insertion opens a column of its own, widening every track: before
/// the base at `position`, as many bases wide as its longest insertion.
struct InsertionColumn: Equatable, Sendable {
    let position: Int
    let width: Int
}

/// The columns each view in place has, which every track's scale takes.
@MainActor
enum InsertionColumns {
    private static var shown: [Locus: [InsertionColumn]] = [:]
    private static let views = NSHashTable<NSView>.weakObjects()

    static func replace(_ columns: [Locus: [InsertionColumn]]) {
        guard columns != shown else { return }
        shown = columns
        for view in views.allObjects { view.needsDisplay = true }
    }

    static func columns(for locus: Locus, in view: NSView) -> [InsertionColumn] {
        views.add(view)
        return shown[locus] ?? []
    }
}

/// The base last under the pointer over the reads, in either half of a
/// split, for what follows it: the Coverage panel counts what the reads
/// call there. Kept when the pointer leaves, so it can be read off the panel.
@MainActor
enum PointedBase {
    private(set) static var current: (contig: String, position: Int)?
    /// The track the pointer is over now, if any: the base above is kept
    /// once it leaves, for what shows it.
    private static var over: ObjectIdentifier?
    /// Whether the pointer is on a track, where Zoom In keeps the base under it.
    static var isOver: Bool { over != nil }

    static func set(_ contig: String, _ position: Int, in view: NSView) {
        over = ObjectIdentifier(view)
        guard contig != current?.contig || position != current?.position else { return }
        current = (contig, position)
        NotificationCenter.default.post(name: .rexPointedBase, object: nil)
    }

    /// The pointer gone from `view`, unless it is already over another.
    static func left(_ view: NSView) {
        if over == ObjectIdentifier(view) { over = nil }
    }
}

extension Notification.Name {
    static let rexPointedBase = Notification.Name("rex.pointedBase")
}

/// A menu item that runs what it is given, for the tracks' right-click menus.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, enabled: Bool = true, tip: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = enabled
        if !tip.isEmpty { toolTip = tip }
    }

    required init(coder: NSCoder) { fatalError("ActionItem is made in code") }

    @objc private func fire() { run() }
}

extension NSView {
    /// Pin a Line Here, or Remove This Line when over one, for any track's
    /// menu.
    func lineItem(at x: CGFloat, on locus: Locus, markers: [Int],
                  pin: ((Int) -> Void)?, remove: ((Int) -> Void)?) -> NSMenuItem? {
        let scale = Scale(locus: locus, in: self)
        if let near = scale.marker(near: x, in: markers) {
            return remove.map { remove in ActionItem("Remove This Line", tip: "Takes the line off every track") { remove(near) } }
        }
        let base = scale.position(x)
        return pin.map { pin in
            ActionItem("Pin a Line Here", tip: "A line down every track, on this base") { pin(base) }
        }
    }

    /// Pinned bases on a row, each boxed by two lines down its whole height,
    /// or one through its middle when bases are too narrow to box, and the
    /// base under the pointer between two lines; where `labelled`, a chip
    /// names them.
    /// `strength` fades the lines, as over the reads, where at full strength
    /// they got in the way of the bases under them.
    func drawMarkers(_ markers: [Int], on locus: Locus, labelled: Bool = false, strength: CGFloat = 1) {
        HoverEdge.register(self)
        let scale = Scale(locus: locus, in: self)
        // In a row that names them, the lines start under the chips: down
        // the row's whole height, they ran over each chip's top.
        let chipText = ("0" as NSString).size(withAttributes: [.font: Fonts.monospaced(9, .bold)]).height
        let underChips = (bounds.height + chipText) / 2 + 1
        func edge(_ position: Int, colour: NSColor, width: CGFloat, label text: String? = nil, centredAt middle: CGFloat? = nil,
                  drawsLine: Bool = true, lineAt: CGFloat? = nil) {
            let x = scale.snap(lineAt ?? scale.x(position))
            colour.setFill()
            if drawsLine {
                let reach = labelled ? max(0, bounds.height - underChips) : bounds.height
                NSRect(x: x - width / 2, y: labelled && isFlipped ? underChips : 0, width: width, height: reach).fill()
            }
            guard labelled, let text else { return }

            let label = text as NSString
            let font = Fonts.monospaced(9, .bold)
            let size = label.size(withAttributes: [.font: font])
            // Kept inside the row, so the label reads at either edge.
            let originX = min(max(2, middle.map { $0 - size.width / 2 } ?? x + 4), bounds.width - size.width - 4)
            let box = NSRect(x: originX - 3, y: (bounds.height - size.height) / 2 - 1,
                             width: size.width + 6, height: size.height + 2)
            let plate = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
            Theme.background.setFill()
            plate.fill()
            colour.withAlphaComponent(0.25).setFill()
            plate.fill()
            colour.setStroke()
            plate.stroke()
            label.draw(at: NSPoint(x: originX, y: box.minY + 1),
                       withAttributes: [.font: font, .foregroundColor: Theme.text])
        }
        for position in markers where locus.start <= position && position < locus.end {
            let colour = Theme.marker.withAlphaComponent(strength)
            let left = scale.x(position), right = scale.right(position)
            let middle = (left + right) / 2
            if right - left >= 4 {
                edge(position, colour: colour, width: 1.5, lineAt: left)
                edge(position, colour: colour, width: 1.5, label: Coordinates.format(position), centredAt: middle,
                     lineAt: right)
            } else {
                edge(position, colour: colour, width: 1.5, label: Coordinates.format(position), centredAt: middle,
                     lineAt: middle)
            }
        }
        if let hover = HoverEdge.current, hover.contig == locus.contig,
           locus.start <= hover.position, hover.position < locus.end {
            let left = hover.insertion ? scale.right(hover.position - 1) : scale.x(hover.position)
            let right = hover.insertion ? scale.x(hover.position) : scale.right(hover.position)
            if !labelled {
                Theme.guideLine.setFill()
                NSRect(x: scale.snap(left) - 0.5, y: 0, width: 1, height: bounds.height).fill()
                NSRect(x: scale.snap(right) - 0.5, y: 0, width: 1, height: bounds.height).fill()
            }
            edge(hover.position + 1, colour: Theme.guideLine, width: 1,
                 label: hover.insertion ? "after " + Coordinates.format(hover.position - 1) : Coordinates.format(hover.position),
                 centredAt: (left + right) / 2, drawsLine: false)
        }
    }
}

/// A drag across a track moves the view, as dragging the reads does, wherever
/// on the stack it starts; a press that does not move is still a click, and
/// so is one that wanders a point or two, as a hand on a trackpad does.
@MainActor
final class DragPan {
    var onPan: ((Int) -> Void)?
    private var last: NSPoint?
    private var moved = false
    private var sideways = SidewaysScroll()

    func press(at point: NSPoint) {
        last = point
        moved = false
    }

    func drag(to point: NSPoint, locus: Locus, in view: NSView) {
        guard let last, moved || abs(point.x - last.x) > 3 else { return }
        moved = true
        let basesPerPoint = Scale(locus: locus, in: view).basesPerPoint
        let shift = Int(Double(last.x - point.x) * basesPerPoint)
        guard shift != 0 else { return }
        // On by the bases panned rather than to the pointer, so the part of a
        // base left over counts towards the next step; dropped, the view fell
        // further behind the hand at every step when zoomed in to the bases.
        self.last = NSPoint(x: last.x - CGFloat(Double(shift) / basesPerPoint), y: point.y)
        onPan?(shift)
    }

    /// Whether the press was a click, with no drag.
    func release() -> Bool {
        defer { last = nil }
        return !moved
    }

    /// A sideways swipe or wheel moves the view as a drag does. False for a
    /// scroll up or down, which is the view's own.
    func scroll(_ event: NSEvent, locus: Locus, in view: NSView) -> Bool {
        guard let shift = sideways.bases(for: event, basesPerPoint: Scale(locus: locus, in: view).basesPerPoint)
        else { return false }
        if shift != 0 { onPan?(shift) }
        return true
    }
}

/// A scroll on a track as the bases it pans the view by, or nil for one up or
/// down. A swipe keeps the way it set off in until it has coasted to a stop,
/// as a scroll view keeps it, so one mostly sideways never zooms or scrolls
/// the rows on an event that goes a little more up than across.
struct SidewaysScroll {
    private var isSideways: Bool?
    /// The part of a base the last events moved, kept for the next: zoomed in
    /// to the bases, a slow swipe moves less than one an event, and dropped
    /// at every event, it did not move the view at all.
    private var carried = 0.0

    /// What a scroll view moves for a line of a wheel, which counts in lines
    /// where a trackpad counts in points.
    static let pointsPerLine = 10.0

    mutating func bases(for event: NSEvent, basesPerPoint: Double) -> Int? {
        let across = event.scrollingDeltaX, up = event.scrollingDeltaY
        if event.phase == .began { carried = 0 }
        // A wheel's events have no phase, and each goes its own way.
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) || isSideways == nil {
            isSideways = across == 0 && up == 0 ? nil : abs(across) > abs(up)
        }
        guard isSideways == true else { return nil }
        let points = Double(across) * (event.hasPreciseScrollingDeltas ? 1 : Self.pointsPerLine)
        let bases = carried - points * basesPerPoint
        carried = bases - bases.rounded(.towardZero)
        return Int(bases)
    }
}

/// A pinch, or a trackpad's zoom by scrolling, from where it began: the base
/// under the pointer then, to the part of a base, where the pointer was across
/// the view, and the width come to so far. Each step is worked out from these,
/// not from the last step's whole bases: rounding every step down slid the
/// view off the pointer a base at a time, and a slow pinch near 40 bases
/// stalled where each step rounded back to the width it had.
struct ZoomGesture {
    let contig: String
    let anchor: Double
    let fraction: Double
    private(set) var length: Double

    init(locus: Locus, anchor: Double, fraction: Double) {
        contig = locus.contig
        self.anchor = anchor
        self.fraction = fraction
        length = Double(locus.length)
    }

    /// The view for the next step: whole bases, and how far into its first
    /// base it starts, so the anchor lands exactly where the pointer is.
    mutating func step(by factor: Double) -> (locus: Locus, shift: Double) {
        length = max(40, length * factor)
        let bases = Int(length.rounded())
        let start = anchor - fraction * Double(bases)
        let whole = start.rounded(.down)
        return (Locus(contig: contig, start: Int(whole), end: Int(whole) + bases), start - whole)
    }
}

/// With REX_DEBUG_GESTURES set, each pinch and scroll the reads get, to
/// standard error, with whether REX is in front: whether macOS hands REX a
/// gesture at all when another app is.
enum GestureLog {
    static let on = ProcessInfo.processInfo.environment["REX_DEBUG_GESTURES"] != nil

    @MainActor static func note(_ event: NSEvent, in view: NSView, _ what: String) {
        guard on else { return }
        let line = String(format: "%.3f %@ phase %lu momentum %lu, REX %@, window %@: %@\n", event.timestamp,
                          event.type == .magnify ? "pinch" : "scroll", event.phase.rawValue, event.momentumPhase.rawValue,
                          NSApp.isActive ? "in front" : "behind", view.window?.isKeyWindow == true ? "key" : "not key", what)
        FileHandle.standardError.write(Data(line.utf8))
    }

    @MainActor static func note(_ what: String) {
        guard on else { return }
        FileHandle.standardError.write(Data("\(ProcessInfo.processInfo.systemUptime) \(what)\n".utf8))
    }
}

/// Pinches over REX's reads while another app is in front. macOS sends a
/// pinch only to the app in front, where it sends a scroll to the window
/// under the pointer, so behind another app the reads never zoomed. REX
/// watches for pinches, and nothing else: no keys, no clicks, no scrolls,
/// and acts only on one over its own reads.
@MainActor
enum PinchesBehind {
    private static var watch: Any?

    static func start() {
        guard watch == nil else { return }
        watch = NSEvent.addGlobalMonitorForEvents(matching: .magnify) { event in
            let screen = NSEvent.mouseLocation
            let magnification = event.magnification, phase = event.phase, time = event.timestamp
            MainActor.assumeIsolated { pinch(magnification, phase: phase, time: time, at: screen) }
        }
    }

    private static func pinch(_ magnification: CGFloat, phase: NSEvent.Phase, time: TimeInterval, at screen: NSPoint) {
        guard !NSApp.isActive else { return }
        for window in NSApp.windows where window.isVisible && window.frame.contains(screen) {
            let location = window.convertPoint(fromScreen: screen)
            guard let reads = window.contentView?.hitTest(location) as? AlignmentView else { continue }
            GestureLog.note(String(format: "pinch while behind, phase %lu, magnification %.4f", phase.rawValue, magnification))
            reads.pinch(magnification, phase: phase, at: location, time: time)
            return
        }
    }
}

/// How far into its first base a view starts, where a pinch has left it part
/// way in: a view starts on a whole base, and rounding to one at each step of
/// a pinch shook what was under the fingers by up to half a base. By the
/// view's locus, as the insertion columns are, so anywhere else starts on its
/// base again, and every track of the view takes the same.
@MainActor
enum ViewShift {
    private static var shifts: [(locus: Locus, shift: Double)] = []
    private static let views = NSHashTable<NSView>.weakObjects()

    static func set(_ shift: Double, for locus: Locus) {
        let shift = shift > 1e-9 && shift < 1 ? shift : 0
        guard self.shift(for: locus) != shift else { return }
        shifts.removeAll { $0.locus == locus }
        if shift > 0 { shifts.append((locus, shift)) }
        // Both halves of a split, and the one before each.
        if shifts.count > 4 { shifts.removeFirst(shifts.count - 4) }
        for view in views.allObjects { view.needsDisplay = true }
    }

    static func shift(for locus: Locus) -> Double {
        shifts.last { $0.locus == locus }?.shift ?? 0
    }

    static func shift(for locus: Locus, in view: NSView) -> Double {
        views.add(view)
        return shift(for: locus)
    }
}

extension Scale {
    /// A locus across the full width of a view, at that view's backing scale.
    @MainActor init(locus: Locus, in view: NSView) {
        self.init(locus: locus, width: view.bounds.width, backingScale: view.pixelScale,
                  columns: InsertionColumns.columns(for: locus, in: view), shift: ViewShift.shift(for: locus, in: view))
    }
}

struct Scale {
    let locus: Locus
    let width: CGFloat
    /// Points per backing pixel. 1 on a Retina display, 0 on a 1x one.
    var backingScale: CGFloat = 2
    let columns: [InsertionColumn]
    private let widthBefore: [Int]
    let basesPerPoint: Double
    /// How far into its first base the view starts, after a pinch.
    let shift: Double

    init(locus: Locus, width: CGFloat, backingScale: CGFloat = 2, columns: [InsertionColumn] = [], shift: Double = 0) {
        self.locus = locus
        self.width = width
        self.backingScale = backingScale
        self.shift = shift
        self.columns = columns.filter { $0.position > locus.start && $0.position < locus.end && $0.width > 0 }
            .sorted { $0.position < $1.position }
        var sums = [0]
        for column in self.columns { sums.append(sums[sums.count - 1] + column.width) }
        widthBefore = sums
        basesPerPoint = Double(locus.length + sums[sums.count - 1]) / Double(max(1, width))
    }

    func x(_ position: Int) -> CGFloat {
        guard !columns.isEmpty else { return CGFloat((Double(position - locus.start) - shift) / basesPerPoint) }
        return CGFloat((Double(position - locus.start + widthBefore[columnsUpTo(position)]) - shift) / basesPerPoint)
    }

    func right(_ position: Int) -> CGFloat {
        guard !columns.isEmpty else { return x(position + 1) }
        return CGFloat((Double(position + 1 - locus.start + widthBefore[columnsUpTo(position)]) - shift) / basesPerPoint)
    }

    func column(at x: CGFloat) -> InsertionColumn? {
        // Compare in screen coordinates to preserve the exact edge at fractional scales.
        var low = 0, high = columns.count
        while low < high {
            let mid = (low + high) / 2
            let end = Double(columns[mid].position - locus.start + widthBefore[mid + 1])
            if (end - shift) / basesPerPoint <= x { low = mid + 1 } else { high = mid }
        }
        guard low < columns.count, right(columns[low].position - 1) <= x else { return nil }
        return columns[low]
    }

    private func columnsUpTo(_ position: Int) -> Int {
        var low = 0, high = columns.count
        while low < high {
            let middle = (low + high) / 2
            if columns[middle].position <= position { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func unexpanded(_ expanded: Double) -> Double {
        guard !columns.isEmpty else { return expanded }
        var low = 0, high = columns.count
        while low < high {
            let mid = (low + high) / 2
            let end = Double(columns[mid].position - locus.start + widthBefore[mid + 1])
            if end <= expanded { low = mid + 1 } else { high = mid }
        }
        let position = expanded - Double(widthBefore[low])
        return low == columns.count ? position : min(position, Double(columns[low].position - locus.start))
    }

    /// Snaps a coordinate to the pixel grid.
    ///
    /// Core Graphics antialiases anything landing between pixels. On a Retina
    /// panel that is invisible; on a 1x display it reads as blur, which is what
    /// makes read edges and base cells look soft on an ultrawide.
    func snap(_ value: CGFloat) -> CGFloat {
        (value * backingScale).rounded() / backingScale
    }

    /// A rectangle with both edges on the pixel grid and a minimum visible width.
    func pixelRect(from: CGFloat, to: CGFloat, y: CGFloat, height: CGFloat) -> NSRect {
        let left = snap(from)
        let right = max(snap(to), left + 1 / backingScale)
        return NSRect(x: left, y: snap(y), width: right - left, height: snap(height))
    }

    func position(_ x: CGFloat) -> Int {
        locus.start + Int(unexpanded(Double(x) * basesPerPoint + shift))
    }

    /// The base under `x`, to the part of a base.
    func exactPosition(_ x: CGFloat) -> Double {
        Double(locus.start) + unexpanded(Double(x) * basesPerPoint + shift)
    }

    static let lettersFrom = 6.0

    var showsLetters: Bool { 1 / basesPerPoint >= Self.lettersFrom }

    /// The edge between bases nearest `x`, as the base after it, 0-based.
    func edge(nearest x: CGFloat) -> Int {
        locus.start + Int(unexpanded(Double(x) * basesPerPoint + shift).rounded())
    }

    /// The middle of a base, where a line marking it is drawn.
    func centre(of position: Int) -> CGFloat {
        x(position) + CGFloat(0.5 / basesPerPoint)
    }

    /// The pinned base whose line is near `x`: on the base, or within a
    /// generous few points of it, so a right click need not be exact.
    func marker(near x: CGFloat, in markers: [Int]) -> Int? {
        let reach = max(8, CGFloat(0.5 / basesPerPoint) + 2)
        func distance(_ position: Int) -> CGFloat { abs(centre(of: position) - x) }
        guard let nearest = markers.min(by: { distance($0) < distance($1) }), distance(nearest) <= reach else { return nil }
        return nearest
    }
}

// MARK: - Ruler

final class RulerView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var locus = Locus(contig: "chr1", start: 0, end: 1000) { didSet { needsDisplay = true } }
    var markers: [Int] = [] { didSet { if markers != oldValue { needsDisplay = true } } }

    /// Where a 1-based position sits on the ruler, in this view's coordinates.
    /// Used only by the tour, to point at a range before zooming to it.
    func tourPoint(forPosition position: Int) -> NSPoint {
        let scale = Scale(locus: locus, in: self)
        return NSPoint(x: scale.x(position - 1), y: bounds.midY)
    }
    /// Dragging across the ruler zooms to what was crossed, as in IGV. It
    /// lives here rather than on the pileup so dragging a read still pans.
    var onZoomToRange: ((Int, Int) -> Void)?
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?

    private var dragFrom: CGFloat?
    private var dragTo: CGFloat?

    override var isFlipped: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        dragFrom = x
        dragTo = dragFrom
        needsDisplay = true
    }

    /// A line pinned or taken away, as on the reads and every track.
    override func menu(for event: NSEvent) -> NSMenu? {
        let x = convert(event.locationInWindow, from: nil).x
        guard let line = lineItem(at: x, on: locus, markers: markers, pin: onPinMarker, remove: onRemoveMarker) else {
            return nil
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(line)
        return menu
    }

    override func mouseDragged(with event: NSEvent) {
        dragTo = convert(event.locationInWindow, from: nil).x
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragFrom = nil; dragTo = nil; needsDisplay = true }
        guard let from = dragFrom, let to = dragTo, abs(to - from) > 3 else { return }
        let scale = Scale(locus: locus, in: self)
        let a = scale.position(min(from, to))
        let b = scale.position(max(from, to))
        guard b > a else { return }
        onZoomToRange?(a, b)
    }

    override func draw(_ dirtyRect: NSRect) {
        FrameRate.shared.drew()
        defer { drawMarkers(markers, on: locus, labelled: true) }
        Theme.panelBackground.setFill()
        bounds.fill()

        if let from = dragFrom, let to = dragTo, abs(to - from) > 1 {
            Theme.selection.withAlphaComponent(0.22).setFill()
            NSRect(x: min(from, to), y: 0,
                   width: abs(to - from), height: bounds.height).fill()
        }

        let scale = Scale(locus: locus, in: self)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.monospacedDigits(10, .regular),
            .foregroundColor: Theme.dimText,
        ]
        let widest = (Coordinates.format(locus.end) as NSString).size(withAttributes: attributes).width
        let step = tickStep(for: locus.length, labelWidth: widest)

        var tick = (locus.start / step) * step
        while tick <= locus.end {
            let x = scale.x(tick)
            if x >= 0 && x <= bounds.width {
                Theme.gridLine.setFill()
                NSRect(x: scale.snap(x), y: bounds.height - 6, width: 1, height: 6).fill()
                let label = Coordinates.format(tick) as NSString
                let size = label.size(withAttributes: attributes)
                if x + size.width + 4 < bounds.width {
                    label.draw(at: NSPoint(x: x + 3, y: 3), withAttributes: attributes)
                }
            }
            tick += step
        }

        // The centre base, under the row above that names it, between two
        // short lines at the foot, as a pinned base is boxed, or one where
        // bases are too narrow to box.
        Theme.chipEdge.setFill()
        let left = scale.x(locus.centre), right = scale.right(locus.centre)
        if right - left >= 4 {
            NSRect(x: scale.snap(left), y: bounds.height - 8, width: 1, height: 8).fill()
            NSRect(x: scale.snap(right) - 1, y: bounds.height - 8, width: 1, height: 8).fill()
        } else {
            NSRect(x: scale.snap(scale.centre(of: locus.centre)), y: bounds.height - 8, width: 1, height: 8).fill()
        }
    }

    /// About eight ticks across the view, and fewer where their labels
    /// would run into each other, as they did across half a split.
    private func tickStep(for span: Int, labelWidth: CGFloat) -> Int {
        let apart = bounds.width > 0 ? Int(ceil((labelWidth + 12) / bounds.width * CGFloat(span))) : 1
        let target = max(1, span / 8, apart)
        let magnitude = pow(10.0, floor(log10(Double(target))))
        for multiple in [1.0, 2.0, 5.0, 10.0] where Double(target) <= magnitude * multiple {
            return max(1, Int(magnitude * multiple))
        }
        return max(1, Int(magnitude * 10))
    }

}

// MARK: - Coverage

final class CoverageView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    let panning = DragPan()

    override func mouseDown(with event: NSEvent) {
        hideCounts()
        panning.press(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseDragged(with event: NSEvent) {
        guard let locus = viewLocus ?? window_?.locus else { return }
        panning.drag(to: convert(event.locationInWindow, from: nil), locus: locus, in: self)
    }
    override func mouseUp(with event: NSEvent) {
        guard panning.release(), let site = insertionMark(at: convert(event.locationInWindow, from: nil)) else { return }
        onToggleInsertion?(site)
    }

    /// A mark clicked, by the site it is over.
    var onToggleInsertion: ((Int) -> Void)?
    /// Where reads insert enough for a dark mark, not a faint one: the
    /// cut-off set under Insertions.
    var insertionCutoff = InsertionCutoff() { didSet { if insertionCutoff != oldValue { needsDisplay = true } } }
    /// The sites where reads insert, found once for each window, view and
    /// cut-off, and those of them where enough reads insert for Expand
    /// insertions to open them.
    private var insertionSites: (serial: Int, shown: Locus, cutoff: InsertionCutoff, all: [Int], recurring: Set<Int>)?

    /// A mark's height.
    nonisolated static let markHeight: CGFloat = 5
    /// A track shorter than this keeps all of its height for the bars, and
    /// has no marks.
    nonisolated static let shortestWithMarks: CGFloat = 32

    /// What the edge between tracks takes of the foot of the track for a
    /// press that resizes them: half of its 10 points, at the interface size.
    nonisolated static func edgeClearance(_ uiScale: CGFloat) -> CGFloat { (5 * uiScale).rounded(.up) }

    /// The strip along the foot of the track that holds the insertion marks:
    /// the edge's clearance, a mark, a point apart and the line the bars
    /// stand on. Only while the view is narrow enough for marks and the
    /// track tall enough to spare it; set by the view, not by whether a site
    /// is in it, so panning never moves the bars.
    nonisolated static func markStrip(trackHeight: CGFloat, span: Int, uiScale: CGFloat) -> CGFloat {
        guard span <= BrowserModel.insertionSpanLimit, trackHeight >= shortestWithMarks else { return 0 }
        return edgeClearance(uiScale) + markHeight + 2
    }

    private func markStrip(over shown: Locus) -> CGFloat {
        Self.markStrip(trackHeight: bounds.height, span: shown.length, uiScale: Theme.uiScale)
    }

    /// A dark purple mark over each site where enough reads insert, and over
    /// any column open, as wide as the column; a fainter one over every other
    /// site, so a lone read's insertion opens from here too. A click on one
    /// opens or closes it. They sit in a strip of their own along the foot of
    /// the track, under the line the bars stand on: drawn over the bars, 7
    /// points up, they hung at whatever height the bars reached there.
    private func insertionMarks(in shown: Locus, of data: AlignmentWindow) -> [(site: Int, rect: NSRect, faint: Bool)] {
        guard markStrip(over: shown) > 0 else { return [] }
        if insertionSites?.serial != data.serial || insertionSites?.shown != shown
            || insertionSites?.cutoff != insertionCutoff {
            let sites = data.insertionCounts(in: shown)
            let share = Double(insertionCutoff.percent) / 100
            let recurring = sites.filter {
                AlignmentWindow.recurs(reads: $0.reads, depth: $0.depth, minimumReads: insertionCutoff.reads, share: share)
            }
            insertionSites = (data.serial, shown, insertionCutoff, sites.map(\.position), Set(recurring.map(\.position)))
        }
        let scale = Scale(locus: shown, in: self)
        let height = Self.markHeight, top = bounds.height - Self.edgeClearance(Theme.uiScale) - height
        let open = Set(scale.columns.map(\.position))
        let sites = Set(insertionSites?.all ?? []).union(open)
        return sites.sorted().map { site in
            guard open.contains(site) else {
                let faint = !(insertionSites?.recurring.contains(site) ?? false)
                return (site, NSRect(x: scale.x(site) - 4.5, y: top, width: 9, height: height), faint)
            }
            let left = scale.right(site - 1)
            return (site, NSRect(x: left, y: top, width: max(4, scale.x(site) - left), height: height), false)
        }
    }

    /// The middle of the mark over the insertion after a 1-based position.
    func tourPoint(forInsertionAfter position: Int) -> NSPoint? {
        guard let data = window_, let shown = viewLocus ?? window_?.locus else { return nil }
        return insertionMarks(in: shown, of: data).first { $0.site == position }.map { NSPoint(x: $0.rect.midX, y: $0.rect.midY) }
    }

    private func insertionMark(at point: NSPoint) -> Int? {
        guard let data = window_, let shown = viewLocus ?? window_?.locus else { return nil }
        return Self.insertionMark(at: point, among: insertionMarks(in: shown, of: data))
    }

    /// The site a click at a point is for: the dark mark it is on, drawn as
    /// that is over the faint ones, or else the mark nearest it within a few
    /// points. By nearest alone, the ends of an open column's long mark went
    /// to the faint mark of a site beside it.
    nonisolated static func insertionMark(at point: NSPoint,
                                          among marks: [(site: Int, rect: NSRect, faint: Bool)]) -> Int? {
        let near = marks.filter { $0.rect.insetBy(dx: -3, dy: -4).contains(point) }
        let on = near.filter { !$0.faint && $0.rect.insetBy(dx: 0, dy: -4).contains(point) }
        return (on.isEmpty ? near : on).min { abs($0.rect.midX - point.x) < abs($1.rect.midX - point.x) }?.site
    }

    override func scrollWheel(with event: NSEvent) {
        hideCounts()
        guard let locus = viewLocus ?? window_?.locus, panning.scroll(event, locus: locus, in: self) else {
            return super.scrollWheel(with: event)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { hideCounts() }
        super.viewWillMove(toWindow: newWindow)
    }

    var showsCursorLine = true
    var showsCounts = true { didSet { if !showsCounts { hideCounts() } } }
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingArea = trackHover(replacing: trackingArea)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let locus = viewLocus ?? window_?.locus else { return }
        let scale = Scale(locus: locus, in: self), x = convert(event.locationInWindow, from: nil).x
        let position = scale.position(x)
        PointedBase.set(locus.contig, position, in: self)
        if showsCounts { showCounts(at: position, beside: x) }
        guard showsCursorLine else { return }
        HoverEdge.set((locus.contig, position, scale.column(at: x) != nil))
    }

    override func mouseExited(with event: NSEvent) {
        HoverEdge.set(nil)
        PointedBase.left(self)
        hideCounts()
    }

    /// The counts at the base under the pointer, in a card under the track.
    private func showCounts(at position: Int, beside x: CGFloat) {
        guard let data = window_, let shown = viewLocus ?? window_?.locus,
              data.coverage.indices.contains(position - data.locus.start) else { return hideCounts() }
        let lines: [(label: String, value: String)]
        if let counts = data.baseCounts(at: position) {
            let base = reference.flatMap { bases in
                bases.indices.contains(position - shown.start) ? bases[position - shown.start] & 0xDF : nil
            }
            lines = CoveragePanel.rows(counts, reference: base).map { ($0.label, $0.value) }
        } else {
            lines = [("Depth", "\(data.coverage[position - data.locus.start])")]
        }
        CoverageCard.show("\(shown.contig):\(Coordinates.format(position))", lines, beside: x, under: self)
    }

    private func hideCounts() {
        CoverageCard.hide()
    }

    var ghost: BrowserModel.GhostAlignment? { didSet {
        if ghost != oldValue { needsDisplay = true }
    } }
    var window_: AlignmentWindow? { didSet { needsDisplay = true } }
    var viewLocus: Locus? { didSet { if viewLocus != oldValue { needsDisplay = true } } }
    var reference: [UInt8]? { didSet { if reference != oldValue { needsDisplay = true } } }
    var markers: [Int] = [] { didSet { if markers != oldValue { needsDisplay = true } } }
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?

    /// The share of a column's calls' quality another base must have for it
    /// to take its bases' colours, set under Display.
    var alleleShare = 0.2 { didSet { if alleleShare != oldValue { needsDisplay = true } } }

    /// Of the bases given, the one whose calls differ most from the reference,
    /// where at least `alleleShare` of their quality is another base's: as
    /// IGV colours a column, weighing each call by its quality.
    private func allele(in positions: Range<Int>, of data: AlignmentWindow, shown: Locus)
        -> (counts: [Int], own: Int)? {
        guard let alleles = data.alleles, let reference else { return nil }
        var best: (position: Int, share: Double)?
        for position in positions {
            let at = position - shown.start
            guard reference.indices.contains(at),
                  let share = alleles.otherQualityShare(at: position, reference: reference[at]),
                  share >= alleleShare, share > (best?.share ?? 0) else { continue }
            best = (position, share)
        }
        guard let best, let counts = alleles.counts(at: best.position),
              let own = AlleleCounts.bases.firstIndex(of: reference[best.position - shown.start] & 0xDF) else { return nil }
        return (counts, own)
    }

    /// A column split by its calls, the reference's at the foot in the
    /// track's grey and the others above it in their bases' colours.
    private func drawAllele(_ allele: (counts: [Int], own: Int), from left: CGFloat, to right: CGFloat, height: CGFloat,
                            foot: CGFloat) {
        let total = CGFloat(allele.counts.reduce(0, +))
        guard total > 0, height > 0 else { return }
        var top = foot
        for kind in [allele.own] + (0..<4).filter({ $0 != allele.own }) where allele.counts[kind] > 0 {
            let piece = height * CGFloat(allele.counts[kind]) / total
            (kind == allele.own ? Theme.coverage : Theme.base(AlleleCounts.bases[kind])).setFill()
            NSRect(x: left, y: top - piece, width: max(1, right - left), height: piece).fill()
            top -= piece
        }
    }

    /// The depths lines mark across the track: the tallest column in view,
    /// which the bars are scaled to, at the top, and below it round depths,
    /// 1, 2 or 5 times a power of ten, the least that keeps them `apart`
    /// points from each other and from the top. None with no reads in view.
    nonisolated static func referenceDepths(peak: Int, height: CGFloat, apart: CGFloat) -> [Int] {
        guard peak > 0, height > 0, apart > 0 else { return [] }
        let perDepth = height / CGFloat(peak)
        var magnitude = 1
        while true {
            for multiple in [1, 2, 5] where CGFloat(multiple * magnitude) * perDepth >= apart {
                let step = multiple * magnitude
                return stride(from: step, to: peak, by: step).filter { CGFloat(peak - $0) * perDepth >= apart } + [peak]
            }
            magnitude *= 10
        }
    }

    /// A dashed line across the track at the tallest column in view and at
    /// each round depth below it that fits, each named at its left, so a
    /// column's height reads as a depth: the bars scale to the tallest
    /// column, which only the gutter named, and for the left half alone.
    private func drawDepthLines(peak: Int, usable: CGFloat, foot: CGFloat? = nil, about: Bool = false) {
        let foot = foot ?? bounds.height
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.monospacedDigits(9), .foregroundColor: Theme.dimText,
        ]
        let textHeight = ("0" as NSString).size(withAttributes: attributes).height
        // Labels a point apart, and four lines at most below the top on a tall track.
        let depths = Self.referenceDepths(peak: peak, height: usable, apart: max(textHeight + 3, usable / 4))
        // On the top row of a column of just that depth.
        let rows = depths.map { foot - (usable * CGFloat($0) / CGFloat(peak)).rounded() }
        let dashes = NSBezierPath()
        for y in rows {
            dashes.move(to: NSPoint(x: 0, y: y + 0.5))
            dashes.line(to: NSPoint(x: bounds.width, y: y + 0.5))
        }
        dashes.lineWidth = 1
        dashes.setLineDash([3, 3], count: 2, phase: 0)
        Theme.dimText.withAlphaComponent(0.5).setStroke()
        dashes.stroke()
        for (depth, y) in zip(depths, rows) {
            let label = "\(about ? "≈" : "")\(Coordinates.grouped(depth))×" as NSString
            let size = label.size(withAttributes: attributes)
            // Centred on its line, and kept inside the track.
            let plate = NSRect(x: 2, y: min(max(0, y - size.height / 2 - 0.5), foot - size.height - 2),
                               width: size.width + 6, height: size.height + 2)
            Theme.background.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: plate, xRadius: 3, yRadius: 3).fill()
            label.draw(at: NSPoint(x: plate.minX + 3, y: plate.minY + 1), withAttributes: attributes)
        }
    }

    /// The depth at the base under the pointer, and a line there, as the
    /// reads' menu has one; the track had no menu at all.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let data = window_ else { return nil }
        let shown = viewLocus ?? data.locus
        let menu = NSMenu()
        menu.autoenablesItems = false
        let position = Scale(locus: shown, in: self).position(point.x)
        let offset = position - data.locus.start
        if data.coverage.indices.contains(offset) {
            let place = "\(shown.contig):\(Coordinates.grouped(position + 1))"
            let depth = Int(data.coverage[offset])
            menu.addItem(ActionItem("Copy Depth at \(place)", tip: "\(depth)× there, as the track counts it") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(place)\t\(depth)", forType: .string)
            })
            menu.addItem(.separator())
        }
        if let line = lineItem(at: point.x, on: shown, markers: markers, pin: onPinMarker, remove: onRemoveMarker) {
            menu.addItem(line)
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// Depth over a view too wide for reads, estimated from the index.
    var estimate: DepthEstimate? { didSet { if estimate != oldValue { needsDisplay = true } } }

    /// The estimate drawn as the counted depth is, a bar a point at the
    /// deepest bin under it, paler, its lines marked as about, and said to be
    /// estimated, as it counts duplicates and cannot tell an exact depth.
    private func drawEstimate(_ estimate: DepthEstimate, over shown: Locus) {
        guard estimate.contig == shown.contig else { return }
        let peak = Int(estimate.peak(in: shown).rounded(.up))
        guard peak > 0 else { return }
        let scale = Scale(locus: shown, in: self)
        let usable = bounds.height - 4
        let path = NSBezierPath()
        var x: CGFloat = 0
        while x < bounds.width {
            let from = scale.position(x), to = max(from + 1, scale.position(x + 1))
            var deepest = 0.0
            var position = from
            while position < to {
                deepest = max(deepest, estimate.depth(at: position) ?? 0)
                position = (position / DepthEstimate.binSize + 1) * DepthEstimate.binSize
            }
            let height = (usable * CGFloat(deepest) / CGFloat(peak)).rounded()
            if height > 0 { path.appendRect(NSRect(x: x, y: bounds.height - height, width: 1, height: height)) }
            x += 1
        }
        Theme.coverage.withAlphaComponent(0.7).setFill()
        path.fill()
        drawDepthLines(peak: peak, usable: usable, about: true)
        let attributes: [NSAttributedString.Key: Any] = [.font: Fonts.system(9), .foregroundColor: Theme.dimText]
        let note = "estimated from the index" as NSString
        let size = note.size(withAttributes: attributes)
        let plate = NSRect(x: bounds.width - size.width - 10, y: 0, width: size.width + 6, height: size.height + 2)
        Theme.background.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 3, yRadius: 3).fill()
        note.draw(at: NSPoint(x: plate.minX + 3, y: plate.minY + 1), withAttributes: attributes)
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        defer { if let shown = viewLocus ?? window_?.locus { drawMarkers(markers, on: shown) } }
        Theme.background.setFill()
        bounds.fill()
        guard let data = window_, !data.coverage.isEmpty else {
            if let estimate, let shown = viewLocus, shown.length > BrowserModel.readSpanLimit {
                drawEstimate(estimate, over: shown)
            }
            return
        }

        let shown = viewLocus ?? data.locus
        let scale = Scale(locus: shown, in: self)
        let highest = data.peakCoverage(in: shown)
        let peak = max(1, highest)
        let inset: CGFloat = 4
        // The bars stand on a line above the insertion marks' strip, if any.
        let strip = markStrip(over: shown)
        let foot = bounds.height - strip
        let usable = foot - inset

        Theme.coverage.setFill()
        let path = NSBezierPath()
        var alleles: [(allele: (counts: [Int], own: Int), left: CGFloat, right: CGFloat, height: CGFloat)] = []
        let pointsPerBase = 1.0 / scale.basesPerPoint

        // One bar per pixel column when zoomed out, one per base when zoomed in.
        if pointsPerBase < 1 {
            var x: CGFloat = 0
            while x < bounds.width {
                let from = scale.position(x) - data.locus.start
                let to = min(data.coverage.count, scale.position(x + 1) - data.locus.start)
                if from >= 0 && from < to {
                    let value = data.coverage[from..<to].max() ?? 0
                    let height = (usable * CGFloat(value) / CGFloat(peak)).rounded()
                    let positions = data.locus.start + from..<data.locus.start + to
                    if let allele = allele(in: positions, of: data, shown: shown) {
                        alleles.append((allele, x, x + 1, height))
                    } else {
                        path.appendRect(NSRect(x: x, y: foot - height, width: 1, height: height))
                    }
                }
                x += 1
            }
        } else {
            let first = max(0, shown.start - data.locus.start)
            let last = min(data.coverage.count, shown.end - data.locus.start)
            for offset in first..<max(first, last) {
                let height = usable * CGFloat(data.coverage[offset]) / CGFloat(peak)
                guard height > 0 else { continue }
                let position = data.locus.start + offset
                let rect = scale.pixelRect(from: scale.x(position), to: scale.right(position),
                                           y: foot - height.rounded(), height: height.rounded())
                if let allele = allele(in: position..<position + 1, of: data, shown: shown) {
                    alleles.append((allele, rect.minX, rect.maxX, rect.height))
                } else {
                    path.appendRect(rect)
                }
            }
        }
        path.fill()
        for column in alleles {
            drawAllele(column.allele, from: column.left, to: column.right, height: column.height, foot: foot)
        }
        if highest > 0 { drawDepthLines(peak: peak, usable: usable, foot: foot) }
        if strip > 0 {
            Theme.gridLine.setFill()
            NSRect(x: 0, y: foot, width: bounds.width, height: 1).fill()
        }
        let marks = insertionMarks(in: shown, of: data)
        if !marks.isEmpty {
            // The faint ones first, so a dark one beside one stays whole, and
            // each kind as one shape, so faint ones are no darker where they
            // overlap than one alone.
            for faint in [true, false] {
                let path = NSBezierPath()
                for mark in marks where mark.faint == faint { path.appendRoundedRect(mark.rect, xRadius: 1.5, yRadius: 1.5) }
                (faint ? Theme.insertion.withAlphaComponent(0.35)
                       : Theme.insertion.blended(withFraction: 0.35, of: .black) ?? Theme.insertion).setFill()
                path.fill()
            }
        }
    }
}

// MARK: - Alignments

/// What the reads' shapes are built from: rectangles, and triangles and
/// outlines point by point.
protocol PathPieces {
    func appendRect(_ rect: NSRect)
    func move(to point: NSPoint)
    func line(to point: NSPoint)
    func close()
}

extension NSBezierPath: PathPieces {}

/// The shapes for one fill or stroke of the reads, gathered as a Core
/// Graphics path and filled or stroked as NSBezierPath does it.
///
/// Gathered in an NSBezierPath itself, each point added cost more than the
/// one before once the path held many pieces, so a pile of 50,000 reads took
/// seconds to draw, all on the main thread; and turning a finished Core
/// Graphics path into one adds them the same slow way. Built this way the
/// path holds the same pieces in the same order and is drawn with the rule
/// and line settings NSBezierPath draws with, so every pixel is the one it
/// drew before. `legacy` builds in an NSBezierPath as before, for a check to
/// hold the two to each other.
final class ReadPath: PathPieces {
    nonisolated(unsafe) static var legacy = false

    private let built = CGMutablePath()
    private let old: NSBezierPath? = ReadPath.legacy ? NSBezierPath() : nil

    var isEmpty: Bool { old?.isEmpty ?? built.isEmpty }

    func appendRect(_ rect: NSRect) {
        if let old { old.appendRect(rect) } else { built.addRect(rect) }
    }

    func move(to point: NSPoint) {
        if let old { old.move(to: point) } else { built.move(to: point) }
    }

    func line(to point: NSPoint) {
        if let old { old.line(to: point) } else { built.addLine(to: point) }
    }

    func close() {
        if let old { old.close() } else { built.closeSubpath() }
    }

    /// Filled by the non-zero winding rule, NSBezierPath's own.
    func fill() {
        guard !isEmpty else { return }
        if let old { old.fill(); return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.beginPath()
        context.addPath(built)
        context.drawPath(using: .fill)
    }

    func texture(_ texture: ReadTexture) {
        guard texture != .none, !isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        // Use the same Core Graphics clipping operation for textures in both
        // drawing paths; AppKit's addClip rasterises fractional edges differently.
        let clip: CGPath
        if let old {
            let converted = CGMutablePath()
            var points = [NSPoint](repeating: .zero, count: 3)
            for index in 0..<old.elementCount {
                switch old.element(at: index, associatedPoints: &points) {
                case .moveTo: converted.move(to: points[0])
                case .lineTo: converted.addLine(to: points[0])
                case .closePath: converted.closeSubpath()
                default: assertionFailure("Read paths contain only straight segments")
                }
            }
            clip = converted
        } else { clip = built }
        context.beginPath()
        context.addPath(clip)
        context.clip()
        // Tiles, not strokes: a tile's pixels land where they do in every
        // band, where a diagonal stroked from a band's own edge would not.
        ReadTextureTiles.fill(texture, in: context)
    }

    /// Stroked with NSBezierPath's line settings: butt caps, mitred joins,
    /// a miter limit of 10.
    func stroke(lineWidth: CGFloat, dash: [CGFloat] = []) {
        guard !isEmpty else { return }
        if let old {
            old.lineWidth = lineWidth
            if !dash.isEmpty { old.setLineDash(dash, count: dash.count, phase: 0) }
            old.stroke()
            return
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setLineWidth(lineWidth)
        context.setLineCap(.butt)
        context.setLineJoin(.miter)
        context.setMiterLimit(10)
        context.setLineDash(phase: 0, lengths: dash)
        context.beginPath()
        context.addPath(built)
        context.drawPath(using: .stroke)
        context.restoreGState()
    }
}

final class AlignmentView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var ghost: BrowserModel.GhostAlignment? { didSet {
        if ghost != oldValue { invalidatePicture(content: true); invalidateHeight() }
    } }
    // SwiftUI hands every value over again on each update, so a picture is
    // only thrown away for one that differs.
    var window_: AlignmentWindow? { didSet {
        if window_?.serial != oldValue?.serial {
            invalidatePicture(content: true)
            // The read picked from is an index into the window it was in.
            if picking != nil { picking = nil }
        }
        invalidateHeight()
    } }

    /// Where the first row starts. A ghost on screen takes a row of its own
    /// above the pile: drawn over row 0 it hid whatever real read was there,
    /// and a placement that is not in the file must never cover one that is.
    private var topInset: CGFloat {
        guard let ghost, let data = window_ else { return 6 }
        let shown = viewLocus ?? data.locus
        let start = ghost.position - 1
        guard ghost.contig == shown.contig, start + ghost.referenceSpan > shown.start,
              start < shown.end else { return 6 }
        return 6 + settings.rowHeight.points + 4
    }
    /// What is on screen. The window can hold a wider interval than this, so
    /// that panning does not have to refetch and repack.
    var viewLocus: Locus? { didSet {
        // The ghost's row comes and goes as the view moves past it.
        if viewLocus != oldValue { invalidatePicture(content: false); invalidateHeight() }
    } }
    var settings = ViewSettings() { didSet {
        if settings != oldValue { invalidatePicture(content: true); needsDisplay = true }
        if !settings.showsReadCard, oldValue.showsReadCard { hideCard() }
    } }
    var reference: [UInt8]? { didSet {
        if reference != oldValue { invalidatePicture(content: true); needsDisplay = true }
    } }
    var message: String? { didSet { if message != oldValue { needsDisplay = true } } }
    var isFetching = false { didSet { if isFetching != oldValue { needsDisplay = true } } }
    var onPan: ((Int) -> Void)?
    var onZoomTo: ((Locus, Double) -> Void)?
    var onStopReading: (() -> Void)?
    var onZoomEnded: (() -> Void)?
    var onInspect: ((Int, ReadPoint?) -> Void)?
    /// Hover's card for a read, its record read as a click reads it.
    var onCard: ((Int) async -> ReadCard.Content?)?
    var selectedRecord: AlignmentWindow.RecordKey? { didSet { if selectedRecord != oldValue { needsDisplay = true } } }
    var insertionColumns: [InsertionColumn] = [] {
        didSet { if insertionColumns != oldValue { invalidatePicture(content: true); needsDisplay = true } }
    }
    /// A read's insertion opened as wide as it is, at the site given, or with
    /// no width, that site closed.
    var onInsertion: ((Int, Int?) -> Void)?
    var selectedPoint: ReadPoint? { didSet { if selectedPoint != oldValue { needsDisplay = true } } }
    var onHoverSelected: ((ReadPoint) -> Void)?
    var onToggleSelection: ((Int) -> Void)?
    /// A command drag's sweep adds what it crosses, never takes it away.
    var onAddToSelection: ((Int) -> Void)?
    var markers: [Int] = [] { didSet { if markers != oldValue { needsDisplay = true } } }
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?
    /// Sort by the base at a position, a line pinned on it.
    var onSortByBase: ((Int) -> Void)?
    /// A record's mate, gone to, or with true opened beside.
    var onMate: ((Int, Bool) -> Void)?

    private var dragOrigin: NSPoint?
    private var dragMoved = false
    private var isSweeping = false
    private var sweepRect: NSRect?
    private var sideways = SidewaysScroll()
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Drawing in the background

    /// Moves on whenever anything the reads are drawn from changes, and
    /// `content` whenever anything but where the view sits does.
    private var pictureGeneration = 0
    private var contentGeneration = 0

    /// A picture of the reads drawn in the background, and what it was of.
    private struct Rendered {
        let image: CGImage
        let rect: NSRect
        let generation: Int
        let content: Int
        let shown: Locus
        let shift: Double
        let inset: CGFloat
        let scale: CGFloat
        let rowHeight: CGFloat
    }
    private var rendered: Rendered?
    /// The part-base start the picture was last drawn at.
    private var drawnShift = 0.0
    /// The one render on its way, by generation, and whether another is
    /// wanted after it.
    private var rendering: Int?
    private var renderAgain = false
    /// What that render is of, so one of no more use can be stopped.
    private var renderingJob: (content: Int, grown: Bool, stop: RenderStop)?
    /// A picture of the whole fetched window, as wide as it reaches, kept to
    /// stand in while a drag outruns the pictures being drawn; and the
    /// content it is on its way for.
    private var standIn: Rendered?
    private var standingIn: Int?
    private var standInStop: RenderStop?

    /// Whether the screen shows this view's own picture, whole: drawn in
    /// place, or a background picture of it covering what is on screen.
    var showsItsPicture: Bool {
        guard !needsDisplay else { return false }
        guard ReadsRenderer.enabled, let data = window_, data.count >= ReadsRenderer.backgroundFrom else { return true }
        guard let rendered else { return false }
        return rendered.generation == pictureGeneration && rendered.rect.contains(visibleRect)
    }

    private func invalidatePicture(content: Bool) {
        pictureGeneration += 1
        guard content else { return }
        contentGeneration += 1
        // A stand-in of other reads would be thrown away once drawn.
        standInStop?.stop()
        standInStop = nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { invalidatePicture(content: true) }
        super.setFrameSize(newSize)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        invalidatePicture(content: true)
        needsDisplay = true
    }

    /// What the reads are drawn from, as the view is now.
    func picture() -> ReadsPicture? {
        guard let data = window_, data.count > 0 else { return nil }
        let barHeight = max(2, settings.rowHeight.points - 3)
        var picture = ReadsPicture(data: data, shown: viewLocus ?? data.locus, settings: settings, reference: reference,
                                   ghost: ghost, width: bounds.width, backingScale: pixelScale, columns: insertionColumns,
                                   inset: topInset,
                                   letters: LetterMasks.cached(barHeight: barHeight, scale: pixelScale))
        picture.shift = ViewShift.shift(for: viewLocus ?? data.locus, in: self)
        if !insertionColumns.isEmpty {
            let scale = Scale(locus: viewLocus ?? data.locus, width: bounds.width, columns: insertionColumns)
            picture.insertionLetters = LetterMasks.cached(
                font: Theme.insertedLetterFont(across: CGFloat(1 / scale.basesPerPoint), height: barHeight),
                scale: pixelScale)
        }
        return picture
    }

    /// Draws the reads from a picture drawn in the background, when the
    /// window is big enough to take longer than a frame and this is the
    /// screen: true when it has, or when one is on its way and the old one,
    /// moved to where the view now sits, stands in for it meanwhile. False
    /// means draw in place, as a bitmap of the view, a print or a small
    /// window always is.
    private func drawRendered(_ picture: ReadsPicture, in dirtyRect: NSRect) -> Bool {
        guard ReadsRenderer.enabled, picture.data.count >= ReadsRenderer.backgroundFrom,
              NSGraphicsContext.current?.isDrawingToScreen == true,
              let context = NSGraphicsContext.current?.cgContext else { return false }
        if picture.shift != drawnShift {
            drawnShift = picture.shift
            invalidatePicture(content: false)
        }
        if let rendered, rendered.generation == pictureGeneration, rendered.rect.contains(dirtyRect),
           rendered.scale == pixelScale {
            show(rendered, offset: 0, in: context)
            return true
        }
        // Mid-pinch the last picture stretches with the fingers, and one is
        // drawn afresh once they stop: drawn at each step, each landing as
        // the next step had already moved on, it shook.
        if !isPinching || (standIn == nil && rendered == nil) { requestRender() }
        // Until its own picture lands, the last one stands in, put where its
        // reads now are: moved for a pan, stretched for a zoom, as PROD drew
        // its last reads where the view had gone until new ones came. Rows
        // laid out another way would put reads in the wrong rows, so then
        // nothing stands in.
        for stand in [standIn, rendered] {
            guard let stand, stand.scale == pixelScale, stand.inset == picture.inset,
                  stand.rowHeight == picture.settings.rowHeight.points,
                  stand.shown.contig == picture.shown.contig else { continue }
            let then = Double(picture.width) / Double(max(1, stand.shown.length))
            let now = Double(picture.width) / Double(max(1, picture.shown.length))
            let stretch = CGFloat(now / then)
            let offset = CGFloat((Double(stand.shown.start) + stand.shift - Double(picture.shown.start) - picture.shift) * now)
            var place = stand.rect
            place.origin.x = stand.rect.minX * stretch + offset
            place.size.width = stand.rect.width * stretch
            if stretch == 1 { place.origin.x = (place.minX * pixelScale).rounded() / pixelScale }
            show(stand, in: place, smooth: stretch != 1, context: context)
        }
        return true
    }

    /// Once what is on screen is drawn, the whole fetched window as wide as it
    /// reaches, up to three screens either side, at a lower priority: a drag
    /// then slides it in rather than leave the side it moves to blank.
    private func requestStandIn() {
        let content = contentGeneration
        guard standIn?.content != content, standingIn != content, let picture = picture() else { return }
        let scale = Scale(locus: picture.shown, in: self)
        let visible = renderRect()
        let left = max(scale.x(picture.data.locus.start), visible.minX - 3 * visible.width)
        let right = min(scale.x(picture.data.locus.end), visible.maxX + 3 * visible.width)
        func down(_ value: CGFloat) -> CGFloat { (value * pixelScale).rounded(.down) / pixelScale }
        func up(_ value: CGFloat) -> CGFloat { (value * pixelScale).rounded(.up) / pixelScale }
        let rect = NSRect(x: down(left), y: visible.minY, width: up(right) - down(left), height: visible.height)
        guard rect.width > visible.width + 1 else { return }
        standingIn = content
        let stop = RenderStop()
        standInStop = stop
        let job = RenderJob(picture: picture, rect: rect, scale: pixelScale,
                            space: window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                            background: Theme.background, content: content)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let image = ReadsRenderer.render(job.picture, rect: job.rect, scale: job.scale, space: job.space,
                                             background: job.background, threads: NativeThreads.background,
                                             stopped: { stop.isStopped })
            let done = RenderJob.Result(image: image)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.standInStop === stop { self.standInStop = nil }
                if self.standingIn == job.content { self.standingIn = nil }
                guard let image = done.image, job.content == self.contentGeneration else { return }
                self.standIn = Rendered(image: image, rect: job.rect, generation: -1, content: job.content,
                                        shown: job.picture.shown, shift: job.picture.shift, inset: job.picture.inset,
                                        scale: job.scale, rowHeight: job.picture.settings.rowHeight.points)
            }
        }
    }

    private func show(_ rendered: Rendered, offset: CGFloat, in context: CGContext) {
        show(rendered, in: rendered.rect.offsetBy(dx: offset, dy: 0), smooth: false, context: context)
    }

    private func show(_ rendered: Rendered, in place: NSRect, smooth: Bool, context: CGContext) {
        context.saveGState()
        context.interpolationQuality = smooth ? .medium : .none
        // The view is flipped and an image draws upright, so it is turned over first.
        context.translateBy(x: 0, y: place.maxY + place.minY)
        context.scaleBy(x: 1, y: -1)
        context.draw(rendered.image, in: place)
        context.restoreGState()
    }

    /// What a render covers: what is on screen first, with whole pixels at
    /// its edges, and once that is drawn, half a screen above and below as
    /// well, so a scroll finds it drawn.
    private func renderRect() -> NSRect {
        let visible = visibleRect
        let scale = pixelScale
        let onScreen = rendered?.generation != pictureGeneration
            || !(rendered?.rect.contains(visible) ?? false)
        let grown = onScreen ? visible : visible.insetBy(dx: 0, dy: -visible.height / 2).intersection(bounds)
        func down(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.down) / scale }
        func up(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.up) / scale }
        return NSRect(x: down(grown.minX), y: down(grown.minY),
                      width: up(grown.maxX) - down(grown.minX), height: up(grown.maxY) - down(grown.minY))
    }

    /// Draws the reads in the background as the view is now, unless that
    /// render is on its way already; one at a time, the latest wanted next.
    private func requestRender() {
        let generation = pictureGeneration
        if rendering == generation { return }
        if let running = renderingJob {
            // One of the same reads, moved, stands in once drawn, so it is let
            // finish; one of other reads, or of the margins of a view left
            // behind, would only hold this one up.
            guard running.content != contentGeneration || running.grown else { renderAgain = true; return }
            running.stop.stop()
            rendering = nil
            renderingJob = nil
        }
        guard let picture = picture() else { return }
        let rect = renderRect()
        guard !rect.isEmpty else { return }
        let stop = RenderStop()
        rendering = generation
        renderingJob = (contentGeneration, rect.height > visibleRect.height + 1, stop)
        Health.shared.drawingStarted()
        let job = RenderJob(picture: picture, rect: rect, scale: pixelScale,
                            space: window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                            background: Theme.background, content: contentGeneration)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = ReadsRenderer.render(job.picture, rect: job.rect, scale: job.scale, space: job.space,
                                             background: job.background, stopped: { stop.isStopped })
            let done = RenderJob.Result(image: image)
            DispatchQueue.main.async {
                Health.shared.drawingFinished()
                // Stopped, and another on its way in its place.
                guard let self, self.renderingJob?.stop === stop else { return }
                self.rendering = nil
                self.renderingJob = nil
                if let image = done.image {
                    self.rendered = Rendered(image: image, rect: job.rect, generation: generation,
                                             content: job.content, shown: job.picture.shown, shift: job.picture.shift,
                                             inset: job.picture.inset, scale: job.scale,
                                             rowHeight: job.picture.settings.rowHeight.points)
                }
                if self.renderAgain || generation != self.pictureGeneration {
                    self.renderAgain = false
                } else if !job.rect.contains(self.renderRect()) {
                    // What is on screen is drawn: now the stretch either side.
                    self.requestRender()
                } else {
                    self.requestStandIn()
                }
                self.needsDisplay = true
            }
        }
    }

    private func invalidateHeight() {
        let rows = max(1, window_?.rowCount ?? 1)
        let height = CGFloat(rows) * settings.rowHeight.points + topInset + 6
        setFrameSize(NSSize(width: frame.width, height: max(height, superview?.bounds.height ?? 200)))
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingArea = trackHover(replacing: trackingArea)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let locus = viewLocus ?? window_?.locus else { return }
        let x = convert(event.locationInWindow, from: nil).x
        let scale = Scale(locus: locus, in: self)
        PointedBase.set(locus.contig, scale.position(x), in: self)
        let hovered = window_.flatMap { data in read(at: convert(event.locationInWindow, from: nil), in: data) }
        if let record = selectedRecord, let data = window_, let index = hovered, data.recordKey(index) == record,
           let point = readPoint(index, at: x, in: data), point != selectedPoint {
            onHoverSelected?(point)
        }
        if settings.inspectsOnHover { inspectAfterDwell(hovered, at: x) }
        if settings.showsReadCard {
            // In a column opened for an insertion, a card only for a read
            // with inserted bases there: the others leave it blank.
            let inserts = scale.column(at: x) == nil
                || hovered.flatMap { index in window_.flatMap { readPoint(index, at: x, in: $0) } } != nil
            cardAfterDwell(inserts ? hovered : nil, at: x, event: event)
        }
        guard settings.showCursorLine else { return }
        HoverEdge.set((locus.contig, scale.position(x), scale.column(at: x) != nil))
    }

    private var cardTask: Task<Void, Never>?
    private var cardHiding: Task<Void, Never>?
    private var cardRecord: AlignmentWindow.RecordKey?
    /// Where the pointer last was, in screen points, and the read and the
    /// part of it under it, for the card to land where the pointer is now.
    private var cardPointer = NSPoint.zero
    private var cardWanted: (record: AlignmentWindow.RecordKey, index: Int, point: ReadPoint?)?
    /// The read whose record is being read for the card.
    private var cardFetching: AlignmentWindow.RecordKey?

    /// Hover's card for the read the pointer rests on, beside the pointer.
    /// Once up it stays, following the pointer, and what it says changes as
    /// the pointer goes from read to read: hidden and shown again at each,
    /// it blinked. It goes once the pointer has been off the reads a moment.
    private func cardAfterDwell(_ index: Int?, at x: CGFloat, event: NSEvent) {
        guard let parent = window else { return }
        cardPointer = parent.convertPoint(toScreen: event.locationInWindow)
        guard let index, let data = window_ else {
            // Between reads, or past them: a moment's grace, as the pointer
            // crosses the gap between two reads all the time.
            cardWanted = nil
            cardTask?.cancel()
            ReadCard.follow(to: cardPointer, over: parent)
            if cardHiding == nil {
                cardHiding = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    self?.hideCard()
                }
            }
            return
        }
        cardHiding?.cancel()
        cardHiding = nil
        let record = data.recordKey(index)
        let point = readPoint(index, at: x, in: data)
        cardWanted = (record, index, point)
        if record == cardRecord, ReadCard.isShowing {
            ReadCard.follow(to: cardPointer, point: point, over: parent)
            return
        }
        ReadCard.follow(to: cardPointer, over: parent)
        fetchCard()
    }

    /// Reads the record of the read the pointer is on for the card, unless
    /// it is being read already; the read it is on once it lands, next.
    private func fetchCard() {
        guard let wanted = cardWanted, wanted.record != cardFetching, let data = window_ else { return }
        cardTask?.cancel()
        cardFetching = wanted.record
        let serial = data.serial
        cardTask = Task { @MainActor [weak self] in
            // A rest before the first; once up, each next read at once.
            if !ReadCard.isShowing { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled, let self else { return }
            let content = self.window_?.serial == serial ? await self.onCard?(wanted.index) : nil
            guard !Task.isCancelled else { return }
            self.cardFetching = nil
            guard let content, self.settings.showsReadCard, let parent = self.window else { return }
            if let now = self.cardWanted, now.record == wanted.record {
                self.cardRecord = wanted.record
                ReadCard.show(content, point: now.point, at: self.cardPointer, over: parent)
            } else {
                self.fetchCard()
            }
        }
    }

    private func hideCard() {
        cardTask?.cancel()
        cardTask = nil
        cardFetching = nil
        cardHiding?.cancel()
        cardHiding = nil
        cardRecord = nil
        cardWanted = nil
        ReadCard.hide()
    }

    private var dwell: Task<Void, Never>?

    private func inspectAfterDwell(_ index: Int?, at x: CGFloat) {
        dwell?.cancel()
        guard let index, let data = window_, data.recordKey(index) != selectedRecord else { return }
        let serial = data.serial
        dwell = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let data = self.window_, data.serial == serial,
                  data.recordKey(index) != self.selectedRecord else { return }
            self.onInspect?(index, self.readPoint(index, at: x, in: data))
        }
    }

    override func mouseExited(with event: NSEvent) {
        HoverEdge.set(nil)
        PointedBase.left(self)
        hideCard()
    }

    /// A candidate placement, drawn exactly as a read except for its border.
    ///
    /// It is the same shape, the same size and the same colour a real read
    /// would have here, because it is showing where the read would sit. Only
    /// the border differs: dotted, because this placement is not in the file.
    private func drawGhost() {
        guard let ghost, let data = window_ else { return }
        let shown = viewLocus ?? data.locus
        guard ghost.contig == shown.contig else { return }
        let scale = Scale(locus: shown, in: self)
        let start = ghost.position - 1
        let end = start + ghost.referenceSpan
        guard end > data.locus.start, start < data.locus.end else { return }

        let height = max(4, settings.rowHeight.points - 3)
        let left = scale.x(start)
        let right = scale.x(end)
        let outline = NSBezierPath()
        outline.appendReadOutline(leftEdge: left, rightEdge: right, y: 4, height: height,
                                  tip: ReadsPicture.tip(left: left, right: right, height: height,
                                                        pointsRight: !ghost.isReverse))

        (ghost.isReverse ? Theme.reverseRead : Theme.forwardRead).setFill()
        outline.fill()
        Theme.selection.setStroke()
        outline.lineWidth = 1.5
        outline.setLineDash([3, 2], count: 2, phase: 0)
        outline.stroke()
    }

    private func marker(near x: CGFloat) -> Int? {
        guard let locus = viewLocus ?? window_?.locus else { return nil }
        return Scale(locus: locus, in: self).marker(near: x, in: markers)
    }


    /// Vertical guides, drawn over everything so they stay readable on a pileup.
    private func drawGuides() {
        drawGhost()
        if let shown = viewLocus ?? window_?.locus { drawMarkers(markers, on: shown, strength: 0.35) }
        drawSelectedBase()
        if let sweepRect {
            Theme.selection.withAlphaComponent(0.15).setFill()
            sweepRect.fill()
            Theme.selection.setStroke()
            NSBezierPath(rect: sweepRect).stroke()
        }
    }

    private func drawSelectedBase() {
        guard settings.highlights.selectedBase, let record = selectedRecord, let point = selectedPoint,
              let data = window_, let shown = viewLocus ?? window_?.locus,
              let index = (0..<data.count).first(where: { data.recordKey($0) == record }) else { return }
        let scale = Scale(locus: shown, in: self)
        let rowHeight = settings.rowHeight.points
        let top = (CGFloat(data.row[index]) * rowHeight + topInset).rounded()
        let bar = max(2, rowHeight - 3)
        let left: CGFloat
        let right: CGFloat
        switch point {
        case .base(let position, _, _), .deletion(let position):
            left = scale.x(position)
            right = scale.right(position)
        case .insertion(let after, _, _):
            let opened = scale.columns.contains { $0.position == after + 1 }
            left = opened ? scale.right(after) : scale.x(after + 1) - 3
            right = opened ? scale.x(after + 1) : scale.x(after + 1) + 3
        }
        let middle = (left + right) / 2
        let width = max(right - left, 5)
        let colour = settings.highlights.selectedBaseColour.nsColor
        colour.setFill()
        NSRect(x: middle - width / 2, y: top + bar, width: width, height: 2).fill()
    }

    // MARK: - Tour

    /// Where a read is drawn, in this view's coordinates, or nil when no
    /// record of it is on screen. Used only by the tour, to point at it.
    func tourPoint(forRead hash: UInt64) -> NSPoint? {
        guard let data = window_ else { return nil }
        let shown = viewLocus ?? data.locus
        let scale = Scale(locus: shown, in: self)
        let bar = max(2, settings.rowHeight.points - 3)
        for i in 0..<data.count where data.nameHash[i] == hash {
            let from = max(Int(data.start[i]), shown.start)
            let to = min(Int(data.end[i]), shown.end)
            guard to > from else { continue }
            return NSPoint(x: scale.x((from + to) / 2),
                           y: CGFloat(data.row[i]) * settings.rowHeight.points + topInset + bar / 2)
        }
        return nil
    }

    /// Where a 1-based position sits across the canvas, in points.
    func tourPoint(forPosition position: Int) -> CGFloat {
        guard let data = window_ else { return bounds.midX }
        let scale = Scale(locus: viewLocus ?? data.locus, in: self)
        return scale.centre(of: position - 1)
    }

    /// The middle of the column open for the insertion after a 1-based
    /// position, nil while none is.
    func tourPoint(forInsertionAfter position: Int) -> CGFloat? {
        guard let data = window_ else { return nil }
        let scale = Scale(locus: viewLocus ?? data.locus, in: self)
        guard scale.columns.contains(where: { $0.position == position }) else { return nil }
        return (scale.right(position - 1) + scale.x(position)) / 2
    }

    /// The reference position under a point in this view.
    func tourPosition(at point: NSPoint) -> Int? {
        guard let data = window_ else { return nil }
        let scale = Scale(locus: viewLocus ?? data.locus, in: self)
        return scale.position(point.x)
    }

    /// Points per base on screen, to turn a pan into a pointer movement.
    var tourPointsPerBase: CGFloat {
        guard let data = window_ else { return 0 }
        return bounds.width / CGFloat(max(1, (viewLocus ?? data.locus).length))
    }

    override func draw(_ dirtyRect: NSRect) {
        FrameRate.shared.drew()
        Theme.background.setFill()
        dirtyRect.fill()
        guard let picture = picture() else {
            drawPlaceholder()
            drawGuides()
            drawMessage()
            return
        }

        if !drawRendered(picture, in: dirtyRect) {
            picture.draw(in: dirtyRect)
        } else {
            // A picture drawn in the background leaves the groups' names to this.
            picture.drawGroupLabels(in: dirtyRect)
        }
        drawPick()
        drawGuides()
        drawMessage()
    }

    // MARK: - Picking out bases

    /// A read whose bases are being picked out for a strip, and the stretch
    /// picked so far, as reference positions, once the press is down.
    private var picking: (read: Int, from: Int?, to: Int?)? {
        didSet {
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }

    override func resetCursorRects() {
        if picking != nil { addCursorRect(visibleRect, cursor: .iBeam) }
    }

    /// The base's sort and line, then a read's own menu: what the Read pane
    /// and a command click do with it, its mate, and picking bases out of
    /// it, as a viewer's reads offer.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let locus = viewLocus ?? window_?.locus else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // What the base offers comes first, on a read or between them, as it
        // is what the menu is opened for most and where IGV has its sort.
        let base = Scale(locus: locus, in: self).position(point.x)
        let sort = NSMenuItem(title: "Sort by Base Here", action: #selector(sortByBase(_:)), keyEquivalent: "")
        sort.representedObject = base
        sort.toolTip = "Pins a line on this base and puts the reads that differ from the reference there on top"
        sort.target = self
        menu.addItem(sort)
        let line: NSMenuItem
        if let marker = marker(near: point.x) {
            line = NSMenuItem(title: "Remove This Line", action: #selector(removeLine(_:)), keyEquivalent: "")
            line.representedObject = marker
            line.toolTip = "Takes the line off every track"
        } else {
            line = NSMenuItem(title: "Pin a Line Here", action: #selector(pinLine(_:)), keyEquivalent: "")
            line.representedObject = base
            line.toolTip = "A line down every track, on this base"
        }
        line.target = self
        menu.addItem(line)
        func add(_ title: String, _ action: Selector, _ read: MenuRead, enabled: Bool = true, tip: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = read
            item.isEnabled = enabled
            if !tip.isEmpty { item.toolTip = tip }
            menu.addItem(item)
        }
        if let data = window_, let index = read(at: point, in: data) {
            let read = MenuRead(serial: data.serial, index: index, contig: data.locus.contig, record: data.recordKey(index))
            menu.addItem(.separator())
            add("Show in Read Pane", #selector(inspectRead(_:)), read, tip: "As a click on it does")
            let picked = settings.picks(index, of: data)
            add(picked ? "Remove from Selection" : "Add to Selection", #selector(toggleRead(_:)), read,
                tip: "As a command click on it does")
            if let insertion = nearestInsertion(of: index, to: point.x, in: data, on: locus) {
                let open = insertionColumns.contains { $0.position == insertion.site }
                let place = "after \(locus.contig):\(Coordinates.format(insertion.site - 1))"
                let item = NSMenuItem(title: open ? "Collapse Insertion" : "Expand \(insertion.length) bp Insertion",
                                      action: #selector(chooseInsertion(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = (insertion.site, open ? nil : min(30, insertion.length)) as (Int, Int?)
                item.toolTip = open ? "Closes the column \(place)"
                    : "Opens a column \(place) as wide as this read's insertion, whatever the other reads there insert"
                menu.addItem(item)
            }
            if data.hasMappedMate(index) {
                menu.addItem(.separator())
                add("Go to Mate", #selector(goToMate(_:)), read)
                add("Open Mate Beside", #selector(openMateBeside(_:)), read,
                    tip: "The mate's place in the other half of a split")
            }
            menu.addItem(.separator())
            add("Select Bases", #selector(pickBases(_:)), read, enabled: data.loadsSequence,
                tip: data.loadsSequence ? "Drag across the read, and its bases come away in a strip to lay elsewhere"
                                        : "Bases are off, so there are none to pick")
        }
        return menu
    }

    @objc private func sortByBase(_ item: NSMenuItem) {
        if let base = item.representedObject as? Int { onSortByBase?(base) }
    }

    @objc private func chooseInsertion(_ item: NSMenuItem) {
        if let (site, width) = item.representedObject as? (Int, Int?) { onInsertion?(site, width) }
    }

    /// The read's insertion in view nearest a point across, by the site it
    /// opens before and its length.
    private func nearestInsertion(of index: Int, to x: CGFloat, in data: AlignmentWindow,
                                  on locus: Locus) -> (site: Int, length: Int)? {
        let scale = Scale(locus: locus, in: self)
        return data.segments(index)
            .filter { $0.operation == .insertion && locus.start < $0.referenceStart && $0.referenceStart < locus.end }
            .min { abs(scale.x($0.referenceStart) - x) < abs(scale.x($1.referenceStart) - x) }
            .map { ($0.referenceStart, $0.queryLength) }
    }

    /// The read a menu was opened on. The reads can be read again while it is
    /// open, which numbers them anew: its number was then another read's.
    private struct MenuRead {
        let serial: Int
        let index: Int
        let contig: String
        let record: AlignmentWindow.RecordKey
    }

    /// The read a menu item is for, among the reads now drawn, or a beep when
    /// the view has moved on from it.
    private func read(for item: NSMenuItem) -> Int? {
        guard let read = item.representedObject as? MenuRead, let data = window_ else { return nil }
        if data.serial == read.serial { return read.index }
        let found = data.locus.contig == read.contig ? (0..<data.count).first {
            data.nameHash[$0] == read.record.nameHash && data.recordKey($0) == read.record
        } : nil
        if found == nil { NSSound.beep() }
        return found
    }

    @objc private func inspectRead(_ item: NSMenuItem) { if let read = read(for: item) { onInspect?(read, nil) } }
    @objc private func toggleRead(_ item: NSMenuItem) { if let read = read(for: item) { onToggleSelection?(read) } }
    @objc private func goToMate(_ item: NSMenuItem) { if let read = read(for: item) { onMate?(read, false) } }
    @objc private func openMateBeside(_ item: NSMenuItem) { if let read = read(for: item) { onMate?(read, true) } }

    @objc private func pinLine(_ item: NSMenuItem) {
        if let base = item.representedObject as? Int { onPinMarker?(base) }
    }

    @objc private func removeLine(_ item: NSMenuItem) {
        if let marker = item.representedObject as? Int { onRemoveMarker?(marker) }
    }

    @objc private func pickBases(_ item: NSMenuItem) {
        guard let read = read(for: item) else { return }
        picking = (read, nil, nil)
        window?.makeFirstResponder(self)
    }

    override func cancelOperation(_ sender: Any?) {
        if picking != nil {
            picking = nil
        } else if isFetching, let onStopReading {
            // A read of the view taking too long stops, as its card's Stop does.
            onStopReading()
        } else {
            super.cancelOperation(sender)
        }
    }

    /// Bases lifted out into a strip still open, marked on their read until
    /// it closes. The read is found again by name and start, as a refetch
    /// renumbers the window.
    private struct Lifted {
        let hash: UInt64
        let start: Int32
        let from: Int
        let to: Int
        weak var strip: BaseStrip?
    }
    private var lifted: [Lifted] = []

    /// The read being picked from, outlined, the bases picked so far each in
    /// its own cell, as a text selection marks letters, with their count, and
    /// the bases already lifted into strips.
    private func drawPick() {
        guard let data = window_ else { return }
        let scale = Scale(locus: viewLocus ?? data.locus, in: self)
        let height = max(2, settings.rowHeight.points - 3)
        func top(_ i: Int) -> CGFloat { (CGFloat(data.row[i]) * settings.rowHeight.points + topInset).rounded() }

        lifted.removeAll { $0.strip?.isVisible != true }
        for mark in lifted {
            guard let i = (0..<data.count).first(where: { data.nameHash[$0] == mark.hash && data.start[$0] == mark.start })
            else { continue }
            markBases(of: i, from: mark.from, to: mark.to, y: top(i), height: height, scale: scale, data: data, strong: false)
        }

        guard let pick = picking, pick.read < data.count else { return }
        let y = top(pick.read)
        let from = Int(settings.showSoftClips ? data.drawnFrom[pick.read] : data.start[pick.read])
        let to = Int(settings.showSoftClips ? data.drawnTo[pick.read] : data.end[pick.read])
        let outline = NSBezierPath(rect: NSRect(x: scale.x(from), y: y, width: scale.x(to) - scale.x(from),
                                                height: height).insetBy(dx: -1.5, dy: -1.5))
        outline.lineWidth = 1
        outline.setLineDash([3, 2], count: 2, phase: 0)
        Theme.selection.setStroke()
        outline.stroke()
        guard let start = pick.from, let end = pick.to else { return }
        let low = max(from, min(start, end)), high = min(to - 1, max(start, end))
        guard low <= high else { return }
        markBases(of: pick.read, from: low, to: high, y: y, height: height, scale: scale, data: data, strong: true)

        // How many, by the end being dragged.
        guard let picked = pickedBases(of: pick.read, from: low, to: high, in: data) else { return }
        let count = "\(picked.bases.count) bp" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.monospacedDigits(10, .semibold), .foregroundColor: Theme.chipText,
        ]
        let size = count.size(withAttributes: attributes)
        let x = scale.x((end >= start ? high + 1 : low)) + (end >= start ? 3 : -size.width - 11)
        let chip = NSRect(x: x, y: y < size.height + 6 ? y + height + 3 : y - size.height - 5,
                          width: size.width + 8, height: size.height + 2)
        let plate = NSBezierPath(roundedRect: chip, xRadius: 3, yRadius: 3)
        Theme.chipFill.setFill()
        plate.fill()
        Theme.chipEdge.setStroke()
        plate.stroke()
        count.draw(at: NSPoint(x: chip.minX + 4, y: chip.minY + 1), withAttributes: attributes)
    }

    /// The read's bases from `from` to `to` marked one cell a base, where it
    /// has bases: strong while they are being picked, faint once lifted.
    private func markBases(of i: Int, from: Int, to: Int, y: CGFloat, height: CGFloat, scale: Scale,
                           data: AlignmentWindow, strong: Bool) {
        let cells = NSBezierPath()
        for segment in data.segments(i, includeSoftClips: settings.showSoftClips)
            where segment.queryStart >= 0 && segment.referenceEnd > segment.referenceStart {
            let a = max(from, segment.referenceStart), b = min(to + 1, segment.referenceEnd)
            guard a < b else { continue }
            // One cell a base where a base is wide enough to hold one, else a band.
            if scale.right(a) - scale.x(a) >= 4 {
                for position in a..<b {
                    cells.appendRect(NSRect(x: scale.x(position) + 0.5, y: y - 1,
                                            width: scale.right(position) - scale.x(position) - 1, height: height + 2))
                }
            } else {
                cells.appendRect(NSRect(x: scale.x(a), y: y - 1, width: scale.right(b - 1) - scale.x(a), height: height + 2))
            }
        }
        Theme.selection.withAlphaComponent(strong ? 0.32 : 0.16).setFill()
        cells.fill()
        Theme.selection.withAlphaComponent(strong ? 1 : 0.6).setStroke()
        cells.lineWidth = 1
        cells.stroke()
    }

    /// The read's bases from one reference position to another, as it is
    /// drawn: soft clips too when they show, and what is inserted between.
    private func pickedBases(of i: Int, from: Int, to: Int, in data: AlignmentWindow) -> (bases: [UInt8], start: Int)? {
        let low = min(from, to), high = max(from, to)
        var first: (query: Int, position: Int)?
        var last: Int?
        for segment in data.segments(i, includeSoftClips: settings.showSoftClips)
            where segment.queryStart >= 0 && segment.referenceEnd > segment.referenceStart {
            let a = max(low, segment.referenceStart), b = min(high + 1, segment.referenceEnd)
            guard a < b else { continue }
            if first == nil { first = (segment.queryStart + a - segment.referenceStart, a) }
            last = segment.queryStart + b - 1 - segment.referenceStart
        }
        guard let first, let last, last >= first.query else { return nil }
        return ((first.query...last).map { data.base(i, queryOffset: $0) }, first.position)
    }

    /// Opens a strip of the read's bases from one reference position to
    /// another, just above the read, its bases on the read's.
    @discardableResult
    func openStrip(of i: Int, from: Int, to: Int) -> Bool {
        guard let data = window_, i < data.count, let window,
              let picked = pickedBases(of: i, from: from, to: to, in: data) else { return false }
        let locus = viewLocus ?? data.locus
        let scale = Scale(locus: locus, in: self)
        let top = (CGFloat(data.row[i]) * settings.rowHeight.points + topInset).rounded()
        let corner = window.convertPoint(toScreen: convert(NSPoint(x: scale.x(picked.start), y: top - 3), to: nil))
        let strip = BaseStrip.show(picked.bases, cell: bounds.width / CGFloat(max(1, locus.length)),
                                   at: NSPoint(x: corner.x - BaseStripView.lead, y: corner.y), over: window)
        strip.onClose = { [weak self] in self?.needsDisplay = true }
        lifted.append(Lifted(hash: data.nameHash[i], start: data.start[i], from: min(from, to), to: max(from, to),
                             strip: strip))
        needsDisplay = true
        return true
    }

    /// What Select Bases and a drag from `from` to `to` do, on the topmost
    /// read that covers both, for a tour; held, the drag is not let go.
    func tourPickBases(from: Int, to: Int, hold: Bool = false) -> Bool {
        guard let data = window_ else { return false }
        let covering = (0..<data.count).filter {
            let start = Int(settings.showSoftClips ? data.drawnFrom[$0] : data.start[$0])
            let end = Int(settings.showSoftClips ? data.drawnTo[$0] : data.end[$0])
            return start <= min(from, to) && end > max(from, to)
        }
        guard let read = covering.min(by: { data.row[$0] < data.row[$1] }) else { return false }
        if hold {
            picking = (read, from, to)
            return true
        }
        // As letting go of the drag does.
        picking = nil
        return openStrip(of: read, from: from, to: to)
    }









    /// A plate at the top of the canvas saying what is happening, drawn over
    /// whatever was there before the fetch.
    private func drawMessage() {
        guard let message else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.system(12, .medium),
            .foregroundColor: Theme.text,
        ]
        let text = message as NSString
        let size = text.size(withAttributes: attributes)
        let visible = visibleRect
        let plate = NSRect(x: visible.midX - size.width / 2 - 12, y: visible.minY + 14,
                           width: size.width + 24, height: size.height + 10)
        Theme.panelBackground.withAlphaComponent(0.94).setFill()
        let path = NSBezierPath(roundedRect: plate, xRadius: 8, yRadius: 8)
        path.fill()
        Theme.gridLine.setStroke()
        path.stroke()
        text.draw(at: NSPoint(x: plate.minX + 12, y: plate.minY + 5), withAttributes: attributes)
    }

    private func drawPlaceholder() {
        // With a message to show, or reads on their way, "no reads" is not
        // yet true.
        guard message == nil, !isFetching else { return }
        let text = "No reads in view" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.system(12),
            .foregroundColor: Theme.dimText,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: 24), withAttributes: attributes)
    }

    // MARK: - Interaction

    /// Row under a point, or nil above the first row.
    private func row(at point: NSPoint) -> Int? {
        let raw = (point.y - topInset) / settings.rowHeight.points
        guard raw >= 0 else { return nil }
        return Int(raw)
    }

    /// Read under a point, with a clickable margin of a few pixels.
    private func read(at point: NSPoint, in data: AlignmentWindow) -> Int? {
        guard let row = row(at: point) else { return nil }
        let scale = Scale(locus: viewLocus ?? data.locus, in: self)
        let tolerance = max(1, Int(scale.basesPerPoint * 3))
        return data.read(atReference: scale.position(point.x), row: row, tolerance: tolerance,
                         includingClips: settings.showSoftClips)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if picking != nil, let data = window_ {
            let position = Scale(locus: viewLocus ?? data.locus, in: self).position(point.x)
            picking?.from = position
            picking?.to = position
            return
        }
        dragOrigin = point
        dragMoved = false
        // Command drag sweeps a selection instead of panning.
        isSweeping = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .contains(.command)
        sweepRect = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if picking?.from != nil, let data = window_ {
            picking?.to = Scale(locus: viewLocus ?? data.locus, in: self)
                .position(convert(event.locationInWindow, from: nil).x)
            return
        }
        // The view's locus, not the fetched one, so a view too wide to hold
        // reads still pans, zooms and pinches.
        guard let origin = dragOrigin,
              let locus = viewLocus ?? window_?.locus else { return }
        let point = convert(event.locationInWindow, from: nil)

        if isSweeping {
            // A sweep only counts once it has moved, so a plain command click
            // still toggles a single read.
            if abs(point.x - origin.x) > 2 || abs(point.y - origin.y) > 2 {
                dragMoved = true
                sweepRect = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                                   width: abs(point.x - origin.x),
                                   height: abs(point.y - origin.y))
                needsDisplay = true
            }
            return
        }

        // A press that wanders a point or two is still a click. Past that it
        // pans from where it was pressed, so none of the way is lost.
        guard dragMoved || abs(point.x - origin.x) > 3 else { return }
        dragMoved = true
        let scale = Scale(locus: locus, in: self)
        let shift = Int(Double(origin.x - point.x) * scale.basesPerPoint)
        if shift != 0 {
            // On by the bases panned, not to the pointer, as DragPan does, so
            // the reads keep up with the hand when zoomed in to the bases.
            dragOrigin = NSPoint(x: origin.x - CGFloat(Double(shift) / scale.basesPerPoint), y: point.y)
            onPan?(shift)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let pick = picking {
            guard let from = pick.from, let to = pick.to else { return }
            picking = nil
            openStrip(of: pick.read, from: from, to: to)
            return
        }
        defer {
            dragOrigin = nil
            isSweeping = false
            sweepRect = nil
            needsDisplay = true
        }
        guard let data = window_ else { return }
        let point = convert(event.locationInWindow, from: nil)

        // A pan must not also select or inspect, which is why the action waits
        // for mouse up rather than firing on mouse down.
        if dragMoved {
            guard isSweeping, let rect = sweepRect else { return }
            let scale = Scale(locus: viewLocus ?? data.locus, in: self)
            let height = settings.rowHeight.points
            let firstRow = max(0, Int((rect.minY - topInset) / height))
            let lastRow = max(firstRow, Int((rect.maxY - topInset) / height))
            let range = scale.position(rect.minX)...max(scale.position(rect.minX),
                                                        scale.position(rect.maxX))
            // Added, not toggled: toggling each in turn took a pair back out
            // once the sweep reached its second read.
            for index in data.reads(inReferenceRange: range, rows: firstRow...lastRow) {
                onAddToSelection?(index)
            }
            return
        }

        let index = read(at: point, in: data)
        if isSweeping {
            if let index { onToggleSelection?(index) }
        } else {
            onInspect?(index ?? -1, index.flatMap { readPoint($0, at: point.x, in: data) })
        }
    }

    private func readPoint(_ index: Int, at x: CGFloat, in data: AlignmentWindow) -> ReadPoint? {
        let scale = Scale(locus: viewLocus ?? data.locus, in: self)
        if let column = scale.column(at: x) {
            return data.insertion(index, after: column.position - 1)
        }
        let ticks = data.segments(index).filter { $0.operation == .insertion }
        if let tick = ticks.min(by: { abs(scale.x($0.referenceStart) - x) < abs(scale.x($1.referenceStart) - x) }),
           abs(scale.x(tick.referenceStart) - x) <= 2 {
            return data.insertion(index, after: tick.referenceStart - 1)
        }
        return data.point(index, at: scale.position(x), softClips: settings.showSoftClips)
    }

    override func scrollWheel(with event: NSEvent) {
        GestureLog.note(event, in: self, String(format: "dx %.1f dy %.1f", event.scrollingDeltaX, event.scrollingDeltaY))
        guard let locus = viewLocus ?? window_?.locus else { return super.scrollWheel(with: event) }
        // What the pointer rests on moves with the scroll.
        if ReadCard.isShowing { hideCard() }
        // Fingers drift as they pinch, and the trackpad sends that as a
        // scroll: taken for a pan, it slid the view off what was pinched.
        if event.timestamp - lastPinch < 0.2 { return }
        let scale = Scale(locus: locus, in: self)

        if let shift = sideways.bases(for: event, basesPerPoint: scale.basesPerPoint) {
            if shift != 0 { onPan?(shift) }
            return
        }

        // Vertical scroll does what the status bar toggle says; held command
        // does the other one.
        let zooms = settings.scrollZooms != event.modifierFlags.contains(.command)
        guard zooms else {
            super.scrollWheel(with: event)
            return
        }
        // Momentum keeps arriving after the fingers lift, and a zoom that
        // carries on by itself is disorienting where a coasting scroll is not.
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .ended || event.phase == .cancelled {
            if zoomGesture != nil { onZoomEnded?() }
            zoomGesture = nil
            return
        }
        // Fingers set down, before anything moves, zoom nothing.
        guard event.scrollingDeltaY != 0 else { return }
        // A wheel's events have no phase, and each zooms about the pointer.
        zoom(by: zoomFactor(for: event), at: event.locationInWindow, afresh: event.phase == .began || event.phase.isEmpty)
    }

    private var zoomGesture: ZoomGesture?
    /// When the pinch under way last moved, its scrolls meanwhile its fingers
    /// drifting. A time, not a switch: a pinch that ends with REX not in
    /// front never says so, and a switch left on stopped every scroll after.
    private var lastPinch: TimeInterval = -.infinity
    private var isPinching: Bool { ProcessInfo.processInfo.systemUptime - lastPinch < 0.25 }

    /// Zooms about the pointer, at `location` in the window, from where the
    /// gesture began.
    private func zoom(by factor: Double, at location: NSPoint, afresh: Bool) {
        guard let locus = viewLocus ?? window_?.locus, bounds.width > 0 else { return }
        if afresh || zoomGesture?.contig != locus.contig {
            let x = convert(location, from: nil).x
            zoomGesture = ZoomGesture(locus: locus, anchor: Scale(locus: locus, in: self).exactPosition(x),
                                      fraction: Double(x / bounds.width))
        }
        guard let target = zoomGesture?.step(by: factor) else { return }
        GestureLog.note("zoom to \(target.locus.displayString)")
        onZoomTo?(target.locus, target.shift)
    }

    /// A trackpad sends many small precise deltas per gesture and a wheel a
    /// few coarse ones, so the factor follows the size of the delta rather
    /// than the number of events. A fixed step per event made a trackpad
    /// swipe race through several zoom levels.
    private func zoomFactor(for event: NSEvent) -> Double {
        let delta = Double(event.scrollingDeltaY)
        let step = event.hasPreciseScrollingDeltas ? delta * 0.006 : delta * 0.12
        return min(2, max(0.5, exp(-step)))
    }

    /// Pinch zooms about the base under the fingers, not the middle of the
    /// view, so what is being looked at stays where it is.
    override func magnify(with event: NSEvent) {
        GestureLog.note(event, in: self, String(format: "magnification %.4f", event.magnification))
        pinch(event.magnification, phase: event.phase, at: event.locationInWindow, time: event.timestamp)
    }

    /// A pinch at `location` in the window: from macOS while REX is in front,
    /// and from REX's own watch on pinches while another app is, as macOS
    /// sends a pinch only to the app in front.
    func pinch(_ magnification: CGFloat, phase: NSEvent.Phase, at location: NSPoint, time: TimeInterval) {
        if phase == .ended || phase == .cancelled {
            lastPinch = -.infinity
            if zoomGesture != nil { onZoomEnded?() }
            zoomGesture = nil
            needsDisplay = true
            return
        }
        lastPinch = time
        zoom(by: 1.0 - magnification, at: location, afresh: phase == .began || phase.isEmpty)
        // Drawn afresh once it stops, whether or not its end is heard.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            if let self, !self.isPinching { self.needsDisplay = true }
        }
    }
}

// MARK: - SwiftUI bridges

/// The scroll view for the rows that scroll: reads, and genes.
///
/// Its scroller is always there, in the classic style, whatever the system
/// setting, so a row plainly has more below it; an overlay scroller only
/// shows once scrolling has started. It takes the same width in every row
/// that scrolls, and the rows that do not leave that width free, so a base
/// sits at the same x in every row.
final class TrackScrollView: NSScrollView {
    static let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

    override var scrollerStyle: NSScroller.Style {
        get { .legacy }
        set { super.scrollerStyle = .legacy }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        hasVerticalScroller = true
        autohidesScrollers = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

extension View {
    /// Leaves the width a scrolling row gives its scroller, so a row that does
    /// not scroll keeps its bases in line with the rows that do.
    func besideScrollingRows() -> some View {
        padding(.trailing, TrackScrollView.scrollerWidth)
    }
}

/// The base at the middle of the view, named in a row of its own above the
/// ruler, so where the view is centred reads without counting from a tick and
/// a marker's label on the ruler never sits under it.
/// The strip above the ruler, naming the base at the middle. It looks like
/// part of the ruler, so a drag across it picks a range to zoom to as the
/// ruler's does, where it panned.
final class CentreView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var locus = Locus(contig: "chr1", start: 0, end: 1000) { didSet { if locus != oldValue { needsDisplay = true } } }
    var onZoomToRange: ((Int, Int) -> Void)?

    private var dragFrom: CGFloat?
    private var dragTo: CGFloat?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        dragFrom = convert(event.locationInWindow, from: nil).x
        dragTo = dragFrom
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragTo = convert(event.locationInWindow, from: nil).x
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragFrom = nil; dragTo = nil; needsDisplay = true }
        guard let from = dragFrom, let to = dragTo, abs(to - from) > 3 else { return }
        let scale = Scale(locus: locus, in: self)
        let a = scale.position(min(from, to))
        let b = scale.position(max(from, to))
        guard b > a else { return }
        onZoomToRange?(a, b)
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panelBackground.setFill()
        bounds.fill()
        if let from = dragFrom, let to = dragTo, abs(to - from) > 1 {
            Theme.selection.withAlphaComponent(0.22).setFill()
            NSRect(x: min(from, to), y: 0, width: abs(to - from), height: bounds.height).fill()
        }
        let scale = Scale(locus: locus, in: self)
        let column = scale.column(at: bounds.width / 2)
        // The centre base, the one sorting by base uses, named and marked on
        // its middle: the view's own middle can fall between two bases.
        let centre = column == nil ? scale.centre(of: locus.centre) : bounds.midX
        let middle = (column.map { "after " + Coordinates.format($0.position - 1) }
                      ?? Coordinates.format(locus.centre)) as NSString
        let chip: [NSAttributedString.Key: Any] = [
            .font: Fonts.monospacedDigits(10, .semibold),
            .foregroundColor: Theme.chipText,
        ]
        let size = middle.size(withAttributes: chip)
        let box = NSRect(x: (centre - size.width / 2 - 5).rounded(), y: 1,
                         width: (size.width + 10).rounded(), height: (size.height + 2).rounded())
        let plate = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        Theme.chipFill.setFill()
        plate.fill()
        Theme.chipEdge.setStroke()
        plate.stroke()
        middle.draw(at: NSPoint(x: box.minX + 5, y: box.minY + 1), withAttributes: chip)
    }
}

struct CentreRepresentable: NSViewRepresentable {
    let locus: Locus
    var onZoomToRange: ((Int, Int) -> Void)?
    func makeNSView(context: Context) -> CentreView {
        let view = CentreView()
        view.clipsToBounds = true
        return view
    }
    func updateNSView(_ view: CentreView, context: Context) {
        view.locus = locus
        view.onZoomToRange = onZoomToRange
    }
}

struct RulerRepresentable: NSViewRepresentable {
    let locus: Locus
    var onZoomToRange: ((Int, Int) -> Void)?
    var markers: [Int] = []
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?
    func makeNSView(context: Context) -> RulerView {
        let view = RulerView()
        // Views stopped clipping to their bounds by default in macOS 14.
        view.clipsToBounds = true
        return view
    }
    func updateNSView(_ view: RulerView, context: Context) {
        view.locus = locus
        view.onZoomToRange = onZoomToRange
        view.markers = markers
        view.onPinMarker = onPinMarker
        view.onRemoveMarker = onRemoveMarker
    }
}

struct CoverageRepresentable: NSViewRepresentable {
    let window: AlignmentWindow?
    var viewLocus: Locus?
    var reference: [UInt8]?
    var markers: [Int] = []
    var showsCursorLine = true
    var showsCounts = true
    var insertionCutoff = InsertionCutoff()
    var alleleShare = 0.2
    var estimate: DepthEstimate?
    var onToggleInsertion: ((Int) -> Void)?
    var onPan: ((Int) -> Void)?
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?
    func makeNSView(context: Context) -> CoverageView {
        let view = CoverageView()
        // Views stopped clipping to their bounds by default in macOS 14.
        view.clipsToBounds = true
        return view
    }
    func updateNSView(_ view: CoverageView, context: Context) {
        view.window_ = window
        view.viewLocus = viewLocus
        view.reference = reference
        view.markers = markers
        view.showsCursorLine = showsCursorLine
        view.showsCounts = showsCounts
        view.insertionCutoff = insertionCutoff
        view.alleleShare = alleleShare
        view.estimate = estimate
        view.onToggleInsertion = onToggleInsertion
        view.panning.onPan = onPan
        view.onPinMarker = onPinMarker
        view.onRemoveMarker = onRemoveMarker
    }
}

struct AlignmentRepresentable: NSViewRepresentable {
    let window: AlignmentWindow?
    let viewLocus: Locus?
    /// Shown over the canvas: loading, or too wide to fetch.
    var message: String?
    var isFetching = false
    let settings: ViewSettings
    let reference: [UInt8]?
    let onPan: (Int) -> Void
    let onZoomTo: (Locus, Double) -> Void
    /// Stops the read of the view under way, from Escape on the reads.
    var onStopReading: (() -> Void)?
    /// A pinch or a trackpad's zoom ended, its fingers lifted.
    var onZoomEnded: (() -> Void)?
    let onInspect: (Int, ReadPoint?) -> Void
    var onCard: ((Int) async -> ReadCard.Content?)?
    var selectedRecord: AlignmentWindow.RecordKey?
    var selectedPoint: ReadPoint?
    var onHoverSelected: ((ReadPoint) -> Void)?
    var insertionColumns: [InsertionColumn] = []
    var onInsertion: ((Int, Int?) -> Void)?
    let onToggleSelection: (Int) -> Void
    var onAddToSelection: ((Int) -> Void)?
    let scrollToTopToken: Int
    var ghost: BrowserModel.GhostAlignment?
    var markers: [Int] = []
    var onPinMarker: ((Int) -> Void)?
    var onRemoveMarker: ((Int) -> Void)?
    var onSortByBase: ((Int) -> Void)?
    var onMate: ((Int, Bool) -> Void)?

    final class Coordinator { var lastToken = -1 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = TrackScrollView()
        let canvas = AlignmentView()
        canvas.autoresizingMask = [.width]
        scroll.documentView = canvas
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.background
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let canvas = scroll.documentView as? AlignmentView else { return }
        canvas.onPan = onPan
        canvas.onZoomTo = onZoomTo
        canvas.onStopReading = onStopReading
        canvas.onZoomEnded = onZoomEnded
        canvas.onInspect = onInspect
        canvas.onCard = onCard
        canvas.selectedRecord = selectedRecord
        canvas.selectedPoint = selectedPoint
        canvas.onHoverSelected = onHoverSelected
        canvas.insertionColumns = insertionColumns
        canvas.onInsertion = onInsertion
        canvas.onToggleSelection = onToggleSelection
        canvas.onAddToSelection = onAddToSelection
        canvas.onMate = onMate
        canvas.settings = settings
        canvas.reference = reference
        canvas.window_ = window
        canvas.viewLocus = viewLocus
        canvas.message = message
        canvas.isFetching = isFetching
        canvas.ghost = ghost
        canvas.markers = markers
        canvas.onPinMarker = onPinMarker
        canvas.onRemoveMarker = onRemoveMarker
        canvas.onSortByBase = onSortByBase
        canvas.setFrameSize(NSSize(width: scroll.contentSize.width, height: canvas.frame.height))

        if context.coordinator.lastToken != scrollToTopToken {
            context.coordinator.lastToken = scrollToTopToken
            canvas.scroll(NSPoint(x: 0, y: 0))
        }
    }
}

/// What a render in the background needs, handed across threads whole.
/// Tells a render in the background to stop, from any thread.
final class RenderStop: Sendable {
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    func stop() { stopped.withLock { $0 = true } }
    var isStopped: Bool { stopped.withLock { $0 } }
}

private struct RenderJob: @unchecked Sendable {
    let picture: ReadsPicture
    let rect: NSRect
    let scale: CGFloat
    let space: CGColorSpace
    let background: NSColor
    let content: Int

    struct Result: @unchecked Sendable {
        let image: CGImage?
    }
}

extension AlignmentView: LocusTrack {
    var trackLocus: Locus? { viewLocus ?? window_?.locus }
}

extension CoverageView: LocusTrack {
    var trackLocus: Locus? { viewLocus ?? window_?.locus }
}

extension RulerView: LocusTrack {
    var trackLocus: Locus? { locus }
}

extension CentreView: LocusTrack {
    var trackLocus: Locus? { locus }
}
