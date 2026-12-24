import AppKit
import Foundation
import Testing
@testable import GBCore
@testable import REXApp

/// Which read, and which BAM's, a click, a menu, a search by name and a list
/// of BAMs are of.
@MainActor
@Suite(.serialized)
struct ReadIdentityTests {
    private let bases = String(repeating: "A", count: 50)

    private func read(_ name: String, at position: Int, flag: Int = 0, cigar: String = "50M") -> String {
        "\(name)\t\(flag)\tchr1\t\(position)\t60\t\(cigar)\t*\t0\t0\t\(bases)\t*"
    }

    private func open(_ paths: String..., at view: String = "chr1:900-1,300") async throws -> BrowserModel {
        let model = BrowserModel(preferences: Preferences())
        for path in paths {
            await model.open(path: path, at: view)?.value
            try await settled(model)
        }
        return model
    }

    /// Two runs of one sample have one file name in two folders. The Read
    /// pane listed neither as the other.
    @Test func bamsOfOneNameAreToldApart() async throws {
        try await withFolder { folder in
            let paths = try ["old", "new"].map { run in
                let made = folder.appendingPathComponent(run)
                try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
                return try madeUpBam("tumor", [read("alpha", at: run == "old" ? 1_000 : 1_003)], in: made)
            }
            let model = try await open(paths[0], paths[1])
            #expect(model.sources.map(model.shownName) == ["old/tumor.bam", "new/tumor.bam"])

            model.inspect(sourceId: model.sources[0].id, index: 0)
            try await waitUntil { model.selectedRead != nil && model.traceIsFull }
            let trace = try #require(model.trace)
            #expect(trace.entries(from: model.sources[0].id).map(\.position) == [999])
            #expect(trace.entries(from: model.sources[1].id).map(\.position) == [1_002])

            model.close(sourceId: model.sources[1].id)
            #expect(model.sources.map(model.shownName) == ["tumor.bam"], "alone, its file's name is enough")
        }
    }

    /// One BAM that cannot be read gave up the search in every BAM.
    @Test func aBamThatCannotBeReadLeavesTheOthersTraced() async throws {
        try await withFolder { folder in
            let model = try await open(try madeUpBam("a", [read("alpha", at: 1_000)], in: folder),
                                       try madeUpBam("b", [read("alpha", at: 1_003)], in: folder))
            // Gone from disk since: no change its stamp would show as one.
            ReaderPool.shared.evictAll()
            let gone = URL(fileURLWithPath: model.sources[0].path)
            try FileManager.default.removeItem(at: gone)
            model.buildTrace(forReadNamed: "alpha")
            try await waitUntil { model.traceIsFull }
            let trace = try #require(model.trace)
            #expect(trace.entries(from: model.sources[1].id).map(\.position) == [1_002])
            #expect(trace.entries(from: model.sources[0].id).map(\.position) == [999], "as it was loaded")
            #expect(trace.unreadSources.keys.map { $0 } == [model.sources[0].id])
        }
    }

    /// A click on a read whose record could not be read again emptied the
    /// Read pane and said nothing.
    @Test func aClickThatCannotReadItsReadSaysWhy() async throws {
        try await withFolder { folder in
            let model = try await open(try madeUpBam("a", [read("alpha", at: 1_000)], in: folder))
            @MainActor func said(_ what: String) -> Bool { model.diagnostics.problems.contains { $0.what == what } }
            ReaderPool.shared.evictAll()
            let bam = URL(fileURLWithPath: model.sources[0].path), aside = folder.appendingPathComponent("aside")
            try FileManager.default.moveItem(at: bam, to: aside)
            model.inspect(sourceId: model.sources[0].id, index: 0)
            try await waitUntil { said("Could not open that read") }
            #expect(said("Could not open that read") && model.selectedRead == nil)

            try FileManager.default.moveItem(at: aside, to: bam)
            model.inspect(sourceId: model.sources[0].id, index: 0)
            try await waitUntil { model.selectedRead != nil }
            #expect(model.selectedRead?.name == "alpha", "another click reads it")
        }
    }

    /// The first BAM's name index alone was looked in.
    @Test func aNameIsFoundInAnyBamOpen() async throws {
        try await withFolder { folder in
            let model = try await open(try madeUpBam("a", [read("alpha", at: 1_000)], in: folder),
                                       try madeUpBam("b", [read("near", at: 1_000), read("beta", at: 150_000)], in: folder))
            model.focus(onReadNamed: "beta", at: nil)
            #expect(model.status == "Pinned beta, 1 alignment")
            #expect(model.locus.start < 149_999 && 149_999 < model.locus.end)
            #expect(model.isPinned("beta"))
            try await settled(model)

            model.focus(onReadNamed: "nosuchread", at: nil)
            #expect(model.status == "No read named nosuchread in these BAMs")
            #expect(model.isPinned("beta"), "a miss leaves the pin as it was")
        }
    }

    /// The name index has aligned reads alone, so one that is in the BAM
    /// unaligned was said not to be.
    @Test func aReadThatDidNotAlignIsSaidToBeThere() async throws {
        try await withFolder { folder in
            let model = try await open(try madeUpBam("a", [
                read("alpha", at: 1_000), "lost\t77\t*\t0\t0\t*\t*\t0\t0\t\(bases)\t*", "lost\t141\t*\t0\t0\t*\t*\t0\t0\t\(bases)\t*",
            ], in: folder))
            model.focus(onReadNamed: "lost", at: nil)
            try await waitUntil { model.status.hasSuffix("no place to show") }
            #expect(model.status == "lost is in a.bam but did not align, so it has no place to show")
            #expect(!model.isPinned("lost") && model.settings.highlighted.isEmpty)
        }
    }

    /// A click on the second of two opened the first's record.
    @Test func aClickOpensItsOwnAlignmentOfTwoThatStartTogether() async throws {
        try await withFolder { folder in
            let cigars = ["25M100N25M", "25M200N25M"]
            let model = try await open(try madeUpBam("a", cigars.map { read("twice", at: 1_000, flag: 256, cigar: $0) }, in: folder))
            let source = model.sources[0]
            var opened: [String] = []
            for index in 0..<2 {
                model.selectedRead = nil
                model.inspect(sourceId: source.id, index: index)
                try await waitUntil { model.selectedRead != nil }
                opened.append(model.selectedRead?.cigar ?? "none")
            }
            #expect(opened.sorted() == cigars)

            model.toggleSelection(sourceId: source.id, index: 0)
            let window = try #require(source.window)
            #expect(model.settings.picks(0, of: window) && !model.settings.picks(1, of: window), "one picked, not both")
        }
    }

    /// Switched to records one by one, a read with none in view is let go,
    /// which the panel said nothing of.
    @Test func switchingWhatIsPickedSaysWhatIsLetGo() async throws {
        try await withFolder { folder in
            let model = try await open(try madeUpBam("a", [read("one", at: 1_000), read("two", at: 150_000)], in: folder))
            model.setSelectionGrabsMates(true)
            model.toggleSelection(sourceId: model.sources[0].id, index: 0)
            model.jump(toPosition: 150_010, contig: "chr1")
            try await settled(model)
            model.toggleSelection(sourceId: model.sources[0].id, index: 0)
            try await waitUntil { !model.selectedNames.contains(where: \.isNaming) }
            #expect(model.selectedNames.map(\.name) == ["one", "two"])
            model.setSelectionGrabsMates(false)
            #expect(model.selectedNames.map(\.name) == ["two"])
            #expect(model.status == "1 selected, 1 read not in view let go")
        }
    }

    /// Kept with no verdict of its own, the choice hid every read in the tab.
    @Test func aNewTabShowsEveryRealignment() {
        let workspace = Workspace()
        workspace.replaceTabs(with: [BrowserModel(preferences: Preferences())], active: 0)
        workspace.tabs[0].settings.onlyInterestingRealignments = true
        workspace.tabs[0].settings.realignmentVerdicts = [1: .nearby]
        workspace.addTab(duplicating: workspace.tabs[0])
        #expect(!workspace.tabs[1].settings.onlyInterestingRealignments)
        #expect(workspace.tabs[1].settings.realignmentVerdicts.isEmpty)
        #expect(workspace.tabs[0].settings.onlyInterestingRealignments, "the first keeps its own")
    }

    /// The reads can land anew while the menu is open, which numbers them
    /// again: Show in Read Pane then opened another read.
    @Test func aMenuKeepsTheReadItWasOpenedOn() async throws {
        try await withFolder { folder in
            let model = try await open(try madeUpBam("a", [read("alpha", at: 1_000), read("early", at: 700), read("far", at: 150_000)]
                .sorted { Int($0.split(separator: "\t")[3])! < Int($1.split(separator: "\t")[3])! }, in: folder),
                                       at: "chr1:990-1,100")
            let source = model.sources[0]
            _ = NSApplication.shared
            let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 300), styleMask: [.titled],
                                  backing: .buffered, defer: true)
            holder.isReleasedWhenClosed = false
            let view = AlignmentView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
            holder.contentView = view
            @MainActor func show() {
                view.settings = model.settings
                view.viewLocus = model.renderedLocus
                view.window_ = source.window
            }
            show()
            var chosen: [Int] = []
            view.onInspect = { index, _ in chosen.append(index) }
            let point = try #require(view.tourPoint(forRead: NameHash.of("alpha")))
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: holder.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let item = try #require(view.menu(for: event)?.items.first { $0.title == "Show in Read Pane" })
            @MainActor func choose() { _ = (item.target as? NSObject)?.perform(item.action, with: item) }

            choose()
            let window = try #require(source.window)
            #expect(chosen.map { window.nameHash[$0] } == [NameHash.of("alpha")])

            // Read again from further left, alpha has another number.
            model.jump(to: Locus(contig: "chr1", start: 600, end: 1_400))
            try await settled(model)
            show()
            choose()
            let wider = try #require(source.window)
            #expect(wider.serial != window.serial)
            #expect(chosen.dropFirst().map { wider.nameHash[$0] } == [NameHash.of("alpha")])

            // Out of the reads drawn, it opens no other in its place.
            model.jump(to: Locus(contig: "chr1", start: 149_900, end: 150_300))
            try await settled(model)
            show()
            choose()
            #expect(chosen.count == 2)
        }
    }
}
