import Foundation
import Perception

/// What REX is doing in the background.
///
/// Several things run without blocking the window: index builds that take tens
/// of minutes, exports, annotation loads. Without somewhere to see them, a long
/// job is indistinguishable from nothing happening.
@MainActor
@Perceptible
final class Activity {

    struct Job: Identifiable, Hashable {
        let id: UUID
        /// What is being done, all the log says of it.
        let task: String
        /// The file it is done to, when there is one.
        let file: String
        var detail: String
        let started: Date
        /// 0 to 1 when known, nil when the job cannot say.
        var fraction: Double?
        /// Jobs the user should not be made to wait on are not counted as busy.
        let isBackground: Bool
        /// Whether it can be stopped from the activity list.
        let canStop: Bool

        var name: String { file.isEmpty ? task : "\(task) \(file)" }

        func elapsed(now: Date = Date()) -> String {
            let seconds = Int(now.timeIntervalSince(started))
            if seconds < 60 { return "\(seconds)s" }
            return "\(seconds / 60)m \(seconds % 60)s"
        }
    }

    private(set) var jobs: [Job] = []
    @PerceptionIgnored private var stoppers: [UUID: @MainActor () -> Void] = [:]
    /// Where job transitions are recorded, so the log and the activity list
    /// never disagree about what ran.
    weak var log: EventLog?

    /// Jobs worth showing a spinner for.
    var isBusy: Bool { jobs.contains { !$0.isBackground } }
    var count: Int { jobs.count }

    @discardableResult
    func begin(_ task: String, file: String = "", detail: String = "", background: Bool = false,
               stop: (@MainActor () -> Void)? = nil) -> UUID {
        let job = Job(id: UUID(), task: task, file: file, detail: detail, started: Date(),
                      fraction: nil, isBackground: background, canStop: stop != nil)
        jobs.append(job)
        stoppers[job.id] = stop
        log?.detail("start", task)
        return job.id
    }

    func update(_ id: UUID, detail: String? = nil, fraction: Double? = nil) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        if let detail { jobs[index].detail = detail }
        if let fraction { jobs[index].fraction = fraction }
    }

    func stop(_ id: UUID) { stoppers[id]?() }

    func end(_ id: UUID) {
        stoppers[id] = nil
        if let job = jobs.first(where: { $0.id == id }) {
            log?.detail("finish", "\(job.task) after \(job.elapsed())")
        }
        jobs.removeAll { $0.id == id }
    }
}
