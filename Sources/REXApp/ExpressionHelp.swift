import GBCore

/// What Filter's Where and the colour rules take, as the (i) beside each
/// lists it and its tooltip says it: samtools' words with what each gives,
/// REX's own, and the tags the reads in view carry with the values seen.
enum ExpressionHelp {
    static func intro(colours: Bool) -> String {
        colours
            ? "A rule picks reads as samtools view -e picks them, and the first rule to pick a read colours it: "
                + "the swatch, a name as orange, #ff8000, or heat(scale([NM], 0, 8)) worked out from the read."
            : "Written as samtools view -e writes a filter, so one expression works in both. "
                + "A word REX does not know hides nothing, and says so."
    }

    /// The (i)'s table: each word, in code type, and what it gives.
    static func table(tags: [TagSummary], looked: Int, colours: Bool) -> [[String]] {
        var rows: [[String]] = [["Words", "Give"]]
        // This BAM's own tags first: they differ by aligner and pipeline.
        if !tags.isEmpty {
            rows.append(["**Tags in these reads**", "of the first \(looked) in view"])
            rows += tags.map { [code("[\($0.tag)]"), "\($0.holds), on \($0.reads)"] }
        }
        for group in Expression.help {
            rows.append(["**\(group.heading)**", ""])
            rows += group.terms.map { [code($0.words), $0.gives] }
        }
        if colours {
            rows.append(["**Colours**", ""])
            rows.append([code("rgb(r, g, b)"), "a colour, each part 0 to 255"])
            rows.append([code("gray(v)"), "a grey, 0 to 255"])
            rows.append([code("heat(x)"), "cool to hot as x goes from 0 to 1"])
            rows.append([code("scale(v, low, high)"), "v from low to high as 0 to 1, for heat"])
            rows.append([code("orange"), "or by name: " + Expression.colourNames.filter { $0 != "orange" }.joined(separator: ", ")])
        }
        return rows
    }

    /// The same as plain text, for the tooltip.
    static func tooltip(tags: [TagSummary], looked: Int, colours: Bool) -> String {
        var lines = [intro(colours: colours)]
        if !tags.isEmpty {
            lines.append("")
            lines.append("Tags in these reads, of the first \(looked) in view")
            lines += tags.map { "  [\($0.tag)]   \($0.holds), on \($0.reads)" }
        }
        for group in Expression.help {
            lines.append("")
            lines.append(group.heading)
            lines += group.terms.map { "  \($0.words)   \($0.gives)" }
        }
        return lines.joined(separator: "\n")
    }

    /// Each word in code type, so a bracket, a star or an underscore in it
    /// reads as written.
    private static func code(_ words: String) -> String {
        words.components(separatedBy: "  ").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.map { "`\($0)`" }.joined(separator: "  ")
    }
}
