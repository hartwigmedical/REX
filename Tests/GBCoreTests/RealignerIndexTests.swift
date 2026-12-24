import Foundation
import Testing
@testable import GBCore

// A reference of 3,000 bases over three contigs, and a bwa index for it whose
// .bwt is the size given; bwa wants at least half a byte a base there.
private func reference(bwt: Int) throws -> String {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appendingPathComponent("ref.fa").path
    try ">a\n".write(toFile: path, atomically: true, encoding: .utf8)
    try "a\t1000\t3\t60\t61\nb\t1500\t1024\t60\t61\nc\t500\t2600\t60\t61"
        .write(toFile: path + ".fai", atomically: true, encoding: .utf8)
    for suffix in [".amb", ".ann", ".pac", ".sa"] {
        FileManager.default.createFile(atPath: path + suffix, contents: Data([0]))
    }
    FileManager.default.createFile(atPath: path + ".bwt", contents: Data(count: bwt))
    return path
}

@Test func anIndexIsJudgedAgainstEveryContigOfItsReference() throws {
    #expect(Realigner.Tool.bwa.indexProblem(forReference: try reference(bwt: 1_500)) == nil)
    let short = Realigner.Tool.bwa.indexProblem(forReference: try reference(bwt: 1_400))
    #expect(short?.contains("incomplete") == true)
    let missing = try reference(bwt: 1_500)
    try FileManager.default.removeItem(atPath: missing + ".sa")
    #expect(Realigner.Tool.bwa.indexProblem(forReference: missing)?.contains("missing .sa") == true)
}

@Test func aMissingIndexComesWithTheCommandThatBuildsIt() {
    #expect(Realigner.Tool.bwaMem2.indexCommand(reference: "/refs/GRCh38.fa")?.command == "bwa-mem2 index /refs/GRCh38.fa")
    #expect(Realigner.Tool.bwa.indexCommand(reference: "/my refs/a.fa")?.command == "bwa index '/my refs/a.fa'")
    #expect(Realigner.Tool.minimap2.indexCommand(reference: "/refs/GRCh38.fa") == nil)
}

@Test func anIndexSymlinkIsJudgedByTheTargetFileSize() throws {
    let path = try reference(bwt: 1_500)
    defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
    let actual = path + ".actual-bwt"
    try FileManager.default.moveItem(atPath: path + ".bwt", toPath: actual)
    try FileManager.default.createSymbolicLink(atPath: path + ".bwt", withDestinationPath: actual)
    #expect(Realigner.Tool.bwa.indexProblem(forReference: path) == nil)
    try FileManager.default.removeItem(atPath: actual)
    #expect(Realigner.Tool.bwa.indexProblem(forReference: path)?.contains("missing") == true)
}

@Test func privateIndexBuildsLeaveSourcesAloneAndInvalidateWhenTheyChange() throws {
    let path = try reference(bwt: 1_500)
    let directory = URL(fileURLWithPath: (path as NSString).deletingLastPathComponent)
    defer { try? FileManager.default.removeItem(at: directory) }
    let sources = [path, path + ".fai"] + Realigner.Tool.bwa.indexSuffixes.map { path + $0 }
    let before = try sources.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    let executable = directory.appendingPathComponent("fake-bwa")
    let script = """
    #!/bin/sh
    for suffix in .amb .ann .pac .sa; do printf x > "$2$suffix"; done
    printf '%01500d' 0 > "$2.bwt"
    """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let root = directory.appendingPathComponent("private indexes")
    let built = try RealignmentIndexStore.build(reference: path, tool: .bwa, root: root, executable: executable.path)
    #expect(built.hasPrefix(root.path + "/"))
    #expect(RealignmentIndexStore.built(path, tool: .bwa, root: root) == built)
    #expect(Realigner.Tool.bwa.indexProblemAtPrefix(built) == nil)
    #expect(try sources.map { try Data(contentsOf: URL(fileURLWithPath: $0)) } == before)
    // A failed build is never published, and it can be retried.
    let failedRoot = directory.appendingPathComponent("failed indexes")
    #expect(throws: Error.self) {
        try RealignmentIndexStore.build(reference: path, tool: .bwa, root: failedRoot, executable: "/usr/bin/false")
    }
    #expect(RealignmentIndexStore.built(path, tool: .bwa, root: failedRoot) == nil)
    try Data(">a\nACGT\n".utf8).write(to: URL(fileURLWithPath: path))
    #expect(RealignmentIndexStore.built(path, tool: .bwa, root: root) == nil)
}

/// An index is found beside its reference, then under the reference's name
/// in the index folder when it holds as many bases, then built by REX; the
/// index folder is where one is built, and REX lists and deletes only its own.
@Test func anIndexIsFoundBesideThenInTheIndexFolderThenAsBuilt() throws {
    let path = try reference(bwt: 1_500)
    let directory = URL(fileURLWithPath: (path as NSString).deletingLastPathComponent)
    defer { try? FileManager.default.removeItem(at: directory) }
    // The folder is given, not set where the app keeps it: other tests set that.
    let chosen = directory.appendingPathComponent("indexes")
    try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
    #expect(RealignmentIndexStore.locate(path, tool: .bwa, folder: chosen).place == .beside)

    // Moved to the index folder under its name, it is found there while its
    // .ann holds the reference's 3,000 bases.
    let named = chosen.appendingPathComponent("ref.fa").path
    for suffix in Realigner.Tool.bwa.indexSuffixes {
        try FileManager.default.moveItem(atPath: path + suffix, toPath: named + suffix)
    }
    try "3000 3 11\n".write(toFile: named + ".ann", atomically: true, encoding: .utf8)
    #expect(RealignmentIndexStore.locate(path, tool: .bwa, folder: chosen) == .init(prefix: named, place: .folder))
    try "2999 3 11\n".write(toFile: named + ".ann", atomically: true, encoding: .utf8)
    #expect(RealignmentIndexStore.locate(path, tool: .bwa, folder: chosen) == .init(prefix: path, place: .none))

    // Built, it goes in the index folder, is found and listed, and deleting
    // it leaves the reference.
    let executable = directory.appendingPathComponent("fake-bwa")
    try Data("#!/bin/sh\nfor suffix in .amb .ann .pac .sa; do printf x > \"$2$suffix\"; done\nprintf '%01500d' 0 > \"$2.bwt\"\n".utf8)
        .write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let built = try RealignmentIndexStore.build(reference: path, tool: .bwa, root: chosen, executable: executable.path)
    #expect(built.hasPrefix(chosen.path + "/"))
    #expect(RealignmentIndexStore.locate(path, tool: .bwa, folder: chosen) == .init(prefix: built, place: .built))
    // REX's own folder may hold the person's own indexes: only this one is looked at.
    // The temporary folder is reached through a symbolic link, and listed by where it is.
    let mine = { (index: RealignmentIndexStore.BuiltIndex) in
        index.folder.resolvingSymlinksInPath().path.hasPrefix(chosen.resolvingSymlinksInPath().path + "/")
    }
    let listed = RealignmentIndexStore.builtIndexes(folder: chosen).filter(mine)
    #expect(listed.count == 1)
    #expect(listed.first?.tool == .bwa)
    #expect(listed.first.map { URL(fileURLWithPath: $0.reference).resolvingSymlinksInPath().path }
            == URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    try RealignmentIndexStore.delete(try #require(listed.first), folder: chosen)
    #expect(!RealignmentIndexStore.builtIndexes(folder: chosen).contains(where: mine))
    #expect(FileManager.default.fileExists(atPath: path) && FileManager.default.fileExists(atPath: path + ".fai"))
}

/// An index picked by any of its files, or the FASTA it sits beside, is
/// bwa-mem2's or bwa's as its files say, of the build its .ann's contigs
/// give, and is a reference's when it holds as many bases, whatever its name.
@Test func aPickedIndexIsFoundFromAnyOfItsFilesAndServesItsReference() throws {
    let path = try reference(bwt: 1_500)
    let directory = URL(fileURLWithPath: (path as NSString).deletingLastPathComponent)
    defer { try? FileManager.default.removeItem(at: directory) }
    // Moved under another name in a folder of its own.
    let elsewhere = directory.appendingPathComponent("indexes")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    let prefix = elsewhere.appendingPathComponent("other.fasta").path
    for suffix in Realigner.Tool.bwa.indexSuffixes {
        try FileManager.default.moveItem(atPath: path + suffix, toPath: prefix + suffix)
    }
    try "3000 3 11\n0 chr1 (null)\n0 248956422 0\n".write(toFile: prefix + ".ann", atomically: true, encoding: .utf8)
    let picked = try #require(RealignmentIndexStore.PickedIndex.from(file: prefix + ".bwt"))
    #expect(picked == RealignmentIndexStore.PickedIndex(prefix: prefix, tool: .bwa))
    #expect(RealignmentIndexStore.PickedIndex.from(file: prefix) == picked)
    #expect(RealignmentIndexStore.PickedIndex.from(file: path) == nil)
    #expect(picked.build == .v38)
    #expect(!picked.hasTranscripts)

    let empty = directory.appendingPathComponent("empty")
    #expect(RealignmentIndexStore.locate(path, tool: .bwa, folder: empty, picked: [picked])
            == .init(prefix: prefix, place: .picked))
    try "2999 3 11\n".write(toFile: prefix + ".ann", atomically: true, encoding: .utf8)
    #expect(RealignmentIndexStore.locate(path, tool: .bwa, folder: empty, picked: [picked]).place == .none)
}

/// An intron's bases were taken off the mismatches, though NM counts none of
/// them, so a spliced hit showed none.
@Test func aHitsMismatchesLeaveItsIntronsAlone() {
    let hit = Realigner.Hit(id: "1", contig: "chr1", position: 100, mappingQuality: 60, cigar: "50M1000N20M2I10M3D18M",
                            isReverse: false, isSecondary: false, isSupplementary: false, editDistance: 9,
                            alignmentScore: nil, queryLength: 100)
    #expect(hit.mismatchCount == 4 && hit.matchCount == 94)
    #expect(hit.targetGapCount == 2 && hit.targetGapBases == 1_003)
}
