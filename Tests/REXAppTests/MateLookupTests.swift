import Testing
import GBCore
@testable import REXApp

@Test func aMateNotFoundIsSaidRatherThanLeftBlank() {
    func said(_ lookup: BrowserModel.MateLookup) -> String? {
        if case .missing(let why) = lookup { return why }
        return nil
    }
    #expect(said(BrowserModel.MateLookup(.success((nil, false)))) == "Mate not found in this BAM")
    #expect(said(BrowserModel.MateLookup(.success((nil, true))))
            == "Mate not found among the first 2,000,000 unplaced reads")
    #expect(said(BrowserModel.MateLookup(.failure(Stopped()))) == "Could not load the mate")
}
