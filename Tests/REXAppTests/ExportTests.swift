import Foundation
import Testing
@testable import GBCore
@testable import REXApp

private let bases = String(repeating: "A", count: 50)

/// Six reads, three with NM 5, three supplementaries, two secondaries and a
/// pair whose mate did not map, all on chr1 about 1,000.
private let records = (0..<6).map { "p\($0)\t0\tchr1\t\(1000 + $0 * 10)\t60\t50M\t*\t0\t0\t\(bases)\t*\tNM:i:\($0 < 3 ? 5 : 0)" }
    + (0..<3).map { "s\($0)\t2048\tchr1\t\(1100 + $0 * 10)\t60\t20H50M\t*\t0\t0\t\(bases)\t*" }
    + (0..<2).map { "x\($0)\t256\tchr1\t\(1150 + $0 * 10)\t0\t50M\t*\t0\t0\t\(bases)\t*" }
    + ["half\t73\tchr1\t1200\t60\t50M\t=\t1200\t0\t\(bases)\t*", "half\t133\tchr1\t1200\t0\t*\t=\t1200\t0\t\(bases)\t*"]

@MainActor
@Suite(.serialized)
struct ExportTests {
    /// Everything in view is written as Filter shows it, whichever of its
    /// settings hides the rest: a file held 11 reads where the view said 3.
    @Test func everythingInViewIsExportedAsFilterShowsIt() async throws {
        try await withFolder { folder in
            let path = try madeUpBam("reads", records, in: folder)
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: path, at: "chr1:900-1,400")?.value
            @MainActor func exportHoldsTheView(_ shown: Int, _ change: () -> Void) async throws {
                model.resetFilter()
                change()
                try await settled(model)
                let window = try #require(model.sources.first?.window)
                #expect(window.count(overlapping: model.renderedLocus) == shown)
                var written = 0
                _ = try Exporter.gather(reader: BamReader(path: path), index: nil, selection: model.exportSelection) { _ in written += 1 }
                #expect(written == shown)
                #expect(model.scopeSentence(.view, of: model.exportSource).hasPrefix("\(shown) read"))
            }
            try await exportHoldsTheView(12) {}
            try await exportHoldsTheView(13) { model.showUnmapped = true }
            try await exportHoldsTheView(3) { model.rules.filter.onlyExpression = "[NM] > 3" }
            try await exportHoldsTheView(9) { model.setChoice(.hide, for: .supplementary) }
            try await exportHoldsTheView(2) { model.setChoice(.only, for: .secondary) }
            try await exportHoldsTheView(10) { model.rules.filter.minimumMappingQuality = 20 }

            // A read pinned by name shows, and so is written, whatever hides it.
            try await exportHoldsTheView(4) {
                model.settings.highlighted = [NameHash.of("p5")]
                model.rules.filter.onlyExpression = "[NM] > 3"
            }
            #expect(model.exportSamtools.command?.contains("-e '[NM] > 3'") == true)
            #expect(model.exportSamtools.notes.contains { $0.contains("pinned") })
        }
    }

    /// A yes to replacing a file was enough to lose a BAM open in another tab:
    /// an export was held to its own tab's alone.
    @Test func aBamOpenInAnotherTabIsNotWrittenOver() async throws {
        try await withFolder { folder in
            defer { UserDefaults.standard.removeObject(forKey: "ExportFolder") }
            let workspace = Workspace()
            workspace.addTab(duplicating: nil)
            let (one, other) = (workspace.tabs[0], workspace.tabs[1])
            let theirs = try madeUpBam("theirs", records, in: folder)
            await one.open(path: try madeUpBam("mine", records, in: folder), at: "chr1:900-1,400")?.value
            await other.open(path: theirs, at: "chr1:900-1,400")?.value
            try await settled(one)
            let before = try [theirs, theirs + ".bai"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) }

            one.exportFolder = folder.path
            one.exportScope = .view
            for (name, export) in [("theirs", one.exportBam), ("theirs.bam", one.exportBam)] {
                one.exportName = name
                Workspace.shared = workspace
                export()
                Workspace.shared = nil
                try await waitUntil { !one.isWorking }
                #expect(one.exportStatus.hasPrefix("Export failed"))
            }
            #expect(one.diagnostics.problems.first?.detail.contains("never writes over") == true)
            #expect(try [theirs, theirs + ".bai"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) } == before)
        }
    }

    /// The names the samtools line looks for are written beside an export that
    /// was written, and none beside one stopped, which said nothing was.
    @Test func aStoppedExportWritesNothing() async throws {
        try await withFolder { folder in
            let path = try madeUpBam("reads", records, in: folder)
            let output = folder.appendingPathComponent("my exports")
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            defer { UserDefaults.standard.removeObject(forKey: "ExportFolder") }
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: path, at: "chr1:900-1,400")?.value
            try await settled(model)
            model.exportFolder = output.path
            model.exportScope = .names
            model.exportPastedNames = "p0 p1"
            model.exportName = "two"

            model.exportBam()
            model.stopExport()
            try await waitUntil { !model.isWorking }
            #expect(model.exportStatus == "Stopped. Nothing was written.")
            #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)

            model.exportBam()
            try await waitUntil { !model.isWorking }
            #expect(model.exportStatus == "Wrote 2 records")
            #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
                    == ["two.bam", "two.bam.bai", "two.readnames.txt"])
            #expect(model.exportSamtools.command?.contains("-N '\(output.path)/two.readnames.txt'") == true)
        }
    }

    /// Records picked one by one go without their mates, which samtools
    /// cannot ask for by name, so no line is shown that writes others.
    @Test func recordsPickedOneByOneHaveNoSamtoolsLine() async throws {
        try await withFolder { folder in
            let path = try madeUpBam("reads", records, in: folder)
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: path, at: "chr1:900-1,400")?.value
            try await settled(model)
            model.exportScope = .selection
            model.setSelectionGrabsMates(false)
            #expect(model.exportSamtools.command == nil)
            #expect(model.exportSamtools.notes.count == 1)
        }
    }
}
