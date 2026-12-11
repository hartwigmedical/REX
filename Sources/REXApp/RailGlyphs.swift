import SwiftUI
import Perception

/// The rail's glyphs, for the read and for the parked panels about reads,
/// drawn as the pileup draws them: a read is a bar with a point at its 3'
/// end, and another place it could align is an outline. On a 16 point grid,
/// in the rail's colour. The other panels show three letters.
struct RailGlyph: View {
    let panel: SidePanel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 16)
            Self.draw(panel, in: &context)
        }
        .frame(width: 16 * Theme.uiScale, height: 16 * Theme.uiScale)
    }

    private static func draw(_ panel: SidePanel, in context: inout GraphicsContext) {
        let ink = GraphicsContext.Shading.foreground
        switch panel {
        case .read:
            // A read under the lens.
            context.stroke(Path(ellipseIn: CGRect(x: 1, y: 1, width: 11, height: 11)), with: ink, lineWidth: 1.3)
            context.fill(read(3.5, 9.5, y: 5.25, height: 2.5), with: ink)
            context.stroke(line(CGPoint(x: 10.3, y: 10.3), CGPoint(x: 14.6, y: 14.6)), with: ink,
                           style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
        case .multimap:
            // A read, and the other places it could align as ghosts.
            context.fill(read(1, 11, y: 1.75, height: 3.25), with: ink)
            context.stroke(outline(5, 15, y: 7, height: 3.25), with: ink, lineWidth: 1.1)
            context.stroke(outline(2.5, 12.5, y: 12, height: 3.25), with: ink, lineWidth: 1.1)
        case .aggregate:
            // How a measure is spread over the reads.
            for (index, height) in [2.0, 5.0, 9.0, 6.0, 3.0].enumerated() {
                let x = 1.4 + CGFloat(index) * 2.75
                context.fill(Path(roundedRect: CGRect(x: x, y: 15 - height, width: 2, height: height),
                                  cornerRadius: 0.6), with: ink)
            }
            var curve = Path()
            curve.move(to: CGPoint(x: 0.75, y: 13.5))
            curve.addCurve(to: CGPoint(x: 8, y: 2.25), control1: CGPoint(x: 4.5, y: 12.5),
                           control2: CGPoint(x: 5, y: 2.25))
            curve.addCurve(to: CGPoint(x: 15.25, y: 13.5), control1: CGPoint(x: 11, y: 2.25),
                           control2: CGPoint(x: 11.5, y: 12.5))
            context.stroke(curve, with: ink, style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        case .trace, .homology, .fusions, .structural, .tracks, .coverage, .selection, .filter, .display, .library,
             .export, .problems, .settings:
            break
        }
    }

    /// A read pointing right, as the pileup draws a forward one.
    private static func read(_ from: CGFloat, _ to: CGFloat, y: CGFloat, height: CGFloat) -> Path {
        let tip = height / 2
        return line(CGPoint(x: from, y: y), CGPoint(x: to - tip, y: y), CGPoint(x: to, y: y + tip),
                    CGPoint(x: to - tip, y: y + height), CGPoint(x: from, y: y + height), closed: true)
    }

    /// A bar's outline, inside the space the bar would fill.
    private static func outline(_ from: CGFloat, _ to: CGFloat, y: CGFloat, height: CGFloat) -> Path {
        Path(roundedRect: CGRect(x: from + 0.5, y: y + 0.5, width: to - from - 1, height: height - 1),
             cornerRadius: (height - 1) / 2)
    }

    private static func line(_ points: CGPoint..., closed: Bool = false) -> Path {
        var path = Path()
        path.addLines(points)
        if closed { path.closeSubpath() }
        return path
    }
}
