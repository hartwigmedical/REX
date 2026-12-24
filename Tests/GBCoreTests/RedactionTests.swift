import Testing
@testable import GBCore

private func covered(_ text: String, names: [String] = []) -> [String] {
    Redaction.ranges(in: text, names: names).map { String(text[$0]) }.sorted()
}

@Test func aSourceGoesByItsFileItsStemsItsBucketAndItsNumberedFolders() {
    #expect(Redaction.names(ofSource: "gs://hmf-bucket/experiments/run7/CLAUDETESTSAMPLE1/CLAUDETESTSAMPLE1.redux.bam").sorted()
            == ["CLAUDETESTSAMPLE1", "CLAUDETESTSAMPLE1", "CLAUDETESTSAMPLE1.redux", "CLAUDETESTSAMPLE1.redux.bam",
                "hmf-bucket", "run7"])
    // A signed URL's host is public and its query a credential, not a name.
    #expect(Redaction.names(ofSource: "https://storage.googleapis.com/b/CLAUDETESTSAMPLE2.bam?X-Goog-Signature=abc")
            == ["CLAUDETESTSAMPLE2", "CLAUDETESTSAMPLE2.bam"])
    #expect(Redaction.names(ofSource: "/data/CLAUDETESTSAMPLE1.bam") == ["CLAUDETESTSAMPLE1", "CLAUDETESTSAMPLE1.bam"])
}

@Test func readGroupsGiveTheirSamplesAndLibraries() {
    let header = "@HD\tVN:1.6\n@RG\tID:CLAUDETESTSAMPLE1_L1\tSM:CLAUDETESTSAMPLE1\tLB:LIB0001\tPL:ULTIMA\n"
    #expect(Redaction.readGroupValues(inHeader: header) == ["CLAUDETESTSAMPLE1_L1", "CLAUDETESTSAMPLE1", "LIB0001"])
}

@Test func aKnownNameIsCoveredWhereverItShows() {
    let names = ["CLAUDETESTSAMPLE1"]
    #expect(covered("RG CLAUDETESTSAMPLE1", names: names) == ["CLAUDETESTSAMPLE1"])
    // Read off a picture with an l for the 1.
    #expect(covered("CLAUDETESTSAMPLEl.bam", names: names) == ["CLAUDETESTSAMPLEl"])
    #expect(covered("Coverage 60 bp", names: names).isEmpty)
}

@Test func aLongNameCutShortInTheMiddleCoversItsWholeLine() {
    let names = ["CLAUDETESTSAMPLE1.redux.bam", "CLAUDETESTSAMPLE2"]
    #expect(covered("CLAUDETE…1.redux.bam", names: names) == ["CLAUDETE…1.redux.bam"])
}

@Test func sampleIdsAddressesAndPathsAreCoveredUnnamed() {
    // Built from pieces, zeros for digits, so no file holds anything shaped
    // like a real sample's ID.
    let tumor = "CP" + "CT" + String(repeating: "0", count: 8) + "T"
    let rna = "WI" + "DE" + String(repeating: "0", count: 8) + "TII"
    #expect(covered("tumor \(tumor) and RNA \(rna)") == [tumor, rna])
    // One letter and a run of digits, some read off the picture as letters.
    let numbered = "H" + String(repeating: "0", count: 7) + "O"
    #expect(covered("\(numbered).redux.bam and \(numbered)_dna") == [numbered, numbered])
    #expect(covered("GA" + "YA" + "0000 and CO" + "RE" + "DB0000").count == 2)
    // Genes, transcripts, variants and places are no one's sample.
    #expect(covered("TP53 C11orf95 ENST00000269305 NM_000546.6 rs28934578 7674220C>T chr17:7,674,220 60S88M").isEmpty)
    #expect(covered("gs://bucket/x.bam opened") == ["gs://bucket/x.bam"])
    #expect(covered("from /Users/someone/data/x.bam") == ["/Users/someone/data/x.bam"])
    #expect(covered("GRCh38 chr1:1,000,001").isEmpty)
}

@Test func readNamesAreCoveredByTheirShapeOrByName() {
    #expect(covered("pinned HISEQ1:18:H8VC6ADXX:2:1113:5039:6365 here") == ["HISEQ1:18:H8VC6ADXX:2:1113:5039:6365"])
    // A place or a time has too few parts to be a read's name.
    #expect(covered("chr1:1,000,001 at 12:03:45").isEmpty)
    #expect(covered("read ULT_READ_7 in view", names: ["ULT_READ_7"]) == ["ULT_READ_7"])
}
