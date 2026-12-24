import Foundation
#if canImport(os)
import os
#endif

/// Runs a program to the end and hands back its exit status and both outputs.
///
/// Both pipes are drained at once. Reading one to the end first deadlocks as
/// soon as the other fills its 64 KiB buffer, and aligners write progress to
/// stderr the whole time they run.
public enum Subprocess {
    public struct Output: Sendable {
        public let status: Int32
        public let stdout: Data
        public let stderr: Data
    }

    /// Blocks until the program exits. Past `timeout` seconds it is
    /// terminated, and its status says so.
    public static func run(_ executable: URL, arguments: [String],
                           environment: [String: String]? = nil,
                           timeout: TimeInterval? = nil) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()

        // The clock has a thread of its own: on Linux, dispatch work for it
        // can wait behind threads blocked as this one is about to be, until
        // the program has run its course anyway. The signal goes to the
        // program's pid unless it has been waited for.
        let finished = OSAllocatedUnfairLock(initialState: false), exited = DispatchSemaphore(value: 0)
        if let timeout {
            let pid = process.processIdentifier
            Thread.detachNewThread {
                guard exited.wait(timeout: .now() + timeout) == .timedOut else { return }
                finished.withLock { done in if !done { kill(pid, SIGTERM) } }
                // A program that ignores SIGTERM, as one started by a parent
                // that ignores it does, is stopped for good a moment later.
                guard exited.wait(timeout: .now() + 2) == .timedOut else { return }
                finished.withLock { done in if !done { kill(pid, SIGKILL) } }
            }
        }
        defer {
            finished.withLock { $0 = true }
            exited.signal()
        }

        let errorData = OSAllocatedUnfairLock(initialState: Data())
        let drained = DispatchGroup()
        drained.enter()
        let errorHandle = errors.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            let data = errorHandle.readDataToEndOfFile()
            errorData.withLock { $0 = data }
            drained.leave()
        }
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, stdout: outputData,
                      stderr: errorData.withLock { $0 })
    }

    /// The same, waiting on a dispatch thread rather than holding one of the
    /// few Swift concurrency threads for as long as the program runs.
    public static func run(_ executable: URL, arguments: [String],
                           environment: [String: String]? = nil,
                           timeout: TimeInterval? = nil) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try run(executable, arguments: arguments, environment: environment,
                            timeout: timeout)
                })
            }
        }
    }
}
