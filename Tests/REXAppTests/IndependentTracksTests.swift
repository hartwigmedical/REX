import Foundation
import Testing
@testable import GBCore
@testable import REXApp

@Suite(.serialized) @MainActor
struct IndependentTracksTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func model() -> BrowserModel {
        BrowserModel(preferences: Preferences())
    }

    private func reference(in folder: URL) throws -> String {
        let path = folder.appendingPathComponent("reference.fa").path
        let first = String(repeating: "ACGT", count: 500)
        let second = String(repeating: "T", count: 2000)
        let header = ">scaffold_A\n"
        let middle = "\n>scaffold_B\n"
        try (header + first + middle + second + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        try "scaffold_A\t2000\t\(header.utf8.count)\t2000\t2001\nscaffold_B\t2000\t\(header.utf8.count + first.utf8.count + middle.utf8.count)\t2000\t2001\n"
            .write(toFile: path + ".fai", atomically: true, encoding: .utf8)
        return path
    }

    @Test func tablesRegisterAllContigsAndRemainIndependentWhenClosed() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("regions.bed").path
        try "scaffold_A\t100\t200\tfirst\nscaffold_B\t700\t800\tsecond\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        let model = model()
        let first = try #require(await model.addFeatureTrack(path: path, name: "") { FeatureLayout.guess(for: $0) })
        #expect(model.sources.isEmpty && model.showsTracks)
        #expect(model.locus.contig == "scaffold_A")
        model.go(to: "scaffold_B:701-800")
        #expect(model.renderedLocus == Locus(contig: "scaffold_B", start: 700, end: 800))

        let later = folder.appendingPathComponent("later.bed").path
        try "scaffold_B\t9000\t10000\tlater\n".write(toFile: later, atomically: true, encoding: .utf8)
        let second = try #require(await model.addFeatureTrack(path: later, name: "") { FeatureLayout.guess(for: $0) })
        #expect(model.locus.start == 700)
        model.removeTrack(.features(first))
        model.go(to: "scaffold_B:9001-10000")
        #expect(model.locus.start == 9000 && model.showsTracks)
        model.removeTrack(.features(second))
        #expect(!model.showsTracks && model.contigs.isEmpty)
    }

    @Test func referenceAloneSupportsNavigationSplitAndSessionRestore() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = try reference(in: folder)
        let model = model()
        model.loadReference(path: path)
        #expect(model.sources.isEmpty && model.showsTracks)
        #expect(model.contigs.map(\.name) == ["scaffold_A", "scaffold_B"])
        #expect(model.referenceBases?.prefix(4) == Array("ACGT".utf8)[...])
        model.go(to: "scaffold_A:101-120")
        model.openCompare("scaffold_B:501-520")
        #expect(model.compareRenderedLocus == Locus(contig: "scaffold_B", start: 500, end: 520))
        #expect(model.compareReferenceBases == Array(repeating: UInt8(ascii: "T"), count: 20))

        let restored = BrowserModel(preferences: model.preferences)
        var tab = Session.Tab()
        tab.reference = Session.File(path: path)
        tab.locus = model.locus
        tab.compare = model.compareLocus
        await restored.restore(tab, from: folder.path)
        #expect(restored.sources.isEmpty && restored.showsTracks)
        #expect(restored.renderedLocus == model.renderedLocus)
        #expect(restored.compareRenderedLocus == model.compareRenderedLocus)
        #expect(restored.compareReferenceBases == model.compareReferenceBases)
    }

    @Test func fusionsOpenAcrossBothContigsWithoutReads() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("pass_fusions.tsv").path
        try "Name\tChromosomeUp\tChromosomeDown\tPositionUp\tPositionDown\tOrientationUp\tOrientationDown\nGENEA_GENEB\tscaffold_A\tscaffold_B\t1000\t2000\t1\t-1\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        let model = model()
        await model.loadFusions(path: path)?.value
        let fusion = try #require(model.fusions.first)
        model.showFusion(fusion)
        #expect(model.sources.isEmpty && model.showsTracks)
        #expect(model.renderedLocus.contig == "scaffold_A")
        #expect(model.compareRenderedLocus?.contig == "scaffold_B")
        #expect(!model.isCompareLoading)
        model.closeFusions()
        #expect(!model.showsTracks && model.contigs.isEmpty)
    }

    @Test func variantsRegisterContigsAndRestoreTheirSavedLocusWithoutReads() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("variants.vcf").path
        try "##fileformat=VCFv4.2\n##contig=<ID=scaffold_A,length=2000>\n##contig=<ID=scaffold_B,length=2000>\n#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\nscaffold_A\t101\t.\tA\tC\t30\tPASS\t.\nscaffold_B\t501\t.\tA\tG\t30\tPASS\t.\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        let model = model()
        var tab = Session.Tab()
        tab.variants = [Session.File(path: path)]
        tab.locus = Locus(contig: "scaffold_B", start: 400, end: 600)
        tab.compare = Locus(contig: "scaffold_A", start: 50, end: 150)
        await model.restore(tab, from: folder.path)
        #expect(model.sources.isEmpty && model.showsTracks)
        #expect(model.renderedLocus == tab.locus)
        #expect(model.compareRenderedLocus == tab.compare)
        #expect(model.variantsInView.values.flatMap { $0 }.map(\.start) == [500])
    }

    @Test func aDamagedVcfShowsWhatItHasAndSaysTheRestIsMissing() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("cut.vcf").path
        try "##fileformat=VCFv4.2\n#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\nchr1\t101\trs1\tA\tC\t30\tPASS\t.\nchr1\t2x"
            .write(toFile: path, atomically: true, encoding: .utf8)
        let model = model()
        await model.openVariants(path: path)?.value
        #expect(model.status == "cut.vcf, 1 variant" && model.loadedVariantFiles.map(\.detail) == ["1 variant"])
        let problem = try #require(model.diagnostics.problems.first)
        #expect(problem.severity == .warning && problem.what.hasPrefix("cut.vcf is damaged part way"))
        #expect(problem.detail == "Read before that: 1 record.")
    }

    @Test func aCallIsCopiedWithTheIdItsVcfGives() {
        func call(_ name: String) -> Variant {
            Variant(contig: "chr1", start: 99, end: 100, name: name, reference: "A", alternate: "C", kind: .snv,
                    quality: 30, filter: "PASS", mate: nil)
        }
        #expect(VariantCard.summary(call("rs1")) == "A>C chr1:100 rs1 PASS")
        #expect(VariantCard.summary(call(".")) == "A>C chr1:100 PASS")
    }

    @Test func openingOneLocusInASplitTabClosesTheOtherSide() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A tab on preferences of its own, so nothing here writes the person's.
        let workspace = Workspace()
        workspace.replaceTabs(with: [BrowserModel(preferences: Preferences())], active: 0)
        let model = workspace.active
        model.loadReference(path: try reference(in: folder))
        model.openCompare("scaffold_B:501-520", base: .zero)
        #expect(model.compareLocus?.start == 501)
        model.openCompare("scaffold_B:501-520", base: .one)
        #expect(model.compareLocus?.start == 500)
        let session = folder.appendingPathComponent("view.xml")
        try #"<Session locus="scaffold_A:101-120"><Resources><Resource path="regions.bed"/></Resources></Session>"#
            .write(to: session, atomically: true, encoding: .utf8)
        try "scaffold_A\t100\t120\tfirst\n".write(to: folder.appendingPathComponent("regions.bed"),
                                                  atomically: true, encoding: .utf8)
        Sessions.openIGV(session, into: workspace)
        #expect(model.compareLocus == nil)
        #expect(model.compareRenderedLocus == nil)
        #expect(model.locus == Locus(contig: "scaffold_A", start: 100, end: 120))
        for _ in 0..<1000 where model.featureTracks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.featureTracks.count == 1)
    }

    @Test func emptyVcfUsesItsDeclaredGenomeWithoutReads() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("empty.vcf").path
        try "##fileformat=VCFv4.2\n##contig=<ID=chr1,length=249250621>\n#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        let model = model()
        let opening = try #require(model.openVariants(path: path))
        await model.openVariants(path: path)?.value
        await opening.value
        #expect(model.variantTracks.count == 1)
        #expect(model.sources.isEmpty && model.showsTracks)
        #expect(model.build == .v37)
        #expect(model.contigs.first?.length == 249_250_621)
        model.go(to: "chr1:200000001-200000100")
        #expect(model.locus.start == 200_000_000)
    }
}
