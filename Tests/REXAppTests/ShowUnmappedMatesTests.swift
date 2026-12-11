import Foundation
import Testing
@testable import REXApp

/// Show unmapped mates is off as REX starts, and a preferences file saved
/// while it was on from the start does not keep it on.
@MainActor
@Test func unmappedMatesAreHiddenAsREXStarts() throws {
    #expect(!ViewSettings().showUnmapped)
    #expect(!BrowserModel(preferences: Preferences()).settings.showUnmapped)
    let older = try JSONDecoder().decode(Preferences.self, from: Data(#"{"showUnmapped": true}"#.utf8))
    #expect(!older.showsUnmappedMates)
    let chosen = try JSONDecoder().decode(Preferences.self, from: Data(#"{"showsUnmappedMates": true}"#.utf8))
    #expect(chosen.showsUnmappedMates)
}
