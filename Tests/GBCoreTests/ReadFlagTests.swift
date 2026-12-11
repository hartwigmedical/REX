import Testing
@testable import GBCore

@Test func aFlagIsPutInWordsWithTheBitsItLeavesClear() {
    // Flag 0 sets no bit, as an Ultima read forward on its strand does, and
    // the Read pane's Flags card said nothing of it but 0.
    #expect(ReadDetail.flagWords(0) == ["single-end", "forward", "primary"])
    #expect(ReadDetail.flagWords(16) == ["single-end", "reverse", "primary"])
    // 99: paired, proper pair, mate reverse, read 1.
    #expect(ReadDetail.flagWords(99) == ["paired", "proper pair", "read 1", "forward", "mate reverse", "primary"])
    // 2147: paired, proper pair, mate reverse, read 1, supplementary.
    #expect(ReadDetail.flagWords(2147) == ["paired", "proper pair", "read 1", "forward", "mate reverse",
                                          "supplementary"])
    // 1028: unmapped, duplicate.
    #expect(ReadDetail.flagWords(1028) == ["single-end", "unmapped", "primary", "duplicate"])
}
