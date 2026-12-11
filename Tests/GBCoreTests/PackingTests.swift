import Foundation
import Testing
import CHTSlib
@testable import GBCore

/// Deep piles with many reads starting together, long soft clips that start
/// a read's drawn span well before its neighbours', and pairs with mates both
/// inside the window and far outside it.
private func pileLines(seed: UInt64) -> [String] {
    var random = SplitMix64(seed: seed)
    func pick(_ n: Int) -> Int { Int(random.next() % UInt64(n)) }
    var lines: [(Int, String)] = []
    for number in 0..<6_000 {
        let pos = pick(8) == 0 ? 500 + pick(3) : 400 + pick(1_200)
        let clip = pick(4) == 0 ? 1 + pick(60) : 0
        let match = 20 + pick(80)
        let tail = pick(5) == 0 ? 1 + pick(40) : 0
        let cigar = (clip > 0 ? "\(clip)S" : "") + "\(match)M" + (tail > 0 ? "\(tail)S" : "")
        let length = clip + match + tail
        let paired = pick(3) != 0
        let mate = pick(10) == 0 ? pos + 50_000 : max(1, pos + pick(400) - 200)
        let flag = paired ? 1 | 2 | (pick(2) == 0 ? 64 : 128) | (pick(2) == 0 ? 16 : 32) | (pick(15) == 0 ? 2048 : 0) : pick(2) * 16
        let name = "p\(paired ? number / 2 : number)"
        let line = [name, "\(flag)", "chr1", "\(pos)", "\(pick(61))", cigar, paired ? "=" : "*",
                    paired ? "\(mate)" : "0", paired ? "\(pick(900) - 450)" : "0",
                    String(repeating: "A", count: length), "*"].joined(separator: "\t")
        lines.append((pos, line))
    }
    return lines.sorted { $0.0 < $1.0 }.map(\.1)
}

@Test func fastPackingLaysOutEveryReadAsTryingEachRowDid() throws {
    try withBam(pileLines(seed: 4), contigLength: 100_000) { bam in
        let reader = try BamReader(path: bam, engine: .htslib)
        // The native engine packs the plain layout as the parts come in, a
        // different way to the same rows.
        let native = try BamReader(path: bam, engine: .native)
        #expect(native.native != nil)
        let locus = Locus(contig: "chr1", start: 0, end: 5_000)
        let everything = try AlignmentWindow.fetch(reader: reader, locus: locus)
        let pinned: Set<UInt64> = [everything.nameHash[3], everything.nameHash[everything.count / 2]]
        let line = 1_000, junctions = [1_000, 1_100]
        var layouts = 0
        for viewAsPairs in [false, true] {
            for group in ReadRules.GroupKey.allCases {
                for key in ReadRules.SortKey.allCases {
                    for descending in [false, true] {
                        for pins in [Set<UInt64>(), pinned] {
                            var rules = ReadRules()
                            rules.sortKey = key
                            rules.sortDescending = descending
                            rules.groupBy = group
                            rules.filter.hideDuplicates = false
                            let window = try AlignmentWindow.fetch(reader: reader, locus: locus, viewAsPairs: viewAsPairs,
                                                                   pinned: pins, rules: rules, sortAt: line,
                                                                   junctions: junctions)
                            let expected = ReferenceLayout.layout(of: window, viewAsPairs: viewAsPairs, pinned: pins,
                                                                  rules: rules, line: line, junctions: junctions)
                            let label = "pairs \(viewAsPairs) group \(group) sort \(key) \(descending) pinned \(!pins.isEmpty)"
                            #expect(ReferenceLayout.difference(window, expected) == nil, "\(label)")
                            let built = try AlignmentWindow.fetch(reader: native, locus: locus, viewAsPairs: viewAsPairs,
                                                                  pinned: pins, rules: rules, sortAt: line,
                                                                  junctions: junctions)
                            #expect(ReferenceLayout.difference(built, expected) == nil, "native \(label)")
                            #expect(built.firstDifference(from: window) == nil, "native \(label)")
                            layouts += 1
                        }
                    }
                }
            }
        }
        #expect(layouts == 2 * ReadRules.GroupKey.allCases.count * ReadRules.SortKey.allCases.count * 4)
        #expect(everything.rowCount > 300)
    }
}
