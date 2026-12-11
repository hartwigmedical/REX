import Foundation
import GBCore

/// How long a bucket takes to answer, for the log line of a read from it.
///
/// Timed from a request going out to the first byte of the answer, on a
/// connection already open: the network's round trip and the server's turn,
/// not the connecting. The request is a HEAD to the host alone, so no object,
/// signature or token goes with it, and whether it is let in does not matter,
/// only how soon the answer comes. A host is timed again at most every five
/// seconds, so a run of reads does not send a run of pings.
actor Ping {
    static let shared = Ping()

    private let session = URLSession(configuration: .ephemeral)
    private var recent: [String: (at: Date, milliseconds: Int)] = [:]

    /// The host a path's reads go to, or nil for a local file.
    nonisolated static func host(of path: String) -> String? {
        if let bucket = CloudStorage.host(of: path) { return bucket }
        guard BamReader.isRemote(path) else { return nil }
        return URL(string: path)?.host
    }

    /// The slowest of `hosts` to answer, in milliseconds, or nil when none did.
    func slowest(of hosts: Set<String>) async -> Int? {
        var slowest: Int?
        for host in hosts {
            guard let milliseconds = await milliseconds(to: host) else { continue }
            slowest = max(slowest ?? 0, milliseconds)
        }
        return slowest
    }

    private func milliseconds(to host: String) async -> Int? {
        if let last = recent[host], Date().timeIntervalSince(last.at) < 5 { return last.milliseconds }
        guard let url = URL(string: "https://\(host)/") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "HEAD"
        let metrics = Metrics()
        guard (try? await session.data(for: request, delegate: metrics)) != nil,
              let seconds = metrics.firstByte else { return nil }
        let milliseconds = Int((seconds * 1000).rounded())
        recent[host] = (Date(), milliseconds)
        return milliseconds
    }

    /// Collects the timing of the one request, and stops it at a redirect,
    /// which would time another host.
    private final class Metrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        var firstByte: Double?

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let first = metrics.transactionMetrics.first,
                  let sent = first.requestStartDate, let answered = first.responseStartDate else { return }
            firstByte = answered.timeIntervalSince(sent)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
