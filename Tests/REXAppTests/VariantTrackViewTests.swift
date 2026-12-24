import AppKit
@testable import GBCore
import Testing
@testable import REXApp

/// A chromosome's few hundred thousand calls land on a few thousand pixels:
/// only the marks that show are drawn, and a click finds the one on top.
@MainActor @Test func onlyTheMarksThatShowAreDrawn() throws {
    let view = VariantTrackView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    view.locus = Locus(contig: "chr1", start: 0, end: 20_000)
    view.variants = (0..<20_000).map { place in
        Variant(contig: "chr1", start: place, end: place + 1, name: ".", reference: "A", alternate: "C", kind: .snv,
                quality: 30, filter: place == 9_999 ? "low" : "PASS", mate: nil)
    }
    view.cacheDisplay(in: view.bounds, to: try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds)))
    #expect(view.drawn.count < 2_000)
    // The lane the rest share: a mark every half point, each 5 points wide.
    let last = try #require(view.drawn.last)
    #expect(last.index == 19_999)
    #expect(view.variant(at: NSPoint(x: last.rect.midX, y: last.rect.midY))?.start == 19_999)

    // The one clicked is drawn wherever it is, for the ring around it.
    #expect(!view.drawn.contains { $0.index == 5_001 })
    view.selected = view.variants[5_001]
    view.cacheDisplay(in: view.bounds, to: try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds)))
    #expect(view.drawn.contains { $0.index == 5_001 })
}
