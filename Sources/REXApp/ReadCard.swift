import AppKit
import SwiftUI
import Perception
import GBCore

/// Hover's card: the read the pointer rests on, beside the pointer, as IGV's
/// popup shows one. What a click opens in the Read pane, in brief: where it
/// is, MAPQ, strand and CIGAR, its clips and flags, its mate, its other
/// alignments, its tags, the base under the pointer, and its bases and
/// qualities. It never takes a click, nor the keyboard.
@MainActor
final class ReadCard: NSPanel {
    /// The read's record, and what its bases are drawn against.
    struct Content {
        let detail: ReadDetail
        let reference: ReadReference?
        let lowQuality: Int
        let topQuality: Int
    }

    @MainActor @Perceptible final class Shown {
        var content: Content?
        var point: ReadPoint?
    }

    private static var shared: ReadCard?
    private let shown = Shown()
    private let host: NSHostingView<ReadCardView>

    private init() {
        host = NSHostingView(rootView: ReadCardView(shown: shown))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        ignoresMouseEvents = true
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static var isShowing: Bool { shared?.isVisible ?? false }

    /// The card as drawn, for a tour to keep.
    static var view: NSView? { isShowing ? shared?.contentView : nil }

    /// The card for `content`, beside `pointer` in screen points, on
    /// whichever side keeps it on the screen.
    static func show(_ content: Content, point: ReadPoint?, at pointer: NSPoint, over parent: NSWindow) {
        let panel = shared ?? ReadCard()
        shared = panel
        panel.shown.content = content
        panel.shown.point = point
        panel.place(at: pointer, over: parent)
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    /// The card kept beside the pointer, and on the same read the base
    /// under it.
    static func follow(to pointer: NSPoint, point: ReadPoint?, over parent: NSWindow) {
        guard let panel = shared, panel.isVisible else { return }
        if panel.shown.point != point { panel.shown.point = point }
        panel.place(at: pointer, over: parent)
    }

    /// The card kept beside the pointer, saying what it says.
    static func follow(to pointer: NSPoint, over parent: NSWindow) {
        guard let panel = shared, panel.isVisible else { return }
        panel.place(at: pointer, over: parent)
    }

    static func hide() {
        guard let panel = shared, panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func place(at pointer: NSPoint, over parent: NSWindow) {
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let room = parent.screen?.visibleFrame ?? parent.frame
        var origin = NSPoint(x: pointer.x + 16, y: pointer.y - 18 - size.height)
        if origin.x + size.width > room.maxX - 4 { origin.x = pointer.x - 16 - size.width }
        if origin.y < room.minY + 4 { origin.y = pointer.y + 18 }
        setFrame(NSRect(origin: origin, size: size), display: true)
        invalidateShadow()
    }
}

/// What the card says, label and value, in the panels' own type and colours.
struct ReadCardView: View {
    let shown: ReadCard.Shown

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        if let content = shown.content {
            let read = content.detail
            VStack(alignment: .leading, spacing: 4) {
                Text(read.name + (read.pairEnd.isEmpty ? "" : " " + read.pairEnd))
                    .font(.ui(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.swiftUIText)
                    .lineLimit(1).truncationMode(.middle)
                    .namesASample()
                if let base = base(of: read, at: shown.point) {
                    baseRow(base, lowQuality: content.lowQuality)
                    // Where the base is, as a value, as IGV's popup gives it.
                    line("Location", base.place)
                }
                line("Place", "\(read.contig):\(Coordinates.format(read.position))–\(Coordinates.format(read.endPosition - 1)) "
                     + "\(read.isReverse ? "−" : "+") · \(Coordinates.grouped(read.endPosition - read.position)) bp")
                HStack(spacing: 14) {
                    cell("MAPQ", "\(read.mappingQuality)")
                    cell("Strand", read.isReverse ? "reverse" : "forward")
                    cell("Kind", read.isSupplementary ? "supplementary" : read.isSecondary ? "secondary" : "primary")
                    if let insert = read.insert { cell("Insert", insert.value) }
                }
                line("CIGAR", CigarText.attributed(read.cigar))
                if read.leadingSoftClip > 0 || read.trailingSoftClip > 0 {
                    line("Clips", "left \(read.leadingSoftClip), right \(read.trailingSoftClip)")
                }
                line("Flags", "\(read.flag): " + read.flagSummary.joined(separator: ", "))
                if let mate = mate(of: read) { line("Mate", mate) }
                if !read.supplementaryAlignments.isEmpty { line("Others", others(of: read)) }
                let tags = read.tags.filter { $0.0 != "SA" }
                if !tags.isEmpty { line("Tags", tagsText(tags)) }
                if !read.qualities.isEmpty {
                    QualityStrip(sequence: Array(read.sequence.utf8), qualities: read.qualities, places: read.basePlaces,
                                 reference: content.reference, reverse: read.isReverse, lowQuality: content.lowQuality,
                                 topQuality: content.topQuality, marked: marked(at: shown.point),
                                 t0: UltimaTags.perBase(read.tags).t0)
                }
            }
            .padding(10)
            .frame(width: 340 * Theme.uiScale, alignment: .leading)
            .background(Theme.swiftUIPanel, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.swiftUIGrid, lineWidth: 1))
        }
    }

    private func line(_ label: String, _ value: String) -> some View {
        line(label, AttributedString(value))
    }

    /// The read's first three other alignments, each a line, its CIGAR in
    /// its operations' colours.
    private func others(of read: ReadDetail) -> AttributedString {
        let others = read.supplementaryAlignments
        var lines = AttributedString()
        for (index, other) in others.prefix(3).enumerated() {
            lines += AttributedString((index > 0 ? "\n" : "")
                                      + "\(other.contig):\(Coordinates.format(other.position - 1)) (\(other.strand)) ")
            lines += CigarText.attributed(other.cigar)
            lines += AttributedString(" MAPQ \(other.mappingQuality)")
        }
        return lines + AttributedString(others.count > 3 ? "\nand \(others.count - 3) more" : "")
    }

    /// The tags, each value cut short at 24, MC's, SA's and XA's CIGARs in
    /// their operations' colours.
    private func tagsText(_ tags: [(String, String)]) -> AttributedString {
        var text = AttributedString()
        for (index, tag) in tags.enumerated() {
            let value = tag.1.count > 24 ? String(tag.1.prefix(24)) + "…" : tag.1
            text += AttributedString((index > 0 ? " · " : "") + tag.0 + " ")
            text += CigarPlace.of(tag: tag.0).map { CigarText.attributed(value, at: $0) } ?? AttributedString(value)
        }
        return text
    }

    /// A line whose runs may carry colours of their own, as a CIGAR's.
    private func line(_ label: String, _ value: AttributedString) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).panelNote(size: 9.5)
                .frame(width: 50 * Theme.uiScale, alignment: .leading)
            Text(value)
                .font(.ui(size: 10, design: .monospaced))
                .foregroundStyle(Theme.swiftUIText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func cell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).panelNote(size: 9)
            Text(value).font(.ui(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(Theme.swiftUIText)
        }
    }

    /// Its mate's place and strand, and the pair's orientation as IGV writes
    /// it, F1R2: each read's strand and number, leftmost first. The insert
    /// has its own cell, beside MAPQ.
    private func mate(of read: ReadDetail) -> String? {
        guard read.isPaired else { return nil }
        guard let mate = read.mappedMate else { return "unmapped" }
        let mateReverse = read.isMateReverse
        var text = "\(mate.contig):\(Coordinates.format(mate.position)) \(mateReverse ? "−" : "+")"
        // A supplementary is a piece of its read: the pair's orientation is
        // its primary's, not worked out from the piece.
        guard !read.isSupplementary else { return text }
        if let orientation = read.pairOrientation { text += " · " + orientation }
        return text
    }

    /// What is under the pointer: the base and its quality, a deletion, or
    /// the bases inserted, and where. On an Ultima read, a base's tp and t0
    /// too, and a deletion's quality as its mark is drawn.
    struct Under {
        let call: String
        let quality: Int?
        let place: String
        var tp: Int?
        var t0: Int?
        /// Several bases inserted, the first 8, each with its quality.
        var inserted: [(base: String, quality: Int?)]?
        /// How many more were inserted than are shown.
        var more = 0
    }

    /// The read's bases under the pointer, by offset, for the strip to point
    /// at; none for a deletion, which has no base in the read.
    private func marked(at point: ReadPoint?) -> Range<Int>? {
        switch point {
        case .base(_, let offset, _): offset..<offset + 1
        case .insertion(_, let offset, let length): offset..<offset + max(1, length)
        case .deletion, nil: nil
        }
    }

    private func base(of read: ReadDetail, at point: ReadPoint?) -> Under? {
        let bases = Array(read.sequence.utf8)
        // 0xFF is a base with no quality.
        let qualities = read.qualities.map { $0 == 0xFF ? nil : $0 }
        let ultima = UltimaTags.isUltima(read.tags)
        let perBase = UltimaTags.perBase(read.tags)
        func value(_ values: [Int], _ offset: Int) -> Int? { values.indices.contains(offset) ? values[offset] : nil }
        switch point {
        case .base(let position, let offset, let clipped):
            guard bases.indices.contains(offset) else { return nil }
            return Under(call: String(UnicodeScalar(bases[offset])),
                         quality: qualities.indices.contains(offset) ? qualities[offset].map(Int.init) : nil,
                         place: "\(read.contig):\(Coordinates.format(position))" + (clipped ? ", clipped" : ""),
                         tp: value(perBase.tp, offset), t0: value(perBase.t0, offset))
        case .deletion(let position):
            // The read's base after the deletion gives its quality.
            let next = read.basePlaces.firstIndex { if case .aligned(let at) = $0 { at > position } else { false } }
            let quality = ultima ? next.flatMap { next in
                IndelQuality.deletion(quality: qualities.indices.contains(next) ? qualities[next] : nil,
                                      t0: value(perBase.t0, next).map { UInt8(clamping: $0) })
            } : nil
            return Under(call: "–", quality: quality, place: "\(read.contig):\(Coordinates.format(position)), deleted")
        case .insertion(let after, let offset, let length):
            guard bases.indices.contains(offset) else { return nil }
            return Self.insertion(bases, qualities, at: offset..<min(bases.count, offset + length),
                                  place: "inserted after \(read.contig):\(Coordinates.format(after))")
        case nil:
            return nil
        }
    }

    /// An insertion, on any read: one base with its quality beside it, as a
    /// base has, or several, the first 8 each with its own, and how many more;
    /// the letters alone when none has a quality.
    static func insertion(_ bases: [UInt8], _ qualities: [UInt8?], at range: Range<Int>, place: String) -> Under {
        let letters = range.map { String(UnicodeScalar(bases[$0])) }
        let each = range.map { qualities.indices.contains($0) ? qualities[$0].map(Int.init) : nil }
        if letters.count > 1, each.contains(where: { $0 != nil }) {
            let shown = min(letters.count, 8)
            return Under(call: letters.joined(), quality: nil, place: place,
                         inserted: zip(letters.prefix(shown), each.prefix(shown)).map { (base: $0, quality: $1) },
                         more: letters.count - shown)
        }
        let call = letters.joined()
        return Under(call: call.count > 8 ? String(call.prefix(8)) + "…" : call,
                     quality: letters.count == 1 ? each[0] : nil, place: place)
    }

    /// The base under the pointer, large, and its quality beside it, in the
    /// warning colour below the low quality set in Settings: what a look at
    /// one base is for. Several bases inserted stand each over its quality.
    /// An Ultima read's tp and t0 follow, t0 in the warning colour below
    /// Redux's weak line. Where it is follows, in a line of its own.
    private func baseRow(_ under: Under, lowQuality: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let inserted = under.inserted {
                insertedRow(inserted, more: under.more, lowQuality: lowQuality)
            } else {
                Text(under.call)
                    .font(.ui(size: 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.swiftUIText)
            }
            if let quality = under.quality {
                Text("Q\(quality)")
                    .font(.ui(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(quality < lowQuality ? Theme.swiftUIWarning : Theme.swiftUIText)
            }
            if let tp = under.tp {
                named("tp", tp > 0 ? "+\(tp)" : tp < 0 ? "−\(-tp)" : "0", weak: false)
            }
            if let t0 = under.t0 {
                named("t0", "\(t0)", weak: t0 < UltimaTags.weakT0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Theme.swiftUIChipFill.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }

    /// A value in the base row with its name before it, small and dim.
    private func named(_ name: String, _ value: String, weak: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(name)
                .font(.ui(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.swiftUIDim)
            Text(value)
                .font(.ui(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(weak ? Theme.swiftUIWarning : Theme.swiftUIText)
        }
    }

    /// Several bases inserted, each over its quality, a small Q starting the
    /// line of numbers and a number in the warning colour below the low
    /// quality; then how many more there are than are shown.
    private func insertedRow(_ inserted: [(base: String, quality: Int?)], more: Int, lowQuality: Int) -> some View {
        HStack(alignment: .center, spacing: 6) {
            insertedColumn(" ", "Q", Theme.swiftUIDim, weight: .medium)
            ForEach(Array(inserted.enumerated()), id: \.offset) { _, each in
                insertedColumn(each.base, each.quality.map(String.init) ?? "–",
                               (each.quality ?? lowQuality) < lowQuality ? Theme.swiftUIWarning : Theme.swiftUIText,
                               weight: .semibold)
            }
            if more > 0 {
                Text("… \(more) more")
                    .font(.ui(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.swiftUIDim)
            }
        }
    }

    private func insertedColumn(_ base: String, _ quality: String, _ colour: Color, weight: Font.Weight) -> some View {
        VStack(spacing: 0) {
            Text(base)
                .font(.ui(size: 20, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.swiftUIText)
            Text(quality)
                .font(.ui(size: 11, weight: weight, design: .monospaced))
                .foregroundStyle(colour)
        }
    }
}
