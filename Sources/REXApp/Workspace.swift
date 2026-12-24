import Foundation
import Perception
import GBCore

/// Several independent views over the same loaded BAMs.
///
/// A tab owns a locus and its own history, so two tabs can sit at different
/// loci, and all of them show their reads alike: one filter, order and look,
/// `BrowserModel.Look`, set in any. The BAMs themselves are shared, because
/// reopening a 70 GB file per tab would be absurd.
@MainActor
@Perceptible
final class Workspace {
    private(set) var tabs: [BrowserModel] = []
    var activeIndex = 0

    /// As many tabs as ⌥1 to ⌥9 reach.
    static let most = 9

    /// The app's one workspace, for what reaches it from outside a view:
    /// quitting, which saves it, and a tour.
    static weak var shared: Workspace?

    /// The session file these tabs were last saved to or opened from, which
    /// Save Session writes again.
    var sessionPath: String?
    var canAddTab: Bool { tabs.count < Self.most }

    var active: BrowserModel {
        if tabs.isEmpty { tabs = [BrowserModel()] }
        return tabs[min(activeIndex, tabs.count - 1)]
    }

    init() {
        tabs = [BrowserModel()]
    }

    /// Every BAM and CRAM open in any tab, and the indexes named for them.
    var openFiles: [String] { tabs.flatMap(\.ownFiles) }

    /// Adds an empty tab.
    ///
    /// View settings carry over so the theme and display choices stay
    /// consistent, but no files are opened: reopening a large BAM the user did
    /// not ask for is a long wait for nothing.
    func addTab(duplicating source: BrowserModel?) {
        guard canAddTab else { return }
        let tab = BrowserModel()
        if let source {
            tab.settings = source.settings
            tab.settings.highlighted = []
            tab.settings.selected = []
            tab.settings.selectedRecords = []
            tab.settings.trackOrder = [.sequence, .genes]
            // Verdicts are of the reads they were run on: with Only show those
            // that moved kept and none of its own, the tab drew no read.
            tab.settings.onlyInterestingRealignments = false
            tab.settings.realignmentVerdicts = [:]
            // Its own Group or Realignment verdict stays in the tab it is in.
            if tab.settings.colourBy.staysInItsTab { tab.settings.colourBy = tab.settings.colourBeneath }
            tab.take(source.look)
        }
        tabs.append(tab)
        activeIndex = tabs.count - 1
    }

    /// A tab's look made every tab's: the Filter and Display panels set it
    /// once for all of them.
    func share(_ look: BrowserModel.Look, from tab: BrowserModel) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        for other in tabs where other !== tab { other.take(look) }
    }

    /// The tab with this number, from 1, as ⌥ and the number shows it.
    func show(tab number: Int) {
        guard tabs.indices.contains(number - 1) else { return }
        activeIndex = number - 1
    }

    func index(of tab: BrowserModel) -> Int? {
        tabs.firstIndex { $0 === tab }
    }

    func close(_ tab: BrowserModel) {
        if let index = index(of: tab) { closeTab(at: index) }
    }

    func closeTab(at index: Int) {
        guard tabs.count > 1, tabs.indices.contains(index) else { return }
        let closed = tabs.remove(at: index)
        activeIndex = index < activeIndex ? activeIndex - 1 : min(activeIndex, tabs.count - 1)
        letGo(of: [closed])
        active.updateInsertionColumns()
    }

    /// Drops the readers of closed tabs' BAMs, but for those another has open.
    private func letGo(of closed: [BrowserModel]) {
        let stillOpen = Set(tabs.flatMap { $0.sources.map(\.path) })
        for path in Set(closed.flatMap { $0.sources.map(\.path) }).subtracting(stillOpen) {
            ReaderPool.shared.evict(path: path)
        }
    }

    /// Tabs made from a session in place of these, whose BAMs are let go.
    func replaceTabs(with replacements: [BrowserModel], active: Int) {
        guard !replacements.isEmpty else { return }
        for tab in tabs {
            for source in tab.sources { tab.close(sourceId: source.id) }
        }
        tabs = Array(replacements.prefix(Self.most))
        activeIndex = min(max(0, active), tabs.count - 1)
    }

    /// Every tab but this one, which is then the one shown.
    func closeTabs(except index: Int) {
        guard tabs.indices.contains(index) else { return }
        var closed = tabs
        tabs = [closed.remove(at: index)]
        activeIndex = 0
        letGo(of: closed)
        active.updateInsertionColumns()
    }

    /// Whether a tab's title is its BAM's name, which can name a sample.
    func titleIsAName(for index: Int) -> Bool {
        guard tabs.indices.contains(index) else { return false }
        return !tabs[index].sources.isEmpty && tabs[index].locus.contig.isEmpty
    }

    func title(for index: Int) -> String {
        guard tabs.indices.contains(index) else { return "Tab" }
        let tab = tabs[index]
        if !tab.showsTracks { return "Empty" }
        return tab.locus.contig.isEmpty ? tab.bamName : tab.locus.displayString
    }

    func subtitle(for index: Int) -> String {
        guard tabs.indices.contains(index) else { return "" }
        let tab = tabs[index]
        if !tab.showsTracks { return "No files" }
        if !tab.sources.isEmpty { return tab.bamName }
        let tracks = tab.featureTracks.count + tab.variantTracks.count
        if tracks > 0 { return counted(tracks, "track") }
        return tab.fusions.isEmpty ? "Reference" : counted(tab.fusions.count, "fusion")
    }
}
