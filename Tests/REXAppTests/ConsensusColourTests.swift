import AppKit
import Testing
import GBCore
import CHTSlib
@testable import REXApp

/// Colour by Consensus tells duplex reads from simplex ones and from reads
/// that are no consensus: by Redux's UT, else by fgbio's aD and bD.
@Test func consensusReadsAreToldApartByTheirTags() throws {
    let bases = String(repeating: "A", count: 20)
    let records = [
        "dual\t0\tchr1\t11\t60\t20M\t*\t0\t0\t\(bases)\t*\tUT:Z:DUAL",
        "single\t0\tchr1\t12\t60\t20M\t*\t0\t0\t\(bases)\t*\tUT:Z:SINGLE",
        "none\t0\tchr1\t13\t60\t20M\t*\t0\t0\t\(bases)\t*\tUT:Z:NONE",
        "plain\t0\tchr1\t14\t60\t20M\t*\t0\t0\t\(bases)\t*",
        "both\t0\tchr1\t15\t60\t20M\t*\t0\t0\t\(bases)\t*\taD:i:3\tbD:i:2",
        "one\t0\tchr1\t16\t60\t20M\t*\t0\t0\t\(bases)\t*\taD:i:4\tbD:i:0",
    ]
    var settings = ViewSettings()
    settings.colourBy = .consensus
    var rules = ReadRules()
    rules.colourTags = settings.colourBy.tags
    let data = try window(records, rules: rules)
    let kinds = Dictionary(uniqueKeysWithValues: (0..<data.count).map { (Int(data.start[$0]), ReadsPicture.consensusKind(data, $0)) })
    #expect(kinds == [10: 2, 11: 1, 12: 0, 13: 0, 14: 2, 15: 1])
    // Read without the tags asked for, every read is no consensus.
    let untagged = try window(records, rules: ReadRules())
    #expect((0..<untagged.count).allSatisfy { ReadsPicture.consensusKind(untagged, $0) == 0 })
}

/// Choosing Consensus reads the view again with the tags it colours by.
@MainActor
@Test func colourByConsensusAsksForItsTags() {
    let model = BrowserModel(preferences: Preferences())
    #expect(model.rules.colourTags.isEmpty)
    model.settings.colourBy = .consensus
    #expect(model.rules.colourTags == ["UT", "aD", "bD"])
    #expect(model.rules.requiredTags.starts(with: ["UT", "aD", "bD"]))
    model.settings.colourBy = .strand
    #expect(model.rules.colourTags.isEmpty)
}

/// Reads on chr1, one a record, as a BAM in a folder of their own, fetched
/// as a window over chr1:1-60 under these rules.
private func window(_ records: [String], rules: ReadRules) throws -> AlignmentWindow {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sam = folder.appendingPathComponent("reads.sam")
    let bam = folder.appendingPathComponent("reads.bam").path
    try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:100\n" + records.joined(separator: "\n") + "\n")
        .write(to: sam, atomically: true, encoding: .utf8)
    let input = try #require(hts_open(sam.path, "r"))
    defer { hts_close(input) }
    let header = try #require(sam_hdr_read(input))
    defer { sam_hdr_destroy(header) }
    let record = try #require(bam_init1())
    defer { bam_destroy1(record) }
    let output = try #require(hts_open(bam, "wb"))
    #expect(sam_hdr_write(output, header) >= 0)
    while sam_read1(input, header, record) >= 0 { #expect(sam_write1(output, header, record) >= 0) }
    #expect(hts_close(output) == 0)
    #expect(sam_index_build(bam, 0) == 0)
    return try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 60),
                                     rules: rules)
}
