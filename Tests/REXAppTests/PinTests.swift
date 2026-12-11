import Testing
import GBCore
@testable import REXApp

/// A read is pinned once pinned by name, and while it is lit alone. A fusion
/// lights its own read among every fragment reaching both breakends, and its
/// card said Unpin read before anything was pinned.
@MainActor
@Test func aReadLitAmongAFusionsFragmentsIsNotPinned() {
    let model = BrowserModel(preferences: Preferences())
    let read = "READ00000384"
    model.settings.highlighted = [NameHash.of(read), NameHash.of("READ00000385")]
    #expect(!model.isPinned(read))
    // A fusion with one fragment reaching both lights that read alone.
    model.settings.highlighted = [NameHash.of(read)]
    #expect(!model.isPinned(read))

    model.focus(onReadNamed: read, at: "chr5:1,254,500-1,255,100")
    #expect(model.isPinned(read))
    // Lit among others again, as a selection pinned at once leaves it.
    model.settings.highlighted.insert(NameHash.of("READ00000385"))
    #expect(!model.isPinned(read))

    model.focus(onReadNamed: read, at: "chr5:1,254,500-1,255,100")
    model.clearFocus()
    #expect(!model.isPinned(read) && model.settings.highlighted.isEmpty)
}

/// A read not found is not left pinned: the pin is undone.
@MainActor
@Test func aReadNotFoundIsNotLeftPinned() {
    let model = BrowserModel(preferences: Preferences())
    model.focus(onReadNamed: "READ00000384", at: nil)
    #expect(!model.isPinned("READ00000384") && model.settings.highlighted.isEmpty)
}
