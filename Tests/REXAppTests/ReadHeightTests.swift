import Foundation
import Testing
@testable import REXApp

@MainActor
@Test func readHeightKeepsOriginalDefaultAndAcceptsNumericSessionValues() throws {
    #expect(ViewSettings().rowHeight.points == 13)
    #expect(Preferences().readHeight == 13)
    #expect(ViewSettings.RowHeight.caseNamed("expanded")?.points == 13)
    #expect(ViewSettings.RowHeight.caseNamed("collapsed")?.points == 8)
    #expect(ViewSettings.RowHeight.caseNamed("19")?.points == 19)
    #expect(ViewSettings.RowHeight.caseNamed("19")?.caseName == "19")
    #expect(ViewSettings.RowHeight.caseNamed("nan") == nil)
    #expect(ViewSettings.RowHeight.caseNamed("100") == nil)
    let model = BrowserModel(preferences: Preferences())
    model.readHeight = 19
    #expect(model.settings.rowHeight.points == 19)
    #expect(model.preferences.readHeight == 19)
    let saved = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(model.preferences))
    #expect(BrowserModel(preferences: saved).readHeight == 19)
}
