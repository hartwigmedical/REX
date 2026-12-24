#if !canImport(os)
import Foundation

/// Linux has no `os`, so no `OSAllocatedUnfairLock`: this is the same lock
/// over `NSLock`, with the calls REX makes of Apple's, so the engine builds
/// for a shared REX Web server without a change where it locks.
public final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let mutex = NSLock()
    private var state: State

    public init(initialState: State) { state = initialState }
    public init(uncheckedState: State) { state = uncheckedState }

    public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        mutex.lock()
        defer { mutex.unlock() }
        return try body(&state)
    }

    public func withLockUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R {
        try withLock(body)
    }

    /// The body run only if the lock is free now, else nil.
    public func withLockIfAvailable<R>(_ body: (inout State) throws -> R) rethrows -> R? {
        guard mutex.try() else { return nil }
        defer { mutex.unlock() }
        return try body(&state)
    }

    public func withLockIfAvailableUnchecked<R>(_ body: (inout State) throws -> R) rethrows -> R? {
        try withLockIfAvailable(body)
    }

    public func lock() { mutex.lock() }
    public func unlock() { mutex.unlock() }
}

extension OSAllocatedUnfairLock where State == Void {
    public convenience init() { self.init(initialState: ()) }

    public func withLock<R>(_ body: () throws -> R) rethrows -> R {
        lock()
        defer { unlock() }
        return try body()
    }

    public func withLockUnchecked<R>(_ body: () throws -> R) rethrows -> R { try withLock(body) }

    public func withLockIfAvailableUnchecked<R>(_ body: () throws -> R) rethrows -> R? {
        guard mutex.try() else { return nil }
        defer { mutex.unlock() }
        return try body()
    }
}
#endif
