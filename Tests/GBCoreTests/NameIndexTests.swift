import Foundation
import Testing
@testable import GBCore

// swift-testing rather than XCTest: XCTest ships with Xcode, and the project
// must stay buildable with Command Line Tools alone.

@Test func hashIsStableForTheSameName() {
    #expect(NameHash.of("READ00000001") == NameHash.of("READ00000001"))
}

@Test func hashSeparatesDifferentNames() {
    #expect(NameHash.of("READ00000001") != NameHash.of("READ00000002"))
}

@Test func emptyNameHashesToOffsetBasis() {
    #expect(NameHash.of("") == 0xcbf2_9ce4_8422_2325)
}

@Test func indexRecordStaysSixteenBytes() {
    #expect(MemoryLayout<NameIndexRecord>.size == 16)
    #expect(MemoryLayout<NameIndexRecord>.stride == 16)
}

@Test func bucketIsDerivedFromTopHashByte() {
    let hash = NameHash.of("READ00000001")
    #expect(Int(hash >> 56) < NameIndexBuilder.bucketCount)
}

@Test func anIndexReadsBackWhatWasWritten() throws {
    let read = { (name: String, position: Int) in
        "\(name)\t0\tchr1\t\(position)\t60\t10M\t*\t0\t0\t" + String(repeating: "A", count: 10) + "\t*"
    }
    try withBam([read("alpha", 11), read("beta", 51), read("alpha", 101)]) { bam in
        let sidecar = bam + ".rni"
        _ = try NameIndexBuilder(bamPath: bam, outputPath: sidecar).build()
        let index = try NameIndexReader(path: sidecar)
        #expect(index.count == 3)
        #expect(index.isCurrent(forBam: bam))
        #expect(index.candidates(for: "alpha").map(\.position).sorted() == [10, 100])
        #expect(index.candidates(for: "beta").map(\.position) == [50])
        #expect(index.candidates(for: "gamma").isEmpty)
    }
}

@Test func anIndexsSizeIsKnownFromTheBaiBeforeItIsBuilt() throws {
    let reads = ["a\t0\tchr1\t101\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
                 "b\t0\tchr1\t201\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
                 "c\t16\tchr1\t301\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*"]
    try withBam(reads) { bam in
        let expected = try #require(NameIndexBuilder.indexBytes(forBam: bam))
        #expect(expected == Int64(NameIndexHeader.byteCount + 3 * NameIndexBuilder.recordSize))
        let built = bam + ".built.rni"
        _ = try NameIndexBuilder(bamPath: bam, outputPath: built).build()
        let size = try #require((try FileManager.default.attributesOfItem(atPath: built))[.size] as? NSNumber)
        #expect(size.int64Value == expected)
    }
}
