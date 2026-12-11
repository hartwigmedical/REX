import Testing
@testable import REXApp

/// Hover's card on an insertion, on any read: one base with its quality
/// beside it, as a base has; several each with its own, the first 8, and how
/// many more; the letters alone where the read has no qualities.
@MainActor @Test func hoversCardGivesEachInsertedBaseItsQuality() {
    // C at 4; TCAG at 5 to 8; 13 bases from 9.
    let bases = Array("AAAACTCAGTTAGGCATCCAGTAAAA".utf8)
    var qualities: [UInt8?] = Array(repeating: 30, count: bases.count)
    qualities[4] = 14
    for (offset, quality) in zip(5..<9, [31, 12, 37, 8] as [UInt8]) { qualities[offset] = quality }

    let one = ReadCardView.insertion(bases, qualities, at: 4..<5, place: "")
    #expect(one.call == "C" && one.quality == 14 && one.inserted == nil)

    let four = ReadCardView.insertion(bases, qualities, at: 5..<9, place: "")
    #expect(four.inserted?.map { $0.base } == ["T", "C", "A", "G"])
    #expect(four.inserted?.map { $0.quality } == [31, 12, 37, 8])
    #expect(four.quality == nil && four.more == 0)

    let long = ReadCardView.insertion(bases, qualities, at: 9..<22, place: "")
    #expect(long.inserted?.map { $0.base }.joined() == "TTAGGCAT" && long.more == 5)

    let unscored = ReadCardView.insertion(bases, Array(repeating: nil, count: bases.count), at: 5..<9, place: "")
    #expect(unscored.inserted == nil && unscored.call == "TCAG" && unscored.quality == nil)
}
