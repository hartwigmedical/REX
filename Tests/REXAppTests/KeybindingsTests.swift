import AppKit
import SwiftUI
import Testing
@testable import REXApp

private func command(_ id: String) throws -> KeyCommand {
    try #require(KeyCommand.named(id))
}

@Test @MainActor func everyCommandStartsWithAKeyOfItsOwnThatNothingElseHas() throws {
    let every = KeyCommand.all + KeyCommand.alone
    #expect(Set(every.map(\.id)).count == every.count)
    #expect(Set(KeyCommand.all.map(\.name)).count == KeyCommand.all.count)
    #expect(Set(KeyCommand.alone.map(\.name)).count == KeyCommand.alone.count)
    let standard = Keybindings()
    for command in every {
        let key = try #require(command.standard, "\(command.name) has no standard key")
        #expect(Shortcut(key.description) == key)
        #expect(standard.sharing(command).isEmpty, "\(command.name) shares \(key)")
        #expect(key.takenBy == nil, "\(command.name)'s \(key) is taken by \(key.takenBy ?? "")")
        // A menu's key has ⌘, ⌃ or ⌥ with it, and a single key nothing.
        #expect(command.isAlone ? key.isAlone : key.isUsable, "\(command.name)'s \(key)")
    }
    #expect(try command("filterPanel").standard?.description == "F")
    #expect(try command("hoverCard").standard?.description == "H")
    #expect(try command("goToRegion").standard?.description == "⌘L")
    #expect(try command("openAlignments").standard?.description == "⌘O")
    #expect(try command("openTrack").standard?.description == "⌥⌘O")
}

@Test func shortcutsAreWrittenAndReadAsTheMenusWriteThem() throws {
    #expect(Shortcut("g", [.command, .shift]).description == "⇧⌘G")
    #expect(Shortcut("⌘⇧G")?.description == "⇧⌘G")
    #expect(Shortcut("⌘Space")?.key == " ")
    #expect(Shortcut("⌃⌥⇧⌘F5")?.description == "⌃⌥⇧⌘F5")
    #expect(Shortcut("⌥⌘↑")?.key == "\u{F700}")
    #expect(Shortcut("⌘[")?.description == "⌘[")
    for text in ["", "⌘", "⌘Foo", "⌘LL"] { #expect(Shortcut(text) == nil, "\(text) read as a key") }
    #expect(try #require(Shortcut("⇧⌘G")).keyboardShortcut == KeyboardShortcut("g", modifiers: [.command, .shift]))
    // A key alone, or with ⇧ alone, would be taken from the boxes typed in.
    #expect(Shortcut("L")?.isUsable == false)
    #expect(Shortcut("⇧L")?.isUsable == false)
    #expect(Shortcut("⌃L")?.isUsable == true)
    #expect(Shortcut("⌥L")?.isUsable == true)
    #expect(Shortcut("F5")?.isUsable == true)
    // A single key types a letter, a digit or a mark, with nothing held.
    for text in ["F", "g", "1", "/", "["] { #expect(Shortcut(text)?.isAlone == true, "\(text)") }
    for text in ["⇧F", "⌘F", "⌥F", "⌃F", "F5", "⎋", "Space", "↩", "⇥", "⌫", "↑"] {
        #expect(Shortcut(text)?.isAlone == false, "\(text)")
    }
}

@Test @MainActor func aKeyPressMakesTheShortcutItsMenuWouldShow() throws {
    func press(_ characters: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) throws -> Shortcut? {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                  timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                                                  charactersIgnoringModifiers: characters, isARepeat: false,
                                                  keyCode: keyCode))
        return Shortcut(event: event)
    }
    #expect(try press("\u{F708}", keyCode: 96, []).map(\.description) == "F5")
    #expect(try press("\u{7F}", keyCode: 51, .command).map(\.description) == "⌘⌫")
}

@Test @MainActor func twoCommandsOnOneKeyAndKeysMacOSKeepsAreFound() throws {
    var keybindings = Keybindings()
    let zoomIn = try command("zoomIn"), newTab = try command("newTab"), goToRegion = try command("goToRegion")
    keybindings.set(Shortcut("⌘T"), for: zoomIn)
    #expect(keybindings.sharing(zoomIn) == [newTab])
    #expect(keybindings.sharing(newTab) == [zoomIn])
    // Free again once either moves, or has no key.
    keybindings.set(nil, for: newTab)
    #expect(keybindings.shortcut(for: newTab) == nil)
    #expect(keybindings.sharing(zoomIn).isEmpty)

    #expect(Shortcut("⌘Space")?.takenBy == "Spotlight")
    #expect(Shortcut("⌘Q")?.takenBy == "Quit REX")
    #expect(Shortcut("⌘C")?.takenBy == "Copy")
    #expect(Shortcut("⌥3")?.takenBy == "Go to Tab 3")
    // Spotlight's, but a person who has turned that off may have it.
    keybindings.set(Shortcut("⌘Space"), for: goToRegion)
    #expect(keybindings.shortcut(for: goToRegion)?.description == "⌘Space")

    #expect(!keybindings.isStandard)
    for each in [zoomIn, newTab, goToRegion] { keybindings.set(each.standard, for: each) }
    #expect(keybindings.isStandard)
    #expect(keybindings == Keybindings())
}

@Test func keysChosenAreKeptBetweenLaunchesAndAnUnreadableOneIsPassedOver() throws {
    var preferences = Preferences()
    preferences.keybindings.set(Shortcut("⌘Space"), for: try command("goToRegion"))
    preferences.keybindings.set(nil, for: try command("openAlignments"))
    preferences.pasteReplacesRegion = false
    preferences.keysAlone = false
    preferences.keybindings.set(Shortcut("G"), for: try command("displayPanel"))
    let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences))
    #expect(restored == preferences)
    #expect(restored.keybindings.shortcut(for: try command("goToRegion"))?.description == "⌘Space")
    #expect(restored.keybindings.shortcut(for: try command("openAlignments")) == nil)

    // Written by hand, or by a later REX: each entry stands on its own.
    let edited = #"{"lowQuality": 25, "keybindings": {"goToRegion": "⇧⌘L", "zoomIn": "not a key", "openTrack": "", "#
        + #""goneSinceThen": "⌘J"}}"#
    let read = try JSONDecoder().decode(Preferences.self, from: Data(edited.utf8))
    #expect(read.lowQuality == 25)
    #expect(read.keybindings.shortcut(for: try command("goToRegion"))?.description == "⇧⌘L")
    #expect(read.keybindings.shortcut(for: try command("zoomIn"))?.description == "⌘=")
    #expect(read.keybindings.shortcut(for: try command("openTrack")) == nil)
    #expect(read.pasteReplacesRegion)
    // Settings from before single keys could be turned off have them on.
    #expect(read.keysAlone)

    // Not a map at all: every key standard, and the rest of the settings kept.
    let broken = try JSONDecoder().decode(Preferences.self, from: Data(#"{"lowQuality": 25, "keybindings": 7}"#.utf8))
    #expect(broken.lowQuality == 25)
    #expect(broken.keybindings.isStandard)
}

@Test func onlyABamOrCramWithItsIndexBesideItCanBeChosen() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let names = ["a.bam", "a.bam.bai", "b.bam", "b.bai", "c.bam", "d.bam", "d.bam.csi", "e.cram", "e.cram.crai",
                 "f.cram", "f.crai", "g.cram", "g.cram.bai", "h.bam", "h.bam.crai", "notes.txt", "notes.txt.bai"]
    for name in names { try Data().write(to: folder.appendingPathComponent(name)) }
    let choosable = names.filter { AlignmentFiles.canChoose(folder.appendingPathComponent($0).path, isDirectory: false) }
    #expect(choosable == ["a.bam", "b.bam", "d.bam", "e.cram", "f.cram"])
    // A folder, to look in.
    #expect(AlignmentFiles.canChoose(folder.path, isDirectory: true))
}
