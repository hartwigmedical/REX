import Foundation
import GBCore

private struct RequestMeasurement: Codable {
    let locus: String
    let mode: String
    let reads: Int
    let windowBytes: Int
    let milliseconds: [Double]
    var median: Double { percentile(0.5) }
    var p95: Double { percentile(0.95) }
    private func percentile(_ fraction: Double) -> Double {
        let sorted = milliseconds.sorted()
        return sorted[max(0, Int(ceil(Double(sorted.count) * fraction)) - 1)]
    }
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
    guard arguments.count >= 3 else { throw invalid("usage: rex benchmark <bam> <locus> [locus ...] --out report.json [--flamegraph trace.json] [--baseline report.json] [--iterations 20] [--warmup 3] [--tolerance 0.20]") }
    let path = arguments[1]
    var regions: [String] = [], output: String?, flamegraph: String?, baseline: String?
    var iterations = 20, warmup = 3, tolerance = 0.20
    var words = arguments.dropFirst(2).makeIterator()
    while let word = words.next() {
        switch word {
        case "--out", "--flamegraph", "--baseline", "--iterations", "--warmup", "--tolerance":
            guard let next = words.next() else { throw invalid("missing value for \(word)") }
            switch word {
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
                guard let n = Double(next), n.isFinite, n >= 0 else { throw invalid("tolerance must be finite and nonnegative") }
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
    let modes = reader.engine == .native ? ["rebuild", "cached"] : ["rebuild", "repeat (uncached)"]
    let environment = ["configuration": configuration,
        "maximumPerformance": String(UserDefaults.standard.bool(forKey: "NativeMaximumPerformance")),
        "engine": reader.engine.rawValue, "htslib": ReadEngine.htslibVersion,
        "os": ProcessInfo.processInfo.operatingSystemVersionString,
        "cores": String(ProcessInfo.processInfo.activeProcessorCount),
        "physicalMemory": String(ProcessInfo.processInfo.physicalMemory),
        "threads": env["REX_NATIVE_THREADS"] ?? "default",
        "blockCacheMB": env["REX_NATIVE_CACHE_MB"] ?? "default",
        "sourceDevice": String(describing: attributes[.systemNumber] ?? "unknown"),
        "sourceInode": String(describing: attributes[.systemFileNumber] ?? "unknown"),
        "sourceBytes": String(describing: attributes[.size] ?? "unknown"),
        "sourceModified": String(describing: attributes[.modificationDate] ?? "unknown")]
    if let previous {
        guard previous.version == 1, previous.environment == environment,
              previous.iterations == iterations, previous.warmup == warmup,
              previous.measurements.allSatisfy({ $0.reads >= 0 && $0.windowBytes >= 0
                  && $0.milliseconds.count == iterations && $0.milliseconds.allSatisfy { $0.isFinite && $0 >= 0 } }),
              previous.measurements.map(\.locus) == loci.flatMap({ [$0.regionString, $0.regionString] }),
              previous.measurements.map(\.mode) == loci.flatMap({ _ in modes }) else {
            throw invalid("baseline workload/environment differs; use the same BAM, loci, engine, machine settings, warmup and iterations")
        }
    }
    var measurements: [RequestMeasurement] = []
    for locus in loci {
        for _ in 0..<warmup {
            _ = try AlignmentWindow.fetch(reader: reader, locus: locus, cacheWindow: false, prefetch: false)
        }
        for mode in modes {
            // Populate the whole-window cache outside the measured interval.
            if mode == "cached" { _ = try AlignmentWindow.fetch(reader: reader, locus: locus, prefetch: false) }
            var values: [Double] = [], reads = 0, bytes = 0
            for _ in 0..<iterations {
                let began = DispatchTime.now().uptimeNanoseconds
                let window = try AlignmentWindow.fetch(reader: reader, locus: locus,
                    cacheWindow: mode == "cached", prefetch: false)
                values.append(Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6)
                reads = window.count
                bytes = window.approximateBytes
            }
            let result = RequestMeasurement(locus: locus.regionString, mode: mode, reads: reads,
                windowBytes: bytes, milliseconds: values)
            measurements.append(result)
            print(String(format: "%@ %@: %d reads, median %.3f ms, p95 %.3f ms, %@ window",
                result.locus, mode, reads, result.median, result.p95, formatBytes(bytes)))
        }
    }
    // Save uninstrumented measurements before capturing a separate request.
    let report = RequestBenchmark(version: 1, environment: environment, iterations: iterations,
        warmup: warmup, peakResidentBytes: peakResidentBytes(), measurements: measurements)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try ReadOnly.write(encoder.encode(report), to: output, against: [path, baseline, flamegraph])
    if let flamegraph {
        let profile = RequestProfile()
        for locus in loci {
            _ = try AlignmentWindow.fetch(reader: reader, locus: locus, profile: profile,
                cacheWindow: false, prefetch: false)
            _ = try AlignmentWindow.fetch(reader: reader, locus: locus, profile: profile, prefetch: false)
        }
        try profile.write(to: flamegraph, against: [path, baseline, output])
    }
    print("peak process RSS: \(formatBytes(report.peakResidentBytes)); report: \(output)")
    if let previous {
        var failures: [String] = []
        for (before, after) in zip(previous.measurements, measurements) {
            if before.reads != after.reads { failures.append("\(after.locus) \(after.mode): read count changed") }
            for (name, old, new, floor) in [("median ms", before.median, after.median, 0.2),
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
