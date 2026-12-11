import SwiftUI
import Perception

/// Progress along the bottom left: a runner heading for a spinning helix.
///
/// Background work here has no honest percentage, so the runner loops rather
/// than pretending to measure. The helix turns while anything is running and
/// settles when everything is done.
struct RunnerIndicator: View {
    let isBusy: Bool
    let jobCount: Int

    private let trackWidth: CGFloat = 136
    private let height: CGFloat = 26

    /// When the current spell of work began. He runs laps from then until it
    /// ends, and the time beside him says how long that has been.
    @State private var startedAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How long the current spell has been running. The runner's pace is
    /// fixed, so on its own it cannot say whether a job is quick or stuck.
    private func elapsedLabel(_ now: Date) -> String? {
        guard let startedAt else { return nil }
        let seconds = now.timeIntervalSince(startedAt)
        guard seconds >= 1.5 else { return nil }
        return seconds < 60
            ? String(format: "%.0fs", seconds)
            : String(format: "%dm %02ds", Int(seconds) / 60, Int(seconds) % 60)
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        // Under Reduce Motion only the time beside him changes, once a second.
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 30, paused: startedAt == nil)) { timeline in
            HStack(spacing: 5) {
                Canvas { context, size in
                    draw(in: &context, size: size,
                         time: timeline.date.timeIntervalSinceReferenceDate,
                         since: startedAt)
                }
                .frame(width: trackWidth, height: height)

                if let elapsed = elapsedLabel(timeline.date) {
                    Text(elapsed)
                        .panelNote(size: 9, design: .monospaced)
                        .monospacedDigit()
                }
            }
        }
        .onChangeOf(isBusy) { _, busy in
            // Work that starts while he is already running does not restart
            // his lap.
            if busy {
                if startedAt == nil { startedAt = Date() }
            } else {
                startedAt = nil
            }
        }
        .onAppear { if isBusy && startedAt == nil { startedAt = Date() } }
        .help(isBusy ? "\(jobCount) running" : "Idle")
        .accessibilityLabel(isBusy ? "Working, \(jobCount) jobs" : "Idle")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize,
                      time: TimeInterval, since: Date?) {
        let ground = size.height - 6
        let helixWidth: CGFloat = 15
        let laneEnd = size.width - helixWidth - 4
        let ink = Color(nsColor: Theme.text)

        // The track and the finish are always drawn. An indicator that
        // disappears when idle just looks broken.
        context.stroke(
            Path { $0.move(to: CGPoint(x: 0, y: ground))
                    $0.addLine(to: CGPoint(x: laneEnd, y: ground)) },
            with: .color(Color(nsColor: Theme.gridLine)), lineWidth: 1)

        // Idle, so he waits at the start line rather than running on the spot.
        guard let since else {
            drawRunner(in: &context, x: 8, ground: ground, time: time,
                       colour: Color(nsColor: Theme.dimText), running: false)
            drawHelix(in: &context, x: size.width - helixWidth, width: helixWidth,
                      top: 2, bottom: ground, time: time,
                      colour: Color(nsColor: Theme.dimText), spinning: false)
            return
        }

        // Reduce Motion keeps that work is under way and loses the laps: he
        // stands at the start in ink, where idle he is dim, and the helix
        // holds still.
        if reduceMotion {
            drawRunner(in: &context, x: 8, ground: ground, time: 0, colour: ink, running: false)
            drawHelix(in: &context, x: size.width - helixWidth, width: helixWidth,
                      top: 2, bottom: ground, time: 0, colour: ink, spinning: false)
            return
        }

        // Laps for as long as the work lasts: stopped at the finish, he looked
        // as though the work had stalled. He fades out as he reaches it and
        // back in at the start, so a new lap does not jump.
        let lap = 2.0
        let progress = Date().timeIntervalSince(since).truncatingRemainder(dividingBy: lap) / lap
        let fade = min(1, min(progress, 1 - progress) * 8)
        let x = 8 + (laneEnd - 16) * CGFloat(progress)

        drawRunner(in: &context, x: x, ground: ground, time: time,
                   colour: ink.opacity(fade), running: true)

        // Dust behind him, which is what sells the motion at this size.
        for step in 1...3 {
            let trail = x - CGFloat(step) * 5
            guard trail > 2 else { continue }
            context.fill(
                Path(ellipseIn: CGRect(x: trail, y: ground - 1.5, width: 2.4, height: 1.4)),
                with: .color(ink.opacity(0.30 * fade / Double(step))))
        }

        drawHelix(in: &context, x: size.width - helixWidth, width: helixWidth,
                  top: 2, bottom: ground, time: time, colour: ink, spinning: true)
    }

    /// A stick runner, limbs swinging out of phase with each other.
    ///
    /// Standing still he breathes rather than freezing, so an idle indicator
    /// still looks alive rather than broken.
    private func drawRunner(in context: inout GraphicsContext, x: CGFloat, ground: CGFloat,
                            time: TimeInterval, colour: Color, running: Bool) {
        let gait = running ? sin(time * 11) : sin(time * 1.6) * 0.16
        let bob = running ? abs(sin(time * 11)) * 1.2 : abs(sin(time * 1.6)) * 0.35
        let hip = CGPoint(x: x, y: ground - 8.5 - bob)
        let shoulder = CGPoint(x: x + 0.6, y: hip.y - 5.5)
        let head = CGPoint(x: shoulder.x + 1.2, y: shoulder.y - 3.2)

        var body = Path()
        body.move(to: hip)
        body.addLine(to: shoulder)

        // Legs, opposed.
        body.move(to: hip)
        body.addLine(to: CGPoint(x: hip.x + 4.0 * gait, y: ground - bob))
        body.move(to: hip)
        body.addLine(to: CGPoint(x: hip.x - 4.0 * gait, y: ground - bob))

        // Arms, opposed to the legs.
        body.move(to: shoulder)
        body.addLine(to: CGPoint(x: shoulder.x - 3.6 * gait, y: shoulder.y + 3.4))
        body.move(to: shoulder)
        body.addLine(to: CGPoint(x: shoulder.x + 3.6 * gait, y: shoulder.y + 2.8))

        context.stroke(body, with: .color(colour),
                       style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        context.fill(
            Path(ellipseIn: CGRect(x: head.x - 2.1, y: head.y - 2.1, width: 4.2, height: 4.2)),
            with: .color(colour))
    }

    /// A double helix at the finish, turning while work is in flight.
    ///
    /// Drawn as two sine strands a half turn apart with rungs between them; the
    /// rungs narrow as the strands cross, which is what reads as rotation.
    private func drawHelix(in context: inout GraphicsContext, x: CGFloat, width: CGFloat,
                           top: CGFloat, bottom: CGFloat, time: TimeInterval,
                           colour: Color, spinning: Bool) {
        let turns = 1.6
        let steps = 26
        let height = bottom - top
        let spin = spinning ? time * 3.4 : 0
        let centre = x + width / 2
        let radius = width / 2 - 0.6

        func point(_ fraction: Double, _ offset: Double) -> CGPoint {
            let angle = fraction * turns * 2 * .pi + spin + offset
            return CGPoint(x: centre + radius * CGFloat(sin(angle)),
                           y: top + height * CGFloat(fraction))
        }

        for (offset, shade) in [(0.0, 1.0), (Double.pi, 0.55)] {
            var strand = Path()
            for step in 0...steps {
                let fraction = Double(step) / Double(steps)
                let position = point(fraction, offset)
                if step == 0 { strand.move(to: position) } else { strand.addLine(to: position) }
            }
            context.stroke(strand, with: .color(colour.opacity(shade)),
                           style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }

        // Rungs, skipped where the strands overlap so they do not smear.
        for step in stride(from: 2, to: steps - 1, by: 4) {
            let fraction = Double(step) / Double(steps)
            let left = point(fraction, 0)
            let right = point(fraction, .pi)
            guard abs(left.x - right.x) > 1.5 else { continue }
            context.stroke(
                Path { $0.move(to: left); $0.addLine(to: right) },
                with: .color(colour.opacity(0.42)), lineWidth: 0.9)
        }
    }
}
