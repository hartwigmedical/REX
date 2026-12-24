import Foundation
import Perception

/// A running account of what REX is doing.
///
/// Diagnostics records problems and Activity records what is still running.
/// This is the third thing: everything, in order, including the steps that
/// worked, which is what you need when the question is "what is it doing".
///
/// No line names a read, a sample, a place or the file it is about, so the log
/// can be copied into a report as it is. The Problems panel names them.
@MainActor
@Perceptible
final class EventLog {

    enum Level: String, Sendable, CaseIterable {
        case detail, info, warning, error

        var symbol: String {
            switch self {
            case .detail: "circle.dotted"
            case .info: "circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.octagon.fill"
            }
        }

        var rank: Int {
            switch self {
            case .detail: 0; case .info: 1; case .warning: 2; case .error: 3
            }
        }
    }

    struct Entry: Identifiable, Hashable {
        let id = UUID()
        let time: Date
        let level: Level
        /// Which part of REX spoke, so a stream stays readable.
        let source: String
        let message: String

        var line: String {
            let stamp = time.formatted(.dateTime.hour().minute().second())
            return "\(stamp)  \(level.rawValue.uppercased().padding(toLength: 7, withPad: " ", startingAt: 0))  \(source.padding(toLength: 12, withPad: " ", startingAt: 0))  \(message)"
        }
    }

    private(set) var entries: [Entry] = []
    /// Kept bounded, because this runs for the life of the app.
    private let limit = 2000

    var minimumLevel: Level = .detail
    var isOpen = false

    var visible: [Entry] {
        entries.filter { $0.level.rank >= minimumLevel.rank }
    }

    var errorCount: Int { entries.filter { $0.level == .error }.count }

    func write(_ level: Level, _ source: String, _ message: String) {
        entries.append(Entry(time: Date(), level: level, source: source, message: message))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    func detail(_ source: String, _ message: String) { write(.detail, source, message) }
    func info(_ source: String, _ message: String) { write(.info, source, message) }
    func warning(_ source: String, _ message: String) { write(.warning, source, message) }
    func error(_ source: String, _ message: String) { write(.error, source, message) }

    func clear() { entries.removeAll() }

    var copyable: String { visible.map(\.line).joined(separator: "\n") }
}
