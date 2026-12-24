import CHTSlib

// What Filter asks of a read, and an expression REX reads, in the words
// samtools view -e takes, for the command Export shows beside its file.

extension Expression.Program {
    /// This expression in samtools' words alone, REX's own and its older ones
    /// put in them. Throws, naming it, for a word samtools has nothing for.
    public func inSamtoolsWords() throws -> String { try Expression.samtools(root) }
}

extension Expression {
    /// What samtools calls REX's own words, those it can say. A flag's word is
    /// 1 or 0 to REX, and its bit's value to samtools.
    private static let samtoolsWords = [
        "elsewhere": "(\(ReadRules.Filter.mateElsewhere))",
        "length": "length(seq)", "span": "(endpos - pos + 1)", "insert": "sqrt(tlen * tlen)", "clip": "sclen",
        "contig": "rname", "reverse": "(flag.reverse != 0)", "duplicate": "(flag.dup != 0)",
        "secondary": "(flag.secondary != 0)", "supplementary": "(flag.supplementary != 0)",
        "paired": "(flag.paired != 0)", "proper": "(flag.proper_pair != 0)", "first": "(flag.read1 != 0)",
    ]

    private static func unsaid(_ word: String) -> Failure { Failure("samtools has no word for \(word)") }

    /// How tightly an operator binds, loosest first, as samtools has it.
    private static func strength(_ op: String) -> Int {
        switch op {
        case "and", "or": 1
        case "==", "!=", "=~", "!~": 2
        case "<", "<=", ">", ">=": 3
        case "|": 4
        case "^": 5
        case "&": 6
        case "+", "-": 7
        default: 8
        }
    }
    private static let unary = 9

    /// A node as samtools reads it, in brackets where an operator beside it
    /// binds as tightly or tighter.
    static func samtools(_ node: Node, beside: Int = 0) throws -> String {
        func bracketed(_ text: String, _ own: Int) -> String { own <= beside ? "(\(text))" : text }
        func joined(_ left: Node, _ op: String, _ right: String) throws -> String {
            // A run of one operator is read from its start without brackets,
            // but for a comparison's, read from its end.
            let own = strength(op)
            var runs = false
            if case .binary(op, _, _) = left { runs = own != 2 && own != 3 }
            let sign = ["and": "&&", "or": "||"][op] ?? op
            return bracketed("\(try samtools(left, beside: runs ? own - 1 : own)) \(sign) \(right)", own)
        }

        switch node {
        case .literal(.number(let value)):
            guard value.isFinite else { throw unsaid("a number that large") }
            return Int(exactly: value).map(String.init) ?? "\(value)"
        case .literal(.text(let text)): return quoted(text)
        case .literal(.truth(let value)): return value ? "1" : "0"
        case .literal: throw unsaid("a colour")
        case .tag(let name): return "[\(name)]"
        case .reference(let name):
            let word = name.lowercased()
            if samtoolsFields.contains(word) { return word }
            if let words = samtoolsWords[word] { return words }
            guard isTag(name) else { throw unsaid(name) }
            return "[\(name)]"
        case .unary(let op, let operand):
            return bracketed((op == "not" ? "!" : op) + (try samtools(operand, beside: unary)), unary)
        case .binary(let op, let left, let right):
            return try joined(left, op, try samtools(right, beside: strength(op)))
        case .match(let subject, let pattern, let negated):
            return try joined(subject, negated ? "!~" : "=~", quoted(pattern.source))
        case .call(let name, let arguments):
            switch name {
            case "abs":
                let value = try samtools(arguments[0], beside: strength("*"))
                return "sqrt(\(value) * \(value))"
            case "tag":
                guard case .literal(.text(let tag)) = arguments[0], isTagName(tag) else { throw unsaid(name) }
                return "[\(tag)]"
            case "has", "exists", "default", "length", "avg", "sqrt", "log", "exp", "pow":
                return "\(name == "has" ? "exists" : name)(\(try arguments.map { try samtools($0) }.joined(separator: ", ")))"
            case "min", "max":
                guard arguments.count == 1 else { throw unsaid("the \(name) of several values") }
                return "\(name)(\(try samtools(arguments[0])))"
            default: throw unsaid(name)
            }
        }
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

extension ReadRules.Filter {
    /// A pair whose mate is placed on another contig.
    static let mateElsewhere = "flag.paired && !flag.munmap && mrefid >= 0 && mrefid != refid"

    /// What samtools' -q and -F cannot say of this filter, for its -e: nil
    /// when they say it all. Downsampling is the view's alone, and not in it.
    public func samtoolsExpression() throws -> String? {
        func any(_ kinds: [String]) -> String { kinds.map { $0.contains("&&") ? "(\($0))" : $0 }.joined(separator: " || ") }
        // Each a condition of its own, in brackets where it has an || in it.
        var asked: [String] = []
        let only = Kind.allCases.filter(onlyKinds.contains).map(Self.samtools)
        if !only.isEmpty { asked.append(only.count == 1 && !only[0].contains("||") ? only[0] : "(\(any(only)))") }
        asked += Kind.allCases.filter(hiddenKinds.contains).map { "!(\(Self.samtools($0)))" }
        if requireSoftClip { asked.append("(\(Self.samtools(.clipped)))") }
        if minimumInsertSize > 0 {
            asked.append("((\(Self.mateElsewhere)) || tlen >= \(minimumInsertSize) || tlen <= -\(minimumInsertSize))")
        }
        if maximumInsertSize > 0 {
            asked.append("flag.paired && !flag.munmap && mrefid == refid && tlen != 0"
                         + " && tlen >= -\(maximumInsertSize) && tlen <= \(maximumInsertSize)")
        }
        // By its bases, or its CIGAR where it was stored without them.
        if minimumReadLength > 0 { asked.append("(length(seq) >= \(minimumReadLength) || qlen >= \(minimumReadLength))") }
        if maximumReadLength > 0 { asked.append("length(seq) <= \(maximumReadLength) && qlen <= \(maximumReadLength)") }
        if let motif = motifExpression { asked.append(motif) }
        if let only = RecordChecks.expression(of: self) {
            let words = try only.inSamtoolsWords()
            if case .binary("or", _, _) = only.root { asked.append("(\(words))") } else { asked.append(words) }
        }
        return asked.isEmpty ? nil : asked.joined(separator: " && ")
    }

    private static func samtools(_ kind: Kind) -> String {
        switch kind {
        case .duplicate: "flag.dup"
        case .secondary: "flag.secondary"
        case .supplementary: "flag.supplementary"
        case .unmappedMate: "flag.unmap"
        case .clipped: "sclen > 0 || hclen > 0"
        case .split: "exists([SA])"
        case .mateElsewhere: mateElsewhere
        }
    }

    /// The motif looked for in the bases as stored, which a reverse read's
    /// are as the other strand reads them, its first bases last.
    private var motifExpression: String? {
        guard let masks = RecordChecks.masks(motif), !masks.isEmpty else { return nil }
        // Each letter as every base it takes in, N and the like among them.
        func pattern(_ masks: [UInt8], first: Bool, last: Bool) -> String {
            let letters = masks.map { mask -> String in
                guard mask != 15 else { return "[^=]" }
                let taken = zip(UInt8(1)..., "ACMGRSVTWYHKDBN").filter { $0.0 & mask == $0.0 }.map { String($0.1) }.joined()
                return taken.count == 1 ? taken : "[\(taken)]"
            }
            return "seq =~ \"\(first ? "^" : "")\(letters.joined())\(last ? "$" : "")\""
        }
        let forward = pattern(masks, first: motifPlace == .start, last: motifPlace == .end)
        let reverse = pattern(masks.reversed().map(RecordChecks.complement), first: motifPlace == .end, last: motifPlace == .start)
        return forward == reverse ? forward : "((!flag.reverse && \(forward)) || (flag.reverse && \(reverse)))"
    }
}
