import Foundation
import GBCore

/// A zoom out at a trackpad's pace through the reads of the view REX makes,
/// three ways: as REX read it before, a read at every step past what is
/// held, none stopped, each on a reader of its own; with a newer read
/// stopping the one under way, as a button or key zoom now reads; and as a
/// pinch or the wheel now reads, what is held shown while it goes on and one
/// read once it rests. Each read is what the app's is: the view with its
/// margin, built without the engine's window cache, its alleles counted.
@MainActor
func runZoomBenchmark(_ arguments: [String]) throws {
    let help = "usage: rex zoombench <bam> <locus> [--to 120000] [--step 1.05] [--hz 60] [--runs 3] [--rest 0.15]"
    guard arguments.count >= 3 else { fail(help) }
    let path = arguments[1]
    var to = 120_000, step = 1.05, hz = 60.0, runs = 3, rest = 0.15
    var words = arguments.dropFirst(3).makeIterator()
    while let word = words.next() {
        guard let value = words.next() else { fail(help) }
        switch word {
        case "--to": guard let n = Int(value) else { fail(help) }; to = n
        case "--step": guard let n = Double(value) else { fail(help) }; step = n
        case "--hz": guard let n = Double(value) else { fail(help) }; hz = n
        case "--runs": guard let n = Int(value) else { fail(help) }; runs = n
        case "--rest": guard let n = Double(value) else { fail(help) }; rest = n
        default: fail(help)
        }
    }
    guard to > 0, runs > 0, step.isFinite, step > 1, hz.isFinite, hz > 0,
          hz < Double(Int.max), (1 / hz).isFinite, rest.isFinite, rest >= 0,
          rest < Double(Int.max) else { fail(help) }
    let probe = try BamReader(path: path, threads: 4)
    let lengths = Dictionary(uniqueKeysWithValues: probe.referenceNames.enumerated().map {
        ($0.element, probe.referenceLength(Int32($0.offset)))
    })
    guard let start = Locus.parse(arguments[2], contigLength: { lengths[$0] }),
          let contigLength = lengths[start.contig] else { fail("could not read '\(arguments[2])' as a locus") }
    let target = min(to, contigLength)
    var views = [start.clamped(to: contigLength)]
    while let last = views.last, last.length < target {
        let width = Int(min(Double(contigLength), Double(last.length) * step))
        guard width > last.length else { fail("--step is too small to advance this view") }
        views.append(last.zoomed(toLength: width).clamped(to: contigLength))
    }
    let setup = ZoomSetup(key: ReaderPool.Key(path: path, indexPath: nil, referenceFasta: nil),
                          views: views, interval: 1 / hz, rest: rest, contigLength: contigLength)

    print("source   \(URL(fileURLWithPath: path).lastPathComponent), \(probe.engine.rawValue) engine")
    print("zoom     \(start.displayString), \(Coordinates.grouped(start.length)) bp to "
          + "\(Coordinates.grouped(views.last!.length)) bp in \(views.count - 1) steps at \(Int(hz)) Hz, "
          + String(format: "%.2f s", Double(views.count - 1) / hz))
    print("runs     \(runs) of each, alternated, after one untimed to warm the caches")
    print("")

    _ = blockOn { await ZoomRun(setup, .everyStep).run() }
    var results: [ZoomPolicy: [ZoomResult]] = [:]
    for _ in 0..<runs {
        for policy in ZoomPolicy.allCases {
            ReaderPool.shared.evictAll()
            results[policy, default: []].append(blockOn { await ZoomRun(setup, policy).run() })
        }
    }
    print("                                    stood still   settled   all done  reads  stopped  decoded reads    CPU")
    for policy in ZoomPolicy.allCases {
        let each = results[policy] ?? []
        print(String(format: "  %-32s %8.0f ms %7.0f ms %7.0f ms %6.0f %8.0f %14.0f %6.2f s",
                     (policy.title as NSString).utf8String!, median(each.map(\.stood)),
                     median(each.map(\.settled)), median(each.map(\.busy)), median(each.map { Double($0.started) }),
                     median(each.map { Double($0.stopped) }), median(each.map { Double($0.decoded) }),
                     median(each.map(\.cpu))))
    }
    print("")
    print("stood still: the longest the view did not follow the fingers, during the zoom or after it; settled:")
    print("from the last step to the reads of the view it ends on ready; all done: to the end of every read")
    print("started; reads: of the view started; decoded reads: in the reads that ran to their end. Medians.")
}

private enum ZoomPolicy: CaseIterable {
    case everyStep, stoppingStale, onceLifted, onceRested

    var title: String {
        switch self {
        case .everyStep: "before: a read at every step"
        case .stoppingStale: "a newer read stops the last"
        case .onceLifted: "now, trackpad: read as it lifts"
        case .onceRested: "now, wheel: read once it rests"
        }
    }
}

private struct ZoomSetup: Sendable {
    let key: ReaderPool.Key
    let views: [Locus]
    let interval: Double
    let rest: Double
    let contigLength: Int

    /// The view with the app's margin either side, as BrowserModel fetches it.
    func fetched(_ view: Locus) -> Locus {
        let margin = min(max(view.length, 2_000), 50_000)
        return Locus(contig: view.contig, start: max(0, view.start - margin), end: view.end + margin)
            .clamped(to: contigLength)
    }
}

private struct ZoomResult: Sendable {
    var settled = 0.0, busy = 0.0, cpu = 0.0, stood = 0.0
    var started = 0, stopped = 0, decoded = 0
}

/// One zoom, its reads' state kept as the app's model keeps it: a read is
/// the view's when it lands while still the newest, and only then is what
/// is held.
private actor ZoomRun {
    let setup: ZoomSetup
    let policy: ZoomPolicy
    var held: Locus
    var newest = 0
    var reading: (generation: Int, span: Locus, task: Task<Void, Never>)?
    var all: [Task<Void, Never>] = []
    var result = ZoomResult()
    var landedAt: [Int: Date] = [:]
    /// Since when the view has stood still, waiting on a read, under the
    /// policies that wait: now, what is held is drawn at every step.
    var standingSince: Date?

    init(_ setup: ZoomSetup, _ policy: ZoomPolicy) {
        self.setup = setup
        self.policy = policy
        held = setup.fetched(setup.views[0])
    }

    func run() async -> ZoomResult {
        let cpuBefore = cpuSeconds()
        let began = Date()
        for (index, view) in setup.views.enumerated().dropFirst() {
            let due = began.addingTimeInterval(Double(index) * setup.interval)
            if due > Date() { try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow)) }
            guard !held.contains(view) else { continue }
            switch policy {
            case .everyStep, .stoppingStale:
                if standingSince == nil { standingSince = Date() }
                read(view, stopping: policy == .stoppingStale)
            case .onceLifted, .onceRested: break
            }
        }
        let ended = Date()
        let last = setup.views[setup.views.count - 1]
        if policy == .onceLifted || policy == .onceRested {
            if policy == .onceRested { try? await Task.sleep(for: .seconds(setup.rest)) }
            if !held.contains(last), !(reading?.span.contains(last) ?? false) { read(last, stopping: true) }
        }
        let wanted = newest
        for task in all { await task.value }
        if let standingSince { result.stood = max(result.stood, Date().timeIntervalSince(standingSince) * 1_000) }
        result.busy = Date().timeIntervalSince(ended) * 1_000
        // Zero where the view it ends on was read before it ended.
        result.settled = held.contains(last) ? max(0, (landedAt[wanted] ?? ended).timeIntervalSince(ended) * 1_000) : .nan
        result.cpu = cpuSeconds() - cpuBefore
        return result
    }

    private func read(_ view: Locus, stopping: Bool) {
        if stopping, let reading {
            reading.task.cancel()
            self.reading = nil
        }
        newest += 1
        let generation = newest
        let span = setup.fetched(view)
        let key = setup.key
        result.started += 1
        let pool = ProcessInfo.processInfo.environment["REX_BENCH_POOL"] == "cooperative"
        let task = Task {
            let window: AlignmentWindow?
            if pool {
                // As the app read before: on Swift's cooperative pool.
                let work = Task.detached(priority: .userInitiated) { () -> AlignmentWindow? in
                    try? ReaderPool.shared.withReader(key) { reader in
                        try AlignmentWindow.fetch(reader: reader, locus: span, cacheWindow: false, prefetch: false,
                                                  shouldStop: { stopping && Task.isCancelled })
                            .withAlleles(minimumQuality: 20)
                    }
                }
                window = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            } else {
                window = await offThePool { stopped in
                    try? ReaderPool.shared.withReader(key) { reader in
                        let window = try AlignmentWindow.fetch(reader: reader, locus: span, cacheWindow: false,
                                                               prefetch: false, shouldStop: { stopping && stopped() })
                        if stopping, stopped() { throw CancellationError() }
                        return window.withAlleles(minimumQuality: 20)
                    }
                }
            }
            self.landed(generation, span: span, window: window)
        }
        reading = (generation, span, task)
        all.append(task)
    }

    private func landed(_ generation: Int, span: Locus, window: AlignmentWindow?) {
        guard let window else {
            result.stopped += 1
            return
        }
        result.decoded += window.count
        if reading?.generation == generation { reading = nil }
        guard generation == newest else { return }
        held = span
        landedAt[generation] = Date()
        if let standingSince {
            result.stood = max(result.stood, Date().timeIntervalSince(standingSince) * 1_000)
            self.standingSince = nil
        }
    }
}

private func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

/// Runs async work to its end from the command line's synchronous code.
private func blockOn<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var value: T?
    Task.detached {
        value = await work()
        done.signal()
    }
    done.wait()
    return value!
}
