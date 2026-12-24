import AppKit
import SwiftUI
import Testing
import GBCore
@testable import REXApp

@Test @MainActor func selectionRowsKeepTheirSizeWhileNamesLoadOrFail() {
    // At 100%, whatever Interface size the person running the tests has set.
    Theme.uiScale = 1
    var entry = BrowserModel.SelectedRead(hash: 1, name: "", source: "example.bam", places: [Locus(contig: "chr1", start: 100, end: 101)])
    #expect(entry.isNaming)
    func height(_ row: BrowserModel.SelectedRead) -> CGFloat {
        let view = NSHostingView(rootView: SelectionEntryRow(entry: row, remove: {}).frame(width: 300))
        return view.fittingSize.height
    }
    let loading = height(entry)
    entry.name = String(repeating: "long_read_name_", count: 30)
    #expect(!entry.isNaming)
    #expect(height(entry) == loading)
    entry.name = ""
    entry.nameError = "Could not load the name; select it again"
    #expect(!entry.isNaming)
    #expect(height(entry) == loading)
    #expect(loading == 36)
}
