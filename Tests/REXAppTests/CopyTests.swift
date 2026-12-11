import AppKit
import Testing
@testable import REXApp

/// Copy from text REX shows puts what is selected on the clipboard as plain
/// text: the type was declared with nothing written to it, so Copy left the
/// clipboard empty and a paste gave nothing.
@Test @MainActor func copyingShownTextGivesTheSelectionAsPlainText() {
    let view = PlainCopyTextView(usingTextLayoutManager: false)
    view.readOnly()
    var built = TextBuilder()
    built.add("Position\t", Fonts.system(10), Theme.dimText)
    built.add("chr17:7,673,001", Fonts.monospaced(11), value: true)
    built.newline()
    built.add("SA\t", Fonts.system(10), Theme.dimText)
    built.add("12,12022776,-,14M87S,255,0;", Fonts.monospaced(11), value: true)
    view.textStorage?.setAttributedString(built.text)
    // A clipboard of the test's own, so the person's is left alone.
    let board = NSPasteboard(name: NSPasteboard.Name("REX copy test \(UUID().uuidString)"))
    defer { board.releaseGlobally() }

    view.setSelectedRange(NSRange(location: 0, length: built.length))
    #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
    #expect(board.string(forType: .string) == "Position\tchr17:7,673,001\nSA\t12,12022776,-,14M87S,255,0;")
    #expect(board.data(forType: .rtf) == nil)

    let value = ("Position\t" as NSString).length
    view.setSelectedRange(NSRange(location: value, length: ("chr17:7,673,001" as NSString).length))
    #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
    #expect(board.string(forType: .string) == "chr17:7,673,001")
}

/// A double click takes the whole value it lands on, a position or a tag's,
/// where a word stopped at a comma or a colon.
@Test @MainActor func aDoubleClickTakesTheWholeValueItLandsOn() {
    let view = PlainCopyTextView(usingTextLayoutManager: false)
    view.readOnly()
    var built = TextBuilder()
    built.add("Position\t", Fonts.system(10), Theme.dimText)
    let position = built.add("chr17:7,673,001", Fonts.monospaced(11), value: true)
    built.newline()
    built.add("SA\t", Fonts.system(10), Theme.dimText)
    let tag = built.add("12,12022776,-,14M87S,255,0;", Fonts.monospaced(11), value: true)
    view.textStorage?.setAttributedString(built.text)

    #expect(view.selectionRange(forProposedRange: NSRange(location: position.location + 3, length: 0),
                                granularity: .selectByWord) == position)
    #expect(view.selectionRange(forProposedRange: NSRange(location: tag.location + 5, length: 0),
                                granularity: .selectByWord) == tag)
}
