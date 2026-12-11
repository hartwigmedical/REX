import Foundation
import Testing
@testable import REXApp

@Test func interfaceSizeIsSavedAndAnUnknownOneIsStandard() throws {
    let saved = try JSONDecoder().decode(Preferences.self, from: Data(#"{"interfaceSize": 130}"#.utf8))
    #expect(saved.interfaceSize == .largest)
    #expect(saved.interfaceSize.scale == 1.3)
    let unknown = try JSONDecoder().decode(Preferences.self, from: Data(#"{"interfaceSize": 999}"#.utf8))
    #expect(unknown.interfaceSize == .standard)
    #expect(Preferences().interfaceSize == .standard)
}
