import SwiftUI
import Perception
import GBCore

/// A read's bases 5′ to 3′, each a bar as tall as its quality: grey, amber below Q30 and red below the low-quality
/// line, fainter where clipped and purple where inserted, with a dot in the base's colour over each that differs from
/// the reference, and an arrow over the bases the pointer rests on, where it rests on the read.
struct QualityStrip: View {
    let sequence: [UInt8]
    let qualities: [UInt8]
    let places: [BasePlace]
    let reference: ReadReference?
    let reverse: Bool
    let lowQuality: Int
    var topQuality = 41
    /// The bases under the pointer, by their offset in the read as stored.
    var marked: Range<Int>?
    /// An Ultima read's t0, a value a base as stored, drawn in a lane of its
    /// own under the qualities; none for any other read.
    var t0: [Int] = []
    @State private var hovered: Int?

    /// Room over the bars for the arrow, so it never hides a mismatch's dot.
    private var arrowRoom: CGFloat { marked == nil ? 0 : 6 }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 2) {
            lane("Q") {
                GeometryReader { geometry in
                    Canvas { context, size in draw(in: &context, size: size) }
                        .contentShape(Rectangle())
                        .onContinuousHover { hover($0, width: geometry.size.width) }
                }
                .frame(height: 34 * Theme.uiScale + arrowRoom)
            }
            .accessibilityLabel("Base qualities, \(summary)")
            if !t0.isEmpty {
                lane("t0") {
                    GeometryReader { geometry in
                        Canvas { context, size in drawT0(in: &context, size: size) }
                            .contentShape(Rectangle())
                            .onContinuousHover { hover($0, width: geometry.size.width) }
                    }
                    .frame(height: 20 * Theme.uiScale)
                }
                .padding(.top, 3)
                .accessibilityLabel("t0, \(t0Summary)")
            }
            HStack(spacing: 6) {
                Text("5′").panelNote(size: 9)
                Spacer()
                Text(caption).panelNote(size: 9, design: .monospaced)
                Spacer()
                Text("3′").panelNote(size: 9)
            }
        }
    }

    /// A lane of the strip, named at its left once there is more than one.
    @ViewBuilder private func lane<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        if t0.isEmpty {
            content()
        } else {
            HStack(spacing: 4) {
                Text(name).panelNote(size: 9, design: .monospaced)
                    .frame(width: 12 * Theme.uiScale, alignment: .leading)
                content()
            }
        }
    }

    /// The base under the pointer, by its cycle along a lane `width` wide.
    private func hover(_ phase: HoverPhase, width: CGFloat) {
        switch phase {
        case .active(let point):
            let cycle = Int(point.x / max(1, width) * CGFloat(qualities.count))
            hovered = qualities.indices.contains(cycle) ? offset(ofCycle: cycle) : nil
        case .ended:
            hovered = nil
        }
    }

    enum Kind: Equatable {
        case match
        case mismatch(reference: UInt8)
        case clipped
        case inserted
    }

    func kind(_ offset: Int) -> Kind {
        guard places.indices.contains(offset) else { return .match }
        switch places[offset] {
        case .inserted: return .inserted
        case .clipped: return .clipped
        case .aligned(let position):
            guard let base = reference?.base(at: position), sequence.indices.contains(offset) else { return .match }
            let call = sequence[offset] | 0x20
            let calls = Set("acgt".utf8)
            return call == base | 0x20 || !calls.contains(call) || !calls.contains(base | 0x20)
                ? .match : .mismatch(reference: base)
        }
    }

    private func offset(ofCycle cycle: Int) -> Int { reverse ? qualities.count - 1 - cycle : cycle }

    private var summary: String {
        let kinds = qualities.indices.map(kind)
        let mismatches = kinds.filter { if case .mismatch = $0 { return true } else { return false } }.count
        let low = qualities.filter { Int($0) < lowQuality }.count
        let clipped = kinds.filter { $0 == .clipped }.count
        return [mismatches == 0 ? "no mismatches" : "\(mismatches) mismatch\(mismatches == 1 ? "" : "es")",
                low == 0 ? nil : "\(low) below Q\(lowQuality)",
                clipped == 0 ? nil : "\(clipped) clipped"].compactMap { $0 }.joined(separator: " · ")
    }

    private var caption: String {
        guard let hovered, qualities.indices.contains(hovered) else { return summary }
        let cycle = reverse ? qualities.count - 1 - hovered : hovered
        let letter = sequence.indices.contains(hovered) ? String(UnicodeScalar(sequence[hovered])) : "?"
        let said: String
        switch kind(hovered) {
        case .match: said = ""
        case .mismatch(let base): said = ", ref \(String(UnicodeScalar(base)).uppercased())"
        case .clipped: said = ", soft clipped"
        case .inserted: said = ", inserted"
        }
        return "Base \(cycle + 1) of \(qualities.count) from 5′: \(letter), Q\(qualities[hovered])"
            + (t0.indices.contains(hovered) ? ", t0 \(t0[hovered])" : "") + said
    }

    private var t0Summary: String {
        let weak = t0.filter { $0 < UltimaTags.weakT0 }.count
        return weak == 0 ? "none below \(UltimaTags.weakT0)" : "\(weak) below \(UltimaTags.weakT0)"
    }

    /// The t0 lane, base for base under the qualities, each bar as tall as its
    /// t0 to 40: red below Redux's weak line, amber below 30, grey above,
    /// fainter where clipped; the bases under the pointer washed in the
    /// selection colour, and a dashed line at the weak line.
    private func drawT0(in context: inout GraphicsContext, size: CGSize) {
        let count = qualities.count
        guard count > 0 else { return }
        let width = size.width / CGFloat(count)
        func top(_ value: Int) -> CGFloat { size.height - max(1, size.height * min(1, CGFloat(value) / 40)) }

        if let marked = marked?.clamped(to: 0..<count), !marked.isEmpty {
            let cycles = [offset(ofCycle: marked.lowerBound), offset(ofCycle: marked.upperBound - 1)]
            let left = CGFloat(cycles.min() ?? 0) * width, right = CGFloat((cycles.max() ?? 0) + 1) * width
            context.fill(Path(CGRect(x: left - 0.8, y: 0, width: right - left + 1.6, height: size.height)),
                         with: .color(Color(nsColor: Theme.selection).opacity(0.16)))
        }
        let line = top(UltimaTags.weakT0)
        context.stroke(Path { $0.move(to: CGPoint(x: 0, y: line)); $0.addLine(to: CGPoint(x: size.width, y: line)) },
                       with: .color(Theme.swiftUIDim.opacity(0.5)), style: StrokeStyle(lineWidth: 0.6, dash: [2, 2]))
        for cycle in 0..<count {
            let offset = offset(ofCycle: cycle)
            guard t0.indices.contains(offset) else { continue }
            let value = t0[offset], y = top(value)
            let bar = CGRect(x: CGFloat(cycle) * width, y: y, width: max(0.5, width > 3 ? width - 0.5 : width),
                             height: size.height - y)
            let colour = value < UltimaTags.weakT0 ? Color(nsColor: Theme.failing)
                : value < 30 ? Color(nsColor: Theme.busy) : Color(nsColor: Theme.dimText)
            context.fill(Path(bar), with: .color(colour.opacity(kind(offset) == .clipped ? 0.35 : 0.8)))
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let count = qualities.count
        guard count > 0 else { return }
        let headroom = 7 + arrowRoom
        let height = size.height - headroom
        let width = size.width / CGFloat(count)
        func top(_ quality: UInt8) -> CGFloat {
            headroom + height - max(1.5, height * min(1, CGFloat(quality) / CGFloat(max(1, topQuality))))
        }

        let line = top(UInt8(clamping: lowQuality))
        context.stroke(Path { $0.move(to: CGPoint(x: 0, y: line)); $0.addLine(to: CGPoint(x: size.width, y: line)) },
                       with: .color(Theme.swiftUIDim.opacity(0.5)), style: StrokeStyle(lineWidth: 0.6, dash: [2, 2]))

        var dots: [(cycle: Int, top: CGFloat, colour: Color)] = []
        for cycle in 0..<count {
            let offset = offset(ofCycle: cycle)
            let quality = qualities[offset]
            let y = top(quality)
            let bar = CGRect(x: CGFloat(cycle) * width, y: y, width: max(0.5, width > 3 ? width - 0.5 : width),
                             height: size.height - y)
            let colour = Int(quality) < lowQuality ? Color(nsColor: Theme.failing)
                : quality < 30 ? Color(nsColor: Theme.busy) : Color(nsColor: Theme.dimText)
            switch kind(offset) {
            case .match: context.fill(Path(bar), with: .color(colour.opacity(0.8)))
            case .clipped: context.fill(Path(bar), with: .color(colour.opacity(0.35)))
            case .inserted: context.fill(Path(bar), with: .color(Color(nsColor: Theme.insertion)))
            case .mismatch:
                context.fill(Path(bar), with: .color(colour.opacity(0.8)))
                let call = sequence.indices.contains(offset) ? sequence[offset] : UInt8(ascii: "N")
                dots.append((cycle, y, Color(nsColor: Theme.base(call))))
            }
        }
        for dot in dots {
            let middle = (CGFloat(dot.cycle) + 0.5) * width
            context.fill(Path(ellipseIn: CGRect(x: middle - 2.4, y: dot.top - 6.4, width: 4.8, height: 4.8)),
                         with: .color(dot.colour))
        }

        if let marked = marked?.clamped(to: 0..<count), !marked.isEmpty {
            // Over the middle of the bases, an inserted run's too, kept inside the strip. The flip that takes a
            // cycle to its offset takes an offset back to its cycle.
            let ends = [offset(ofCycle: marked.lowerBound), offset(ofCycle: marked.upperBound - 1)]
            let middle = (CGFloat(ends[0] + ends[1]) / 2 + 0.5) * width
            let x = min(max(middle, 3.5), size.width - 3.5)
            context.fill(Path { arrow in
                arrow.move(to: CGPoint(x: x - 3.5, y: 0))
                arrow.addLine(to: CGPoint(x: x + 3.5, y: 0))
                arrow.addLine(to: CGPoint(x: x, y: 5))
                arrow.closeSubpath()
            }, with: .color(Theme.swiftUIText))
        }
    }
}

/// The reference under a read, from its first clipped base to its last.
struct ReadReference: Equatable {
    let start: Int
    let bases: [UInt8]

    func base(at position: Int) -> UInt8? {
        bases.indices.contains(position - start) ? bases[position - start] : nil
    }
}
