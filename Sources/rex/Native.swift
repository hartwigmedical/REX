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

/// `rex speed`: how long each engine takes to fetch what REX fetches.
func runSpeed(_ arguments: [String]) throws {
    guard arguments.count >= 2 else { fail(usage) }
    let path = arguments[1]
    let options = NativeOptions(arguments.dropFirst(2))
    let htslib = try BamReader(path: path, threads: 4, engine: .htslib)
    let native = try BamReader(path: path, threads: 4, engine: .native)
    guard native.engine == .native else { fail("the native engine does not read \(path)") }

    // Views of 1, 10, 50 and 150 kb, fetched with REX's margins either side.
    let primary = (0..<htslib.referenceCount).compactMap { tid -> (String, Int)? in
        guard let name = htslib.referenceName(Int32(tid)) else { return nil }
        let bare = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        return Int(bare).map { _ in (name, htslib.referenceLength(Int32(tid))) }
    }
    guard !primary.isEmpty else { fail("no numbered chromosomes to sample") }
    var random = Generator(seed: options.seed)
    print("speed         \((path as NSString).lastPathComponent), \(options.regions) windows per size, "
          + "\(ProcessInfo.processInfo.activeProcessorCount) cores")
    print("              first read: each engine goes first on half the windows; again: the same windows once more")
    print("htslib        \(ReadEngine.htslibVersion), libdeflate for both engines")
    print("window        reads   htslib first  native first  faster   htslib again  native again  faster"
          + "   decode only: htslib  native  faster")

    for (view, window) in [(1_000, 5_000), (10_000, 30_000), (50_000, 150_000), (150_000, 250_000)] {
        var reads: [Int] = []
        var times: [String: [Double]] = [:]
        var loci: [Locus] = []
        for _ in 0..<options.regions {
            let (name, length) = primary[Int(random.next() % UInt64(primary.count))]
            let start = Int(random.next() % UInt64(max(1, length - window)))
            loci.append(Locus(contig: name, start: start, end: start + window))
        }
        for (number, locus) in loci.enumerated() {
            let order: [(String, BamReader)] = number % 2 == 0 ? [("native", native), ("htslib", htslib)]
                                                                 : [("htslib", htslib), ("native", native)]
            for (position, (label, reader)) in order.enumerated() {
                let (seconds, count) = try timed { try AlignmentWindow.fetch(reader: reader, locus: locus).count }
                if position == 0 { times[label + " first", default: []].append(seconds) }
                if label == "htslib" { reads.append(count) }
            }
        }
        // Let background prefetches finish so they do not share the cores.
        Thread.sleep(forTimeInterval: 0.3)
        for locus in loci {
            for (label, reader) in [("htslib", htslib), ("native", native)] {
                let (seconds, _) = try timed { try AlignmentWindow.fetch(reader: reader, locus: locus).count }
                times[label + " again", default: []].append(seconds)
            }
        }
        // Records alone, without building a window, on windows neither
        // engine has read yet this run.
        for number in 0..<max(2, options.regions / 4) {
            let (name, length) = primary[Int(random.next() % UInt64(primary.count))]
            let start = Int(random.next() % UInt64(max(1, length - window)))
            let region = Locus(contig: name, start: start, end: start + window).regionString
            let order: [(String, BamReader)] = number % 2 == 0 ? [("native", native), ("htslib", htslib)]
                                                                 : [("htslib", htslib), ("native", native)]
            let (label, reader) = order[0]
            let (seconds, _) = try timed { try reader.forEachRecord(region: region) { _ in true } }
            times[label + " decode", default: []].append(seconds)
            _ = try order[1].1.forEachRecord(region: region) { _ in true }
        }
        Thread.sleep(forTimeInterval: 0.3)
        let first = (median(times["htslib first"]), median(times["native first"]))
        let again = (median(times["htslib again"]), median(times["native again"]))
        let decode = (median(times["htslib decode"]), median(times["native decode"]))
        print(String(format: "%-12@ %6d   %9.1f ms  %9.1f ms  %5.1fx   %9.1f ms  %9.1f ms  %5.1fx"
                     + "   %9.1f ms %6.1f ms  %5.1fx",
                     "\(view / 1000) kb view" as NSString, Int(median(reads.map(Double.init))),
                     first.0 * 1000, first.1 * 1000, first.0 / max(first.1, 1e-9),
                     again.0 * 1000, again.1 * 1000, again.0 / max(again.1, 1e-9),
                     decode.0 * 1000, decode.1 * 1000, decode.0 / max(decode.1, 1e-9)))
    }

    // Panning: each step moves past the fetched margin, as a drag does.
    let (name, length) = primary[0]
    var start = Int(random.next() % UInt64(max(1, length - 2_000_000)))
    var panTimes: [String: [Double]] = [:]
    for _ in 0..<options.pans {
        let locus = Locus(contig: name, start: start, end: start + 30_000)
        for (label, reader) in [("htslib", htslib), ("native", native)] {
            let (seconds, _) = try timed { try AlignmentWindow.fetch(reader: reader, locus: locus).count }
            panTimes[label, default: []].append(seconds)
        }
        // A person pans a step every fraction of a second, not back to back.
        Thread.sleep(forTimeInterval: 0.1)
        start += 20_000
    }
    let pan = (median(panTimes["htslib"]), median(panTimes["native"]))
    print(String(format: "pan           10 kb view, %d steps of 20 kb:   htslib %.1f ms  native %.1f ms  %.1fx",
                 options.pans, pan.0 * 1000, pan.1 * 1000, pan.0 / max(pan.1, 1e-9)))

    // A whole-file read, as the read name index is built, for the first records.
    for (label, reader) in [("htslib", try BamReader(path: path, threads: 4, engine: .htslib)),
                            ("native", try BamReader(path: path, threads: 4, engine: .native))] {
        var seen = 0
        let limit = options.scan
        let (seconds, _) = try timed { try reader.forEachRecord { _ in seen += 1; return seen < limit } }
        print(String(format: "scan %@     first %@ records in %.2f s, %.1f M records/s",
                     label, grouped(seen), seconds, Double(seen) / seconds / 1e6))
    }
}

struct NativeOptions {
    var regions = 2_000
    var plans = 20_000
    var windows = 300
    var seed: UInt64 = 20_260_930
    var full = false
    var pans = 30
    var scan = 20_000_000

    init<S: Sequence>(_ arguments: S) where S.Element == String {
        var words = Array(arguments).makeIterator()
        while let word = words.next() {
            switch word {
            case "--full": full = true
            case "--regions": regions = words.next().flatMap(Int.init) ?? regions
            case "--plans": plans = words.next().flatMap(Int.init) ?? plans
            case "--windows": windows = words.next().flatMap(Int.init) ?? windows
            case "--seed": seed = words.next().flatMap(UInt64.init) ?? seed
            case "--pans": pans = words.next().flatMap(Int.init) ?? pans
            case "--scan": scan = words.next().flatMap(Int.init) ?? scan
            default: fail("unknown option \(word)")
            }
        }
    }
}

private struct Generator {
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

private func timed<R>(_ body: () throws -> R) rethrows -> (Double, R) {
    let start = DispatchTime.now()
    let result = try body()
    return (Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9, result)
}

private func median(_ values: [Double]?) -> Double {
    guard let values, !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}

func grouped(_ value: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.groupingSeparator = ","
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}

/// `rex session`: both engines taken through the same person-like session:
/// jumps to new places, pans, zooms, and returns to places seen before, with a
/// pause between actions as a person makes. Only actions that fetch are
/// timed, fetching as REX does, the view with a margin either side; a pan or
/// zoom that stays inside what was fetched draws without a fetch, in REX and
/// here. The engines take turns going first, so neither leans on file pages
/// the other has just read.
func runSession(_ arguments: [String]) throws {
    guard arguments.count >= 2 else { fail(usage) }
    let path = arguments[1]
    var actions = 300
    var seed: UInt64 = 20_260_930
    var pause = 0.1
    var words = arguments.dropFirst(2).makeIterator()
    while let word = words.next() {
        switch word {
        case "--actions": actions = words.next().flatMap(Int.init) ?? actions
        case "--seed": seed = words.next().flatMap(UInt64.init) ?? seed
        case "--pause": pause = words.next().flatMap(Double.init) ?? pause
        default: fail("unknown option \(word)")
        }
    }
    let readers: [(String, BamReader)] = [("htslib", try BamReader(path: path, threads: 4, engine: .htslib)),
                                          ("native", try BamReader(path: path, threads: 4, engine: .native))]
    guard readers[1].1.engine == .native else { fail("the native engine does not read \(path)") }
    let probe = readers[0].1
    let primary = (0..<probe.referenceCount).compactMap { tid -> (String, Int)? in
        guard let name = probe.referenceName(Int32(tid)) else { return nil }
        let bare = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        return Int(bare).map { _ in (name, probe.referenceLength(Int32(tid))) }
    }
    guard !primary.isEmpty else { fail("no numbered chromosomes to sample") }

    var random = Generator(seed: seed)
    let views = [1_000, 5_000, 10_000, 30_000, 100_000, 150_000]
    var view = Locus(contig: primary[0].0, start: 1_000_000, end: 1_010_000)
    var fetched: Locus?
    var history: [Locus] = []
    var times: [String: [String: [Double]]] = [:]
    var reads: [String: Int] = [:]
    func length(of contig: String) -> Int { primary.first { $0.0 == contig }?.1 ?? view.end }
    /// REX's fetch interval: the view with a margin either side.
    func interval(for view: Locus) -> Locus {
        let margin = min(max(view.length, 2_000), 50_000)
        return Locus(contig: view.contig, start: max(0, view.start - margin),
                     end: min(length(of: view.contig), view.end + margin))
    }

    print("session       \((path as NSString).lastPathComponent), \(actions) actions, "
          + "\(Int(pause * 1000)) ms between them, \(NativeThreads.interactive) native threads")
    for number in 0..<actions {
        let roll = random.next() % 100
        let kind: String
        switch roll {
        case 0..<25:
            kind = "jump"
            let (name, size) = primary[Int(random.next() % UInt64(primary.count))]
            let width = views[Int(random.next() % UInt64(views.count))]
            let start = Int(random.next() % UInt64(max(1, size - width)))
            history.append(view)
            view = Locus(contig: name, start: start, end: start + width)
        case 25..<65:
            kind = "pan"
            let step = Int(Double(view.length) * (0.2 + Double(random.next() % 80) / 100))
            let shift = random.next() & 1 == 0 ? step : -step
            let start = max(0, min(length(of: view.contig) - view.length, view.start + shift))
            view = Locus(contig: view.contig, start: start, end: start + view.length)
        case 65..<75:
            kind = "zoom in"
            let width = max(500, view.length / 2)
            view = Locus(contig: view.contig, start: view.centre - width / 2, end: view.centre + width / 2)
        case 75..<85:
            kind = "zoom out"
            let width = min(150_000, view.length * 2)
            let start = max(0, view.centre - width / 2)
            view = Locus(contig: view.contig, start: start, end: start + width)
        default:
            kind = "back"
            if let previous = history.popLast() { view = previous } else { continue }
        }
        // Inside what was fetched, REX draws without fetching.
        if let fetched, fetched.contains(view) { continue }
        let target = interval(for: view)
        fetched = target
        let order = number % 2 == 0 ? readers : readers.reversed()
        for (position, (label, reader)) in order.enumerated() {
            let (seconds, count) = try timed { try AlignmentWindow.fetch(reader: reader, locus: target).count }
            times[label, default: [:]][kind, default: []].append(seconds)
            times[label, default: [:]]["all", default: []].append(seconds)
            if position == 0 { times[label, default: [:]]["all, went first", default: []].append(seconds) }
            reads[label, default: 0] += count
        }
        Thread.sleep(forTimeInterval: pause)
    }

    func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }
    print("action           fetches   htslib p50 / p90 / max ms     native p50 / p90 / max ms     p50 faster")
    for kind in ["jump", "pan", "zoom out", "back", "all", "all, went first"] {
        let a = times["htslib"]?[kind] ?? [], b = times["native"]?[kind] ?? []
        guard !a.isEmpty else { continue }
        print(String(format: "%-16@ %7d   %7.1f %7.1f %8.1f       %7.1f %7.1f %8.1f       %6.1fx",
                     kind as NSString, a.count,
                     percentile(a, 0.5) * 1000, percentile(a, 0.9) * 1000, (a.max() ?? 0) * 1000,
                     percentile(b, 0.5) * 1000, percentile(b, 0.9) * 1000, (b.max() ?? 0) * 1000,
                     percentile(a, 0.5) / max(percentile(b, 0.5), 1e-9)))
    }
    let total = (times["htslib"]?["all"]?.reduce(0, +) ?? 0, times["native"]?["all"]?.reduce(0, +) ?? 0)
    print(String(format: "time fetching  htslib %.2f s, native %.2f s, %.1fx; %@ reads each",
                 total.0, total.1, total.0 / max(total.1, 1e-9), grouped(reads["htslib"] ?? 0)))
}
