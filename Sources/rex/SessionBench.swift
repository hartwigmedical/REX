import Foundation
import GBCore

/// The numbered chromosomes, where sessions go and windows are sampled.
func numberedContigs(_ reader: BamReader) throws -> [(String, Int)] {
    let primary = (0..<reader.referenceCount).compactMap { tid -> (String, Int)? in
        guard let name = reader.referenceName(Int32(tid)) else { return nil }
        let bare = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        return Int(bare).map { _ in (name, reader.referenceLength(Int32(tid))) }
    }
    guard !primary.isEmpty else { throw HtsError.ioFailed("no numbered chromosomes to sample") }
    return primary
}

/// Every session replays exactly the same actions for a seed. A nil target
/// means the view moved within the last fetched window.
func replaySession(reader: BamReader, actions: Int, seed: UInt64,
                   visit: (String, Locus, Locus?) throws -> Void) throws {
    let primary = try numberedContigs(reader)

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

/// One reader, REX_ENGINE's, taken through a seeded, person-like session:
/// jumps to new places, pans, zooms and returns to places seen before, with a
/// pause between actions. Only actions that fetch are timed, fetching as REX
/// does, the view with a margin either side; a pan or zoom inside what was
/// fetched draws without a fetch, in REX and here. The same seed gives the
/// same session whichever build runs it, so two builds can be held to one
/// another. The session is written as a tour too, for the app to replay.
func sessionPart(_ run: PerfRun, pause: Double = 0.1) throws {
    let options = run.options
    let reader = try options.open()
    let trace = ProcessInfo.processInfo.environment["REX_NATIVE_TRACE"] != nil
    var times: [String: [Double]] = [:]
    var lines = ["action\tcontig\tstart\tend\treads\tms"]
    // Every change of view, timed in the app until its picture is whole, the
    // same pause apart.
    var steps = ["size 1600 1000", "open \(options.path)", "sleep 45"]
    var reads = 0
    try replaySession(reader: reader, actions: options.actions, seed: options.seed) { kind, view, request in
        steps.append("timed \(kind.replacingOccurrences(of: " ", with: "-")) goto \(view.regionString)")
        steps.append(String(format: "sleep %.2f", pause))
        guard let target = request else { return }
        if trace {
            FileHandle.standardError.write(Data("session: \(kind), view \(view.length / 1_000) kb\n".utf8))
        }
        let (ms, count) = try milliseconds {
            try AlignmentWindow.fetch(reader: reader, locus: target, alleleMinimumQuality: appQuality).count
        }
        times[kind, default: []].append(ms)
        reads += count
        lines.append("\(kind)\t\(target.contig)\t\(target.start)\t\(target.end)\t\(count)\t\(String(format: "%.3f", ms))")
        Thread.sleep(forTimeInterval: pause)
    }
    let every = times.values.flatMap { $0 }
    run.time("session fetch median ms", median(every))
    run.info("session fetch p90 ms", percentile(every, 0.9))
    run.time("session time fetching ms", every.reduce(0, +), floor: PerfRun.floor * Double(every.count))
    run.exact("session reads", reads)
    for kind in times.keys.sorted() {
        run.info("session \(kind) median ms", median(times[kind]))
    }
    try run.write(Data((lines.joined(separator: "\n") + "\n").utf8), "session.tsv")
    try run.write(Data((steps.joined(separator: "\n") + "\n").utf8), "session.tour")
}
