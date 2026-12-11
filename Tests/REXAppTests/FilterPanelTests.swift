import Testing
@testable import REXApp

/// Where says why it hides nothing: an expression it cannot read, or one
/// naming a word that is not a field, a tag or a function, as a mistyped tlen.
@MainActor
@Test func whereSaysWhyItHidesNothing() {
    #expect(FilterPanel.problem(withExpression: "") == nil)
    #expect(FilterPanel.problem(withExpression: "clip > 0 || has(SA) || !proper") == nil)
    #expect(FilterPanel.problem(withExpression: "clip >")?.hasPrefix("Hides nothing: ") == true)
    #expect(FilterPanel.problem(withExpression: "tlen < 300 && exists([SA])") == nil)
    #expect(FilterPanel.problem(withExpression: "tln < 300")
            == "Hides nothing: tln is not a field, a tag or a function")
    #expect(FilterPanel.problem(withExpression: "tln < 300 && qln > 50")
            == "Hides nothing: tln, qln are not fields, tags or functions")
    #expect(FilterPanel.problem(withExpression: "[NMX] > 2")?.hasPrefix("Hides nothing: [NMX] is not a tag") == true)
}

/// What leaves reads out is said over the cards, duplicates and unmapped
/// mates hidden as REX starts among it, and each chip undoes its own.
@MainActor
@Test func filtersInEffectSayWhatHidesReadsAndUndoIt() {
    let model = BrowserModel(preferences: Preferences())
    #expect(model.filterEffects.map(\.title) == ["Duplicates hidden", "Unmapped mates hidden"])
    #expect(model.filterChanges == 0)
    model.setChoice(.only, for: .clipped)
    model.rules.filter.maximumInsertSize = 300
    #expect(model.filterEffects.map(\.title) == ["Duplicates hidden", "Unmapped mates hidden", "Clipped only", "Insert ≤ 300 bp"])
    #expect(model.filterChanges == 2)
    model.setChoice(.only, for: .unmappedMate)
    #expect(model.showUnmapped && model.choice(for: .unmappedMate) == .only)
    model.undo(.kind(.unmappedMate, .only))
    #expect(model.choice(for: .unmappedMate) == .show)
    model.undo(.insert(0, 300))
    #expect(model.rules.filter.maximumInsertSize == 0)
}
