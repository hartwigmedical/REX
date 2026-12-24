import CHTSlib
import Foundation
import Testing
@testable import GBCore

/// A VCF of these records, after the header lines given, opened as REX opens one.
func openedTrack(_ records: [String], declaring header: [String] = []) throws -> VariantTrack {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).vcf")
    defer { try? FileManager.default.removeItem(at: path) }
    let lines = ["##fileformat=VCFv4.2"] + header + ["#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tSAMPLE"] + records
    try (lines.joined(separator: "\n") + "\n").write(to: path, atomically: true, encoding: .utf8)
    return try VariantTrack(path: path.path)
}

private let whole = Locus(contig: "chr1", start: 0, end: 1_000_000)

@Test func variantQueriesExcludeTouchingIntervalsAndKeepSpanningDeletions() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).vcf")
    defer { try? FileManager.default.removeItem(at: path) }
    try """
    ##fileformat=VCFv4.2
    ##contig=<ID=chr1,length=1000>
    #CHROM	POS	ID	REF	ALT	QUAL	FILTER	INFO
    chr1	90	.	AAAAAAAAAAAAAAAAAAAA	A	30	PASS	.
    chr1	100	.	A	C	30	PASS	.
    chr1	101	.	A	G	30	PASS	.
    chr1	111	.	A	T	30	PASS	.

    """.write(to: path, atomically: true, encoding: .utf8)
    let track = try VariantTrack(path: path.path)
    let found = track.variants(in: Locus(contig: "chr1", start: 100, end: 110))
    #expect(found.map(\.start) == [89, 100])
    #expect(track.variants(in: Locus(contig: "chr1", start: 109, end: 110)).isEmpty)
    #expect(track.variants(in: Locus(contig: "chr2", start: 100, end: 110)).isEmpty)
    #expect(track.variants(in: Locus(contig: "1", start: 100, end: 110)).map(\.start) == [89, 100])
    #expect(track.contigs.map(\.name) == ["chr1"])
    #expect(track.contigs.first?.length == 1000)
}

@Test func everyFilterARecordFailedIsKept() throws {
    let track = try openedTrack([
        "chr1\t100\t.\tA\tC\t30\tPASS\t.\tGT\t0/1",
        "chr1\t200\t.\tA\tC\t30\tLowQual\t.\tGT\t0/1",
        "chr1\t300\t.\tA\tC\t30\tLowQual;Strand\t.\tGT\t0/1",
        "chr1\t400\t.\tA\tC\t30\t.\t.\tGT\t0/1",
    ], declaring: ["##FILTER=<ID=LowQual,Description=\"low\">", "##FILTER=<ID=Strand,Description=\"strand\">"])
    let found = track.variants(in: whole)
    #expect(found.map(\.filter) == ["PASS", "LowQual", "LowQual;Strand", "."])
    #expect(found.map(\.isPass) == [true, false, false, true])
}

@Test func eachAltIsACallOfItsOwn() throws {
    let track = try openedTrack([
        "chr1\t100\trs1\tA\tC,G\t30\tPASS\t.\tGT\t1/2",
        "chr1\t200\t.\tATT\tA,ATTT\t30\tPASS\t.\tGT\t1/2",
        // Another call's deletion over this base, and a gVCF's any other allele, are none.
        "chr1\t300\t.\tA\tT,*\t30\tPASS\t.\tGT\t1/2",
        "chr1\t400\t.\tA\tT,<NON_REF>\t30\tPASS\t.\tGT\t0/1",
        "chr1\t500\t.\tA\t<NON_REF>\t.\t.\t.\tGT\t0/0",
        // A site called as the reference is still a record a person opened.
        "chr1\t600\t.\tA\t.\t30\tPASS\t.\tGT\t0/0",
    ])
    let found = track.variants(in: whole)
    #expect(found.map { "\($0.start + 1) \($0.reference)>\($0.alternate)" }
            == ["100 A>C", "100 A>G", "200 ATT>A", "200 ATT>ATTT", "300 A>T", "400 A>T", "600 A>"])
    #expect(found.prefix(4).map(\.kind) == [.snv, .snv, .deletion, .insertion])
    #expect(found.prefix(3).map(\.name) == ["rs1", "rs1", "."])
    #expect(track.callCount == 7)
}

@Test func aVcfIsReadToItsEndHoweverLong() throws {
    let count = 200_050
    let track = try openedTrack((1...count).map { "chr1\t\($0 * 10)\t.\tA\tC\t30\tPASS\t.\tGT\t0/1" })
    #expect(track.callCount == count && track.damagedAfter == nil)
    let end = Locus(contig: "chr1", start: count * 10 - 25, end: count * 10)
    #expect(track.variants(in: end).map { $0.start + 1 } == [(count - 2) * 10, (count - 1) * 10, count * 10])
}

@Test func aVcfThatCannotBeReadOnSaysWhereItStopped() throws {
    let track = try openedTrack([
        "chr1\t100\t.\tA\tC\t30\tPASS\t.\tGT\t0/1",
        "chr1\t200\t.\tA\tC\t30\tPASS\t.\tGT\t0/1",
        "chr1\tnowhere\t.\tA\tC\t30\tPASS\t.\tGT\t0/1",
        "chr1\t400\t.\tA\tC\t30\tPASS\t.\tGT\t0/1",
    ])
    #expect(track.variants(in: whole).map(\.start) == [99, 199])
    #expect(track.damagedAfter == 2)
}

@Test func aQualIsSaidAsWrittenOrSaidToBeMissing() throws {
    let track = try openedTrack([
        "chr1\t100\t.\tA\tC\t30.7\tPASS\t.\tGT\t0/1",
        "chr1\t200\t.\tA\tC\t.\tPASS\t.\tGT\t0/1",
        "chr1\t300\t.\tA\tC\t1e30\tPASS\t.\tGT\t0/1",
        "chr1\t400\t.\tA\tC\tinf\tPASS\t.\tGT\t0/1",
    ])
    let labels = track.variants(in: whole).map { Variant.label(quality: $0.quality) }
    #expect(labels == ["QUAL 30", "No QUAL", "QUAL 1e+30", "QUAL inf"])
}

@Test @MainActor func aCallsLengthIsTheBasesItChanges() throws {
    // A VCF starts an indel or a symbol on the base before it, which is not one of them.
    let records = [
        "chr1\t100\t.\tA\tACGTACGT\t30\tPASS\t.\tGT\t0/1",
        "chr1\t200\t.\tAT\tA\t30\tPASS\t.\tGT\t0/1",
        "chr1\t300\t.\tN\t<DEL>\t30\tPASS\tEND=1300\tGT\t0/1",
        "chr1\t400\t.\tN\t<DUP:TANDEM>\t30\tPASS\tSVLEN=50\tGT\t0/1",
        "chr1\t500\t.\tN\t<CNV>\t30\tPASS\tEND=700\tGT\t0/1",
        "chr1\t600\t.\tN\t<DEL>\t30\tPASS\t.\tGT\t0/1",
        "chr1\t700\t.\tN\t<INS>\t30\tPASS\t.\tGT\t0/1",
    ]
    let track = try openedTrack(records, declaring: [
        "##ALT=<ID=DEL,Description=\"deletion\">",
        "##INFO=<ID=END,Number=1,Type=Integer,Description=\"end\">",
        "##INFO=<ID=SVLEN,Number=A,Type=Integer,Description=\"length\">",
    ])
    let found = track.variants(in: whole)
    #expect(found.map(\.label) == ["INS 7 bp", "DEL 1 bp", "DEL 1,000 bp", "DUP 50 bp", "CNV 200 bp", "DEL", "INS"])
    // Drawn over those bases, and kept where the VCF has it.
    #expect(found[1].start == 199 && (found[1].firstBase, found[1].end) == (200, 201))
    #expect((found[2].firstBase, found[2].end) == (300, 1300))
    #expect(track.variants(in: Locus(contig: "chr1", start: 1_200, end: 1_201)).map(\.label) == ["DEL 1,000 bp"])
}

@Test @MainActor func smallCallsAmongSVsAreShownAsWhatTheyAre() throws {
    // As VarDict and TNscope write one: SVTYPE declared, and only an SV has it.
    let track = try openedTrack([
        "chr1\t100\trs9\tA\tC,G\t30\tq10;d3\tDP=20\tGT\t1/2",
        "chr1\t200\t.\tATT\tA\t30\tPASS\tDP=20\tGT\t0/1",
        "chr1\t5000\t.\tN\t<DEL>\t30\tPASS\tSVTYPE=DEL;END=9000\tGT\t0/1",
    ], declaring: ["##INFO=<ID=SVTYPE,Number=1,Type=String,Description=\"type\">"])
    #expect(track.structuralVariants.map(\.label) == ["DEL 4,000 bp"] && track.callCount == 3)
    let found = track.variants(in: whole).filter { $0.structural == nil }
    #expect(found.map(\.label) == ["A>C", "A>G", "DEL 2 bp"])
    #expect(found.map(\.filter) == ["q10;d3", "q10;d3", "PASS"] && found.map(\.name) == ["rs9", "rs9", "."])
}

@Test @MainActor func anSVCallersBcfReadsAsItsVcf() throws {
    // As Delly writes one.
    let folder = FileManager.default.temporaryDirectory
    let text = folder.appendingPathComponent("\(UUID().uuidString).vcf").path
    let binary = folder.appendingPathComponent("\(UUID().uuidString).bcf").path
    defer { [text, binary].forEach { try? FileManager.default.removeItem(atPath: $0) } }
    try """
    ##fileformat=VCFv4.2
    ##contig=<ID=chr1,length=1000000>
    ##INFO=<ID=SVTYPE,Number=1,Type=String,Description="type">
    ##INFO=<ID=END,Number=1,Type=Integer,Description="end">
    #CHROM	POS	ID	REF	ALT	QUAL	FILTER	INFO
    chr1	100	d1	A	<DEL>	30	PASS	SVTYPE=DEL;END=400
    chr1	900	d2	A	<DUP>	.	PASS	SVTYPE=DUP;END=1500

    """.write(toFile: text, atomically: true, encoding: .utf8)
    let from = try #require(hts_open(text, "r")), to = try #require(hts_open(binary, "wb"))
    let header = try #require(bcf_hdr_read(from)), record = try #require(bcf_init())
    #expect(bcf_hdr_write(to, header) == 0)
    while bcf_read(from, header, record) == 0 { #expect(bcf_write(to, header, record) == 0) }
    bcf_destroy(record)
    bcf_hdr_destroy(header)
    hts_close(from)
    hts_close(to)

    let read = try VariantTrack(path: binary).structuralVariants
    let written = try VariantTrack(path: text).structuralVariants
    #expect(read == written)
    #expect(read.map(\.label) == ["DEL 300 bp", "DUP 600 bp"] && read.last?.quality == nil)
}
