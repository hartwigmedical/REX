import Foundation
import Testing
@testable import GBCore

/// A load says the step it is on, what it has counted of it, and, once long
/// enough to notice, how long the step has taken.
@Test func aLoadSaysItsStepItsCountAndItsTime() {
    let progress = LoadProgress("Starting to read the reads in view")
    #expect(progress.line() == "Starting to read the reads in view")
    progress.step("Reading", counting: "parts", of: 12)
    progress.advance(by: 3)
    #expect(progress.line(at: progress.now.since) == "Reading, 3 of 12 parts")
    #expect(progress.line(at: progress.now.since.addingTimeInterval(2.4)) == "Reading, 3 of 12 parts · 2 s")
    progress.step("Placing 1,019 reads in rows")
    #expect(progress.now.done == nil && progress.now.total == nil)
}

/// A window's fetch says each step it takes, from reading the reads to
/// placing them in rows, with how many it places.
@Test func aWindowsFetchSaysItsSteps() throws {
    let bases = String(repeating: "A", count: 20)
    let records = (0..<3).map { "read\($0)\t0\tchr1\t\(10 + $0 * 5)\t60\t20M\t*\t0\t0\t\(bases)\t*" }
    try withBam(records) { bam in
        let progress = LoadProgress("Starting")
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 100),
                                               progress: progress, cacheWindow: false, prefetch: false)
        #expect(window.count == 3)
        #expect(progress.now.step == "Placing 3 reads in rows")
    }
}
