import Foundation
import GBCore

/// Both session commands replay exactly the same actions. A nil target
/// means the view moved within the last fetched window.
func replaySession(reader: BamReader, actions: Int, seed: UInt64,
                   visit: (String, Locus, Locus?) throws -> Void) throws {
    let primary = (0..<reader.referenceCount).compactMap { tid -> (String, Int)? in
        guard let name = reader.referenceName(Int32(tid)) else { return nil }
        let bare = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        return Int(bare).map { _ in (name, reader.referenceLength(Int32(tid))) }
    }
    guard !primary.isEmpty else { throw HtsError.ioFailed("no numbered chromosomes to sample") }

    var random = Generator(seed: seed)
    let views = [1_000, 5_000, 10_000, 30_000, 100_000, 150_000]
    var view = Locus(contig: primary[0].0, start: 1_000_000, end: 1_010_000)
    var fetched: Locus?
    var history: [Locus] = []
    func length(of contig: String) -> Int { primary.first { $0.0 == contig }?.1 ?? view.end }
    func interval(for view: Locus) -> Locus {
        let margin = min(max(view.length, 2_000), 50_000)
        return Locus(contig: view.contig, start: max(0, view.start - margin),
                     end: min(length(of: view.contig), view.end + margin))
    }

    for _ in 0..<actions {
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
        view = view.clamped(to: length(of: view.contig))
        if let fetched, fetched.contains(view) {
            try visit(kind, view, nil)
        } else {
            let target = interval(for: view)
            fetched = target
            try visit(kind, view, target)
        }
    }
}

struct SessionOptions {
    var actions = 300
    var seed: UInt64 = 20_260_930
    var pause = 0.1
    var output: String?
    var tour: String?

    init(_ arguments: ArraySlice<String>, single: Bool) throws {
        var words = arguments.makeIterator()
        while let word = words.next() {
            guard let value = words.next(), !value.hasPrefix("--") else {
                throw HtsError.ioFailed("missing value for \(word)")
            }
            switch word {
            case "--actions":
                guard let n = Int(value), n > 0 else { throw HtsError.ioFailed("invalid action count") }
                actions = n
            case "--seed":
                guard let n = UInt64(value) else { throw HtsError.ioFailed("invalid seed") }
                seed = n
            case "--pause":
                guard let n = Double(value), n.isFinite, n >= 0, n * 1000 < Double(Int.max) else {
                    throw HtsError.ioFailed("invalid pause")
                }
                pause = n
            case "--out" where single: output = value
            case "--tour" where single: tour = value
            default: throw HtsError.ioFailed("unknown option \(word)")
            }
        }
    }
}

/// One reader taken through a seeded, person-like session: jumps to new
/// places, pans, zooms and returns to places seen before, with a pause between
/// actions. Only actions that fetch are timed, fetching as REX does, the view
/// with a margin either side; a pan or zoom inside what was fetched draws
/// without a fetch, in REX and here. The same seed gives the same session
/// whichever build runs it, so two builds can be held to one another.
func runSingleSession(path: String, actions: Int, seed: UInt64, pause: Double, label: String,
                      output: String?, tour: String? = nil, makeReader: () throws -> BamReader) throws {
    if let output { try ReadOnly.check(output, against: [path, tour]) }
    if let tour { try ReadOnly.check(tour, against: [path]) }
    let reader = try makeReader()
    let trace = ProcessInfo.processInfo.environment["REX_NATIVE_TRACE"] != nil
    var times: [String: [Double]] = [:]
    var lines = ["action\tcontig\tstart\tend\treads\tms"]
    // The same session as a tour for the app: every change of view, timed
    // until its picture is whole, the same pause apart.
    var steps = ["size 1600 1000", "open \(path)", "sleep 45"]
    var reads = 0
    try replaySession(reader: reader, actions: actions, seed: seed) { kind, view, request in
        if tour != nil {
            steps.append("timed \(kind.replacingOccurrences(of: " ", with: "-")) goto \(view.regionString)")
            steps.append(String(format: "sleep %.2f", pause))
        }
        guard let target = request else { return }
        if trace {
            FileHandle.standardError.write(Data("session: \(kind), view \(view.length / 1_000) kb\n".utf8))
        }
        let began = DispatchTime.now().uptimeNanoseconds
        let count = try AlignmentWindow.fetch(reader: reader, locus: target).count
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9
        times[kind, default: []].append(seconds)
        times["all", default: []].append(seconds)
        reads += count
        if output != nil {
            lines.append("\(kind)\t\(target.contig)\t\(target.start)\t\(target.end)\t\(count)\t\(String(format: "%.3f", seconds * 1000))")
        }
        Thread.sleep(forTimeInterval: pause)
    }

    print("session       \(label): \((path as NSString).lastPathComponent), \(actions) actions, seed \(seed), "
          + "\(Int(pause * 1000)) ms between them")
    print("action        fetches      p50      p90      p99      max     mean   (ms)")
    for kind in ["jump", "pan", "zoom in", "zoom out", "back", "all"] {
        guard let values = times[kind], !values.isEmpty else { continue }
        print(String(format: "%-12@ %8d %8.1f %8.1f %8.1f %8.1f %8.1f", kind as NSString, values.count,
                     percentile(values, 0.5) * 1000, percentile(values, 0.9) * 1000, percentile(values, 0.99) * 1000,
                     (values.max() ?? 0) * 1000, values.reduce(0, +) / Double(values.count) * 1000))
    }
    print(String(format: "time fetching %.2f s for %d reads", times["all"]?.reduce(0, +) ?? 0, reads))
    if let output {
        try ReadOnly.write(Data((lines.joined(separator: "\n") + "\n").utf8), to: output, against: [path, tour])
    }
    if let tour {
        try ReadOnly.write(Data((steps.joined(separator: "\n") + "\n").utf8), to: tour, against: [path, output])
    }
}

/// `rex session1 <bam> [--actions N] [--seed S] [--pause seconds] [--out timings.tsv]`
func runSingleSessionCommand(_ arguments: [String], label: String, makeReader: (String) throws -> BamReader) throws {
    guard arguments.count >= 2 else { throw HtsError.ioFailed("usage: rex session1 <bam> [options]") }
    let options = try SessionOptions(arguments.dropFirst(2), single: true)
    try runSingleSession(path: arguments[1], actions: options.actions, seed: options.seed,
                         pause: options.pause, label: label, output: options.output, tour: options.tour) {
        try makeReader(arguments[1])
    }
}
