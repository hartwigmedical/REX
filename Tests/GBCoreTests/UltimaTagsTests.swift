import Testing
@testable import GBCore

private func reading(_ tag: String, _ value: String, sequence: String = "",
                     ultima: Bool = true, base: CoordinateBase = .one) -> UltimaTags.Reading? {
    UltimaTags.reading(tag, value, sequence: sequence, ultima: ultima, base: base)
}

@Test func tpIsPutAsHowManyBasesScoreALengthChange() {
    #expect(reading("tp", "c,0,-1,1,0,0")?.value == "2 of 5 bases score a length change")
    #expect(reading("tp", "c,0,1,0")?.value == "1 of 3 bases scores a length change")
}

@Test func t0IsPutAsItsLowestAndHowManyAreWeak() {
    // Phred+33: 5 is 20, ? is 30, + is 10, D is 35.
    #expect(reading("t0", "5?5+")?.value == "lowest 10, 1 base below 20")
    #expect(reading("t0", "DDDD")?.value == "lowest 35, none below 20")
}

@Test func uqListsTheWeakHomopolymersAlongTheRead() {
    let sequence = "ACGGGGTACTTA"
    #expect(reading("UQ", "5=2-5,9", sequence: sequence)?.value == "5 bases: GGGG at 3–6, T at 10")
    #expect(reading("UQ", "5=2-5,9", sequence: sequence, base: .zero)?.value == "5 bases: GGGG at 2–5, T at 9")
    // A range longer than a homopolymer is worth spelling out is given by its ends.
    #expect(reading("UQ", "20=0-19", sequence: String(repeating: "A", count: 20))?.value == "20 bases: at 1–20")
}

@Test func aPlainUqIsTheSamSpecsOwnAndLeftAlone() {
    #expect(reading("UQ", "37") == nil)
}

@Test func utSaysWhatTheConsensusIs() {
    #expect(reading("UT", "DUAL")?.value == "DUAL, both strands")
    #expect(reading("UT", "SINGLE")?.value == "SINGLE, one strand")
    #expect(reading("UT", "NONE")?.value == "NONE")
    #expect(reading("UT", "SOMETHING") == nil)
}

@Test func ppmSeqStrandsAreExplained() {
    #expect(reading("st", "MIXED")?.value == "MIXED")
    #expect(reading("et", "PLUS")?.meaning.isEmpty == false)
    #expect(reading("st", "elsewhere") == nil)
}

@Test func olderStrandCountsAreReadOnlyOnUltimaReads() {
    // as, ts, ae and te are names any tool may use; only on a read carrying
    // Ultima's own tags are they PPM-seq's.
    #expect(reading("as", "3", ultima: false) == nil)
    #expect(reading("as", "3")?.value == "3")
}

@Test func aReadIsUltimaByTagsOnlyUltimaWrites() {
    #expect(UltimaTags.isUltima([("NM", "0"), ("tp", "c,0")]))
    #expect(UltimaTags.isUltima([("t0", "DD")]))
    #expect(!UltimaTags.isUltima([("NM", "0"), ("UT", "DUAL")]))
}

@Test func tagsReadFromABamAreInTheFormTheyAreDecodedFrom() throws {
    // The inspector's tags come from samtools' formatting of the record, so
    // an array arrives with its subtype in front.
    let line = "read\t0\tchr1\t11\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*\t"
        + "tp:B:c,0,-1,1,0,0,0,0,0,0,0\tt0:Z:55555+5555\tUQ:Z:4=0-3\tUT:Z:DUAL"
    try withBam([line]) { bam in
        let detail = try #require(try BamReader(path: bam).detail(contig: "chr1", position: 10,
                                                                   nameHash: NameHash.of("read")))
        let readings = detail.tags.compactMap { tag in
            UltimaTags.reading(tag.0, tag.1, sequence: detail.sequence,
                               ultima: UltimaTags.isUltima(detail.tags), base: .one)?.value
        }
        #expect(readings == ["2 of 10 bases score a length change", "lowest 10, 1 base below 20",
                             "4 bases: AAAA at 1–4", "DUAL, both strands"])
    }
}
