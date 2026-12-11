import AppKit
import SwiftUI

/// Single keys for the panels and Hover: F the Filter panel, D Display, H
/// Hover's card, and a letter for each other panel, shown in bold where the
/// panel or control is named. A key opens its panel, or closes it when it is
/// open, as a click on the rail does. Keybindings lists them below the menus'
/// keys, gives any of them another key alone, and turns them all off.
///
/// A key alone is what typing sends, so one is taken only while REX's window
/// with the reads is in front with nothing typed into: never while a box, the
/// terminal or any other text takes the keyboard, a sheet is up or a modifier
/// is held. Escape in a box gives the keyboard back, so they answer again.
@MainActor
enum PanelKeys {
    /// Each panel with a key, in the rail's order, and the key it has as REX
    /// comes: a letter of its rail code, else of its name.
    private nonisolated static let standard: [(panel: SidePanel, id: String, key: String)] = [
        (.read, "readPanel", "R"), (.filter, "filterPanel", "F"), (.display, "displayPanel", "D"),
        (.fusions, "fusionsPanel", "U"), (.structural, "structuralPanel", "V"), (.tracks, "tracksPanel", "B"),
        (.coverage, "coveragePanel", "C"), (.selection, "selectionPanel", "S"), (.library, "realignPanel", "L"),
        (.export, "exportPanel", "E"), (.problems, "problemsPanel", "P"),
    ]
    /// Each panel's command in Keybindings, named as the rail names the panel.
    nonisolated static let panels = standard.map { (panel: $0.panel, command: KeyCommand($0.id, $0.panel.title, $0.key)) }
    /// Hover's card at the pointer, on and off.
    nonisolated static let hover = KeyCommand("hoverCard", "Hover", "H")

    /// A panel's key now, or nil while it has none or single keys are off.
    static func key(for panel: SidePanel) -> Character? {
        panels.first { $0.panel == panel }.flatMap { key(of: $0.command, in: PreferencesStore.shared.preferences) }
    }

    /// Hover's key now, or nil while it has none or single keys are off.
    static var hoverKey: Character? { key(of: hover, in: PreferencesStore.shared.preferences) }

    /// A command's key alone in these preferences, as Keybindings has it.
    static func key(of command: KeyCommand, in preferences: Preferences) -> Character? {
        guard preferences.keysAlone, let shortcut = preferences.keybindings.shortcut(for: command),
              shortcut.isAlone else { return nil }
        return shortcut.key.first
    }

    /// Escape's key, the same on every keyboard.
    private static let escape: UInt16 = 53

    private static var monitor: Any?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { take(event, in: NSApp.keyWindow) } ? nil : event
        }
    }

    /// Acts on a key pressed in `window` that is Escape in a box or one of
    /// these, and says whether it did.
    static func take(_ event: NSEvent, in window: NSWindow?) -> Bool {
        if event.keyCode == escape { return leaveBox(on: event, in: window) }
        guard !event.isARepeat,
              event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty,
              let key = event.charactersIgnoringModifiers?.lowercased().first,
              let model = Workspace.shared?.active, commands(on: key, in: model.preferences),
              let window, holdsReads(window), !isTyping(in: window)
        else { return false }
        return act(on: key, in: model)
    }

    /// Escape in a box in REX's window: the box gives up the keyboard, as a
    /// click away from it does, before anything else Escape does there, so
    /// the single keys answer again. The gene or region box says where the
    /// view is again, its list of genes closing. The terminal keeps Escape,
    /// which what runs in it reads, and so does a character an input method
    /// is still composing; in a sheet, Escape closes the sheet as ever.
    private static func leaveBox(on event: NSEvent, in window: NSWindow?) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let window, holdsReads(window), isTyping(in: window), let responder = window.firstResponder,
              responder !== TerminalPanel.shared.view, (responder as? NSTextInputClient)?.hasMarkedText() != true
        else { return false }
        window.makeFirstResponder(nil)
        return true
    }

    /// Whether the key is Hover's or a panel's in these preferences.
    private static func commands(on key: Character, in preferences: Preferences) -> Bool {
        PanelKeys.key(of: hover, in: preferences) == key
            || panels.contains { PanelKeys.key(of: $0.command, in: preferences) == key }
    }

    /// What a key does in a tab, false when it does nothing there: a panel the
    /// rail greys out stays shut, and Hover waits for something to show.
    static func act(on key: Character, in model: BrowserModel) -> Bool {
        let preferences = model.preferences
        if key == PanelKeys.key(of: hover, in: preferences) {
            guard model.showsTracks else { return false }
            model.settings.showsReadCard.toggle()
            return true
        }
        guard let panel = panels.first(where: { PanelKeys.key(of: $0.command, in: preferences) == key })?.panel,
              model.unavailablePanels[panel] == nil else {
            return false
        }
        model.openPanel = model.openPanel == panel ? nil : panel
        return true
    }

    /// Text takes the keyboard: a box being typed in, the terminal, or any
    /// view that takes typed text, but not text that is only selected.
    private static func isTyping(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if let text = responder as? NSTextView { return text.isEditable }
        if let field = responder as? NSTextField { return field.isEditable }
        return responder is NSTextInputClient
    }

    /// The window is REX's own, with the reads in it and no sheet over them,
    /// not Keybindings, the Unmapped Mates window or a popover.
    private static func holdsReads(_ window: NSWindow) -> Bool {
        guard window.attachedSheet == nil, let content = window.contentView else { return false }
        return holdsReads(content)
    }

    private static func holdsReads(_ view: NSView) -> Bool {
        if view is RulerView { return true }
        return view.subviews.contains { holdsReads($0) }
    }

    // MARK: - Names with their key

    /// A rail code with its key's letter heavy and the rest lighter, as
    /// letters all heavy cannot show one in bold. One without its key's
    /// letter, or with single keys off, is all as heavy as its font.
    static func code(_ letters: String, key: Character?) -> Text {
        guard let key, letters.lowercased().contains(key) else { return Text(letters) }
        return emphasised(letters, key: key) { $0.fontWeight(.heavy) } plain: { $0.fontWeight(.regular) }
    }

    /// A name with its key's letter in bold, the first of it in the name: as
    /// heavy as a weight goes, as a chip's own medium kept bold from showing.
    /// A name without its letter, as Tracks is B, has the letter after it.
    static func named(_ title: String, key: Character?) -> Text {
        guard let key else { return Text(title) }
        let shown = shownKey(in: title, key: key)
        guard shown.after else { return emphasised(title, key: key) { $0.fontWeight(.heavy) } plain: { $0 } }
        return Text(title) + Text("  ") + Text(String(shown.letter)).fontWeight(.heavy)
    }

    /// The letter a name shows in bold, and whether it shows it after the name.
    static func shownKey(in title: String, key: Character) -> (letter: Character, after: Bool) {
        title.lowercased().contains(key) ? (key, false) : (Character(String(key).uppercased()), true)
    }

    private static func emphasised(_ text: String, key: Character?,
                                   marked: (Text) -> Text, plain: (Text) -> Text) -> Text {
        guard let key, let at = text.firstIndex(where: { $0.lowercased().first == key }) else { return plain(Text(text)) }
        return plain(Text(text[..<at])) + marked(Text(String(text[at]))) + plain(Text(text[text.index(after: at)...]))
    }
}
