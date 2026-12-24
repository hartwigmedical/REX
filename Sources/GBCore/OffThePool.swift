import Foundation
#if canImport(os)
import os
#endif

/// Runs blocking work, as a read of a BAM is, on a thread of GCD's rather
/// than one of Swift's cooperative pool, and gives what it returns.
///
/// The native engine reads ahead on GCD and waits for it on a semaphore. A
/// cooperative thread waiting so is never made up for: with every one of
/// them in a read, as a zoom out reading at each of its steps made them,
/// the blocks they waited on never ran, and every read, and all else REX
/// ran in the background, stood still for good. A GCD thread that waits is
/// replaced, so the blocks still run.
///
/// `work` is given `stopped`, true once the task awaiting it is cancelled,
/// to stop at its next check: the work runs on, unseen by the task.
public func offThePool<T: Sendable>(qos: DispatchQoS.QoSClass = .userInitiated,
                                    _ work: @escaping @Sendable (_ stopped: @escaping @Sendable () -> Bool) -> T) async -> T {
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: qos).async {
                continuation.resume(returning: work { cancelled.withLock { $0 } })
            }
        }
    } onCancel: {
        cancelled.withLock { $0 = true }
    }
}
