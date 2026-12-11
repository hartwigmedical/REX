import Testing
@testable import GBCore

@Test func junctionsCountTheReadsAcrossEachIntronByTheirFirstReadsStrand() throws {
    // a, forward first of pair, and b, reverse second of pair, cross 21 to 120,
    // 0-based, on the forward strand; c, reverse first of pair, crosses it on
    // the reverse; d crosses 21 to 220, and e none.
    try withBam([
        "a\t65\tchr1\t11\t60\t10M100N10M\t*\t0\t0\tAAAAAAAAAAAAAAAAAAAA\tIIIIIIIIIIIIIIIIIIII",
        "b\t145\tchr1\t11\t60\t10M100N10M\t*\t0\t0\tAAAAAAAAAAAAAAAAAAAA\tIIIIIIIIIIIIIIIIIIII",
        "c\t81\tchr1\t11\t60\t10M100N10M\t*\t0\t0\tAAAAAAAAAAAAAAAAAAAA\tIIIIIIIIIIIIIIIIIIII",
        "d\t0\tchr1\t12\t60\t9M200N5M\t*\t0\t0\tAAAAAAAAAAAAAA\tIIIIIIIIIIIIII",
        "e\t0\tchr1\t300\t60\t20M\t*\t0\t0\tAAAAAAAAAAAAAAAAAAAA\tIIIIIIIIIIIIIIIIIIII",
    ]) { bam in
        let view = Locus(contig: "chr1", start: 0, end: 400)
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: view)
        let junctions = window.junctions(over: view)
        #expect(junctions == [AlignmentWindow.Junction(start: 20, end: 120, forward: 2, reverse: 1),
                              AlignmentWindow.Junction(start: 20, end: 220, forward: 1, reverse: 0)])
        // Only a junction reaching into the view counts.
        #expect(window.junctions(over: Locus(contig: "chr1", start: 150, end: 400)).map(\.end) == [220])
        #expect(window.junctions(over: Locus(contig: "chr1", start: 250, end: 400)).isEmpty)
        // Ten columns of 40 bases: the reads' blocks in the first, the second
        // block of d in the sixth, e in the eighth.
        #expect(window.depth(over: view, columns: 10) == [4, 0, 0, 3, 0, 1, 0, 1, 0, 0])
    }
}
