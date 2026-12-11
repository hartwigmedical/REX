import Testing
@testable import GBCore

// Three exons, 100-199, 300-399 and 500-599, coding from 150 to 550.
private func transcript(forward: Bool) -> Transcript {
    let spans = [(100, 199), (300, 399), (500, 599)]
    let ranked = forward ? spans : spans.reversed()
    let exons = ranked.enumerated().map { index, span in
        Exon(rank: index + 1, start: span.0, end: span.1, codingStart: 150, codingEnd: 550)
    }
    return Transcript(geneId: "G", name: "T", biotype: "protein_coding", start: 100, end: 599,
                      isForward: forward, isCanonical: true, exons: exons.sorted { $0.start < $1.start })
}

@Test func aForwardTranscriptCountsFromItsStart() {
    let forward = transcript(forward: true)
    let first = GenePlace.at(150, in: forward)
    #expect(first.region == .exon(1) && first.coding == 1 && first.aminoAcid == 1 && first.codon == [150, 151, 152])
    #expect(GenePlace.at(199, in: forward).coding == 50)
    #expect(GenePlace.at(300, in: forward).coding == 51)
    // A codon across a splice junction: bases 49, 50 and 51.
    #expect(GenePlace.at(300, in: forward).codon == [198, 199, 300])
    #expect(GenePlace.at(250, in: forward).region == .intron(1))
    #expect(GenePlace.at(450, in: forward).region == .intron(2))
    #expect(GenePlace.at(120, in: forward).untranslated == .five)
    #expect(GenePlace.at(580, in: forward).untranslated == .three)
    #expect(GenePlace.at(50, in: forward).region == .upstream)
    #expect(GenePlace.at(700, in: forward).region == .downstream)
    #expect(GenePlace.at(150, in: forward).exonCount == 3)
}

@Test func aReverseTranscriptCountsFromItsOtherEnd() {
    let reverse = transcript(forward: false)
    let first = GenePlace.at(550, in: reverse)
    #expect(first.region == .exon(1) && first.coding == 1 && first.codon == [550, 549, 548])
    #expect(GenePlace.at(500, in: reverse).coding == 51)
    #expect(GenePlace.at(399, in: reverse).coding == 52)
    #expect(GenePlace.at(450, in: reverse).region == .intron(1))
    #expect(GenePlace.at(250, in: reverse).region == .intron(2))
    #expect(GenePlace.at(580, in: reverse).untranslated == .five)
    #expect(GenePlace.at(120, in: reverse).untranslated == .three)
    #expect(GenePlace.at(700, in: reverse).region == .upstream)
    #expect(GenePlace.at(50, in: reverse).region == .downstream)
}

@Test func theStandardCodeTranslates() {
    #expect(GeneticCode.aminoAcid(of: "ATG")?.three == "Met")
    #expect(GeneticCode.aminoAcid(of: "cgc")?.one == "R")
    #expect(GeneticCode.aminoAcid(of: "TAA")?.three == "Stop")
    #expect(GeneticCode.aminoAcid(of: "TGG")?.one == "W")
    #expect(GeneticCode.aminoAcid(of: "NNN") == nil)
}

@Test func theCodonsInAStretchComeInCodingOrderAcrossJunctions() {
    let forward = GenePlace.codons(of: transcript(forward: true), overlapping: 196...301)
    #expect(forward.map(\.number) == [16, 17, 18])
    #expect(forward[1].positions == [198, 199, 300])
    let reverse = GenePlace.codons(of: transcript(forward: false), overlapping: 548...550)
    #expect(reverse.first == GenePlace.Codon(number: 1, positions: [550, 549, 548]))
    #expect(GenePlace.codons(of: transcript(forward: true), overlapping: 100...140).isEmpty)
}
