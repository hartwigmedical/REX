import Testing
import GBCore
@testable import REXApp

private let locus = Locus(contig: "chr1", start: 100, end: 110)

@Test func aScaleWithNoColumnsPlacesBasesEvenly() {
    let scale = Scale(locus: locus, width: 100)
    #expect(scale.x(104) == 40)
    #expect(scale.right(104) == 50)
    #expect(scale.position(45) == 104)
    #expect(scale.column(at: 45) == nil)
}

@Test func aColumnWidensTheScaleBeforeItsBase() {
    let scale = Scale(locus: locus, width: 130, columns: [InsertionColumn(position: 105, width: 3)])
    #expect(scale.x(104) == 40)
    #expect(scale.right(104) == 50)
    #expect(scale.x(105) == 80)
    #expect(scale.right(109) == 130)
    #expect(scale.column(at: 60) == InsertionColumn(position: 105, width: 3))
    #expect(scale.column(at: 85) == nil)
    #expect(scale.position(45) == 104)
    #expect(scale.position(60) == 105)
    #expect(scale.position(85) == 105)
    #expect(scale.position(95) == 106)
    #expect(scale.edge(nearest: 61) == 105)
}

@Test func aColumnOutsideTheViewOrAtItsEdgesIsLeftOut() {
    let scale = Scale(locus: locus, width: 100, columns: [InsertionColumn(position: 100, width: 2),
                                                          InsertionColumn(position: 120, width: 2)])
    #expect(scale.columns.isEmpty)
    #expect(scale.x(104) == 40)
}

@Test func insertionEdgesAndPositionsAgreeAtFractionalScales() {
    let view = Locus(contig: "1", start: 100, end: 1100)
    let columns = stride(from: 101, to: 1100, by: 3).map { InsertionColumn(position: $0, width: $0 % 7 + 1) }
    let scale = Scale(locus: view, width: 813, columns: columns.reversed(), shift: 0.375)
    for column in columns {
        let start = scale.right(column.position - 1)
        let end = scale.x(column.position)
        #expect(scale.column(at: start) == column)
        #expect(scale.column(at: end) == nil)
        #expect(scale.column(at: end.nextDown) == column)
        #expect(scale.column(at: start.nextDown) == nil)
        #expect(scale.exactPosition((start + end) / 2) == Double(column.position))
    }
    for base in view.start..<view.end {
        #expect(scale.position((scale.x(base) + scale.right(base)) / 2) == base)
    }
}
