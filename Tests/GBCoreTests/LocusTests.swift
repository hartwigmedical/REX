import Testing
@testable import GBCore

private let contigs = ["chr1": 248_956_422, "chrUn_KI270322v1": 21_476,
                       "HLA-A*01:01:01:01": 3_503]

private func parse(_ text: String) -> Locus? {
    Locus.parse(text, contigLength: { contigs[$0] })
}

@Test func readsARangeAsOneBasedAndInclusive() {
    #expect(parse("chr1:100-200") == Locus(contig: "chr1", start: 99, end: 200))
    #expect(parse("chr1:1,000-2,000") == Locus(contig: "chr1", start: 999, end: 2_000))
    #expect(parse("chr1:100..200") == Locus(contig: "chr1", start: 99, end: 200))
}

@Test func readsAWidthAfterAPlus() {
    #expect(parse("chr1:100+50") == Locus(contig: "chr1", start: 99, end: 150))
}

@Test func findsAContigWithOrWithoutItsChrPrefix() {
    #expect(parse("1:100-200") == Locus(contig: "chr1", start: 99, end: 200))
    #expect(parse("chr1") == Locus(contig: "chr1", start: 0, end: 248_956_422))
}

@Test func keepsUnderscoresInContigNames() {
    #expect(parse("chrUn_KI270322v1:10-20") == Locus(contig: "chrUn_KI270322v1", start: 9, end: 20))
}

@Test func readsAContigWhoseNameHoldsColons() {
    #expect(parse("HLA-A*01:01:01:01") == Locus(contig: "HLA-A*01:01:01:01", start: 0, end: 3_503))
    #expect(parse("HLA-A*01:01:01:01:100-200")
            == Locus(contig: "HLA-A*01:01:01:01", start: 99, end: 200))
}

@Test func refusesAContigThatIsNotThere() {
    #expect(parse("chr99:100-200") == nil)
}

@Test func readsSpacesAfterTheColon() {
    #expect(parse("chr1: 100-200") == Locus(contig: "chr1", start: 99, end: 200))
    #expect(parse("chr1:100 200") == Locus(contig: "chr1", start: 99, end: 200))
    #expect(parse("chr1:1,000 - 2,000") == Locus(contig: "chr1", start: 999, end: 2_000))
}

/// Slips with the colon and with spaces, as typed in a hurry or copied out of
/// another tool, a web page or a spreadsheet, read as what they meant.
@Test func forgivesSlipsWithTheColonAndWithSpaces() {
    let wanted = Locus(contig: "chr1", start: 99, end: 200)
    for text in ["chr1 : 100-200", "chr1 :100-200", "chr1::100-200", "chr1:100-200:", ":chr1:100-200",
                 "chr1;100-200", "chr 1:100-200", "chr1\u{00A0}100\u{00A0}200", "chr1:\u{2009}100-200",
                 "chr1:100:200", "chr1 : 100 : 200", "chr1: 100 -200", "chr1 100 - 200"] {
        #expect(parse(text) == wanted, "\(text)")
        #expect(range(text) == wanted, "\(text)")
    }
    // A contig whose name holds colons is still read whole.
    #expect(parse("HLA-A*01:01:01:01 : 100-200") == Locus(contig: "HLA-A*01:01:01:01", start: 99, end: 200))
}

@Test func readsAPositionWithTextAfterIt() {
    // Pasted from a variant list: the change after the position is ignored.
    #expect(parse("chr1:7675088 C>T") == Locus(contig: "chr1", start: 7_674_837, end: 7_675_338))
}

@Test func readsACommaThatGroupsNoThousandsAsASeparator() {
    #expect(parse("chr1:1000,2000") == Locus(contig: "chr1", start: 999, end: 2_000))
    #expect(parse("chr1:1,000,2,000") == Locus(contig: "chr1", start: 999, end: 2_000))
}

@Test func readsAnEnDashAsADash() {
    #expect(parse("chr1:100–200") == Locus(contig: "chr1", start: 99, end: 200))
}

private func range(_ text: String) -> Locus? {
    Locus.parse(text, rangeOnly: true, contigLength: { contigs[$0] })
}

@Test func readsARangeHoweverItIsSeparated() {
    let wanted = Locus(contig: "chr1", start: 29_415_639, end: 29_446_394)
    for text in ["chr1:29415640-29446394", "chr1:29,415,640-29,446,394", "chr1:29415640..29446394",
                 "chr1 29415640 29446394", "chr1\t29415640\t29446394", "chr1:29415640, 29446394",
                 "chr1:29415640,29446394", "1:29415640-29446394", "chr1-29415640-29446394"] {
        #expect(range(text) == wanted, "\(text)")
    }
}

@Test func refusesAnythingButARangeWhenOnlyARangeWillDo() {
    // The locus box reads each of these as something else: a slice refuses them.
    for text in ["chr1", "chr1:29415640", "chr1:100+50", "chr1:200-100", "chr1:100-200 C>T",
                 "chr1:100-200 chr1:300-400", "chr99:100-200"] {
        #expect(range(text) == nil, "\(text)")
    }
}

@Test func aRangePastTheEndOfItsContigStopsThere() {
    #expect(range("chrUn_KI270322v1:10-99999") == Locus(contig: "chrUn_KI270322v1", start: 9, end: 21_476))
    #expect(range("chrUn_KI270322v1:30000-40000") == nil)
}

@Test func explicitWidthsAreAddedRegardlessOfTheirSize() {
    for text in ["chr1:100+500", "chr1:100 + 500", "chr1 100+500", "chr1-100+500"] {
        #expect(parse(text) == Locus(contig: "chr1", start: 99, end: 600), "\(text)")
    }
    #expect(parse("chr1:100+100") == Locus(contig: "chr1", start: 99, end: 200))
}

@Test func equalRangeEndpointsSelectExactlyOneBase() {
    #expect(parse("chr1:100-100") == Locus(contig: "chr1", start: 99, end: 100))
    #expect(range("chr1:100-100") == Locus(contig: "chr1", start: 99, end: 100))
}

@Test func strictRangesRejectWidthsAndMalformedSeparators() {
    for text in ["chr1:100+500", "chr1 100 + 500", "chr1-100+500",
                 "chr1:0-100", "chr1:-100-200", "chr1:100--200",
                 "chr1--100-200", "chr1:100-200-", "chr1:100-200+"] {
        #expect(range(text) == nil, "\(text)")
    }
}

@Test func navigationRejectsInvalidOrOverflowingCoordinates() {
    for text in ["chr1:0", "chr1:0-100", "chr1:-100-200", "chr1--100-200",
                 "chr1:100+", "chr1:100+-50", "chr1:100+0",
                 "chr1:\(Int.max)", "chr1:\(Int.max)+1",
                 "chr1:\(Int.max)-100", "chr1:100+\(Int.max)"] {
        #expect(parse(text) == nil, "\(text)")
    }
}

private func fromZero(_ text: String, rangeOnly: Bool = false) -> Locus? {
    Locus.parse(text, rangeOnly: rangeOnly, base: .zero, contigLength: { contigs[$0] })
}

@Test func readsPositionsFromZeroWhereTheyAreShownFromZero() {
    // As displayString writes a locus from 0: its first base, then its last.
    #expect(fromZero("chr1:99-199") == Locus(contig: "chr1", start: 99, end: 200))
    #expect(fromZero("chr1:0-0") == Locus(contig: "chr1", start: 0, end: 1))
    #expect(fromZero("chr1:99+50") == parse("chr1:100+50"))
    #expect(fromZero("chr1:7675087") == parse("chr1:7675088"))
    #expect(fromZero("chr1:0") == Locus(contig: "chr1", start: 0, end: 251))
    #expect(fromZero("chr1") == parse("chr1"))
    #expect(fromZero("chr1:\(Int.max)") == nil)
    #expect(fromZero("chr1:-1-100") == nil)
}

@Test func aSliceReadsItsRangesFromZeroWhereTheyAreShownFromZero() {
    #expect(fromZero("chr1:29,415,639-29,446,393", rangeOnly: true)
            == Locus(contig: "chr1", start: 29_415_639, end: 29_446_394))
    #expect(fromZero("chr1:0-99", rangeOnly: true) == Locus(contig: "chr1", start: 0, end: 100))
    #expect(fromZero("chrUn_KI270322v1:9-99999", rangeOnly: true)
            == Locus(contig: "chrUn_KI270322v1", start: 9, end: 21_476))
    #expect(fromZero("chrUn_KI270322v1:21476-30000", rangeOnly: true) == nil)
}
