import AppKit
import SwiftUI
import Perception

extension NSAttributedString.Key {
    /// A run a double click takes whole, such as a value or a place, where a
    /// word stopped at a comma or a colon. Each run has a number of its own,
    /// so two side by side stay apart.
    static let rexValue = NSAttributedString.Key("REXValue")
    /// A run a click goes to, such as a place, handing on its value. Not a
    /// link, and with no cursor of its own: a press on a run with either is
    /// not taken as a press on text, and a drag from it took one letter.
    static let rexLink = NSAttributedString.Key("REXLink")
}

/// Text for `SelectableText` and `SidewaysText`, built a run at a time.
struct TextBuilder {
    private let string = NSMutableAttributedString()
    /// Ranges that can name a sample, covered outright in a screenshot.
    private(set) var marks: [NSRange] = []
    /// Ranges a view is pinned beside, at the right edge.
    private(set) var pins: [NSRange] = []
    /// The style the runs added next take.
    var paragraph = NSParagraphStyle.default
    private var values = 0
    private var lastFont = Fonts.system(10)

    var text: NSAttributedString { NSAttributedString(attributedString: string) }
    var length: Int { string.length }

    /// One value, a double click taking it whole.
    static func value(_ text: String, _ font: NSFont, _ colour: NSColor = Theme.text) -> TextBuilder {
        var built = TextBuilder()
        built.add(text, font, colour, value: true)
        return built
    }

    /// Appends `text`: a run a double click takes whole when `value`, one a
    /// click goes to when `link` is given, handing it to whoever shows it,
    /// and in the chip colour so it reads as one, said on hover when `help`
    /// is given, and on `background` when one is.
    @discardableResult
    mutating func add(_ text: String, _ font: NSFont, _ colour: NSColor = Theme.text,
                      value: Bool = false, link: String? = nil, help: String? = nil,
                      background: NSColor? = nil) -> NSRange {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: link == nil ? colour : Theme.chipText, .paragraphStyle: paragraph,
        ]
        if value {
            values += 1
            attributes[.rexValue] = values
        }
        if let link { attributes[.rexLink] = link }
        if let help { attributes[.toolTip] = help }
        if let background { attributes[.backgroundColor] = background }
        let range = NSRange(location: string.length, length: (text as NSString).length)
        string.append(NSAttributedString(string: text, attributes: attributes))
        lastFont = font
        return range
    }

    /// Appends runs, each in its own colour, as one value a double click
    /// takes whole, as a CIGAR in its operations' colours.
    @discardableResult
    mutating func addRuns(_ runs: [(text: String, colour: NSColor)], _ font: NSFont, help: String? = nil) -> NSRange {
        values += 1
        let start = string.length
        for run in runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: run.colour, .paragraphStyle: paragraph, .rexValue: values,
            ]
            if let help { attributes[.toolTip] = help }
            string.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        lastFont = font
        return NSRange(location: start, length: string.length - start)
    }

    /// Ends a line, in the style and size of the line it ends.
    mutating func newline() { add("\n", lastFont) }

    mutating func mark(_ range: NSRange) { marks.append(range) }
    mutating func pin(_ range: NSRange) { pins.append(range) }

    /// A style with tab stops at `tabs`, a wrapped line starting at `indent`,
    /// and `reserve` kept clear at the right for a pinned view.
    static func paragraph(tabs: [CGFloat] = [], indent: CGFloat = 0, firstIndent: CGFloat = 0,
                          before: CGFloat = 0, after: CGFloat = 0, wrapsWords: Bool = true,
                          reserve: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.tabStops = tabs.map { NSTextTab(textAlignment: .left, location: $0) }
        style.defaultTabInterval = 28
        style.headIndent = indent
        style.firstLineHeadIndent = firstIndent
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineBreakMode = wrapsWords ? .byWordWrapping : .byCharWrapping
        style.tailIndent = -reserve
        return style
    }
}

/// Read only text that selects as a document's does: a drag runs across its
/// lines, a double click takes a whole value, a triple click a line, and
/// Copy gives plain text.
///
/// SwiftUI's textSelection selects within one Text only: a drag from one
/// into the next took nothing of the second, a value cut short by its line
/// limit selected oddly, and text in a button could not be taken at all.
/// Here a run a click goes to stands in for the button. `marks` are covered outright in a
/// screenshot, and `pinned` hangs a view at the right edge level with each
/// of `pins`, such as a copy button for that line.
struct SelectableText<Pinned: View>: View {
    private let text: NSAttributedString
    private let marks: [NSRange]
    private let pins: [NSRange]
    private let onLink: ((String) -> Void)?
    private let pinned: (Int) -> Pinned
    /// Where the marks, then the pins, lie as the text lays them out.
    @State private var places: [CGRect] = []

    init(_ built: TextBuilder, onLink: ((String) -> Void)? = nil,
         @ViewBuilder pinned: @escaping (Int) -> Pinned) {
        text = built.text
        marks = built.marks
        pins = built.pins
        self.onLink = onLink
        self.pinned = pinned
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        // Each set in a stack aligned as its overlay is: left to the overlay
        // alone, several were centred on one another, every one but the
        // furthest down falling below its line.
        WrappingText(text: text, ranges: marks + pins, onLink: onLink, places: $places)
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(places.prefix(marks.count).enumerated()), id: \.offset) { _, rect in
                        Color.clear
                            .frame(width: rect.width, height: rect.height)
                            .namesASample()
                            .padding(.leading, rect.minX)
                            .padding(.top, rect.minY)
                            .allowsHitTesting(false)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                ZStack(alignment: .topTrailing) {
                    ForEach(Array(places.dropFirst(marks.count).enumerated()), id: \.offset) { index, rect in
                        pinned(index)
                            .frame(height: rect.height)
                            .padding(.top, rect.minY)
                    }
                }
            }
    }
}

extension SelectableText where Pinned == EmptyView {
    init(_ built: TextBuilder, onLink: ((String) -> Void)? = nil) {
        self.init(built, onLink: onLink) { _ in EmptyView() }
    }
}

/// A card's labels and values as one `SelectableText`, copied as label,
/// tab, value lines.
struct SelectableFields: View {
    struct Row: Equatable {
        var label: String
        var value: String
        /// Said on hover over the row.
        var help: String? = nil
        /// Can name a sample, so a screenshot covers the row outright.
        var namesASample = false
        /// Where the value holds CIGARs, written in their operations' colours.
        var cigars: CigarPlace? = nil
    }

    let rows: [Row]
    /// Where a value starts: the label's column and the gap after it.
    var labelWidth: CGFloat = 84
    var labelSize: CGFloat = 10
    var valueSize: CGFloat = 11
    var spacing: CGFloat = 4
    var labelColour = Theme.dimText
    var valueColour = Theme.text

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        SelectableText(text)
    }

    private var text: TextBuilder {
        var built = TextBuilder()
        for (index, row) in rows.enumerated() {
            // A value of words wraps between them. One long run, such as a
            // read group or an XA tag, wraps anywhere: wrapped at words, it
            // went down whole to the line under its label.
            // At Interface size, as the labels are set.
            let column = labelWidth * Theme.uiScale
            built.paragraph = TextBuilder.paragraph(tabs: [column], indent: column, after: spacing,
                                                    wrapsWords: row.value.contains(" "))
            let start = built.length
            built.add(row.label + "\t", Fonts.system(labelSize), labelColour, help: row.help)
            if let place = row.cigars {
                built.addCigars(row.value, Fonts.monospaced(valueSize), valueColour, at: place, help: row.help)
            } else {
                built.add(row.value, Fonts.monospaced(valueSize), valueColour, value: true, help: row.help)
            }
            if row.namesASample { built.mark(NSRange(location: start, length: built.length - start)) }
            if index < rows.count - 1 { built.newline() }
        }
        return built
    }
}

/// Lines that do not wrap, as read only text that scrolls sideways, such as
/// a SAM record or a table. A drag scrolls on past the edge as it selects,
/// where SwiftUI's text in a scroll view stopped at the edge.
struct SidewaysText: NSViewRepresentable {
    let text: NSAttributedString
    var onLink: ((String) -> Void)? = nil

    /// One line of tab separated fields, each a run a double click takes whole.
    /// A SAM record's, `sam`, has its CIGAR and its MC, SA and XA tags'
    /// written in their operations' colours.
    init(fields line: String, size: CGFloat, sam: Bool = false) {
        var built = TextBuilder()
        // Tab stops all the way along: past the last of the standard twelve,
        // a tab broke the line.
        built.paragraph = TextBuilder.paragraph()
        for (index, field) in line.split(separator: "\t", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { built.add("\t", Fonts.monospaced(size)) }
            if sam, let place = Self.cigars(in: String(field), at: index) {
                built.addCigars(String(field), Fonts.monospaced(size), at: place)
            } else {
                built.add(String(field), Fonts.monospaced(size), value: true)
            }
        }
        text = built.text
    }

    /// Where a SAM record's field holds CIGARs: its sixth, and the MC, SA and
    /// XA tags, their names written plain.
    private static func cigars(in field: String, at index: Int) -> CigarPlace? {
        if index == 5 { return .whole }
        guard index >= 11, field.count > 5, field.dropFirst(2).hasPrefix(":Z:") else { return nil }
        return CigarPlace.of(tag: String(field.prefix(2)))
    }

    init(_ built: TextBuilder, onLink: ((String) -> Void)? = nil) {
        text = built.text
        self.onLink = onLink
    }

    func makeNSView(context: Context) -> NSScrollView {
        let view = PlainCopyTextView(usingTextLayoutManager: false)
        view.readOnly()
        view.delegate = context.coordinator
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                   height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 0, height: 3)
        let scroll = SidewaysScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onLink = onLink
        guard let view = scroll.documentView as? NSTextView else { return }
        // Setting it again drops a selection, so only a change does.
        let stamp = TextStamp(text: text, ranges: [], theme: Theme.mode)
        guard context.coordinator.stamp != stamp else { return }
        context.coordinator.stamp = stamp
        context.coordinator.measure.setAttributedString(text)
        view.textStorage?.setAttributedString(text)
        view.sizeToFit()
    }

    /// As tall as its lines, and a sideways scroller where one takes room.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let used = context.coordinator.size(width: CGFloat.greatestFiniteMagnitude)
        let scroller = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ceil(used.width)
        return CGSize(width: width, height: ceil(used.height) + 6 + scroller)
    }

    func makeCoordinator() -> TextCoordinator { TextCoordinator() }
}

private struct WrappingText: NSViewRepresentable {
    let text: NSAttributedString
    let ranges: [NSRange]
    let onLink: ((String) -> Void)?
    @Binding var places: [CGRect]

    func makeNSView(context: Context) -> PlainCopyTextView {
        // TextKit 1, whose layout manager finds where a range lies.
        let view = PlainCopyTextView(usingTextLayoutManager: false)
        view.readOnly()
        view.delegate = context.coordinator
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        return view
    }

    func updateNSView(_ view: PlainCopyTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onLink = onLink
        let binding = $places
        coordinator.report = { rects in
            // Told after the update, as state is not to change during one.
            DispatchQueue.main.async { if binding.wrappedValue != rects { binding.wrappedValue = rects } }
        }
        view.onResize = { [weak coordinator] view in coordinator?.place(in: view) }
        // Setting it again drops a selection, so only a change does.
        let stamp = TextStamp(text: text, ranges: ranges, theme: Theme.mode)
        guard coordinator.stamp != stamp else { return }
        coordinator.stamp = stamp
        coordinator.ranges = ranges
        coordinator.measure.setAttributedString(text)
        view.textStorage?.setAttributedString(text)
        coordinator.place(in: view)
    }

    /// The height the text takes at the width offered, measured apart from
    /// the view, so asking leaves the view's own layout as it is.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlainCopyTextView, context: Context) -> CGSize? {
        let offered = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let used = context.coordinator.size(width: offered ?? 10_000)
        return CGSize(width: offered ?? ceil(used.width), height: ceil(used.height))
    }

    func makeCoordinator() -> TextCoordinator { TextCoordinator() }
}

struct TextStamp: Equatable {
    let text: NSAttributedString
    let ranges: [NSRange]
    let theme: ThemeMode
}

@MainActor
final class TextCoordinator: NSObject, NSTextViewDelegate {
    var stamp: TextStamp?
    var ranges: [NSRange] = []
    var onLink: ((String) -> Void)?
    var report: ([CGRect]) -> Void = { _ in }
    let measure = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer()

    override init() {
        super.init()
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        measure.addLayoutManager(layout)
    }

    func size(width: CGFloat) -> CGSize {
        container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).size
    }

    /// Where each range lies in the view, at its width now.
    func place(in view: NSTextView) {
        guard let layout = view.layoutManager, let container = view.textContainer else { return }
        layout.ensureLayout(for: container)
        report(ranges.map { characters in
            let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            return layout.boundingRect(forGlyphRange: glyphs, in: container).integral
        })
    }

}

/// Read only text whose Copy is plain, so a value pastes as it reads, not in
/// the pane's fonts and colours.
final class PlainCopyTextView: NSTextView {
    var onResize: ((NSTextView) -> Void)?

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// Writes the plain text itself: AppKit's own writes it only under the
    /// old pasteboard name, so asked for `.string` it declared the type and
    /// wrote nothing, and Copy left the clipboard empty.
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return super.writeSelection(to: pboard, type: type) }
        let text = selectedRanges.map { (string as NSString).substring(with: $0.rangeValue) }.joined(separator: "\n")
        return pboard.setString(text, forType: .string)
    }

    /// A double click takes a whole value, where a word stopped at a comma
    /// or a colon: half of a position.
    override func selectionRange(forProposedRange proposed: NSRange,
                                 granularity: NSSelectionGranularity) -> NSRange {
        guard granularity == .selectByWord, let storage = textStorage, proposed.location < storage.length else {
            return super.selectionRange(forProposedRange: proposed, granularity: granularity)
        }
        func word(at index: Int) -> NSRange {
            var run = NSRange()
            if storage.attribute(.rexValue, at: index, longestEffectiveRange: &run,
                                 in: NSRange(location: 0, length: storage.length)) != nil {
                return run
            }
            return super.selectionRange(forProposedRange: NSRange(location: index, length: 0), granularity: .selectByWord)
        }
        let last = min(storage.length - 1, max(proposed.location, NSMaxRange(proposed) - 1))
        return NSUnionRange(word(at: proposed.location), word(at: last))
    }

    /// A click on a run marked to go somewhere goes there, once the button
    /// is up and nothing was selected: a drag from it selects, as from any
    /// other text, and a double click takes the value.
    override func mouseDown(with event: NSEvent) {
        let link = event.clickCount == 1 ? link(at: convert(event.locationInWindow, from: nil)) : nil
        super.mouseDown(with: event)
        if let link, selectedRange().length == 0 { (delegate as? TextCoordinator)?.onLink?(link) }
    }

    private func link(at point: NSPoint) -> String? {
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage,
              storage.length > 0 else { return nil }
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: local, in: container)
        guard layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local)
        else { return nil }
        return storage.attribute(.rexLink, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? String
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onResize?(self)
    }

    func readOnly() {
        isEditable = false
        isSelectable = true
        drawsBackground = false
        smartInsertDeleteEnabled = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
    }
}

/// Scrolls sideways only, handing an up or down scroll on to the pane it
/// sits in, which would otherwise stop scrolling under the pointer.
private final class SidewaysScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
