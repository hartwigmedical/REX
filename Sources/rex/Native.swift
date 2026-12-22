import Foundation
import GBCore

/// `rex truthset`: the native engine held to htslib on one BAM.
func runTruthSet(_ arguments: [String]) throws -> Bool {
    guard arguments.count >= 2 else { fail(usage) }
    let path = arguments[1]
    let options = NativeOptions(arguments.dropFirst(2))
    let pair = try NativeTruthSet.Pair(path: path)
    let name = (path as NSString).lastPathComponent
    let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
    print("truth set     \(name), \(formatBytes(size)), \(pair.references.count) references")
    print("index         \((pair.indexPath as NSString).lastPathComponent)")
    var clean = true

    func report(_ label: String, _ outcome: NativeTruthSet.Outcome, _ detail: String) {
        let verdict = outcome.failures.isEmpty ? "identical" : "\(outcome.failures.count) DIFFER"
        print("\(label.padding(toLength: 14, withPad: " ", startingAt: 0))\(detail), \(verdict)")
        for failure in outcome.failures.prefix(20) { print("    \(failure)") }
        if !outcome.failures.isEmpty { clean = false }
    }

    let planRegions = NativeTruthSet.regions(of: pair, count: options.plans, seed: options.seed)
    let plans = try NativeTruthSet.plans(pair, regions: planRegions)
    report("plans", plans, "\(plans.checked) regions, chunk lists")

    let recordRegions = NativeTruthSet.regions(of: pair, count: options.regions, seed: options.seed &+ 1)
    let records = try NativeTruthSet.records(pair, regions: recordRegions) { done in
        FileHandle.standardError.write(Data("  records: \(done) of \(recordRegions.count) regions\r".utf8))
    }
    report("records", records, "\(records.checked) regions, \(grouped(records.records)) records"
           + String(format: " (htslib %.1f s, native %.1f s)", records.htslibSeconds, records.nativeSeconds))

    let windowRegions = NativeTruthSet.regions(of: pair, count: options.windows, seed: options.seed &+ 2)
    let windows = try NativeTruthSet.windows(pair, regions: windowRegions)
    report("windows", windows, "\(windows.checked) windows, each built as PROD built it and 6 ways now, "
           + "\(grouped(windows.records)) reads, \(windows.thinned) thinned by downsampling")

    if options.full {
        let whole = try NativeTruthSet.wholeFile(pair) { done, seconds in
            FileHandle.standardError.write(Data(String(format: "  whole file: %@ records, %.0f s\r",
                                                       grouped(done), seconds).utf8))
        }
        report("whole file", whole, "\(grouped(whole.records)) records in file order"
               + String(format: " (htslib %.0f s, native %.0f s)", whole.htslibSeconds, whole.nativeSeconds))
    }
    print(clean ? "PASS  the native engine returns exactly what htslib returns"
                : "FAIL  the native engine differs from htslib")
    return clean
}

/// Both engines fetching what REX fetches: windows of four sizes, built first
/// and again, the records alone, a pan, the start of the file end to end, and
/// the seeded session. They take turns going first, so that neither leans on
/// blocks or file pages the other has just read, and must hold the same reads.
func enginesPart(_ run: PerfRun) throws {
    let options = run.options
    let htslib = try options.open(.htslib)
    let native = try options.open(.native)
    guard native.engine == .native else {
        print("engines       left out: the native engine does not read this source")
        return
    }
    let readers = [("htslib", htslib), ("native", native)]
    let primary = try numberedContigs(htslib)
    var random = Generator(seed: options.seed)
    func place(_ width: Int) -> Locus {
        let (name, length) = primary[Int(random.next() % UInt64(primary.count))]
        let start = Int(random.next() % UInt64(max(1, length - width)))
        return Locus(contig: name, start: start, end: start + width)
    }
    /// Built past the window cache and without prefetching, so that each
    /// engine's own reading and REX's building are what is timed.
    func build(_ reader: BamReader, _ locus: Locus) throws -> Int {
        try AlignmentWindow.fetch(reader: reader, locus: locus, alleleMinimumQuality: appQuality,
                                  cacheWindow: false, prefetch: false).count
    }
    func same(_ counts: [Int], _ locus: Locus) throws -> Int {
        guard counts[0] == counts[1] else {
            throw HtsError.ioFailed("\(locus.regionString): htslib holds \(counts[0]) reads, the native engine \(counts[1])")
        }
        return counts[0]
    }

    // Views of 1, 10, 50 and 150 kb, fetched with REX's margins either side.
    for (view, width) in [(1_000, 5_000), (10_000, 30_000), (50_000, 150_000), (150_000, 250_000)] {
        let name = "engines \(view / 1_000) kb view"
        var times: [String: [Double]] = [:]
        var reads = 0
        let loci = (0..<options.regions).map { _ in place(width) }
        for (number, locus) in loci.enumerated() {
            let order = number.isMultiple(of: 2) ? readers.reversed() : readers
            var counts: [Int] = []
            for (position, (label, reader)) in order.enumerated() {
                let (ms, count) = try milliseconds { try build(reader, locus) }
                if position == 0 { times[label + " first", default: []].append(ms) }
                counts.append(count)
            }
            reads += try same(counts, locus)
        }
        for locus in loci {
            for (label, reader) in readers {
                times[label + " again", default: []].append(try milliseconds { try build(reader, locus) }.0)
            }
        }
        // Records alone, without building a window, on windows neither
        // engine has read yet this run, timed for whichever goes first.
        for number in 0..<options.regions {
            let region = place(width).regionString
            let order = number.isMultiple(of: 2) ? readers.reversed() : readers
            let (ms, _) = try milliseconds { try order[0].1.forEachRecord(region: region) { _ in true } }
            times[order[0].0 + " decode", default: []].append(ms)
            _ = try order[1].1.forEachRecord(region: region) { _ in true }
        }
        run.exact("\(name) reads", reads)
        for key in ["htslib first", "native first", "htslib again", "native again", "htslib decode", "native decode"] {
            run.info("\(name) \(key) median ms", median(times[key]))
        }
    }

    // Panning, as a drag does: each step moves past the fetched margin, with
    // the window cache and prefetching on, as in the app.
    let (contig, length) = primary[0]
    var start = Int(random.next() % UInt64(max(1, length - 2_000_000)))
    var pans: [String: [Double]] = [:]
    var panned = 0
    for _ in 0..<30 {
        let locus = Locus(contig: contig, start: start, end: start + 30_000)
        var counts: [Int] = []
        for (label, reader) in readers {
            let (ms, count) = try milliseconds {
                try AlignmentWindow.fetch(reader: reader, locus: locus, alleleMinimumQuality: appQuality).count
            }
            pans[label, default: []].append(ms)
            counts.append(count)
        }
        panned += try same(counts, locus)
        // A person pans a step every fraction of a second, not back to back.
        Thread.sleep(forTimeInterval: 0.1)
        start += 20_000
    }
    run.exact("engines pan reads", panned)
    for (label, _) in readers { run.info("engines pan \(label) median ms", median(pans[label])) }

    // A whole-file read, as the read name index is built, for the first records.
    var scanned: [Int] = []
    for (label, engine) in [("htslib", ReadEngine.htslib), ("native", ReadEngine.native)] {
        let reader = try options.open(engine)
        var seen = 0
        let (ms, _) = try milliseconds { try reader.forEachRecord { _ in seen += 1; return seen < 20_000_000 } }
        run.info("engines scan \(label) ms", ms)
        scanned.append(seen)
    }
    guard scanned[0] == scanned[1] else { throw HtsError.ioFailed("scan: the engines read different records") }
    run.exact("engines scan records", scanned[0])

    try pairedSession(run, readers: readers)
}

/// Both engines through the session part's session, as the app fetches,
/// taking turns going first, each fetch held to the same reads in both.
private func pairedSession(_ run: PerfRun, readers: [(String, BamReader)], pause: Double = 0.1) throws {
    var times: [String: [Double]] = [:]
    var fetches = 0
    try replaySession(reader: readers[0].1, actions: run.options.actions, seed: run.options.seed) { _, _, request in
        guard let target = request else { return }
        let order = fetches.isMultiple(of: 2) ? readers : readers.reversed()
        fetches += 1
        var counts: [Int] = []
        for (position, (label, reader)) in order.enumerated() {
            let (ms, count) = try milliseconds {
                try AlignmentWindow.fetch(reader: reader, locus: target, alleleMinimumQuality: appQuality).count
            }
            times[label, default: []].append(ms)
            if position == 0 { times[label + " went first", default: []].append(ms) }
            counts.append(count)
        }
        guard counts[0] == counts[1] else {
            throw HtsError.ioFailed("\(target.regionString): the engines hold different reads in the session")
        }
        Thread.sleep(forTimeInterval: pause)
    }
    for (label, _) in readers {
        run.info("engines session \(label) median ms", median(times[label]))
        run.info("engines session \(label) went first median ms", median(times[label + " went first"]))
        run.info("engines session \(label) time fetching ms", times[label]?.reduce(0, +) ?? 0)
    }
}

struct NativeOptions {
    var regions = 2_000
    var plans = 20_000
    var windows = 300
    var seed: UInt64 = 20_260_930
    var full = false

    init<S: Sequence>(_ arguments: S) where S.Element == String {
        var words = Array(arguments).makeIterator()
        while let word = words.next() {
            switch word {
            case "--full": full = true
            case "--regions": regions = words.next().flatMap(Int.init) ?? regions
            case "--plans": plans = words.next().flatMap(Int.init) ?? plans
            case "--windows": windows = words.next().flatMap(Int.init) ?? windows
            case "--seed": seed = words.next().flatMap(UInt64.init) ?? seed
            default: fail("unknown option \(word)")
            }
        }
    }
}

struct Generator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func grouped(_ value: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.groupingSeparator = ","
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}
