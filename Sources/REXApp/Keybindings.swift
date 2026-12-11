import AppKit
import SwiftUI
import Perception

/// A key and the modifiers held with it, written as a Mac's menus write one:
/// ⌘L, ⌥⌘O, ⇧⌘[.
struct Shortcut: Hashable, Sendable, CustomStringConvertible {
    /// One character, as a menu item's key equivalent holds it: lower case,
    /// or AppKit's own character for a key with no letter, as ↑ or F5.
    let key: String
    private let held: UInt

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: held) }

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags) {
        self.key = key.lowercased()
        held = modifiers.intersection([.control, .option, .shift, .command]).rawValue
    }

    /// The modifiers in the order the menus write them.
    private static let symbols: [(flag: NSEvent.ModifierFlags, symbol: Character)] =
        [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]

    /// What the menus call a key with no letter of its own, by its character.
    private static let names: [String: String] = {
        var names = [" ": "Space", "\r": "↩", "\t": "⇥", "\u{8}": "⌫", "\u{1B}": "⎋", "\u{F728}": "⌦",
                     "\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→",
                     "\u{F729}": "↖", "\u{F72B}": "↘", "\u{F72C}": "⇞", "\u{F72D}": "⇟"]
        for number in 1...20 { names[String(Character(Unicode.Scalar(UInt32(0xF703 + number))!))] = "F\(number)" }
        return names
    }()

    var description: String {
        Self.symbols.filter { modifiers.contains($0.flag) }.map { String($0.symbol) }.joined()
            + (Self.names[key] ?? key.uppercased())
    }

    /// A shortcut as `description` writes it, or nil for text that is not one.
    init?(_ text: String) {
        var rest = Substring(text)
        var modifiers: NSEvent.ModifierFlags = []
        while let first = rest.first, let symbol = Self.symbols.first(where: { $0.symbol == first }) {
            modifiers.insert(symbol.flag)
            rest.removeFirst()
        }
        if let named = Self.names.first(where: { $0.value == rest })?.key {
            self.init(named, modifiers)
        } else if rest.count == 1 {
            self.init(String(rest), modifiers)
        } else {
            return nil
        }
    }

    /// The shortcut a key press makes, or nil for one that makes none.
    init?(event: NSEvent) {
        guard let typed = event.charactersIgnoringModifiers, let first = typed.unicodeScalars.first else { return nil }
        // An arrow or an F key keeps its own character whatever is held; any
        // other key is taken as typed with nothing held, so ⇧⌘= is = with ⇧
        // rather than +, and ⌥⌘O is O rather than ø.
        let key = (0xF700...0xF8FF).contains(first.value) ? typed : event.characters(byApplyingModifiers: []) ?? typed
        guard key.count == 1 else { return nil }
        // Delete types a DEL, where the menus write the key as a backspace.
        self.init(key == "\u{7F}" ? "\u{8}" : key, event.modifierFlags)
    }

    /// Whether a menu can take it: a key alone, or with ⇧ alone, would be
    /// taken from whatever is being typed, so ⌘, ⌃ or ⌥ is held with it,
    /// unless it is an F key.
    var isUsable: Bool {
        let isFunctionKey = key.unicodeScalars.first.map { (0xF704...0xF727).contains($0.value) } ?? false
        return isFunctionKey || !modifiers.isDisjoint(with: [.command, .control, .option])
    }

    /// Whether it can be a single key, which REX's window takes while
    /// nothing is typed in: one typing a letter, a digit or a mark, with
    /// nothing held.
    var isAlone: Bool {
        guard modifiers.isEmpty, Self.names[key] == nil, let scalar = key.unicodeScalars.first else { return false }
        return scalar.value > 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
    }

    var keyboardShortcut: KeyboardShortcut {
        var held: EventModifiers = []
        if modifiers.contains(.control) { held.insert(.control) }
        if modifiers.contains(.option) { held.insert(.option) }
        if modifiers.contains(.shift) { held.insert(.shift) }
        if modifiers.contains(.command) { held.insert(.command) }
        return KeyboardShortcut(KeyEquivalent(key.first ?? " "), modifiers: held)
    }

    /// What has this key already, outside Keybindings: macOS, or a menu item
    /// of REX's own that keeps its key.
    @MainActor var takenBy: String? { Self.taken[description] }

    @MainActor private static let taken: [String: String] = {
        var taken = ["⌘Space": "Spotlight", "⌥⌘Space": "Finder's search", "⌃Space": "the input source switch",
                     "⌘Tab": "the app switcher", "⇧⌘Tab": "the app switcher", "⌘`": "the window switcher",
                     "⌘H": "Hide REX", "⌥⌘H": "Hide Others", "⌘M": "Minimize", "⌘Q": "Quit REX", "⌘,": "Settings",
                     "⌃⌘F": "Full Screen", "⌃⌘Q": "Lock Screen", "⌥⌘⎋": "Force Quit", "⌥⌘D": "the Dock",
                     "⇧⌘3": "screenshots", "⇧⌘4": "screenshots", "⇧⌘5": "screenshots",
                     "⌘Z": "Undo", "⇧⌘Z": "Redo", "⌘X": "Cut", "⌘C": "Copy", "⌘V": "Paste", "⌘A": "Select All"]
        for tab in 1...Workspace.most { taken["⌥\(tab)"] = "Go to Tab \(tab)" }
        return taken
    }()
}

/// A command whose key can be chosen in Keybindings: a menu's, or a single
/// key's in REX's window.
struct KeyCommand: Identifiable, Hashable, Sendable {
    /// What its key is saved under, kept as it is once released.
    let id: String
    /// Its name in Keybindings, as its menu has it.
    let name: String
    /// The key it has until another is chosen.
    let standard: Shortcut?

    init(_ id: String, _ name: String, _ standard: String? = nil) {
        self.id = id
        self.name = name
        self.standard = standard.flatMap(Shortcut.init)
    }

    /// Every menu command Keybindings lists, in the menus' order. A command is
    /// added with one line here, and its button in the menus given
    /// `.keyCommand` with its id. Quit, Settings, Go to Tab and the Edit
    /// menu's own keep their keys.
    static let all = [
        KeyCommand("newTab", "New Tab", "⌘T"),
        KeyCommand("openAlignments", "Open BAM or CRAM", "⌘O"),
        KeyCommand("openTrack", "Open Track", "⌥⌘O"),
        KeyCommand("openURL", "Open URL", "⇧⌘O"),
        KeyCommand("loadGenome", "Load Genome", "⇧⌘G"),
        KeyCommand("exportReads", "Export Reads", "⇧⌘E"),
        KeyCommand("closeTab", "Close Tab", "⌘W"),
        KeyCommand("closeWindow", "Close Window", "⇧⌘W"),
        KeyCommand("saveSession", "Save Session", "⌘S"),
        KeyCommand("saveSessionAs", "Save Session As", "⇧⌘S"),
        KeyCommand("clearSelection", "Clear Selected Reads", "⇧⌘K"),
        KeyCommand("goToRegion", "Go to Region", "⌘L"),
        KeyCommand("back", "Back", "⌘["),
        KeyCommand("forward", "Forward", "⌘]"),
        KeyCommand("reload", "Reload", "⌘R"),
        KeyCommand("zoomIn", "Zoom In", "⌘="),
        KeyCommand("zoomOut", "Zoom Out", "⌘-"),
        KeyCommand("sortAgain", "Sort Again", "⇧⌘R"),
        KeyCommand("nextTheme", "Next Theme", "⇧⌘D"),
    ]

    /// The single keys, which Keybindings lists after the menus' keys: each
    /// opens or closes a panel, in the rail's order, or Hover's card.
    static let alone = PanelKeys.panels.map { $0.command } + [PanelKeys.hover]

    /// Whether it is a single key's, given a key alone, not a menu's.
    var isAlone: Bool { Self.alone.contains(self) }

    static func named(_ id: String) -> KeyCommand? { (all + alone).first { $0.id == id } }

    /// Its key now: the one chosen in Keybindings, else its standard one.
    @MainActor var shortcut: Shortcut? { PreferencesStore.shared.preferences.keybindings.shortcut(for: self) }

    /// A command's key as a control's help ends with it, " (⌘L)", or nothing
    /// while it has none.
    @MainActor static func hint(_ id: String) -> String {
        named(id)?.shortcut.map { " (\($0))" } ?? ""
    }
}

/// The keys chosen in Keybindings, by command, as `Shortcut` writes them, or
/// empty for none. A command not here, or whose key cannot be read, has its
/// standard one, and one no longer in the menus is passed over.
struct Keybindings: Codable, Equatable {
    private var chosen: [String: String] = [:]

    init() {}

    /// A plain map of command to key in the settings file.
    init(from decoder: Decoder) throws {
        chosen = try decoder.singleValueContainer().decode([String: String].self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(chosen)
    }

    func shortcut(for command: KeyCommand) -> Shortcut? {
        guard let text = chosen[command.id] else { return command.standard }
        return text.isEmpty ? nil : Shortcut(text) ?? command.standard
    }

    /// Gives a command a key, or none; its standard key is kept as no choice.
    mutating func set(_ shortcut: Shortcut?, for command: KeyCommand) {
        chosen[command.id] = shortcut == command.standard ? nil : shortcut?.description ?? ""
    }

    var isStandard: Bool { (KeyCommand.all + KeyCommand.alone).allSatisfy { shortcut(for: $0) == $0.standard } }

    /// The other commands on the same key as `command`, of which the menus
    /// answer only one.
    func sharing(_ command: KeyCommand) -> [KeyCommand] {
        guard let shortcut = shortcut(for: command) else { return [] }
        return (KeyCommand.all + KeyCommand.alone).filter { $0 != command && self.shortcut(for: $0) == shortcut }
    }

    /// SwiftUI brings a menu up to date only as it opens, so a key changed in
    /// Keybindings answered only once its menu had been opened. Each is
    /// brought up to date on the next turn, once the menus have the change.
    @MainActor static func refreshMenus() {
        DispatchQueue.main.async {
            for item in NSApp.mainMenu?.items ?? [] {
                if let menu = item.submenu { menu.delegate?.menuNeedsUpdate?(menu) }
            }
        }
    }
}

extension View {
    /// The key Keybindings has for this command. Read here, as the menus are
    /// built, so that a key chosen there is the menu's at once.
    @MainActor func keyCommand(_ id: String) -> some View {
        assert(KeyCommand.named(id) != nil, "\(id) is not in KeyCommand.all")
        return keyboardShortcut(KeyCommand.named(id)?.shortcut?.keyboardShortcut)
    }
}

// MARK: - Window

/// Keybindings, after Settings in the REX menu: every command in the menus
/// with a key, then the single keys and the keys that stay as they are, and
/// a click to type a command another.
@MainActor
enum KeybindingsWindow {
    /// Made again for each opening, so it takes the theme in use then.
    private(set) static var window: NSWindow?

    static func show() {
        if let open = window, open.isVisible {
            open.makeKeyAndOrderFront(nil)
            return
        }
        let content = NSHostingView(rootView: KeybindingsView())
        let made = NSWindow(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        made.title = "Keybindings"
        made.isReleasedWhenClosed = false
        made.isRestorable = false
        made.appearance = NSAppearance(named: Theme.mode == .light ? .aqua : .darkAqua)
        made.backgroundColor = Theme.background
        made.contentView = content
        made.center()
        window = made
        made.makeKeyAndOrderFront(nil)
    }
}

private struct KeybindingsView: View {
    /// The command whose key is being typed.
    @State private var recording: KeyCommand?
    /// Why the last key typed for it was not taken.
    @State private var refusal: String?
    @State private var recorder = KeyRecorder()

    private var keybindings: Keybindings { PreferencesStore.shared.preferences.keybindings }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Click a command's key, then type the new one. Escape keeps the old one, and Delete leaves it with none.")
                .panelNote(size: 11)
                .fixedSize(horizontal: false, vertical: true)
            // Two columns, so every key REX has shows without scrolling.
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("MENUS").panelHeading()
                        card(KeyCommand.all)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("SINGLE KEYS").panelHeading()
                            Spacer()
                            Toggle("On", isOn: singleKeys)
                                .uiControlSize(.small)
                                .help("Off, the letters do nothing in REX's window, and Escape still leaves a box")
                                .tourTarget("keybindings:singlekeys")
                        }
                        Text("Taken in REX's window while nothing is typed in: never while a box or the terminal has "
                             + "the keyboard, a sheet is up or a modifier is held.")
                            .panelNote(size: 11)
                            .fixedSize(horizontal: false, vertical: true)
                        card(KeyCommand.alone)
                            .disabled(!singleKeys.wrappedValue)
                        Text("ALWAYS").panelHeading().padding(.top, 8)
                        VStack(spacing: 0) {
                            ForEach(Array(Self.fixed.enumerated()), id: \.offset) { index, fixed in
                                if index > 0 { Divider().overlay(Theme.swiftUIGrid) }
                                fixedRow(fixed.name, fixed.keys, help: fixed.help)
                            }
                        }
                        .cardChrome()
                    }
                }
            }
            HStack {
                Spacer()
                Button("Reset All") { change { $0 = Keybindings() } }
                    .disabled(keybindings.isStandard)
                    .help("Every command back to its standard key")
            }
        }
        .padding(16)
        .frame(width: 840 * Theme.uiScale, height: 690 * Theme.uiScale)
        .background(Theme.swiftUIBackground)
        .onChangeOf(recording) { _, command in
            refusal = nil
            if let command { recorder.start { take($0, for: command) } } else { recorder.stop() }
        }
        // Closed, the window is kept, its view with it, so the watch on the
        // keys is ended here rather than as the view goes.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if note.object as? NSWindow === KeybindingsWindow.window { recording = nil }
        }
    }

    /// Single keys on and off, as Preferences keeps it.
    private var singleKeys: Binding<Bool> {
        Binding(get: { PreferencesStore.shared.preferences.keysAlone },
                set: { PreferencesStore.shared.preferences.keysAlone = $0 })
    }

    /// Keys REX keeps as they are, listed so every key it has is here.
    private static let fixed: [(name: String, keys: String, help: String)] = [
        ("Leave a Text Box", "⎋",
         "Escape in a box in REX's window gives the keyboard back, before anything else Escape does there, "
            + "so the single keys answer again. The terminal keeps it, and in a sheet it closes the sheet"),
        ("Go to Tab 1 to \(Workspace.most)", "⌥1 to ⌥\(Workspace.most)", "The tab at that place in the strip"),
        ("Open or Hide the Terminal", "⇧ twice", "Shift pressed twice, quickly"),
    ]

    private func card(_ commands: [KeyCommand]) -> some View {
        VStack(spacing: 0) {
            ForEach(commands) { command in
                WithPerceptionTracking {
                    if command != commands.first { Divider().overlay(Theme.swiftUIGrid) }
                    row(command)
                }
            }
        }
        .cardChrome()
    }

    private func fixedRow(_ name: String, _ keys: String, help: String) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.ui(size: 12)).foregroundStyle(Theme.swiftUIText)
            Spacer()
            Text(keys)
                .font(.ui(size: 11, weight: .medium)).foregroundStyle(Theme.swiftUIDim)
                .frame(minWidth: 96 * Theme.uiScale)
                .padding(.horizontal, 10).padding(.vertical, 3)
            // As wide as a row's reset, which these have none of.
            Image(systemName: "arrow.uturn.backward").font(.ui(size: 10)).hidden()
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .help(help)
    }

    @ViewBuilder private func row(_ command: KeyCommand) -> some View {
        let shortcut = keybindings.shortcut(for: command)
        let isRecording = recording == command
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(command.name).font(.ui(size: 12)).foregroundStyle(Theme.swiftUIText)
                Spacer()
                Button { recording = isRecording ? nil : command } label: {
                    Text(isRecording ? (command.isAlone ? "Type a key" : "Type a shortcut") : shortcut?.description ?? "None")
                        .frame(minWidth: 96 * Theme.uiScale)
                }
                .buttonStyle(ChipButtonStyle(isOn: isRecording))
                .help(isRecording ? "Type the new key: Escape keeps the old one, Delete leaves none"
                                  : "Click, then type a new key")
                Button { change { $0.set(command.standard, for: command) } } label: {
                    Image(systemName: "arrow.uturn.backward").font(.ui(size: 10))
                        .accessibilityLabel("Reset")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                .disabled(shortcut == command.standard)
                .help("Back to \(command.standard?.description ?? "none")")
            }
            ForEach(notes(on: command, shortcut: shortcut), id: \.self) { note in
                Text(note).panelWarning()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
    }

    /// What is wrong with a command's key: another command on it too, or
    /// macOS or one of REX's own menus keeping it already.
    private func notes(on command: KeyCommand, shortcut: Shortcut?) -> [String] {
        var notes = recording == command ? [refusal].compactMap { $0 } : []
        notes += keybindings.sharing(command).map { "\($0.name) has it too" }
        if let owner = shortcut?.takenBy { notes.append("Taken by \(owner)") }
        return notes
    }

    /// A key typed while `command`'s is being recorded. Says whether it was
    /// used, so the menus never see it.
    private func take(_ event: NSEvent, for command: KeyCommand) -> Bool {
        // Typed into another window: the recording is given up, and the key
        // goes where it was typed.
        guard event.window === KeybindingsWindow.window else {
            recording = nil
            return false
        }
        let escape: UInt16 = 53, delete: UInt16 = 51, forwardDelete: UInt16 = 117
        if event.keyCode == escape {
            recording = nil
        } else if event.keyCode == delete || event.keyCode == forwardDelete,
                  event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
            change { $0.set(nil, for: command) }
            recording = nil
        } else if let shortcut = Shortcut(event: event) {
            if command.isAlone, !shortcut.isAlone {
                refusal = "A letter, a digit or a mark, with nothing held: keys with ⌘, ⌃ or ⌥ are the menus'"
                return true
            }
            guard command.isAlone || shortcut.isUsable else {
                refusal = "Hold ⌘, ⌃ or ⌥ with it: a key alone would be taken from the boxes typed in"
                return true
            }
            change { $0.set(shortcut, for: command) }
            recording = nil
        }
        return true
    }

    private func change(_ edit: (inout Keybindings) -> Void) {
        edit(&PreferencesStore.shared.preferences.keybindings)
        Keybindings.refreshMenus()
    }
}

/// Watches the keys while one is being recorded: macOS 13 has no onKeyPress,
/// and a ⌘ key reaches the menus before any view.
@MainActor
private final class KeyRecorder {
    private var monitor: Any?

    func start(_ take: @escaping (NSEvent) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { take(event) } ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
