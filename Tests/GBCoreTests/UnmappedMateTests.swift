import Testing
@testable import GBCore

@Test func inspectingMappedReadReturnsItsUnmappedMate() throws {
    let records = [
        "placed\t133\tchr1\t101\t0\t*\t=\t101\t0\tCCCC\t*",
        "placed\t73\tchr1\t101\t60\t4M\t=\t101\t0\tAAAA\t*",
        "tail\t73\tchr1\t201\t60\t4M\t*\t0\t0\tGGGG\t*",
        "tail\t133\t*\t0\t0\t*\tchr1\t201\t0\tTTTT\t*",
    ]
    try withBam(records) { path in
        for engine in [ReadEngine.native, .htslib] {
            let reader = try BamReader(path: path, engine: engine)
            let placed = try #require(try reader.detail(contig: "chr1", position: 100, nameHash: NameHash.of("placed"), flag: 73))
            #expect(!placed.isUnmapped)
            #expect(placed.sequence == "AAAA")
            #expect(try reader.detail(contig: "chr1", position: 100, nameHash: NameHash.of("placed"))?.sequence == "AAAA")
            let mate = try #require(try reader.mate(of: placed).mate)
            #expect(mate.isUnmapped)
            #expect(mate.sequence == "CCCC")
            let tail = try #require(try reader.detail(contig: "chr1", position: 200, nameHash: NameHash.of("tail"), flag: 73))
            #expect(try reader.mate(of: tail).mate?.sequence == "TTTT")
            let collected = try reader.unmappedMates(of: [placed, tail, placed]).mates
            #expect(Set(collected.map(\.sequence)) == ["CCCC", "TTTT"])
            #expect(collected.count == 2)
            // A window of its own shows a mate only beside the read it is the mate of.
            #expect(mate.isMate(of: placed))
            #expect(!mate.isMate(of: tail))
            #expect(!placed.isMate(of: placed))
        }
    }
}

@Test func anUnmappedMateCopiesAsSequencedAndAsSamtoolsWritesIt() throws {
    let records = [
        // Stored reverse complemented, as bwa stores a mate it places beside a reverse read.
        "reversed\t121\tchr1\t101\t60\t4M\t=\t101\t0\tGGGA\tFFFF",
        "reversed\t181\tchr1\t101\t0\t*\t=\t101\t0\tAACG\tABCD",
        "forward\t137\tchr1\t201\t60\t4M\t=\t201\t0\tTTTT\t*",
        "forward\t69\tchr1\t201\t0\t*\t=\t201\t0\tACGT\t*",
        "single\t0\tchr1\t301\t60\t4M\t*\t0\t0\tACGG\tIIII",
    ]
    try withBam(records) { path in
        let reader = try BamReader(path: path)
        let read = try #require(try reader.detail(contig: "chr1", position: 100, nameHash: NameHash.of("reversed"), flag: 121))
        let reversed = try #require(try reader.mate(of: read).mate)
        #expect(reversed.isReverse)
        #expect(reversed.sequence == "AACG")
        #expect(reversed.sequenced == "CGTT")
        #expect(reversed.fasta == ">reversed/2\nCGTT\n")
        #expect(reversed.fastq == "@reversed/2\nCGTT\n+\nDCBA\n")

        let other = try #require(try reader.detail(contig: "chr1", position: 200, nameHash: NameHash.of("forward"), flag: 137))
        let forward = try #require(try reader.mate(of: other).mate)
        #expect(forward.sequenced == "ACGT")
        #expect(forward.fasta == ">forward/1\nACGT\n")
        // No qualities stored, so none are made up.
        #expect(forward.fastq == nil)

        let single = try #require(try reader.detail(contig: "chr1", position: 300, nameHash: NameHash.of("single")))
        #expect(single.fasta == ">single\nACGG\n")
        #expect(single.fastq == "@single\nACGG\n+\nIIII\n")
    }
}

@Test func theUnplacedTailIsSearchedOnlySoFarAndStopsWhenAsked() throws {
    // The mate is the last of 4,201 unplaced records, behind 2,100 pairs
    // neither end of which mapped.
    let unplaced = (0..<2_100).flatMap { index in
        ["synthetic\(index)\t77\t*\t0\t0\t*\t*\t0\t0\tACGT\t*", "synthetic\(index)\t141\t*\t0\t0\t*\t*\t0\t0\tACGT\t*"]
    }
    let records = ["far\t73\tchr1\t101\t60\t4M\t*\t0\t0\tGGGG\t*"] + unplaced
        + ["far\t133\t*\t0\t0\t*\tchr1\t101\t0\tTTTT\t*"]
    try withBam(records) { path in
        for engine in [ReadEngine.native, .htslib] {
            let reader = try BamReader(path: path, engine: engine)
            let read = try #require(try reader.detail(contig: "chr1", position: 100, nameHash: NameHash.of("far"), flag: 73))
            let found = try reader.mate(of: read)
            #expect(found.mate?.sequence == "TTTT")
            #expect(!found.stoppedShort)
            #expect(try reader.mate(of: read, unplacedLimit: 4_201).mate?.sequence == "TTTT")
            let cut = try reader.mate(of: read, unplacedLimit: 4_200)
            #expect(cut.mate == nil)
            #expect(cut.stoppedShort)
            let collected = try reader.unmappedMates(of: [read], unplacedLimit: 4_200)
            #expect(collected.mates.isEmpty)
            #expect(collected.stoppedShort)
            // Asked every 4,096 records, so another read's click ends it.
            #expect(throws: Stopped.self) { try reader.mate(of: read, shouldStop: { true }) }
        }
    }
}

@Test func aMateNotThereIsNotFoundRatherThanStoppedShort() throws {
    let records = [
        "alone\t73\tchr1\t101\t60\t4M\t=\t101\t0\tACGT\t*",
        "lonely\t97\tchr1\t201\t60\t4M\t=\t301\t104\tACGT\t*",
        "other\t77\t*\t0\t0\t*\t*\t0\t0\tACGT\t*",
        "other\t141\t*\t0\t0\t*\t*\t0\t0\tACGT\t*",
    ]
    try withBam(records) { path in
        let reader = try BamReader(path: path)
        let alone = try #require(try reader.detail(contig: "chr1", position: 100, nameHash: NameHash.of("alone"), flag: 73))
        let unmapped = try reader.mate(of: alone)
        #expect(unmapped.mate == nil)
        #expect(!unmapped.stoppedShort)
        let lonely = try #require(try reader.detail(contig: "chr1", position: 200, nameHash: NameHash.of("lonely"), flag: 97))
        let mapped = try reader.mate(of: lonely)
        #expect(mapped.mate == nil)
        #expect(!mapped.stoppedShort)
    }
}

@Test func readsInViewWhoseMateDidNotMapArePickedByTheirFlags() throws {
    let records = [
        "kept\t73\tchr1\t101\t60\t4M\t=\t101\t0\tACGT\t*",
        "kept\t133\tchr1\t101\t0\t*\t=\t101\t0\tACGT\t*",
        "reverse\t153\tchr1\t103\t60\t4M\t=\t103\t0\tACGT\t*",
        "pair\t99\tchr1\t105\t60\t4M\t=\t150\t49\tACGT\t*",
        "unpaired\t8\tchr1\t106\t60\t4M\t*\t0\t0\tACGT\t*",
        "secondary\t329\tchr1\t107\t0\t4M\t=\t107\t0\tACGT\t*",
        "supplementary\t2121\tchr1\t108\t60\t4M\t=\t108\t0\tACGT\t*",
        "outside\t73\tchr1\t501\t60\t4M\t=\t501\t0\tACGT\t*",
    ]
    try withBam(records) { path in
        for engine in [ReadEngine.native, .htslib] {
            let reader = try BamReader(path: path, engine: engine)
            let window = try AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 0, end: 1_000))
            // Every mapped record is there to be passed over, the unmapped mate alone left out.
            #expect(window.count == 7, "\(engine)")
            let view = Locus(contig: "chr1", start: 90, end: 200)
            #expect(Set(window.recordsWithUnmappedMates(overlapping: view).map(\.anyCigar)) == [
                AlignmentWindow.RecordKey(nameHash: NameHash.of("kept"), position: 100, flag: 73),
                AlignmentWindow.RecordKey(nameHash: NameHash.of("reverse"), position: 102, flag: 153),
            ], "\(engine)")
            #expect(window.recordsWithUnmappedMates(overlapping: Locus(contig: "chr2", start: 90, end: 200)).isEmpty)
        }
    }
}
