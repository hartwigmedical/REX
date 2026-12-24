import Foundation
import GBCore

/// The minimum base quality the app counts alleles at unless its settings say
/// otherwise: every window here is fetched as the app fetches one.
let appQuality = 20

/// What `rex perf` measures and where it writes.
struct PerfOptions {
    static let allParts = ["requests", "session", "engines", "pan", "zoom"]
    var path = ""
    var output = ""
    var index: String?
    var reference: String?
    var parts = allParts
    var loci = ["chr17:7668000-7678000", "chr17:7600000-7850000"]
    var zoom = "chr17:7668000-7670000"
    var iterations = 20
    var seed: UInt64 = 606
    var actions = 200
    var regions = 20

    init(_ arguments: [String]) throws {
        let help = "usage: rex perf <bam> --out <folder> [options]; `rex` alone lists them"
        guard arguments.count >= 2, !arguments[1].hasPrefix("--") else { throw HtsError.ioFailed(help) }
        path = arguments[1]
        var words = arguments.dropFirst(2).makeIterator()
        while let word = words.next() {
            guard let value = words.next(), !value.hasPrefix("--") else {
                throw HtsError.ioFailed("missing value for \(word)")
            }
            func count(atLeast least: Int) throws -> Int {
                guard let n = Int(value), n >= least else { throw HtsError.ioFailed("\(word) must be at least \(least)") }
                return n
            }
            switch word {
            case "--out": output = value
            case "--index": index = value
            case "--reference": reference = value
            case "--parts":
                parts = value.split(separator: ",").map(String.init)
                if let unknown = parts.first(where: { !Self.allParts.contains($0) }) {
                    throw HtsError.ioFailed("unknown part \(unknown); the parts are \(Self.allParts.joined(separator: ", "))")
                }
            case "--loci": loci = value.split(separator: ",").map(String.init)
            case "--zoom": zoom = value
            case "--iterations": iterations = try count(atLeast: 3)
            case "--actions": actions = try count(atLeast: 1)
            case "--regions": regions = try count(atLeast: 2)
            case "--seed":
                guard let n = UInt64(value) else { throw HtsError.ioFailed("invalid seed") }
                seed = n
            default: throw HtsError.ioFailed("unknown option \(word)")
            }
        }
        guard !output.isEmpty, !loci.isEmpty, !parts.isEmpty else { throw HtsError.ioFailed(help) }
    }

    /// What nothing may be written over: the source, its index and reference.
    var sources: [String?] { [path, index, reference] }

    var described: [String: Any] {
        ["bam": path, "index": index ?? NSNull(), "reference": reference ?? NSNull(), "parts": parts, "loci": loci,
         "zoom": zoom, "iterations": iterations, "seed": String(seed), "actions": actions, "regions": regions]
    }

    func open(_ engine: ReadEngine = .preferred) throws -> BamReader {
        try BamReader(path: path, indexPath: index, threads: 4, referenceFasta: reference, engine: engine)
    }
}

/// One run's numbers, each with how tools/perf.py holds it to the run before:
/// a time or a size may grow by no more than the tolerance, an exact number
/// may not change at all, and information is only shown.
final class PerfRun {
    enum Gate: String { case time, bytes, exact, info }
    /// How far a timing may move past the tolerance, as clocks and scheduling jitter.
    static let floor = 0.2
    static let files = ["perf.json", "requests.speedscope.json", "session.tsv", "session.tour"]

    let options: PerfOptions
    private let environment: [String: String]
    private var metrics: [[String: Any]] = []
    private var samples: [String: [Double]] = [:]

    init(options: PerfOptions, environment: [String: String]) {
        self.options = options
        self.environment = environment
    }

    func time(_ name: String, _ ms: Double, floor: Double = PerfRun.floor) { add(name, ms, .time, floor) }
    func bytes(_ name: String, _ value: Int) { add(name, Double(value), .bytes) }
    func exact(_ name: String, _ value: Int) { add(name, Double(value), .exact) }
    func info(_ name: String, _ value: Double) { add(name, value, .info) }
    /// The timings behind a median, kept with the run.
    func keep(_ name: String, _ values: [Double]) { samples[name] = values }

    private func add(_ name: String, _ value: Double, _ gate: Gate, _ floor: Double = 0) {
        precondition(value.isFinite, "\(name) is \(value)")
        let integral = value.rounded() == value && abs(value) < 1e15
        metrics.append(["name": name, "value": integral ? Int(value) as Any : value as Any, "gate": gate.rawValue,
                        "floor": floor])
        let shown = name.hasSuffix(" ms") ? String(format: "%.3f ms", value)
                  : name.hasSuffix(" bytes") ? formatBytes(Int(value))
                  : integral ? grouped(Int(value)) : String(format: "%.2f", value)
        print("\(name.padding(toLength: 60, withPad: " ", startingAt: 0)) \(shown)")
    }

    func path(_ file: String) -> String { (options.output as NSString).appendingPathComponent(file) }

    func write(_ data: Data, _ file: String) throws {
        try ReadOnly.write(data, to: path(file), against: options.sources)
    }

    /// Written after every part, so that a part that fails keeps what the
    /// ones before it measured.
    func save() throws {
        let report: [String: Any] = ["version": 1, "environment": environment, "options": options.described,
                                     "metrics": metrics, "samples": samples]
        try write(JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), "perf.json")
    }

    /// What a run is compared under: a run on another machine, build
    /// configuration, engine, cache or thread setting, or file, is not comparable.
    static func environment(of reader: BamReader, path: String) -> [String: String] {
        let attributes = (try? FileManager.default.attributesOfItem(atPath: path)) ?? [:]
        let env = ProcessInfo.processInfo.environment
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        return ["configuration": configuration,
                "maximumPerformance": String(NativeThreads.maximumPerformance),
                "engine": reader.engine.rawValue, "htslib": ReadEngine.htslibVersion,
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "cores": String(ProcessInfo.processInfo.activeProcessorCount),
                "physicalMemory": String(ProcessInfo.processInfo.physicalMemory),
                "threads": env["REX_NATIVE_THREADS"] ?? "default",
                "interactiveThreads": String(NativeThreads.interactive),
                "alleleMinimumQuality": String(appQuality),
                "windowCacheMB": env["REX_NATIVE_WINDOW_CACHE_MB"] ?? "default",
                "blockCacheMB": env["REX_NATIVE_CACHE_MB"] ?? "default",
                "sourceDevice": String(describing: attributes[.systemNumber] ?? "unknown"),
                "sourceInode": String(describing: attributes[.systemFileNumber] ?? "unknown"),
                "sourceBytes": String(describing: attributes[.size] ?? "unknown"),
                "sourceModified": String(describing: attributes[.modificationDate] ?? "unknown")]
    }
}

/// `rex perf`: every measure of how REX reads, in one run, as tools/perf.py
/// takes it before a change and after. Each part starts from cold caches, as
/// a freshly opened REX does, apart from the file pages macOS keeps.
@MainActor
func runPerf(_ arguments: [String]) throws {
    let options = try PerfOptions(arguments)
    // Every destination is checked before anything is opened or measured.
    for file in PerfRun.files {
        try ReadOnly.check((options.output as NSString).appendingPathComponent(file), against: options.sources)
    }
    let reader = try options.open()
    func parse(_ text: String) throws -> Locus {
        guard let locus = Locus.parse(text, contigLength: { name in
            reader.referenceId(name).map { reader.referenceLength($0) }
        }) else { throw HtsError.ioFailed("invalid locus: \(text)") }
        return locus
    }
    let loci = try options.loci.map(parse)
    let zoom = try parse(options.zoom)
    try FileManager.default.createDirectory(atPath: options.output, withIntermediateDirectories: true)
    let run = PerfRun(options: options, environment: PerfRun.environment(of: reader, path: options.path))
    print("perf          \((options.path as NSString).lastPathComponent), \(reader.engine.rawValue) engine, "
          + "\(ProcessInfo.processInfo.activeProcessorCount) cores; \(options.parts.joined(separator: ", "))")
    for part in PerfOptions.allParts where options.parts.contains(part) {
        startCold()
        switch part {
        case "requests": try requestsPart(run, loci: loci)
        case "session": try sessionPart(run)
        case "engines": try enginesPart(run)
        case "pan": try panPart(run, locus: loci[0])
        default: try zoomPart(run, locus: zoom)
        }
        try run.save()
    }
    run.info("process peak RSS bytes", Double(peakResidentBytes()))
    try run.save()
    print("report        \(run.path("perf.json"))")
}

/// Lets background prefetches finish, then every reader and cache go, so
/// that what is measured next starts as a freshly opened REX does.
func startCold() {
    Thread.sleep(forTimeInterval: 0.3)
    ReadEngine.dropCaches()
}

/// How long `body` takes, in milliseconds, and what it returns.
func milliseconds<R>(_ body: () throws -> R) rethrows -> (Double, R) {
    let began = DispatchTime.now().uptimeNanoseconds
    let result = try body()
    return (Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6, result)
}

/// What this process has used so far. Linux gives getrusage's first argument a type of its own.
func resourcesUsed() -> rusage {
    var usage = rusage()
    #if os(Linux)
    getrusage(__rusage_who_t(RUSAGE_SELF.rawValue), &usage)
    #else
    getrusage(RUSAGE_SELF, &usage)
    #endif
    return usage
}

private func minorFaults() -> Int { Int(resourcesUsed().ru_minflt) }

/// Windows at each locus, built as the app builds them: the first build from
/// cold caches; then, after three untimed, builds past the window cache and
/// returns from it; the records alone, without a window; and the Filter
/// panel's counts. Rebuilds keep the decompressed blocks and the file pages
/// warm and leave out prefetching. A time profile of one of each follows,
/// after the timings, so that its bookkeeping slows none of them.
private func requestsPart(_ run: PerfRun, loci: [Locus]) throws {
    let reader = try run.options.open()
    let iterations = run.options.iterations
    func request(_ locus: Locus, cache: Bool, profile: RequestProfile? = nil) throws -> AlignmentWindow {
        try AlignmentWindow.fetch(reader: reader, locus: locus, alleleMinimumQuality: appQuality,
                                  profile: profile, cacheWindow: cache, prefetch: false)
    }
    for locus in loci {
        let name = "request \(locus.regionString)"
        run.info("\(name) first ms", try milliseconds { try request(locus, cache: false) }.0)
        for _ in 0..<3 { _ = try request(locus, cache: false) }

        var times: [Double] = [], faults: [Double] = []
        var built: AlignmentWindow?
        for _ in 0..<iterations {
            let before = minorFaults()
            let (ms, window) = try milliseconds { try request(locus, cache: false) }
            faults.append(Double(minorFaults() - before))
            times.append(ms)
            if let built, built.count != window.count || built.approximateBytes != window.approximateBytes {
                throw HtsError.ioFailed("\(name): unstable window across repeated builds")
            }
            built = window
        }
        guard let window = built else { return }
        run.keep("\(name) rebuild ms", times)
        run.time("\(name) rebuild median ms", median(times))
        run.info("\(name) rebuild p95 ms", percentile(times, 0.95))
        run.exact("\(name) rebuild reads", window.count)
        run.bytes("\(name) rebuild window bytes", window.approximateBytes)
        run.info("\(name) rebuild page faults", median(faults))
        run.exact("\(name) rows", window.rowCount)
        run.exact("\(name) left out", window.leftOut.count)

        // What REX adds on top of decoding: the records alone, without
        // storing, filtering or packing them.
        var decoding: [Double] = [], records = 0
        for _ in 0..<iterations {
            var seen = 0
            decoding.append(try milliseconds {
                try reader.forEachRecord(region: locus.regionString) { _ in seen += 1; return true }
            }.0)
            records = seen
        }
        run.time("\(name) decode only median ms", median(decoding))
        run.exact("\(name) records", records)

        // What the Filter panel counts once the view rests, here over the
        // whole window.
        var counting: [Double] = []
        for _ in 0..<iterations {
            counting.append(milliseconds { window.filterCounts(over: locus.start..<locus.end) }.0)
        }
        run.time("\(name) filter counts median ms", median(counting))

        // A native window can exceed the cache budget. A hit must return the
        // exact window primed before timing, including its serial.
        let primed = reader.engine == .native ? try request(locus, cache: true).serial : nil
        var returns: [Double] = [], hits = 0
        for _ in 0..<iterations {
            let (ms, returned) = try milliseconds { try request(locus, cache: true) }
            returns.append(ms)
            if returned.serial == primed { hits += 1 }
            if returned.count != window.count { throw HtsError.ioFailed("\(name): a repeat holds other reads") }
        }
        guard hits == 0 || hits == iterations else { throw HtsError.ioFailed("\(name): mixed cache hits and misses") }
        let mode = hits == iterations ? "cached" : "repeat (uncached)"
        run.keep("\(name) \(mode) ms", returns)
        run.time("\(name) \(mode) median ms", median(returns))
        run.info("\(name) \(mode) p95 ms", percentile(returns, 0.95))
    }
    run.info("request process peak RSS bytes", Double(peakResidentBytes()))

    let profile = RequestProfile()
    for locus in loci {
        _ = try request(locus, cache: false, profile: profile)
        _ = try request(locus, cache: true, profile: profile)
    }
    try profile.write(to: run.path("requests.speedscope.json"), against: run.options.sources)
}

/// The same neighbourhood fetched step by step, a window at a time, as
/// panning does: with a reader opened for every fetch, and with the reader
/// pool's, each from cold caches.
private func panPart(_ run: PerfRun, locus: Locus) throws {
    let options = run.options
    let key = ReaderPool.Key(path: options.path, indexPath: options.index, referenceFasta: options.reference)
    var reads: [Int] = []
    for pooled in [false, true] {
        startCold()
        var view = locus, times: [Double] = [], count = 0
        for _ in 0..<8 {
            let fetch = { (reader: BamReader) throws -> Int in
                try AlignmentWindow.fetch(reader: reader, locus: view, alleleMinimumQuality: appQuality).count
            }
            let (ms, held) = try milliseconds { () throws -> Int in
                if pooled { return try ReaderPool.shared.withReader(key, fetch) }
                return try fetch(options.open())
            }
            times.append(ms)
            count += held
            view = view.panned(by: view.length)
        }
        let name = pooled ? "pan pooled reader" : "pan reader per fetch"
        run.info("\(name) first ms", times[0])
        run.info("\(name) mean ms", times.reduce(0, +) / Double(times.count))
        reads.append(count)
    }
    guard reads[0] == reads[1] else { throw HtsError.ioFailed("pan: a pooled reader holds other reads") }
    run.exact("pan reads", reads[0])
}
