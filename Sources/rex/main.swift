import Foundation
import GBCore

let usage = """
rex, the Read EXaminer command line harness

  rex refs <bam>
        List reference sequences from the header.

  rex count <bam> [region]
        Count records. With a region, uses the index; equivalent to
        `samtools view -c <bam> [region]`.

  rex nameindex <bam> [output.rni]
        Build the read-name sidecar and report build time, peak RSS and
        bytes per record. Default output is REX's own name index folder.

  rex lookup <bam> <readname>
        Resolve a read name to its alignments via the sidecar.

  rex bench <dir>
        Validate the synthetic test bench against its manifest.

  rex genes <ensembl_dir> <gene> [driver_panel.tsv]
        Resolve a gene and dump its canonical transcript's exons. Checks the
        gene and exon caches parse correctly.

  rex window <bam> <locus>
        Time decoding alone against decoding plus storing, filtering and
        packing, which is what this project adds on top of htslib.

  rex firstread <bam> [index]
        Where the first mapped read sits, which is where a fresh open lands.

  rex coverage <bam> [index]
        Per contig read counts and estimated depth, read from the index
        alone. No records are decoded.

  rex depth <bam> <locus>
        Exact mean depth over one interval, by decoding its records.

  rex realign <bam> <readname> <reference.fasta> [tool]
             [-h N] [-c N] [-T N] [-a] [--bwa-defaults] [--no-tags]
        Realign a read with bwa-mem2, bwa or minimap2 and print the hits in
        IGV's BLAT columns. XA and SA tags are unfolded into hits of their
        own, which is where a low MAPQ read's other locations live. -h sets
        how many the aligner will report; bwa's own default of 5 reports
        none at all in a repeat.
        Verifies the aligner, its index and the whole realignment path.

  rex probe <url_or_path> [index] [reference.fasta]
        Open a source step by step and report exactly where it fails. Use this
        for remote and CRAM problems.

  rex locus <text> [more...]
        Parse locus strings against a fixed contig list and print the result.

  rex pan <source> <region> [count] [index] [reference]
        Fetch the same neighbourhood repeatedly, the way panning does, and
        report per fetch timings with and without the reader pool.

  rex aligners
        List the aligners installed and which references each can use, with
        the reason for any it cannot.

  rex selftest <bam>
        Framework-free invariant checks. XCTest and swift-testing both ship
        with Xcode, so this keeps M0 verifiable with Command Line Tools alone.

  rex truthset <bam> [--regions N] [--plans N] [--windows N] [--seed S] [--full]
        Hold the native engine to htslib: the same chunks planned, the same
        records byte for byte, the same windows under every setting, and with
        --full every record in the file. Exits 1 on any difference.

  rex speed <bam> [--regions N] [--pans N] [--scan N] [--seed S]
        Time both engines fetching the windows REX fetches, first and again,
        panning, and reading the start of the file end to end.

  rex session <bam> [--actions N] [--seed S] [--pause seconds]
        Take both engines through the same person-like session of jumps,
        pans, zooms and returns, and time every fetch it makes.

  rex fetch <bam> <locus> [times]
        Fetch one window again and again, as a change of setting refetches
        it, and report the first, median and best times. REX_ENGINE picks the
        engine; REX_NATIVE_TRACE=1 breaks each native fetch into its stages.

  rex benchmark <bam> <locus> [locus ...] --out report.json
        [--flamegraph trace.json] [--baseline report.json]
        [--alleles minQuality] [--downsample depth] [--iterations 20] [--warmup 3] [--tolerance 0.20]
        Benchmark rebuilds and cached returns, export request flame graphs,
        and fail on latency or window-memory regressions against a baseline.

  rex zoombench <bam> <locus> [--to 120000] [--step 1.05] [--hz 60] [--runs 3] [--rest 0.15]

  rex session1 <bam> [--actions N] [--seed S] [--pause seconds] [--out timings.tsv] [--tour replay.tour]
        The same session for one engine only, REX_ENGINE's, so another build
        given the same seed can be held to this one.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail(usage) }

do {
    switch command {

    case "refs":
        guard arguments.count >= 2 else { fail(usage) }
        let reader = try BamReader(path: arguments[1])
        for (i, name) in reader.referenceNames.enumerated() {
            print("\(name)\t\(reader.referenceLength(Int32(i)))")
        }

    case "count":
        guard arguments.count >= 2 else { fail(usage) }
        let reader = try BamReader(path: arguments[1], threads: 4)
        let started = Date()
        let count = arguments.count >= 3
            ? try reader.countRecords(region: arguments[2])
            : try reader.countRecords()
        let elapsed = Date().timeIntervalSince(started)
        print(count)
        FileHandle.standardError.write(Data("  \(formatDuration(elapsed))\n".utf8))

    case "nameindex":
        guard arguments.count >= 2 else { fail(usage) }
        let bamPath = arguments[1]
        let outputPath = arguments.count >= 3 ? arguments[2] : NameIndexStore.path(forBam: bamPath)

        let builder = NameIndexBuilder(bamPath: bamPath, outputPath: outputPath, threads: 4)
        let stats = try builder.build { done in
            FileHandle.standardError.write(Data("  \(done) records\r".utf8))
        }

        print("")
        print("records       \(stats.recordCount)")
        print("build time    \(formatDuration(stats.elapsedSeconds))")
        print("throughput    \(String(format: "%.0f", stats.recordsPerSecond)) records/s")
        print("peak RSS      \(formatBytes(stats.peakResidentBytes))")
        print("sidecar       \(formatBytes(stats.outputBytes))")
        print("bytes/record  \(String(format: "%.1f", stats.bytesPerRecord))")

    case "lookup":
        guard arguments.count >= 3 else { fail(usage) }
        let bamPath = arguments[1]
        let name = arguments[2]
        let reader = try NameIndexReader(path: NameIndexStore.existing(forBam: bamPath) ?? bamPath + ".rni")
        if !reader.isCurrent(forBam: bamPath) {
            FileHandle.standardError.write(Data("warning: sidecar is stale, rebuild it\n".utf8))
        }
        let bam = try BamReader(path: bamPath)
        var found = 0
        for candidate in reader.candidates(for: name) {
            guard let contig = bam.referenceName(candidate.tid) else { continue }
            let region = "\(contig):\(candidate.position + 1)-\(candidate.position + 1)"
            try bam.forEachRecord(region: region) { record in
                if record.position == Int64(candidate.position) && record.queryName == name {
                    let kind = record.isSupplementary ? "supplementary"
                             : record.isSecondary ? "secondary" : "primary"
                    print("\(contig)\t\(record.position + 1)\tMAPQ \(record.mappingQuality)\t\(kind)")
                    found += 1
                }
                return true
            }
        }
        if found == 0 { print("no alignments found for \(name)") }

    case "bench":
        guard arguments.count >= 2 else { fail(usage) }
        try runBench(directory: arguments[1])

    case "genes":
        guard arguments.count >= 3 else { fail(usage) }
        let catalog = try GeneCatalog(directory: arguments[1])
        if arguments.count >= 4 {
            catalog.applyDriverPanel(path: arguments[3])
        }
        guard let gene = catalog.gene(named: arguments[2]) else {
            fail("no gene named \(arguments[2]) in \(catalog.count) genes")
        }
        print("gene        \(gene.name)  \(gene.id)")
        print("locus       \(gene.contig):\(gene.start)-\(gene.end)  \(gene.isForward ? "+" : "-")")
        print("band        \(gene.band)")
        print("driver      \(gene.isDriver ? gene.driverType : "no")")

        let exons = try ExonCatalog(directory: arguments[1])
        print("indexed     \(exons.indexedGenes) genes")
        guard let transcript = exons.canonicalTranscript(forGene: gene.id) else {
            fail("no transcript found for \(gene.name)")
        }
        print("transcript  \(transcript.name)  \(transcript.biotype)")
        print("span        \(transcript.start)-\(transcript.end)")
        print("exons       \(transcript.exons.count)")
        for exon in transcript.exons.prefix(6) {
            print("  \(exon.rank)\t\(exon.start)-\(exon.end)")
        }
        // Exons must sit inside the gene body; a wrong byte offset shows up here.
        let stray = transcript.exons.filter { $0.start < gene.start - 1 || $0.end > gene.end + 1 }
        if stray.isEmpty {
            print("check       all exons inside the gene body")
        } else {
            fail("\(stray.count) exon(s) fall outside \(gene.name), the index is wrong")
        }

    case "realign":
        guard arguments.count >= 4 else { fail(usage) }
        let bamPath = arguments[1]
        let readName = arguments[2]
        let referencePath = arguments[3]
        let tool = arguments.count >= 5
            ? (Realigner.Tool(rawValue: arguments[4]) ?? .bwaMem2) : .bwaMem2

        print("aligner     \(tool.rawValue)")
        guard let executable = Realigner.resolveExecutable(tool.executableName) else {
            fail("\(tool.rawValue) not found. Installed: "
                 + Realigner.availableTools.map(\.rawValue).joined(separator: ", "))
        }
        print("executable  \(executable)")
        print("reference   \(URL(fileURLWithPath: referencePath).lastPathComponent)")
        if let problem = tool.indexProblem(forReference: referencePath) {
            fail("index problem: \(problem)")
        }
        print("index       ready")

        // Locate the read, preferring the sidecar so any read in the file works.
        let reader = try BamReader(path: bamPath, threads: 4)
        let hash = NameHash.of(readName)
        var detail: ReadDetail?

        if let sidecar = NameIndexStore.existing(forBam: bamPath), let index = try? NameIndexReader(path: sidecar) {
            for candidate in index.candidates(for: hash) {
                guard let contig = reader.referenceName(candidate.tid) else { continue }
                if let found = try reader.detail(contig: contig,
                                                 position: Int(candidate.position),
                                                 nameHash: hash) {
                    detail = found
                    break
                }
            }
        }
        guard let read = detail else { fail("no read named \(readName), is there a .rni sidecar?") }

        print("read        \(read.contig):\(read.position + 1)  MAPQ \(read.mappingQuality)  \(read.cigar)")

        guard let sequence = Realigner.sequence(for: .fullRead, of: read) else {
            fail("that read carries no sequence")
        }
        print("query       \(sequence.count) bp")

        // The reporting flags, so the terminal can reproduce what the app runs.
        var reporting = Realigner.Reporting()
        for (index, argument) in arguments.enumerated() {
            let next = index + 1 < arguments.count ? Int(arguments[index + 1]) : nil
            switch argument {
            case "-h": if let next { reporting.xaHitLimit = next }
            case "-c": if let next { reporting.maxSeedOccurrence = next }
            case "-T": if let next { reporting.minimumScore = next }
            case "-a": reporting.allAlignments = true
            case "--bwa-defaults": reporting = Realigner.Reporting.toolDefaults
            case "--no-tags": reporting.expandTags = false
            default: break
            }
        }

        let result = try Realigner.run(
            read: read, sequence: sequence, mateSequence: nil,
            configuration: Realigner.Configuration(tool: tool,
                                                   referencePath: referencePath,
                                                   reporting: reporting))

        print("")
        print("\(result.hits.count) hit(s) in \(String(format: "%.2f", result.elapsedSeconds))s")
        // IGV's BLAT column names, so the two can be read side by side.
        print("  chr\tstart\tend\tstrand\tscore\tmatch\tmis-match\trep. match\tN's"
              + "\tQ gap count\tQ gap bases\tT gap count\tT gap bases\tMAPQ\tfrom\tCIGAR")
        for hit in result.hits {
            let same = hit.contig == read.contig && abs(hit.position - (read.position + 1)) < 50
            print("  \(hit.contig)\t\(hit.position - 1)\t\(hit.endPosition - 1)"
                  + "\t\(hit.isReverse ? "-" : "+")\t\(hit.pslScore)\t\(hit.matchCount)"
                  + "\t\(hit.mismatchCount)\t\(hit.repeatMatchCount.map(String.init) ?? "-")"
                  + "\t\(hit.ambiguousCount)\t\(hit.queryGapCount)\t\(hit.queryGapBases)"
                  + "\t\(hit.targetGapCount)\t\(hit.targetGapBases)"
                  + "\t\(hit.mappingQualityText)\t\(hit.kind)\t\(hit.cigar)"
                  + (same ? "\tsame place" : ""))
        }
        if !result.stderrTail.isEmpty { print("\nnote: \(result.stderrTail)") }

    case "window":
        guard arguments.count >= 3 else { fail(usage) }
        let reader = try BamReader(path: arguments[1], threads: 4)
        guard let target = Locus.parse(arguments[2], contigLength: { name in
            reader.referenceId(name).map { reader.referenceLength($0) }
        }) else { fail("could not read '\(arguments[2])' as a locus") }

        // Two passes over the same records: one that only decodes, one that
        // also stores, filters and packs. The difference is what this project
        // costs on top of htslib.
        let rawStart = Date()
        var seen = 0
        _ = try reader.forEachRecord(region: target.regionString) { _ in seen += 1; return true }
        let rawSeconds = Date().timeIntervalSince(rawStart)

        let builtStart = Date()
        let window = try AlignmentWindow.fetch(reader: reader, locus: target,
                                               loadSequence: true)
        let builtSeconds = Date().timeIntervalSince(builtStart)

        // What the Filter panel counts once the view rests, here over the
        // whole window.
        let countStart = Date()
        let counts = window.filterCounts(over: target.start..<target.end)
        let countSeconds = Date().timeIntervalSince(countStart)

        print("records          \(seen)")
        print("iterate only     \(String(format: "%.3f", rawSeconds))s"
              + "  \(Int(Double(seen) / max(rawSeconds, 0.0001) / 1000)) k/s")
        print("build and pack   \(String(format: "%.3f", builtSeconds))s"
              + "  \(Int(Double(seen) / max(builtSeconds, 0.0001) / 1000)) k/s")
        print("kept             \(window.count) in \(window.rowCount) rows")
        print("filter counts    \(String(format: "%.1f", countSeconds * 1000)) ms"
              + "  \(counts.total) reads, \(window.leftOut.count) left out")
        print("overhead         "
              + String(format: "%.1fx", builtSeconds / max(rawSeconds, 0.0001)))
        print("bytes            \(window.approximateBytes / 1_048_576) MB")

    case "firstread":
        guard arguments.count >= 2 else { fail(usage) }
        let reader = try BamReader(path: arguments[1],
                                   indexPath: arguments.count >= 3 ? arguments[2] : nil)
        let started = Date()
        if let found = CoverageSurvey.firstRead(reader: reader) {
            print("\(found.contig):\(found.position + 1) in "
                  + "\(String(format: "%.3f", Date().timeIntervalSince(started)))s")
        } else {
            print("no mapped reads")
        }

    case "coverage":
        guard arguments.count >= 2 else { fail(usage) }
        let reader = try BamReader(path: arguments[1],
                                   indexPath: arguments.count >= 3 ? arguments[2] : nil)
        let started = Date()
        let contigs = try CoverageSurvey.perContig(reader: reader)
        let elapsed = Date().timeIntervalSince(started)
        let readLength = CoverageSurvey.sampleReadLength(reader: reader,
                                                         contig: contigs.first?.name ?? "chr1")
        print("read length \(readLength) bp (sampled)")
        print("index read in \(String(format: "%.3f", elapsed))s, no records decoded")
        print("")
        print("contig\tlength\tmapped\tunmapped\test depth")
        for contig in contigs.prefix(30) {
            print("\(contig.name)\t\(contig.length)\t\(contig.mapped)\t\(contig.unmapped)"
                  + "\t\(String(format: "%.1f", contig.estimatedDepth(readLength: readLength)))")
        }
        print("")
        print("unplaced \(try CoverageSurvey.unplaced(reader: reader))")

    case "depth":
        guard arguments.count >= 3 else { fail(usage) }
        let reader = try BamReader(path: arguments[1])
        guard let target = Locus.parse(arguments[2], contigLength: { name in
            reader.referenceId(name).map { reader.referenceLength($0) }
        }) else {
            fail("could not read '\(arguments[2])' as a locus")
        }
        let started = Date()
        let result = try CoverageSurvey.interval(reader: reader, contig: target.contig,
                                                 start: target.start, end: target.end)
        print("\(target.displayString)\tmean \(String(format: "%.1f", result.meanDepth))"
              + "\tcovered \(String(format: "%.1f%%", result.coveredFraction * 100))"
              + "\treads \(result.readCount)"
              + "\tin \(String(format: "%.3f", Date().timeIntervalSince(started)))s")

    case "probe":
        guard arguments.count >= 2 else { fail(usage) }
        let target = arguments[1]
        let indexArgument = arguments.count >= 3 && !arguments[2].isEmpty ? arguments[2] : nil
        let referenceArgument = arguments.count >= 4 ? arguments[3] : nil

        print("source      \(target)")
        print("index       \(indexArgument ?? "conventional name beside the data")")
        print("reference   \(referenceArgument ?? "none given")")
        print("")

        func step(_ label: String, _ work: () throws -> String) {
            do {
                print("  ok   \(label): \(try work())")
            } catch {
                print("  FAIL \(label): \(error)")
            }
        }

        var reader: BamReader?
        step("open") {
            let opened = try BamReader(path: target, indexPath: indexArgument, threads: 4,
                                       referenceFasta: referenceArgument)
            reader = opened
            return opened.isCram ? "CRAM" : "BAM or SAM"
        }
        guard let reader else { fail("could not open the source") }

        step("header") { "\(reader.referenceCount) reference sequences" }
        step("remote") { reader.isRemote ? "yes, region queries only" : "no, local" }

        // A quiet contig would make a broken source look fine, so the probe
        // hunts for one that actually has reads.
        var probeRegion: String?
        var probeCount = 0
        for (offset, name) in reader.referenceNames.enumerated().prefix(40) {
            let length = reader.referenceLength(Int32(offset))
            let region = "\(name):1-\(length)"
            if let found = try? reader.countRecords(region: region), found > 0 {
                probeRegion = region
                probeCount = found
                break
            }
        }

        step("index and region query") {
            guard let probeRegion else {
                return "no reads found on the first 40 contigs, which may be correct"
            }
            return "\(probeCount) records in \(probeRegion)"
        }

        // Decoding is what actually needs the reference on a CRAM.
        step("decode a record") {
            guard let probeRegion else { return "nothing to decode" }
            var described = "region had no records"
            _ = try reader.forEachRecord(region: probeRegion) { record in
                described = "\(record.queryName), \(gbQueryLength(record)) bases, "
                    + "\(record.isReverse ? "reverse" : "forward")"
                return false
            }
            return described
        }

    case "locus":
        guard arguments.count >= 2 else { fail(usage) }
        let contigs = ["chr1": 248956422, "chr17": 83257441, "chrM": 16569, "2": 242193529]
        for text in arguments.dropFirst() {
            if let locus = Locus.parse(text, contigLength: { contigs[$0] }) {
                print("  \(text.replacingOccurrences(of: "\t", with: "\\t"))\t-> \(locus.displayString)  (\(locus.length) bp)")
            } else {
                print("  \(text.replacingOccurrences(of: "\t", with: "\\t"))\t-> could not parse")
            }
        }

    case "pan":
        guard arguments.count >= 3 else { fail(usage) }
        let target = arguments[1]
        let seed = arguments[2]
        let repeats = arguments.count >= 4 ? (Int(arguments[3]) ?? 8) : 8
        let indexArgument = arguments.count >= 5 && !arguments[4].isEmpty ? arguments[4] : nil
        let referenceArgument = arguments.count >= 6 ? arguments[5] : nil

        let probe = try BamReader(path: target, indexPath: indexArgument, threads: 4,
                                  referenceFasta: referenceArgument)
        guard let start = Locus.parse(seed, contigLength: { name in
            probe.referenceNames.firstIndex(of: name).map { probe.referenceLength(Int32($0)) }
        }) else { fail("could not read '\(seed)' as a locus") }

        print("source   \(target)")
        print("start    \(start.displayString)")
        print("fetches  \(repeats), stepping one window at a time")
        print("")

        let key = ReaderPool.Key(path: target, indexPath: indexArgument,
                                 referenceFasta: referenceArgument)

        /// Steps across the region the way panning does.
        func sweep(pooled: Bool) -> (total: Double, first: Double, reads: Int) {
            var elapsed: [Double] = []
            var reads = 0
            var locus = start
            for _ in 0..<repeats {
                let began = Date()
                if pooled {
                    let window = try? ReaderPool.shared.withReader(key) { reader in
                        try AlignmentWindow.fetch(reader: reader, locus: locus)
                    }
                    reads += window?.count ?? 0
                } else {
                    if let reader = try? BamReader(path: target, indexPath: indexArgument,
                                                   threads: 4, referenceFasta: referenceArgument),
                       let window = try? AlignmentWindow.fetch(reader: reader, locus: locus) {
                        reads += window.count
                    }
                }
                elapsed.append(Date().timeIntervalSince(began))
                locus = locus.panned(by: locus.length)
            }
            return (elapsed.reduce(0, +), elapsed.first ?? 0, reads)
        }

        ReaderPool.shared.evictAll()
        let fresh = sweep(pooled: false)
        ReaderPool.shared.evictAll()
        let pooled = sweep(pooled: true)

        func line(_ label: String, _ result: (total: Double, first: Double, reads: Int)) {
            let each = result.total / Double(repeats)
            print(String(format: "  %-22s total %6.2fs   first %6.3fs   each %6.3fs   %d reads",
                         (label as NSString).utf8String!, result.total, result.first,
                         each, result.reads))
        }

        line("reader per fetch", fresh)
        line("pooled reader", pooled)
        if pooled.total > 0 {
            print(String(format: "\n  %.1fx faster with the pool, %@",
                         fresh.total / pooled.total, ReaderPool.shared.summary))
        }

    case "aligners":
        print("installed  " + (Realigner.availableTools.map(\.rawValue).joined(separator: ", ")))
        print("")
        let searchRoots = [
            "~/Documents/hartwig/data/rna/ref_genome/38",
            "~/Documents/hartwig/data/rna/ref_genome/37",
            "~/Documents/hartwig/pipeline-resources/reference_genome/38",
            "~/Documents/hartwig/pipeline-resources/reference_genome_rna/38",
        ].map { NSString(string: $0).expandingTildeInPath }

        for tool in Realigner.Tool.allCases {
            let installed = Realigner.resolveExecutable(tool.executableName) != nil
            print("\(tool.rawValue)\(installed ? "" : "  (not installed)")")
            let usable = Realigner.indexedReferences(near: searchRoots, tool: tool)
            if usable.isEmpty {
                print("  no reference with a sound index")
            }
            for path in usable {
                print("  usable  \(URL(fileURLWithPath: path).lastPathComponent)")
            }
            // Anything rejected, and why, since a silent omission is worse than
            // a stated reason.
            for full in searchRoots.flatMap(ReferenceFiles.fastas(in:)) {
                guard ReferenceFiles.isIndexed(full), !usable.contains(full),
                      let problem = tool.indexProblem(forReference: full) else { continue }
                if problem.hasPrefix("index is missing") { continue }
                print("  reject  \(URL(fileURLWithPath: full).lastPathComponent)")
                print("            \(problem)")
            }
            print("")
        }

    case "truthset":
        if try !runTruthSet(arguments) { exit(1) }

    case "speed":
        try runSpeed(arguments)

    case "session":
        try runSession(arguments)

    case "fetch":
        // rex fetch <bam> <locus> [times]: one window fetched again and again.
        guard arguments.count >= 3 else { fail(usage) }
        let reader = try BamReader(path: arguments[1], threads: 4)
        guard let locus = Locus.parse(arguments[2], contigLength: { name in
            reader.referenceId(name).map { reader.referenceLength($0) }
        }) else { fail("could not read '\(arguments[2])' as a locus") }
        let times = arguments.count >= 4 ? Int(arguments[3]) ?? 20 : 20
        var elapsed: [Double] = []
        var reads = 0
        var faults = 0
        func minorFaults() -> Int {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Int(usage.ru_minflt)
        }
        for _ in 0..<times {
            let before = minorFaults()
            let began = DispatchTime.now().uptimeNanoseconds
            reads = try AlignmentWindow.fetch(reader: reader, locus: locus).count
            elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6)
            faults = minorFaults() - before
        }
        let sorted = elapsed.sorted()
        print(String(format: "%@ engine, %d reads: first %.2f ms, median %.2f ms, best %.2f ms, %d page faults a fetch",
                     reader.engine.rawValue, reads, elapsed[0], sorted[sorted.count / 2], sorted[0], faults))

    case "benchmark":
        try runRequestBenchmark(arguments)

    case "zoombench":
        try runZoomBenchmark(arguments)

    case "session1":
        let engine = ReadEngine.preferred
        try runSingleSessionCommand(arguments, label: "this build, \(engine.rawValue)") {
            try BamReader(path: $0, threads: 4, engine: engine)
        }

    case "selftest":
        guard arguments.count >= 2 else { fail(usage) }
        try runSelfTest(bamPath: arguments[1])

    default:
        fail(usage)
    }
} catch {
    fail("error: \(error)")
}


// MARK: - Self test

func runSelfTest(bamPath: String) throws {
    var failures = 0

    func check(_ label: String, _ condition: Bool, _ detail: String = "") {
        let mark = condition ? "ok  " : "FAIL"
        print("  \(mark) \(label)\(detail.isEmpty ? "" : ", " + detail)")
        if !condition { failures += 1 }
    }

    print("rex selftest, \(URL(fileURLWithPath: bamPath).lastPathComponent)")

    check("index record is 16 bytes", MemoryLayout<NameIndexRecord>.stride == 16)
    check("hash is stable", NameHash.of("READ00000001") == NameHash.of("READ00000001"))
    check("hash separates names", NameHash.of("READ00000001") != NameHash.of("READ00000002"))
    check("empty name hashes to FNV offset basis", NameHash.of("") == 0xcbf2_9ce4_8422_2325)

    let bam = try BamReader(path: bamPath)
    let total = try bam.countRecords()
    check("whole-file scan returns records", total > 0, "\(total) records")

    guard let contig = bam.referenceNames.first else {
        print("no references in header"); exit(1)
    }
    let regionCount = try bam.countRecords(region: contig)
    check("region query works", regionCount >= 0, "\(contig) -> \(regionCount)")

    var sampleName: String? = nil
    _ = try bam.forEachRecord { record in
        if record.isPrimary { sampleName = record.queryName; return false }
        return true
    }
    guard let name = sampleName else { print("no primary record found"); exit(1) }

    // Built in REX's own folder, never beside the BAM, as the app builds it.
    let sidecar = NameIndexStore.path(forBam: bamPath)
    let stats = try NameIndexBuilder(bamPath: bamPath, outputPath: sidecar, threads: 4).build()
    check("sidecar is exactly 16 bytes per record", stats.bytesPerRecord == 16.0,
          String(format: "%.1f", stats.bytesPerRecord))

    let index = try NameIndexReader(path: sidecar)
    check("sidecar reports the build count", index.count == stats.recordCount)
    check("sidecar is current for its BAM", index.isCurrent(forBam: bamPath))

    let hits = index.candidates(for: name)
    check("known read resolves through the index", !hits.isEmpty, "\(name) -> \(hits.count) candidate(s)")
    check("missing read resolves to nothing", index.candidates(for: "READ_DOES_NOT_EXIST").isEmpty)

    var sorted = true
    var previous: UInt64 = 0
    for slot in 0..<index.count {
        let hash = index.record(at: slot).hash
        if hash < previous { sorted = false; break }
        previous = hash
    }
    check("index is sorted by hash", sorted, "\(index.count) records scanned")

    print(failures == 0 ? "\nall checks passed" : "\n\(failures) check(s) failed")
    exit(failures == 0 ? 0 : 1)
}
