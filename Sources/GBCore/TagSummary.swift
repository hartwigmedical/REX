import CHTSlib

/// A tag the reads in view carry, with its SAM type and the values seen, for
/// the list of what Filter's Where can name: tags differ by aligner and by
/// pipeline, so the list says which these reads have.
public struct TagSummary: Sendable, Equatable {
    public let tag: String
    /// SAM's type: i a whole number, f a decimal, Z text, A one character,
    /// H hex and B an array.
    public let type: Character
    /// How many of the reads looked at carry it.
    public var reads = 0
    public var lowest: Double?
    public var highest: Double?
    /// The first few text values seen, and whether there were more.
    public var values: [String] = []
    public var moreValues = false

    /// Text values listed before the rest are only counted as more.
    static let valuesListed = 4

    /// What the tag holds, as the list says it.
    public var holds: String {
        switch type {
        case "i", "f":
            guard let lowest, let highest else { return "a number" }
            func written(_ value: Double) -> String {
                value == value.rounded() ? String(Int(value)) : String(format: "%.3g", value)
            }
            return lowest == highest ? "a number, \(written(lowest))" : "a number, \(written(lowest)) to \(written(highest))"
        case "B":
            return "an array, which an expression cannot read"
        default:
            if moreValues { return "text, as \(values.prefix(2).map { "\"\($0)\"" }.joined(separator: ", ")) and more" }
            return "text: " + values.map { "\"\($0)\"" }.joined(separator: ", ")
        }
    }

    /// The tags of the first `limit` reads over `locus`, in the order first
    /// met, and how many reads were looked at.
    public static func survey(reader: BamReader, locus: Locus, limit: Int = 2_000) throws -> (tags: [TagSummary], reads: Int) {
        var found: [String: TagSummary] = [:]
        var order: [String] = []
        var looked = 0
        try reader.forEachRecord(region: locus.regionString) { record in
            looked += 1
            var field = bam_aux_first(record)
            while let at = field {
                let tag = String(decoding: UnsafeBufferPointer(start: UnsafePointer(at - 2), count: 2), as: UTF8.self)
                let type = Character(UnicodeScalar(at[0]))
                if found[tag] == nil {
                    found[tag] = TagSummary(tag: tag, type: Self.kind(type))
                    order.append(tag)
                }
                found[tag]?.note(at, type: type)
                field = bam_aux_next(record, at)
            }
            return looked < limit
        }
        return (order.compactMap { found[$0] }, looked)
    }

    /// i for every whole-number type, as an expression reads them alike.
    private static func kind(_ type: Character) -> Character {
        "cCsSiI".contains(type) ? "i" : (type == "d" ? "f" : type)
    }

    private mutating func note(_ field: UnsafeMutablePointer<UInt8>, type: Character) {
        reads += 1
        switch Self.kind(type) {
        case "i", "f":
            let value = Self.kind(type) == "i" ? Double(bam_aux2i(field)) : bam_aux2f(field)
            lowest = min(lowest ?? value, value)
            highest = max(highest ?? value, value)
        case "A":
            remember(String(UnicodeScalar(UInt8(bitPattern: bam_aux2A(field)))))
        case "Z", "H":
            if let text = bam_aux2Z(field) { remember(String(cString: text)) }
        default:
            break
        }
    }

    private mutating func remember(_ value: String) {
        guard !values.contains(value) else { return }
        if values.count < Self.valuesListed { values.append(value) } else { moreValues = true }
    }
}
