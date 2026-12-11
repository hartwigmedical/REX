import SwiftUI
import AppKit
import GBCore
import Perception

// The parts every panel, card and sheet is built from, so the same thing
// looks and acts the same wherever it is: a panel's frame, a card, a field,
// a heading, a note, a warning, a tag, the copy, info and close buttons.
// Text is set by what it says rather than by size and colour, and in the
// theme's colours. SheetFrame, beside it, is a sheet's.

// MARK: - Text and cards

extension View {
    /// A heading over a group of controls, a card or a column: small,
    /// semibold and dim, as a panel's own title is.
    func panelHeading(size: CGFloat = 9) -> some View {
        font(.ui(size: size, weight: .semibold)).foregroundStyle(Theme.swiftUIDim)
    }

    /// What explains, counts or qualifies what is beside it, dim in the
    /// theme's colour: `.secondary` kept the system's grey in Matrix, and
    /// was a second grey beside the theme's in light and dark.
    func panelNote(size: CGFloat = 10, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        font(.ui(size: size, weight: weight, design: design)).foregroundStyle(Theme.swiftUIDim)
    }

    /// Something to put right before going on, in the theme's amber.
    func panelWarning(size: CGFloat = 10, weight: Font.Weight = .regular) -> some View {
        font(.ui(size: size, weight: weight)).foregroundStyle(Theme.swiftUIWarning)
    }

    /// A word set off as a tag beside what it qualifies, as PASS, Driver or
    /// GRCh38: small and bold, in its colour on a wash of the same.
    func panelTag(_ tint: Color) -> some View {
        font(.ui(size: 9, weight: .bold))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: Capsule())
    }

    /// Text cut short to fit `lines`, kept within its frame. Selected, as a
    /// panel's or a sheet's words can be, SwiftUI lays it out whole, and it
    /// ran over whatever sat beside it.
    func cutShort(_ mode: Text.TruncationMode = .tail, lines: Int = 1) -> some View {
        lineLimit(lines).truncationMode(mode).clipped()
    }

    /// What a card is drawn on: the card colour, rounded, with a hairline
    /// edge, the same in every panel and sheet.
    func cardChrome(cornerRadius: CGFloat = 6) -> some View {
        background(Theme.swiftUICard, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.swiftUIGrid))
    }
}

// MARK: - Shared pieces

/// Copies a value and briefly confirms, so it is obvious the click registered.
struct CopyButton: View {
    /// Built on click, not on every render. Passing the string by value meant
    /// a panel rebuilt its whole copyable form each time anything redrew,
    /// which for the log is thousands of lines joined for nothing.
    let make: () -> String
    var label: String = "Copy"
    /// Shown beside the icon, for a copy that should be seen, not found.
    var title: String?
    @State private var copied = false

    init(value: @autoclosure @escaping () -> String, label: String = "Copy", title: String? = nil) {
        self.make = value
        self.label = label
        self.title = title
    }

    init(label: String = "Copy", title: String? = nil, _ make: @escaping () -> String) {
        self.make = make
        self.label = label
        self.title = title
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(make(), forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        } label: {
            if let title {
                Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.ui(size: 11, weight: .medium))
                    .foregroundStyle(copied ? Theme.swiftUIHealthy : Theme.swiftUIText)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Theme.swiftUICard, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.swiftUIGrid))
                    .contentShape(Capsule())
            } else {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.ui(size: 10))
                    .foregroundStyle(copied ? Theme.swiftUIHealthy : Theme.swiftUIDim)
            }
        }
        .buttonStyle(.plain)
        .help(label)
    }
}

/// Chips that wrap to as many lines as they need, every one the same shape
/// and size.
struct WrappingChips: View {
    let items: [String]

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        FlowLayout(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Text(item)
                    .font(.ui(size: 9))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.swiftUIGrid.opacity(0.7), in: Capsule())
                    .foregroundStyle(Theme.swiftUIText)
                    .fixedSize()
            }
        }
    }
}

/// Lays subviews out left to right, wrapping when the row runs out of width.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? x, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }

    /// The first line's text baseline, so a heading beside wrapped chips
    /// lines up with their first line rather than the bottom of them all.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .firstTextBaseline, let first = subviews.first else { return nil }
        return first.dimensions(in: .unspecified)[.firstTextBaseline]
    }
}

/// Panel chrome: a title row and scrolling body. What sits beside the title
/// and above the scroll is of its own type, not an `AnyView`, so a change in
/// it is told apart from the rest rather than rebuilding all of it.
struct PanelFrame<Trailing: View, Pinned: View, Content: View>: View {
    let title: String
    let trailing: Trailing
    /// Controls kept under the title, above what scrolls.
    let pinned: Pinned
    /// What the close mark does, when more than closing the panel.
    var onClose: (() -> Void)?
    @ViewBuilder var content: () -> Content

    init(title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder pinned: () -> Pinned,
         onClose: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.trailing = trailing()
        self.pinned = pinned()
        self.onClose = onClose
        self.content = content
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title.uppercased()).panelHeading()
                Spacer()
                trailing
                // Closes the panel, as clicking its letters on the rail again does.
                CloseMark(label: "Close the panel", help: "Close") {
                    if let onClose { onClose() } else { NotificationCenter.default.post(name: .rexShowPanel, object: nil) }
                }
                .tourTarget("panel:close")
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)

            if Pinned.self != EmptyView.self { pinned.padding(.horizontal, 14).padding(.bottom, 8) }

            Divider().overlay(Theme.swiftUIGrid)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
        // Every word a panel shows selects and copies, as a document's does;
        // a button's or a menu's label keeps its click.
        .textSelection(.enabled)
        .background(Theme.swiftUIPanel)
    }
}

extension PanelFrame where Pinned == EmptyView {
    init(title: String, @ViewBuilder trailing: () -> Trailing, onClose: (() -> Void)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, trailing: trailing, pinned: { EmptyView() }, onClose: onClose, content: content)
    }
}

extension PanelFrame where Trailing == EmptyView, Pinned == EmptyView {
    init(title: String, onClose: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, pinned: { EmptyView() }, onClose: onClose, content: content)
    }
}

/// Where the scroller it sits in has scrolled to, from the top, told at each
/// scroll by AppKit's own clip view: SwiftUI's geometry of what scrolls was
/// not told of a scroll, so rows built for what is in sight lagged behind it.
struct ScrollOffsetReader: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> OffsetView { OffsetView(onScroll: onScroll) }
    func updateNSView(_ view: OffsetView, context: Context) { view.onScroll = onScroll }

    final class OffsetView: NSView {
        var onScroll: (CGFloat) -> Void
        private weak var clip: NSClipView?
        private var telling = false

        init(onScroll: @escaping (CGFloat) -> Void) {
            self.onScroll = onScroll
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        // A selector's observer goes with the view, so nothing is left to undo.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
            clip = window == nil ? nil : enclosingScrollView?.contentView
            guard let clip else { return }
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
            scrolled()
        }

        /// Told once a turn of the run loop, with where it is by then: a
        /// scroller laid out passes through places it never shows, and a
        /// change of state in the middle of SwiftUI's own layout was lost.
        @objc private func scrolled() {
            guard !telling else { return }
            telling = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                telling = false
                guard let clip else { return }
                let height = clip.documentView?.frame.height ?? 0
                onScroll(max(0, clip.isFlipped ? clip.bounds.minY : height - clip.bounds.maxY))
            }
        }
    }
}

/// How many of something wait over the control that shows them, as the
/// problems on the rail and the errors in the log: white on its colour.
struct CountBadge: View {
    let count: Int
    let tint: Color

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        Text("\(count)")
            .font(.ui(size: 8, weight: .bold))
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(tint, in: Capsule())
            .foregroundStyle(.white)
    }
}

/// The mark at the right of a title row that closes what it heads.
struct CloseMark: View {
    let label: String
    let help: String
    let action: () -> Void

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.ui(size: 9, weight: .semibold))
                .frame(width: 16 * Theme.uiScale, height: 16 * Theme.uiScale).contentShape(Rectangle())
                .accessibilityLabel(label)
        }
        .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
        .help(help)
    }
}

@MainActor
/// Sorts the rows again at the line, or the view's centre, where it is now,
/// which choosing the sort already chosen cannot do.
struct SortAgainButton: View {
    let model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        Button { model.resort() } label: {
            Image(systemName: "arrow.clockwise").font(.ui(size: 10, weight: .semibold))
                .accessibilityLabel("Sort again")
        }
        .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
        .help("Sort again at the line, or the centre of the view, where it is now" + KeyCommand.hint("sortAgain"))
        .tourTarget("sortAgain")
    }
}

@MainActor
/// A small circled i that reveals an explanation on click.
///
/// Explanations used to sit under every control as a grey paragraph, which
/// made a panel read as a wall of caveats and buried the controls themselves.
/// The detail is still there for anyone who wants it, one click away.
struct InfoButton: View {
    let text: String
    /// A table under the text, its first row the headings; **bold** marks a
    /// cell out.
    var table: [[String]] = []
    /// Wider than a table's 380 points, and scrolled past `maxHeight`, for a
    /// long list such as the words an expression takes.
    var width: CGFloat?
    var maxHeight: CGFloat?
    /// Where the popover's arrow points from: to the side, for one too wide
    /// to open under a button at a panel's edge.
    var arrowEdge: Edge = .bottom
    @State private var showing = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "info.circle").font(.ui(size: 10))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.swiftUIDim)
        .popover(isPresented: $showing, arrowEdge: arrowEdge) {
            if let maxHeight {
                ScrollView { explanation }.frame(maxHeight: maxHeight * Theme.uiScale)
            } else {
                explanation
            }
        }
    }

    @ViewBuilder private var explanation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.ui(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            if !table.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    ForEach(table.indices, id: \.self) { row in
                        GridRow {
                            ForEach(table[row].indices, id: \.self) { column in
                                Text(LocalizedStringKey(table[row][column]))
                                    .font(.ui(size: 10, weight: row == 0 ? .semibold : .regular))
                            }
                        }
                        if row == 0 { Divider() }
                    }
                }
            }
        }
        .frame(width: (width ?? (table.isEmpty ? 260 : 380)) * Theme.uiScale, alignment: .leading)
        .padding(12)
        .textSelection(.enabled)
    }
}

@MainActor
/// `titleIsAName` keeps a file's name as it is spelt, where upper case
/// misstated it, and covers it in a screenshot, as it can name a sample.
func panelCard<Content: View>(_ title: String,
                              info: String = "",
                              titleIsAName: Bool = false,
                              copyValue: @autoclosure @escaping () -> String? = nil,
                              @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 5) {
            Text(titleIsAName ? title : title.uppercased()).panelHeading()
                .cutShort(.middle)
                .modifier(SampleNameIf(titleIsAName))
            if !info.isEmpty { InfoButton(text: info) }
            Spacer()
            // Evaluated only when the button is pressed.
            if copyValue() != nil {
                CopyButton(label: "Copy \(title.lowercased())") { copyValue() ?? "" }
            }
        }
        VStack(alignment: .leading, spacing: 4) { content() }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardChrome()
    }
}

@MainActor
extension View {
    /// A menu picker with its label at the size of its card's other labels,
    /// where its own came out a size larger than all of them. A width sets
    /// the labels of several in a column, so their pickers line up.
    func pickerLabel(_ label: String, width: CGFloat? = nil) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.ui(size: 11)).fixedSize()
                .frame(width: width.map { $0 * Theme.uiScale }, alignment: .leading)
            labelsHidden()
            Spacer(minLength: 0)
        }
    }
}

/// Controls with a heading before them, the headings of several rows in a
/// column of their own, as a field's labels are. Controls that wrap take
/// `.firstTextBaseline`, the heading level with their first line.
@MainActor
func headedRow<Content: View>(_ heading: String, width: CGFloat = 76, alignment: VerticalAlignment = .center,
                              @ViewBuilder _ content: () -> Content) -> some View {
    HStack(alignment: alignment, spacing: 6) {
        Text(heading).panelHeading()
            .frame(width: width * Theme.uiScale, alignment: .leading)
        content()
    }
}

@MainActor
func panelField(_ label: String, _ value: String, wraps: Bool = false) -> some View {
    HStack(alignment: .top, spacing: 8) {
        Text(label).panelNote()
            .frame(width: 76 * Theme.uiScale, alignment: .leading)
        Text(value)
            .font(.ui(size: 11, design: .monospaced))
            .foregroundStyle(Theme.swiftUIText)
            .textSelection(.enabled)
            .cutShort(.middle, lines: wraps ? 4 : 1)
            .fixedSize(horizontal: false, vertical: wraps)
        Spacer(minLength: 0)
    }
}

/// A plain grouped number, for values that are not coordinates.
@MainActor
func grouped(_ value: Int) -> String { Coordinates.grouped(value) }

/// A coordinate held internally as 0-based, printed in the chosen base.
@MainActor
func coordinate(_ zeroBased: Int) -> String { Coordinates.format(zeroBased) }

/// Show, Hide or Only, as a segmented control drawn in the theme: the one
/// picked raised on the card's colour, Only in the chips' green.
struct ChoiceSegments: View {
    @Binding var choice: ReadRules.Filter.Choice
    /// What the choice is for, for VoiceOver.
    let name: String

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        HStack(spacing: 2) {
            ForEach(ReadRules.Filter.Choice.allCases, id: \.self) { option in
                let picked = choice == option
                Button { choice = option } label: {
                    Text(option.title)
                        .font(.ui(size: 10, weight: .medium))
                        .foregroundStyle(picked ? (option == .only ? Theme.swiftUIChipText : Theme.swiftUIText)
                                                : Theme.swiftUIDim)
                        .padding(.horizontal, 7 * Theme.uiScale)
                        .padding(.vertical, 2 * Theme.uiScale)
                        .background(RoundedRectangle(cornerRadius: 4)
                            .fill(picked ? (option == .only ? Theme.swiftUIChipFill : Theme.swiftUICard) : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 4)
                            .stroke(picked ? (option == .only ? Theme.swiftUIChipEdge : Theme.swiftUIGrid) : Color.clear,
                                    lineWidth: 0.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(name): \(option.title)")
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.swiftUIGrid.opacity(0.55)))
        .fixedSize()
    }
}

extension ReadRules.Filter.Choice {
    var title: String {
        switch self {
        case .show: "Show"
        case .hide: "Hide"
        case .only: "Only"
        }
    }
}
