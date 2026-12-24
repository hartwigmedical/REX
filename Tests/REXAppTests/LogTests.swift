import Foundation
import Testing
@testable import GBCore
@testable import REXApp

private let bases = String(repeating: "A", count: 50)

@MainActor
@Suite(.serialized)
struct LogTests {
    /// The spec's rule and the manual's word. The log named every BAM opened,
    /// every place gone to and every read pinned, and it has a copy button.
    @Test func noLineNamesAFileAReadOrAPlace() async throws {
        try await withFolder { folder in
            defer { UserDefaults.standard.removeObject(forKey: "ExportFolder") }
            func file(_ name: String, _ text: String) throws -> String {
                let path = folder.appendingPathComponent("CLAUDETESTSAMPLE1." + name).path
                try text.write(toFile: path, atomically: true, encoding: .utf8)
                return path
            }
            let bam = try madeUpBam("CLAUDETESTSAMPLE1", (0..<4).map {
                "READNAMED\($0)\t0\tchr1\t\(143_217 + $0 * 10)\t60\t50M\t*\t0\t0\t\(bases)\t*"
            }, in: folder)
            let vcf = "##fileformat=VCFv4.2\n##contig=<ID=chr1,length=200000>\n#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\n"
            let model = BrowserModel(preferences: Preferences())

            // What opens, and what does not.
            await model.open(path: bam)?.value
            try await settled(model)
            await model.open(path: folder.appendingPathComponent("CLAUDETESTSAMPLE1.gone.bam").path)?.value
            await model.openVariants(path: try file("vcf", vcf + "chr1\t143221\trs1\tA\tC\t30\tPASS\t.\n"))?.value
            await model.openVariants(path: try file("broken.vcf", "no VCF"))?.value
            await model.loadFusions(path: try file("fusions.tsv", "no fusions\n"))?.value

            // Where the view goes, and what it cannot read as a place.
            model.go(to: "chr1:143,000-143,600")
            model.go(to: "READNAMED9 chr1:143,000")
            model.openCompare("chr1:143,100-143,400")
            model.openCompare("CLAUDETESTSAMPLE1")
            model.pinMarker(at: 143_220, in: Locus(contig: "chr1", start: 143_000, end: 143_600))
            model.removeMarker(at: 143_220, on: "chr1")
            try await settled(model)

            // The reads picked out, one of them not there.
            model.focus(onReadNamed: "READNAMED2", at: nil)
            model.focus(onReadNamed: "READNAMED7", at: nil)
            try await settled(model)

            // What is written.
            model.exportFolder = folder.path
            model.exportName = "CLAUDETESTSAMPLE1_chr1-143000"
            model.exportBam()
            try await waitUntil { !model.isWorking }
            model.exportTable()
            try await waitUntil { !model.isWorking }
            model.slice(source: bam, indexPath: nil, regions: "chr1:143,000-143,600", to: folder.appendingPathComponent("CLAUDETESTSAMPLE1.slice.bam").path)
            try await waitUntil { model.sliceOutcome != nil }
            model.closeCompare()

            let lines = model.log.entries.map(\.line)
            for said in ["a BAM, 2 contigs", "opened at the first read", "pinning a read", "the read was not found",
                         "wrote 4 records", "wrote 4 rows", "4 records for 4 reads", "Slicing after", "in the Problems panel"] {
                #expect(lines.contains { $0.contains(said) }, "\(said)")
            }
            for name in ["CLAUDETESTSAMPLE1", "READNAMED", "chr1", "143,?[0-9]{3}", folder.lastPathComponent] {
                #expect(lines.filter { $0.range(of: name, options: .regularExpression) != nil } == [], "\(name)")
            }
            // The Problems panel is where a problem says what it is about.
            #expect(model.diagnostics.copyable.contains("CLAUDETESTSAMPLE1.gone.bam"))
        }
    }
}
