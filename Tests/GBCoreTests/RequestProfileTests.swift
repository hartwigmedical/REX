import Foundation
import Testing
@testable import GBCore

/// Verify actual exported stacks, including concurrent workers, rather than
/// matching timing values which vary with the machine running the tests.
private func validateProfile(_ data: Data) throws -> Set<String> {
    let file = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let shared = try #require(file["shared"] as? [String: Any])
    let frames = try #require(shared["frames"] as? [[String: String]])
    let profiles = try #require(file["profiles"] as? [[String: Any]])
    for profile in profiles {
        var stack: [Int] = [], previous: UInt64 = 0
        let events = try #require(profile["events"] as? [[String: Any]])
        for event in events {
            let at = try #require(event["at"] as? UInt64)
            let frame = try #require(event["frame"] as? Int)
            #expect(at >= previous)
            #expect(frames.indices.contains(frame))
            previous = at
            if event["type"] as? String == "O" { stack.append(frame) }
            else { #expect(stack.popLast() == frame) }
        }
        #expect(stack.isEmpty)
    }
    return Set(frames.compactMap { $0["name"] })
}

@Test func requestProfilesKeepConcurrentStacksBalanced() throws {
    let profile = RequestProfile()
    let request = profile.begin("request")
    DispatchQueue.concurrentPerform(iterations: 16) { _ in
        let worker = profile.begin("worker")
        let child = profile.begin("child")
        profile.end(child)
        profile.end(worker)
    }
    profile.end(request)
    #expect(try validateProfile(profile.speedscopeData()) == ["request", "worker", "child"])
}

@Test func profilingAndRebuildingPreserveWindowsAndSources() throws {
    let records = (0..<300).map { "r\($0)\t0\tchr1\t\($0 + 1)\t60\t10M\t*\t0\t0\tAAAAAAAAAA\tIIIIIIIIII" }
    try withBam(records) { bam in
        let sources = [bam, bam + ".bai"]
        let before = try sources.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        for engine in [ReadEngine.native, .htslib] {
            let reader = try BamReader(path: bam, engine: engine)
            let locus = Locus(contig: "chr1", start: 0, end: 800)
            let expected = try AlignmentWindow.fetch(reader: reader, locus: locus, prefetch: false)
            let profile = RequestProfile()
            let rebuilt = try AlignmentWindow.fetch(reader: reader, locus: locus, profile: profile,
                cacheWindow: false, prefetch: false)
            #expect(rebuilt.firstDifference(from: expected) == nil)
            let cached = try AlignmentWindow.fetch(reader: reader, locus: locus, profile: profile, prefetch: false)
            #expect(cached.firstDifference(from: expected) == nil)
            let names = try validateProfile(profile.speedscopeData())
            #expect(names.contains("assemble columns"))
            if engine == .native { #expect(names.contains("window cache hit")) }
            for source in sources {
                #expect(throws: ReadOnly.Refused.self) { try profile.write(to: source, against: [bam]) }
            }
        }
        #expect(try sources.map { try Data(contentsOf: URL(fileURLWithPath: $0)) } == before)
    }
}
