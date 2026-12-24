import Foundation
import Testing
import CHTSlib
@testable import GBCore
@testable import REXApp

/// A zoom out past what is read shows what is read at once, at the new
/// scale, and reads the rest: for a pinch or the wheel once it rests. Read at
/// every step, each step's read ran to its end beside the next, and the
/// testers found zooming out the slowest thing REX does.
@MainActor
@Suite(.serialized)
struct ZoomReadTests {
    @Test func aPinchPastWhatIsReadShowsItAtOnceAndReadsOnceItRests() async throws {
        try await withModel { model, source in
            let held = try #require(source.window?.locus)
            var view = model.locus
            for _ in 0..<12 {
                view = view.zoomed(by: 1.3, around: view.centre)
                model.zoom(to: view, gesture: true)
                #expect(model.renderedLocus == model.locus, "each step shows at once")
                #expect(!source.isLoading, "nothing is read while the pinch goes on")
            }
            #expect(!held.contains(model.locus))
            // Not for a set time: on a busy Mac the rest itself comes late.
            try await waitUntil { source.window?.locus.contains(model.locus) == true }
            #expect(source.window?.locus.contains(model.locus) == true)
            #expect(model.renderedLocus == model.locus)
        }
    }

    /// A trackpad says when its fingers lift: read then, not after a rest.
    @Test func aPinchReadsTheViewItEndsOnAsItsFingersLift() async throws {
        try await withModel { model, source in
            var view = model.locus
            for _ in 0..<12 {
                view = view.zoomed(by: 1.3, around: view.centre)
                model.zoom(to: view, gesture: true)
            }
            #expect(!source.isLoading)
            model.zoomEnded(side: .left)
            #expect(source.isLoading, "read at once")
            try await settle(model)
            #expect(source.window?.locus.contains(model.locus) == true)
        }
    }

    @Test func aButtonZoomPastWhatIsReadShowsItAtOnceAndReadsStraightAway() async throws {
        try await withModel { model, source in
            model.zoom(by: 32)
            #expect(source.isLoading)
            #expect(model.renderedLocus == model.locus)
            try await settle(model)
            #expect(source.window?.locus.contains(model.locus) == true)
        }
    }

    @Test func stoppingAReadGoesBackToTheLastViewShownWhole() async throws {
        try await withModel { model, source in
            let whole = model.locus
            model.zoom(by: 32)
            #expect(source.isLoading)
            model.stopReading(side: .left)
            #expect(!source.isLoading)
            #expect(model.locus == whole)
            #expect(model.renderedLocus == whole)
            // What lands of the read stopped is dropped.
            try await settle(model)
            #expect(model.locus == whole)
        }
    }

    /// Zoomed out past what reads show at and back in, the reads read
    /// before come back at once: read again, a 20,000x BAM's took 40 s.
    @Test func zoomingBackInShowsTheReadsKeptWithoutReadingThemAgain() async throws {
        try await withModel { model, source in
            let view = model.locus
            let read = try #require(source.window?.locus)
            model.zoom(to: view.zoomed(by: 400))
            #expect(model.locus.length > BrowserModel.readSpanLimit)
            #expect(source.window == nil, "too wide for reads")
            model.zoom(to: view)
            #expect(!source.isLoading, "nothing read again")
            #expect(source.window?.locus == read)
            #expect(model.renderedLocus == view)
        }
    }

    /// A pinch back in brings them back too, once its fingers lift.
    @Test func aPinchBackInShowsTheReadsKept() async throws {
        try await withModel { model, source in
            let view = model.locus
            model.zoom(to: view.zoomed(by: 400), gesture: true)
            model.zoomEnded(side: .left)
            model.zoom(to: view, gesture: true)
            model.zoomEnded(side: .left)
            #expect(!source.isLoading)
            #expect(source.window?.locus.contains(view) == true)
        }
    }

    /// A rule, the focus or pairs changed while zoomed out changes what a
    /// window holds, so the reads kept are read again.
    @Test func aChangeWhileZoomedOutReadsAgain() async throws {
        try await withModel { model, source in
            let view = model.locus
            model.zoom(to: view.zoomed(by: 400))
            model.reloadBoth()
            model.zoom(to: view)
            #expect(source.isLoading)
        }
    }

    /// The window on screen while such a change is read is the one before
    /// it, and is not kept.
    @Test func aChangeStillBeingReadIsNotKeptFromBefore() async throws {
        try await withModel { model, source in
            let view = model.locus
            model.reloadBoth()
            model.zoom(to: view.zoomed(by: 400))
            model.zoom(to: view)
            #expect(source.isLoading)
        }
    }

    /// The right half of a split keeps its reads as the left does.
    @Test func theRightHalfKeepsItsReadsToo() async throws {
        try await withModel { model, source in
            let view = Locus(contig: "chr1", start: 100_000, end: 101_000)
            model.openCompare(view)
            let deadline = Date().addingTimeInterval(10)
            while model.isCompareLoading, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            let read = try #require(source.compareWindow?.locus)
            model.zoomCompare(to: view.zoomed(by: 400))
            #expect(source.compareWindow == nil)
            model.zoomCompare(to: view)
            #expect(!model.isCompareLoading)
            #expect(source.compareWindow?.locus == read)
        }
    }

    /// A model with a BAM of reads every 100 bp across 400 kb open at 1 kb,
    /// read. Its name index is built beside it, in the test's own folder,
    /// so opening it builds none in REX's folder: setting that folder here
    /// moved it under a test elsewhere that watches it.
    private func withModel(_ body: (BrowserModel, BamSource) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bam = try writeBam(in: folder, length: 400_000, every: 100)
        _ = try NameIndexBuilder(bamPath: bam, outputPath: bam + ".rni").build()
        let model = BrowserModel(preferences: Preferences())
        await model.open(path: bam, at: "chr1:200,001-201,000")?.value
        try await settle(model)
        let source = try #require(model.sources.first)
        #expect(source.window != nil)
        try await body(model, source)
    }

    /// Waits out a pinch's rest, then for every read under way to land.
    private func settle(_ model: BrowserModel) async throws {
        try await Task.sleep(for: .milliseconds(350))
        let deadline = Date().addingTimeInterval(10)
        while model.sources.isEmpty || model.sources.contains(where: \.isLoading) || model.isLoading,
              Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func writeBam(in folder: URL, length: Int, every gap: Int) throws -> String {
        let sam = folder.appendingPathComponent("reads.sam")
        let bam = folder.appendingPathComponent("reads.bam").path
        let reads = stride(from: 1, to: length - 100, by: gap).map { position in
            "r\(position)\t0\tchr1\t\(position)\t60\t50M\t*\t0\t0\t" + String(repeating: "A", count: 50) + "\t*"
        }
        try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:\(length)\n" + reads.joined(separator: "\n") + "\n")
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
        return bam
    }
}
