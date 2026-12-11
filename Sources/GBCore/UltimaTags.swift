import Foundation

/// What Ultima's own tags, and those Redux writes for Ultima reads, say about
/// a read, put briefly for the inspector. They are read as hmftools reads
/// them: UltimaBamUtils in hmf-common, Redux's UltimaRoutines and Sage's
/// Ultima quality model.
public enum UltimaTags {
    /// A tag's value in a few words, and what the tag means.
    public struct Reading: Sendable, Equatable {
        public let value: String
        public let meaning: String
    }

    /// Whether a read carries Ultima's per base tags, which no other platform
    /// writes. Redux keeps them on primary reads only.
    public static func isUltima(_ tags: [(String, String)]) -> Bool {
        tags.contains { $0.0 == "tp" || $0.0 == "t0" }
    }

    public static func perBase(_ tags: [(String, String)]) -> (tp: [Int], t0: [Int]) {
        let tp = tags.first { $0.0 == "tp" }.map { $0.1.split(separator: ",").dropFirst().compactMap { Int($0) } } ?? []
        let t0 = tags.first { $0.0 == "t0" }.map { $0.1.utf8.map { Int($0) - 33 } } ?? []
        return (tp, t0)
    }

    /// Below this t0, Redux counts the homopolymer as weak.
    public static let weakT0 = 20

    /// A run of weak bases longer than this is given by its ends alone.
    static let longestRunSpelled = 12

    /// How to show one tag, given as the inspector has it: the value after
    /// its type, an array with its subtype in front. Nil for any other tag,
    /// which is shown as it is.
    public static func reading(_ tag: String, _ value: String, sequence: String, ultima: Bool,
                               base: CoordinateBase) -> Reading? {
        switch tag {
        case "tp":
            let values = value.split(separator: ",").dropFirst().compactMap { Int($0) }
            guard !values.isEmpty else { return nil }
            let scoring = values.filter { $0 != 0 }.count
            return Reading(value: "\(scoring) of \(values.count) bases \(scoring == 1 ? "scores" : "score") a length change",
                           meaning: "Ultima, per base: the change in its homopolymer's length, −1 for a base shorter "
                               + "or +1 for one longer, that the base's quality is the chance of.")
        case "t0":
            // Phred+33, one quality per base.
            let qualities = value.utf8.map { Int($0) - 33 }
            guard let lowest = qualities.min() else { return nil }
            let weak = qualities.filter { $0 < weakT0 }.count
            return Reading(value: "lowest \(lowest), \(weak == 0 ? "none" : count(weak, "base")) below \(weakT0)",
                           meaning: "Ultima, per base: the chance, as a quality, that a whole homopolymer is missing "
                               + "from the read there. Redux counts one below \(weakT0) as weak.")
        case "UQ":
            return weakHomopolymers(value, sequence: sequence, base: base)
        case "UT":
            let said = ["DUAL": "DUAL, both strands", "SINGLE": "SINGLE, one strand", "NONE": "NONE"]
            guard let shown = said[value] else { return nil }
            return Reading(value: shown,
                           meaning: "Redux: the consensus type. For Ultima it comes from PPM-seq's strand tags, "
                               + "and DUAL is a read of both strands.")
        case "st", "et":
            guard ["MIXED", "PLUS", "MINUS"].contains(value) else { return nil }
            return Reading(value: value,
                           meaning: "Ultima PPM-seq: the strands the \(tag == "st" ? "start" : "end") of the read "
                               + "came from, MIXED for both, or PLUS or MINUS.")
        case "as", "ts", "ae", "te":
            // Names any tool may use, so PPM-seq's only on an Ultima read.
            guard ultima else { return nil }
            return Reading(value: value,
                           meaning: "Ultima PPM-seq, as older BAMs wrote it: strand counts at the "
                               + "\(tag.hasSuffix("s") ? "start" : "end") of the read. Balanced counts at both "
                               + "ends mark a read of both strands.")
        default:
            return nil
        }
    }

    /// Redux's UQ, as `5=2,4-6,8`: how many bases, then their 0-based places
    /// along the read as stored, singly or as ranges. The SAM spec's own UQ
    /// is a number, and is left alone.
    private static func weakHomopolymers(_ value: String, sequence: String, base: CoordinateBase) -> Reading? {
        let parts = value.split(separator: "=", maxSplits: 1)
        guard parts.count == 2, let total = Int(parts[0]) else { return nil }
        let bases = Array(sequence)
        var runs: [String] = []
        for entry in parts[1].split(separator: ",") {
            let ends = entry.split(separator: "-").compactMap { Int($0) }
            guard (1...2).contains(ends.count), let first = ends.first, let last = ends.last, first <= last else {
                return nil
            }
            let place = first == last ? "\(first + base.offset)" : "\(first + base.offset)–\(last + base.offset)"
            let spelled = last < bases.count && last - first < longestRunSpelled
            runs.append((spelled ? String(bases[first...last]) + " " : "") + "at \(place)")
        }
        return Reading(value: "\(count(total, "base")): " + runs.joined(separator: ", "),
                       meaning: "Redux, for Ultima: the bases of homopolymers whose length Ultima is unsure of, where "
                           + "t0 is below \(weakT0) or the quality is below the threshold for the homopolymer's "
                           + "length. Places are along the read as the BAM stores it.")
    }

    private static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }
}
