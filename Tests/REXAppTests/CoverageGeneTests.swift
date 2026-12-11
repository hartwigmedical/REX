import Testing
@testable import GBCore
@testable import REXApp

private func gene(_ name: String, _ start: Int, _ end: Int) -> Gene {
    Gene(id: name, name: name, contig: "chr1", start: start, end: end, isForward: true, band: "")
}

/// The Coverage panel's gene card is of one gene: the one picked while it is
/// in view, else the one over the middle of the view, else the first; over
/// its whole span in view, introns and all.
@MainActor
@Test func theGeneCardIsOfOneGeneOverItsSpanInView() {
    let view = Locus(contig: "chr1", start: 1_000, end: 2_000)
    let left = gene("LEFT", 500, 1_200), middle = gene("MIDDLE", 1_400, 1_600), right = gene("RIGHT", 1_900, 3_000)
    let genes = CoveragePanel.genes([(left, nil), (middle, nil), (middle, nil), (right, nil)])
    #expect(genes.map(\.name) == ["LEFT", "MIDDLE", "RIGHT"])
    #expect(CoveragePanel.gene(of: genes, picked: nil, in: view)?.name == "MIDDLE")
    #expect(CoveragePanel.gene(of: genes, picked: "RIGHT", in: view)?.name == "RIGHT")
    #expect(CoveragePanel.gene(of: genes, picked: "GONE", in: view)?.name == "MIDDLE")
    #expect(CoveragePanel.gene(of: [left, right], picked: nil, in: view)?.name == "LEFT")
    #expect(CoveragePanel.span(of: left, in: view) == Locus(contig: "chr1", start: 1_000, end: 1_200))
    #expect(CoveragePanel.span(of: middle, in: view) == Locus(contig: "chr1", start: 1_399, end: 1_600))
    #expect(CoveragePanel.span(of: right, in: view) == Locus(contig: "chr1", start: 1_899, end: 2_000))
}
