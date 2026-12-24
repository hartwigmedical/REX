import Foundation
import Testing
@testable import GBCore
@testable import REXApp

/// Which reads the Realign panel sends: it said those in view or those
/// picked, and sent one record a name of the first BAM.
@MainActor
@Suite(.serialized)
struct BatchRealignTests {
    /// 20 kb of made-up bases, the same every time.
    private static let genome: String = {
        var seed: UInt64 = 42
        return String(decoding: (0..<20_000).map { _ -> UInt8 in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Array("ACGT".utf8)[Int(seed >> 62)]
        }, as: UTF8.self)
    }()

    private func read(_ name: String, at position: Int, flag: Int = 0, mate: Int = 0) -> String {
        "\(name)\t\(flag)\tchr1\t\(position)\t60\t100M\t\(mate > 0 ? "=" : "*")\t\(mate)\t0\t"
            + "\(Self.genome.dropFirst(position).prefix(100))\t*"
    }

    private func open(_ paths: [String], at view: String) async throws -> BrowserModel {
        let model = BrowserModel(preferences: Preferences())
        for path in paths {
            await model.open(path: path, at: view)?.value
            try await settled(model)
        }
        return model
    }

    private func sent(_ model: BrowserModel) throws -> [String] {
        try BrowserModel.batchReads(model.batchPicks().requests).map { "\($0.name) \($0.pairEnd) \($0.position + 1)" }
    }

    @Test func bothEndsOfEveryReadInViewOfEveryBamGo() async throws {
        try await withFolder { folder in
            let pair = [read("pair", at: 1_000, flag: 99, mate: 1_100), read("pair", at: 1_050, flag: 2_147, mate: 1_100),
                        read("pair", at: 1_100, flag: 147, mate: 1_000)]
            let model = try await open([
                try madeUpBam("a", pair + [read("single", at: 1_200), read("beside the view", at: 3_000)], in: folder),
                try madeUpBam("b", [read("other", at: 990)] + pair, in: folder),
            ], at: "chr1:900-1,300")
            #expect(model.sources[0].window?.count == 5, "the margin is fetched with the view")

            model.batchScope = .view
            #expect(model.batchPicks().total == 6)
            // A read both BAMs hold in one place goes once.
            #expect(try sent(model) == ["pair R1 1000", "pair R2 1100", "single  1200", "other  990"])
        }
    }

    @Test func aReadPickedInAnyBamGoesWhereverTheViewIs() async throws {
        try await withFolder { folder in
            let model = try await open([
                try madeUpBam("a", [read("one", at: 1_000)], in: folder),
                try madeUpBam("b", [read("pair", at: 1_000, flag: 99, mate: 9_000), read("pair", at: 9_000, flag: 147, mate: 1_000)],
                              in: folder),
            ], at: "chr1:900-1,300")
            model.batchScope = .selection
            #expect(model.batchPicks().total == 0)
            for grabs in [false, true] {
                model.clearSelection()
                model.setSelectionGrabsMates(grabs)
                model.jump(to: Locus(contig: "chr1", start: 900, end: 1_300))
                try await settled(model)
                model.toggleSelection(sourceId: model.sources[1].id, index: 0)
                model.jump(to: Locus(contig: "chr1", start: 15_000, end: 15_400))
                try await settled(model)
                #expect(try sent(model) == (grabs ? ["pair R1 1000", "pair R2 9000"] : ["pair R1 1000"]))
            }
        }
    }

    /// Past 2,000 reads the rest were left out without a word.
    @Test(.enabled(if: Realigner.resolveExecutable("bwa") != nil, "needs bwa"))
    func readsPastTheLimitAreSaidToBeLeftOut() async throws {
        try await withFolder { folder in
            let fasta = folder.appendingPathComponent("made-up.fa").path
            try ">chr1\n\(Self.genome)\n".write(toFile: fasta, atomically: true, encoding: .utf8)
            try "chr1\t20000\t6\t20000\t20001\n".write(toFile: fasta + ".fai", atomically: true, encoding: .utf8)
            let bwa = URL(fileURLWithPath: try #require(Realigner.resolveExecutable("bwa")))
            // Off the main actor, where Subprocess waits rather than suspends.
            #expect(try await Task.detached { try Subprocess.run(bwa, arguments: ["index", fasta]).status }.value == 0)

            let count = BrowserModel.batchLimit + 100
            let model = try await open([try madeUpBam("a", (0..<count).map { read("r\($0)", at: 1_000 + $0 / 10) }, in: folder)],
                                       at: "chr1:900-1,400")
            model.realignTool = .bwa
            model.setLibraryReference(fasta, enabled: true)
            model.library.sources = [.fullRead]
            model.batchScope = .view
            model.runLibraryBatch()
            #expect(model.libraryStatus == "Reading the first 2,000 of 2,100 reads")
            try await waitUntil { !model.isRealigningBatch }
            #expect(model.realignments.readCount == BrowserModel.batchLimit)
            #expect(model.libraryStatus.hasSuffix("worth a look. Only the first 2,000 of 2,100 reads went"), "\(model.libraryStatus)")
        }
    }
}
