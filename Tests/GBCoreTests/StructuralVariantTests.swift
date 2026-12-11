import Testing
@testable import GBCore

private let header = "##fileformat=VCFv4.2\n#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tSAMPLE\n"

private func variants(_ lines: [String]) -> [StructuralVariant] {
    StructuralVariantFile.parse(header + lines.joined(separator: "\n") + "\n")
}

@Test func matesAreJoinedIntoOneDeletion() throws {
    // As Esvee writes a deletion: two records in bracket notation, each the
    // other's mate.
    let found = variants([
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

@Test func aPairAcrossChromosomesIsATranslocation() throws {
    let found = variants([
        "chr1\t5000\tb1\tT\tT]chr8:62102871]\t80\tPASS\tSVTYPE=BND;MATEID=b2\tGT\t./.",
        "chr8\t62102871\tb2\tG\tG]chr1:5000]\t80\tPASS\tSVTYPE=BND;MATEID=b1\tGT\t./.",
    ])
    let translocation = try #require(found.first)
    #expect(found.count == 1 && translocation.kind == .translocation && translocation.length == nil)
    #expect(translocation.label == "BND chr8:62,102,871")
    #expect(translocation.matches("chr8") && translocation.matches("8:62,102,000") && !translocation.matches("chr2"))
}

@Test func aSingleBreakendKeepsWhatItAdds() throws {
    let single = try #require(variants(["chr1\t66452\ts1\tA\tAATTG.\t10\tminQual\tSVTYPE=SGL\tGT\t./."]).first)
    #expect(single.kind == .single && single.end == nil && !single.isPass)
    #expect(single.inserted == "ATTG" && single.start.orientation == 1)
}

@Test func aSymbolicDeletionTakesItsOtherEndFromEnd() throws {
    // As Manta writes one.
    let deletion = try #require(variants(["chr2\t100\tm1\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;END=400\tGT\t./."]).first)
    #expect(deletion.kind == .deletion && deletion.length == 300)
    #expect(deletion.start.orientation == 1 && deletion.end?.orientation == -1)
}

@Test func aPairCalledBndOnOneContigIsTypedByItsEnds() throws {
    // As GRIDSS writes every pair: BND, whatever the ends make.
    let found = variants([
        "chr3\t200\tg1o\tA\t[chr3:900[A\t60\tPASS\tSVTYPE=BND;MATEID=g1h\tGT\t./.",
        "chr3\t900\tg1h\tC\tC]chr3:200]\t60\tPASS\tSVTYPE=BND;MATEID=g1o\tGT\t./.",
        "chr3\t2000\tg2o\tA\tA]chr3:2600]\t60\tPASS\tSVTYPE=BND;MATEID=g2h\tGT\t./.",
        "chr3\t2600\tg2h\tC\tC]chr3:2000]\t60\tPASS\tSVTYPE=BND;MATEID=g2o\tGT\t./.",
    ])
    #expect(found.map(\.kind) == [.duplication, .inversion])
}

@Test func eachKindIsDrawnAsASpanOrAsItsBreakends() {
    let found = variants([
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

@Test func anSVKeepsEveryInfoFieldInTheVcfsOrder() throws {
    let found = variants([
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
