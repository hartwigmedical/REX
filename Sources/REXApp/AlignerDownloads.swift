import Foundation
import CryptoKit
import Perception
import GBCore

/// Downloads the locked aligner indexes, the pipeline's own, into REX's
/// folder for them, one file after another with the progress said, and
/// keeps where each stands for Settings and the Read pane. A download is put together beside its folder and moved in only
/// once whole, so a stopped or failed one never looks ready.
@MainActor
@Perceptible
final class AlignerDownloads {
    static let shared = AlignerDownloads()

    enum State: Equatable {
        case absent
        case downloading(done: Int64, total: Int64, step: String)
        case failed(String)
        case ready(bytes: Int64)
    }

    private var states: [String: State] = [:]
    @PerceptionIgnored private var tasks: [String: Task<Void, Never>] = [:]

    /// Where an index stands: downloading or failed as last seen, else as its
    /// folder says.
    func state(of spec: AlignerIndexes.Spec) -> State {
        switch states[spec.id] {
        case .downloading?, .failed?: states[spec.id]!
        default: AlignerIndexes.isReady(spec) ? .ready(bytes: AlignerIndexes.bytesOnDisk(spec)) : .absent
        }
    }

    var isDownloading: Bool { !tasks.isEmpty }

    func download(_ spec: AlignerIndexes.Spec) {
        guard tasks[spec.id] == nil else { return }
        states[spec.id] = .downloading(done: 0, total: spec.bytes, step: "Starting")
        let sources = Workspace.shared?.openFiles ?? []
        tasks[spec.id] = Task {
            do {
                try await Self.fetch(spec, against: sources) { done, total, step in
                    Task { @MainActor in
                        if case .downloading? = self.states[spec.id] {
                            self.states[spec.id] = .downloading(done: done, total: total, step: step)
                        }
                    }
                }
                self.states[spec.id] = nil
            } catch is CancellationError {
                self.states[spec.id] = nil
            } catch {
                self.states[spec.id] = .failed(Self.describe(error))
            }
            try? FileManager.default.removeItem(at: AlignerIndexes.staging(of: spec))
            self.tasks[spec.id] = nil
        }
    }

    func stop(_ spec: AlignerIndexes.Spec) {
        tasks[spec.id]?.cancel()
    }

    /// Deletes a downloaded index: its folder alone, which REX made.
    func delete(_ spec: AlignerIndexes.Spec) {
        guard tasks[spec.id] == nil else { return }
        try? FileManager.default.removeItem(at: AlignerIndexes.folder(of: spec))
        states[spec.id] = nil
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? URLError {
            return error.code == .notConnectedToInternet ? "Not connected to the internet." : error.localizedDescription
        }
        return "\(error)"
    }

    // MARK: - Fetching

    typealias Progress = @Sendable (_ done: Int64, _ total: Int64, _ step: String) -> Void

    /// Puts every file of `spec` in its staging folder, then into its own,
    /// a DVC file from the first of `buckets` the gcloud login can read, and
    /// none over any of `sources`.
    nonisolated static func fetch(_ spec: AlignerIndexes.Spec, from buckets: [String] = AlignerIndexes.dvcBuckets,
                                  against sources: [String?], progress: @escaping Progress) async throws {
        if case .dvc = spec.source, buckets.isEmpty {
            throw HtsError.ioFailed("\(spec.title) downloads from the pipeline resources' DVC buckets: "
                                    + "name them in Settings, Google Cloud.")
        }
        let staging = AlignerIndexes.staging(of: spec)
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        // An archive is kept while it is unpacked beside what it holds.
        let needed = spec.bytes * (isArchive(spec.source) ? 2 : 1) + 1_000_000_000
        if let free = try? staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < needed {
            throw HtsError.ioFailed("\(spec.title) needs about \(bytes(needed)) free on this disk, and it has \(bytes(free)).")
        }
        switch spec.source {
        case .archive(let url, let folder):
            let archive = staging.appendingPathComponent("download.tar.gz")
            try await FileDownload.fetch(URLRequest(url: URL(string: url)!), to: archive, against: sources) { done, total in
                progress(done, total, "Downloading the pipeline's bwa index")
            }
            progress(spec.bytes, spec.bytes, "Unpacking it")
            try await unpack(archive, members: spec.files.map { folder + "/" + $0 }, into: staging)
            try FileManager.default.removeItem(at: archive)
        case .dvc(let files):
            var before: Int64 = 0
            for file in files {
                let destination = staging.appendingPathComponent(file.name)
                let start = before
                try await fetchFromDvc(file, from: buckets, to: destination, against: sources) { done in
                    progress(start + done, spec.bytes, "Downloading \(file.name)")
                }
                progress(start + file.size, spec.bytes, "Checking \(file.name)")
                guard try md5(of: destination) == file.md5 else {
                    throw HtsError.ioFailed("\(file.name) came down damaged: its md5 is not the one the pipeline "
                                            + "resources pin. Try again.")
                }
                before += file.size
            }
        }
        try Task.checkCancellation()
        try AlignerIndexes.install(spec, against: sources)
    }

    /// One file of the pipeline resources from the first of `buckets` the
    /// gcloud login can read.
    private nonisolated static func fetchFromDvc(_ file: AlignerIndexes.DvcFile, from buckets: [String], to destination: URL,
                                                 against sources: [String?],
                                                 progress: @escaping @Sendable (Int64) -> Void) async throws {
        var refused: [String] = []
        for bucket in buckets {
            // A token for each file: one lasts an hour, and the largest file
            // can take most of one.
            var request = URLRequest(url: URL(string: "https://storage.googleapis.com/\(bucket)/\(AlignerIndexes.dvcObject(file.md5))")!)
            request.setValue("Bearer \(try await CloudStorage.shared.accessToken())", forHTTPHeaderField: "Authorization")
            do {
                try await FileDownload.fetch(request, to: destination, against: sources) { done, _ in progress(done) }
                return
            } catch let answer as FileDownload.Refused where [401, 403, 404].contains(answer.status) {
                refused.append("\(bucket) \(answer.status)")
            }
        }
        throw HtsError.ioFailed("The gcloud login can read none of the DVC buckets named in Settings, Google Cloud "
                                + "(\(refused.joined(separator: ", "))). Check their names and gcloud auth login.")
    }

    /// A file's md5, read through once, as DVC names its copy.
    nonisolated static func md5(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = Insecure.MD5()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func isArchive(_ source: AlignerIndexes.Source) -> Bool {
        if case .archive = source { return true }
        return false
    }

    private nonisolated static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// Takes `members` out of a .tar.gz into `folder`, without the folder
    /// they sit in within it. tar checks the archive whole as it goes, and
    /// fails on a member that is not there.
    nonisolated static func unpack(_ archive: URL, members: [String], into folder: URL) async throws {
        let arguments = ["-xzf", archive.path, "-C", folder.path, "--strip-components", "1"] + members
        let finished = try await Task.detached {
            try Subprocess.run(URL(fileURLWithPath: "/usr/bin/tar"), arguments: arguments, timeout: 3600)
        }.value
        guard finished.status == 0 else {
            let why = String(decoding: finished.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw HtsError.ioFailed("Unpacking the download failed" + (why.isEmpty ? "." : ": \(why)"))
        }
    }
}

/// One file fetched to a path, its progress said as it comes, picked up
/// where a dropped connection left it, and stopped with its task.
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    /// Said at most five times a second: URLSession tells every few
    /// kilobytes, a hundred thousand times over a large file.
    private var lastSaid = Date.distantPast

    private init(destination: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func fetch(_ request: URLRequest, to destination: URL, against sources: [String?],
                      progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        try ReadOnly.check(destination.path, against: sources)
        var resumeData: Data?
        for attempt in 1...4 {
            do {
                try await once(request, resuming: resumeData, to: destination, progress: progress)
                return
            } catch let error as URLError where attempt < 4 && !Task.isCancelled
                        && [.networkConnectionLost, .timedOut, .cannotConnectToHost, .notConnectedToInternet].contains(error.code) {
                resumeData = error.downloadTaskResumeData ?? resumeData
                try await Task.sleep(for: .seconds(attempt * 2))
            }
        }
    }

    private static func once(_ request: URLRequest, resuming resumeData: Data?, to destination: URL,
                             progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let download = FileDownload(destination: destination, progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                download.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard Date().timeIntervalSince(lastSaid) >= 0.2 || totalBytesWritten == totalBytesExpectedToWrite else { return }
        lastSaid = Date()
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    /// An answer other than the file: refused, or not there.
    struct Refused: Error, CustomStringConvertible {
        let status: Int
        let file: String
        var description: String { "The server answered \(status) for \(file)." }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let response = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            failure = Refused(status: response.statusCode, file: downloadTask.originalRequest?.url?.lastPathComponent ?? "the file")
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            failure = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let failure = error.map({ ($0 as? URLError)?.code == .cancelled ? CancellationError() : $0 }) ?? failure {
            continuation?.resume(throwing: failure)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
