import Testing
@testable import GBCore

/// hmftools' table, with its header and its gpos up to 31, and UCSC's, with
/// neither header nor gpos above 100, read alike.
@Test func bandsReadFromEitherTable() {
    let hmftools = """
    chrom\tchromStart\tchromEnd\tname\tgieStain
    chr1\t2300000\t5300000\tp36.32\tgpos15
    chr1\t0\t2300000\tp36.33\tgneg
    chr1\t121700000\t123400000\tp11.1\tacen
    chr1\t123400000\t125100000\tq11\tacen
    chr1\t125100000\t143200000\tq12\tgvar
    chr13\t0\t4600000\tp13\tgvar
    chr13\t4600000\t10100000\tp12\tstalk
    chr2\t0\t4400000\tp25.3\tgpos31
    """
    let bands = Cytobands.parse(hmftools)
    #expect(bands["chr1"]?.map(\.name) == ["p36.33", "p36.32", "p11.1", "q11", "q12"])
    #expect(bands["chr1"]?.first?.stain == .band(0))
    // Darkness against the table's darkest, gpos31 here.
    #expect(bands["chr1"]?[1].stain == .band(15.0 / 31))
    #expect(bands["chr2"]?.first?.stain == .band(1))
    #expect(bands["chr1"]?[2].stain == .centromere)
    #expect(bands["chr1"]?[4].stain == .variable)
    #expect(bands["chr13"]?[1].stain == .stalk)

    let ucsc = "chr17\t0\t3400000\tp13.3\tgneg\nchr17\t3400000\t6500000\tp13.2\tgpos50\nchr17\t6500000\t10800000\tp13.1\tgpos100\n"
    let seventeen = Cytobands.parse(ucsc)["chr17"] ?? []
    #expect(seventeen.map(\.stain) == [.band(0), .band(0.5), .band(1)])
    // As a GRCh37 BAM names it, and the band TP53 is in.
    #expect(Cytobands.bands(of: "17", in: ["chr17": seventeen])?.count == 3)
    #expect(Cytobands.band(at: 7_675_000, in: seventeen)?.name == "p13.1")
    #expect(Cytobands.band(at: 20_000_000, in: seventeen) == nil)
}
