import Foundation
import Testing
@testable import GBCore
@testable import REXApp

/// Every place REX shows counts from 0 when Settings says so. Those a file
/// writes, counting from 1, and those of what was picked or realigned went on
/// counting from 1.
@MainActor
@Suite(.serialized)
struct CountFromTests {
    /// What `body` shows counting from 1, then from 0.
    private func shown(_ body: () throws -> [String]) rethrows -> [[String]] {
        defer { Coordinates.base = .one }
        return try [CoordinateBase.one, .zero].map { base in
            Coordinates.base = base
            return try body()
        }
    }

    @Test func aFilesPlaceIsShownAsTheSettingCounts() throws {
        let record = try #require(TarsRun.Record("r\t0\tchr2\t1501\t60\t10M\t*\t0\t0\t*\t*\tXA:Z:chr3,-2001,10M,1;"))
        let end = StructuralVariant.Breakend(contig: "HLA-A*01:01", position: 700, orientation: 1)
        func variant(_ kind: Variant.Kind, _ alternate: String, mate: String? = nil) -> Variant {
            Variant(contig: "chr1", start: 999, end: 1_000, name: ".", reference: "A", alternate: alternate, kind: kind,
                    quality: nil, filter: "PASS", mate: mate)
        }
        let texts = shown {
            [record.place, record.alternatives[0].place, end.place, variant(.breakend, "A[chr8:62102871[", mate: "chr8:62102871").label,
             variant(.breakend, "A[<ctg>[", mate: "<ctg>").label, VariantCard.summary(variant(.snv, "C"))]
        }
        #expect(texts[0] == ["chr2:1,501", "chr3:2,001", "HLA-A*01:01:700", "BND chr8:62,102,871", "BND <ctg>", "A>C chr1:1000 PASS"])
        #expect(texts[1] == ["chr2:1,500", "chr3:2,000", "HLA-A*01:01:699", "BND chr8:62,102,870", "BND <ctg>", "A>C chr1:999 PASS"])
    }

    @Test func aFeaturesPlaceIsShownAsTheSettingCounts() {
        func feature(_ start: Int, _ end: Int, point: Bool) -> FeatureTrack.Feature {
            .init(id: 0, contig: "chr1", start: start, end: end, label: "", isPoint: point)
        }
        let texts = shown { [feature(999, 1_000, point: true).place, feature(999, 2_000, point: false).place] }
        #expect(texts == [["chr1:1,000", "chr1:1,000-2,000"], ["chr1:999", "chr1:999-1,999"]])
    }

    @Test func aSearchReadsAPlaceAsTheTableShowsIt() {
        let event = StructuralVariant(id: "1", kind: .single, start: .init(contig: "chr2", position: 700, orientation: 1), end: nil,
                                      quality: nil, filter: "PASS", homology: "", inserted: "", support: nil)
        #expect(event.matches("chr2:700-700") && !event.matches("chr2:699-699"))
        #expect(event.matches("chr2:699-699", base: .zero) && !event.matches("chr2:700-700", base: .zero))
    }

    /// A read popped out went on counting as it did when it was opened, since
    /// nothing around it is drawn again when the setting changes.
    @Test func aReadInItsOwnWindowFollowsTheSetting() async throws {
        try await withFolder { folder in
            let path = try madeUpBam("a", ["alpha\t0\tchr1\t1000\t60\t50M\t*\t0\t0\t\(String(repeating: "A", count: 50))\t*"], in: folder)
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: path, at: "chr1:900-1,300")?.value
            try await settled(model)
            model.inspect(sourceId: model.sources[0].id, index: 0)
            try await waitUntil { model.selectedRead != nil }
            let window = offScreen(ReadInspector(read: try #require(model.selectedRead), onClose: {}, onPopOut: nil,
                                                 realignment: ReadRealignment(), model: model), width: 380, height: 760)
            @MainActor func says(_ place: String) -> Bool { words(in: window).contains { $0.contains(place) } }
            try await waitUntil { says("chr1:1,000") }
            #expect(says("chr1:1,000"))

            defer { Coordinates.base = .one }
            model.setCoordinateBase(.zero)
            try await waitUntil { says("chr1:999") }
            #expect(says("chr1:999") && !says("chr1:1,000"))
        }
    }

    /// The place of a picked read was the text of it, counting from 1, which
    /// Unmapped Mates read back and a session kept.
    @Test func aPickedReadsPlaceIsShownAsTheSettingCounts() async throws {
        try await withFolder { folder in
            let bases = String(repeating: "A", count: 50)
            let path = try madeUpBam("a", ["pair\t73\tchr1\t1000\t60\t50M\t=\t1000\t0\t\(bases)\t*",
                                           "pair\t133\tchr1\t1000\t0\t*\t=\t1000\t0\t\(bases)\t*"], in: folder)
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: path, at: "chr1:900-1,300")?.value
            try await settled(model)
            model.toggleSelection(sourceId: model.sources[0].id, index: 0)
            try await waitUntil { model.selectedNames.first?.isNaming == false }
            #expect(shown { model.selectedNames.map(\.locus) } == [["chr1:1,000"], ["chr1:999"]])

            Coordinates.base = .zero
            defer { Coordinates.base = .one }
            model.unmappedStack.collect(from: model)
            try await waitUntil { !model.unmappedStack.isLoading }
            #expect(model.unmappedStack.entries.count == 1)

            // Kept counting from 1, whatever is shown, and read back so.
            let saved = model.sessionTab().tab
            #expect(saved.selection.map(\.locus) == ["chr1:1,000"])
            let again = BrowserModel(preferences: Preferences())
            Coordinates.base = .zero
            await again.restore(saved, from: folder.path)
            #expect(again.selectedNames.map(\.places) == [[Locus(contig: "chr1", start: 999, end: 1_000)]])
        }
    }
}
