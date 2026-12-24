import Testing
@testable import GBCore

/// The events an SV caller's VCF of these records opens as.
private func variants(_ lines: [String]) throws -> [StructuralVariant] {
    try openedTrack(lines, declaring: ["##INFO=<ID=SVTYPE,Number=1,Type=String,Description=\"type\">"]).structuralVariants
}

@Test @MainActor func matesAreJoinedIntoOneDeletion() throws {
    // As Esvee writes a deletion: two records in bracket notation, each the
    // other's mate.
    let found = try variants([
        "chr1\t1001\tsv6o\tA\tA[chr1:1038[\t500\tPASS\tSVTYPE=DEL;MATEID=sv6h;SVID=sv6;HOMSEQ=A;VF=12\tGT\t./.",
        "chr1\t1038\tsv6h\tC\t]chr1:1001]C\t500\tPASS\tSVTYPE=DEL;MATEID=sv6o;SVID=sv6;HOMSEQ=A;VF=12\tGT\t./.",
    ])
    let deletion = try #require(found.first)
    #expect(found.count == 1)
    #expect(deletion.kind == .deletion && deletion.id == "sv6")
    #expect(deletion.start == .init(contig: "chr1", position: 1001, orientation: 1))
    #expect(deletion.end == .init(contig: "chr1", position: 1038, orientation: -1))
    #expect(deletion.length == 37 && deletion.homology == "A" && deletion.support == 12 && deletion.isPass)
    // The junction sits after the first end's base and before the second's.
    #expect((deletion.start.edge, deletion.end?.edge) == (1001, 1037))
    #expect(deletion.label == "DEL 37 bp")
}

@Test @MainActor func aPairAcrossChromosomesIsATranslocation() throws {
    let found = try variants([
        "chr1\t5000\tb1\tT\tT]chr8:62102871]\t80\tPASS\tSVTYPE=BND;MATEID=b2\tGT\t./.",
        "chr8\t62102871\tb2\tG\tG]chr1:5000]\t80\tPASS\tSVTYPE=BND;MATEID=b1\tGT\t./.",
    ])
    let translocation = try #require(found.first)
    #expect(found.count == 1 && translocation.kind == .translocation && translocation.length == nil)
    #expect(translocation.label == "BND chr8:62,102,871")
    #expect(translocation.matches("chr8") && translocation.matches("8:62,102,000") && !translocation.matches("chr2"))
}

@Test func aSingleBreakendKeepsWhatItAdds() throws {
    let single = try #require(try variants(["chr1\t66452\ts1\tA\tAATTG.\t10\tminQual\tSVTYPE=SGL\tGT\t./."]).first)
    #expect(single.kind == .single && single.end == nil && !single.isPass)
    #expect(single.inserted == "ATTG" && single.start.orientation == 1)
}

@Test func aSymbolicDeletionTakesItsOtherEndFromEnd() throws {
    // As Manta writes one.
    let deletion = try #require(try variants(["chr2\t100\tm1\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;END=400\tGT\t./."]).first)
    #expect(deletion.kind == .deletion && deletion.length == 300)
    #expect(deletion.start.orientation == 1 && deletion.end?.orientation == -1)
}

@Test func aPairCalledBndOnOneContigIsTypedByItsEnds() throws {
    // As GRIDSS writes every pair: BND, whatever the ends make.
    let found = try variants([
        "chr3\t200\tg1o\tA\t[chr3:900[A\t60\tPASS\tSVTYPE=BND;MATEID=g1h\tGT\t./.",
        "chr3\t900\tg1h\tC\tC]chr3:200]\t60\tPASS\tSVTYPE=BND;MATEID=g1o\tGT\t./.",
        "chr3\t2000\tg2o\tA\tA]chr3:2600]\t60\tPASS\tSVTYPE=BND;MATEID=g2h\tGT\t./.",
        "chr3\t2600\tg2h\tC\tC]chr3:2000]\t60\tPASS\tSVTYPE=BND;MATEID=g2o\tGT\t./.",
    ])
    #expect(found.map(\.kind) == [.duplication, .inversion])
}

@Test @MainActor func eachKindIsDrawnAsASpanOrAsItsBreakends() throws {
    let found = try variants([
        "chr1\t1001\td1\tA\tA[chr1:1038[\t500\tPASS\tSVTYPE=DEL;MATEID=d2\tGT\t./.",
        "chr1\t1038\td2\tC\t]chr1:1001]C\t500\tPASS\tSVTYPE=DEL;MATEID=d1\tGT\t./.",
        "chr1\t5000\tb1\tT\tT]chr8:700]\t80\tPASS\tSVTYPE=BND;MATEID=b2\tGT\t./.",
        "chr8\t700\tb2\tG\tG]chr1:5000]\t80\tPASS\tSVTYPE=BND;MATEID=b1\tGT\t./.",
        "chr1\t9000\ts1\tA\tAATTG.\t10\tPASS\tSVTYPE=SGL\tGT\t./.",
    ])
    let drawn = found.flatMap(Variant.drawn)
    #expect(drawn.map { "\($0.kind.rawValue) \($0.contig):\($0.start)-\($0.end)" }
            == ["DEL chr1:1001-1037", "BND chr1:5000-5001", "BND chr8:700-701", "BND chr1:9000-9001"])
    #expect(drawn.map(\.label) == ["DEL 37 bp", "BND chr8:700", "BND chr8:700", "SGL"])
    #expect(drawn.allSatisfy { $0.structural != nil })
}

@Test @MainActor func eventsWithoutIdsAreEachKept() throws {
    let found = try variants([
        "chr1\t100\t.\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;END=400\tGT\t./.",
        "chr1\t900\t.\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;END=1000\tGT\t./.",
        "chr2\t100\t.\tN\t<DUP:TANDEM>\t30\tPASS\tSVTYPE=DUP;END=700\tGT\t./.",
    ])
    #expect(found.map(\.label) == ["DEL 300 bp", "DEL 100 bp", "DUP 600 bp"])
}

@Test @MainActor func matesNamedOnlyByTheirAltsAreJoined() throws {
    // No MATEID, which is GRIDSS's and Manta's to write, not the format's.
    let found = try variants([
        "chr1\t5000\tb1\tT\tT]chr8:700]\t80\tPASS\tSVTYPE=BND\tGT\t./.",
        "chr3\t200\t.\tA\tA[chr3:900[\t60\tPASS\tSVTYPE=BND\tGT\t./.",
        "chr3\t900\t.\tC\t]chr3:200]C\t60\tPASS\tSVTYPE=BND\tGT\t./.",
        "chr8\t700\tb2\tG\tG]chr1:5000]\t80\tPASS\tSVTYPE=BND\tGT\t./.",
        // Between the same two places the other way round: another event.
        "chr3\t200\t.\tA\t]chr3:900]A\t60\tPASS\tSVTYPE=BND\tGT\t./.",
    ])
    #expect(found.map(\.label) == ["BND chr8:700", "DEL 700 bp", "DUP 700 bp"])
    #expect(found.first?.end == .init(contig: "chr8", position: 700, orientation: 1))
}

@Test func anEndWhoseRecordIsNotInTheFileIsReadFromTheAlt() throws {
    let found = try variants([
        // Its mate filtered out, on a contig whose name has colons of its own.
        "chr1\t5000\tb1\tT\tT[HLA-A*01:01:01:01:300[\t80\tPASS\tSVTYPE=BND;MATEID=b2\tGT\t./.",
        "chr1\t9000\ts1\tA\tAATTG.\t10\tPASS\tSVTYPE=BND\tGT\t./.",
    ])
    #expect(found.map(\.kind) == [.translocation, .single])
    #expect(found.first?.end == .init(contig: "HLA-A*01:01:01:01", position: 300, orientation: -1))
}

@Test @MainActor func anEventOnOneContigEndsWhereItsRecordSays() throws {
    let found = try variants([
        // Written out, with an END and without; and with only a length.
        "chr1\t100\ta\tACGTA\tA\t30\tPASS\tSVTYPE=DEL;END=104\tGT\t./.",
        "chr1\t200\tb\tACGTA\tA\t30\tPASS\tSVTYPE=DEL\tGT\t./.",
        "chr1\t300\tc\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;SVLEN=-500\tGT\t./.",
        "chr1\t400\td\tN\t<DUP:TANDEM>\t30\tPASS\tSVTYPE=DUP:TANDEM;SVLEN=60\tGT\t./.",
        // What an insertion adds takes up none of the contig.
        "chr1\t500\te\tA\tACGT\t30\tPASS\tSVTYPE=INS;SVLEN=3\tGT\t./.",
    ])
    #expect(found.map(\.label) == ["DEL 4 bp", "DEL 4 bp", "DEL 500 bp", "DUP 60 bp", "INS 3 bp"])
    #expect(found.last?.end == nil && found[3].start.orientation == -1 && found[3].end?.orientation == 1)
}

@Test @MainActor func aCopyNumberCallIsNoDeletion() throws {
    let found = try variants([
        "chr1\t100\ta\tN\t<CNV>\t30\tPASS\tSVTYPE=CNV;END=5100\tGT\t./.",
        "chr1\t9000\tb\tN\t<CN0>,<CN3>\t30\tPASS\tEND=9500\tGT\t./.",
    ])
    #expect(found.map(\.label) == ["CNV 5,000 bp", "CNV 500 bp"])
    #expect(found.flatMap(Variant.drawn).map { "\($0.kind.rawValue) \($0.kind.isInterval)" } == ["CNV true", "CNV true"])
}

@Test @MainActor func anOddInfoOrPlaceIsReadPast() throws {
    let found = try variants([
        "chr1\t100\ta\tN\t<DEL>\t30\tPASS\t=;=5;;SVTYPE=DEL;END=400;\tGT\t./.",
        "chr1\t200\tb\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;SVLEN=\(Int.max)\tGT\t./.",
        "chr1\t\(Int.max)\tc\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;END=400\tGT\t./.",
        "chr1\t300\td\tN\t<DEL>\t.\tPASS\tSVTYPE=DEL;END=400\tGT\t./.",
        "chr1\t400\te\tN\t<DEL>\tnan\tPASS\tSVTYPE=DEL;END=500\tGT\t./.",
    ])
    #expect(found.map(\.label) == ["DEL 300 bp", "DEL", "DEL 100 bp", "DEL 100 bp"])
    #expect(found.first?.fields.map(\.key) == ["SVTYPE", "END"])
    #expect(found.map(\.quality) == [30, 30, nil, nil])
}

@Test func aSearchHalfTypedShowsEverything() throws {
    let deletion = try #require(try variants(["chr2\t100\tm1\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;END=400\tGT\t./."]).first)
    #expect(deletion.matches(":") && deletion.matches(",") && deletion.matches(" , "))
    #expect(!deletion.matches("chr2:\(Int.max)") && !deletion.matches("chr2:-\(Int.max)"))
}

@Test func anSVKeepsEveryInfoFieldInTheVcfsOrder() throws {
    let found = try variants([
        "chr1\t1001\tsv6o\tA\tA[chr1:1038[\t500\tPASS\tSVTYPE=DEL;MATEID=sv6h;CIPOS=-2,3;IMPRECISE;VF=12\tGT\t./.",
        "chr1\t1038\tsv6h\tC\t]chr1:1001]C\t500\tPASS\tSVTYPE=DEL;MATEID=sv6o;VF=12\tGT\t./.",
    ])
    let deletion = try #require(found.first)
    #expect(deletion.fields.map(\.key) == ["SVTYPE", "MATEID", "CIPOS", "IMPRECISE", "VF"])
    #expect(deletion.field("CIPOS") == "-2,3")
    #expect(deletion.field("IMPRECISE") == "")
    #expect(deletion.field("HOMSEQ") == nil)
}

@Test func aVcfFromASignedUrlIsNamedWithoutItsSignature() {
    // The query of a signed URL is a credential, and a track's name goes to
    // the status line and the log.
    #expect(VariantTrack.name(of: "https://storage.googleapis.com/b/CLAUDETESTSAMPLE2.sv.vcf.gz?X-Goog-Signature=abc&X-Goog-Expires=60")
            == "CLAUDETESTSAMPLE2.sv.vcf.gz")
    #expect(VariantTrack.name(of: "/data/CLAUDETESTSAMPLE1.vcf.gz") == "CLAUDETESTSAMPLE1.vcf.gz")
}
