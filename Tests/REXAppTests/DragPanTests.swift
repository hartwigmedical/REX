import AppKit
import Testing
import GBCore
@testable import REXApp

/// A track 1,000 points wide showing that many bases.
@MainActor
private func track(showing bases: Int) -> (view: NSView, locus: Locus) {
    (NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 100)),
     Locus(contig: "chr1", start: 10_000, end: 10_000 + bases))
}

/// A scroll as a trackpad sends it, in points, or as a wheel does, in lines. Made on
/// the main actor: NSEvents made on two threads at once, as tests run, can crash
/// macOS's event code.
@MainActor
private func scroll(across: Int32, up: Int32 = 0, lines: Bool = false,
                    phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase = .none) -> NSEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: lines ? .line : .pixel, wheelCount: 2,
                        wheel1: up, wheel2: across, wheel3: 0)!
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
    return NSEvent(cgEvent: event)!
}

@MainActor @Test func aDragKeepsUpWithThePointerZoomedInToTheBases() {
    // 8 points a base, dragged 12 points, a base and a half, at a time.
    let (view, locus) = track(showing: 125)
    let pan = DragPan()
    var panned = 0
    pan.onPan = { panned += $0 }
    pan.press(at: NSPoint(x: 200, y: 50))
    for step in 1...40 {
        pan.drag(to: NSPoint(x: 200 + 12 * CGFloat(step), y: 50), locus: locus, in: view)
    }
    // 480 points right is 60 bases back, where dropping the half base at each
    // step left the view 20 behind.
    #expect(panned == -60)
    #expect(!pan.release())
}

@MainActor @Test func aPressThatWandersAPointOrTwoIsStillAClick() {
    // A thousand bases a point, where a point of wobble moved the view.
    let (view, locus) = track(showing: 1_000_000)
    let pan = DragPan()
    var panned = 0
    pan.onPan = { panned += $0 }
    pan.press(at: NSPoint(x: 500, y: 50))
    pan.drag(to: NSPoint(x: 502, y: 51), locus: locus, in: view)
    pan.drag(to: NSPoint(x: 497, y: 50), locus: locus, in: view)
    #expect(panned == 0)
    #expect(pan.release())

    // Past that it pans from the press, so none of the way is lost.
    pan.press(at: NSPoint(x: 500, y: 50))
    pan.drag(to: NSPoint(x: 502, y: 50), locus: locus, in: view)
    pan.drag(to: NSPoint(x: 510, y: 50), locus: locus, in: view)
    #expect(panned == -10_000)
    #expect(!pan.release())
}

@MainActor @Test func aSlowSwipeZoomedInMovesTheView() {
    // 3 points an event at 8 points a base: under half a base each.
    var sideways = SidewaysScroll()
    let shifts = (1...8).map { step in
        sideways.bases(for: scroll(across: 3, phase: step == 1 ? .began : .changed), basesPerPoint: 0.125)
    }
    #expect(shifts.compactMap { $0 }.reduce(0, +) == -3)
}

@MainActor @Test func aWheelTurnedSidewaysMovesALineANotch() {
    // A line is 10 points, a base and a quarter at 8 points a base.
    var sideways = SidewaysScroll()
    let shifts = (1...4).map { _ in sideways.bases(for: scroll(across: 1, lines: true), basesPerPoint: 0.125) }
    #expect(shifts == [-1, -1, -1, -2])
}

@MainActor @Test func aSwipeKeepsTheWayItSetOffIn() {
    var sideways = SidewaysScroll()
    #expect(sideways.bases(for: scroll(across: 8, up: 1, phase: .began), basesPerPoint: 1) == -8)
    // More up than across, but in a swipe that set off sideways, and its coast.
    #expect(sideways.bases(for: scroll(across: 2, up: 5, phase: .changed), basesPerPoint: 1) == -2)
    #expect(sideways.bases(for: scroll(across: 3, up: 4, momentum: .continuous), basesPerPoint: 1) == -3)
    // A swipe that sets off upwards is the view's own, to its end.
    #expect(sideways.bases(for: scroll(across: 1, up: 6, phase: .began), basesPerPoint: 1) == nil)
    #expect(sideways.bases(for: scroll(across: 6, up: 1, phase: .changed), basesPerPoint: 1) == nil)
    // A wheel's turns each go their own way.
    #expect(sideways.bases(for: scroll(across: 0, up: 1, lines: true), basesPerPoint: 1) == nil)
    #expect(sideways.bases(for: scroll(across: 1, lines: true), basesPerPoint: 1) == -10)
}

@MainActor @Test func aSidewaysSwipePansOnEveryTrack() {
    let locus = Locus(contig: "chr1", start: 10_000, end: 10_125)
    let frame = NSRect(x: 0, y: 0, width: 1000, height: 100)
    var panned: [String: Int] = [:]
    func watch(_ name: String) -> (Int) -> Void { { panned[name, default: 0] += $0 } }

    let reads = AlignmentView(frame: frame)
    reads.viewLocus = locus
    reads.onPan = watch("reads")
    let coverage = CoverageView(frame: frame)
    coverage.viewLocus = locus
    coverage.panning.onPan = watch("coverage")
    let sequence = SequenceView(frame: frame)
    sequence.locus = locus
    sequence.panning.onPan = watch("sequence")
    let genes = GeneTrackView(frame: frame)
    genes.locus = locus
    genes.panning.onPan = watch("genes")
    let variants = VariantTrackView(frame: frame)
    variants.locus = locus
    variants.panning.onPan = watch("variants")
    let features = FeatureTrackView(frame: frame)
    features.locus = locus
    features.panning.onPan = watch("features")

    // 16 points right at 8 points a base, where only the reads moved.
    for view in [reads, coverage, sequence, genes, variants, features] as [NSView] {
        view.scrollWheel(with: scroll(across: 16, phase: .began))
    }
    #expect(panned == ["reads": -2, "coverage": -2, "sequence": -2, "genes": -2, "variants": -2, "features": -2])
}
