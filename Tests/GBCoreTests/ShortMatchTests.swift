import Foundation
import Testing
@testable import GBCore

/// The Read pane's Realign card reports matches down to its minimum score,
/// 20 unless changed: bwa's -T, with -k short enough to seed one. At bwa's
/// own -T 30 a short soft clip came back unplaced, where BLAT places it.
/// With its mate, the read is aligned as a pair bwa scores up when
/// concordant, which it does only told the library's insert size.
@Test func theSeedFollowsTheMinimumScore() {
    #expect(Realigner.seedLength(forShortest: 20) == 15)
    #expect(Realigner.seedLength(forShortest: 30) == 19, "bwa's own 19 at bwa's own -T")
    #expect(Realigner.seedLength(forShortest: 100) == 19)
    #expect(Realigner.seedLength(forShortest: 12) == 10)
    var reporting = Realigner.Reporting.toolDefaults
    reporting.minimumScore = 20
    let arguments = reporting.arguments(for: .bwa)
    #expect(arguments.firstIndex(of: "-T").map { arguments[$0 + 1] } == "20")
}

@Test(.enabled(if: AlignerIndexes.executable("bwa") != nil))
func aTwentyBasePieceIsPlacedDownToItsScore() throws {
    try withGenome { bwa, reference, genome in
        let start = 12_345
        let piece = Array(genome.dropFirst(start).prefix(20))
        var mismatched = piece
        mismatched[2] = mismatched[2] == "A" ? "C" : "A"
        let reads = reference.deletingLastPathComponent().appendingPathComponent("pieces.fq")
        try ["exact": piece, "mismatch": mismatched].map { name, bases in
            "@\(name)\n\(String(bases))\n+\n\(String(repeating: "I", count: bases.count))\n"
        }.joined().write(to: reads, atomically: true, encoding: .utf8)

        func placed(_ score: Int?) throws -> [String: Int] {
            let extra = score.map { ["-k", "\(Realigner.seedLength(forShortest: $0))", "-T", "\($0)"] } ?? []
            let finished = try Subprocess.run(bwa, arguments: ["mem"] + extra + [reference.path, reads.path])
            var places: [String: Int] = [:]
            for line in String(decoding: finished.stdout, as: UTF8.self).split(separator: "\n") where !line.hasPrefix("@") {
                let fields = line.split(separator: "\t")
                if let flag = Int(fields[1]), flag & 4 == 0 { places[String(fields[0])] = Int(fields[3]) }
            }
            return places
        }

        #expect(try placed(nil).isEmpty, "bwa's own -T 30 places neither")
        let atTwenty = try placed(20)
        #expect(atTwenty["exact"] == start + 1)
        #expect(atTwenty["mismatch"] == nil, "a mismatch takes the 20 bp piece's score below 20")
        let mismatch = try #require(try placed(15)["mismatch"], "placed at a lower minimum score")
        #expect((start + 1...start + 4).contains(mismatch), "its first bases clipped at most")
    }
}

@Test(.enabled(if: AlignerIndexes.executable("bwa") != nil))
func aReadInARepeatIsPlacedByItsMateWhenAlignedAsAPair() throws {
    try withGenome(repeating: 5_000..<5_100, at: 15_000) { bwa, reference, genome in
        // The read sits in a stretch repeated at 15 kb; its mate, reverse,
        // 250 bp on, sits once. As sequenced, the mate is reverse complemented.
        let read = String(genome.dropFirst(5_000).prefix(100))
        let mateForward = String(genome.dropFirst(5_250).prefix(100))
        let mate = String(mateForward.reversed().map { ["A": "T", "C": "G", "G": "C", "T": "A"][$0] ?? $0 })
        let detail = ReadDetail(name: "pair1", contig: "chr1", position: 5_000, endPosition: 5_100, mappingQuality: 0,
                                flag: 99, cigar: "100M", isReverse: false, mateContig: "chr1", matePosition: 5_250,
                                insertSize: 350, leadingSoftClip: 0, trailingSoftClip: 0, tags: [], samLine: "")

        func primary(withMate: Bool, insert: (mean: Int, deviation: Int)?) throws -> Realigner.Hit {
            let configuration = Realigner.Configuration(tool: .bwa, executable: bwa.path, referencePath: reference.path,
                                                        includeMate: withMate, insertSize: insert,
                                                        reporting: .toolDefaults)
            let result = try Realigner.run(read: detail, sequence: read, mateSequence: withMate ? mate : nil,
                                           configuration: configuration)
            #expect(result.hits.allSatisfy { $0.position < 5_200 || $0.position > 14_900 }, "none of the mate's own")
            return try #require(result.hits.first { $0.origin == .record && !$0.isSecondary && !$0.isSupplementary })
        }

        #expect(try primary(withMate: false, insert: nil).mappingQuality == 0, "alone, the repeat leaves it anywhere")
        let paired = try primary(withMate: true, insert: (350, 35))
        #expect(paired.position == 5_001, "its mate's side of the repeat")
        #expect(paired.mappingQuality > 0)
    }
}

/// 20 kb of seeded random bases as chr1, a stretch of them copied over
/// another place when asked, indexed by bwa in a folder of the test's own.
private func withGenome(repeating stretch: Range<Int>? = nil, at copy: Int = 0,
                        _ body: (URL, URL, String) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bwa = URL(fileURLWithPath: try #require(AlignerIndexes.executable("bwa")))
    var state: UInt64 = 2026
    var bases = (0..<20_000).map { _ -> Character in
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Array("ACGT")[Int(state >> 62)]
    }
    if let stretch { bases.replaceSubrange(copy..<copy + stretch.count, with: bases[stretch]) }
    let genome = String(bases)
    let reference = folder.appendingPathComponent("ref.fa")
    try ">chr1\n\(genome)\n".write(to: reference, atomically: true, encoding: .utf8)
    #expect(try Subprocess.run(bwa, arguments: ["index", reference.path]).status == 0)
    try body(bwa, reference, genome)
}
