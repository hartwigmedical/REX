import AppKit
import GBCore

/// What the reads call at the base under the pointer on the depth histogram,
/// the Coverage panel's counts, in a card that floats just under the track
/// beside the pointer, so they need no panel open. It never takes a click.
final class CoverageCard: NSPanel {
    private static var shared: CoverageCard?
    private let card = CoverageCardView()

    private init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        ignoresMouseEvents = true
        contentView = card
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static var isShowing: Bool { shared?.isVisible ?? false }

    /// The card under `track`, beside `x` in the track's own points, on
    /// whichever side of the pointer keeps it inside the window.
    static func show(_ title: String, _ lines: [(label: String, value: String)], beside x: CGFloat, under track: NSView) {
        guard let parent = track.window else { return }
        let panel = shared ?? CoverageCard()
        shared = panel
        panel.card.set(title: title, lines: lines)
        let size = panel.card.frame.size
        let foot = parent.convertPoint(toScreen: track.convert(NSPoint(x: x, y: track.isFlipped ? track.bounds.maxY : 0),
                                                               to: nil))
        var origin = NSPoint(x: foot.x + 14, y: foot.y - size.height - 4)
        if origin.x + size.width > parent.frame.maxX - 4 { origin.x = foot.x - 14 - size.width }
        origin.y = max(parent.frame.minY + 4, origin.y)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        panel.invalidateShadow()
    }

    static func hide() {
        guard let panel = shared, panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

/// A place, then labels and values in two columns, as the Coverage panel
/// sets its counts out.
final class CoverageCardView: NSView {
    private var title = ""
    private var lines: [(label: String, value: String)] = []
    private static let inset: CGFloat = 9
    private static var labelWidth: CGFloat { 60 * Theme.uiScale }
    private static let gap: CGFloat = 2

    override var isFlipped: Bool { true }

    private var titleAttributes: [NSAttributedString.Key: Any] {
        [.font: Fonts.system(11, .semibold), .foregroundColor: Theme.text]
    }
    private var labelAttributes: [NSAttributedString.Key: Any] {
        [.font: Fonts.system(10), .foregroundColor: Theme.dimText]
    }
    private var valueAttributes: [NSAttributedString.Key: Any] {
        [.font: Fonts.monospaced(11), .foregroundColor: Theme.text]
    }

    func set(title: String, lines: [(label: String, value: String)]) {
        self.title = title
        self.lines = lines
        let heading = (title as NSString).size(withAttributes: titleAttributes)
        let widest = lines.map { ($0.value as NSString).size(withAttributes: valueAttributes).width }.max() ?? 0
        let line = ("0" as NSString).size(withAttributes: valueAttributes).height
        let width = max(heading.width, Self.labelWidth + widest) + Self.inset * 2
        let height = heading.height + 4 + CGFloat(lines.count) * (line + Self.gap) + Self.inset * 2
        setFrameSize(NSSize(width: ceil(width), height: ceil(height)))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        Theme.cardBackground.setFill()
        plate.fill()
        Theme.gridLine.setStroke()
        plate.stroke()
        (title as NSString).draw(at: NSPoint(x: Self.inset, y: Self.inset), withAttributes: titleAttributes)
        var y = Self.inset + (title as NSString).size(withAttributes: titleAttributes).height + 4
        let line = ("0" as NSString).size(withAttributes: valueAttributes).height
        let label = ("0" as NSString).size(withAttributes: labelAttributes).height
        for entry in lines {
            (entry.label as NSString).draw(at: NSPoint(x: Self.inset, y: y + (line - label) / 2), withAttributes: labelAttributes)
            (entry.value as NSString).draw(at: NSPoint(x: Self.inset + Self.labelWidth, y: y), withAttributes: valueAttributes)
            y += line + Self.gap
        }
    }
}
