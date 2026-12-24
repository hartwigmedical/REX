import Foundation
import Testing
import CHTSlib
@testable import GBCore
@testable import REXApp

/// A BAM written over while it is open keeps the reads it had, and opening
/// it again opens the new file as a track of its own, as IGV loads a file
/// again. Read again, it was read at the old index's offsets in the new
/// bytes, or as a file its window was never built from.
@MainActor
@Suite(.serialized)
struct ChangedOnDiskTests {
    @Test func aBamOpenedAgainUnchangedIsSaidToBeOpen() async throws {
        try await withFolder { folder in
            let bam = try writeBam(in: folder, reads: 40, named: "old")
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: bam, at: "chr1:1-2,000")?.value
            try await settle(model)
            #expect(model.open(path: bam) == nil)
            #expect(model.sources.count == 1)
            #expect(model.status.contains("already open"))
            #expect(model.sources.first?.changedOnDisk == nil)
        }
    }

    @Test func aBamWrittenOverKeepsItsReadsAndOpensAgainAsItsOwnTrack() async throws {
        try await withFolder { folder in
            let bam = try writeBam(in: folder, reads: 40, named: "old")
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: bam, at: "chr1:1-2,000")?.value
            try await settle(model)
            let old = try #require(model.sources.first)
            let had = try #require(old.window?.count)
            #expect(had > 10)

            // Written over in place, as samtools and Java tools write: the
            // same file, new bytes, a new index.
            _ = try writeBam(in: folder, reads: 10, named: "new")
            await model.open(path: bam, at: "chr1:1-2,000")?.value
            try await settle(model)

            #expect(model.sources.count == 2)
            #expect(old.changedOnDisk != nil)
            #expect(old.window?.count == had, "it keeps the reads it had")
            #expect(old.name.hasPrefix("reads.bam, before "))
            #expect(old.summary.contains("changed on disk"))
            let new = try #require(model.sources.last)
            #expect(new !== old)
            #expect(new.changedOnDisk == nil)
            #expect(new.name == "reads.bam")
            #expect(new.window?.count == 10, "the new file's reads")
        }
    }

    @Test func aBamWrittenOverIsNotReadAgainWhenTheViewMoves() async throws {
        try await withFolder { folder in
            let bam = try writeBam(in: folder, reads: 40, named: "old")
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: bam, at: "chr1:1-2,000")?.value
            try await settle(model)
            let old = try #require(model.sources.first)
            let window = try #require(old.window)

            _ = try writeBam(in: folder, reads: 10, named: "new")
            model.jump(toPosition: 7_000, contig: "chr1")
            try await settle(model)

            #expect(old.changedOnDisk != nil)
            #expect(old.window?.locus == window.locus && old.window?.count == window.count, "nothing was read into it")
            #expect(!old.isLoading)
            #expect(old.summary.hasPrefix("changed on disk ") && old.summary.hasSuffix("; \(window.count) reads kept"))
            let problem = try #require(model.diagnostics.problems.first)
            #expect(problem.what == "reads.bam changed on disk" && problem.severity == .warning)
        }
    }

    /// A read's search across the BAMs reads the new file and leaves the old:
    /// one reader refused gave up the search in every BAM.
    @Test func aReadIsStillFoundInTheNewFileBesideTheOld() async throws {
        try await withFolder { folder in
            let bam = try writeBam(in: folder, reads: 40, named: "old")
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: bam, at: "chr1:1-2,000")?.value
            try await settle(model)
            _ = try writeBam(in: folder, reads: 10, named: "new")
            await model.open(path: bam, at: "chr1:1-2,000")?.value
            try await settle(model)

            model.buildTrace(forReadNamed: "new3")
            let deadline = Date().addingTimeInterval(10)
            while !model.traceIsFull, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            let trace = try #require(model.trace)
            #expect(trace.entries.map(\.source) == [model.sources[1].id])
            #expect(trace.unreadSources.isEmpty, "the old one's part is what was in view, not a failure")
        }
    }

    /// The one place every read of a source borrows its reader lends none
    /// for a file changed since its source's stamp, of the old file or the
    /// new, and one stamped afresh reads the new file.
    @Test func aStampedReaderIsLentOnlyWhileItsFileIsUnchanged() async throws {
        try await withFolder { folder in
            let bam = try writeBam(in: folder, reads: 40, named: "old")
            let pool = ReaderPool()
            let key = ReaderPool.Key(path: bam, stamp: FileStamp.of(path: bam, indexPath: nil))
            pool.giveBack(try pool.borrow(key), for: key)

            _ = try writeBam(in: folder, reads: 10, named: "new")
            #expect(throws: HtsError.self) { try pool.borrow(key) }
            let fresh = ReaderPool.Key(path: bam, stamp: FileStamp.of(path: bam, indexPath: nil))
            #expect(fresh != key)
            pool.giveBack(try pool.borrow(fresh), for: fresh)
            #expect(FileStamp.of(path: "gs://bucket/reads.bam", indexPath: nil) == nil, "remote files go unstamped")
        }
    }

    @Test func aShortChromosomeKeepsTheSavedGenomeAndExplainsTheMismatch() async throws {
        try await withFolder { folder in
            let bam = try writeBam(in: folder, reads: 40, named: "pair")
            func fasta(_ name: String, length: Int) throws -> String {
                let path = folder.appendingPathComponent(name).path
                try (">chr1\n" + String(repeating: "A", count: length) + "\n")
                    .write(toFile: path, atomically: true, encoding: .utf8)
                try "chr1\t\(length)\t6\t\(length)\t\(length + 1)\n"
                    .write(toFile: path + ".fai", atomically: true, encoding: .utf8)
                return path
            }
            let local = try fasta("local.fa", length: 5000)
            var preferences = Preferences()
            preferences.rememberReference(local, build: nil)
            let model = BrowserModel(preferences: preferences)
            await model.open(path: bam, at: "chr1:207-410")?.value
            try await settle(model)
            // Tests find no gene cache, and its warning can reach the banner
            // after this one under load, so this one is found by name.
            let mismatch = "Reference genome mismatch"
            let warning = try #require(model.diagnostics.problems.first(where: { $0.what == mismatch }))
            #expect(warning.detail.contains("chr1") && warning.detail.contains("local.fa"))
            #expect(model.preferences.referencePath == local)
            #expect(model.reference == nil && model.referenceBases == nil)
            let matching = try fasta("matching.fa", length: 10000)
            model.loadReference(path: matching)
            #expect(model.diagnostics.banner?.what != mismatch)
            #expect(model.referencePathInUse == matching)
        }
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    /// Waits for every read under way to land.
    private func settle(_ model: BrowserModel) async throws {
        try await Task.sleep(for: .milliseconds(350))
        let deadline = Date().addingTimeInterval(10)
        while model.sources.isEmpty || model.sources.contains(where: \.isLoading) || model.isLoading
                || !model.opening.isEmpty,
              Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// reads.bam in the folder, written over when there already: `reads`
    /// synthetic 50 bp reads 100 bp apart from chr1:1, named from `named`,
    /// indexed, with its read name index beside it, so opening it builds
    /// none in REX's own folder.
    private func writeBam(in folder: URL, reads: Int, named prefix: String) throws -> String {
        let sam = folder.appendingPathComponent("reads.sam")
        let bam = folder.appendingPathComponent("reads.bam").path
        let lines = (0..<reads).map { index in
            "\(prefix)\(index)\t0\tchr1\t\(1 + index * 100)\t60\t50M\t*\t0\t0\t" + String(repeating: "A", count: 50) + "\t*"
        }
        try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:10000\n" + lines.joined(separator: "\n") + "\n")
            .write(to: sam, atomically: true, encoding: .utf8)
        let input = try #require(hts_open(sam.path, "r"))
        defer { hts_close(input) }
        let header = try #require(sam_hdr_read(input))
        defer { sam_hdr_destroy(header) }
        let record = try #require(bam_init1())
        defer { bam_destroy1(record) }
        let output = try #require(hts_open(bam, "wb"))
        #expect(sam_hdr_write(output, header) >= 0)
        while sam_read1(input, header, record) >= 0 { #expect(sam_write1(output, header, record) >= 0) }
        #expect(hts_close(output) == 0)
        #expect(sam_index_build(bam, 0) == 0)
        _ = try NameIndexBuilder(bamPath: bam, outputPath: bam + ".rni").build()
        return bam
    }
}
