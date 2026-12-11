import Foundation
import Testing
@testable import GBCore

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
