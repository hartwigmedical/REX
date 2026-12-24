import Foundation
import Perception

/// Everything that went wrong, kept rather than swallowed.
///
/// A viewer touches a lot of things it does not control: indexes, reference
/// files, annotation caches, external aligners. Any of them can be missing,
/// truncated or the wrong build. Each problem is recorded with what failed, why,
/// and what the user can do about it, instead of a silent empty view.
@MainActor
@Perceptible
final class Diagnostics {

    enum Severity: String, Sendable {
        case failure, warning, note

        var symbol: String {
            switch self {
            case .failure: "xmark.octagon.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .note: "info.circle"
            }
        }
    }

    struct Problem: Identifiable, Hashable {
        let id = UUID()
        let time: Date
        let severity: Severity
        /// What was being attempted, in the user's terms.
        let what: String
        /// Why it failed.
        let detail: String
        /// What the user can do. Empty when there is nothing useful to say.
        let remedy: String
        /// A path, place or command worth copying.
        let reference: String

        var summary: String {
            remedy.isEmpty ? "\(what): \(detail)" : "\(what): \(detail) \(remedy)"
        }
    }

    /// Problems are also marked in the running log, so the sequence of events
    /// that led to one is readable in one place. Marked alone: a problem names
    /// the file, read or place it is about, and the log names none.
    @PerceptionIgnored weak var log: EventLog?

    private(set) var problems: [Problem] = []
    /// The newest failure, for the banner. Cleared when dismissed.
    private(set) var banner: Problem?

    var failureCount: Int { problems.filter { $0.severity == .failure }.count }
    var hasProblems: Bool { !problems.isEmpty }

    func record(_ severity: Severity, what: String, detail: String,
                remedy: String = "", reference: String = "") {
        let problem = Problem(time: Date(), severity: severity, what: what,
                              detail: detail, remedy: remedy, reference: reference)
        problems.insert(problem, at: 0)
        if problems.count > 200 { problems.removeLast(problems.count - 200) }
        if severity != .note { banner = problem }

        switch severity {
        case .failure: log?.error("problem", "a failure, in the Problems panel")
        case .warning: log?.warning("problem", "a warning, in the Problems panel")
        case .note: log?.info("problem", "a note, in the Problems panel")
        }
    }

    /// Records a thrown error, unwrapping the ones that carry their own advice.
    ///
    /// Any of `hiding` in the error's text is shown redacted instead: an
    /// error about a signed URL quotes the URL, signature and all.
    func record(_ error: Error, what: String, remedy: String = "", reference: String = "",
                hiding secrets: [String] = []) {
        var detail = describe(error)
        for secret in secrets where !secret.isEmpty {
            detail = detail.replacingOccurrences(of: secret, with: RemoteRequest.redacted(secret))
        }
        record(.failure, what: what, detail: detail, remedy: remedy, reference: reference)
    }

    func dismissBanner() { banner = nil }

    /// Takes one problem away, and its banner with it.
    func dismiss(_ id: Problem.ID) {
        problems.removeAll { $0.id == id }
        if banner?.id == id { banner = nil }
    }

    func clear() {
        problems.removeAll()
        banner = nil
    }

    var copyable: String {
        problems.map { problem in
            let stamp = problem.time.formatted(date: .omitted, time: .standard)
            let tail = problem.reference.isEmpty ? "" : "  [\(problem.reference)]"
            return "\(stamp)  \(problem.severity.rawValue.uppercased())  \(problem.summary)\(tail)"
        }
        .joined(separator: "\n")
    }

    /// A readable sentence for an error, rather than a type name.
    private func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription {
            return text
        }
        // Every Swift error bridges to NSError, so testing `is NSError` is
        // always true and sent every error to the generic "The operation
        // couldn't be completed" text. What matters is the type it started as.
        if !(type(of: error) is NSError.Type) {
            return String(describing: error)
        }
        let nsError = error as NSError
        if !nsError.localizedDescription.isEmpty { return nsError.localizedDescription }
        return "\(error)"
    }
}
