import CoreGraphics
import Testing
import GBCore
@testable import REXApp

/// A junction with an end past the view's edge rises from the end in view to
/// the edge it leaves by, its count kept there with an arrow; one across the
/// whole view is left to the list; every arc and count stays on the plot.
@Test func sashimiJunctionsLeavingTheViewStayOnThePlot() throws {
    let view = Locus(contig: "chr1", start: 1000, end: 2000)
    var depth = [Int32](repeating: 0, count: 360)
    for index in 120..<240 { depth[index] = 40 }
    func junction(_ start: Int, _ end: Int, _ reads: Int) -> (junction: AlignmentWindow.Junction, reads: Int) {
        (AlignmentWindow.Junction(start: start, end: end, forward: reads), reads)
    }
    let junctions = [junction(1400, 1600, 5), junction(100, 1300, 35), junction(1400, 2600, 29), junction(0, 5000, 1)]
    let shapes = SashimiGeometry.shapes(view: view, depth: depth, junctions: junctions, width: 400, height: 132) { text in
        CGSize(width: CGFloat(text.count) * 6, height: 11)
    }

    #expect(shapes.count == 3)
    let labels = shapes.compactMap(\.label)
    #expect(labels.count == 3)
    let leavingLeft = try #require(shapes.first { $0.label?.text == "\u{2039} 35" })
    #expect(leavingLeft.to.x == 0)
    let leavingRight = try #require(shapes.first { $0.label?.text == "29 \u{203A}" })
    #expect(leavingRight.to.x == 400)
    let inside = try #require(labels.first { $0.text == "5" })
    #expect(inside.at.x > 160 && inside.at.x < 240)
    for label in labels {
        #expect(label.backing.minX >= 0 && label.backing.maxX <= 400)
    }
    for shape in shapes {
        let highest = (0...100).map { step -> CGFloat in
            let t = CGFloat(step) / 100
            return (1 - t) * (1 - t) * shape.from.y + 2 * (1 - t) * t * shape.control.y + t * t * shape.to.y
        }.min() ?? 0
        #expect(highest >= 0)
    }
}
