import Foundation
import Testing
@testable import GBCore

struct IntervalIndexTests {
    private struct Span: TrackInterval, Equatable {
        let start: Int
        let end: Int
    }

    @Test func matchesFullScanAcrossBlockBoundaries() {
        for count in [0, 1, 31, 32, 33, 64, 65, 513] {
            let records = (0..<count).reversed().map { i in
                Span(start: i / 2, end: i == 0 ? 1000 : i / 2 + 1 + i % 11)
            }
            let index = IntervalIndex(records)
            let sorted = records.sorted { $0.start < $1.start }
            #expect(index.maxEnd == (records.map(\.end).max() ?? 0))
            for start in stride(from: 0, through: 1020, by: 5) {
                let locus = Locus(contig: "1", start: start, end: start + 7)
                let expected = sorted.filter { $0.start < locus.end && $0.end > locus.start }
                #expect(index.overlapping(locus) == expected)
            }
        }
    }

    @Test func genesUseInclusiveCoordinatesAndCurrentDriverAnnotations() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "id,name,contig,strand,start,end,band\na,A,1,1,10,20,p\nb,B,2,1,10,20,p\n"
            .write(to: dir.appendingPathComponent("ensembl_gene_data.csv"), atomically: true, encoding: .utf8)
        let catalog = try GeneCatalog(directory: dir.path)
        let panel = dir.appendingPathComponent("panel.tsv")
        try "gene\tlikelihoodType\nA\tONCO\n".write(to: panel, atomically: true, encoding: .utf8)
        catalog.applyDriverPanel(path: panel.path)
        for start in [8, 9, 19, 20] {
            let hits = catalog.genes(overlapping: Locus(contig: "1", start: start, end: start + 1))
            #expect(hits.map(\.driverType) == ([9, 19].contains(start) ? ["ONCO"] : []))
        }
    }
}
