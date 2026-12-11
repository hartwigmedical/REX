import AppKit
import Testing
@testable import REXApp

/// A panel's key opens it and closes it again, as a click on the rail does;
/// a panel the rail greys out stays shut, and Hover waits for something to show.
@MainActor
@Test func aPanelsKeyOpensAndClosesIt() {
    let model = BrowserModel(preferences: Preferences())
    #expect(PanelKeys.act(on: "d", in: model))
    #expect(model.openPanel == .display)
    #expect(PanelKeys.act(on: "d", in: model))
    #expect(model.openPanel == nil)
    // With no BAM open the Filter panel is greyed out, and nothing shows to hover over.
    #expect(!PanelKeys.act(on: "f", in: model))
    #expect(model.openPanel == nil)
    #expect(!PanelKeys.act(on: "h", in: model))
    #expect(!PanelKeys.act(on: "z", in: model))
}

/// Every panel on the rail has a key of its own, and none is Hover's.
@MainActor
@Test func everyRailPanelHasItsOwnKey() throws {
    let rail = SidePanel.allCases.filter { !SidePanel.parked.contains($0) && $0 != .settings }
    let standard = Preferences()
    let keys = rail.compactMap { panel in
        PanelKeys.panels.first { $0.panel == panel }.flatMap { PanelKeys.key(of: $0.command, in: standard) }
    }
    #expect(Set(keys).count == rail.count)
    #expect(!keys.contains(try #require(PanelKeys.key(of: PanelKeys.hover, in: standard))))
    // Each key is a letter of what the rail shows for its panel, its code or its name.
    for (panel, command) in PanelKeys.panels {
        let key = try #require(PanelKeys.key(of: command, in: standard))
        let shown: String
        if case .letters(let letters) = panel.icon { shown = letters } else { shown = panel.title }
        #expect(shown.lowercased().contains(key), "\(panel.title)'s key \(key)")
    }
}

/// Every panel's name shows its key: in bold where the name has the letter,
/// and after the name where it has not, as Tracks is B.
@MainActor
@Test func everyPanelsNameShowsItsKey() throws {
    for (panel, command) in PanelKeys.panels {
        let key = try #require(command.standard?.key.first)
        let shown = PanelKeys.shownKey(in: panel.title, key: key)
        #expect(shown.after == !panel.title.lowercased().contains(key), "\(panel.title)")
    }
    #expect(PanelKeys.shownKey(in: "Tracks", key: "b") == ("B", true))
    #expect(PanelKeys.shownKey(in: "Filter", key: "f") == ("f", false))
}

/// A key chosen in Keybindings opens the panel in place of its own, and
/// with single keys off no letter opens anything.
@MainActor
@Test func singleKeysTakeTheKeyChosenForThemAndTurnOff() throws {
    var preferences = Preferences()
    let display = try #require(PanelKeys.panels.first { $0.panel == .display }?.command)
    preferences.keybindings.set(Shortcut("G"), for: display)
    let model = BrowserModel(preferences: preferences)
    #expect(!PanelKeys.act(on: "d", in: model))
    #expect(PanelKeys.act(on: "g", in: model))
    #expect(model.openPanel == .display)
    model.preferences.keysAlone = false
    #expect(!PanelKeys.act(on: "g", in: model))
    #expect(model.openPanel == .display)
    #expect(PanelKeys.key(of: display, in: model.preferences) == nil)
    #expect(PanelKeys.key(of: PanelKeys.hover, in: model.preferences) == nil)
}

@MainActor
private func press(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                  windowNumber: 0, context: nil, characters: characters,
                                  charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
}

/// A window with a box in it, and with the reads' ruler too when `reads`.
@MainActor
private func boxWindow(withReads reads: Bool) -> (NSWindow, NSTextField) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    if reads { content.addSubview(RulerView(frame: NSRect(x: 0, y: 120, width: 400, height: 20))) }
    let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 22))
    content.addSubview(field)
    window.contentView = content
    return (window, field)
}

/// Escape in a box in REX's window takes the keyboard from it, before
/// anything else Escape does, so the single keys answer again; with nothing
/// typed in, held with a modifier, or in another window, it is left alone.
@MainActor
@Test func escapeGivesTheKeyboardBackFromABox() throws {
    let escape = try press("\u{1B}", code: 53)
    let (window, field) = boxWindow(withReads: true)
    #expect(window.makeFirstResponder(field))
    #expect((window.firstResponder as? NSTextView)?.isFieldEditor == true)
    #expect(PanelKeys.take(escape, in: window))
    #expect(!(window.firstResponder is NSTextView))
    #expect(!PanelKeys.take(escape, in: window))

    #expect(window.makeFirstResponder(field))
    #expect(!PanelKeys.take(try press("\u{1B}", code: 53, .command), in: window))
    #expect(window.firstResponder is NSTextView)

    let (other, box) = boxWindow(withReads: false)
    #expect(other.makeFirstResponder(box))
    #expect(!PanelKeys.take(escape, in: other))
    #expect(other.firstResponder is NSTextView)
}
