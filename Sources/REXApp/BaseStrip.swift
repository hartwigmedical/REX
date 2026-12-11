import AppKit
import GBCore

/// A track drawn against a locus, so a strip of bases dropped on it can sit on
/// its bases.
@MainActor
protocol LocusTrack: NSView {
    var trackLocus: Locus? { get }
}

/// Bases picked out of a read, held in a small strip that floats over the
/// window and goes wherever it is dragged. Over any track it takes that view's
/// scale and sits on its bases; over the reference it outlines each base the
/// two do not share and counts the ones they do, so a clipped end can be laid
/// on the other side of a fusion and read against it. Its menu turns it to the
/// other strand, copies it or closes it.
final class BaseStrip: NSPanel {
    /// Strips on screen, kept until each is closed.
    private static var open: [BaseStrip] = []
    static var newest: BaseStrip? { open.last }

    let strip: BaseStripView
    /// Told once the strip is closed, so the read it came from lets its bases go.
    var onClose: (() -> Void)?

    private init(_ strip: BaseStripView) {
        self.strip = strip
        super.init(contentRect: NSRect(origin: .zero, size: strip.frame.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        becomesKeyOnlyIfNeeded = true
        backgroundColor = .clear
        isOpaque = false
        // A window's shadow made it read as a tooltip; it draws its own lift.
        hasShadow = false
        contentView = strip
    }

    /// Opens a strip of `bases` at `cell` points a base, its corner at
    /// `origin` on screen, over `parent`, and lays it on what is there.
    @discardableResult
    static func show(_ bases: [UInt8], cell: CGFloat, at origin: NSPoint, over parent: NSWindow) -> BaseStrip {
        let panel = BaseStrip(BaseStripView(bases: bases, cell: cell))
        parent.addChildWindow(panel, ordered: .above)
        panel.strip.place(at: origin)
        panel.orderFront(nil)
        open.append(panel)
        return panel
    }

    func dismiss() {
        parent?.removeChildWindow(self)
        orderOut(nil)
        Self.open.removeAll { $0 === self }
        onClose?()
    }

    /// Each strip laid again after the view under it changed: where it is,
    /// when the view moved, so what it is compared with is what is under it
    /// now; on its bases, when the view kept them and only its size changed.
    /// Once the window has laid itself out, so a track just made is where it
    /// will be drawn; and once however many ask before then.
    static func refreshAll() {
        guard !open.isEmpty, !refreshing else { return }
        refreshing = true
        DispatchQueue.main.async {
            refreshing = false
            for panel in open where panel.isVisible { panel.strip.follow() }
        }
    }
    private static var refreshing = false
}

/// The strip's bases, drawn as the pileup draws a base it calls out, a tinted
/// cell with its letter or a solid cell where a letter would not fit, as a
/// piece lifted out of the read: outlined in the colour they were picked in,
/// a grip to hold it by before them and a tab with their count after.
final class BaseStripView: NSView {
    private(set) var bases: [UInt8]
    /// Points a base: the scale of the track the strip last sat on.
    private(set) var cell: CGFloat
    /// The reference under each base, while the strip sits on the reference.
    private(set) var reference: [UInt8]?
    private var grab: (mouse: NSPoint, origin: NSPoint)?

    /// The track the strip was laid on, the stretch it showed, the base under
    /// the first cell and how far down the track the strip sat: a side panel
    /// opening or the window resizing keeps the stretch and moves its bases,
    /// and the strip goes with them.
    private struct Seat {
        weak var track: (any LocusTrack)?
        let locus: Locus
        let position: Int
        let y: CGFloat
    }
    private var seat: Seat?
    /// The base under the first cell, while the strip sits on a track.
    var seatedPosition: Int? { seat?.position }

    static let height: CGFloat = 18
    /// Before the first base, the grip, and after the last, the tab.
    static let lead: CGFloat = 7
    static let tail: CGFloat = 54

    init(bases: [UInt8], cell: CGFloat) {
        self.bases = bases
        self.cell = cell
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width(bases.count, cell), height: Self.height))
        toolTip = "\(bases.count) bases from a read. Drag it onto a track to line it up, onto the reference "
            + "to compare. Right-click to reverse complement, copy or close."
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func width(_ count: Int, _ cell: CGFloat) -> CGFloat { lead + CGFloat(count) * cell + tail }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let cells = NSRect(x: Self.lead, y: 2, width: CGFloat(bases.count) * cell, height: Self.height - 4)

        // Lifted a little off the window, and solid, so what is under it
        // never shows through the cells.
        NSGraphicsContext.saveGraphicsState()
        let lift = NSShadow()
        lift.shadowOffset = NSSize(width: 0, height: -1)
        lift.shadowBlurRadius = 2
        lift.shadowColor = NSColor.black.withAlphaComponent(0.25)
        lift.set()
        Theme.background.setFill()
        cells.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Letters where the track under it would draw them.
        let letters = cell >= 6
        let font = Theme.baseLetterFont(barHeight: cells.height)
        var shared = 0
        for (offset, base) in bases.enumerated() {
            let rect = NSRect(x: cells.minX + CGFloat(offset) * cell, y: cells.minY, width: cell, height: cells.height)
            let colour = Theme.base(base)
            colour.withAlphaComponent(letters ? 0.28 : 0.82).setFill()
            rect.fill()
            if letters {
                let letter = String(UnicodeScalar(base)) as NSString
                let size = letter.size(withAttributes: [.font: font])
                letter.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                            withAttributes: [.font: font, .foregroundColor: colour])
            }
            guard let reference, offset < reference.count else { continue }
            // Soft-masked reference is lower case, and the same base.
            if reference[offset] & 0xDF == base & 0xDF {
                shared += 1
            } else {
                Theme.failing.setStroke()
                let mark = NSBezierPath(rect: rect.insetBy(dx: 0.75, dy: 0.75))
                mark.lineWidth = 1.5
                mark.stroke()
            }
        }
        Theme.selection.setStroke()
        let edge = NSBezierPath(rect: cells.insetBy(dx: -0.75, dy: -0.75))
        edge.lineWidth = 1.5
        edge.stroke()

        // The grip, in the same colour, to hold it by.
        Theme.selection.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0.5, y: cells.minY - 0.75, width: Self.lead - 2.5, height: cells.height + 1.5),
                     xRadius: 2, yRadius: 2).fill()

        // The tab: how many, or how many match, and the close mark.
        let tab = NSRect(x: cells.maxX + 3, y: cells.minY - 0.75, width: Self.tail - 4, height: cells.height + 1.5)
        let plate = NSBezierPath(roundedRect: tab, xRadius: 3, yRadius: 3)
        Theme.chipFill.setFill()
        plate.fill()
        Theme.chipEdge.setStroke()
        plate.stroke()
        let count = (reference == nil ? "\(bases.count) bp" : "\(shared)/\(bases.count)") as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.monospacedDigits(10, .semibold), .foregroundColor: Theme.chipText,
        ]
        let size = count.size(withAttributes: attributes)
        count.draw(at: NSPoint(x: tab.minX + 4, y: tab.midY - size.height / 2), withAttributes: attributes)
        let close = "×" as NSString
        let closeAttributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.system(11, .semibold), .foregroundColor: Theme.chipText,
        ]
        let closeSize = close.size(withAttributes: closeAttributes)
        close.draw(at: NSPoint(x: tab.maxX - closeSize.width - 4, y: tab.midY - closeSize.height / 2),
                   withAttributes: closeAttributes)
    }

    override func mouseDown(with event: NSEvent) {
        if convert(event.locationInWindow, from: nil).x > bounds.maxX - 16 {
            (window as? BaseStrip)?.dismiss()
            return
        }
        guard let window else { return }
        grab = (NSEvent.mouseLocation, window.frame.origin)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab else { return }
        let mouse = NSEvent.mouseLocation
        place(at: NSPoint(x: grab.origin.x + mouse.x - grab.mouse.x, y: grab.origin.y + mouse.y - grab.mouse.y))
    }

    override func mouseUp(with event: NSEvent) { grab = nil }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Reverse Complement", action: #selector(reverseComplement), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy Bases", action: #selector(copyBases), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(closeStrip), keyEquivalent: "").target = self
        return menu
    }

    @objc private func reverseComplement() {
        bases = bases.reversed().map(Self.complement)
        if let window { place(at: window.frame.origin) }
        needsDisplay = true
    }

    @objc private func copyBases() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding: bases, as: UTF8.self), forType: .string)
    }

    @objc private func closeStrip() { (window as? BaseStrip)?.dismiss() }

    private static func complement(_ base: UInt8) -> UInt8 {
        switch base {
        case UInt8(ascii: "A"): UInt8(ascii: "T")
        case UInt8(ascii: "T"): UInt8(ascii: "A")
        case UInt8(ascii: "C"): UInt8(ascii: "G")
        case UInt8(ascii: "G"): UInt8(ascii: "C")
        default: base
        }
    }

    /// Moves the strip's corner to `origin` on screen, then onto the bases of
    /// the track its first base is over, at that track's scale. On the
    /// reference, or just above it, it sits on the reads' side of the
    /// reference's edge, base over base, so both show, and is compared with it.
    func place(at origin: NSPoint) {
        guard let panel = window, let parent = panel.parent, let content = parent.contentView else {
            window?.setFrameOrigin(origin)
            return
        }
        var origin = origin
        let probe = parent.convertPoint(fromScreen: NSPoint(x: origin.x + Self.lead + cell / 2,
                                                            y: origin.y + Self.height / 2))
        let seat = Self.reference(near: probe, in: content)
        if let seat {
            origin.y = parent.convertPoint(toScreen: NSPoint(x: 0, y: seat.convert(seat.visibleRect, to: nil).maxY)).y + 1
        }
        guard let track = seat ?? Self.track(at: probe, in: content), let locus = track.trackLocus,
              locus.length > 0, track.bounds.width > 0 else {
            reference = nil
            self.seat = nil
            needsDisplay = true
            panel.setFrameOrigin(origin)
            return
        }
        let scale = Scale(locus: locus, in: track)
        let perBase = track.bounds.width / CGFloat(locus.length)
        // The base boundary nearest the first cell's left edge.
        let edge = track.convert(NSPoint(x: probe.x - cell / 2, y: probe.y), from: nil)
        let position = scale.position(edge.x + perBase / 2)
        let snapped = parent.convertPoint(toScreen: track.convert(NSPoint(x: scale.x(position), y: edge.y), to: nil))
        cell = perBase
        reference = (track as? SequenceView)?.referenceBases(from: position, count: bases.count)
        setFrameSize(NSSize(width: Self.width(bases.count, cell), height: Self.height))
        panel.setFrame(NSRect(x: snapped.x - Self.lead, y: origin.y, width: frame.width, height: frame.height),
                       display: true)
        let middle = parent.convertPoint(fromScreen: NSPoint(x: snapped.x, y: origin.y + Self.height / 2))
        self.seat = Seat(track: track, locus: locus, position: position, y: track.convert(middle, from: nil).y)
        needsDisplay = true
    }

    /// Laid again after the view under it changed. While the track it sits
    /// on shows the stretch it did, its bases are found where they are drawn
    /// now; once it has moved on, or gone, the strip stays where it is on
    /// screen and takes what is under it.
    func follow() {
        guard let panel = window, let parent = panel.parent else { return }
        guard let seat, let track = seat.track, track.window === parent, track.trackLocus == seat.locus,
              track.bounds.width > 0 else {
            place(at: panel.frame.origin)
            return
        }
        let x = Scale(locus: seat.locus, in: track).x(seat.position)
        let point = parent.convertPoint(toScreen: track.convert(NSPoint(x: x, y: seat.y), to: nil))
        place(at: NSPoint(x: point.x - Self.lead, y: point.y - Self.height / 2))
    }

    /// The reference track whose visible part, or the strip's height above
    /// it, holds `point`, in the window's coordinates.
    private static func reference(near point: NSPoint, in content: NSView) -> SequenceView? {
        var pending = [content]
        while let view = pending.popLast() {
            if let reference = view as? SequenceView, !reference.isHiddenOrHasHiddenAncestor {
                var area = reference.convert(reference.visibleRect, to: nil)
                area.size.height += height + 8
                if area.contains(point) { return reference }
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// The track whose visible part holds `point`, in the window's coordinates.
    private static func track(at point: NSPoint, in content: NSView) -> LocusTrack? {
        var pending = [content]
        while let view = pending.popLast() {
            if let track = view as? LocusTrack, !track.isHiddenOrHasHiddenAncestor,
               track.convert(track.visibleRect, to: nil).contains(point) {
                return track
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }
}
