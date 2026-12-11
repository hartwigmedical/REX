import Testing
import GBCore
@testable import REXApp

/// A pinch keeps the base under the fingers where it is: each step is worked
/// out from where the gesture began, where rounding every step down slid the
/// view off the pointer a base at a time.
@Test func aPinchKeepsTheBaseUnderTheFingersWhereItIs() {
    let start = Locus(contig: "chr1", start: 1_000_000, end: 1_002_000)
    let fraction = 0.3
    let anchor = Double(start.start) + fraction * Double(start.length) + 0.4
    var gesture = ZoomGesture(locus: start, anchor: anchor, fraction: fraction)
    var drift = 0.0
    var view = start
    for factor in Array(repeating: 0.97, count: 100) + Array(repeating: 1 / 0.97, count: 100) {
        let step = gesture.step(by: factor)
        view = step.locus
        // Started part way into its first base, the view puts the anchor
        // exactly under the fingers: rounded to a whole base it shook.
        drift = max(drift, abs(Double(view.start) + step.shift + fraction * Double(view.length) - anchor))
        #expect(step.shift >= 0 && step.shift < 1)
    }
    #expect(drift < 1e-6)
    #expect(view.length >= 40)
    // Back where it began, give or take a base of rounding.
    #expect(abs(view.length - start.length) <= 1 && abs(view.start - start.start) <= 1)
}

/// Near the narrowest view a slow pinch still zooms, where each small step
/// rounded back to the width it had.
@Test func aSlowPinchAtTheNarrowestStillZoomsOut() {
    var gesture = ZoomGesture(locus: Locus(contig: "chr1", start: 0, end: 41), anchor: 20.5, fraction: 0.5)
    for _ in 0..<5 { _ = gesture.step(by: 0.99) }
    var view = Locus(contig: "chr1", start: 0, end: 40)
    for _ in 0..<20 { view = gesture.step(by: 1.01).locus }
    #expect(view.length > 41)
}
