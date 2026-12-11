import AppKit
import SwiftUI
import GBCore
import Perception

/// How REX is doing, for the square at the top right of its window: green
/// when it is idle and answering at once, orange while it works or just after
/// it was held up, red when something failed.
@MainActor @Perceptible
final class Health {
    static let shared = Health()

    enum State { case healthy, busy, failing }

    /// The longest the main thread kept a note from the watchdog waiting over
    /// the last two seconds, when that was long enough to feel, else nil.
    private(set) var heldUp: Double?
    /// Reads being drawn in the background.
    private(set) var drawing = 0

    /// Long enough to feel as a stutter.
    static let felt = 0.15

    @PerceptionIgnored private var lateness: [(at: Date, seconds: Double)] = []
    @PerceptionIgnored private var watchdog: DispatchSourceTimer?

    /// A note to the main thread four times a second, timed from the moment
    /// it is sent until the main thread gets to it: the only way to see the
    /// app held up from inside it.
    func start() {
        guard watchdog == nil else { return }
        let timer = Self.watchdogTimer()
        timer.resume()
        watchdog = timer
    }

    /// Made away from the main actor: the timer fires on a queue of its own,
    /// and only the note it sends runs on the main thread.
    private nonisolated static func watchdogTimer() -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(50))
        timer.setEventHandler {
            let sent = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async {
                let seconds = Double(DispatchTime.now().uptimeNanoseconds - sent) / 1e9
                MainActor.assumeIsolated { Health.shared.note(seconds) }
            }
        }
        return timer
    }

    private func note(_ seconds: Double) {
        let now = Date()
        lateness.append((now, seconds))
        lateness.removeAll { now.timeIntervalSince($0.at) > 2 }
        let worst = lateness.map(\.seconds).max() ?? 0
        // Changed only when it changes what the square says.
        let felt = worst >= Self.felt ? worst : nil
        if (felt == nil) != (heldUp == nil) || (felt ?? 0) > (heldUp ?? 0) { heldUp = felt }
    }

    func drawingStarted() { drawing += 1 }
    func drawingFinished() { drawing = max(0, drawing - 1) }

    /// What the square shows, and why, worst first.
    func state(of model: BrowserModel) -> (State, String) {
        if let problem = model.diagnostics.banner, problem.severity == .failure {
            return (.failing, "\(problem.what). Click to see the problems.")
        }
        if model.isLoading {
            return (.busy, model.sources.lazy.compactMap { $0.loadProgress?.now.step }.first ?? "Reading reads")
        }
        if let job = model.activity.jobs.first {
            return (.busy, job.detail.isEmpty ? job.name : "\(job.name): \(job.detail)")
        }
        if drawing > 0 { return (.busy, "Drawing reads") }
        if let heldUp {
            return (.busy, "The app was held up for \(Int(heldUp * 1000)) ms just now")
        }
        return (.healthy, "Idle, and answering at once")
    }
}

/// Green, orange or red, top right: how REX is doing, why on hover, and the
/// problems on a click.
struct HealthSquare: View {
    let model: BrowserModel
    let showProblems: () -> Void
    private let health = Health.shared

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        let (state, reason) = health.state(of: model)
        Button(action: showProblems) {
            RoundedRectangle(cornerRadius: 3)
                .fill(colour(state))
                .frame(width: 12 * Theme.uiScale, height: 12 * Theme.uiScale)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(reason)
        .accessibilityLabel(reason)
        .tourTarget("health")
        .onAppear { health.start() }
    }

    private func colour(_ state: Health.State) -> Color {
        switch state {
        case .healthy: Color(nsColor: Theme.healthy)
        case .busy: Color(nsColor: Theme.busy)
        case .failing: Color(nsColor: Theme.failing)
        }
    }
}
