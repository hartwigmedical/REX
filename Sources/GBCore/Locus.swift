import Foundation

/// A contig and a 0-based half-open interval on it.
public struct Locus: Hashable, Sendable, Codable {
    public var contig: String
    public var start: Int
    public var end: Int

    public init(contig: String, start: Int, end: Int) {
        self.contig = contig
        self.start = max(0, start)
        self.end = max(self.start + 1, end)
    }

    public var length: Int { end - start }
    public var centre: Int { start + length / 2 }

    /// True when `other` lies wholly inside this one.
    public func contains(_ other: Locus) -> Bool {
        contig == other.contig && start <= other.start && end >= other.end
    }

    /// htslib locus string, always 1-based and inclusive whatever is displayed,
    /// because that is what htslib parses.
    public var regionString: String { "\(contig):\(start + 1)-\(end)" }

    /// For display. Honours the coordinate base the user chose.
    @MainActor
    public var displayString: String {
        let from = Coordinates.format(start)
        let to = Coordinates.grouped(Coordinates.show(end - 1))
        return "\(contig):\(from)-\(to)"
    }

    /// The one base a file writes as chr:position, counting from 1. A contig's
    /// name can hold a colon of its own.
    public static func base(_ text: String) -> Locus? {
        guard let colon = text.lastIndex(of: ":"),
              let position = Int(text[text.index(after: colon)...].replacingOccurrences(of: ",", with: "")), position > 0
        else { return nil }
        return Locus(contig: String(text[..<colon]), start: position - 1, end: position)
    }

    /// Parses a locus written more or less any reasonable way.
    ///
    /// People paste these out of spreadsheets, BED files, VCFs and chat, so the
    /// separators vary. Accepted, among others:
    ///
    ///   chr1:180724          chr1 180724          chr1\t180724
    ///   chr1:180,724-181,000 chr1:180724..181000  chr1-180724-181000
    ///   chr1 180724 181000   1:180724             chr1:180724+500
    ///   chr1:180724,181000   chr1:180724–181000
    ///
    /// A contig on its own selects the whole contig. A single position opens a
    /// window around it rather than a one base range nobody wants.
    ///
    /// With `rangeOnly`, as a slice takes a region, only a contig, a start and
    /// an end are read, and the end is held to the contig. What the locus box
    /// would read some other way, a contig alone, a position, a width, an end
    /// before its start or text after the end, is refused.
    ///
    /// Positions are counted from `base`, the end inclusive either way, as
    /// `displayString` writes them: text typed where positions are shown from
    /// 0 is read from 0, so a range edited in the box lands where it reads.
    ///
    /// Text that does not read as written is read again with its slips
    /// around the colon and with spaces put right (`forgiving`).
    public static func parse(_ text: String, rangeOnly: Bool = false, base: CoordinateBase = .one,
                             contigLength: (String) -> Int?) -> Locus? {
        if let read = parseAsWritten(text, rangeOnly: rangeOnly, base: base, contigLength: contigLength) {
            return read
        }
        let forgiven = forgiving(text)
        guard forgiven != text else { return nil }
        return parseAsWritten(forgiven, rangeOnly: rangeOnly, base: base, contigLength: contigLength)
    }

    /// The text with the slips people make around the colon and with spaces
    /// put right: spaces that are not plain ones, as text copied from a web
    /// page or a spreadsheet carries, a semicolon for the colon, spaces
    /// around the colon, and a space inside "chr 17". Tried only once the
    /// text as written fails, so nothing that read before reads differently.
    static func forgiving(_ text: String) -> String {
        String(text.map { $0.isWhitespace ? " " : $0 == ";" ? ":" : $0 })
            .replacingOccurrences(of: #" *: *"#, with: ":", options: .regularExpression)
            .replacingOccurrences(of: #"^ *chr +"#, with: "chr", options: .regularExpression)
    }

    private static func parseAsWritten(_ text: String, rangeOnly: Bool, base: CoordinateBase,
                                       contigLength: (String) -> Int?) -> Locus? {
        let offset = base.offset
        // Underscores are stripped only between digits, where they are a
        // thousands separator. Stripping them everywhere destroyed every
        // contig whose name carries one: chrUn_KI270322v1, the _alt and
        // _random scaffolds, and the decoys.
        func stripDigitGroupings(_ value: String) -> String {
            let characters = Array(value)
            var out = ""
            out.reserveCapacity(characters.count)
            for (offset, character) in characters.enumerated() {
                guard character == "_" else { out.append(character); continue }
                let before = offset > 0 ? characters[offset - 1] : " "
                let after = offset + 1 < characters.count ? characters[offset + 1] : " "
                if !(before.isNumber && after.isNumber) { out.append(character) }
            }
            return out
        }

        // A comma groups thousands only with three digits after it, as in
        // 29,415,640. Any other separates, as in chr2:29415640,29446394,
        // which dropping every comma ran together into one position.
        func separatingCommas(_ value: String) -> String {
            let characters = Array(value)
            var out = ""
            out.reserveCapacity(characters.count)
            for (offset, character) in characters.enumerated() {
                guard character == "," else { out.append(character); continue }
                let digits = characters[(offset + 1)...].prefix { $0.isNumber }
                if !(offset > 0 && characters[offset - 1].isNumber && digits.count == 3) { out.append(" ") }
            }
            return out
        }

        let cleaned = stripDigitGroupings(separatingCommas(
            text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "–", with: "-")))
        guard !cleaned.isEmpty else { return nil }

        /// Resolves a name as written, then as another file would spell it.
        func resolve(_ name: String) -> (name: String, length: Int)? {
            for spelling in ContigNames.spellings(of: name) {
                if let length = contigLength(spelling) { return (spelling, length) }
            }
            return nil
        }

        /// Everything after the contig, split on the range separators and on
        /// spaces, as in "chr1: 100 - 200" or "chr17:7675088 C>T".
        func pieces(_ text: String) -> [String] {
            text.replacingOccurrences(of: "..", with: "-")
                .split(whereSeparator: { $0 == "-" || $0 == "+" || $0.isWhitespace })
                .map(String.init)
                .filter { !$0.isEmpty }
        }

        /// Nothing for the whole contig, a position for a window around it,
        /// or a start and an end, or a width.
        func locus(on contig: (name: String, length: Int), _ text: String) -> Locus? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard contig.length > 0, !text.hasPrefix("-") else { return nil }
            let width = text.contains("+")
            // Keep the separator until its meaning has been checked. Splitting
            // first made a width indistinguishable from an inclusive end.
            if rangeOnly {
                guard text.range(of: #"^[0-9]+(?:\s*(?:-|\.\.)\s*|\s+)[0-9]+$"#,
                                 options: .regularExpression) != nil else { return nil }
            } else if width {
                guard text.range(of: #"^[0-9]+\s*\+\s*[0-9]+$"#,
                                 options: .regularExpression) != nil else { return nil }
            }
            let rest = pieces(text)
            if rangeOnly {
                guard rest.count == 2, let from = Int(rest[0]), let to = Int(rest[1]),
                      from >= offset, from <= to, from - offset < contig.length else { return nil }
                return Locus(contig: contig.name, start: from - offset, end: min(to - offset, contig.length - 1) + 1)
            }
            if rest.isEmpty {
                return Locus(contig: contig.name, start: 0, end: contig.length)
            }

            guard let from = Int(rest[0]), from >= offset else { return nil }

            if rest.count >= 2, let to = Int(rest[1]) {
                // An explicit plus always adds a width. Keep accepting a
                // smaller second number as a width for navigation too.
                let adds = width || to < from
                guard !adds || to > 0 else { return nil }
                let (last, overflow) = adds ? from.addingReportingOverflow(to) : (to, false)
                guard !overflow else { return nil }
                let (end, past) = (last - offset).addingReportingOverflow(1)
                guard !past else { return nil }
                return Locus(contig: contig.name, start: from - offset, end: end)
            }

            // A bare position opens a window around it.
            let padding = 250
            let (end, overflow) = from.addingReportingOverflow(padding + 1 - offset)
            guard !overflow else { return nil }
            return Locus(contig: contig.name,
                         start: max(0, from - offset - padding),
                         end: end)
        }

        // A contig whose name holds colons, as the HLA alleles do in
        // HLA-A*01:01:01:01, is matched before a colon is read as the
        // separator: the whole text, or everything before the last colon.
        if !rangeOnly, let whole = resolve(cleaned), whole.length > 0 {
            return Locus(contig: whole.name, start: 0, end: whole.length)
        }
        if let colon = cleaned.lastIndex(of: ":"), let named = resolve(String(cleaned[..<colon])),
           let found = locus(on: named, String(cleaned[cleaned.index(after: colon)...])) {
            return found
        }

        // Split on everything people use between a contig and its coordinates,
        // keeping the range separator distinguishable from the contig separator.
        let normalised = cleaned
            .replacingOccurrences(of: "..", with: "-")
            .replacingOccurrences(of: ":", with: " ")
            .replacingOccurrences(of: "\t", with: " ")

        // A range written with a dash needs care, because a contig name can
        // contain one. The contig is taken first, then the rest is split.
        var fields = normalised.split(whereSeparator: { $0 == " " }).map(String.init)
        guard var first = fields.first else { return nil }
        fields.removeFirst()

        var contig = resolve(first)

        // Written with no separator but a dash, as in chr1-180724-181000. The
        // contig is taken up to the first dash that leaves a resolvable name,
        // which also copes with contigs that contain a dash themselves.
        if contig == nil, first.contains("-") {
            let pieces = first.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            for take in stride(from: pieces.count - 1, through: 1, by: -1) {
                let candidate = pieces[0..<take].joined(separator: "-")
                if let resolved = resolve(candidate) {
                    contig = resolved
                    fields = [pieces[take...].joined(separator: "-")] + fields
                    first = candidate
                    break
                }
            }
        }

        guard let contig else { return nil }

        // Everything after the contig, re-joined then split on dashes, which is
        // safe now that the contig has been taken off the front.
        return locus(on: contig, fields.joined(separator: " "))
    }

    /// `span` bases centred on a 0-based position.
    public static func around(_ position: Int, on contig: String, span: Int) -> Locus {
        Locus(contig: contig, start: max(0, position - span / 2), end: position + span / 2)
    }

    public func zoomed(by factor: Double, around anchor: Int? = nil) -> Locus {
        zoomed(toLength: Int(Double(length) * factor), around: anchor)
    }

    /// `width` bases wide, 40 at least, the anchor, or else the centre, as
    /// far into it as it was, moved along to start no earlier than the
    /// contig. Cut at the contig's start instead, a view zoomed out near it
    /// lost what it would have had before it: the zoom slider taken to the
    /// whole of a 172 kb contig from a view at 73 kb gave 92% of it, and each
    /// drag after came only part of the rest of the way. Asked for by a
    /// factor, a width came out a base short one time in fourteen.
    public func zoomed(toLength width: Int, around anchor: Int? = nil) -> Locus {
        let pivot = anchor ?? centre
        let newLength = max(40, width)
        let offset = Double(pivot - start) / Double(length)
        let newStart = max(0, pivot - Int(Double(newLength) * offset))
        return Locus(contig: contig, start: newStart, end: newStart + newLength)
    }

    public func panned(by bases: Int) -> Locus {
        Locus(contig: contig, start: start + bases, end: end + bases)
    }

    public func clamped(to contigLength: Int) -> Locus {
        let span = min(length, contigLength)
        var newStart = min(max(0, start), max(0, contigLength - span))
        if newStart < 0 { newStart = 0 }
        return Locus(contig: contig, start: newStart, end: newStart + span)
    }
}
