import Foundation
#if canImport(os)
import os
#endif

/// What a load is doing now, in words, for the person waiting on it: the work
/// sets each step as it reaches it, and the screen reads it as often as it
/// draws. It says only what is being done, never a guess at what is left, so
/// a wait shows its real work rather than a spinner alone.
public final class LoadProgress: @unchecked Sendable {
    public struct Now: Sendable, Equatable {
        public var step: String
        /// How many of the step's things are done, and of how many, where it counts them.
        public var done: Int?
        public var total: Int?
        public var unit: String?
        public var since: Date
    }

    private let state: OSAllocatedUnfairLock<Now>

    public init(_ step: String = "") {
        state = OSAllocatedUnfairLock(initialState: Now(step: step, since: Date()))
    }

    /// A new step, timed from now, with what it counts, where it counts.
    public func step(_ text: String, counting unit: String? = nil, of total: Int? = nil) {
        state.withLock { $0 = Now(step: text, done: unit == nil ? nil : 0, total: total, unit: unit, since: Date()) }
    }

    /// More of the step's things done.
    public func advance(by count: Int = 1) {
        state.withLock { $0.done = ($0.done ?? 0) + count }
    }

    public var now: Now { state.withLock { $0 } }

    /// The step as a line: its words, its count where it has one, and how
    /// long it has taken once that is long enough to notice.
    public func line(at time: Date = Date()) -> String {
        let now = self.now
        var line = now.step
        if let done = now.done, let unit = now.unit {
            line += ", " + done.formatted() + (now.total.map { " of " + $0.formatted() } ?? "") + " " + unit
        }
        let seconds = time.timeIntervalSince(now.since)
        if seconds >= 1 { line += String(format: " · %.0f s", seconds) }
        return line
    }
}
