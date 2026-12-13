import Foundation
import Testing
@testable import GBCore

private let reads = (0..<4).map { index in
    "read\(index)\t0\tchr1\t\(10 + index * 20)\t60\t10M\t*\t0\t0\t" + String(repeating: "A", count: 10) + "\t*"
}
private let everything = Exporter.Selection(regions: [Locus(contig: "chr1", start: 0, end: 1000)])

private func bytes(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }

@Test func anExportCannotWriteOverItsSource() throws {
    try withBam(reads) { bam in
        let before = try bytes(bam)
        #expect(throws: ReadOnly.Refused.self) {
            try Exporter.exportBam(sourcePath: bam, index: nil, selection: everything,
                                   outputPrefix: String(bam.dropLast(4)))
        }
        #expect(try bytes(bam) == before)
    }
}

@Test func anExportCannotWriteOverItsSourceThroughALink() throws {
    try withBam(reads) { bam in
        let before = try bytes(bam)
        let link = (bam as NSString).deletingLastPathComponent + "/link.bam"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: bam)
        #expect(throws: ReadOnly.Refused.self) {
            try Exporter.exportBam(sourcePath: bam, index: nil, selection: everything,
                                   outputPrefix: link)
        }
        #expect(try bytes(bam) == before)
    }
}

@Test func readingIndexingAndExportingLeaveTheReadsAsTheyWere() throws {
    try withBam(reads) { bam in
        let sources = [bam, bam + ".bai"]
        let before = try sources.map(bytes)
        let folder = (bam as NSString).deletingLastPathComponent

        _ = try AlignmentWindow.fetch(reader: BamReader(path: bam),
                                      locus: Locus(contig: "chr1", start: 0, end: 1000))
        _ = try NameIndexBuilder(bamPath: bam, outputPath: bam + ".rni").build()
        _ = try Exporter.exportBam(sourcePath: bam, index: nil, selection: everything,
                                   outputPrefix: folder + "/subset")
        _ = try Exporter.exportTable(sourcePath: bam, sourceLabel: "reads", index: nil,
                                     selection: everything, columns: [], tags: [],
                                     outputPath: folder + "/subset.tsv")

        #expect(try sources.map(bytes) == before)
    }
}

@Test func nameIndexesAreKeptInREXsOwnFolderAndNeverBesideTheBam() throws {
    try withBam(reads) { bam in
        let folder = (bam as NSString).deletingLastPathComponent
        let store = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rex-name-indexes-\(UUID().uuidString)", isDirectory: true)
        NameIndexStore.override = store
        defer {
            NameIndexStore.override = nil
            try? FileManager.default.removeItem(at: store)
        }
        let sources = [bam, bam + ".bai"]
        let before = try sources.map(bytes)
        let beside = try FileManager.default.contentsOfDirectory(atPath: folder).sorted()

        // Named by a hash, in REX's folder, with nothing of the BAM's name.
        let path = NameIndexStore.path(forBam: bam)
        #expect(path.hasPrefix(store.path))
        #expect(!path.contains((bam as NSString).lastPathComponent))
        _ = try NameIndexBuilder(bamPath: bam, outputPath: path).build()
        #expect(NameIndexStore.existing(forBam: bam) == path)
        #expect(try NameIndexReader(path: path).isCurrent(forBam: bam))
        #expect(NameIndexStore.contents().count == 1)

        // Nothing new beside the BAM, and the BAM as it was.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder).sorted() == beside)
        #expect(try sources.map(bytes) == before)

        // Deleting them all takes the indexes and nothing else.
        try NameIndexStore.removeAll()
        #expect(NameIndexStore.contents().count == 0)
        #expect(try sources.map(bytes) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder).sorted() == beside)
    }
}

@Test func aStoppedExportWritesNothing() throws {
    let line = "read\t0\tchr1\t11\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*"
    try withBam([line]) { bam in
        let prefix = (bam as NSString).deletingLastPathComponent + "/export"
        #expect(throws: Stopped.self) {
            try Exporter.exportBam(sourcePath: bam, index: nil,
                                   selection: Exporter.Selection(names: [], regions: [Locus(contig: "chr1", start: 0, end: 100)]),
                                   outputPrefix: prefix, shouldStop: { true })
        }
        #expect(!FileManager.default.fileExists(atPath: prefix + ".bam"))
    }
}

@Test func anIndexCopyCannotBeWrittenOverASourceOrItsIndex() throws {
    try withBam(reads) { bam in
        let before = (try bytes(bam), try bytes(bam + ".bai"))
        let reader = try BamReader(path: bam)
        try withExtendedLifetime(reader) {
            let index = try reader.loadIndex()
            for target in [bam, bam + ".bai"] {
                #expect(throws: ReadOnly.Refused.self) {
                    try BamReader.saveIndexCopy(index, of: bam, indexPath: nil, to: target)
                }
            }
        }
        #expect(try (bytes(bam), bytes(bam + ".bai")) == before)
    }
}

@Test func aPictureCannotBeWrittenOverASource() throws {
    try withBam(reads) { bam in
        let before = try bytes(bam)
        #expect(throws: ReadOnly.Refused.self) {
            try ReadOnly.write(Data([0x89, 0x50, 0x4e, 0x47]), to: bam, against: [bam, nil])
        }
        #expect(try bytes(bam) == before)
    }
}

@Test func readingThroughTheNativeEngineLeavesTheReadsAsTheyWere() throws {
    try withBam(reads) { bam in
        let sources = [bam, bam + ".bai"]
        let before = try sources.map(bytes)
        let reader = try BamReader(path: bam, engine: .native)
        #expect(reader.engine == .native)
        _ = try AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 0, end: 1000))
        _ = try reader.forEachRecord(region: "chr1") { _ in true }
        _ = try reader.countRecords()
        reader.prefetch(around: Locus(contig: "chr1", start: 100, end: 200))
        Thread.sleep(forTimeInterval: 0.2)
        #expect(try sources.map(bytes) == before)
    }
}

@Test func anExportCannotWriteOverAnotherBamOpen() throws {
    // Named as another BAM open beside it, an export is refused before it
    // writes: replacing a file of the same name is one click in the panel.
    try withBam(reads) { first in
        try withBam(reads) { second in
            let before = try bytes(second)
            #expect(throws: ReadOnly.Refused.self) {
                try Exporter.exportBam(sourcePath: first, index: nil, selection: everything,
                                       outputPrefix: String(second.dropLast(4)), protecting: [second])
            }
            #expect(try bytes(second) == before)
        }
    }
}

@Test func aSliceCannotWriteOverAnotherBamOpen() throws {
    try withBam(reads) { first in
        try withBam(reads) { second in
            let before = try bytes(second)
            #expect(throws: ReadOnly.Refused.self) {
                try Slicer.slice(sourcePath: first, regions: [Locus(contig: "chr1", start: 0, end: 60)],
                                 outputPath: second, protecting: [second])
            }
            #expect(try bytes(second) == before)
        }
    }
}

@Test func aSessionCannotBeWrittenOverABamItNamesOrItsIndex() throws {
    try withBam(reads) { bam in
        let sources = [bam, bam + ".bai"]
        let before = try sources.map(bytes)
        var tab = Session.Tab()
        tab.bams = [Session.File(path: bam)]
        let session = Session(tabs: [tab])
        for target in sources {
            #expect(throws: ReadOnly.Refused.self) { try session.write(to: target) }
        }
        #expect(try sources.map(bytes) == before)
        // Beside the BAM it writes, an .xml as a .rexsession, and leaves the
        // reads as they were.
        for name in ["view.rexsession", "view.xml"] {
            let beside = (bam as NSString).deletingLastPathComponent + "/" + name
            try session.write(to: beside)
            #expect(try Session.read(from: beside).tabs.first?.bams.first?.path == bam)
        }
        #expect(try sources.map(bytes) == before)
    }
}

@Test func aViewRequestCannotBeWrittenOverABamItNamesOrItsIndex() throws {
    try withBam(reads) { bam in
        let folder = (bam as NSString).deletingLastPathComponent
        // An index named apart, as -i names one, and a reference, as -g does.
        let apart = folder + "/apart.bai"
        let fasta = folder + "/reference.fa"
        try FileManager.default.copyItem(atPath: bam + ".bai", toPath: apart)
        try Data(">chr1\nACGT\n".utf8).write(to: URL(fileURLWithPath: fasta))
        let sources = [bam, bam + ".bai", apart, fasta]
        let before = try sources.map(bytes)
        var request = ViewRequest()
        request.files = [bam]
        request.indexes = [bam: apart]
        request.reference = fasta
        request.locus = "chr1:1-100"
        for target in sources {
            #expect(throws: ReadOnly.Refused.self) { try request.write(to: target) }
        }
        #expect(try sources.map(bytes) == before)
        // A signed URL is never written at all, a file's or an index's.
        var signedFile = request
        signedFile.files.append("https://bucket.example/reads.bam?X-Goog-Signature=secret")
        var signedIndex = request
        signedIndex.indexes[bam] = "https://bucket.example/reads.bam.bai?X-Goog-Signature=secret"
        let elsewhere = folder + "/signed." + ViewRequest.fileExtension
        for signed in [signedFile, signedIndex] {
            #expect(throws: ViewRequest.Refused.self) { try signed.write(to: elsewhere) }
        }
        #expect(!FileManager.default.fileExists(atPath: elsewhere))
        let beside = folder + "/view." + ViewRequest.fileExtension
        try request.write(to: beside)
        #expect(try ViewRequest.read(from: beside) == request)
        #expect(try sources.map(bytes) == before)
    }
}

@Test func privateAlignerIndexesCannotReplaceTheReferenceOrItsFai() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fasta = folder.appendingPathComponent("reference.fa")
    try Data(">chr1\nACGT\n".utf8).write(to: fasta)
    let fai = URL(fileURLWithPath: fasta.path + ".fai")
    try Data("chr1\t4\t6\t4\t5\n".utf8).write(to: fai)
    let sources = [fasta, fai]
    let before = try sources.map { try Data(contentsOf: $0) }
    for destination in sources {
        #expect(throws: ReadOnly.Refused.self) {
            try RealignmentIndexStore.build(reference: fasta.path, tool: .bwa, root: destination, executable: "/usr/bin/true")
        }
    }
    #expect(try sources.map { try Data(contentsOf: $0) } == before)
}

@Test func anIndexReplacingTheBamExtensionIsProtected() throws {
    try withBam(reads) { bam in
        let stem = (bam as NSString).deletingPathExtension
        for suffix in [".bai", ".csi", ".crai"] {
            #expect(throws: ReadOnly.Refused.self) { try ReadOnly.check(stem + suffix, against: [bam]) }
        }
    }
}
