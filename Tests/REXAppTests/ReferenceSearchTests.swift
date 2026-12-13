import GBCore
import Foundation
import Testing
@testable import REXApp

private func emptyFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let real = try #require(realpath(folder.path, nil))
    defer { free(real) }
    return URL(fileURLWithPath: String(cString: real))
}

private func genome(_ relative: String, in folder: URL, chromosome1: Int) throws -> String {
    let path = folder.appendingPathComponent(relative).path
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                            withIntermediateDirectories: true)
    try ">chr1\nACGT\n".write(toFile: path, atomically: true, encoding: .utf8)
    try "chr1\t\(chromosome1)\t6\t60\t61\n".write(toFile: path + ".fai", atomically: true, encoding: .utf8)
    return path
}

@Test func findsAGenomeFoldersDownInWhateverLayoutItSits() throws {
    let folder = try emptyFolder()
    let fasta = try genome("downloads/hg38/v2/genome.fa", in: folder, chromosome1: 248_956_422)
    let found = ResourcePaths.search(in: folder.path, build: 38)
    #expect(found.reference == .elsewhere(fasta))
    var preferences = Preferences()
    preferences.resourceRoot = "/elsewhere"
    found.apply(to: &preferences)
    #expect(preferences.referencePaths["38"] == fasta)
    #expect(preferences.referencePath.isEmpty)
    #expect(preferences.resourceRoot == "/elsewhere")
    #expect(ResourcePaths.reference(of: preferences) == fasta)
}

@Test func theFolderTheGenomeSitsInWorksAsWellAsAnyAboveIt() throws {
    let folder = try emptyFolder()
    let fasta = try genome("downloads/hg38/v2/genome.fa", in: folder, chromosome1: 248_956_422)
    let beside = folder.appendingPathComponent("downloads/hg38/v2").path
    #expect(ResourcePaths.search(in: beside, build: 38).reference == .elsewhere(fasta))
}

@Test func aConventionalLayoutBecomesTheResourceRoot() throws {
    let folder = try emptyFolder()
    let fasta = try genome("work/hmf/ref_genome/38/GRCh38.fasta", in: folder, chromosome1: 248_956_422)
    let found = ResourcePaths.search(in: folder.path, build: 38)
    let root = folder.appendingPathComponent("work/hmf").path
    #expect(found.reference == .underRoot(fasta))
    #expect(found.root == root)
    var preferences = Preferences()
    preferences.referencePath = "/an/older/pick.fa"
    found.apply(to: &preferences)
    #expect(preferences.resourceRoot == root)
    #expect(preferences.referencePath == "/an/older/pick.fa")
    #expect(preferences.referencePaths["38"] == fasta)
    #expect(ResourcePaths.reference(of: preferences) == fasta)
}

@Test func theBuildAskedForWinsAndSmallFastasAreSkipped() throws {
    let folder = try emptyFolder()
    let older = try genome("b37/g37.fa", in: folder, chromosome1: 249_250_621)
    let newer = try genome("b38/one/two/g38.fa", in: folder, chromosome1: 248_956_422)
    _ = try genome("test/tiny.fa", in: folder, chromosome1: 1_000)
    #expect(ResourcePaths.search(in: folder.path, build: 38).reference == .elsewhere(newer))
    #expect(ResourcePaths.search(in: folder.path, build: 37).reference == .elsewhere(older))
    let tinyOnly = try emptyFolder()
    _ = try genome("test/tiny.fa", in: tinyOnly, chromosome1: 1_000)
    #expect(ResourcePaths.search(in: tinyOnly.path, build: 38).reference == .missing)
}

@Test func severalGenomesOfTheBuildAreListedToChooseFrom() throws {
    let folder = try emptyFolder()
    let masked = try genome("a/GRCh38_masked.fa", in: folder, chromosome1: 248_956_422)
    let plain = try genome("b/GRCh38_no_alt.fa", in: folder, chromosome1: 248_956_422)
    let older = try genome("c/hg19.fa", in: folder, chromosome1: 249_250_621)
    let found = ResourcePaths.search(in: folder.path, build: 38)
    #expect(found.reference == .missing)
    #expect(found.candidates.map(\.path) == [masked, plain, older])
    #expect(found.candidates.map(\.build) == [38, 38, 37])
    #expect(ResourcePaths.search(in: folder.path, build: 37).reference == .elsewhere(older))
}

@Test func aLoneGenomeOfAnotherBuildIsTakenAndKeptForItsBuild() throws {
    let folder = try emptyFolder()
    let older = try genome("hg19/hg19.fa", in: folder, chromosome1: 249_250_621)
    let found = ResourcePaths.search(in: folder.path, build: 38)
    #expect(found.reference == .elsewhere(older))
    var preferences = Preferences()
    found.apply(to: &preferences)
    #expect(preferences.referencePaths == ["37": older])
}

private func fasta(_ relative: String, in folder: URL, contigs: [(String, Int)]) throws -> String {
    let path = folder.appendingPathComponent(relative).path
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                            withIntermediateDirectories: true)
    try ">x\nACGT\n".write(toFile: path, atomically: true, encoding: .utf8)
    try contigs.map { "\($0.0)\t\($0.1)\t3\t60\t61\n" }.joined()
        .write(toFile: path + ".fai", atomically: true, encoding: .utf8)
    return path
}

@Test func aBamGetsTheReferenceItsContigsMatchWhicheverWasChosenLast() throws {
    let folder = try emptyFolder()
    let grch38 = try fasta("38/GRCh38.fa", in: folder, contigs: [("chr1", 248_956_422), ("chrM", 16_569)])
    let hg19 = try fasta("37/hg19.fa", in: folder, contigs: [("chr1", 249_250_621), ("chrM", 16_571)])
    var preferences = Preferences()
    preferences.rememberReference(grch38, build: 38)
    preferences.rememberReference(hg19, build: 37)
    let grch37Bam = [(name: "1", length: 249_250_621), (name: "MT", length: 16_569)]
    let grch38Bam = [(name: "chr1", length: 248_956_422), (name: "chrM", length: 16_569)]
    #expect(ResourcePaths.references(for: grch37Bam, build: 37, besideBam: nil, preferences: preferences) == [hg19])
    #expect(ResourcePaths.references(for: grch38Bam, build: 38, besideBam: nil, preferences: preferences) == [grch38])
    #expect(ResourcePaths.references(for: grch37Bam, build: 37, besideBam: nil, preferences: preferences,
                                     preferring: grch38) == [hg19])
    #expect(ResourcePaths.references(for: [], build: nil, besideBam: nil, preferences: preferences)
            == [hg19, grch38])
}

@Test func aGenomeWithoutItsFaiIsNamedSoItCanBeIndexed() throws {
    let folder = try emptyFolder()
    let big = folder.appendingPathComponent("GRCh38.fasta").path
    FileManager.default.createFile(atPath: big, contents: Data(">chr1\n".utf8))
    let handle = try #require(FileHandle(forWritingAtPath: big))
    try handle.truncate(atOffset: 1 << 30)
    try handle.close()
    FileManager.default.createFile(atPath: folder.appendingPathComponent("small.fa").path,
                                   contents: Data(">chr1\nACGT\n".utf8))
    let found = ResourcePaths.search(in: folder.path, build: 38)
    #expect(found.reference == .missing)
    #expect(found.unindexed == big)
}

@Test func aFolderWithNoGenomeChangesNothing() throws {
    var preferences = Preferences()
    preferences.resourceRoot = "/kept"
    preferences.referencePath = "/kept/genome.fa"
    let before = preferences
    let found = ResourcePaths.search(in: try emptyFolder().path, build: 38)
    #expect(found.reference == .missing)
    #expect(found.unindexed == nil)
    found.apply(to: &preferences)
    #expect(preferences == before)
}

@Test func theCommandsTheCardCopiesAreTheOnesSetupGives() throws {
    let setup = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("SETUP.md")
    #expect(try String(contentsOf: setup, encoding: .utf8).contains(ResourcePaths.downloadCommands))
}

@Test func anEnsemblFolderOrDriverPanelNamedForABuildServesThatBuildAlone() {
    #expect(ResourcePaths.build(namedIn: "/r/common-resources-public/ensembl_data_cache/38") == 38)
    #expect(ResourcePaths.build(namedIn: "/r/gene_panel/37/DriverGenePanel.37.tsv") == 37)
    #expect(ResourcePaths.build(namedIn: "/r/my_genes") == nil)
    var preferences = Preferences()
    preferences.driverPanelPath = URL(fileURLWithPath: #filePath).path
    #expect(preferences.driverPanelCandidate(build: 37) == preferences.driverPanelPath)
}

@Test func missingOrInvalidSettingsLeaveTheReferenceFolderUnchosen() throws {
    let folder = try emptyFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let settings = folder.appendingPathComponent("settings.json")
    #expect(Preferences.load(from: settings).resourceRoot.isEmpty)
    try Data("invalid JSON".utf8).write(to: settings)
    #expect(Preferences.load(from: settings).resourceRoot.isEmpty)
    try JSONEncoder().encode(Preferences()).write(to: settings)
    #expect(Preferences.load(from: settings).resourceRoot.isEmpty)
}

@Test func loadingSettingsKeepsTheChosenReferenceFolderEvenWhenUnavailable() throws {
    let folder = try emptyFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let settings = folder.appendingPathComponent("settings.json")
    var preferences = Preferences()
    preferences.resourceRoot = folder.appendingPathComponent("not-mounted/resources").path
    preferences.rememberReference("/not-mounted/reference.fa", build: 38)
    try JSONEncoder().encode(preferences).write(to: settings)
    #expect(Preferences.load(from: settings) == preferences)
}

@Test @MainActor func restartKeepsTheLastLocalGenomeAndSessionChoicesStayInTheirTab() async throws {
    let folder = try emptyFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let settings = folder.appendingPathComponent("settings.json")
    let newer = try genome("38.fa", in: folder, chromosome1: 248_956_422)
    let older = try genome("37.fa", in: folder, chromosome1: 249_250_621)
    let custom = try genome("custom.fa", in: folder, chromosome1: 4)
    var preferences = Preferences()
    preferences.rememberReference(newer, build: 38)
    preferences.rememberReference(older, build: 37)
    try JSONEncoder().encode(preferences).write(to: settings)
    let model = BrowserModel(preferences: Preferences.load(from: settings))
    model.lookForReference()
    for _ in 0..<1000 where !model.referenceLooked { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.referencePathInUse == older)
    #expect(model.preferences.referenceCandidates(besideBam: nil, build: 38).first == newer)

    var tab = Session.Tab()
    tab.reference = Session.File(path: custom)
    await model.restore(tab, from: folder.path)
    #expect(model.referencePathInUse == custom)
    #expect(model.preferences == preferences)

    model.loadReference(path: custom)
    try JSONEncoder().encode(model.preferences).write(to: settings)
    let saved = Preferences.load(from: settings)
    #expect(ResourcePaths.reference(of: saved) == custom)
    try FileManager.default.removeItem(atPath: custom + ".fai")
    #expect(ResourcePaths.reference(of: saved) == newer)
    #expect(saved.referencePath == custom)
}
