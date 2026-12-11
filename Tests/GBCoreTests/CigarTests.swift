import Testing
import CHTSlib
@testable import GBCore

/// Packs operations the way htslib does, length << 4 | op.
private func packed(_ operations: [(Int, UInt32)]) -> [UInt32] {
    operations.map { UInt32($0.0) << 4 | $0.1 }
}

private let match = UInt32(BAM_CMATCH), softClip = UInt32(BAM_CSOFT_CLIP)
private let hardClip = UInt32(BAM_CHARD_CLIP), deletion = UInt32(BAM_CDEL)

@Test func writesTheCigarAsSamDoes() {
    #expect(Cigar.string(packed([(3, softClip), (90, match), (2, deletion), (7, match)])) == "3S90M2D7M")
    #expect(Cigar.string([UInt32]()) == "*")
}

@Test func softClipsLookPastHardClips() {
    let clips = Cigar.softClips(packed([(2, hardClip), (3, softClip), (90, match),
                                        (4, softClip), (5, hardClip)]))
    #expect(clips.leading == 3)
    #expect(clips.trailing == 4)
}

@Test func hardClipsAreNotSoftClips() {
    let clips = Cigar.softClips(packed([(5, hardClip), (95, match)]))
    #expect(clips.leading == 0)
    #expect(clips.trailing == 0)
}
