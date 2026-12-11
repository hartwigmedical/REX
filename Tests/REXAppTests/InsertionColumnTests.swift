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
