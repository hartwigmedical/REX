import Foundation
import Testing
@testable import GBCore

private func gene(_ name: String, _ start: Int, _ end: Int) -> Gene {
    Gene(id: name, name: name, contig: "1", start: start, end: end, isForward: true, band: "")
}

@Test func genesShareARowUnlessTheyOverlap() {
    // A and B overlap, C starts after A ends, D overlaps B and C, E is clear of all.
    let genes = [gene("A", 100, 200), gene("B", 150, 400), gene("C", 250, 300),
                 gene("D", 280, 500), gene("E", 600, 700)]
    #expect(Gene.rows(genes) == [0, 1, 0, 2, 0])
    // Ensembl's ends are inclusive: a gene starting on another's last base overlaps it.
    #expect(Gene.rows([gene("A", 100, 200), gene("B", 200, 300)]) == [0, 1])
    #expect(Gene.rows([gene("A", 100, 200), gene("B", 201, 300)]) == [0, 0])
    #expect(Gene.rows([]) == [])
}

@Test func aGenesLinesTakeRowsOneUnderAnother() {
    // A's Select and Plus Clinical lines take rows 0 and 1, and B fits after A's Select.
    #expect(Gene.rows(lines: [(key: "A", start: 100, end: 200), (key: "A", start: 150, end: 400),
                       (key: "B", start: 250, end: 300)]) == [0, 1, 0])
    // D's two lines go below C, together, and E back on the first row.
    #expect(Gene.rows(lines: [(key: "C", start: 100, end: 500), (key: "D", start: 200, end: 300),
                       (key: "D", start: 210, end: 260), (key: "E", start: 600, end: 700)]) == [0, 1, 2, 0])
    // H needs two free rows: row 1 is free by its start, and the row below it.
    #expect(Gene.rows(lines: [(key: "F", start: 100, end: 300), (key: "G", start: 100, end: 150),
                       (key: "H", start: 200, end: 250), (key: "H", start: 200, end: 260)]) == [0, 1, 1, 2])
}

@Test func aGeneIsInAViewOnlyWithABaseInIt() {
    // Bases 1,001 to 2,000, counted from 1 as Ensembl counts them.
    let view = Locus(contig: "chr1", start: 1000, end: 2000)
    #expect(!gene("A", 900, 1000).overlaps(view))
    #expect(gene("A", 900, 1001).overlaps(view))
    #expect(gene("A", 2000, 2100).overlaps(view))
    #expect(!gene("A", 2001, 2100).overlaps(view))
    #expect(gene("A", 500, 2500).overlaps(view))
}

@Test func aGeneATypoAwayIsOffered() throws {
    // A name that matched none was answered with no gene or region at all.
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rows = ["GeneId,GeneName,Chromosome,Strand,GeneStart,GeneEnd,KaryotypeBand",
                "ENSG1,TP53,17,-1,7661779,7687538,p13.1",
                "ENSG2,TP63,3,1,189631389,189897276,q28",
                "ENSG3,BRCA1,17,-1,43044295,43125483,q21.31",
                "ENSG4,BRAT1,7,-1,2537877,2555727,p22.3",
                "ENSG5,PRAC1,17,-1,48722794,48724763,q21.32",
                "ENSG6,C11orf85,11,-1,64938000,64959000,q13.1",
                "ENSG7,C11orf95,11,-1,63759000,63769000,q13.1"]
    try rows.joined(separator: "\n").write(to: folder.appendingPathComponent("ensembl_gene_data.csv"),
                                           atomically: true, encoding: .utf8)
    let catalog = try GeneCatalog(directory: folder.path)
    #expect(catalog.nearestNames(to: "TP35") == ["TP53"])       // two swapped
    #expect(catalog.nearestNames(to: "brca") == ["BRCA1"])      // one dropped
    #expect(catalog.nearestNames(to: "TP5") == ["TP53"])        // TP63 is two away
    #expect(catalog.nearestNames(to: "XYZ12").isEmpty)
    // Two letters swapped is the likeliest slip, before one changed.
    #expect(catalog.nearestNames(to: "BRAC1") == ["BRCA1", "BRAT1", "PRAC1"])
    // A driver gene first, its name's lower case letters and all.
    let panel = folder.appendingPathComponent("panel.tsv")
    try "gene\tlikelihoodType\nC11orf95\tONCO\n".write(to: panel, atomically: true, encoding: .utf8)
    #expect(catalog.nearestNames(to: "C11ORF5") == ["C11orf85", "C11orf95"])
    catalog.applyDriverPanel(path: panel.path)
    #expect(catalog.driverCount == 1 && catalog.nearestNames(to: "C11ORF5") == ["C11orf95", "C11orf85"])
}

@Test func imgtGenesArePlacedOnceAndNamedAsEnsemblNamesThem() {
    let text = ["gene\tallele\tregion\tfunctionality\tprimaryAssembly\tassemblyName\tchromosome\tposStart\tposEnd\tstrand"
                + "\tanchorStart\tanchorEnd\tanchorSequence\tanchorAA",
                "TRAV14/DV4\t01\tV_REGION\tF\ttrue\t\tchr14\t21789000\t21789500\t+\t\t\t\t",
                "TRAV14/DV4\t02\tV_REGION\tF\ttrue\t\tchr14\t21788995\t21789500\t+\t\t\t\t",
                "IGHV1-68D\t01\tV_REGION\tP\ttrue\t\tchr14\t106000000\t106000300\t-\t\t\t\t",
                "IGHV3-NL1\t01\tV_REGION\tF\tfalse\tchr14_alt\tchr14\t1000\t1300\t-\t\t\t\t",
                "IGKV1-NL1\t01\tV_REGION\tF\t\t\t\t\t\t\t\t\t\t"].joined(separator: "\n")
    let genes = VdjGenes.parse(text)
    #expect(genes.map(\.name) == ["TRAV14/DV4", "IGHV1-68D"])
    #expect(genes[0].start == 21788995 && genes[0].end == 21789500)
    #expect(genes.map(\.contig) == ["14", "14"])
    #expect(genes[1].imgt?.summary == "V gene, pseudogene")
    #expect(!genes[1].isForward)
    #expect(VdjGenes.block(genes[1]).name == "IMGT pseudogene")
    #expect(VdjGenes.sameName("TRAV14/DV4", "TRAV14DV4"))
    #expect(!VdjGenes.sameName("IGHV1-68", "IGHV1-68D"))
}
