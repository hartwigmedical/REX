import Foundation
import Testing
import GBCore
@testable import REXApp

@Test func aReleaseIsNewerOnlyByItsNumbers() {
    #expect(Updates.isNewer("v0.3.8", than: "0.3.7"))
    #expect(Updates.isNewer("v0.10.0", than: "0.9.9"))
    #expect(Updates.isNewer("v1.0", than: "0.9.12"))
    #expect(!Updates.isNewer("v0.3.7", than: "0.3.7"))
    #expect(!Updates.isNewer("v0.3.6", than: "0.3.7"))
    #expect(!Updates.isNewer("v0.3.7-beta.1", than: "0.3.7"))
}

@Test func anUpdateIsNeverPutOverAFileOpenAndPutsBackWhatItReplaces() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let old = folder.appendingPathComponent("REX.app"), new = folder.appendingPathComponent("new/REX.app")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: old.appendingPathComponent("version"))
    try Data("new".utf8).write(to: new.appendingPathComponent("version"))
    let aside = folder.appendingPathComponent("updates")
    // Named as a file open, it writes nothing.
    #expect(throws: ReadOnly.Refused.self) { try Updates.place(new, over: old, sources: [old.path], aside: aside) }
    #expect(try String(contentsOf: old.appendingPathComponent("version"), encoding: .utf8) == "old")
    try Updates.place(new, over: old, sources: [], aside: aside)
    #expect(try String(contentsOf: old.appendingPathComponent("version"), encoding: .utf8) == "new")
    #expect(try String(contentsOf: aside.appendingPathComponent("previous/REX.app/version"), encoding: .utf8) == "old")
}
