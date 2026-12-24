import Testing
@testable import GBCore

private func context() -> Expression.Context {
    Expression.Context(
        fields: ["mapq": .number(60), "length": .number(151),
                 "leftclip": .number(20), "reverse": .truth(true),
                 "contig": .text("chr1")],
        tags: ["NM": .number(3), "AS": .number(131), "RG": .text("sampleA")])
}

@Test func comparesANumericTag() throws {
    let program = try Expression.compile("NM > 2")
    #expect(program.matches(context()))
}

@Test func missingTagDoesNotMatchAndDoesNotThrow() throws {
    let program = try Expression.compile("XX > 2")
    #expect(!program.matches(context()))
}

@Test func hasTestsPresenceWithoutQuoting() throws {
    #expect(try Expression.compile("has(NM)").matches(context()))
    #expect(!(try Expression.compile("has(XX)").matches(context())))
}

@Test func andShortCircuitsPastAMissingTag() throws {
    let program = try Expression.compile("has(XX) and XX > 1")
    #expect(!program.matches(context()))
}

@Test func combinesFieldsAndTags() throws {
    let program = try Expression.compile("mapq < 10 or (NM / length) > 0.01")
    #expect(program.matches(context()))
}

@Test func comparesText() throws {
    #expect(try Expression.compile("RG == \"sampleA\"").matches(context()))
    #expect(!(try Expression.compile("RG == \"sampleB\"").matches(context())))
}

@Test func aNumberTooLargeForAWholeOneIsReadAsItIsWritten() throws {
    #expect(try Expression.compile("contig == 99999999999999999999").matches(context()) == false)
    let barcode = Expression.Context(fields: [:], tags: ["BC": .number(1e20)])
    #expect(try Expression.compile("BC =~ \"^1\"").matches(barcode))
}

@Test func booleanFieldReadsDirectly() throws {
    #expect(try Expression.compile("reverse").matches(context()))
    #expect(try Expression.compile("not reverse and mapq > 0").matches(context()) == false)
}

@Test func producesAColour() throws {
    let colour = try Expression.compile("rgb(255, 0, 128)").colour(context())
    #expect(colour?.red == 1)
    #expect(colour?.green == 0)
    #expect(abs((colour?.blue ?? 0) - 128.0 / 255.0) < 0.001)
}

@Test func scaleAndHeatShadeByAValue() throws {
    let cold = try Expression.compile("heat(scale(0, 0, 100))").colour(context())
    let hot = try Expression.compile("heat(scale(100, 0, 100))").colour(context())
    #expect((cold?.blue ?? 0) > (hot?.blue ?? 1))
    #expect((hot?.red ?? 0) > (cold?.red ?? 1))
}

@Test func reportsAnUnknownFunction() throws {
    let program = try Expression.compile("nope(1)")
    #expect(throws: Expression.Failure.self) { try program.evaluate(context()) }
}

/// A word that is not a field, a tag, a function or a colour is named, as
/// a mistyped tlen or mapq, so a filter on it can say so; samtools' words
/// and REX's from before are known.
@Test func namesTheWordsItDoesNotKnow() throws {
    #expect(Expression.unknownNames(in: try Expression.compile("tln < 300 && nope([SA]) || mapg > 20 || has(sa)"))
            == ["tln", "nope", "mapg", "sa"])
    #expect(Expression.unknownNames(in: try Expression.compile(
        "not reverse and (mapq >= 30 or has(SA) or tag(\"UT\") == \"DUAL\" or NM > abs(-2)) || !proper || true")).isEmpty)
    #expect(Expression.unknownNames(in: try Expression.compile(
        "tlen <= 300 && exists([SA]) && !flag.dup && rnext != rname && seq =~ \"^CC\" && avg(qual) > 30")).isEmpty)
    #expect(Expression.unknownNames(in: try Expression.compile("heat(scale(mapq, 0, 60))")).isEmpty)
    #expect(Expression.unknownNames(in: try Expression.compile("red")).isEmpty)
}

@Test func reportsASyntaxError() {
    #expect(throws: Expression.Failure.self) { try Expression.compile("NM >") }
    #expect(throws: Expression.Failure.self) { try Expression.compile("(NM > 1") }
}

@Test func tagsMentionedFindsCapitalPairs() {
    let found = ReadRules.tagsMentioned(in: "NM / length > 0.02 and has(AS) and mapq < 30")
    #expect(found.contains("NM"))
    #expect(found.contains("AS"))
    #expect(!found.contains("and"))
}

@Test func aColourCanBeNamedWhereNoTagIsCalledSo() throws {
    // Named, red read as a tag never there, and the rule's own colour, an
    // orange, stood in for it.
    let red = try #require(try Expression.compile("red").colour(Expression.Context()))
    #expect(red.red == 1 && red.green < 0.3 && red.blue < 0.2)
    // A field or tag of the name answers first.
    let tagged = Expression.Context(tags: ["red": .number(4)])
    #expect(try Expression.compile("red").colour(tagged) == nil)

    var rule = ReadRules.TagRule()
    rule.whenExpression = "NM > 2"
    rule.colourExpression = "reddish"
    #expect(rule.expressionProblem?.hasPrefix("colour: reddish is not a colour; name one") == true)
    // Within a longer one, the word at fault is named.
    rule.colourExpression = "heat(scale(mapqq, 0, 60))"
    #expect(rule.expressionProblem == "colour: mapqq is not a field, a tag or a function")
    rule.colourExpression = "orange"
    #expect(rule.expressionProblem == nil)
}

@Test func aColourCanBeWrittenAsHex() throws {
    let orange = try #require(try Expression.compile("#FF8000").colour(context()))
    #expect(orange.red == 1 && abs(orange.green - 128.0 / 255.0) < 0.001 && orange.blue == 0)
    #expect(throws: Expression.Failure.self) { try Expression.compile("#ff80") }
}

@Test func aNumberInTheColourBoxIsSaidToBeNoColour() throws {
    // mapq gave a number, and the rule's own colour stood in unsaid.
    #expect(try !Expression.compile("mapq").givesColour)
    #expect(try !Expression.compile("NM").givesColour)
    #expect(try Expression.compile("heat(scale(mapq, 0, 60))").givesColour)
    #expect(try Expression.compile("#00ff00").givesColour)
    var rule = ReadRules.TagRule()
    rule.whenExpression = "mapq < 30"
    rule.colourExpression = "mapq"
    #expect(rule.expressionProblem?.hasPrefix("colour: mapq is not a colour") == true)
}

@Test func aRuleComparesStrictlyToo() {
    let above = ReadRules.TagRule(tag: "NM", condition: .greaterThan, value: "3")
    let below = ReadRules.TagRule(tag: "NM", condition: .lessThan, value: "3")
    #expect(above.matches(text: "4", number: 4) && !above.matches(text: "3", number: 3))
    #expect(below.matches(text: "2", number: 2) && !below.matches(text: "3", number: 3))
    #expect(above.summary == "[NM] > 3")
}

@Test func aTagOnItsOwnAsksWhetherTheReadHasIt() throws {
    // NM 0 is a read with NM: taken for its value, NM picked only reads whose
    // NM was not 0.
    let zero = Expression.Context(tags: ["NM": .number(0)])
    let none = Expression.Context(tags: ["AS": .number(131)])
    #expect(try Expression.compile("NM").matches(zero))
    #expect(try !Expression.compile("NM").matches(none))
    #expect(try Expression.compile("!NM").matches(none))
    #expect(try !Expression.compile("!NM").matches(zero))
    #expect(try Expression.compile("!NM && AS > 100 || XX").matches(none))
    #expect(try Expression.compile("not NM and has(AS)").matches(none))
    #expect(try Expression.compile("NM != 1").matches(zero))
}

@Test func aRuleSavedWithATagAndASignReadsAsItsExpression() throws {
    let rules = [ReadRules.TagRule(tag: "NM", condition: .present),
                 ReadRules.TagRule(tag: "NM", condition: .absent),
                 ReadRules.TagRule(tag: "NM", condition: .atLeast, value: "3"),
                 ReadRules.TagRule(tag: "RG", condition: .notEquals, value: "groupA"),
                 ReadRules.TagRule(tag: "AS", condition: .between, value: "100", upperValue: "140"),
                 ReadRules.TagRule(tag: "RG", condition: .equals, value: "1"),
                 ReadRules.TagRule(tag: "NM", condition: .equals, value: "3"),
                 ReadRules.TagRule(tag: "RG", condition: .notEquals, value: "1"),
                 ReadRules.TagRule(tag: "NM", condition: .notEquals, value: "3")]
    #expect(rules.prefix(6).map { $0.tagExpression }
            == ["[NM]", "![NM]", "[NM] >= 3", "[RG] != \"groupA\"", "[AS] >= 100 && [AS] <= 140", "[RG] == 1 || [RG] == \"1\""])
    // Each picks the reads its tag and sign picked, a read group named 1 too.
    let reads = [Expression.Context(tags: ["NM": .number(3), "RG": .text("groupB"), "AS": .number(120)]),
                 Expression.Context(tags: ["RG": .text("groupA"), "AS": .number(90)]),
                 Expression.Context(tags: ["NM": .number(4), "RG": .text("1")])]
    for rule in rules {
        let program = try Expression.compile(try #require(rule.tagExpression))
        for read in reads {
            let value = read.tags[rule.tag]
            #expect(program.matches(read) == rule.matches(text: value?.asText, number: value?.asNumber))
        }
    }
    #expect(ReadRules.TagRule(tag: "").tagExpression == nil)
}

@Test func aWrittenColourHasASwatchAndOneWorkedOutFromEachReadHasNone() {
    func swatch(_ tint: String) -> [Double]? {
        var rule = ReadRules.TagRule(tag: "")
        rule.colourExpression = tint
        return rule.fixedColour.map { [$0.red, $0.green, $0.blue] }
    }
    #expect(swatch("orange") == [1.0, 0.584, 0.0])
    #expect(swatch(" #ff8000 ") == [1.0, 128.0 / 255, 0.0])
    #expect(swatch("heat(scale(NM, 0, 8))") == nil)
    #expect(swatch("mapq") == nil, "a field is a number, not a colour")
    #expect(swatch("") == nil)
}
