import SwiftUI
import Perception

/// The REX mark: a length of double helix, optionally with the wordmark.
///
/// Drawn rather than shipped as an image so it follows the theme, and built the
/// same way as the app icon so the two cannot drift apart. Crossings sit
/// between the wide points, which stacks two X shapes; crossings at the ends
/// pinch the glyph and it reads as an 8.
struct RexMark: View {
    var height: CGFloat = 44
    var showsWordmark = false

    /// B-DNA's pitch is roughly 1.7 times its diameter, so one turn of helix
    /// is that much taller than it is wide. Matches the app icon.
    private var helixWidth: CGFloat { height / 1.7 }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        HStack(spacing: height * 0.16) {
            if showsWordmark {
                Text("RE")
                    .font(.ui(size: height * 0.86, weight: .heavy))
                    .foregroundStyle(Theme.swiftUIText)
            }
            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .frame(width: helixWidth, height: height)
        }
        .accessibilityLabel("REX")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let radius = size.width / 2
        let centre = size.width / 2
        let strandWidth = max(1.5, size.height * 0.085)
        let steps = 120
        let phase = -Double.pi / 2
        let strandOffset = Double.pi

        func angle(_ t: Double, _ offset: Double) -> Double {
            t * 2 * .pi + phase + offset
        }
        func point(_ t: Double, _ offset: Double) -> CGPoint {
            CGPoint(x: centre + radius * CGFloat(sin(angle(t, offset))),
                    y: size.height * CGFloat(t))
        }
        func depth(_ t: Double, _ offset: Double) -> Double {
            cos(angle(t, offset))
        }

        /// A piece of the drawing and the depth to paint it at.
        struct Piece {
            let depth: Double
            let path: Path
            let colour: Color
            let width: CGFloat
            let round: Bool
        }
        var pieces: [Piece] = []

        let strand = Color(nsColor: Theme.text)
        for offset in [0.0, strandOffset] {
            for step in 0..<steps {
                let a = Double(step) / Double(steps)
                let b = Double(step + 1) / Double(steps)
                let segmentDepth = (depth(a, offset) + depth(b, offset)) / 2
                let nearness = (segmentDepth + 1) / 2

                var path = Path()
                path.move(to: point(a, offset))
                path.addLine(to: point(b, offset))
                pieces.append(Piece(depth: segmentDepth, path: path,
                                    colour: strand.opacity(0.66 + 0.34 * nearness),
                                    width: strandWidth * CGFloat(0.78 + 0.22 * nearness),
                                    round: true))
            }
        }

        // Ten base pairs to the turn, as B-DNA has, evenly spaced along the
        // axis. Their apparent width varies as they rotate away from the
        // viewer, and that foreshortening is what reads as a coil. Picking a
        // few positions by hand does not.
        let bases: [UInt8] = [UInt8(ascii: "A"), UInt8(ascii: "C"),
                              UInt8(ascii: "G"), UInt8(ascii: "T")]
        let pairCount = 10
        for index in 0...pairCount {
            let t = Double(index) / Double(pairCount)
            var left = point(t, 0)
            var right = point(t, strandOffset)
            if left.x > right.x { swap(&left, &right) }

            let inset = strandWidth * 0.55
            let span = right.x - left.x - inset * 2
            guard span > strandWidth * 0.35 else { continue }

            var path = Path()
            path.move(to: CGPoint(x: left.x + inset, y: left.y))
            path.addLine(to: CGPoint(x: right.x - inset, y: right.y))

            let pairDepth = (depth(t, 0) + depth(t, strandOffset)) / 2
            pieces.append(Piece(depth: pairDepth, path: path,
                                colour: Color(nsColor: Theme.base(bases[index % bases.count])),
                                width: max(1, size.height * 0.032), round: false))
        }

        for piece in pieces.sorted(by: { $0.depth < $1.depth }) {
            context.stroke(piece.path, with: .color(piece.colour),
                           style: StrokeStyle(lineWidth: piece.width,
                                              lineCap: piece.round ? .round : .butt))
        }
    }
}

/// What REX stands for, the letters of its name bold: Read EXaminer.
struct RexExpansion: View {
    var size: CGFloat = 11

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        (Text("R").fontWeight(.bold) + Text("ead ") + Text("EX").fontWeight(.bold) + Text("aminer"))
            .panelNote(size: size)
            .accessibilityLabel("Read EXaminer")
    }
}
