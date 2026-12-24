import Foundation

/// A small expression language for picking and colouring reads, in the words
/// samtools view -e filters with, so one expression works in both: [NM] > 2,
/// flag.proper_pair, tlen, sclen, rname, seq =~ "^CCCA".
///
/// The fixed conditions, "NM is at least 3", answer the easy questions and
/// nothing else. Real use looks like "reads whose NM is high for their length",
/// or "shade by alignment score", and neither fits a dropdown. So a rule can
/// carry two expressions instead: one deciding whether it applies, one
/// producing the colour; and Filter's Where one picking the reads shown.
///
/// It takes samtools' precedence and its unknown values: a tag the read lacks
/// fails every comparison, == and != alike, leaves a sum unknown, and is false
/// to !, && and ||. Text is text, whatever it looks like: BC:Z:007 is not 7.
/// REX's own words from before, insert, clip, has(SA) and the like, still read,
/// so a saved rule keeps working; the help shows samtools'.
///
/// It is deliberately small. No variables, no control flow, no user defined
/// functions: it reads one read and returns one answer.
public enum Expression {

    // MARK: - Values

    public enum Value: Equatable, Sendable {
        case number(Double)
        case text(String)
        case truth(Bool)
        case colour(red: Double, green: Double, blue: Double)
        /// A tag the read does not carry. Not an error: most reads lack most
        /// tags, and a rule that mentions one should simply not match.
        case missing

        public var asNumber: Double? {
            switch self {
            case .number(let value): value
            case .truth(let value): value ? 1 : 0
            case .text, .colour, .missing: nil
            }
        }

        public var asBool: Bool {
            switch self {
            case .truth(let value): value
            case .number(let value): value != 0
            // Text is true to samtools, empty too.
            case .text, .colour: true
            case .missing: false
            }
        }

        public var asText: String {
            switch self {
            case .text(let value): value
            // One past the largest whole number an Int holds is written as it is.
            case .number(let value): Int(exactly: value).map(String.init) ?? String(value)
            case .truth(let value): value ? "true" : "false"
            case .colour(let r, let g, let b):
                "rgb(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)))"
            case .missing: ""
            }
        }
    }

    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// What a read looks like to an expression.
    public struct Context: Sendable {
        public var fields: [String: Value]
        public var tags: [String: Value]

        public init(fields: [String: Value] = [:], tags: [String: Value] = [:]) {
            self.fields = fields
            self.tags = tags
        }

        func lookup(_ name: String) -> Value {
            if let field = fields[name.lowercased()] { return field }
            return tag(name)
        }

        func tag(_ name: String) -> Value { tags[name] ?? .missing }
    }

    // MARK: - Nodes

    indirect enum Node: Sendable {
        case literal(Value)
        case reference(String)
        /// A tag in brackets, as samtools names one: [NM], [aD].
        case tag(String)
        case unary(String, Node)
        case binary(String, Node, Node)
        /// =~ or !~ against a pattern written out, compiled once.
        case match(Node, Pattern, negated: Bool)
        case call(String, [Node])
    }

    /// A POSIX extended regular expression, unanchored, compiled with the
    /// same regcomp samtools matches with.
    final class Pattern: @unchecked Sendable {
        let source: String
        private let compiled: UnsafeMutablePointer<regex_t>

        private init(_ source: String, _ compiled: UnsafeMutablePointer<regex_t>) {
            self.source = source
            self.compiled = compiled
        }

        deinit {
            regfree(compiled)
            compiled.deallocate()
        }

        static func compile(_ source: String) throws -> Pattern {
            let compiled = UnsafeMutablePointer<regex_t>.allocate(capacity: 1)
            let status = regcomp(compiled, source, REG_EXTENDED | REG_NOSUB)
            guard status == 0 else {
                var message = [CChar](repeating: 0, count: 200)
                regerror(status, compiled, &message, message.count)
                compiled.deallocate()
                let reason = String(decoding: message.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                throw Failure("\"\(source)\" is not a regular expression: \(reason)")
            }
            return Pattern(source, compiled)
        }

        /// regexec only reads a compiled pattern, so threads share one.
        func matches(_ text: String) -> Bool { regexec(compiled, text, 0, nil, 0) == 0 }
    }

    /// A parsed expression, compiled once and applied to many reads.
    public struct Program: Sendable {
        let root: Node
        public let source: String
        /// The fields it names, in lower case, so a read's are worked out only
        /// when an expression names them.
        public let names: Set<String>

        public func evaluate(_ context: Context) throws -> Value {
            try Expression.evaluate(root, context)
        }

        /// True when the expression holds for this read. A missing tag makes
        /// the answer false rather than an error.
        public func matches(_ context: Context) -> Bool {
            (try? Expression.truth(root, context)) ?? false
        }

        public func colour(_ context: Context) -> (red: Double, green: Double, blue: Double)? {
            guard case .colour(let r, let g, let b) = try? evaluate(context) else { return nil }
            return (r, g, b)
        }

        /// Whether it can give a colour at all: one named or written as
        /// #rrggbb, or rgb, gray or heat. A number, a field or a tag on its
        /// own gives none, and the rule's own colour stood in unsaid.
        public var givesColour: Bool {
            switch root {
            case .literal(.colour): true
            case .call(let name, _): ["rgb", "gray", "grey", "heat"].contains(name)
            case .reference(let name): colours[name.lowercased()] != nil && !fieldNames.contains(name.lowercased())
            default: false
            }
        }
    }

    public static func compile(_ source: String) throws -> Program {
        var parser = Parser(tokens: try tokenise(source))
        let root = try parser.parseExpression()
        try parser.expectEnd()
        return Program(root: root, source: source, names: names(in: root))
    }

    /// Every name a node reads, in lower case.
    private static func names(in node: Node) -> Set<String> {
        switch node {
        case .literal, .tag: []
        case .reference(let name): [name.lowercased()]
        case .unary(_, let operand): names(in: operand)
        case .binary(_, let left, let right): names(in: left).union(names(in: right))
        case .match(let subject, _, _): names(in: subject)
        case .call(_, let arguments): arguments.reduce(into: Set<String>()) { $0.formUnion(names(in: $1)) }
        }
    }

    // MARK: - Lexing

    enum Token: Equatable {
        case number(Double)
        case text(String)
        case name(String)
        case tag(String)
        case symbol(String)
        case colour(red: Double, green: Double, blue: Double)
    }

    /// Longest first, so != is not read as ! and =, nor =~ as = and ~.
    static let symbols = ["<=", ">=", "==", "!=", "=~", "!~", "&&", "||", "<", ">", "+", "-", "*", "/", "%",
                          "&", "|", "^", "~", "(", ")", ",", "=", "!"]

    static func tokenise(_ source: String) throws -> [Token] {
        var tokens: [Token] = []
        let characters = Array(source)
        var i = 0
        func at(_ index: Int) -> Character? { index < characters.count ? characters[index] : nil }
        func isDigit(_ character: Character?) -> Bool { character.map { $0.isASCII && $0.isNumber } ?? false }

        while i < characters.count {
            let character = characters[i]
            if character.isWhitespace { i += 1; continue }

            // A number as samtools takes one: decimal, with an exponent as
            // 1e5, or 0x and hex digits as 0x400.
            if isDigit(character) || (character == "." && isDigit(at(i + 1))) {
                if character == "0", at(i + 1) == "x" || at(i + 1) == "X", at(i + 2)?.isHexDigit == true {
                    i += 2
                    var digits = ""
                    while let next = at(i), next.isHexDigit { digits.append(next); i += 1 }
                    guard let value = Int64(digits, radix: 16) else { throw Failure("0x\(digits) is too large") }
                    tokens.append(.number(Double(value)))
                    continue
                }
                var text = ""
                while let next = at(i), isDigit(next) || next == "." { text.append(next); i += 1 }
                if at(i) == "e" || at(i) == "E",
                   isDigit(at(i + 1)) || ((at(i + 1) == "+" || at(i + 1) == "-") && isDigit(at(i + 2))) {
                    text.append("e")
                    i += 1
                    if let sign = at(i), sign == "+" || sign == "-" { text.append(sign); i += 1 }
                    while let next = at(i), isDigit(next) { text.append(next); i += 1 }
                }
                guard let value = Double(text) else { throw Failure("'\(text)' is not a number") }
                tokens.append(.number(value))
                continue
            }

            // A colour as a colour picker writes it, #ff8000.
            if character == "#" {
                let digits = String(characters[(i + 1)...].prefix { $0.isHexDigit }.prefix(6))
                guard digits.count == 6, let value = Int(digits, radix: 16) else {
                    throw Failure("a colour is # and six hex digits, as #ff8000")
                }
                tokens.append(.colour(red: Double(value >> 16) / 255, green: Double(value >> 8 & 0xff) / 255,
                                      blue: Double(value & 0xff) / 255))
                i += 7
                continue
            }

            // Text in quotes; a backslash before a quote or a backslash takes
            // it as it is, as samtools reads \" and \\, and stays before any
            // other character, as a regular expression's \. needs.
            if character == "\"" || character == "'" {
                let quote = character
                i += 1
                var text = ""
                while let next = at(i), next != quote {
                    if next == "\\", let escaped = at(i + 1), escaped == quote || escaped == "\\" {
                        text.append(escaped)
                        i += 2
                        continue
                    }
                    text.append(next)
                    i += 1
                }
                guard at(i) == quote else { throw Failure("unclosed quote") }
                i += 1
                tokens.append(.text(text))
                continue
            }

            // A tag as samtools names one, [NM].
            if character == "[" {
                i += 1
                var text = ""
                while let next = at(i), next != "]" { text.append(next); i += 1 }
                guard at(i) == "]" else { throw Failure("a tag opened with [ closes with ], as [NM]") }
                i += 1
                guard isTagName(text) else {
                    throw Failure("[\(text)] is not a tag: a tag is two letters, or a letter and a digit, as [NM]")
                }
                tokens.append(.tag(text))
                continue
            }

            // A word, with a dot inside as samtools names a flag's bit, flag.dup.
            if character.isLetter || character == "_" {
                var text = ""
                while let next = at(i) {
                    if next.isLetter || next.isNumber || next == "_" || (next == "." && at(i + 1)?.isLetter == true) {
                        text.append(next)
                        i += 1
                    } else {
                        break
                    }
                }
                tokens.append(.name(text))
                continue
            }

            var matched = false
            for symbol in symbols where matchesSymbol(symbol, characters, at: i) {
                tokens.append(.symbol(symbol))
                i += symbol.count
                matched = true
                break
            }
            guard matched else { throw Failure("'\(character)' means nothing here") }
        }
        return tokens
    }

    private static func matchesSymbol(_ symbol: String, _ characters: [Character],
                                      at index: Int) -> Bool {
        let letters = Array(symbol)
        guard index + letters.count <= characters.count else { return false }
        for offset in 0..<letters.count where characters[index + offset] != letters[offset] {
            return false
        }
        return true
    }

    /// A SAM tag's name, as the spec has it: a letter, then a letter or a digit.
    static func isTagName(_ text: String) -> Bool {
        let characters = Array(text)
        return characters.count == 2 && characters[0].isASCII && characters[0].isLetter
            && characters[1].isASCII && (characters[1].isLetter || characters[1].isNumber)
    }

    // MARK: - Parsing

    /// samtools' precedence, loosest first: && and ||, which it takes as they
    /// come, a || b && c as (a || b) && c, then == != =~ !~, then < <= > >=,
    /// then |, ^ and &, + and -, * / and %, and the unary ! ~ - +, tightest.
    /// Of a chain of comparisons it takes the last first. REX's words or, and
    /// and not still read, or looser than and, and not looser than any
    /// comparison, as they always were.
    struct Parser {
        let tokens: [Token]
        var position = 0

        var current: Token? { position < tokens.count ? tokens[position] : nil }

        mutating func expectEnd() throws {
            guard position == tokens.count else { throw Failure("unexpected trailing input") }
        }

        mutating func match(name: String) -> Bool {
            if case .name(let found)? = current, found.lowercased() == name {
                position += 1
                return true
            }
            return false
        }

        mutating func match(symbol: String) -> Bool {
            if case .symbol(let found)? = current, found == symbol {
                position += 1
                return true
            }
            return false
        }

        mutating func matchAny(_ symbols: [String]) -> String? {
            for symbol in symbols where match(symbol: symbol) { return symbol }
            return nil
        }

        mutating func parseExpression() throws -> Node { try parseOr() }

        mutating func parseOr() throws -> Node {
            var left = try parseAnd()
            while match(name: "or") { left = .binary("or", left, try parseAnd()) }
            return left
        }

        mutating func parseAnd() throws -> Node {
            var left = try parseNot()
            while true {
                if match(name: "and") || match(symbol: "&&") {
                    left = .binary("and", left, try parseNot())
                } else if match(symbol: "||") {
                    left = .binary("or", left, try parseNot())
                } else {
                    return left
                }
            }
        }

        mutating func parseNot() throws -> Node {
            if match(name: "not") { return .unary("not", try parseNot()) }
            return try parseEquality()
        }

        mutating func parseEquality() throws -> Node {
            let left = try parseRelation()
            guard let symbol = matchAny(["==", "!=", "=~", "!~", "="]) else { return left }
            let right = try parseEquality()
            // A pattern written out is compiled once, and one that is no
            // regular expression said at once; one worked out from the read,
            // each time it is asked.
            if symbol == "=~" || symbol == "!~", case .literal(.text(let source)) = right {
                return .match(left, try Pattern.compile(source), negated: symbol == "!~")
            }
            // A single = is taken as equality; nothing here assigns.
            return .binary(symbol == "=" ? "==" : symbol, left, right)
        }

        mutating func parseRelation() throws -> Node {
            let left = try parseBitOr()
            guard let symbol = matchAny(["<=", ">=", "<", ">"]) else { return left }
            return .binary(symbol, left, try parseRelation())
        }

        mutating func parseBitOr() throws -> Node {
            var left = try parseBitXor()
            while match(symbol: "|") { left = .binary("|", left, try parseBitXor()) }
            return left
        }

        mutating func parseBitXor() throws -> Node {
            var left = try parseBitAnd()
            while match(symbol: "^") { left = .binary("^", left, try parseBitAnd()) }
            return left
        }

        mutating func parseBitAnd() throws -> Node {
            var left = try parseSum()
            while match(symbol: "&") { left = .binary("&", left, try parseSum()) }
            return left
        }

        mutating func parseSum() throws -> Node {
            var left = try parseProduct()
            while let symbol = matchAny(["+", "-"]) { left = .binary(symbol, left, try parseProduct()) }
            return left
        }

        mutating func parseProduct() throws -> Node {
            var left = try parseUnary()
            while let symbol = matchAny(["*", "/", "%"]) { left = .binary(symbol, left, try parseUnary()) }
            return left
        }

        mutating func parseUnary() throws -> Node {
            if match(symbol: "!") { return .unary("not", try parseUnary()) }
            if let symbol = matchAny(["~", "-", "+"]) { return .unary(symbol, try parseUnary()) }
            return try parsePrimary()
        }

        mutating func parsePrimary() throws -> Node {
            guard let token = current else { throw Failure("the expression ends too early") }
            position += 1

            switch token {
            case .number(let value): return .literal(.number(value))
            case .text(let value): return .literal(.text(value))
            case .colour(let red, let green, let blue): return .literal(.colour(red: red, green: green, blue: blue))
            case .tag(let name): return .tag(name)
            case .symbol("("):
                let inner = try parseExpression()
                guard match(symbol: ")") else { throw Failure("missing )") }
                return inner
            case .symbol(let symbol): throw Failure("'\(symbol)' cannot start an expression")
            case .name(let name):
                if match(symbol: "(") {
                    var arguments: [Node] = []
                    if !match(symbol: ")") {
                        repeat { arguments.append(try parseExpression()) }
                        while match(symbol: ",")
                        guard match(symbol: ")") else { throw Failure("missing ) after \(name)") }
                    }
                    let function = name.lowercased()
                    if let takes = arity[function], !takes.contains(arguments.count) {
                        let count = takes.upperBound == Int.max ? "\(takes.lowerBound) or more values"
                            : takes.lowerBound == 1 ? "1 value" : "\(takes.lowerBound) values"
                        throw Failure("\(function) takes \(count)")
                    }
                    return .call(function, arguments)
                }
                switch name.lowercased() {
                case "true": return .literal(.truth(true))
                case "false": return .literal(.truth(false))
                default: return .reference(name)
                }
            }
        }
    }

    // MARK: - Evaluation

    static func evaluate(_ node: Node, _ context: Context) throws -> Value {
        switch node {
        case .literal(let value):
            return value

        case .reference(let name):
            let value = context.lookup(name)
            // A colour by its name, where no field or tag answers to it: red
            // read as a missing tag, and the rule's own colour stood in.
            if case .missing = value, let colour = colours[name.lowercased()] {
                return .colour(red: colour.red, green: colour.green, blue: colour.blue)
            }
            return value

        case .tag(let name):
            return context.tag(name)

        case .unary(let op, let operand):
            if op == "not" { return .truth(!(try truth(operand, context))) }
            guard let number = try evaluate(operand, context).asNumber else { return .missing }
            switch op {
            case "-": return .number(-number)
            case "+": return .number(number)
            case "~": return integer(number).map { .number(Double(~$0)) } ?? .missing
            default: throw Failure("unknown operator \(op)")
            }

        case .binary(let op, let leftNode, let rightNode):
            // Short circuit, so "exists([NM]) && [NM] > 3" is safe.
            if op == "and" {
                guard try truth(leftNode, context) else { return .truth(false) }
                return .truth(try truth(rightNode, context))
            }
            if op == "or" {
                if try truth(leftNode, context) { return .truth(true) }
                return .truth(try truth(rightNode, context))
            }

            let left = try evaluate(leftNode, context)
            let right = try evaluate(rightNode, context)
            // An unknown value, as a tag the read lacks, fails every
            // comparison, == and != alike, and leaves a sum unknown, as
            // samtools has it: a rule about NM skips a read without NM.
            guard left != .missing, right != .missing else { return .missing }

            switch op {
            case "==", "!=":
                let same = equal(left, right)
                return .truth(op == "==" ? same : !same)
            case "=~", "!~":
                let found = try Pattern.compile(right.asText).matches(left.asText)
                return .truth(op == "=~" ? found : !found)
            case "<", ">", "<=", ">=":
                guard let order = order(left, right) else { return .truth(false) }
                switch op {
                case "<": return .truth(order < 0)
                case ">": return .truth(order > 0)
                case "<=": return .truth(order <= 0)
                default: return .truth(order >= 0)
                }
            default:
                break
            }

            guard let a = left.asNumber, let b = right.asNumber else { return .missing }
            switch op {
            case "+": return result(a + b)
            case "-": return result(a - b)
            case "*": return result(a * b)
            // By 0 it is without end, not unknown, as samtools has it.
            case "/": return result(a / b)
            // Bits and remainders are of whole numbers, as samtools takes them.
            case "%", "&", "|", "^":
                guard let x = integer(a), let y = integer(b) else { return .missing }
                switch op {
                case "%": return y == 0 ? .missing : .number(Double(x % y))
                case "&": return .number(Double(x & y))
                case "|": return .number(Double(x | y))
                default: return .number(Double(x ^ y))
                }
            default: throw Failure("unknown operator \(op)")
            }

        case .match(let subject, let pattern, let negated):
            let value = try evaluate(subject, context)
            guard value != .missing else { return .missing }
            let found = pattern.matches(value.asText)
            return .truth(negated ? !found : found)

        case .call(let name, let argumentNodes):
            let arguments = try argumentNodes.map { try evaluate($0, context) }
            return try apply(name, arguments, context, argumentNodes)
        }
    }

    /// What a node says as a condition. A tag on its own says whether the
    /// read has it, NM:i:0 too, as samtools reads [NM]: so [NM] picks the
    /// reads with NM and ![NM] those without. REX's NM, unbracketed, too.
    static func truth(_ node: Node, _ context: Context) throws -> Bool {
        if case .tag(let name) = node { return context.tag(name) != .missing }
        if case .reference(let name) = node, isTag(name), context.fields[name.lowercased()] == nil {
            return context.lookup(name) != .missing
        }
        return try evaluate(node, context).asBool
    }

    /// A SAM tag as REX's expressions named one before samtools' brackets:
    /// two letters or a letter and a digit, the first a capital.
    static func isTag(_ name: String) -> Bool {
        let characters = Array(name)
        return characters.count == 2 && characters[0].isUppercase && characters[0].isASCII
            && (characters[1].isUppercase || characters[1].isNumber) && characters[1].isASCII
    }

    /// Text is never a number's equal, whatever it looks like.
    private static func equal(_ left: Value, _ right: Value) -> Bool {
        if case .text(let a) = left, case .text(let b) = right { return a.utf8.elementsEqual(b.utf8) }
        guard let a = left.asNumber, let b = right.asNumber else { return false }
        return a == b
    }

    /// Numbers by value, and text byte by byte as samtools orders it; nil for
    /// one of each, which is neither.
    private static func order(_ left: Value, _ right: Value) -> Int? {
        if let a = left.asNumber, let b = right.asNumber { return a < b ? -1 : (a > b ? 1 : 0) }
        guard case .text(let a) = left, case .text(let b) = right else { return nil }
        if a.utf8.elementsEqual(b.utf8) { return 0 }
        return a.utf8.lexicographicallyPrecedes(b.utf8) ? -1 : 1
    }

    /// A whole number, for bits and remainders; nil past what 64 bits hold.
    private static func integer(_ value: Double) -> Int64? {
        guard value.isFinite, abs(value) < 9.2e18 else { return nil }
        return Int64(value)
    }

    private static func number(_ arguments: [Value], _ index: Int,
                               _ name: String) throws -> Double {
        guard index < arguments.count, let value = arguments[index].asNumber else {
            throw Failure("\(name) needs a number for argument \(index + 1)")
        }
        return value
    }

    /// A number worked out, unknown where it has none, as the square root of
    /// a negative or 0 / 0.
    private static func result(_ value: Double) -> Value { value.isNaN ? .missing : .number(value) }

    /// Text's lowest or highest byte, as samtools' min(qual), or a number
    /// itself.
    private static func extreme(_ value: Value, lowest: Bool) -> Value {
        switch value {
        case .text(let text):
            let bytes = text.unicodeScalars.map(\.value)
            return (lowest ? bytes.min() : bytes.max()).map { .number(Double($0)) } ?? .missing
        case .missing: return .missing
        default: return value.asNumber.map(Value.number) ?? .missing
        }
    }

    /// How many values each function takes, so a call with too few or too
    /// many is said when it is typed, not met as no read matching.
    static let arity: [String: ClosedRange<Int>] = [
        "exists": 1...1, "default": 2...2, "length": 1...1, "min": 1...Int.max, "max": 1...Int.max,
        "avg": 1...1, "sqrt": 1...1, "log": 1...1, "pow": 2...2, "exp": 1...1, "abs": 1...1,
        "has": 1...1, "tag": 1...1, "rgb": 3...3, "gray": 1...1, "grey": 1...1, "heat": 1...1, "scale": 3...3,
    ]

    /// Each function by its name.
    static let functions = Set(arity.keys)

    private static func apply(_ name: String, _ arguments: [Value],
                              _ context: Context, _ nodes: [Node]) throws -> Value {
        switch name {
        case "rgb":
            // Accepts 0 to 255, the way a colour is usually written down.
            let r = try number(arguments, 0, "rgb") / 255
            let g = try number(arguments, 1, "rgb") / 255
            let b = try number(arguments, 2, "rgb") / 255
            return .colour(red: clamp01(r), green: clamp01(g), blue: clamp01(b))

        case "gray", "grey":
            let level = try number(arguments, 0, name) / 255
            return .colour(red: clamp01(level), green: clamp01(level), blue: clamp01(level))

        case "heat":
            // 0 is cool, 1 is hot. For shading by a score without picking
            // colours by hand.
            let t = clamp01(try number(arguments, 0, "heat"))
            return .colour(red: clamp01(0.15 + 0.85 * t),
                           green: clamp01(0.45 * (1 - abs(t - 0.5) * 2) + 0.15),
                           blue: clamp01(0.9 - 0.85 * t))

        case "scale":
            // scale(value, low, high) maps a range onto 0...1, for feeding heat.
            let value = try number(arguments, 0, "scale")
            let low = try number(arguments, 1, "scale")
            let high = try number(arguments, 2, "scale")
            guard high != low else { return .number(0) }
            return .number(clamp01((value - low) / (high - low)))

        case "has":
            // REX's has(NM), before samtools' exists([NM]): takes the name
            // unevaluated, so has(NM) reads naturally.
            if case .reference(let tag)? = nodes.first {
                return .truth(context.lookup(tag) != .missing)
            }
            return .truth(arguments.first.map { $0 != .missing } ?? false)

        case "exists":
            return .truth(arguments[0] != .missing)

        case "default":
            return arguments[0] != .missing ? arguments[0] : arguments[1]

        case "tag":
            guard let first = arguments.first else { return .missing }
            return context.lookup(first.asText)

        // A tag the read lacks is text of no length to samtools' functions.
        case "length":
            switch arguments[0] {
            case .text(let text): return .number(Double(text.unicodeScalars.count))
            case .missing: return .number(0)
            default: return .missing
            }

        case "min", "max":
            // One value as samtools takes it; two or more, the lowest or
            // highest of them, as REX's own took.
            if arguments.count == 1 { return extreme(arguments[0], lowest: name == "min") }
            let values = arguments.compactMap(\.asNumber)
            guard let lowest = values.min(), let highest = values.max() else { return .missing }
            return .number(name == "min" ? lowest : highest)

        case "avg":
            switch arguments[0] {
            case .text(let text):
                let bytes = text.unicodeScalars.map { Double($0.value) }
                return .number(bytes.reduce(0, +) / Double(max(1, bytes.count)))
            case .missing: return .number(0)
            default: return arguments[0].asNumber.map(Value.number) ?? .missing
            }

        case "sqrt": return result((arguments[0].asNumber ?? 0).squareRoot())
        case "log": return result(Foundation.log(arguments[0].asNumber ?? 0))
        case "exp": return result(Foundation.exp(arguments[0].asNumber ?? 0))

        case "abs":
            return arguments[0].asNumber.map { .number(abs($0)) } ?? .missing

        case "pow":
            guard let base = arguments[0].asNumber, let power = arguments[1].asNumber else { return .missing }
            return result(Foundation.pow(base, power))

        default:
            throw Failure("there is no function called \(name)")
        }
    }

    private static func clamp01(_ value: Double) -> Double { min(1, max(0, value)) }

    // MARK: - Words

    /// Every field an expression can name: samtools' words, REX's own for
    /// what samtools has no word for, and REX's words from before samtools',
    /// still read so a saved rule keeps working, and no longer shown.
    public static let fieldNames: Set<String> = Set(samtoolsFields + rexFields + earlierFields)

    static let samtoolsFields = [
        "mapq", "flag", "flag.paired", "flag.proper_pair", "flag.unmap", "flag.munmap", "flag.reverse",
        "flag.mreverse", "flag.read1", "flag.read2", "flag.secondary", "flag.qcfail", "flag.dup",
        "flag.supplementary", "qname", "library", "rname", "rnext", "mrname", "pos", "endpos", "pnext", "mpos",
        "tlen", "refid", "mrefid", "qlen", "rlen", "sclen", "hclen", "cigar", "ncigar", "seq", "qual",
    ]
    static let rexFields = ["mismatches", "indels", "leftclip", "rightclip", "introns", "intron", "elsewhere"]
    static let earlierFields = ["length", "span", "insert", "clip", "reverse", "duplicate", "secondary",
                                "supplementary", "paired", "proper", "first", "contig"]

    /// One line of the words' help: the words, and what each gives.
    public struct Term: Sendable, Equatable {
        public let words: String
        public let gives: String
    }

    /// What Filter's Where and the colour rules can name, as their help lists
    /// it, samtools' words first and REX's own after.
    public static let help: [(heading: String, terms: [Term])] = [
        ("Read", [
            Term(words: "mapq", gives: "mapping quality, 0 to 255; BWA gives 0 to 60"),
            Term(words: "flag", gives: "the FLAG as a number: flag & 0x400 is a duplicate"),
            Term(words: "flag.paired  flag.proper_pair", gives: "bits 0x1 and 0x2, each its value when set, else 0"),
            Term(words: "flag.unmap  flag.munmap", gives: "0x4 and 0x8: unmapped, mate unmapped"),
            Term(words: "flag.reverse  flag.mreverse", gives: "0x10 and 0x20: reverse strand, mate's reverse"),
            Term(words: "flag.read1  flag.read2", gives: "0x40 and 0x80: first and second of the pair"),
            Term(words: "flag.secondary  flag.qcfail", gives: "0x100 and 0x200: secondary, failed QC"),
            Term(words: "flag.dup  flag.supplementary", gives: "0x400 and 0x800: duplicate, supplementary"),
            Term(words: "qname", gives: "the read's name; Where only, as the colour rules' reads keep none"),
            Term(words: "library", gives: "LB of the read's read group"),
        ]),
        ("Place", [
            Term(words: "rname  rnext", gives: "the read's contig and its mate's, as \"chr17\", * for none"),
            Term(words: "pos  endpos", gives: "first and last reference base aligned, from 1"),
            Term(words: "pnext", gives: "the mate's first base, from 1, 0 for none"),
            Term(words: "tlen", gives: "insert size: plus on the leftmost read, minus on the other, "
                    + "0 when the mate is unmapped or on another contig"),
            Term(words: "refid  mrefid", gives: "the read's and its mate's contig by number, from 0, -1 for none"),
        ]),
        ("Shape", [
            Term(words: "qlen", gives: "read bases aligned or clipped: M, I, S, = and X"),
            Term(words: "rlen", gives: "reference bases covered: M, D, N, = and X"),
            Term(words: "sclen  hclen", gives: "soft- and hard-clipped bases"),
            Term(words: "cigar", gives: "the CIGAR as text: cigar =~ \"[0-9]{3,}N\" is an intron of 100 bases or more"),
            Term(words: "ncigar", gives: "CIGAR operations"),
        ]),
        ("Bases", [
            Term(words: "seq", gives: "bases as stored, the forward strand: seq =~ \"^CCCA\""),
            Term(words: "qual", gives: "Phred qualities: avg(qual) >= 30, min(qual) < 10"),
        ]),
        ("Tags", [
            Term(words: "[NM]", gives: "a tag: a number for i and f, text for Z, A and H"),
            Term(words: "[SA]  exists([SA])", gives: "alone, true when the read has the tag, NM:i:0 too"),
            Term(words: "default([AS], 0)", gives: "the tag, or 0 where the read has none"),
        ]),
        ("REX only, not in samtools", [
            Term(words: "mismatches", gives: "NM less the inserted and deleted bases"),
            Term(words: "indels", gives: "inserted and deleted bases"),
            Term(words: "leftclip  rightclip", gives: "soft-clipped bases at the read's left and right ends"),
            Term(words: "introns  intron", gives: "N gaps, and the longest in bases"),
            Term(words: "elsewhere", gives: "true when the mate is mapped on another contig"),
            Term(words: "abs(x)", gives: "x without its sign, as abs(tlen) <= 300"),
        ]),
        ("Writing", [
            Term(words: "&&  ||  !", gives: "and, or, not"),
            Term(words: "==  !=  <  <=  >  >=", gives: "compare numbers, or text byte by byte; text goes in double quotes"),
            Term(words: "=~  !~", gives: "matches a regular expression, or does not, as qname =~ \":1101:\""),
            Term(words: "+  -  *  /  %", gives: "sums"),
            Term(words: "&  |  ^  ~", gives: "bits, as flag & 0x900 for secondary or supplementary"),
            Term(words: "exists(x)  default(x, d)", gives: "whether x is known; x, or d where it is not"),
            Term(words: "length(x)", gives: "characters in text, as length(seq)"),
            Term(words: "min(x)  max(x)  avg(x)", gives: "the lowest, highest and mean of text's bytes, as avg(qual)"),
            Term(words: "sqrt  log  exp  pow", gives: "square root, natural log, e to the x, and pow(x, y) x to the y"),
        ]),
    ]

    /// Words an expression names that are not a field, a tag, a function or
    /// a colour: a mistyped mapq, say. Each is missing on every read, so a
    /// filter naming one decides alike for all of them, and hid every read
    /// without a word.
    public static func unknownNames(in program: Program) -> [String] {
        var unknown: [String] = []
        func visit(_ node: Node) {
            switch node {
            case .literal, .tag:
                break
            case .reference(let name):
                let word = name.lowercased()
                if !fieldNames.contains(word), !isTag(name), colours[word] == nil, !unknown.contains(name) {
                    unknown.append(name)
                }
            case .unary(_, let operand):
                visit(operand)
            case .binary(_, let left, let right):
                visit(left)
                visit(right)
            case .match(let subject, _, _):
                visit(subject)
            case .call(let name, let arguments):
                if !functions.contains(name), !unknown.contains(name) { unknown.append(name) }
                arguments.forEach(visit)
            }
        }
        visit(program.root)
        return unknown
    }

    /// The words REX does not know, as the warning under a box says them.
    public static func unknownWords(_ names: [String]) -> String {
        names.count == 1 ? "\(names[0]) is not a field, a tag or a function"
            : "\(names.joined(separator: ", ")) are not fields, tags or functions"
    }

    /// Colours a colour expression can name, Apple's system palette, as a Mac
    /// shows them in light mode.
    public static let colours: [String: (red: Double, green: Double, blue: Double)] = [
        "red": (1.0, 0.231, 0.188), "orange": (1.0, 0.584, 0.0), "yellow": (1.0, 0.8, 0.0),
        "green": (0.204, 0.78, 0.349), "mint": (0.0, 0.78, 0.745), "teal": (0.188, 0.69, 0.78),
        "cyan": (0.196, 0.678, 0.902), "blue": (0.0, 0.478, 1.0), "indigo": (0.345, 0.337, 0.839),
        "purple": (0.686, 0.322, 0.871), "pink": (1.0, 0.176, 0.333), "brown": (0.635, 0.518, 0.369),
        "grey": (0.557, 0.557, 0.576), "gray": (0.557, 0.557, 0.576),
        "black": (0.0, 0.0, 0.0), "white": (1.0, 1.0, 1.0),
    ]
    public static let colourNames = colours.keys.filter { $0 != "gray" }.sorted()
}
