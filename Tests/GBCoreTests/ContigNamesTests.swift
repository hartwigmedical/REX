import Testing
@testable import GBCore

private let grch37Bam: [(name: String, length: Int)] = [
    ("1", 249_250_621), ("17", 81_195_210), ("X", 155_270_560), ("MT", 16_569),
]
private let grch38Fasta = ["chr1": 248_956_422, "chr17": 83_257_441, "chrX": 156_040_895, "chrM": 16_569]
private let hg19Fasta = ["chr1": 249_250_621, "chr17": 81_195_210, "chrX": 155_270_560, "chrM": 16_571]

@Test func spellsAContigWithAndWithoutChrAndTheMitochondrionEveryWay() {
    #expect(ContigNames.spellings(of: "17") == ["17", "chr17"])
    #expect(ContigNames.spellings(of: "chrX") == ["chrX", "X"])
    #expect(ContigNames.spellings(of: "MT") == ["MT", "chrMT", "chrM", "M"])
    #expect(ContigNames.spellings(of: "chrM") == ["chrM", "M", "MT"])
}

@Test func matchesAContigOnlyAtTheSameLength() {
    #expect(ContigNames.match("17", length: 81_195_210, in: { hg19Fasta[$0] }) == "chr17")
    #expect(ContigNames.match("17", length: 81_195_210, in: { grch38Fasta[$0] }) == nil)
    #expect(ContigNames.match("MT", length: 16_569, in: { hg19Fasta[$0] }) == nil)
    #expect(ContigNames.match("MT", length: 16_569, in: { grch38Fasta[$0] }) == "chrM")
}

@Test func aFastaSuitsABamWhoseSharedContigsMostlyAgree() {
    #expect(ContigNames.agree(grch37Bam, with: { hg19Fasta[$0] }))
    #expect(!ContigNames.agree(grch37Bam, with: { grch38Fasta[$0] }))
    #expect(ContigNames.agree(grch37Bam, with: { ["17": 81_195_210, "MT": 16_569][$0] }))
    #expect(!ContigNames.agree(grch37Bam, with: { ["2": 1][$0] }))
}

@Test func aTypedLocusFindsTheMitochondrionAsTheBamSpellsIt() {
    #expect(Locus.parse("MT:100-200", contigLength: { ["chrM": 16_569][$0] })
            == Locus(contig: "chrM", start: 99, end: 200))
}

@Test func aContigIsNumberedAsAChromosomeWhicheverWayItIsSpelled() {
    #expect(ContigNames.chromosome("chr7") == 7)
    #expect(ContigNames.chromosome("22") == 22)
    #expect(ContigNames.chromosome("chrX") == 23)
    #expect(ContigNames.chromosome("Y") == 24)
    #expect(ContigNames.chromosome("chrM") == nil)
    #expect(ContigNames.chromosome("chr1_KI270706v1_random") == nil)
}
