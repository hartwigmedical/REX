import Foundation
import GBCore

private struct RequestMeasurement: Codable {
    let locus: String
    let mode: String
    let reads: Int
    let windowBytes: Int
    let milliseconds: [Double]
    var p50: Double { median(milliseconds) }
    var p95: Double { percentile(milliseconds, 0.95) }
}

private struct RequestBenchmark: Codable {
    let version: Int
    let environment: [String: String]
    let iterations: Int
    let warmup: Int
    let peakResidentBytes: Int
    let measurements: [RequestMeasurement]
}

/// Rebuild timings exclude whole-window caching and speculative prefetch.
/// Block and OS caches stay warm; cached-return timings are reported separately.
func runRequestBenchmark(_ arguments: [String]) throws {
    func invalid(_ message: String) -> HtsError { .ioFailed(message) }
    guard arguments.count >= 3 else { throw invalid("usage: rex benchmark <bam> <locus> [locus ...] --out report.json [--flamegraph trace.json] [--baseline report.json] [--alleles minQuality] [--downsample depth] [--iterations 20] [--warmup 3] [--tolerance 0.20]") }
    let path = arguments[1]
    var regions: [String] = [], output: String?, flamegraph: String?, baseline: String?
    var rules = ReadRules()
    var alleleQuality: Int?
    var iterations = 20, warmup = 3, tolerance = 0.20
    var words = arguments.dropFirst(2).makeIterator()
    while let word = words.next() {
        switch word {
        case "--alleles", "--downsample", "--out", "--flamegraph", "--baseline", "--iterations", "--warmup", "--tolerance":
            guard let next = words.next(), !next.hasPrefix("--") else { throw invalid("missing value for \(word)") }
            switch word {
            case "--alleles":
                guard let quality = Int(next), (0...254).contains(quality) else {
                    throw invalid("allele quality must be from 0 to 254")
                }
                alleleQuality = quality
            case "--downsample":
                guard let depth = Int(next), depth > 0, depth <= Int.max / Downsampling.window else {
                    throw invalid("downsample depth must be positive and fit in a window")
                }
                rules.filter.downsample = true
                rules.filter.downsampleDepth = depth
            case "--out": output = next
            case "--flamegraph": flamegraph = next
            case "--baseline": baseline = next
            case "--iterations":
                guard let n = Int(next), n >= 3 else { throw invalid("iterations must be at least 3") }
                iterations = n
            case "--warmup":
                guard let n = Int(next), n >= 1 else { throw invalid("warmup must be at least 1") }
                warmup = n
            default:
                guard let n = Double(next), n.isFinite, n >= 0, n * 100 < Double(Int.max) else { throw invalid("tolerance must be finite and nonnegative") }
                tolerance = n
            }
        default:
            guard !word.hasPrefix("--") else { throw invalid("unknown option \(word)") }
            regions.append(word)
        }
    }
    guard let output, !regions.isEmpty else { throw invalid("provide loci and --out report.json") }
    // Validate all destinations before doing any work; reports cannot replace
    // either their input baseline or each other, including through links.
    try ReadOnly.check(output, against: [path, baseline, flamegraph])
    if let flamegraph { try ReadOnly.check(flamegraph, against: [path, baseline]) }
    let previous = try baseline.map { try JSONDecoder().decode(RequestBenchmark.self, from: Data(contentsOf: URL(fileURLWithPath: $0))) }
    let reader = try BamReader(path: path, threads: 4)
    let loci = try regions.map { region -> Locus in
        guard let locus = Locus.parse(region, contigLength: { name in
            reader.referenceId(name).map { reader.referenceLength($0) }
        }) else { throw invalid("invalid locus: \(region)") }
        return locus
    }
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    let env = ProcessInfo.processInfo.environment
    #if DEBUG
    let configuration = "debug"
    #else
    let configuration = "release"
    #endif
    let version = 2
    let uncached = "repeat (uncached)"
    let environment = ["configuration": configuration,
        "maximumPerformance": String(NativeThreads.maximumPerformance),
        "engine": reader.engine.rawValue, "htslib": ReadEngine.htslibVersion,
        "os": ProcessInfo.processInfo.operatingSystemVersionString,
        "cores": String(ProcessInfo.processInfo.activeProcessorCount),
        "physicalMemory": String(ProcessInfo.processInfo.physicalMemory),
        "threads": env["REX_NATIVE_THREADS"] ?? "default",
        "interactiveThreads": String(NativeThreads.interactive),
        "alleleMinimumQuality": alleleQuality.map(String.init) ?? "off",
        "downsampleDepth": rules.filter.downsample ? String(rules.filter.downsampleDepth) : "off",
        "windowCacheMB": env["REX_NATIVE_WINDOW_CACHE_MB"] ?? "default",
        "blockCacheMB": env["REX_NATIVE_CACHE_MB"] ?? "default",
        "sourceDevice": String(describing: attributes[.systemNumber] ?? "unknown"),
        "sourceInode": String(describing: attributes[.systemFileNumber] ?? "unknown"),
        "sourceBytes": String(describing: attributes[.size] ?? "unknown"),
        "sourceModified": String(describing: attributes[.modificationDate] ?? "unknown")]
    if let previous {
        guard previous.version == version, previous.peakResidentBytes >= 0, previous.environment == environment,
              previous.iterations == iterations, previous.warmup == warmup,
              previous.measurements.allSatisfy({ $0.reads >= 0 && $0.windowBytes >= 0
                  && $0.milliseconds.count == iterations && $0.milliseconds.allSatisfy { $0.isFinite && $0 >= 0 } }),
              previous.measurements.map(\.locus) == loci.flatMap({ [$0.regionString, $0.regionString] }),
              previous.measurements.enumerated().allSatisfy({ i, sample in
                  i.isMultiple(of: 2) ? sample.mode == "rebuild" : [uncached, "cached"].contains(sample.mode)
              }) else {
            throw invalid("baseline workload/environment differs; use the same BAM, loci, engine, machine settings, warmup and iterations")
        }
    }
    func request(_ locus: Locus, cache: Bool, profile: RequestProfile? = nil) throws -> AlignmentWindow {
        try AlignmentWindow.fetch(reader: reader, locus: locus, rules: rules, alleleMinimumQuality: alleleQuality,
                                  profile: profile, cacheWindow: cache, prefetch: false)
    }

    var measurements: [RequestMeasurement] = []
    for locus in loci {
        for _ in 0..<warmup {
            _ = try request(locus, cache: false)
        }
        for repeatRequest in [false, true] {
            // A native window can exceed the cache budget. A hit must return
            // the exact window primed before timing, including its serial.
            let primed = repeatRequest && reader.engine == .native
                ? try request(locus, cache: true).serial : nil
            var values: [Double] = [], reads = 0, bytes = 0, hits = 0
            for iteration in 0..<iterations {
                let began = DispatchTime.now().uptimeNanoseconds
                let window = try request(locus, cache: repeatRequest)
                values.append(Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6)
                if window.serial == primed { hits += 1 }
                if iteration > 0, reads != window.count || bytes != window.approximateBytes {
                    throw invalid("unstable window across repeated measurements")
                }
                reads = window.count
                bytes = window.approximateBytes
            }
            guard hits == 0 || hits == iterations else { throw invalid("mixed cache hits and misses") }
            let mode = repeatRequest ? (hits == iterations ? "cached" : uncached) : "rebuild"
            if let previous, previous.measurements[measurements.count].mode != mode {
                throw invalid("baseline cache behaviour differs")
            }
            let result = RequestMeasurement(locus: locus.regionString, mode: mode, reads: reads,
                windowBytes: bytes, milliseconds: values)
            measurements.append(result)
            print(String(format: "%@ %@: %d reads, median %.3f ms, p95 %.3f ms, %@ window",
                result.locus, mode, reads, result.p50, result.p95, formatBytes(bytes)))
        }
    }
    // Save uninstrumented measurements before capturing a separate request.
    let report = RequestBenchmark(version: version, environment: environment, iterations: iterations,
        warmup: warmup, peakResidentBytes: peakResidentBytes(), measurements: measurements)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try ReadOnly.write(encoder.encode(report), to: output, against: [path, baseline, flamegraph])
    if let flamegraph {
        let profile = RequestProfile()
        for locus in loci {
            _ = try request(locus, cache: false, profile: profile)
            _ = try request(locus, cache: true, profile: profile)
        }
        try profile.write(to: flamegraph, against: [path, baseline, output])
    }
    print("peak process RSS: \(formatBytes(report.peakResidentBytes)); report: \(output)")
    if let previous {
        var failures: [String] = []
        for (before, after) in zip(previous.measurements, measurements) {
            if before.reads != after.reads { failures.append("\(after.locus) \(after.mode): read count changed") }
            for (name, old, new, floor) in [("median ms", before.p50, after.p50, 0.2),
                                           ("p95 ms", before.p95, after.p95, 0.2),
                                           ("window bytes", Double(before.windowBytes), Double(after.windowBytes), 0.0)] {
                if new > old * (1 + tolerance) + floor {
                    failures.append(String(format: "%@ %@ %@: %.3f -> %.3f", after.locus, after.mode, name, old, new))
                }
            }
        }
        if !failures.isEmpty { throw invalid("performance regression:\n" + failures.joined(separator: "\n")) }
        print("PASS baseline comparison (\(Int(tolerance * 100))% tolerance, 0.2 ms timing allowance)")
    }
}
