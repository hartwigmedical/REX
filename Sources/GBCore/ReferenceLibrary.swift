import Foundation

/// A reference registered for realignment.
///
/// Realigning a clipped end against a panel of references answers a question the
/// locus view cannot: the aligner chose one place, but the sequence may sit just
/// as well somewhere else, or on a genome that is not even loaded.
public struct RealignmentTarget: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var label: String
    public var path: String
    public var tool: Realigner.Tool
    public var isEnabled: Bool

    public init(id: UUID = UUID(), label: String = "", path: String,
                tool: Realigner.Tool = .bwaMem2, isEnabled: Bool = true) {
        self.id = id
        self.label = label.isEmpty
            ? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            : label
        self.path = path
        self.tool = tool
        self.isEnabled = isEnabled
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: path) }

    /// Why this target cannot be used, or nil when it is ready.
    public var problem: String? { problem(for: tool) }

    /// Why `tool` cannot align against this reference, or nil when it can.
    public func problem(for tool: Realigner.Tool) -> String? {
        guard exists else { return "the FASTA is missing" }
        guard FileManager.default.fileExists(atPath: path + ".fai") else {
            return "no .fai beside it"
        }
        if Realigner.resolveExecutable(tool.executableName) == nil {
            return "\(tool.rawValue) is not installed"
        }
        return tool.indexProblem(forReference: path)
    }

    public var isReady: Bool { problem == nil }
}

/// The registered set, remembered between launches.
public struct ReferenceLibrary: Codable, Equatable, Sendable {
    public var targets: [RealignmentTarget] = []
    /// Which pieces of a read to send. Clipped ends are the useful default,
    /// because a clip is where the aligner gave up.
    public var sources: [Realigner.SequenceSource] = [.leftClip, .rightClip]
    /// Skip pieces shorter than this. Short clips align anywhere and say nothing.
    public var minimumLength: Int = 20

    public init() {}

    /// The references ticked that `tool` can align against, each once: a
    /// reference is ticked for itself, whichever aligner runs.
    public func enabled(for tool: Realigner.Tool) -> [RealignmentTarget] {
        var seen = Set<String>()
        return targets.filter { $0.isEnabled && seen.insert($0.path).inserted }
            .map { target in
                var target = target
                target.tool = tool
                return target
            }
            .filter { $0.problem(for: tool) == nil }
    }

    public func isRunnable(for tool: Realigner.Tool) -> Bool { !enabled(for: tool).isEmpty && !sources.isEmpty }

    public mutating func add(path: String, tool: Realigner.Tool) {
        guard !targets.contains(where: { $0.path == path }) else { return }
        targets.append(RealignmentTarget(path: path, tool: tool))
    }

    public mutating func remove(_ id: UUID) {
        targets.removeAll { $0.id == id }
    }
}
