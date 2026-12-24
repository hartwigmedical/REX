import Foundation

/// Filters, ordering and tag driven colouring, applied when a window is built.
///
/// Rules are evaluated during the fetch, so a filtered read is never stored and
/// only the tags a rule actually names are parsed.
public struct ReadRules: Sendable, Equatable, Codable {

    // MARK: - Filtering

    public struct Filter: Sendable, Equatable, Codable {
        public var minimumMappingQuality: Int = 0
        /// Duplicates are the same molecule counted twice, so they are out
        /// unless asked for.
        public var hideDuplicates = true
        public var hideSecondary = false
        public var hideSupplementary = false
        public var requireSoftClip = false
        /// Keep only reads whose insert size falls outside this, which is how
        /// discordant pairs are isolated. Zero disables it.
        public var minimumInsertSize: Int = 0
        /// Keep only pairs whose fragment is at most this long, as short cfDNA
        /// fragments are. Zero disables it.
        public var maximumInsertSize: Int = 0
        /// Keep only reads at least and at most this long, by their bases as
        /// sequenced. Zero disables each.
        public var minimumReadLength: Int = 0
        public var maximumReadLength: Int = 0
        /// Keep only the reads an expression picks, written as a colour rule's
        /// when is, such as clip > 0 || has(SA). Empty disables it.
        public var onlyExpression = ""
        /// Keep only reads whose bases as sequenced carry this motif, in IUPAC
        /// letters, where `motifPlace` says. Empty disables it.
        public var motif = ""
        public var motifPlace: MotifPlace = .anywhere

        public enum MotifPlace: String, CaseIterable, Sendable, Codable {
            case anywhere, start, end

            public var title: String {
                switch self {
                case .anywhere: "Anywhere"
                case .start: "At its start"
                case .end: "At its end"
                }
            }
        }

        /// Downsampling as IGV does it, to about `downsampleDepth` reads deep,
        /// always the same ones. Off unless asked for: a read left out looks
        /// like a read not in the file.
        public var downsample = false
        public var downsampleDepth = Downsampling.depth

        /// The kinds of read Filter lists, each shown, hidden or the only
        /// ones shown: with several Only, a read of any of them is shown.
        public enum Kind: String, CaseIterable, Sendable, Codable {
            case duplicate, secondary, supplementary, unmappedMate, clipped, split, mateElsewhere

            public var title: String {
                switch self {
                case .duplicate: "Duplicates"
                case .secondary: "Secondary"
                case .supplementary: "Supplementary"
                case .unmappedMate: "Unmapped mates"
                case .clipped: "Clipped"
                case .split: "Split"
                case .mateElsewhere: "Mate elsewhere"
                }
            }
        }

        public enum Choice: String, CaseIterable, Sendable { case show, hide, only }

        /// Kinds a read must be one of, any of them.
        public var onlyKinds: Set<Kind> = []
        /// Clipped, split and mate-elsewhere reads left out; duplicates,
        /// secondary and supplementary ones keep their own switches above,
        /// and unmapped mates the view's.
        public var hiddenKinds: Set<Kind> = []

        /// A kind's choice, but for unmapped mates, whose hiding is the
        /// view's Unmapped mates: only whether they are the only ones.
        public func choice(for kind: Kind) -> Choice {
            if onlyKinds.contains(kind) { return .only }
            switch kind {
            case .duplicate: return hideDuplicates ? .hide : .show
            case .secondary: return hideSecondary ? .hide : .show
            case .supplementary: return hideSupplementary ? .hide : .show
            case .unmappedMate: return .show
            case .clipped, .split, .mateElsewhere: return hiddenKinds.contains(kind) ? .hide : .show
            }
        }

        public mutating func set(_ choice: Choice, for kind: Kind) {
            onlyKinds.remove(kind)
            hiddenKinds.remove(kind)
            switch kind {
            case .duplicate: hideDuplicates = choice == .hide
            case .secondary: hideSecondary = choice == .hide
            case .supplementary: hideSupplementary = choice == .hide
            case .unmappedMate: break
            case .clipped:
                requireSoftClip = false
                if choice == .hide { hiddenKinds.insert(kind) }
            case .split, .mateElsewhere:
                if choice == .hide { hiddenKinds.insert(kind) }
            }
            if choice == .only { onlyKinds.insert(kind) }
        }

        public init() {}

        /// Whether anything differs from the defaults, for a reset control.
        public var isActive: Bool {
            self != Filter()
        }
    }

    // MARK: - Ordering

    /// What the rows are put in order by: the read each row has at the line,
    /// a pinned one or else the view's centre, as IGV sorts at a base.
    public enum SortKey: String, CaseIterable, Sendable {
        case start = "Start position"
        case strand = "Strand"
        case fragmentStrand = "Fragment strand"
        case softClip = "Soft clip"
        case pairOrientation = "Pair orientation"
        case junction = "Junction evidence"
        case base = "Base at the line"
        case mappingQuality = "Mapping quality"
        case insertSize = "Insert size"
        case tag = "Tag"

        /// The orders that go by a read's shape, which is what telling an SV
        /// apart turns on.
        public static let byShape: [SortKey] = [.strand, .softClip, .pairOrientation, .junction, .base]
    }

    /// What an opened SV tells grouping by junction evidence: how far from a
    /// junction a clip still counts as at it, and where each junction's other
    /// end is, so a pair is discordant across it only with its mate there.
    public struct JunctionContext: Sendable, Hashable {
        public struct Partner: Sendable, Hashable {
            public let contig: String
            public let position: Int
            public init(contig: String, position: Int) {
                self.contig = contig
                self.position = position
            }
        }
        /// Bases either side of a line: an aligner moves a split a base or
        /// two where both sides share sequence, and further within an SV's
        /// homology or its confidence window.
        public var tolerance: Int
        /// By a line's position, the SV's other end.
        public var partners: [Int: Partner]

        public init(tolerance: Int = 3, partners: [Int: Partner] = [:]) {
            self.tolerance = tolerance
            self.partners = partners
        }
    }

    /// Reads split into blocks of rows, each under its own name, as IGV
    /// groups them. Each block is packed and put in order on its own.
    public enum GroupKey: String, CaseIterable, Sendable {
        case none = "None"
        case junction = "Junction evidence"
        case clips = "Clipped side"
        case strand = "Strand"
        case pairOrientation = "Pair orientation"

        /// The groups the SV panel offers. Strand and pair orientation put
        /// reads in a telling order, so they stay in Sort, but as groups they
        /// said little; they are kept for the sort and the checks that use them.
        public static let offered: [GroupKey] = [.none, .junction, .clips]

        /// Each group's name, in the order the blocks are stacked.
        public var names: [String] {
            switch self {
            case .none: []
            case .junction: ["Split, clipped right", "Split, clipped left", "Gapped across it", "Clipped elsewhere",
                             "Discordant pair", "Spans the junction", "Other"]
            // Both sides last but one: those are most often junk.
            case .clips: ["Clipped left", "Clipped right", "Clipped both sides", "Not clipped"]
            case .strand: ["Forward", "Reverse"]
            case .pairOrientation: ["Inward, FR", "Outward, RF", "Same strand", "Mate elsewhere", "Unpaired"]
            }
        }
    }

    // MARK: - Colour rules

    public struct TagRule: Sendable, Equatable, Identifiable, Codable {
        /// As the menu shows each, by its sign: "is at least" read as a
        /// sentence, slowly, where NM ≥ 3 reads at a glance.
        public enum Condition: String, CaseIterable, Sendable {
            case present = "present"
            case absent = "absent"
            case equals = "="
            case notEquals = "≠"
            case greaterThan = ">"
            case atLeast = "≥"
            case lessThan = "<"
            case atMost = "≤"
            case between = "between"
        }

        public var id = UUID()
        public var tag: String
        public var condition: Condition
        /// Text comparison value, or the lower bound for numeric conditions.
        public var value: String
        /// Upper bound, used only by `between`.
        public var upperValue: String
        /// Packed sRGB, so the rule stays a value type.
        public var red: Double
        public var green: Double
        public var blue: Double
        public var enabled: Bool
        /// When set, these replace the fixed condition and colour.
        public var whenExpression: String = ""
        public var colourExpression: String = ""

        public var usesExpressions: Bool {
            !whenExpression.trimmingCharacters(in: .whitespaces).isEmpty
        }

        /// The compiled pair, or the first error in either.
        public func compiled() -> (when: Expression.Program, colour: Expression.Program?)? {
            guard usesExpressions, let when = try? Expression.compile(whenExpression) else {
                return nil
            }
            let tint = colourExpression.trimmingCharacters(in: .whitespaces)
            return (when, tint.isEmpty ? nil : try? Expression.compile(tint))
        }

        /// The colour a written colour stands for, a name or #rrggbb, the same
        /// for every read: what its swatch shows. One worked out from each
        /// read, as heat(scale(NM, 0, 8)), has none.
        public var fixedColour: (red: Double, green: Double, blue: Double)? {
            let tint = colourExpression.trimmingCharacters(in: .whitespaces)
            guard tint.range(of: "^([A-Za-z]+|#[0-9A-Fa-f]{6})$", options: .regularExpression) != nil,
                  let program = try? Expression.compile(tint) else { return nil }
            return program.colour(Expression.Context())
        }

        /// What is wrong with the expressions, for the editor to show.
        public var expressionProblem: String? {
            guard usesExpressions else { return nil }
            do {
                let unknown = Expression.unknownNames(in: try Expression.compile(whenExpression))
                if !unknown.isEmpty { return "when: " + Expression.unknownWords(unknown) }
            } catch {
                return "when: \(error)"
            }
            let tint = colourExpression.trimmingCharacters(in: .whitespaces)
            if !tint.isEmpty {
                let program: Expression.Program
                do { program = try Expression.compile(tint) }
                catch { return "colour: \(error)" }
                // A word alone was meant to name a colour: it is told how one
                // is named, below, and not that it is no field.
                let unknown = Expression.unknownNames(in: program)
                if !unknown.isEmpty, unknown != [tint] { return "colour: " + Expression.unknownWords(unknown) }
                // A word that is no colour, or a number such as mapq, gave no
                // colour, and the rule's own colour stood in unsaid.
                if !program.givesColour {
                    return "colour: \(tint) is not a colour; name one, as orange, write #ff8000, "
                        + "or shade by a number with heat(scale([NM], 0, 8))"
                }
            }
            return nil
        }

        public init(tag: String = "NM", condition: Condition = .present,
                    value: String = "", upperValue: String = "",
                    red: Double = 0.85, green: Double = 0.45, blue: Double = 0.10,
                    enabled: Bool = true) {
            self.tag = tag
            self.condition = condition
            self.value = value
            self.upperValue = upperValue
            self.red = red
            self.green = green
            self.blue = blue
            self.enabled = enabled
        }

        /// Tags this rule needs parsed. Empty for a rule with no tag named.
        public var requiredTag: String? {
            tag.trimmingCharacters(in: .whitespaces).isEmpty ? nil : tag
        }

        public var summary: String {
            guard usesExpressions else { return tagExpression ?? "" }
            let tint = colourExpression.trimmingCharacters(in: .whitespaces)
            return whenExpression.trimmingCharacters(in: .whitespaces) + (tint.isEmpty ? "" : " | " + tint)
        }

        /// A rule saved with a tag and a sign, as the expression that picks the
        /// same reads, for the editor, which takes expressions alone. It still
        /// picks its reads by its tag and sign until its expression is changed.
        public var tagExpression: String? {
            guard let tag = requiredTag?.trimmingCharacters(in: .whitespaces) else { return nil }
            // As samtools writes a tag, [NM]: alone, true when the read has it.
            let named = "[\(tag)]"
            // The tag and sign went by how a value is written alone, and so
            // took 1 for a number's and a text's, which an expression tells apart.
            func written(_ sign: String, _ either: String) -> String {
                let text = "\(named) \(sign) \"\(value)\""
                return Double(value) == nil ? text : "\(named) \(sign) \(value) \(either) \(text)"
            }
            switch condition {
            case .present: return named
            case .absent: return "!" + named
            case .equals: return written("==", "||")
            case .notEquals: return written("!=", "&&")
            case .greaterThan: return "\(named) > \(value)"
            case .atLeast: return "\(named) >= \(value)"
            case .lessThan: return "\(named) < \(value)"
            case .atMost: return "\(named) <= \(value)"
            case .between: return "\(named) >= \(value) && \(named) <= \(upperValue)"
            }
        }

        func matches(text: String?, number: Double?) -> Bool {
            switch condition {
            case .present: return text != nil
            case .absent: return text == nil
            case .equals: return text == value
            case .notEquals: return text != nil && text != value
            case .greaterThan:
                guard let number, let bound = Double(value) else { return false }
                return number > bound
            case .lessThan:
                guard let number, let bound = Double(value) else { return false }
                return number < bound
            case .atLeast:
                guard let number, let bound = Double(value) else { return false }
                return number >= bound
            case .atMost:
                guard let number, let bound = Double(value) else { return false }
                return number <= bound
            case .between:
                guard let number, let low = Double(value), let high = Double(upperValue) else {
                    return false
                }
                return number >= low && number <= high
            }
        }
    }

    public var filter = Filter()
    public var sortKey: SortKey = .start
    public var sortTag = ""
    public var sortDescending = false
    public var groupBy: GroupKey = .none
    public var tagRules: [TagRule] = []
    /// Tags Colour by reads, such as Consensus's UT, held with the reads.
    public var colourTags: [String] = []

    public init() {}

    /// Distinct tags that must be parsed for the active rules.
    public var requiredTags: [String] {
        var seen: [String] = sortKey == .tag && Self.isTag(sortTag) ? [sortTag] : []
        for tag in colourTags where !seen.contains(tag) { seen.append(tag) }
        for rule in tagRules where rule.enabled {
            if rule.usesExpressions {
                // An expression can name any tag, so everything it mentions in
                // capitals is fetched. Over fetching a tag costs a lookup;
                // missing one makes the rule silently never match.
                let source = rule.whenExpression + " " + rule.colourExpression
                for tag in ReadRules.tagsNeeded(by: source) where !seen.contains(tag) { seen.append(tag) }
                continue
            }
            if let tag = rule.requiredTag, !seen.contains(tag) { seen.append(tag) }
        }
        // Split reads are told by their SA tag, read only while Filter asks.
        if filter.onlyKinds.contains(.split) || filter.hiddenKinds.contains(.split), !seen.contains("SA") {
            seen.append("SA")
        }
        // Filter's Where reads its tags as the record is read, and REX's own
        // engine keeps only the tags asked for.
        let only = filter.onlyExpression
        if !only.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for tag in ReadRules.tagsNeeded(by: only) where !seen.contains(tag) { seen.append(tag) }
        }
        return seen
    }

    public static func isTag(_ text: String) -> Bool {
        let characters = Array(text)
        return characters.count == 2 && characters[0].isLetter && characters[0].isASCII
            && (characters[1].isLetter || characters[1].isNumber) && characters[1].isASCII
    }

    /// Two letter uppercase words, which is what a SAM tag looks like.
    /// The tags an expression reads: those it names, NM for mismatches,
    /// which is worked out from it, and RG for library, which goes by it.
    static func tagsNeeded(by source: String) -> [String] {
        var tags = tagsMentioned(in: source)
        let words = source.lowercased()
        if words.contains("mismatches"), !tags.contains("NM") { tags.append("NM") }
        if words.contains("library"), !tags.contains("RG") { tags.append("RG") }
        return tags
    }

    static func tagsMentioned(in source: String) -> [String] {
        var found: [String] = []
        // In brackets, as samtools names one, a tag may be any letters, as [aD].
        let characters = Array(source)
        for i in characters.indices where characters[i] == "[" && i + 3 < characters.count && characters[i + 3] == "]" {
            let tag = String(characters[i + 1...i + 2])
            if isTag(tag), !found.contains(tag) { found.append(tag) }
        }
        var word = ""
        func flush() {
            if word.count == 2, word.allSatisfy({ $0.isUppercase || $0.isNumber }),
               word.first?.isUppercase == true, !found.contains(word) {
                found.append(word)
            }
            word = ""
        }
        for character in source {
            if character.isLetter || character.isNumber { word.append(character) } else { flush() }
        }
        flush()
        return found
    }
}

/// Of the reads starting in each fixed stretch of 50 bases, as IGV gathers
/// them, as many are shown as keep the reads about the depth asked for deep.
public enum Downsampling {
    public static let window = 50
    public static let depth = 1000

    public static func limit(depth: Int, readLength: Int) -> Int {
        max(1, Int((Double(depth) * Double(window) / Double(max(1, readLength))).rounded()))
    }

    /// The reads' middle length, from what their CIGARs give the read.
    public static func readLength(_ lengths: [Int]) -> Int {
        let sorted = lengths.filter { $0 > 0 }.sorted()
        return sorted.isEmpty ? 1 : sorted[(sorted.count - 1) / 2]
    }

    /// Keep the lowest ranks. In deep stretches the high byte alone puts
    /// most reads on one side of the cutoff. Only its bucket needs sorting.
    static func thin(_ candidates: [Int], hashes: ContiguousArray<UInt64>, limit: Int, keep: inout [Bool]) {
        // Nothing to hide. The walk over the buckets below needs more reads than the limit.
        guard candidates.count > limit else { return }
        var remaining = limit
        var boundary = candidates
        if candidates.count >= 256 {
            func bucket(_ i: Int) -> Int { Int(rank(hashes[i]) >> 56) }
            var sizes = [Int](repeating: 0, count: 256)
            for i in candidates { sizes[bucket(i)] += 1 }
            var cutoff = 0
            while remaining > sizes[cutoff] {
                remaining -= sizes[cutoff]
                cutoff += 1
            }
            boundary = []
            boundary.reserveCapacity(sizes[cutoff])
            for i in candidates {
                let b = bucket(i)
                if b > cutoff { keep[i] = false }
                if b == cutoff { boundary.append(i) }
            }
        }
        guard boundary.count > remaining else { return }
        boundary.sort {
            let a = rank(hashes[$0]), b = rank(hashes[$1])
            return a != b ? a < b : $0 < $1
        }
        for i in boundary.dropFirst(remaining) { keep[i] = false }
    }

    /// Where a read stands to be kept: the lowest are. From its name alone,
    /// so it is the same in every window, at every zoom, and the same for a
    /// read's mate and its other alignments.
    @inline(__always)
    public static func rank(_ nameHash: UInt64) -> UInt64 {
        var z = nameHash &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Sessions

/// Rules as a session file keeps them. Every field is optional on the way in,
/// as Settings are: one missing or unreadable takes its default, and the rest
/// are kept.
extension ReadRules {
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        filter = values.read(.filter, or: filter)
        sortKey = values.read(.sortKey, or: sortKey)
        sortTag = values.read(.sortTag, or: sortTag)
        sortDescending = values.read(.sortDescending, or: sortDescending)
        groupBy = values.read(.groupBy, or: groupBy)
        tagRules = values.read(.tagRules, or: tagRules)
    }
}

extension ReadRules.Filter {
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        minimumMappingQuality = values.read(.minimumMappingQuality, or: minimumMappingQuality)
        hideDuplicates = values.read(.hideDuplicates, or: hideDuplicates)
        hideSecondary = values.read(.hideSecondary, or: hideSecondary)
        hideSupplementary = values.read(.hideSupplementary, or: hideSupplementary)
        requireSoftClip = values.read(.requireSoftClip, or: requireSoftClip)
        minimumInsertSize = values.read(.minimumInsertSize, or: minimumInsertSize)
        maximumInsertSize = values.read(.maximumInsertSize, or: maximumInsertSize)
        minimumReadLength = values.read(.minimumReadLength, or: minimumReadLength)
        maximumReadLength = values.read(.maximumReadLength, or: maximumReadLength)
        onlyExpression = values.read(.onlyExpression, or: onlyExpression)
        motif = values.read(.motif, or: motif)
        motifPlace = values.read(.motifPlace, or: motifPlace)
        downsample = values.read(.downsample, or: downsample)
        downsampleDepth = values.read(.downsampleDepth, or: downsampleDepth)
        onlyKinds = values.read(.onlyKinds, or: onlyKinds)
        hiddenKinds = values.read(.hiddenKinds, or: hiddenKinds)
        // Only Clipped, from before every kind had its own choice, is now
        // clipped reads alone among the kinds.
        if requireSoftClip {
            requireSoftClip = false
            onlyKinds.insert(.clipped)
        }
    }
}

extension ReadRules.TagRule {
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.read(.id, or: id)
        tag = values.read(.tag, or: tag)
        condition = values.read(.condition, or: condition)
        value = values.read(.value, or: value)
        upperValue = values.read(.upperValue, or: upperValue)
        red = values.read(.red, or: red)
        green = values.read(.green, or: green)
        blue = values.read(.blue, or: blue)
        enabled = values.read(.enabled, or: enabled)
        whenExpression = values.read(.whenExpression, or: whenExpression)
        colourExpression = values.read(.colourExpression, or: colourExpression)
    }
}

/// Each choice by its name in the code rather than its title, so a menu can
/// be reworded without a saved session losing what was picked.
extension ReadRules.SortKey: Codable {
    public init(from decoder: Decoder) throws { self = try Self.decodeCase(decoder) }
    public func encode(to encoder: Encoder) throws { try encodeCase(encoder) }
}

extension ReadRules.GroupKey: Codable {
    public init(from decoder: Decoder) throws { self = try Self.decodeCase(decoder) }
    public func encode(to encoder: Encoder) throws { try encodeCase(encoder) }
}

extension ReadRules.TagRule.Condition: Codable {
    public init(from decoder: Decoder) throws { self = try Self.decodeCase(decoder) }
    public func encode(to encoder: Encoder) throws { try encodeCase(encoder) }
}
