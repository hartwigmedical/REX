import Foundation

/// What in a picture of REX could name a sample, so a screenshot can be
/// shared with it covered. Given a line of text read off the picture, it finds
/// the stretches to cover: the names REX knows to be the person's own, and
/// whatever looks like a Hartwig sample ID, an address or a path.
///
/// Text read off a picture comes back a little wrong, a 0 as an O or a 1 as
/// an l, so names are matched with those folded together, and a name cut
/// short in the middle, as a long file name is, is found by either end.
public enum Redaction {
    /// Shorter than this, a name would cover ordinary words.
    static let shortestName = 4
    /// How much of either end of a long name finds it when cut short.
    static let endLength = 8

    private static let patterns = [
        // Hartwig's sample IDs, with any tumor, reference or RNA suffix: a
        // cohort and its digits, or one letter and a run of them.
        #"(?i)\b(?:ACTN|CPCT|DRUP|WIDE|CORE|COREDB|GAYA)[0-9OIL]{2,}[A-Z0-9]*"#,
        #"(?i)\b[A-Z][0-9OIL]{6,}[A-Z0-9]*"#,
        #"(?i)\b(?:gs|s3|https?)://\S+"#,
        #"(?:/Users|/Volumes|/private|/tmp|~)/\S+"#,
        // A read's name as Illumina writes one: instrument, run, flowcell,
        // lane, tile and place, colons between.
        #"\b[A-Za-z0-9_-]+(?::[A-Za-z0-9_-]+){4,}\b"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// The stretches of `text` to cover. A whole line when a name shows only
    /// by one of its ends.
    public static func ranges(in text: String, names: [String]) -> [Range<String.Index>] {
        let characters = Array(text)
        let folded = characters.map(fold)
        var offsets: [Range<Int>] = []
        for name in Set(names) where name.count >= shortestName {
            let wanted = name.map(fold)
            let whole = occurrences(of: wanted, in: folded)
            offsets += whole.map { $0..<$0 + wanted.count }
            if whole.isEmpty, wanted.count >= endLength * 2,
               !occurrences(of: Array(wanted.prefix(endLength)), in: folded).isEmpty
                || !occurrences(of: Array(wanted.suffix(endLength)), in: folded).isEmpty {
                offsets.append(0..<characters.count)
            }
        }
        var found = offsets.map { range in
            text.index(text.startIndex, offsetBy: range.lowerBound)..<text.index(text.startIndex, offsetBy: range.upperBound)
        }
        let whole = NSRange(text.startIndex..., in: text)
        for pattern in patterns {
            found += pattern.matches(in: text, range: whole).compactMap { Range($0.range, in: text) }
        }
        // Each once, though several names or patterns find it.
        return Set(found).sorted { $0.lowerBound < $1.lowerBound }
    }

    /// Every name a source goes by that could name a sample: its file name
    /// and the stems before each dot, a bucket, and the folders with a digit
    /// in them, which is how run and sample folders look. A signed URL's
    /// query, and the host of an https one, are left out.
    public static func names(ofSource path: String) -> [String] {
        let address = String(path.prefix { $0 != "?" && $0 != "#" })
        let scheme = address.range(of: "://")
        var components = (scheme.map { String(address[$0.upperBound...]) } ?? address)
            .split(separator: "/").map(String.init)
        if address.hasPrefix("http"), !components.isEmpty { components.removeFirst() }
        guard let file = components.popLast() else { return [] }
        let pieces = file.split(separator: ".").map(String.init)
        var names = (1...pieces.count).map { pieces.prefix($0).joined(separator: ".") }
        if scheme != nil, !address.hasPrefix("http"), let bucket = components.first { names.append(bucket) }
        names += components.filter { $0.contains(where: \.isNumber) }
        return names.filter { $0.count >= shortestName }
    }

    /// What a BAM's read groups say of where its reads came from: their IDs,
    /// samples, libraries and platform units.
    public static func readGroupValues(inHeader header: String) -> [String] {
        header.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("@RG") }.flatMap { line in
            line.split(separator: "\t").compactMap { field -> String? in
                let tag = field.prefix(3)
                return ["ID:", "SM:", "LB:", "PU:"].contains(tag) ? String(field.dropFirst(3)) : nil
            }
        }
    }

    /// Case, and the letters text recognition mistakes for digits, set aside.
    private static func fold(_ character: Character) -> Character {
        switch character.lowercased() {
        case "o": "0"
        case "i", "l", "|": "1"
        default: Character(character.lowercased())
        }
    }

    private static func occurrences(of wanted: [Character], in text: [Character]) -> [Int] {
        guard !wanted.isEmpty, wanted.count <= text.count else { return [] }
        return (0...(text.count - wanted.count)).filter { start in
            text[start..<start + wanted.count].elementsEqual(wanted)
        }
    }
}
