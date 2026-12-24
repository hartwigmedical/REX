import CHTSlib
import Foundation
import Testing
@testable import GBCore
@testable import REXApp

/// What REX keeps of a file between readers is of the file as it was opened
/// last: the one at its place can be another by the next time.
@MainActor
@Suite(.serialized)
struct FileOpeningTests {
    /// Reads of varied bases, spread over a stretch, so one BAM's blocks are
    /// not another's.
    private func reads(_ name: String, _ count: Int, from start: Int) -> [String] {
        var seed = NameHash.of(name)
        return (0..<count).map { index in
            let bases = String(decoding: (0..<100).map { _ -> UInt8 in
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Array("ACGT".utf8)[Int(seed >> 62)]
            }, as: UTF8.self)
            return "\(name)\(index)\t0\tchr1\t\(start + index * 1_000 / count)\t60\t100M\t*\t0\t0\t\(bases)\t*"
        }
    }

    private func put(_ bam: String, at name: String, in folder: URL) throws {
        for suffix in ["", ".bai"] {
            let to = folder.appendingPathComponent(name + suffix)
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: bam + suffix), to: to)
        }
    }

    /// A rerun put at the same URL was read by the first file's index until
    /// REX was opened again, giving the wrong reads or none.
    @Test func aRemoteBamReloadedIsReadByItsOwnIndex() async throws {
        try await withFolder { folder in
            let kept = BamReader.remoteIndexCopies
            BamReader.remoteIndexCopies = folder
            defer { BamReader.remoteIndexCopies = kept }
            let served = folder.appendingPathComponent("served")
            try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
            let first = try madeUpBam("first", reads("a", 3_000, from: 1_000), in: folder)
            let second = try madeUpBam("second", reads("b", 9_000, from: 1_000) + reads("c", 3_000, from: 150_000), in: folder)
            let server = try await RangeServer(folder: served)

            try put(first, at: "x.bam", in: served)
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: server.url("x.bam"), at: "chr1:900-2,200")?.value
            try await settled(model)
            #expect(model.sources.first?.window?.count == 3_000)
            let fetched = server.requests.filter { $0 == "x.bam.bai" }.count
            #expect(fetched == 1, "the index crosses the network once for every reader")

            try put(second, at: "x.bam", in: served)
            model.reloadFresh()
            try await settled(model)
            #expect(model.sources.first?.window?.count == 9_000)
            model.jump(to: Locus(contig: "chr1", start: 149_900, end: 151_200))
            try await settled(model)
            #expect(model.sources.first?.window?.count == 3_000)
        }
    }

    /// Reload dropped the idle readers and left one that was out, stuck as it
    /// may be, to go back in and be lent again.
    @Test func aReaderLentOutWhenItsFileIsLetGoIsNotLentAgain() async throws {
        try await withFolder { folder in
            let path = try madeUpBam("a", reads("a", 10, from: 1_000), in: folder)
            let pool = ReaderPool(), key = ReaderPool.Key(path: path)
            for evict in [{ pool.evict(path: path) }, { pool.evictAll() }] {
                let out = try pool.borrow(key)
                evict()
                pool.giveBack(out, for: key)
                let next = try pool.borrow(key)
                #expect(next !== out)
                pool.giveBack(next, for: key)
                #expect(try pool.borrow(key) === next, "one opened since is lent again")
                pool.evictAll()
            }
        }
    }

    /// Drawn zoomed out, a BAM written over and opened again had the depths of
    /// the file before it.
    @Test func depthsAreEstimatedFromTheFileThatIsThere() async throws {
        try await withFolder { folder in
            let path = folder.appendingPathComponent("x.bam").path
            let view = Locus(contig: "chr1", start: 0, end: 200_000)
            let pool = ReaderPool(), key = ReaderPool.Key(path: path)
            func depths() throws -> [Bool] {
                let estimate = try pool.withReader(key) { try DepthEstimate.estimate(reader: $0, over: view) }
                return [1_500, 150_500].map { (estimate?.depth(at: $0) ?? 0) > 1 }
            }
            try put(try madeUpBam("first", reads("a", 3_000, from: 1_000), in: folder), at: "x.bam", in: folder)
            #expect(try depths() == [true, false])
            try put(try madeUpBam("second", reads("c", 3_000, from: 150_000), in: folder), at: "x.bam", in: folder)
            pool.evict(path: path)
            #expect(try depths() == [false, true])
        }
    }

    /// Close Other Tabs kept the closed tabs' files open, their indexes and
    /// blocks with them, until REX quit.
    @Test func closingTheOtherTabsLetsGoOfTheirFiles() async throws {
        try await withFolder { folder in
            let paths = try ["a", "b"].map { try madeUpBam($0, reads($0, 10, from: 1_000), in: folder) }
            let workspace = Workspace()
            workspace.replaceTabs(with: paths.map { _ in BrowserModel(preferences: Preferences()) }, active: 0)
            for (tab, path) in zip(workspace.tabs, paths) {
                await tab.open(path: path, at: "chr1:900-1,300")?.value
                try await settled(tab)
            }
            let shared = ReaderPool.shared
            let keys = workspace.tabs.map { $0.readerKey(for: $0.sources[0]) }
            let before = try keys.map { try shared.borrow($0) }
            for (reader, key) in zip(before, keys) { shared.giveBack(reader, for: key) }
            workspace.closeTabs(except: 0)
            let after = try keys.map { try shared.borrow($0) }
            #expect(after[0] === before[0], "the tab still open keeps its readers")
            #expect(after[1] !== before[1])
        }
    }

    /// An index of a BAM written over while it was read was stamped as the new
    /// file's, so its reads were looked for at the old one's places.
    @Test func aNameIndexIsNotMadeOfABamThatChangesMeanwhile() async throws {
        try await withFolder { folder in
            let path = try madeUpBam("a", reads("a", 200, from: 1_000), in: folder, nameIndex: false)
            let index = path + ".rni"
            #expect(throws: HtsError.self) {
                try NameIndexBuilder(bamPath: path, outputPath: index, progressStep: 100).build { _ in
                    try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: path)
                }
            }
            #expect(!FileManager.default.fileExists(atPath: index) && !FileManager.default.fileExists(atPath: index + ".building"))
            _ = try NameIndexBuilder(bamPath: path, outputPath: index).build()
            #expect(try NameIndexReader(path: index).isCurrent(forBam: path))
        }
    }

    /// Bases a remote reference could not be read for were said to be on their
    /// way for good.
    @Test func aReferenceThatCannotBeReadSaysSo() async throws {
        try await withFolder { folder in
            // Four contigs' worth of bases past what one request reads ahead.
            let length = 3_000_000
            let fasta = ">chr1\n" + String(repeating: "ACGT", count: length / 4) + "\n"
            try fasta.write(to: folder.appendingPathComponent("g.fa"), atomically: true, encoding: .utf8)
            try "chr1\t\(length)\t6\t\(length)\t\(length + 1)\n"
                .write(to: folder.appendingPathComponent("g.fa.fai"), atomically: true, encoding: .utf8)
            let server = try await RangeServer(folder: folder)
            let model = BrowserModel(preferences: Preferences())
            model.loadReference(path: server.url("g.fa"), remember: false)
            try await waitUntil { model.showsTracks || model.referenceName == "g.fa" }
            try await waitUntil { model.referenceBases != nil }
            #expect(model.referenceBases != nil)

            server.refuses = true
            let view = Locus(contig: "chr1", start: 2_000_000, end: 2_000_100)
            model.jump(to: view)
            try await waitUntil { model.unreadReference != nil }
            #expect(model.referenceNote(for: model.renderedLocus).hasPrefix("Could not read the reference's bases."))

            server.refuses = false
            model.reloadFresh()
            try await waitUntil { model.referenceBases != nil }
            #expect(model.referenceBases?.count == model.renderedLocus.length)
        }
    }
}
