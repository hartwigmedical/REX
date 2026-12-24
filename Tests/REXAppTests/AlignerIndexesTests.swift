import Foundation
import Testing
@testable import GBCore
@testable import REXApp

/// Realign's indexes are locked to the pipeline's own: one place each comes
/// from, one folder each goes in, nothing picked or built, and a download is
/// ready only once every file is in.
@Suite(.serialized)
struct AlignerIndexesTests {
    @Test func eachBuildHasThePipelinesTwoIndexes() {
        #expect(AlignerIndexes.all.count == 4)
        for build in [GenomeBuild.v37, .v38] {
            let genome = try? #require(AlignerIndexes.spec(build, .genome))
            let transcripts = try? #require(AlignerIndexes.spec(build, .transcripts))
            #expect(genome?.tool == .bwa)
            #expect(genome?.files.count == 5, "the classic bwa index: amb, ann, bwt, pac, sa")
            #expect(genome?.source.description.hasPrefix("https://data.oncoanalyser.com/") == true)
            #expect(transcripts?.tool == .bwaMem2)
            #expect(transcripts?.files.count == 8, "the RNA genome, its .fai, the bwa-mem2 index and the contig mapping")
            #expect(transcripts?.sidecar?.hasSuffix(".contigs_mapping.tsv") == true)
            #expect(transcripts?.sidecar.map { transcripts?.files.contains($0) == true } == true)
            if case .dvc(let files)? = transcripts?.source {
                #expect(files.allSatisfy { $0.md5.count == 32 && $0.size > 0 })
                #expect(transcripts?.bytes == files.reduce(0) { $0 + $1.size })
            } else {
                Issue.record("GRCh\(build.rawValue) BWA + TARS is not from the pipeline resources")
            }
        }
        let grch38 = AlignerIndexes.spec(.v38, .genome)!
        #expect(grch38.files.contains("GRCh38_masked_exclusions_alts_hlas.fasta.bwt"))
        #expect(!grch38.files.contains { $0.hasSuffix(".0123") || $0.hasSuffix(".gridsscache") })
        #expect(AlignerIndexes.spec(.v38, .transcripts)?.fasta == "GRCh38_masked_exclusions_alts_hlas.with_rna_contigs.fasta")
        #expect(AlignerIndexes.dvcObject("c812972a39538245d4fa07ace9bc4a2f") == "files/md5/c8/12972a39538245d4fa07ace9bc4a2f")
    }

    @Test func aDownloadIsCheckedByTheMd5DvcKeepsItUnder() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("pipeline resources\n".utf8).write(to: file)
        #expect(try AlignerDownloads.md5(of: file) == "7183616bc244a43b471fc158b710f98c")
    }

    /// BWA + TARS's DVC buckets come from Settings, none built in, and its
    /// download asks for them, before fetching anything, while none are named.
    @Test func bwaTarsAsksForItsBucketsWhileNoneAreNamed() async {
        #expect(AlignerIndexes.buckets(named: " , ").isEmpty)
        #expect(AlignerIndexes.buckets(named: " gs://bucket-a/, bucket-b  bucket-c//") == ["bucket-a", "bucket-b", "bucket-c"])
        do {
            try await AlignerDownloads.fetch(AlignerIndexes.spec(.v38, .transcripts)!, from: [], against: []) { _, _, _ in }
            Issue.record("downloaded with no bucket named")
        } catch {
            #expect("\(error)".contains("name them in Settings, Google Cloud"))
        }
    }

    @Test func anIndexIsReadyOnlyWhenWholeAndMarked() throws {
        try withRoot { root in
            let spec = AlignerIndexes.spec(.v38, .genome)!
            #expect(AlignerIndexes.folder(of: spec).path == root.appendingPathComponent("GRCh38/genome").path)
            #expect(!AlignerIndexes.isReady(spec))

            let staging = AlignerIndexes.staging(of: spec)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            for name in spec.files.dropLast() { try Data("x".utf8).write(to: staging.appendingPathComponent(name)) }
            #expect(throws: HtsError.self) { try AlignerIndexes.install(spec, against: []) }
            #expect(!AlignerIndexes.isReady(spec), "a file short is not installed")

            try Data("x".utf8).write(to: staging.appendingPathComponent(spec.files.last!))
            let taken = AlignerIndexes.folder(of: spec).appendingPathComponent(spec.files[0]).path
            #expect(throws: ReadOnly.Refused.self) { try AlignerIndexes.install(spec, against: [taken]) }
            try AlignerIndexes.install(spec, against: [])
            #expect(AlignerIndexes.isReady(spec))
            #expect(!FileManager.default.fileExists(atPath: staging.path))

            try FileManager.default.removeItem(at: AlignerIndexes.folder(of: spec).appendingPathComponent(spec.files[2]))
            #expect(!AlignerIndexes.isReady(spec), "a file gone since is not ready")
        }
    }

    @Test func theLockedToolsAskForTheDownloadTheyNeed() throws {
        try withRoot { _ in
            do {
                _ = try TarsRun.lockedTools(for: .bwa, build: .v38, jar: nil)
                Issue.record("aligned with no index")
            } catch let problem as TarsRun.Problem {
                #expect(problem.download == AlignerIndexes.spec(.v38, .genome))
            }
            do {
                _ = try TarsRun.lockedTools(for: .bwaTars, build: nil, jar: nil)
                Issue.record("aligned with no build")
            } catch let problem as TarsRun.Problem {
                #expect(problem.download == nil)
                #expect(problem.description.contains("genome build"))
            }
        }
    }

    /// The whole download as REX makes it: the archive fetched, the index's
    /// files taken out of the folder in it, moved in, marked; the archive
    /// and the staging folder gone.
    @Test func aDownloadedArchiveIsUnpackedAndInstalled() async throws {
        try await withRoot { root in
            let spec = try archiveSpec(in: root, holding: ["amb", "ann", "bwt", "pac", "sa", "gridsscache"])
            try await AlignerDownloads.fetch(spec, against: []) { _, _, _ in }
            #expect(AlignerIndexes.isReady(spec))
            let kept = try FileManager.default.contentsOfDirectory(atPath: AlignerIndexes.folder(of: spec).path).sorted()
            #expect(kept == (spec.files + [AlignerIndexes.marker]).sorted(), "only the index's files and the marker")
            #expect(!FileManager.default.fileExists(atPath: AlignerIndexes.staging(of: spec).path))
        }
    }

    /// A read's hits landed on whichever read was in the pane by the time bwa
    /// was done, and Run bwa in a window popped out ran on the pane's read.
    @MainActor
    @Test(.enabled(if: AlignerIndexes.executable("bwa") != nil, "needs bwa"))
    func aRealignmentStaysWithTheReadItWasRunOn() async throws {
        try await withFolder { folder in
            let real = AlignerIndexes.root
            AlignerIndexes.root = folder.appendingPathComponent("indexes")
            defer { AlignerIndexes.root = real }

            // A made-up 20 kb genome, indexed under the name the pane looks for.
            var seed: UInt64 = 42
            let genome = String(decoding: (0..<20_000).map { _ -> UInt8 in
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Array("ACGT".utf8)[Int(seed >> 62)]
            }, as: UTF8.self)
            @Sendable func piece(_ start: Int) -> Substring { genome.dropFirst(start).prefix(100) }
            let spec = try #require(AlignerIndexes.spec(.v38, .genome))
            try FileManager.default.createDirectory(at: AlignerIndexes.folder(of: spec), withIntermediateDirectories: true)
            try ">chrT\n\(genome)\n".write(toFile: AlignerIndexes.prefix(of: spec), atomically: true, encoding: .utf8)
            let bwa = try #require(AlignerIndexes.executable("bwa"))
            try index(AlignerIndexes.prefix(of: spec), with: bwa)
            try Data(spec.source.description.utf8)
                .write(to: AlignerIndexes.folder(of: spec).appendingPathComponent(AlignerIndexes.marker))

            let bam = try madeUpBam("a", [
                "one\t0\tchr1\t1000\t60\t100M\t*\t0\t0\t\(piece(1_000))\t*",
                "two\t0\tchr1\t1010\t60\t100M\t*\t0\t0\t\(piece(15_000))\t*",
            ], in: folder, chr1: 248_956_422)
            let model = BrowserModel(preferences: Preferences())
            await model.open(path: bam, at: "chr1:900-1,300")?.value
            try await settled(model)
            let source = try #require(model.sources.first)
            #expect(model.realignBlocker == nil)
            @MainActor func open(_ name: String) async throws -> (read: ReadDetail, realignment: ReadRealignment) {
                let window = try #require(source.window)
                model.inspect(sourceId: source.id, index: try #require((0..<window.count).first { window.nameHash[$0] == NameHash.of(name) }))
                try await waitUntil { model.selectedRead?.name == name }
                return (try #require(model.selectedRead), model.realignment)
            }

            // Started on one read, which the pane then leaves for another.
            let one = try await open("one")
            model.realign(one.read, from: source.id, mate: .none, into: one.realignment)
            let two = try await open("two")
            try await waitUntil { !one.realignment.isRunning }
            #expect(one.realignment.result?.hits.map(\.position) == [1_001], "as a window popped out of it shows")
            #expect(two.realignment.result == nil, "not the other's hits")

            // Run on the first again, as its window does, the pane on the second.
            one.realignment.clear()
            model.realign(one.read, from: source.id, mate: .none, into: one.realignment)
            try await waitUntil { !one.realignment.isRunning }
            #expect(one.realignment.result?.hits.map(\.position) == [1_001])
            #expect(model.realignment === two.realignment && two.realignment.result == nil)
        }
    }

    @Test func anArchiveShortOfAFileIsNotInstalled() async throws {
        try await withRoot { root in
            let spec = try archiveSpec(in: root, holding: ["amb", "ann", "bwt", "pac"])
            await #expect(throws: HtsError.self) { try await AlignerDownloads.fetch(spec, against: []) { _, _, _ in } }
            #expect(!AlignerIndexes.isReady(spec))
            #expect(!FileManager.default.fileExists(atPath: AlignerIndexes.folder(of: spec).path))
        }
    }

    // MARK: - Helpers

    /// A spec like GRCh38's genome one, whose archive is a tar.gz in `root`
    /// holding `suffixes` of test.fasta in a folder, as the pipeline's does.
    private func archiveSpec(in root: URL, holding suffixes: [String]) throws -> AlignerIndexes.Spec {
        let source = root.appendingPathComponent("source", isDirectory: true)
        let inner = source.appendingPathComponent("gridss_index-test", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        for suffix in suffixes {
            try Data(repeating: 7, count: 4096).write(to: inner.appendingPathComponent("test.fasta.\(suffix)"))
        }
        let archive = source.appendingPathComponent("index.tar.gz")
        let tar = try Subprocess.run(URL(fileURLWithPath: "/usr/bin/tar"),
                                     arguments: ["-czf", archive.path, "-C", source.path, "gridss_index-test"])
        #expect(tar.status == 0)
        return AlignerIndexes.Spec(build: .v38, kind: .genome,
                                   source: .archive(url: archive.absoluteString, folder: "gridss_index-test"),
                                   fasta: "test.fasta", files: ["amb", "ann", "bwt", "pac", "sa"].map { "test.fasta.\($0)" },
                                   sidecar: nil, bytes: 30_000)
    }

    private func index(_ fasta: String, with bwa: String) throws {
        #expect(try Subprocess.run(URL(fileURLWithPath: bwa), arguments: ["index", fasta]).status == 0)
    }

    /// Runs with AlignerIndexes' root in a folder of the test's own, never
    /// REX's real one.
    private func withRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let real = AlignerIndexes.root
        AlignerIndexes.root = root
        defer {
            AlignerIndexes.root = real
            try? FileManager.default.removeItem(at: root)
        }
        try body(root)
    }

    private func withRoot(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let real = AlignerIndexes.root
        AlignerIndexes.root = root
        defer {
            AlignerIndexes.root = real
            try? FileManager.default.removeItem(at: root)
        }
        try await body(root)
    }
}
