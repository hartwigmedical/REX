import Foundation
import Network
import os

/// Serves a folder over HTTP to this Mac alone, by range, as a bucket serves
/// a BAM: a remote file for a test, with no network.
final class RangeServer: Sendable {
    private let listener: NWListener
    private let folder: URL
    private let queue = DispatchQueue(label: "RangeServer")
    private let isRefusing = OSAllocatedUnfairLock(initialState: false)
    private let asked = OSAllocatedUnfairLock(initialState: [String]())

    /// Every request refused, as with a token that has lapsed.
    var refuses: Bool {
        get { isRefusing.withLock { $0 } }
        set { isRefusing.withLock { $0 = newValue } }
    }

    /// The names asked for so far.
    var requests: [String] { asked.withLock { $0 } }

    init(folder: URL) async throws {
        self.folder = folder
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            read(connection, so: Data())
        }
        try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; started.resume()
                case .failed(let error): listener.stateUpdateHandler = nil; started.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    func url(_ name: String) -> String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/\(name)" }

    private func read(_ connection: NWConnection, so far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isDone, error in
            guard let self, error == nil, let data else { return connection.cancel() }
            let request = far + data
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
                return isDone ? connection.cancel() : read(connection, so: request)
            }
            connection.send(content: answer(String(decoding: request, as: UTF8.self)), completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    private func answer(_ request: String) -> Data {
        let lines = request.components(separatedBy: "\r\n")
        let words = lines[0].split(separator: " ")
        let name = words.count > 1 ? String(words[1].dropFirst()) : ""
        asked.withLock { $0.append(name) }
        func head(_ status: String, _ length: Int, _ more: String = "") -> Data {
            Data("HTTP/1.1 \(status)\r\nContent-Length: \(length)\r\nAccept-Ranges: bytes\r\n\(more)Connection: close\r\n\r\n".utf8)
        }
        if refuses { return head("403 Forbidden", 0) }
        guard let file = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return head("404 Not Found", 0) }
        let isHead = words.first == "HEAD"
        guard let range = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") })?.dropFirst("range: bytes=".count) else {
            return head("200 OK", file.count) + (isHead ? Data() : file)
        }
        let ends = range.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        let from = ends.first.flatMap { $0 } ?? 0
        let to = min(file.count - 1, (ends.count > 1 ? ends[1] : nil) ?? file.count - 1)
        guard from <= to else { return head("416 Range Not Satisfiable", 0) }
        return head("206 Partial Content", to - from + 1, "Content-Range: bytes \(from)-\(to)/\(file.count)\r\n")
            + (isHead ? Data() : file[from...to])
    }
}
