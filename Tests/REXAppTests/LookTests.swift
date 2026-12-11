import Foundation
import Testing
import GBCore
@testable import REXApp

/// Tabs on preferences of their own, so nothing here writes the person's.
@MainActor
private func workspace(tabs count: Int) -> Workspace {
    let workspace = Workspace()
    workspace.replaceTabs(with: (0..<count).map { _ in BrowserModel(preferences: Preferences()) }, active: 0)
    return workspace
}

/// What the Filter and Display panels set holds in every tab, a new one too,
/// where each tab had its own and a new one started from none. A tab's
/// grouping, which follows its junction, stays its own.
@MainActor
@Test func whatTheFilterAndDisplaySetHoldsInEveryTab() {
    let workspace = workspace(tabs: 2)
    Workspace.shared = workspace
    defer { Workspace.shared = nil }
    let first = workspace.tabs[0], second = workspace.tabs[1]
    first.rules.filter.minimumMappingQuality = 30
    second.settings.colourBy = .insertSize
    second.settings.shadeBy = .mappingQualityLow
    second.rules.tagRules = [ReadRules.TagRule(tag: "")]
    #expect(second.rules.filter.minimumMappingQuality == 30)
    #expect(first.settings.colourBy == .insertSize && first.settings.shadeBy == .mappingQualityLow)
    #expect(first.rules.tagRules.count == 1)
    first.rules.groupBy = .junction
    #expect(second.rules.groupBy == .none)
    workspace.addTab(duplicating: first)
    let third = workspace.tabs[2]
    #expect(third.rules.filter.minimumMappingQuality == 30 && third.settings.colourBy == .insertSize)
    #expect(third.look == first.look)

    // Display's Reset: its own choices back as REX starts, the filter and
    // the Hover menu's kept.
    first.settings.showCursorLine = false
    #expect(first.displayChanges == 3)
    first.resetDisplay()
    for tab in workspace.tabs {
        #expect(tab.settings.colourBy == .strand && tab.settings.shadeBy == .mappingQuality)
        #expect(tab.rules.tagRules.isEmpty)
        #expect(tab.rules.filter.minimumMappingQuality == 30 && !tab.settings.showCursorLine)
    }
    #expect(first.look == first.displayDefaults && first.displayChanges == 0)
}

/// Group and Realignment verdict colour by what one tab alone holds, so they
/// stay in it, over the Colour by every tab shares, which comes back when
/// they go: the SV panel's Colour chip set None in every tab when turned
/// off, and a Realign run set Realignment verdict in every tab.
@MainActor
@Test func aTabsOwnColourStaysInIt() {
    let workspace = workspace(tabs: 2)
    Workspace.shared = workspace
    defer { Workspace.shared = nil }
    let first = workspace.tabs[0], second = workspace.tabs[1]
    second.settings.colourBy = .insertSize
    // The SV panel's Colour chip, on, then Colour by changed in the other tab.
    first.settings.colourBy = .group
    #expect(second.settings.colourBy == .insertSize)
    second.settings.colourBy = .pairOrientation
    #expect(first.settings.colourBy == .group && first.look.colourBy == .pairOrientation)
    // Off: what every tab shares.
    first.settings.colourBy = first.settings.colourBeneath
    #expect(first.settings.colourBy == .pairOrientation && second.settings.colourBy == .pairOrientation)

    // A Realign run's verdicts, then its results cleared.
    first.settings.colourBy = .realignment
    #expect(second.settings.colourBy == .pairOrientation)
    first.clearLibraryResults()
    #expect(first.settings.colourBy == .pairOrientation)

    // A new tab takes what every tab shares, not the other's own.
    first.settings.colourBy = .group
    workspace.addTab(duplicating: first)
    #expect(workspace.tabs[2].settings.colourBy == .pairOrientation)

    // Display's Reset counts and puts back this tab's own too.
    #expect(first.displayChanges == 1)
    first.resetDisplay()
    #expect(workspace.tabs.allSatisfy { $0.settings.colourBy == .strand })
}

/// REX view changes only what it names, in every tab: a MAPQ filter set by
/// hand stays, where each call put it back to none.
@MainActor
@Test func aViewChangesOnlyWhatItNames() {
    let workspace = workspace(tabs: 2)
    Workspace.shared = workspace
    defer { Workspace.shared = nil }
    let first = workspace.tabs[0], second = workspace.tabs[1]
    first.rules.filter.minimumMappingQuality = 30
    var sorting = ViewRequest()
    sorting.sortKey = .base
    first.apply(sorting)
    #expect(first.rules.filter.minimumMappingQuality == 30 && first.rules.sortKey == .base)
    #expect(second.rules.filter.minimumMappingQuality == 30 && second.rules.sortKey == .base)
    var filtering = ViewRequest()
    filtering.minimumMappingQuality = 5
    filtering.colourBy = "strand"
    second.apply(filtering)
    #expect(first.rules.filter.minimumMappingQuality == 5 && first.rules.sortKey == .base)
    #expect(first.settings.colourBy == .strand)
}

/// A session from before Shade by opens shaded as it was drawn: shading was
/// a switch of its own, and then Colour by, Mapping quality.
@MainActor
@Test func aSessionFromBeforeShadeByOpensShadedAsItWas() async {
    func opened(colourBy: String, shaded: Bool, shadeBy: String? = nil) async -> ViewSettings {
        var tab = Session.Tab()
        tab.display.colourBy = colourBy
        tab.display.shadeByMappingQuality = shaded
        tab.display.shadeBy = shadeBy
        let model = BrowserModel(preferences: Preferences())
        await model.restore(tab, from: NSTemporaryDirectory())
        return model.settings
    }
    let switchedOn = await opened(colourBy: "strand", shaded: true)
    #expect(switchedOn.colourBy == .strand && switchedOn.shadeBy == .mappingQuality)
    let switchedOff = await opened(colourBy: "insertSize", shaded: false)
    #expect(switchedOff.colourBy == .insertSize && switchedOff.shadeBy == .none)
    let coloured = await opened(colourBy: "mappingQuality", shaded: true)
    #expect(coloured.colourBy == .strand && coloured.shadeBy == .mappingQuality)
    let own = await opened(colourBy: "pairOrientation", shaded: true, shadeBy: "mappingQualityLow")
    #expect(own.colourBy == .pairOrientation && own.shadeBy == .mappingQualityLow)
}
