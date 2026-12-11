import Testing
@testable import GBCore

/// A 50 base read on chr1, its mate where `mate` and `matePosition` say, and
/// the pair's insert as TLEN gives it.
private func line(_ name: String, flag: Int, at position: Int, mate: String = "=", matePosition: Int = 0,
                  insert: Int = 0) -> String {
    "\(name)\t\(flag)\tchr1\t\(position)\t60\t50M\t\(mate)\t\(matePosition)\t\(insert)\t"
        + String(repeating: "A", count: 50) + "\t*"
}

private func window(_ records: [String], rules: ReadRules = ReadRules(), at line: Int = 120) throws -> AlignmentWindow {
    var built: AlignmentWindow?
    try withBam(records, contigLength: 10_000, contigs: ["chr1", "chr2"]) { bam in
        built = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 2000),
                                          rules: rules, sortAt: line, junctions: [], junction: .init())
    }
    return try #require(built)
}

@Test func anInsertSizeFilterKeepsPairsWhoseMateIsOnAnotherContig() throws {
    let records = [
        line("near", flag: 99, at: 101, matePosition: 401, insert: 350),
        line("elsewhere", flag: 97, at: 111, mate: "chr2", matePosition: 5000),
        line("unmapped mate", flag: 73, at: 121, matePosition: 121),
        line("single", flag: 0, at: 131),
        line("far", flag: 97, at: 141, matePosition: 1001, insert: 910),
        line("near", flag: 147, at: 401, matePosition: 101, insert: -350),
    ]
    var rules = ReadRules()
    rules.filter.minimumInsertSize = 500
    let kept = try window(records, rules: rules)
    #expect(Set(kept.nameHash) == Set(["elsewhere", "far"].map { NameHash.of($0) }))
}

@Test func aSortByInsertSizeCountsAMateOnAnotherContigAsTheLargest() throws {
    let records = [
        line("small", flag: 97, at: 101, matePosition: 301, insert: 250),
        line("elsewhere", flag: 97, at: 101, mate: "chr2", matePosition: 5000),
        line("large", flag: 97, at: 101, matePosition: 1001, insert: 950),
    ]
    var rules = ReadRules()
    rules.sortKey = .insertSize
    rules.sortDescending = true
    let sorted = try window(records, rules: rules)
    let rows = Dictionary(uniqueKeysWithValues: (0..<sorted.count).map { (sorted.nameHash[$0], sorted.row[$0]) })
    #expect(rows[NameHash.of("elsewhere")] == 0)
    #expect(rows[NameHash.of("large")] == 1)
    #expect(rows[NameHash.of("small")] == 2)
}

@Test func bothMatesOfAPairFaceTheSameWay() throws {
    let records = [
        // Inward, the forward read on the left.
        line("inward", flag: 99, at: 101, matePosition: 401, insert: 350),
        // Outward, the reverse read on the left.
        line("outward", flag: 81, at: 151, matePosition: 451, insert: 350),
        // Starting at the same base: a fragment no longer than a read.
        line("together", flag: 99, at: 201, matePosition: 201, insert: 50),
        line("together", flag: 147, at: 201, matePosition: 201, insert: -50),
        line("same strand", flag: 113, at: 251, matePosition: 501, insert: 300),
        line("elsewhere", flag: 97, at: 261, mate: "chr2", matePosition: 50),
        line("single", flag: 0, at: 271),
        line("inward", flag: 147, at: 401, matePosition: 101, insert: -350),
        line("outward", flag: 161, at: 451, matePosition: 151, insert: -350),
        line("same strand", flag: 177, at: 501, matePosition: 251, insert: -300),
    ]
    let shown = try window(records)
    var facing: [UInt64: Set<AlignmentWindow.PairFacing>] = [:]
    for index in 0..<shown.count { facing[shown.nameHash[index], default: []].insert(shown.pairFacing(index)) }
    #expect(facing[NameHash.of("inward")] == [.inward])
    #expect(facing[NameHash.of("outward")] == [.outward])
    #expect(facing[NameHash.of("together")] == [.inward])
    #expect(facing[NameHash.of("same strand")] == [.sameStrand])
    #expect(facing[NameHash.of("elsewhere")] == [.mateElsewhere])
    #expect(facing[NameHash.of("single")] == [.unpaired])
    // Grouped by it, each pair stays in one group.
    var rules = ReadRules()
    rules.groupBy = .pairOrientation
    let grouped = try window(records, rules: rules)
    var groups: [UInt64: Set<Int8>] = [:]
    for index in 0..<grouped.count { groups[grouped.nameHash[index], default: []].insert(grouped.groupOf[index]) }
    #expect(groups.values.allSatisfy { $0.count == 1 })
}
