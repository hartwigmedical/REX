import Foundation
#if canImport(os)
import os
#endif

/// Opt-in wall-clock instrumentation. Each OS thread has its own balanced
/// stack, so parallel work is never presented as nested work on the caller.
/// This measures named stages, not sampled CPU stacks or hardware cache misses.
public final class RequestProfile: @unchecked Sendable {
    public struct Span: Sendable {
        fileprivate let frame: Int
        fileprivate let thread: UInt64
    }
    private struct Event {
        let type: String
        let frame: Int
        let at: UInt64
    }
    private struct State {
        var frames: [String] = []
        var indices: [String: Int] = [:]
        var events: [UInt64: [Event]] = [:]
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let started = DispatchTime.now().uptimeNanoseconds

    public init() {}

    public func begin(_ name: String) -> Span {
        #if os(Linux)
        let identifier = UInt64(pthread_self())
        #else
        var identifier: UInt64 = 0
        pthread_threadid_np(nil, &identifier)
        #endif
        let thread = identifier
        return state.withLock { value in
            let frame: Int
            if let known = value.indices[name] { frame = known }
            else {
                frame = value.frames.count
                value.frames.append(name)
                value.indices[name] = frame
            }
            value.events[thread, default: []].append(Event(type: "O", frame: frame,
                at: DispatchTime.now().uptimeNanoseconds - started))
            return Span(frame: frame, thread: thread)
        }
    }

    public func end(_ span: Span?) {
        guard let span else { return }
        state.withLock { value in
            value.events[span.thread, default: []].append(Event(type: "C", frame: span.frame,
                at: DispatchTime.now().uptimeNanoseconds - started))
        }
    }

    /// Export only after the instrumented requests and their workers finish.
    public func speedscopeData() throws -> Data {
        try state.withLock { value in
            let profiles: [[String: Any]] = value.events.keys.sorted().map { thread in
                let events = value.events[thread]!
                return ["type": "evented", "name": "thread \(thread)", "unit": "nanoseconds",
                        "startValue": 0, "endValue": events.last?.at ?? 0,
                        "events": events.map { ["type": $0.type, "frame": $0.frame, "at": $0.at] as [String: Any] }]
            }
            return try JSONSerialization.data(withJSONObject: [
                "$schema": "https://www.speedscope.app/file-format-schema.json",
                "name": "REX window requests (wall time)", "exporter": "REX",
                "shared": ["frames": value.frames.map { ["name": $0] }], "profiles": profiles
            ], options: [.sortedKeys])
        }
    }

    public func write(to path: String, against sources: [String?]) throws {
        try ReadOnly.write(speedscopeData(), to: path, against: sources)
    }
}
