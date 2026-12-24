import Foundation
import GBCore

/// Persistent, versioned interface over standard input and output, which the
/// web UI's local server drives. No UI framework or HTTP stack enters the
/// engine. Requests use zero-based, half-open coordinates.
///
/// A request is one line of JSON. A reply is a line of JSON naming the
/// request's id, its type and how many bytes follow: JSON for most methods,
/// and for a window the binary columns WebWindowEncoder writes, which the
/// server passes to the browser as they are.
final class WebEngine {
    private enum Reply {
        case json(Any)
        case binary(Data)
    }

    /// Reads past this are not fetched, for a view of 150 kb and its margins,
    /// as desktop REX fetches.
    private static let safetyCeiling = 1_000_000
    /// The window a reference is read for: a view at the read limit and a
    /// margin of its own width either side.
    private static let referenceSpanLimit = 450_000
    /// Windows and row layouts are kept per view, for this many views at
    /// most, so a source dropped without a close cannot hold its memory.
    private static let keptViews = 16

    private var windows: [String: AlignmentWindow] = [:]
    private var layouts: [String: WebReadLayout] = [:]
    private var views: [String] = []
    private var references: [String: ReferenceSequence] = [:]
    private var lockedReference: WebReferenceBlocks?
    private var referenceProblem: String?
    /// The reference whose bases the window asked for last could not be read from.
    private var unreadReference: String?
    /// HMF's reference of each build asked for, for BAMs the locked one is not for.
    private var buildReferences: [Int: WebReferenceBlocks] = [:]
    /// The reference each BAM reads with, and the BAMs neither the locked one nor their build's agrees with.
    private var readerReferences: [String: WebReferenceBlocks] = [:]
    private var withoutReference: Set<String> = []
    private var variants: [String: VariantTrack] = [:]
    /// Which of its file's each SV caller's event is, by which the page names one: its ID may be `.`, or another's too.
    private var events: [String: [StructuralVariant: Int]] = [:]
    private var tables: [String: FeatureTable] = [:]
    /// Each table's track per layout its column picker chose.
    private var features: [String: FeatureTrack] = [:]
    private var geneSets: [Int: WebGenes] = [:]
    /// What the coverage track draws over a window beside its depth, worked out once a window.
    private var coverageExtras: [String: (serial: Int, cutoffs: ExtrasCutoffs, extras: [String: Any])] = [:]
    /// What the request under way is doing, each step as the work reaches it, for the person waiting on it.
    private var progress = LoadProgress()
    /// Whether the server has asked the request under way to stop.
    private let stopping = Stopping()

    func run() async {
        WebHosting.install()
        CloudStorage.install()
        defer { CloudStorage.removeTokens() }
        // Lines are read on a thread of their own, so a stop reaches the request under way, which the loop below is busy
        // with: a read of the view the person has zoomed past, or stopped, stops rather than running to its end.
        let (lines, feed) = AsyncStream.makeStream(of: String.self)
        let stopping = stopping
        Thread.detachNewThread {
            while let line = readLine() {
                if let stop = WebEngine.stop(in: line) { stopping.stop(stop); continue }
                feed.yield(line)
            }
            feed.finish()
        }
        for await line in lines {
            var id: Any = NSNull()
            var reporter: DispatchSourceTimer?
            do {
                guard let bytes = line.data(using: .utf8),
                      var request = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                    throw Problem("Expected a JSON object")
                }
                id = request["id"] ?? NSNull()
                stopping.begin((id as? NSNumber)?.intValue)
                let started = Date()
                progress = LoadProgress()
                reporter = Self.report(progress, id: (id as? NSNumber)?.intValue)
                try WebHosting.check(&request)
                let token = CloudStorage.tokenSource == .given ? "Putting the session's Google token in place for the bucket"
                    : "Getting a gcloud token for the bucket"
                // Load Genome from URL takes a gs:// folder too, as IGV's does: the FASTA in it with its .fai beside it.
                if request["method"] as? String == "load-genome", let asked = request["reference"] as? String,
                   CloudStorage.isCloud(asked), !Self.namesFasta(asked) {
                    progress.step(token)
                    _ = try await CloudStorage.shared.authorise(asked)
                    progress.step("Listing the folder for a FASTA with its .fai")
                    request["reference"] = try await Self.fasta(inFolder: asked)
                }
                for path in WebHosting.readPaths(of: request) where CloudStorage.isCloud(path) {
                    progress.step(token)
                    _ = try await CloudStorage.shared.authorise(path)
                }
                let payload: Data, type: String
                let reply: Reply
                if request["method"] as? String == "credentials" {
                    // A person's own Google token, on a shared server: their buckets open with it and nothing else.
                    guard WebHosting.isHosted else { throw Problem("This engine reads buckets with your own gcloud login") }
                    try await CloudStorage.shared.give(request["accessToken"] as? String)
                    let given = await CloudStorage.shared.hasGivenToken
                    reply = .json(["given": given])
                } else {
                    if request["method"] as? String == "configure", let billing = request["billingProject"] as? String {
                        await Self.chooseBilling(billing)
                    }
                    do {
                        unreadReference = nil
                        var answer = try dispatch(request)
                        // A bucket's token lasts an hour, and a BAM outside a bucket has none renewed for its reference:
                        // the bases are asked for once more with a new one, as desktop REX asks.
                        if let unread = unreadReference, CloudStorage.isCloud(unread), !stopping.isStopped,
                           (try? await CloudStorage.shared.renew(ifOlderThan: 0)) != nil {
                            answer = try dispatch(request)
                        }
                        reply = answer
                    } catch let error where !(error is CancellationError) && Self.isUnbilled(request) {
                        throw Problem("\(error). Its bucket is requester pays: name a project to bill its reads to under Settings, Google Cloud, Billing")
                    }
                }
                switch reply {
                case .json(let value):
                    payload = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
                    type = "json"
                case .binary(let data):
                    payload = data
                    type = "binary"
                }
                reporter?.cancel()
                try Self.send(["id": id, "type": type, "bytes": payload.count,
                          "engineMs": Date().timeIntervalSince(started) * 1000], payload)
            } catch {
                reporter?.cancel()
                try? Self.send(["id": id, "error": error is CancellationError ? "Stopped" : String(describing: error)], Data())
            }
        }
    }

    /// The request a stop line names: `{"method": "stop", "target": id}`, which the server writes while that request is
    /// under way. It carries an id of its own, never a request's, so an engine that reads it as a request answers it
    /// with an error the server drops.
    private static func stop(in line: String) -> Int? {
        guard line.contains("\"stop\""), let bytes = line.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              request["method"] as? String == "stop" else { return nil }
        return (request["target"] as? NSNumber)?.intValue
    }

    /// The project a requester-pays bucket's reads are billed to, from the page's Settings, Google Cloud, Billing: on a
    /// shared server too, where the person's own token is what pays. A new one bills the buckets in use at once. Text no
    /// project ID could be is left out, so nothing else rides on a path as its userProject.
    private static func chooseBilling(_ asked: String) async {
        let chosen = asked.trimmingCharacters(in: .whitespacesAndNewlines)
        guard chosen.isEmpty || isProjectID(chosen) else { return }
        let previous = CloudStorage.chosenBillingProject.withLock { held -> String in
            let old = held
            held = chosen
            return old
        }
        if chosen != previous { await CloudStorage.shared.rebill(choosing: chosen) }
    }

    /// Whether text could be a Google Cloud project ID: letters, digits and hyphens, and the dots and colon of an older
    /// domain-scoped one.
    static func isProjectID(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9][A-Za-z0-9.:_-]{0,99}$"#, options: .regularExpression) != nil
    }

    /// The library's insert size, as bwa takes it to pair one read, as desktop REX works it out: the median and spread
    /// of TLEN over the proper pairs in view, each counted once by its leftmost read. Nil with fewer than ten.
    static func insertSize(in window: AlignmentWindow) -> (mean: Int, deviation: Int)? {
        var sizes: [Int] = []
        for i in 0..<window.count where window.flag[i] & 0x2 != 0 && window.insertSize[i] > 0 {
            sizes.append(Int(window.insertSize[i]))
        }
        guard sizes.count >= 10 else { return nil }
        sizes.sort()
        let median = sizes[sizes.count / 2]
        let spread = sizes.map { abs($0 - median) }.sorted()[sizes.count / 2]
        return (median, max(10, Int((Double(spread) * 1.4826).rounded())))
    }

    /// Whether a request reads a gs:// path whose bucket is requester pays with no project to bill.
    private static func isUnbilled(_ request: [String: Any]) -> Bool {
        WebHosting.readPaths(of: request).contains { RequesterPays.isUnbilled($0) }
    }

    /// The request under way, and the requests the server has asked to stop, which may come before the loop takes up the
    /// request they name. Set by the line reader, asked by the request's own work.
    private final class Stopping: @unchecked Sendable {
        private let lock = NSLock()
        private var active: Int?
        private var stopped: Set<Int> = []

        func begin(_ id: Int?) {
            lock.lock(); defer { lock.unlock() }
            active = id
            // Ids only grow: a stop for a request before this one is for one already answered.
            if let id { stopped = stopped.filter { $0 >= id } }
        }

        func stop(_ id: Int) {
            lock.lock(); defer { lock.unlock() }
            stopped.insert(id)
        }

        var isStopped: Bool {
            lock.lock(); defer { lock.unlock() }
            return active.map(stopped.contains) ?? false
        }
    }

    /// Replies and the progress lines between them are each written whole, from the request's thread and the reporter's.
    private static let output = NSLock()

    private static func send(_ header: [String: Any], _ payload: Data) throws {
        var data = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
        data.append(10)
        data.append(payload)
        output.lock(); defer { output.unlock() }
        FileHandle.standardOutput.write(data)
    }

    /// Says what a request is doing, as desktop REX's waits say it: each step as the work reaches it, once the wait is long
    /// enough to notice and while it lasts. The server hands each line to the page, which shows it where the person waits.
    private static func report(_ progress: LoadProgress, id: Int?) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "rex.web-engine.progress"))
        let said = SaidLine()
        timer.setEventHandler {
            let line = progress.now.step.isEmpty ? "" : progress.line()
            guard !line.isEmpty, line != said.line else { return }
            said.line = line
            try? send(["id": id as Any? ?? NSNull(), "progress": line], Data())
        }
        timer.schedule(deadline: .now() + 0.3, repeating: 0.25)
        timer.resume()
        return timer
    }

    /// The line a reporter said last, touched only on its timer's queue.
    private final class SaidLine: @unchecked Sendable { var line = "" }

    private struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    private func required(_ input: [String: Any], _ key: String) throws -> String {
        guard let value = input[key] as? String, !value.isEmpty else { throw Problem("Missing \(key)") }
        return value
    }
    private func optional(_ input: [String: Any], _ key: String) -> String? {
        (input[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    private func number(_ input: [String: Any], _ key: String, _ fallback: Int = 0) -> Int {
        (input[key] as? NSNumber)?.intValue ?? fallback
    }
    private func locus(_ input: [String: Any]) throws -> Locus {
        let start = number(input, "start"), end = number(input, "end")
        guard start >= 0, end > start, end - start <= 2_000_000 else {
            throw Problem("Choose an interval between 1 and 2,000,000 bases")
        }
        return Locus(contig: try required(input, "contig"), start: start, end: end)
    }

    /// Only a CRAM decodes with a reference, so only a CRAM's reader is keyed
    /// by one, as desktop REX keys them: a BAM keeps its reader, header and
    /// index whatever the reference. htslib finds a FASTA's index only beside
    /// it, so a CRAM decodes with the locked reference only when that is a
    /// copy with its index alongside.
    private func withReader<T>(_ input: [String: Any], _ body: (BamReader) throws -> T) throws -> T {
        let path = try required(input, "path")
        let key = ReaderPool.Key(path: path, indexPath: optional(input, "index"), referenceFasta: cramReference(path))
        return try ReaderPool.shared.withReader(key, body)
    }

    private func cramReference(_ path: String) -> String? {
        let locked = WebReferences.locked
        let cram = (URL(string: path).flatMap { $0.scheme == nil ? nil : $0.path } ?? path).lowercased().hasSuffix(".cram")
        return cram && locked.index == nil ? locked.path : nil
    }

    private func contigs(of reader: BamReader) -> [(name: String, length: Int)] {
        reader.referenceNames.enumerated().map { (name: $0.element, length: reader.referenceLength(Int32($0.offset))) }
    }

    /// The locked reference when this BAM's contigs are its own, else HMF's
    /// reference of the BAM's build when they are that one's, else nil. A
    /// reference that cannot be reached is tried again on the next request.
    private func reference(for reader: BamReader) -> WebReferenceBlocks? {
        if let known = readerReferences[reader.path] { return known }
        if withoutReference.contains(reader.path) { return nil }
        let contigs = contigs(of: reader), locked = lockedBlocks()
        if let locked, locked.agrees(with: contigs) {
            readerReferences[reader.path] = locked
            return locked
        }
        if let build = GenomeBuild.infer(contigs: contigs)?.rawValue, let own = buildReference(build), own.agrees(with: contigs) {
            readerReferences[reader.path] = own
            return own
        }
        if referenceProblem == nil { withoutReference.insert(reader.path) }
        return nil
    }

    /// The locked reference, read the first time it is asked for.
    private func lockedBlocks() -> WebReferenceBlocks? {
        if lockedReference == nil {
            let locked = WebReferences.locked
            do {
                lockedReference = try WebReferenceBlocks(path: locked.path, indexPath: locked.index)
                referenceProblem = nil
            } catch {
                referenceProblem = "The reference could not be read: \(error)"
            }
        }
        return lockedReference
    }

    /// HMF's reference of a build (WebReferences.hmf), read the first time it is asked for: none for the locked one's.
    private func buildReference(_ build: Int) -> WebReferenceBlocks? {
        if let kept = buildReferences[build] { return kept }
        guard let hmf = WebReferences.hmf(build: build), hmf.path != WebReferences.locked.path else { return nil }
        do {
            let blocks = try WebReferenceBlocks(path: hmf.path, indexPath: hmf.index)
            buildReferences[build] = blocks
            return blocks
        } catch {
            referenceProblem = "The GRCh\(build) reference could not be read: \(error)"
            return nil
        }
    }

    /// A BAM whose contigs are not the reference's by name and length, said as desktop REX's reference note says it:
    /// the FASTA tried, HMF's of the BAM's own build where that was tried and else the locked one, and the first contig
    /// whose length differs there.
    private func referenceMismatch(build: Int?, contigs: [(name: String, length: Int)]) -> String {
        let own = build.flatMap { buildReferences[$0] }
        let reference = lockedReference.flatMap { GenomeBuild.infer(contigs: $0.contigs)?.rawValue }
        if own == nil, let build, let reference, build != reference {
            return "This BAM is GRCh\(build) and the reference, \(Self.fileName(WebReferences.locked.path)), is GRCh\(reference): another genome build, so its reads show without bases"
        }
        let tried = own ?? lockedReference
        let name = Self.fileName(tried?.path ?? WebReferences.locked.path)
        if let tried, let differing = Self.differingContig(contigs, in: tried.contigs) {
            return "\(differing.name) is \(Self.grouped(differing.length)) bp in this BAM and \(Self.grouped(differing.inReference)) bp in the reference, \(name), so its reads show without bases"
        }
        return "This BAM's contigs are not those of the reference, \(name), by name and length: another genome build, so its reads show without bases"
    }

    /// The first of a BAM's contigs the reference holds, by any of its spellings, at another length.
    private static func differingContig(_ contigs: [(name: String, length: Int)], in reference: [(name: String, length: Int)])
        -> (name: String, length: Int, inReference: Int)? {
        let lengths = Dictionary(reference.map { ($0.name, $0.length) }, uniquingKeysWith: { first, _ in first })
        for contig in contigs {
            let sizes = ContigNames.spellings(of: contig.name).compactMap { lengths[$0] }
            if let size = sizes.first, !sizes.contains(contig.length) { return (contig.name, contig.length, size) }
        }
        return nil
    }

    /// A reference's file name, a URL's without its query, which can hold a signature.
    private static func fileName(_ path: String) -> String {
        (path as NSString).lastPathComponent.components(separatedBy: "?")[0]
    }

    /// A length with commas between its thousands, as the page writes numbers, whatever the locale.
    private static func grouped(_ value: Int) -> String {
        let digits = Array(String(value))
        return digits.enumerated().map { index, digit in
            index > 0 && (digits.count - index) % 3 == 0 ? ",\(digit)" : "\(digit)"
        }.joined()
    }

    /// A region typed by a person, read from the base the page shows positions from: its `base`, "1-based" unless it
    /// says "0-based", as desktop REX reads its region box. A region the page writes itself sends no base.
    private func parse(_ text: String, _ contigs: [(name: String, length: Int)], _ input: [String: Any] = [:]) -> [String: Any]? {
        let lengths = Dictionary(contigs.map { ($0.name, $0.length) }, uniquingKeysWith: { first, _ in first })
        let base = CoordinateBase(rawValue: optional(input, "base") ?? "") ?? .one
        guard let found = Locus.parse(text, base: base, contigLength: { lengths[$0] }) else { return nil }
        return ["contig": found.contig, "start": found.start, "end": found.end]
    }

    /// One build's genes, loaded the first time they are asked for.
    private func genes(_ input: [String: Any]) throws -> WebGenes {
        let build = number(input, "build", 38)
        let chosen = optional(input, "directory").map { NSString(string: $0).expandingTildeInPath }
        if let loaded = geneSets[build], chosen == nil || chosen == loaded.directory { return loaded }
        guard let directory = chosen ?? WebResources.ensemblDirectory(build: build) else {
            throw Problem("No GRCh\(build) genes found: set an Ensembl folder in Settings, or REX_ENSEMBL_DIR")
        }
        let loaded = try WebGenes(build: build, directory: directory)
        geneSets[build] = loaded
        return loaded
    }

    /// The reference for annotation of a build: the locked one when it is that build's (GRCh38's, unless Load Genome
    /// chose another), else HMF's of that build.
    private func referenceFor(build: Int) -> WebReferenceBlocks? {
        if lockedReference == nil {
            let locked = WebReferences.locked
            lockedReference = try? WebReferenceBlocks(path: locked.path, indexPath: locked.index)
        }
        if let reference = lockedReference {
            if referenceBuild?.path != reference.path {
                referenceBuild = (reference.path, GenomeBuild.infer(contigs: reference.contigs)?.rawValue)
            }
            if referenceBuild?.build == build { return reference }
        }
        return buildReference(build)
    }
    private var referenceBuild: (path: String, build: Int?)?

    /// Any interval on a contig, as wide as the contig: genes are looked up for any view.
    private func span(_ input: [String: Any]) throws -> Locus {
        let start = number(input, "start"), end = number(input, "end")
        guard start >= 0, end > start else { throw Problem("Choose an interval") }
        return Locus(contig: try required(input, "contig"), start: start, end: end)
    }

    /// Keeps a view's window, dropping the least recently used view's past the limit.
    private func keep(_ window: AlignmentWindow, for key: String) {
        windows[key] = window
        views.removeAll { $0 == key }
        views.append(key)
        while views.count > Self.keptViews { forget(view: views.removeFirst()) }
    }

    private func forget(view key: String) {
        windows[key] = nil
        layouts[key] = nil
        coverageExtras[key] = nil
    }

    private func detail(_ input: [String: Any], reader: BamReader) throws -> ReadDetail {
        let hash: UInt64
        if let encoded = input["hash"] as? String, let value = UInt64(encoded, radix: 16) { hash = value }
        else { hash = NameHash.of(try required(input, "name")) }
        let contig = try required(input, "contig"), position = number(input, "position")
        let found = try (input["flag"] as? NSNumber).map { flag in
            try reader.detail(contig: contig, record: .init(nameHash: hash, position: Int32(clamping: position), flag: UInt16(clamping: flag.intValue),
                                                            cigar: (input["cigarHash"] as? NSNumber)?.uint32Value ?? 0))
        } ?? reader.detail(contig: contig, position: position, nameHash: hash)
        guard let read = found else { throw Problem("That read was not found again: its BAM may have changed. Reload, in the menu, reads the view again.") }
        return read
    }

    /// A record as the page names one it has drawn: its name's hash, its start, its flag and its CIGAR's hash, which one a
    /// session kept without has none of.
    private static func recordKey(_ pick: [Any]) -> AlignmentWindow.RecordKey? {
        guard pick.count >= 3, let hash = (pick[0] as? String).flatMap({ UInt64($0, radix: 16) }),
              let position = (pick[1] as? NSNumber)?.intValue, let flag = (pick[2] as? NSNumber)?.intValue else { return nil }
        return .init(nameHash: hash, position: Int32(clamping: position), flag: UInt16(truncatingIfNeeded: flag),
                     cigar: pick.count > 3 ? (pick[3] as? NSNumber)?.uint32Value ?? 0 : 0)
    }

    /// Name hashes go to the browser as 16 hexadecimal digits: a UInt64 does
    /// not fit a JavaScript number.
    static func hex(_ hash: UInt64) -> String {
        let digits = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 - digits.count)) + digits
    }

    private func readJSON(_ read: ReadDetail) -> [String: Any] {
        ["name": read.name, "contig": read.contig, "position": read.position, "end": read.endPosition,
         "mapq": read.mappingQuality, "flag": Int(read.flag), "cigar": read.cigar,
         "mateContig": read.mateContig as Any? ?? NSNull(), "matePosition": read.matePosition,
         "sequence": read.sequence, "qualities": read.qualities, "fasta": read.fasta,
         "fastq": read.fastq as Any? ?? NSNull(), "sam": read.samLine, "flags": read.flagDescriptions,
         "tags": Dictionary(read.tags, uniquingKeysWith: { _, last in last }),
         "hash": Self.hex(NameHash.of(read.name)), "pairEnd": read.pairEnd, "insertSize": read.insertSize,
         "leadingSoftClip": read.leadingSoftClip, "trailingSoftClip": read.trailingSoftClip, "words": read.flagSummary,
         "sequenced": read.sequenced, "reverse": read.isReverse,
         "supplementary": read.supplementaryAlignments.map { ["contig": $0.contig, "position": $0.position, "strand": $0.strand, "cigar": $0.cigar, "mapq": $0.mappingQuality] as [String: Any] },
         "alternatives": read.alternativeAlignments.map { ["contig": $0.contig, "position": $0.position, "strand": $0.isReverse ? "-" : "+", "cigar": $0.cigar, "nm": $0.editDistance] as [String: Any] }]
    }

    /// Each base of a read, in stored order, as the quality strip draws it: `=` aligned and as the reference, `X`
    /// aligned and not, `M` aligned with no reference to say, `S` soft clipped, `I` inserted.
    private func baseKinds(_ read: ReadDetail, reference: WebReferenceBlocks?) -> String {
        let places = read.basePlaces, sequence = Array(read.sequence.utf8)
        let aligned = places.compactMap { if case .aligned(let position) = $0 { position } else { nil } }
        let from = aligned.min() ?? 0, to = (aligned.max() ?? 0) + 1
        let bases = aligned.isEmpty ? nil : reference?.bases(contig: read.contig, start: from, end: to)
        return String(places.enumerated().map { offset, place -> Character in
            switch place {
            case .clipped: return "S"
            case .inserted: return "I"
            case .aligned(let position):
                guard let bases, position - from < bases.count, offset < sequence.count else { return "M" }
                return (sequence[offset] | 0x20) == (bases[position - from] | 0x20) ? "=" : "X"
            }
        })
    }

    /// The browser sends the menus' titles, where a session file keeps the
    /// choices' names in the code.
    private func rules(_ input: [String: Any]) throws -> ReadRules {
        guard var value = input["rules"] as? [String: Any] else { return ReadRules() }
        if let title = value["sortKey"] as? String, let key = ReadRules.SortKey(rawValue: title) { value["sortKey"] = key.caseName }
        if let title = value["groupBy"] as? String, let key = ReadRules.GroupKey(rawValue: title) { value["groupBy"] = key.caseName }
        return try JSONDecoder().decode(ReadRules.self, from: JSONSerialization.data(withJSONObject: value))
    }

    /// What the reads' bases are drawn as, or nil for Bases off, which loads none.
    private func baseMarks(_ input: [String: Any]) -> WebWindowEncoder.Bases? {
        switch input["bases"] as? String ?? "mismatch" {
        case "none": return nil
        case let mode:
            return WebWindowEncoder.Bases(all: mode == "all",
                                          clips: WebWindowEncoder.Bases.Clips(rawValue: input["clipBases"] as? String ?? "") ?? .mismatches,
                                          insertions: input["insertedBases"] as? Bool ?? false)
        }
    }

    private func dispatch(_ input: [String: Any]) throws -> Reply {
        switch try required(input, "method") {
        case "capabilities":
            let locked = WebReferences.locked
            return .json(["protocol": 2, "engine": "GBCore", "coordinates": "zero-based half-open",
                          "threads": NativeThreads.interactive,
                          "reference": ["path": locked.path, "index": locked.index as Any? ?? NSNull()] as [String: Any],
                          "methods": ["open", "close", "locus", "unmapped-mates", "coverage-view", "structural-variants", "fusions", "fusion-support", "counts", "read-names", "gene", "gene-suggestions", "gene-card", "window", "read", "mate", "trace", "nameindex", "coverage", "reference",
                                      "track", "close-track", "table", "feature-row", "genes", "align", "build-index", "tars", "slice", "export", "export-preview", "export-tags",
                                      "realign", "realign-read", "tag-rules", "realign-references", "exon-depths", "names", "name-indexes", "delete-name-indexes", "configure", "reveal",
                                      "load-genome", "multimap", "homology", "aggregate", "credentials", "in-view", "pick-index",
                                      "aligner-indexes", "delete-aligner-index", "view-picks", "unaligned"],
                          "customGenomes": WebReferences.allowsGenomes, "hosted": WebHosting.isHosted,
                          "aligners": Realigner.Tool.allCases.map { ["name": $0.rawValue, "available": Realigner.resolveExecutable($0.executableName) != nil] },
                          "executables": Self.executables])
        case "configure":
            // The web page's own Settings: a resource root, an Ensembl folder and driver panel, and executables chosen
            // by path, in place of what desktop REX's settings.json says. Genes are read again under them. On a shared
            // server these are the server's, set when it starts the engine.
            if WebHosting.isHosted { return .json(["executables": Self.executables]) }
            WebResources.configure(resourceRoot: optional(input, "resourceRoot"), ensembl: optional(input, "ensemblDirectory"),
                                   driverPanel: optional(input, "driverPanel"))
            let chosen = (input["executables"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? String).flatMap { $0.isEmpty ? nil : NSString(string: $0).expandingTildeInPath } }
            Realigner.chosenExecutables.withLock { $0 = chosen }
            // Where an index REX builds goes, also looked in for a reference's index under its file name, REX's own
            // until one is chosen; and the indexes picked by their files, looked in before any folder.
            if let folder = input["alignerIndexFolder"] as? String {
                RealignmentIndexStore.chosenFolder.withLock { $0 = folder.isEmpty ? "" : NSString(string: folder).expandingTildeInPath }
            }
            if let picked = input["pickedIndexes"] as? [[String: Any]] {
                let indexes = picked.compactMap { entry -> RealignmentIndexStore.PickedIndex? in
                    guard let prefix = entry["prefix"] as? String, let tool = (entry["tool"] as? String).flatMap(Realigner.Tool.init(rawValue:)) else { return nil }
                    return RealignmentIndexStore.PickedIndex(prefix: NSString(string: prefix).expandingTildeInPath, tool: tool)
                }
                RealignmentIndexStore.picked.withLock { $0 = indexes }
            }
            geneSets = [:]
            return .json(["executables": Self.executables])
        case "open":
            progress.step(BamReader.isRemote(try required(input, "path")) ? "Fetching the header and the index over the network"
                                                                        : "Reading the header and the index")
            return .json(try withReader(input) { reader -> [String: Any] in
                let contigs = self.contigs(of: reader)
                let reference = self.reference(for: reader)
                let first: [String: Any]?
                if let text = optional(input, "at") {
                    guard let found = parse(text, contigs, input) else { throw Problem("\(text) is not a region in this BAM") }
                    first = found
                } else {
                    first = CoverageSurvey.firstRead(reader: reader).map { ["contig": $0.contig, "start": max(0, $0.position - 200), "end": $0.position + 800] }
                }
                // Whether a read can be found anywhere in it by name, and how large it is, for Settings' offer to index it.
                let path = try required(input, "path"), local = !BamReader.isRemote(path)
                let size = local ? (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value : nil
                // Why its reads show without bases: the reference could not be read, or it is another genome build's.
                let build = GenomeBuild.infer(contigs: contigs)?.rawValue, problem = reference == nil ? referenceProblem : nil
                let mismatch = reference == nil && problem == nil ? self.referenceMismatch(build: build, contigs: contigs) : nil
                return ["nameIndex": local ? (self.nameIndex(path) != nil ? "ready" : "none") : "remote", "bytes": size as Any? ?? NSNull(),
                        "reference": reference?.path as Any? ?? NSNull(), "referenceIndex": reference?.indexPath as Any? ?? NSNull(),
                        "referenceProblem": problem as Any? ?? NSNull(), "referenceMismatch": mismatch as Any? ?? NSNull(),
                        "build": GenomeBuild.infer(contigs: contigs)?.rawValue as Any? ?? NSNull(), "isCram": reader.isCram,
                        "contigs": contigs.map { ["name": $0.name, "length": $0.length] as [String: Any] },
                        "first": first as Any? ?? NSNull(), "header": reader.headerText,
                        // The project a requester-pays bucket's reads are billed to, for the Log.
                        "billedTo": RequesterPays.project(for: path) as Any? ?? NSNull()]
            })
        case "locus":
            // Parsed as desktop REX's locus box parses, against this BAM's contigs.
            return .json(try withReader(input) { reader in parse(try required(input, "text"), contigs(of: reader), input) as Any? ?? NSNull() })
        case "close":
            let path = try required(input, "path")
            // Its readers stay while another tab has it open, as the server says when a tab goes.
            if input["openElsewhere"] as? Bool != true {
                ReaderPool.shared.evict(path: path)
                readerReferences[path] = nil
                withoutReference.remove(path)
            }
            let prefix = (input["sourceID"] as? String ?? path) + ":"
            for key in views where key.hasPrefix(prefix) { forget(view: key) }
            views.removeAll { $0.hasPrefix(prefix) }
            return .json(["closed": true])
        case "window":
            return .binary(try window(input))
        case "read":
            return .json(try withReader(input) { reader in
                let read = try detail(input, reader: reader)
                var json = readJSON(read)
                json["kinds"] = baseKinds(read, reference: self.reference(for: reader))
                return json
            })
        case "mate":
            return .json(try withReader(input) { reader in
                let result = try reader.mate(of: detail(input, reader: reader))
                return ["read": result.mate.map(readJSON) as Any? ?? NSNull(), "stoppedShort": result.stoppedShort]
            })
        case "trace":
            return .json(try withReader(input) { reader in
                let path = try required(input, "path"), name = try required(input, "name")
                let sidecar = BamReader.isRemote(path) ? nil : NameIndexStore.existing(forBam: path)
                let index = sidecar.flatMap { try? NameIndexReader(path: $0) }.flatMap { $0.isCurrent(forBam: path) ? $0 : nil }
                let key = (input["sourceID"] as? String ?? path) + ":" + (input["pane"] as? String ?? "main")
                let part = try ReadTracer.part(of: name, in: UUID(), reader: reader, index: index, window: windows[key])
                var trace = ReadTracer.trace(name: name, parts: [part]), hidden = 0
                // Read in full from the name index, it holds what the view's filters leave out, so the Trace panel
                // applies them as a fetch does.
                if input["rules"] != nil { (trace, hidden) = trace.following(try rules(input).filter) }
                return ["partial": trace.partialSources.map(\.uuidString), "hidden": hidden, "hash": Self.hex(NameHash.of(name)), "entries": trace.entries.map { entry in
                    ["contig": entry.contig, "start": entry.position, "end": entry.endPosition,
                     "mapq": entry.mappingQuality, "cigar": entry.cigar, "kind": entry.kind.rawValue, "pairEnd": entry.pairEnd] as [String: Any]
                }]
            })
        case "unaligned":
            // Whether a read a BAM's name index has not got is in it unaligned, as the index holds aligned records alone.
            // Looked for among the records with no place, by the background engine, as those can be millions.
            return .json(try withReader(input) { try $0.holdsUnplaced(readNamed: try required(input, "name")) })
        case "load-genome":
            // Desktop REX's Load Genome: a FASTA with its .fai beside it in place of the locked reference, only when
            // the server was started allowing it.
            guard WebReferences.allowsGenomes else { throw Problem("This server keeps to its reference and HMF's GRCh37 and GRCh38. Start it with --custom-genomes to load another") }
            // A FASTA on this disk with its .fai beside it, or one by URL, as Load Genome from URL takes it: a gs:// FASTA
            // with its .fai beside it, or a signed URL with its .fai's own. Its bases are read a view at a time.
            let asked = try required(input, "reference"), remote = BamReader.isRemote(asked)
            let path = remote ? asked : NSString(string: asked).expandingTildeInPath, index = optional(input, "referenceIndex")
            guard remote || FileManager.default.fileExists(atPath: path + ".fai") else { throw Problem("Choose a reference FASTA. A .fai must sit beside it") }
            progress.step("\(NSString(string: String(path.prefix { $0 != "?" })).lastPathComponent): reading its .fai, the length of each contig")
            let blocks = try WebReferenceBlocks(path: path, indexPath: index)
            WebReferences.load(path, index: index)
            lockedReference = blocks
            referenceProblem = nil
            readerReferences = [:]
            withoutReference = []
            windows = [:]
            coverageExtras = [:]
            return .json(["reference": path, "contigs": blocks.contigs.count,
                          "build": GenomeBuild.infer(contigs: blocks.contigs)?.rawValue as Any? ?? NSNull()])
        case "multimap":
            return .json(try multimap(input))
        case "homology":
            // Microhomology at each junction the read's supplementary alignments say it crosses, as desktop REX's
            // Homology measures it.
            return .json(try withReader(input) { reader -> [String: Any] in
                let read = try detail(input, reader: reader)
                guard let reference = self.reference(for: reader) else { throw Problem("No reference for this genome build") }
                let junctions = Homology.junctions(from: read)
                let window = min(200, max(10, number(input, "window", 40)))
                let results = junctions.compactMap { junction in
                    Homology.analyse(bases: { reference.bases(contig: $0, start: $1, end: $2) },
                                     leftContig: junction.leftContig, leftEnd: junction.leftEnd, leftIsReverse: junction.leftIsReverse,
                                     rightContig: junction.rightContig, rightStart: junction.rightStart,
                                     rightIsReverse: junction.rightIsReverse, window: window)
                }
                return ["junctions": junctions.count, "results": zip(junctions, results).map { junction, result -> [String: Any] in
                    ["leftContig": junction.leftContig, "leftEnd": junction.leftEnd, "rightContig": junction.rightContig, "rightStart": junction.rightStart,
                     "length": result.homologyLength, "sequence": result.homologySequence, "summary": result.summary,
                     "leftContext": result.leftContext, "rightContext": result.rightContext,
                     "leftOffset": result.leftHomologyOffset, "rightOffset": result.rightHomologyOffset]
                }]
            })
        case "aggregate":
            // Desktop REX's Aggregate: what the reads selected, or in view, have in common.
            let path = try required(input, "path")
            let aggregate = try Aggregator.summarise(sourcePath: path, indexPath: optional(input, "index"), referenceFasta: cramReference(path),
                                                     index: nameIndex(path), selection: try exportSelection(input))
            let numeric = { (stats: ReadAggregate.Numeric?) -> Any in stats.map { $0.summary } ?? NSNull() }
            return .json(["reads": aggregate.readCount, "alignments": aggregate.alignmentCount, "primary": aggregate.primaryCount,
                          "secondary": aggregate.secondaryCount, "supplementary": aggregate.supplementaryCount,
                          "duplicates": aggregate.duplicateCount, "forward": aggregate.forwardCount, "reverse": aggregate.reverseCount,
                          "mappingQuality": numeric(aggregate.mappingQuality), "insertSize": numeric(aggregate.insertSize),
                          "softClipped": numeric(aggregate.softClipped), "multiMapped": aggregate.multiMappedReads,
                          "mostPerRead": aggregate.maximumAlignmentsPerRead,
                          "contigs": aggregate.contigs.prefix(8).map { [$0.contig, $0.count] as [Any] },
                          "numericTags": aggregate.numericTags.map { [$0.tag, $0.stats.summary] },
                          "textTags": aggregate.categoricalTags.map { [$0.name, $0.topSummary] }])
        case "nameindex":
            let path = try required(input, "path")
            guard !BamReader.isRemote(path) else { throw Problem("Read-name indexes are only built for local BAMs") }
            let stats = try NameIndexBuilder(bamPath: path, outputPath: NameIndexStore.path(forBam: path), threads: 4).build { _ in }
            return .json(["records": stats.recordCount, "seconds": stats.elapsedSeconds])
        case "coverage":
            // The Coverage panel's chart: mapped reads per chromosome from the index alone, every other contig as
            // Other, and the reads that did not align.
            return .json(try withReader(input) { reader -> [String: Any] in
                let contigs = try CoverageSurvey.perContig(reader: reader)
                let bars = CoverageSurvey.chromosomeBars(contigs, unplaced: (try? CoverageSurvey.unplaced(reader: reader)) ?? 0)
                return ["bars": bars.map { bar -> [String: Any] in
                    ["name": bar.name, "kind": bar.kind == .chromosome ? "chromosome" : bar.kind == .other ? "other" : "unmapped",
                     "reads": bar.reads, "length": bar.length, "contigs": bar.contigs]
                }]
            })
        case "reference":
            let path = try required(input, "reference")
            let indexPath = optional(input, "referenceIndex")
            let key = path + "\n" + (indexPath ?? "")
            if references[key] == nil { references[key] = try ReferenceSequence(path: path, indexPath: indexPath) }
            let sequence = references[key]!
            if input["contig"] == nil { return .json(sequence.contigs.map { ["name": $0.name, "length": $0.length] as [String: Any] }) }
            let region = try locus(input)
            let contig = ContigNames.spellings(of: region.contig).first { sequence.length(of: $0) != nil } ?? region.contig
            return .json(["bases": sequence.bases(contig: contig, start: region.start, end: region.end).map { String(decoding: $0, as: UTF8.self) } ?? ""])
        case "track":
            let path = try required(input, "path"), region = try locus(input)
            if Self.isVariantFile(path) {
                let track = try variantTrack(path)
                return .json(track.variants(in: region).map { Self.json($0, event: $0.structural.flatMap { events[path]?[$0] }) })
            }
            return .json(try featureTrack(path, input["layout"] as? [String: Any]).features(in: region).map {
                ["start": $0.start, "end": $0.end, "label": $0.label, "row": $0.id, "point": $0.isPoint] as [String: Any]
            })
        case "close-track":
            let path = try required(input, "path")
            variants[path] = nil
            events[path] = nil
            tables[path] = nil
            for key in features.keys where key.hasPrefix(path + "\n") { features[key] = nil }
            return .json(["closed": true])
        case "table":
            // A table staged for its column picker: its columns, its first rows, and the layout its headings suggest.
            let table = try featureTable(try required(input, "path"))
            return .json(["name": table.name, "columns": table.columns, "rows": table.rows.count, "preview": Array(table.rows.prefix(3)),
                          "guess": FeatureLayout.guess(for: table).map(Self.json) as Any? ?? NSNull()])
        case "feature-row":
            // A feature's whole row, column by column, for its card.
            let table = try featureTable(try required(input, "path")), row = number(input, "row", -1)
            guard table.rows.indices.contains(row) else { return .json([Any]()) }
            let fields = table.rows[row]
            return .json(table.columns.enumerated().map { [$0.element, fields.indices.contains($0.offset) ? fields[$0.offset] : ""] })
        case "genes":
            let set = try genes(input), view = try span(input)
            return .json(set.inView(view, vdj: input["vdj"] as? Bool ?? false, reference: referenceFor(build: set.build)))
        case "gene":
            let set = try genes(input), name = try required(input, "name")
            guard let gene = set.gene(named: name) else {
                let near = set.catalog.nearestNames(to: name)
                throw Problem("No gene \(name)" + (near.isEmpty ? "" : "; did you mean \(near.joined(separator: ", "))?"))
            }
            return .json(WebGenes.json(gene))
        case "counts":
            // What the reads say at one base of the view's window: each base called, a deletion over it and an
            // insertion after it, forward and reverse apart, with the reference's base.
            let key = (input["sourceID"] as? String ?? input["path"] as? String ?? "") + ":" + (input["pane"] as? String ?? "main")
            let position = number(input, "position")
            guard let window = windows[key], let counts = window.baseCounts(at: position) else { return .json(NSNull()) }
            let reference = (input["path"] as? String).flatMap { readerReferences[$0] }?
                .bases(contig: window.locus.contig, start: position, end: position + 1)?.first
            return .json(["forward": counts.forward, "reverse": counts.reverse,
                          "reference": reference.map { String(UnicodeScalar($0 & 0xDF)) } as Any? ?? NSNull()])
        case "in-view":
            // The reads a view's window holds over the view, as desktop REX counts them for Shade by's strip: how many
            // take each MAPQ, their unmapped mates left out; and every read over it, held or left out, by the kinds the
            // Filter panel names, for what it says beside each choice.
            let key = (input["sourceID"] as? String ?? input["path"] as? String ?? "") + ":" + (input["pane"] as? String ?? "main")
            let view = try span(input)
            guard let window = windows[key], window.locus.contig == view.contig else { return .json(NSNull()) }
            var mapq = [Int](repeating: 0, count: 256)
            for i in 0..<window.count where !window.isUnmapped(i) && Int(window.start[i]) < view.end && Int(window.end[i]) > view.start {
                mapq[Int(window.mapq[i])] += 1
            }
            let counts = window.filterCounts(over: view.start..<view.end)
            return .json(["mapq": mapq, "counts": ["total": counts.total, "shown": counts.shown, "duplicates": counts.duplicates,
                                                  "secondary": counts.secondary, "supplementary": counts.supplementary,
                                                  "unmappedMates": counts.unmappedMates, "clipped": counts.clipped,
                                                  "mappingQualities": counts.mappingQualities] as [String: Any]])
        case "unmapped-mates":
            // The unmapped mates of up to 2,000 reads in view, as Unmapped Mates collects them without a selection.
            let key = (input["sourceID"] as? String ?? input["path"] as? String ?? "") + ":" + (input["pane"] as? String ?? "main")
            guard let window = windows[key] else { return .json([Any]()) }
            let view = try span(input)
            let records = Array(window.recordsWithUnmappedMates(overlapping: view).prefix(2_000))
            return .json(try withReader(input) { reader -> [[String: Any]] in
                var found: [[String: Any]] = []
                for record in records {
                    guard let read = try reader.detail(contig: view.contig, position: Int(record.position), nameHash: record.nameHash, flag: record.flag),
                          let mate = try reader.mate(of: read).mate else { continue }
                    found.append(readJSON(mate))
                }
                return found
            })
        case "coverage-view":
            // The Coverage panel's view: depth over the view as the track counts it, each exon's of the gene asked
            // about, and the spliced reads' junctions over a depth profile for the sashimi plot.
            let key = (input["sourceID"] as? String ?? input["path"] as? String ?? "") + ":" + (input["pane"] as? String ?? "main")
            guard let window = windows[key] else { return .json(NSNull()) }
            let view = try span(input)
            let thresholds = (input["thresholds"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }.filter { $0 > 0 }
            let depths = thresholds.isEmpty ? [1, 10, 20, 30] : thresholds
            let depthJSON = { (found: CoverageSurvey.Depth?) -> Any in
                found.map { ["bases": $0.bases, "mean": $0.mean, "median": $0.median,
                             "atLeast": $0.atLeast.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }] as [String: Any] } as Any? ?? NSNull()
            }
            let depth = window.depth(over: view, thresholds: depths)
            // One gene's whole span in view, introns and all, from the reads already read, as the Coverage panel's gene card.
            let gene = (input["gene"] as? [Any]).flatMap { ends -> Locus? in
                guard ends.count == 2, let start = (ends[0] as? NSNumber)?.intValue, let end = (ends[1] as? NSNumber)?.intValue, end > start else { return nil }
                return Locus(contig: view.contig, start: start, end: end)
            }
            let share = max(1, number(input, "exonDepth", 20))
            let exons = (input["exons"] as? [[Any]] ?? []).compactMap { exon -> [String: Any]? in
                guard exon.count >= 2, let start = (exon[0] as? NSNumber)?.intValue, let end = (exon[1] as? NSNumber)?.intValue else { return nil }
                let found = window.depth(over: Locus(contig: view.contig, start: start - 1, end: end), thresholds: [share])
                return ["start": start, "end": end, "mean": found?.mean ?? 0, "atLeast": found?.atLeast[share] ?? 0, "bases": found?.bases ?? 0,
                        "held": window.locus.start <= start - 1 && end <= window.locus.end]
            }
            return .json(["depth": depthJSON(depth), "gene": gene.map { depthJSON(window.depth(over: $0, thresholds: depths)) } ?? NSNull(),
                          "exons": exons,
                          "junctions": window.junctions(over: view).map { [$0.start, $0.end, $0.forward, $0.reverse] },
                          "profile": window.depth(over: view, columns: max(1, min(2_000, number(input, "columns", 600))))])
        case "structural-variants":
            // An SV caller's VCF, its ends joined into events, as the SV panel lists them; any other VCF counted, for
            // the panel's list of files.
            let track = try variantTrack(try required(input, "path"))
            let count = track.structuralVariants.isEmpty
                ? track.contigs.reduce(0) { $0 + track.variants(in: Locus(contig: $1.name, start: 0, end: max(1, $1.length))).count }
                : track.structuralVariants.count
            return .json(["structural": !track.structuralVariants.isEmpty, "count": count,
                          "variants": track.structuralVariants.enumerated().map { Self.json($0.element, key: $0.offset) },
                          "damagedAfter": track.damagedAfter as Any? ?? NSNull(),
                          "first": track.first.map { ["contig": $0.contig, "start": $0.start, "end": $0.end] } as Any? ?? NSNull()])
        case "fusion-support":
            // The fragments with a read at each breakend, as the desktop finds them once both halves hold the reads
            // around theirs: the names the left half's window shares with the right's.
            let source = input["sourceID"] as? String ?? input["path"] as? String ?? ""
            guard let left = windows[source + ":main"], let right = windows[source + ":compare"] else { return .json(NSNull()) }
            let up = try required(input, "upContig"), down = try required(input, "downContig")
            let holds = { (window: AlignmentWindow, contig: String, edge: Int) in
                window.locus.contig == contig && window.locus.start <= edge && edge < window.locus.end
            }
            guard holds(left, up, number(input, "upEdge")), holds(right, down, number(input, "downEdge")) else { return .json(NSNull()) }
            let shared = Set(left.nameHash).intersection(right.nameHash)
            return .json(["count": shared.count, "hashes": shared.map(Self.hex)])
        case "fusions":
            // Isofox's fusions, as the Fusions panel lists them.
            return .json(try IsofoxFusion.load(try required(input, "path")).map(Self.json))
        case "read-names":
            // Names of reads the view's window holds that start with what was typed, as the desktop suggests them.
            let key = (input["sourceID"] as? String ?? input["path"] as? String ?? "") + ":" + (input["pane"] as? String ?? "main")
            guard let window = windows[key] else { return .json([String]()) }
            let wanted = try required(input, "prefix").uppercased(), shown = Set(window.nameHash)
            return .json(try withReader(input) { reader in
                try reader.readNames(in: window.locus.regionString, limit: 8) { $0.uppercased().hasPrefix(wanted) && shown.contains(NameHash.of($0)) }
            })
        case "gene-suggestions":
            return .json(try genes(input).suggestions(try required(input, "prefix")))
        case "gene-card":
            let set = try genes(input), contig = try required(input, "contig")
            // The calls the reads in the half's window make, below Settings' low quality left out, for the codons they carry.
            let key = (input["sourceID"] as? String ?? "") + ":" + (input["pane"] as? String ?? "main")
            let alleles = windows[key].flatMap { window -> AlleleCounts? in
                guard window.loadsSequence, ContigNames.spellings(of: contig).contains(window.locus.contig) || window.locus.contig == contig else { return nil }
                return window.withAlleles(minimumQuality: min(60, max(1, number(input, "lowQuality", 20)))).alleles
            }
            return .json(set.card(geneID: try required(input, "gene"), transcriptName: optional(input, "transcript"),
                                  position: number(input, "position"), reference: referenceFor(build: set.build),
                                  contig: contig, alleles: alleles))
        case "build-index":
            let tool = try selectedTool(input)
            return .json(["reference": try RealignmentIndexStore.build(reference: required(input, "reference"), tool: tool)])
        case "align":
            let tool = try selectedTool(input), path = try required(input, "reference")
            let sequence = try required(input, "sequence").uppercased().filter { !$0.isWhitespace }
            guard sequence.allSatisfy("ACGTN".contains) else { throw Problem("Use only A, C, G, T and N") }
            var library = ReferenceLibrary()
            let target = RealignmentTarget(path: path, tool: tool)
            if let problem = target.problem { throw Problem(problem) }
            library.targets = [target]
            let query = BatchRealigner.Query(readName: input["name"] as? String ?? "Entered sequence", nameHash: 1,
                                            source: .fullRead, sequence: sequence, originContig: "", originPosition: 0)
            let run = try BatchRealigner.run(queries: [query], library: library, tool: tool,
                                            extraArguments: input["arguments"] as? String ?? "") { _ in }
            let failures: [String] = run.failures.map { "\($0.reference): \($0.reason)" }
            let hits: [[String: Any]] = run.outcomes.map {
                ["contig": $0.contig, "start": $0.position - 1, "mapq": $0.mappingQuality, "cigar": $0.cigar,
                 "reverse": $0.isReverse, "nm": $0.editDistance as Any? ?? NSNull()] as [String: Any]
            }
            return .json(["failures": failures, "hits": hits] as [String: Any])
        case "tars":
            // BWA alone, as DNA is aligned, takes a picked index of the BAM's build first, bwa-mem2's before bwa's, then a
            // genome found with one; BWA + TARS a genome of the build with transcripts and its contig sidecar.
            let route = input["route"] as? String ?? "bwa", given = optional(input, "reference").map { NSString(string: $0).expandingTildeInPath }
            let references = (given.map { [$0] } ?? []) + (input["references"] as? [String] ?? []).map { NSString(string: $0).expandingTildeInPath }
            let build = (input["build"] as? NSNumber).flatMap { GenomeBuild(rawValue: $0.intValue) }
            progress.step(route == "bwa" ? "Finding a genome of the BAM's build and its index"
                                         : "Finding the genome with transcripts, its index and its contig sidecar")
            let tools = route == "bwa" ? try TarsRun.genomeTools(references: references, build: build)
                : try TarsRun.tools(references: references, sidecars: input["sidecars"] as? [String] ?? [], build: build,
                                    jar: optional(input, "jar") ?? ProcessInfo.processInfo.environment["REX_TARS_JAR"])
            let read = TarsRun.Read(name: input["name"] as? String ?? "Entered sequence", bases: try required(input, "sequence"), isReverse: false, isFirst: true)
            let result = try TarsRun.run(read, mate: nil, tools: tools, sources: references, progress: progress)
            // Which reference, aligner, index and sidecar the run used, and where the index was, as the desktop's dialog says.
            return .json(["report": result.report(readName: read.name, from: input["zeroBased"] as? Bool == true ? .zero : .one), "aligner": result.aligner.rawValue,
                          "reference": result.reference as Any? ?? NSNull(), "sidecar": result.sidecar as Any? ?? NSNull(),
                          "index": result.index.map { ["prefix": $0.prefix, "place": $0.place.rawValue] } as Any? ?? NSNull()])
        case "pick-index":
            // An aligner index picked by any of its files, or by the FASTA it sits beside, whatever that is called.
            let file = NSString(string: try required(input, "file")).expandingTildeInPath
            guard let index = RealignmentIndexStore.PickedIndex.from(file: file) else {
                throw Problem("No whole bwa-mem2 or bwa index there: pick one of its files, or the FASTA it sits beside")
            }
            return .json(["prefix": index.prefix, "tool": index.tool.rawValue, "name": index.name, "build": index.build?.rawValue as Any? ?? NSNull()])
        case "aligner-indexes":
            return .json(Self.alignerIndexes(reference: optional(input, "reference"), references: input["references"] as? [String] ?? []))
        case "delete-aligner-index":
            // An index REX built, by its folder's name, and nothing else: the FASTA and .fai it links to stay as they are.
            let name = try required(input, "built")
            guard let index = RealignmentIndexStore.builtIndexes().first(where: { $0.folder.lastPathComponent == name }) else {
                throw Problem("That index is not there any more")
            }
            try RealignmentIndexStore.delete(index)
            return .json(["deleted": true])
        case "slice", "export":
            return .json(try export(input))
        case "cover":
            // Which of the words drawn on a screenshot could name a sample, as the Mac app finds them in its own: a file
            // open, a read group, and whatever looks like a sample ID, an address or a path.
            let bams = input["bams"] as? [[String: Any]] ?? []
            let names = try ((input["paths"] as? [String] ?? []) + bams.compactMap { $0["path"] as? String }).flatMap(Redaction.names(ofSource:))
                + bams.flatMap { bam in try withReader(bam) { Redaction.readGroupValues(inHeader: $0.headerText) } }
            return .json((input["texts"] as? [String] ?? []).map { !Redaction.ranges(in: $0, names: names).isEmpty })
        case "tag-rules":
            // What is wrong with each colour rule's expressions, for the editor to say, the colour a written colour
            // stands for, for its swatch, and what expressions can name.
            let rules = (input["rules"] as? [Any] ?? []).map { rule -> ReadRules.TagRule? in
                guard let data = try? JSONSerialization.data(withJSONObject: rule) else { return nil }
                return try? JSONDecoder().decode(ReadRules.TagRule.self, from: data)
            }
            let problems = rules.map { rule -> Any in rule.map { $0.expressionProblem as Any? ?? NSNull() } ?? "This rule cannot be read" }
            let swatches = rules.map { rule -> Any in
                guard let colour = rule?.fixedColour else { return NSNull() }
                return String(format: "#%02x%02x%02x", Int((colour.red * 255).rounded()), Int((colour.green * 255).rounded()), Int((colour.blue * 255).rounded()))
            }
            return .json(["problems": problems, "swatches": swatches, "fields": Array(Expression.fieldNames),
                          "colours": Expression.colourNames])
        case "names":
            // The name of each record picked by hash, place and flag, as the Selection panel lists them, and where its mate
            // aligns, for what takes a read with its mates: null for one not found again.
            let contig = try required(input, "contig")
            let picks = (input["picks"] as? [[Any]] ?? []).prefix(2_000).map(Self.recordKey)
            return .json(try withReader(input) { reader in
                picks.map { pick -> Any in
                    guard let read = pick.flatMap({ try? reader.detail(contig: contig, record: $0) }) else { return NSNull() }
                    return ["name": read.name, "mate": read.mappedMate.map { [$0.contig, $0.position] as [Any] } as Any? ?? NSNull()]
                }
            })
        case "export-preview":
            // What Export would run, as the samtools line that writes the same reads, or why there is none, with what to
            // know of it, and the table's header, without writing anything.
            var reply: [String: Any] = ["header": Exporter.header(columns: exportColumns(input), tags: input["tags"] as? [String] ?? [])]
            (reply["samtools"], reply["notes"]) = try samtools(input)
            return .json(reply)
        case "export-tags":
            let path = try required(input, "path")
            return .json(try Exporter.availableTags(sourcePath: path, indexPath: optional(input, "index"), referenceFasta: cramReference(path),
                                                    index: nameIndex(path), selection: try exportSelection(input)))
        case "realign":
            return .json(try realign(input))
        case "view-picks":
            return .json(try viewPicks(input))
        case "realign-read":
            // The Read pane's Realign: one read, or a piece of it, asked of an aligner against one reference, every hit
            // it reports with what a BLAT-style table shows of each. With bwa or bwa-mem2, as desktop REX's card: its Min
            // score is -T, 20 unless changed, with -k set to seed a match that short, so a short soft clip is placed where
            // bwa's own 30 leaves it unplaced; and Use mate aligns the whole read with its mate as a pair, -p with -I from
            // the proper pairs in view, as one pair tells bwa nothing of the library's insert size.
            let tool = try selectedTool(input), reference = NSString(string: try required(input, "reference")).expandingTildeInPath
            let source = Realigner.SequenceSource(rawValue: input["piece"] as? String ?? "") ?? .fullRead
            var reporting = (input["reporting"] as? [String: Any]).flatMap {
                try? JSONDecoder().decode(Realigner.Reporting.self, from: JSONSerialization.data(withJSONObject: $0))
            } ?? .defaults
            var arguments = input["arguments"] as? String ?? ""
            let bwa = tool != .minimap2
            if bwa, input["minimumScore"] != nil {
                let minimumScore = min(max(number(input, "minimumScore", 20), 10), 200)
                reporting.minimumScore = minimumScore
                // Before the person's own arguments, so a -k of theirs still wins.
                arguments = "-k \(Realigner.seedLength(forShortest: minimumScore)) " + arguments
            }
            let withMate = bwa && input["withMate"] as? Bool == true
            let (read, mate) = try withReader(input) { reader -> (ReadDetail, ReadDetail?) in
                let read = try detail(input, reader: reader)
                return (read, withMate ? try reader.mate(of: read).mate : nil)
            }
            var mateSequence: String?, insert: (mean: Int, deviation: Int)?
            if withMate {
                guard source == .fullRead else { throw Problem("Use mate aligns the whole read with its mate: choose Full read.") }
                guard let mate, mate.isMate(of: read), !mate.sequence.isEmpty else {
                    throw Problem("The mate's record is not read, so the read cannot be aligned as a pair.")
                }
                let prefix = try (input["sourceID"] as? String ?? required(input, "path")) + ":"
                let window = windows[prefix + (input["pane"] as? String ?? "main")] ?? windows.first { $0.key.hasPrefix(prefix) }?.value
                guard let size = window.flatMap(Self.insertSize(in:)) else {
                    throw Problem("Too few proper pairs in view to tell the library's insert size, which bwa needs to pair one read.")
                }
                mateSequence = mate.sequenced
                insert = size
            }
            let chosen = mateSequence != nil ? read.sequenced : Realigner.sequence(for: source, of: read)
            guard let sequence = chosen, !sequence.isEmpty else { throw Problem("This read has no \(source.rawValue.lowercased()).") }
            let result = try Realigner.run(read: read, sequence: sequence, mateSequence: mateSequence,
                                           configuration: Realigner.Configuration(tool: tool, referencePath: reference,
                                                                                  extraArguments: arguments,
                                                                                  includeMate: mateSequence != nil, insertSize: insert,
                                                                                  reporting: reporting))
            return .json(["command": result.command, "seconds": result.elapsedSeconds, "query": sequence,
                          "hits": result.hits.map { hit -> [String: Any] in
                ["contig": hit.contig, "position": hit.position, "end": hit.endPosition, "mapq": hit.mappingQuality, "cigar": hit.cigar,
                 "reverse": hit.isReverse, "kind": hit.kind, "nm": hit.editDistance as Any? ?? NSNull(), "as": hit.alignmentScore as Any? ?? NSNull(),
                 "matched": hit.matchedBases, "length": hit.queryLength, "leftClip": hit.leftClip, "rightClip": hit.rightClip,
                 "score": hit.pslScore, "match": hit.matchCount, "mismatch": hit.mismatchCount, "ns": hit.ambiguousCount,
                 "queryGaps": hit.queryGapCount, "queryGapBases": hit.queryGapBases, "targetGaps": hit.targetGapCount, "targetGapBases": hit.targetGapBases]
            }])
        case "exon-depths":
            // Each exon of the transcript the gene track draws, measured over the exon itself, in view or not, by the
            // reads the Filter panel shows, as the Coverage panel's exon card measures them. Ensembl's run from 1, ends in.
            let contig = try required(input, "contig"), atLeast = max(1, number(input, "atLeast", 20)), filter = try rules(input).filter
            let exons = (input["exons"] as? [[Any]] ?? []).compactMap { exon -> (rank: Int, start: Int, end: Int)? in
                let values = exon.compactMap { ($0 as? NSNumber)?.intValue }
                return values.count == 3 && values[1] >= 1 && values[2] >= values[1] ? (values[0], values[1], values[2]) : nil
            }
            return .json(try withReader(input) { reader in
                try exons.map { exon -> [String: Any] in
                    let depth = try CoverageSurvey.interval(reader: reader, contig: contig, start: exon.start - 1, end: exon.end,
                                                            filter: filter, atLeast: atLeast)
                    return ["rank": exon.rank, "start": exon.start, "end": exon.end, "mean": depth.meanDepth, "atLeast": depth.fractionAtLeast]
                }
            })
        case "realign-references":
            // The references found under the resource root and beside the locked reference, then those added by hand,
            // each once, with what keeps the chosen aligner from using it.
            let tool = try selectedTool(input)
            var seen = Set<String>()
            let found = WebResources.referenceDirectories().flatMap(ReferenceFiles.fastas(in:)).filter(ReferenceFiles.isIndexed)
            let added = (input["references"] as? [String] ?? []).map { NSString(string: $0).expandingTildeInPath }
            return .json((found.map { ($0, false) } + added.map { ($0, true) }).filter { seen.insert($0.0).inserted }.map { path, added -> [String: Any] in
                let target = RealignmentTarget(path: path, tool: tool)
                let fai = FileManager.default.fileExists(atPath: path + ".fai"), aligner = Realigner.resolveExecutable(tool.executableName) != nil
                return ["path": path, "label": target.label, "added": added, "problem": target.problem(for: tool) as Any? ?? NSNull(),
                        "canBuild": target.exists && fai && aligner,
                        "direct": tool == .minimap2 && RealignmentIndexStore.reference(for: path, tool: tool) == path]
            })
        case "name-indexes":
            let (count, bytes) = NameIndexStore.contents()
            return .json(["count": count, "bytes": bytes, "directory": NameIndexStore.directory.path])
        case "delete-name-indexes":
            // REX's own .rni files in its own folder, and nothing beside any BAM.
            try NameIndexStore.removeAll()
            return .json(["deleted": true])
        case "reveal":
            // Show in Finder, for a file an export wrote.
            let path = NSString(string: try required(input, "path")).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { throw Problem("That file is not there any more") }
            let opener = Process()
            opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            opener.arguments = ["-R", path]
            try opener.run()
            return .json(["shown": true])
        default:
            throw Problem("Unknown engine method")
        }
    }

    /// One page of a window's rows, with the window's coverage and, when the
    /// BAM has it, the reference across the window.
    private func window(_ input: [String: Any]) throws -> Data {
        let region = try locus(input)
        let profile = input["profile"] as? Bool == true ? RequestProfile() : nil
        let activeRules = try rules(input)
        let pairs = input["pairs"] as? Bool ?? false, unmapped = input["unmapped"] as? Bool ?? true
        // Rows are put in order by the read each has at the view's centre, as IGV sorts.
        let line = (input["sortAt"] as? NSNumber)?.intValue ?? region.centre
        // Reads searched for are pinned to the top, and kept from downsampling.
        let pinned = Set((input["pinned"] as? [String] ?? []).compactMap { UInt64($0, radix: 16) })
        let bases = baseMarks(input)
        // A sort by base reads clipped bases only while Clips shows them; no other sort goes by Clips.
        let softClipsShown = activeRules.sortKey != .base || input["softClips"] as? Bool ?? true
        // Lines pinned in the view: grouping by junction takes the edge before each.
        let junctions = (input["junctions"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        // An opened SV: how near a junction a clip still counts as at it, and each junction's other end.
        var junction = ReadRules.JunctionContext()
        if let context = input["junction"] as? [String: Any] {
            junction.tolerance = (context["tolerance"] as? NSNumber)?.intValue ?? 3
            for partner in context["partners"] as? [[Any]] ?? [] where partner.count == 3 {
                guard let edge = (partner[0] as? NSNumber)?.intValue, let contig = partner[1] as? String,
                      let position = (partner[2] as? NSNumber)?.intValue else { continue }
                junction.partners[edge] = .init(contig: contig, position: position)
            }
        }
        let key = (input["sourceID"] as? String ?? input["path"] as? String ?? "") + ":" + (input["pane"] as? String ?? "main")
        var names: [String] = []
        let loading = ReferenceLoad()
        var reading: String?, lacksContig = false
        let fetchedAt = Date()
        let window = try withReader(input) { reader -> AlignmentWindow in
            names = reader.referenceNames
            let reference = region.length <= Self.referenceSpanLimit ? self.reference(for: reader) : nil
            // Read alongside the reads: for the streamed reference both wait on the network.
            if let reference {
                reading = reference.path
                lacksContig = reference.contig(for: region.contig) == nil
                loading.start(reference, region)
            }
            let sortReference = activeRules.sortKey == .base
                ? reference?.bases(contig: region.contig, start: line, end: line + 1)?.first : nil
            let stopping = stopping
            return try AlignmentWindow.fetch(reader: reader, locus: region, safetyCeiling: Self.safetyCeiling,
                viewAsPairs: pairs, pinned: pinned, loadSequence: bases != nil, rules: activeRules, sortAt: line,
                sortReference: sortReference, softClipsShown: softClipsShown, includeUnmapped: unmapped, junctions: junctions,
                junction: junction, profile: profile,
                progress: progress, cacheWindow: input["cache"] as? Bool ?? true, prefetch: input["prefetch"] as? Bool ?? true,
                shouldStop: { stopping.isStopped })
        }
        let fetchMs = Date().timeIntervalSince(fetchedAt) * 1000
        keep(window, for: key)
        // Read whole, it is kept for the next ask; stopped, its rows are not laid out for a view no longer wanted.
        if stopping.isStopped { throw CancellationError() }
        // The coverage track's extras, worked out once a window, on other cores while the rows are laid out and
        // written. Calls below Settings' low quality are left out, and the insertion sites go by the cut-off set
        // under Insertions, as desktop REX's do.
        let cutoffs = ExtrasCutoffs(quality: min(60, max(1, number(input, "lowQuality", 20))),
                                    insertionReads: max(1, number(input, "insertionReads", 2)),
                                    insertionPercent: min(100, max(0, number(input, "insertionPercent", 5))),
                                    allelePercent: min(100, max(1, number(input, "allelePercent", 20))),
                                    otherInsertions: input["insertionMarks"] as? Bool ?? false)
        let extras = ExtrasLoad()
        if let kept = coverageExtras[key], kept.serial == window.serial, kept.cutoffs == cutoffs {
            extras.keep(kept.extras)
        } else {
            extras.start { Self.coverageExtras(window, reference: loading.wait(), region: region, cutoffs: cutoffs) }
        }
        // Sorting again, as Sort Again or a line moved asks, starts the rows afresh: `epoch` counts those. So does Clips
        // shown or hidden under a sort by base.
        let signature = try JSONSerialization.data(withJSONObject: ["path": input["path"] ?? "", "rules": input["rules"] ?? [:],
                                                                    "pairs": pairs, "unmapped": unmapped, "epoch": input["epoch"] ?? 0,
                                                                    "softClips": softClipsShown,
                                                                    "junction": input["junction"] ?? [:], "pinned": input["pinned"] ?? []],
                                                   options: [.sortedKeys])
        if layouts[key] == nil { layouts[key] = WebReadLayout() }
        progress.step("Placing \(window.count.formatted()) reads in rows")
        let laidOut = Date()
        let display = layouts[key]!.rows(for: window, pairs: pairs, signature: signature, reset: input["resetLayout"] as? Bool ?? false)
        let rowFrom = max(0, number(input, "rowFrom")), rowTo = rowFrom + min(2000, max(1, number(input, "rows", 200)))
        let layoutMs = Date().timeIntervalSince(laidOut) * 1000
        var indices: [Int] = []
        for i in 0..<window.count where Int(display.values[i]) >= rowFrom && Int(display.values[i]) < rowTo { indices.append(i) }

        // Deepest in each bin, so a narrow peak still shows.
        let bin = max(1, region.length / max(1, number(input, "width", 1200)))
        var depth: [Int32] = []
        depth.reserveCapacity(window.coverage.count / bin + 1)
        for start in stride(from: 0, to: window.coverage.count, by: bin) {
            depth.append(window.coverage[start..<min(start + bin, window.coverage.count)].max() ?? 0)
        }
        if loading.streams, !loading.isDone { progress.step("Fetching the reference's bases for the view over the network") }
        let reference = loading.wait()
        var groupRows = [Int](repeating: Int.max, count: window.groups.count)
        for i in 0..<window.count {
            let group = window.groupOf.indices.contains(i) ? Int(window.groupOf[i]) : -1
            if group >= 0 && group < groupRows.count { groupRows[group] = min(groupRows[group], Int(display.values[i])) }
        }
        var header: [String: Any] = ["version": 1, "locus": ["contig": region.contig, "start": region.start, "end": region.end],
            "count": window.count, "rows": display.count, "rowFrom": rowFrom, "omitted": window.omitted,
            "downsampled": window.hiddenByDownsampling, "coverageBin": bin, "nativeMs": fetchMs, "layoutMs": layoutMs,
            "memoryBytes": window.approximateBytes, "bases": bases == nil ? "none" : bases!.all ? "all" : "mismatch",
            "groups": window.groups.map(\.name),
            "groupRows": groupRows.map { $0 == Int.max ? -1 : $0 }]
        // Bases that did not come are not on their way: the page says why, in desktop REX's words, not that it waits.
        if reference == nil, let reading {
            if !lacksContig { unreadReference = reading }
            header["referenceProblem"] = lacksContig ? "The reference has no contig \(region.contig)"
                : "Could not read the reference's bases. Reload (⌘R) tries again"
        }
        if let profile { header["profile"] = try JSONSerialization.jsonObject(with: profile.speedscopeData()) }
        let encoded = try WebWindowEncoder.encode(window: window, indices: indices, rows: indices.map { display.values[$0] },
                                                  header: header, coverage: depth, reference: reference, referenceStart: region.start,
                                                  bases: bases, chromosomes: names.map { ContigNames.chromosome($0).map { UInt8($0) } ?? 255 },
                                                  extras: { extras.wait() })
        // Worked out without the bases, they are worked out again once the bases come.
        coverageExtras[key] = unreadReference == nil ? (window.serial, cutoffs, extras.wait()) : nil
        return encoded
    }

    /// A QUAL as the page sorts by it and as it is written: null where the record gives none, and one past any number,
    /// which JSON has no way to write, as the largest.
    private static func quality(_ quality: Double?) -> (number: Any, text: Any) {
        guard let quality else { return (NSNull(), NSNull()) }
        let largest = Double.greatestFiniteMagnitude
        return (min(max(quality, -largest), largest), Variant.whole(quality))
    }

    static func json(_ variant: StructuralVariant, key: Int) -> [String: Any] {
        let end: (StructuralVariant.Breakend) -> [String: Any] = { ["contig": $0.contig, "position": $0.position, "orientation": $0.orientation, "edge": $0.edge] }
        let quality = quality(variant.quality)
        return ["key": key, "id": variant.id, "kind": variant.kind.rawValue, "start": end(variant.start), "end": variant.end.map(end) as Any? ?? NSNull(),
                "quality": quality.number, "qualityText": quality.text, "filter": variant.filter, "homology": variant.homology, "inserted": variant.inserted,
                "support": variant.support as Any? ?? NSNull(), "length": variant.length as Any? ?? NSNull(), "label": variant.label(from: .one),
                "fields": variant.fields.map { [$0.key, $0.value] }]
    }

    static func json(_ fusion: IsofoxFusion) -> [String: Any] {
        let end: (IsofoxFusion.Breakend) -> [String: Any] = {
            ["gene": $0.gene, "chromosome": $0.chromosome, "position": $0.position, "orientation": $0.orientation, "edge": $0.edge,
             "junctionType": $0.junctionType, "coverage": $0.coverage, "maxAnchor": $0.maxAnchor]
        }
        return ["id": fusion.id, "up": end(fusion.up), "down": end(fusion.down), "split": fusion.split, "realigned": fusion.realigned,
                "discordant": fusion.discordant, "total": fusion.total, "filter": fusion.filter, "knownType": fusion.knownType,
                "svType": fusion.svType, "readId": fusion.readId as Any? ?? NSNull()]
    }

    /// What the coverage track's extras go by: the low quality below which calls are left out, and how many reads, and
    /// what share of the depth, insert at a site for its mark and its column.
    struct ExtrasCutoffs: Equatable {
        var quality: Int
        var insertionReads: Int
        var insertionPercent: Int
        /// The share of a column's call quality another base needs to colour it, 20% as IGV's and as REX starts.
        var allelePercent: Int
        /// Whether the sites where fewer reads insert are listed too, for their faint marks: asked for a view narrow
        /// enough for the marks, and for no other, where a long read's insertion every few bases makes a long list.
        var otherInsertions = false
    }

    /// The coverage track's extras: columns where the cut-off's share of the call quality, a fifth as REX starts, is another
    /// base than the reference's, as IGV and desktop REX split them, each as its position and A, C, G and T counts; insertion sites where as many reads
    /// insert as the cut-off says, 2 and 5% of the depth as REX starts, and when asked every other site, each with its
    /// longest insertion; and stretches downsampling thinned.
    private static func coverageExtras(_ window: AlignmentWindow, reference: [UInt8]?, region: Locus, cutoffs: ExtrasCutoffs) -> [String: Any] {
        let minimumQuality = cutoffs.quality
        var alleles: [Int] = []
        if let reference, window.loadsSequence, let counts = window.withAlleles(minimumQuality: minimumQuality).alleles {
            // Each stretch of the reference looked at on its own core, then joined in order.
            let stretches = max(1, min(8, reference.count / 20_000)), found = Stretches(count: stretches)
            DispatchQueue.concurrentPerform(iterations: stretches) { stretch in
                var mine: [Int] = []
                for offset in (stretch * reference.count / stretches)..<((stretch + 1) * reference.count / stretches) {
                    let base = reference[offset], position = region.start + offset
                    guard (base & 0xDF) != UInt8(ascii: "N"), let share = counts.otherQualityShare(at: position, reference: base), share >= Double(cutoffs.allelePercent) / 100,
                          let calls = counts.counts(at: position) else { continue }
                    mine += [position] + calls
                }
                found.store(mine, at: stretch)
            }
            alleles = Array(found.all.joined().prefix(300_005))
        }
        var recurring: [Int] = [], others: [Int] = []
        let share = Double(cutoffs.insertionPercent) / 100
        for site in window.insertionCounts(in: region) {
            if AlignmentWindow.recurs(reads: site.reads, depth: site.depth, minimumReads: cutoffs.insertionReads, share: share) {
                recurring += [site.position, site.width]
            } else if cutoffs.otherInsertions {
                others += [site.position, site.width]
            }
        }
        var extras: [String: Any] = ["alleles": alleles, "insertions": recurring,
                                     "thinned": window.thinned.flatMap { [$0.start, $0.end, $0.hidden] }]
        if cutoffs.otherInsertions { extras["otherInsertions"] = others }
        return extras
    }

    private func selectedTool(_ input: [String: Any]) throws -> Realigner.Tool {
        guard let tool = Realigner.Tool(rawValue: try required(input, "tool")) else { throw Problem("Unknown aligner") }
        return tool
    }

    /// Every alignment of each read named, in one BAM, as desktop REX's Multimap gathers them: each record its name
    /// index finds, or else the places the page saw it in view, and the bwa alternatives its XA tag lists when asked.
    private func multimap(_ input: [String: Any]) throws -> [[String: Any]] {
        let path = try required(input, "path"), index = nameIndex(path), alternatives = input["alternatives"] as? Bool ?? true
        let reads = (input["reads"] as? [[String: Any]] ?? []).prefix(2_000)
        return try withReader(input) { reader in
            reads.compactMap { read -> [String: Any]? in
                guard let hash = (read["hash"] as? String).flatMap({ UInt64($0, radix: 16) }) ?? (read["name"] as? String).map(NameHash.of) else { return nil }
                var places: [(contig: String, position: Int)] = []
                if let index {
                    for candidate in index.candidates(for: hash) {
                        if let contig = reader.referenceName(candidate.tid) { places.append((contig, Int(candidate.position))) }
                    }
                } else {
                    for place in read["places"] as? [[Any]] ?? [] {
                        if place.count == 2, let contig = place[0] as? String, let position = (place[1] as? NSNumber)?.intValue { places.append((contig, position)) }
                    }
                }
                var name = read["name"] as? String
                var entries: [[String: Any]] = []
                for place in places {
                    guard let detail = try? reader.detail(contig: place.contig, position: place.position, nameHash: hash) else { continue }
                    name = name ?? detail.name
                    let kind = detail.flagDescriptions.contains("supplementary") ? "supplementary"
                        : detail.flagDescriptions.contains("secondary") ? "secondary" : "primary"
                    entries.append(["contig": detail.contig, "position": detail.position + 1, "mapq": detail.mappingQuality, "cigar": detail.cigar,
                                    "reverse": detail.isReverse, "kind": kind,
                                    "nm": detail.tags.first { $0.0 == "NM" }.flatMap { Int($0.1) } as Any? ?? NSNull()])
                    guard alternatives else { continue }
                    for alternative in detail.alternativeAlignments {
                        entries.append(["contig": alternative.contig, "position": alternative.position, "mapq": -1, "cigar": alternative.cigar,
                                        "reverse": alternative.isReverse, "kind": "XA", "nm": alternative.editDistance as Any? ?? NSNull()])
                    }
                }
                return ["hash": Self.hex(hash), "name": name as Any? ?? NSNull(), "entries": entries]
            }
        }
    }

    private func nameIndex(_ path: String) -> NameIndexReader? {
        let sidecar = BamReader.isRemote(path) ? nil : NameIndexStore.existing(forBam: path)
        return sidecar.flatMap { try? NameIndexReader(path: $0) }.flatMap { $0.isCurrent(forBam: path) ? $0 : nil }
    }

    /// What Export takes, as desktop REX's: the view, by every rule of the Filter panel and with the reads pinned to its
    /// top; or the reads command clicked, each record alone or every record of their names, or a list of names, which go
    /// by the panel's duplicates and MAPQ alone, whatever else of it hides them, wherever they were seen. Reads asked for
    /// that come to none are refused: with no name to go by, an export takes everything in view.
    private func exportSelection(_ input: [String: Any]) throws -> Exporter.Selection {
        let records = (input["records"] as? [[Any]]).map { Set($0.compactMap(Self.recordKey)) }
        let names = Set((input["names"] as? [String] ?? []).map(NameHash.of) + (records ?? []).map(\.nameHash)
                        + (input["hashes"] as? [String] ?? []).compactMap { UInt64($0, radix: 16) })
        let named = ["names", "hashes", "records"].contains { input[$0] != nil }
        guard !named || !names.isEmpty else { throw Problem("No reads were given to export") }
        let shown = try rules(input).filter
        var filter = named ? ReadRules.Filter() : shown
        filter.hideDuplicates = shown.hideDuplicates
        filter.minimumMappingQuality = shown.minimumMappingQuality
        let places = (input["places"] as? [[Any]] ?? []).compactMap { place -> Locus? in
            guard place.count == 3, let contig = place[0] as? String, let start = (place[1] as? NSNumber)?.intValue,
                  let end = (place[2] as? NSNumber)?.intValue, start >= 0, end > start else { return nil }
            return Locus(contig: contig, start: start, end: end)
        }
        // Named reads are looked for in the view, or the whole file with a name index, however wide the view is.
        let view = [try named ? span(input) : locus(input)]
        return Exporter.Selection(names: names, regions: view + places,
                                  includeSupplementary: input["supplementary"] as? Bool ?? true,
                                  includeSecondary: input["secondary"] as? Bool ?? true,
                                  includeUnmapped: named || input["unmapped"] as? Bool ?? true, filter: filter,
                                  pinned: named ? [] : Set((input["pinned"] as? [String] ?? []).compactMap { UInt64($0, radix: 16) }),
                                  records: records)
    }

    /// The samtools line that writes the reads Export does, nil when there is none, and what to know of it, as desktop
    /// REX's Export panel says them.
    private func samtools(_ input: [String: Any]) throws -> (command: Any, notes: [String]) {
        let path = try required(input, "path"), selection = try exportSelection(input)
        // Without a signed URL's query, which is a credential: the line is there to be copied.
        let address = BamReader.isRemote(path) ? String(path.prefix { $0 != "?" }) : path
        // A shared server writes to a folder of its own, for the browser to download, so the line has the names alone.
        let asked = NSString(string: optional(input, "output") ?? "out.bam").expandingTildeInPath
        let output = Self.bamOutput(WebHosting.isHosted ? (asked as NSString).lastPathComponent : asked)
        do {
            let command = try Exporter.samtoolsCommand(sourcePath: address, selection: selection, outputPath: output,
                                                       namesFile: selection.names.isEmpty ? nil : Self.namesFile(for: output),
                                                       hasNameIndex: nameIndex(path) != nil)
            var notes = ["Copy this to apply the same selection to other BAMs."]
            if !selection.names.isEmpty, WebHosting.isHosted {
                notes.append("\(Self.namesFile(for: output)) is a file of the reads' names, one on each line.")
            }
            if address != path {
                notes.append("The address is without its signature, which lets anyone read the file: put a signed one in its place.")
            }
            if !selection.pinned.isEmpty {
                notes.append("The reads pinned to the top are exported whatever Filter hides. This line goes by Filter alone.")
            }
            return (command, notes)
        } catch {
            return (NSNull(), ["No samtools line writes the same reads: \(error)."])
        }
    }

    /// The BAM an export writes, given its name with or without `.bam`, and the list of names its samtools line reads.
    private static func bamOutput(_ asked: String) -> String { asked.hasSuffix(".bam") ? asked : asked + ".bam" }
    private static func namesFile(for bam: String) -> String { bam.dropLast(4) + ".readnames.txt" }

    private func exportColumns(_ input: [String: Any]) -> [Exporter.Column] {
        let chosen = (input["columns"] as? [String] ?? []).compactMap(Exporter.Column.init(rawValue:))
        return chosen.isEmpty ? Exporter.defaultColumns : chosen
    }

    private func export(_ input: [String: Any]) throws -> [String: Any] {
        let path = try required(input, "path"), output = NSString(string: try required(input, "output")).expandingTildeInPath
        let slice = input["method"] as? String == "slice", table = input["format"] as? String == "tsv"
        // The names actually written: one already there is replaced only when the person said so. The sources are
        // guarded by ReadOnly whatever is said.
        let bam = Self.bamOutput(output)
        // The names the samtools line looks for go beside the BAM, as desktop REX writes them, so the line runs as it is
        // copied. A shared server has nowhere to keep them for it.
        let listed = slice || table || WebHosting.isHosted ? [] : input["nameList"] as? [String] ?? input["names"] as? [String] ?? []
        let written = slice ? [output, output + ".bai"] : table ? [output] : [bam, bam + ".bai"] + (listed.isEmpty ? [] : [Self.namesFile(for: bam)])
        if input["replace"] as? Bool != true, let there = written.first(where: FileManager.default.fileExists(atPath:)) {
            throw Problem("“\((there as NSString).lastPathComponent)” already exists")
        }
        // The originals of copies chosen in the browser: the page never learns their folders, so a file of the same
        // name is not replaced anywhere, as it could be that original.
        let originals = Set(input["protectingNames"] as? [String] ?? [])
        if let clash = written.first(where: { FileManager.default.fileExists(atPath: $0) && originals.contains(($0 as NSString).lastPathComponent) }) {
            throw Problem("“\((clash as NSString).lastPathComponent)” has the name of a file open here from the browser, which it may be, so it is not replaced. Choose another name")
        }
        let index = nameIndex(path)
        let protecting: [String?] = (input["protecting"] as? [Any] ?? []).compactMap { $0 as? String }
        if slice {
            // Several regions, as the slice sheet takes them, else the view.
            let contigs = try withReader(input) { self.contigs(of: $0) }
            let regions = try Slicer.entries(in: input["regions"] as? String ?? "").map { text -> Locus in
                guard let found = parse(text, contigs, input), let contig = found["contig"] as? String,
                      let start = found["start"] as? Int, let end = found["end"] as? Int else { throw Problem("\(text) is not a region in this BAM") }
                return Locus(contig: contig, start: start, end: end)
            }
            let result = try Slicer.slice(sourcePath: path, indexPath: optional(input, "index"),
                referenceFasta: cramReference(path), nameIndex: index, regions: regions.isEmpty ? [try locus(input)] : regions,
                outputPath: output, protecting: protecting)
            return ["records": result.recordsWritten, "reads": result.reads, "output": result.outputPath,
                    "index": result.indexPath as Any? ?? NSNull(), "followedByNameIndex": result.followedByNameIndex]
        }
        let selection = try exportSelection(input)
        if table {
            let result = try Exporter.exportTable(sourcePath: path, indexPath: optional(input, "index"),
                referenceFasta: cramReference(path), sourceLabel: input["label"] as? String ?? "source", index: index,
                selection: selection, columns: exportColumns(input), tags: input["tags"] as? [String] ?? [], outputPath: output, protecting: protecting)
            return ["records": result.recordsWritten, "output": result.outputPath]
        }
        let result = try Exporter.exportBam(sourcePath: path, indexPath: optional(input, "index"),
            index: index, selection: selection, outputPrefix: output, referenceFasta: cramReference(path), protecting: protecting)
        var reply: [String: Any] = ["records": result.recordsWritten, "output": result.outputPath, "index": result.indexPath as Any? ?? NSNull()]
        if !listed.isEmpty {
            // The BAM is written by now, so a list that cannot be is told beside it.
            do {
                try ReadOnly.write(Data((listed.joined(separator: "\n") + "\n").utf8), to: Self.namesFile(for: bam),
                                   against: [path, optional(input, "index")] + protecting)
            } catch { reply["namesProblem"] = "\(error)" }
        }
        return reply
    }

    /// The most reads the Realign panel's batch sends, as desktop REX's. Each is read again by its place, which on a remote
    /// BAM is a round trip.
    private static let batchLimit = 2_000

    /// Records a view's window holds, whichever rows the page has: every one of the reads named by `hashes`, for With mates
    /// turned off; or without them, those a batch over the view sends of one BAM, each end of each read in it, the first
    /// of them named and all counted.
    private func viewPicks(_ input: [String: Any]) throws -> Any {
        let key = (input["sourceID"] as? String ?? "") + ":" + (input["pane"] as? String ?? "main")
        guard let window = windows[key] else { return NSNull() }
        let contig = window.locus.contig, found: [Int]
        if let hashes = input["hashes"] as? [String] {
            let wanted = Set(hashes.compactMap { UInt64($0, radix: 16) })
            found = (0..<window.count).filter { wanted.contains(window.nameHash[$0]) }
        } else {
            let view = try span(input)
            guard contig == view.contig else { return NSNull() }
            let shown = (0..<window.count).filter { Int(window.start[$0]) < view.end && Int(window.end[$0]) > view.start }
            found = BatchRealigner.oneForEachEnd(shown) { (window.nameHash[$0], window.flag[$0]) }
        }
        let sent = input["hashes"] == nil ? found.prefix(Self.batchLimit) : found[...]
        return ["total": found.count, "picks": sent.map { i -> [Any] in
            let record = window.recordKey(i)
            return [contig, Self.hex(record.nameHash), Int(record.position), Int(record.flag), Int(record.cigar), Int(window.end[i])]
        }] as [String: Any]
    }

    /// The Realign panel's batch: the reads the page picked of each BAM, `bams`, each pick a contig and a record as
    /// recordKey takes one, or with no flag every end its name has there; each piece asked for sent as a query of its own
    /// against every ticked reference, and a verdict for where each landed. A read two BAMs hold in one place goes once.
    /// Run by the background engine, so the view keeps moving while an aligner works.
    private func realign(_ input: [String: Any]) throws -> [String: Any] {
        let tool = try selectedTool(input)
        var library = ReferenceLibrary()
        library.targets = (input["references"] as? [String] ?? []).map { RealignmentTarget(path: NSString(string: $0).expandingTildeInPath, tool: tool) }
        library.sources = (input["sources"] as? [String] ?? []).compactMap(Realigner.SequenceSource.init(rawValue:))
        library.minimumLength = max(1, number(input, "minimumLength", 20))
        guard library.isRunnable(for: tool) else { throw Problem("Register at least one ready reference and one piece to send.") }
        let bams = (input["bams"] as? [[String: Any]] ?? []).filter { !($0["picks"] as? [Any] ?? []).isEmpty }
        guard !bams.isEmpty else { throw Problem("No reads to realign.") }
        var sent = Set<[String]>(), left = Self.batchLimit
        let reads = try bams.flatMap { bam in
            let picks = (bam["picks"] as? [[Any]] ?? []).prefix(left)
            left -= picks.count
            return try withReader(bam) { reader -> [ReadDetail] in
                var single: [ReadDetail] = [], named: [ReadDetail] = []
                for pick in picks {
                    guard let contig = pick.first as? String else { continue }
                    if let record = Self.recordKey(Array(pick.dropFirst())) {
                        if let read = try reader.detail(contig: contig, record: record) { single.append(read) }
                    } else if pick.count == 3, let hash = (pick[1] as? String).flatMap({ UInt64($0, radix: 16) }),
                              let position = (pick[2] as? NSNumber)?.intValue {
                        named += try reader.details(contig: contig, position: position, nameHash: hash)
                    }
                }
                return single + BatchRealigner.oneForEachEnd(named) { (NameHash.of($0.name), $0.flag) }
            }
        }.filter { sent.insert([$0.name, $0.pairEnd, $0.contig, "\($0.position)", $0.cigar]).inserted }
        let queries = BatchRealigner.queries(for: reads, library: library)
        guard !queries.isEmpty else { return ["reads": reads.count, "queries": 0, "outcomes": [Any](), "failures": [String]()] }
        let reporting = (input["reporting"] as? [String: Any]).flatMap {
            try? JSONDecoder().decode(Realigner.Reporting.self, from: JSONSerialization.data(withJSONObject: $0))
        } ?? .defaults
        let run = try BatchRealigner.run(queries: queries, library: library, tool: tool,
                                         extraArguments: input["arguments"] as? String ?? "", reporting: reporting) { _ in }
        return ["reads": reads.count, "queries": queries.count, "failures": run.failures.map { "\($0.reference): \($0.reason)" },
                "outcomes": run.outcomes.map { outcome -> [String: Any] in
                    ["hash": Self.hex(outcome.nameHash), "name": outcome.readName, "mate": outcome.mate, "piece": outcome.source.short, "reference": outcome.targetLabel,
                     "contig": outcome.contig, "position": outcome.position, "mapq": outcome.mappingQuality, "cigar": outcome.cigar,
                     "nm": outcome.editDistance as Any? ?? NSNull(), "matched": outcome.matchedBases, "query": outcome.queryLength,
                     "reverse": outcome.isReverse, "verdict": outcome.verdict.rawValue]
                }]
    }

    /// What Settings lists, as desktop REX's: each aligner's index of the reference in use, where it was found, and every
    /// index picked, found beside or under the name of a reference, or built by REX, with its size on disk.
    private static func alignerIndexes(reference inUse: String?, references: [String]) -> [String: Any] {
        func bytes(_ prefix: String, _ tool: Realigner.Tool) -> Int64 {
            tool.indexSuffixes.reduce(Int64(0)) { total, suffix in
                let file = URL(fileURLWithPath: prefix + suffix).resolvingSymlinksInPath().path
                return total + (((try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.int64Value ?? 0)
            }
        }
        let local = inUse.map { NSString(string: $0).expandingTildeInPath }.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        let ofReference: [[String: Any]] = local.map { reference in
            Realigner.Tool.allCases.map { tool in
                let located = RealignmentIndexStore.locate(reference, tool: tool)
                return ["tool": tool.rawValue, "place": located.place.rawValue, "prefix": located.prefix, "needsNone": tool.indexSuffixes.isEmpty]
            }
        } ?? []
        var entries: [[String: Any]] = RealignmentIndexStore.picked.withLock { $0 }.map { index in
            ["reference": index.prefix, "tool": index.tool.rawValue, "place": RealignmentIndexStore.Place.picked.rawValue, "prefix": index.prefix,
             "bytes": bytes(index.prefix, index.tool), "build": index.build?.rawValue as Any? ?? NSNull()]
        }
        var seen = Set<String>()
        for reference in ([local].compactMap { $0 } + references.map { NSString(string: $0).expandingTildeInPath }) where seen.insert(reference).inserted {
            for tool in [Realigner.Tool.bwaMem2, .bwa] {
                let located = RealignmentIndexStore.locate(reference, tool: tool)
                guard located.place == .beside || located.place == .folder else { continue }
                entries.append(["reference": reference, "tool": tool.rawValue, "place": located.place.rawValue, "prefix": located.prefix, "bytes": bytes(located.prefix, tool)])
            }
        }
        entries += RealignmentIndexStore.builtIndexes().map { built in
            ["reference": built.reference, "tool": built.tool.rawValue, "place": RealignmentIndexStore.Place.built.rawValue,
             "prefix": built.folder.appendingPathComponent("reference.fa").path, "bytes": built.bytes, "built": built.folder.lastPathComponent]
        }
        let folder = RealignmentIndexStore.directory
        return ["referenceIndexes": ofReference, "entries": entries, "folder": folder.path,
                "own": folder.standardizedFileURL.path == RealignmentIndexStore.ownDirectory.standardizedFileURL.path]
    }

    /// Whether a path names a FASTA by its own name, rather than the folder it sits in.
    static func namesFasta(_ path: String) -> Bool {
        let name = String(path.prefix { $0 != "?" }).lowercased()
        return [".fa", ".fasta", ".fna", ".fa.gz", ".fasta.gz", ".fna.gz"].contains(where: name.hasSuffix)
    }

    /// The FASTA a bucket folder holds with its .fai beside it, the first by name, as desktop REX takes a folder.
    static func fasta(inFolder folder: String) async throws -> String {
        let listed = try await CloudStorage.shared.list(folder), names = Set(listed)
        guard let found = listed.filter({ namesFasta($0) && names.contains($0 + ".fai") }).sorted().first else {
            throw Problem("\(folder) holds no FASTA with its .fai beside it")
        }
        return found
    }

    /// The executables Settings lists, each where it was found, or not found.
    private static var executables: [String: Any] {
        Dictionary(uniqueKeysWithValues: ["bwa-mem2", "bwa", "minimap2", "samtools", "java"].map {
            ($0, Realigner.resolveExecutable($0) as Any? ?? NSNull())
        })
    }

    private static func isVariantFile(_ path: String) -> Bool {
        let name = String(path.prefix { $0 != "?" }).lowercased()
        return [".vcf", ".bcf", ".vcf.gz"].contains(where: name.hasSuffix)
    }

    private func variantTrack(_ path: String) throws -> VariantTrack {
        if let kept = variants[path] { return kept }
        let track = try VariantTrack(path: path)
        variants[path] = track
        events[path] = Dictionary(track.structuralVariants.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return track
    }

    private func featureTable(_ path: String) throws -> FeatureTable {
        if let kept = tables[path] { return kept }
        let table = try FeatureTable.load(path)
        tables[path] = table
        return table
    }

    /// A table laid out as its column picker chose, or as its headings suggest.
    private func featureTrack(_ path: String, _ chosen: [String: Any]?) throws -> FeatureTrack {
        let table = try featureTable(path)
        let layout: FeatureLayout
        if let chosen {
            let column = { (key: String) in (chosen[key] as? NSNumber)?.intValue }
            guard let contig = column("contig"), let start = column("start"), table.columns.indices.contains(contig),
                  table.columns.indices.contains(start) else { throw Problem("Choose the chromosome and position columns") }
            layout = FeatureLayout(contig: contig, start: start, end: column("end"), label: column("label"), zeroBased: chosen["zeroBased"] as? Bool ?? false)
        } else {
            guard let guessed = FeatureLayout.guess(for: table) else { throw Problem("Could not identify contig and position columns") }
            layout = guessed
        }
        let key = path + "\n\(layout.contig),\(layout.start),\(layout.end ?? -1),\(layout.label ?? -1),\(layout.zeroBased)"
        if let kept = features[key] { return kept }
        let track = FeatureTrack(table: table, layout: layout)
        features[key] = track
        return track
    }

    static func json(_ layout: FeatureLayout) -> [String: Any] {
        ["contig": layout.contig, "start": layout.start, "end": layout.end as Any? ?? NSNull(), "label": layout.label as Any? ?? NSNull(),
         "zeroBased": layout.zeroBased]
    }

    /// A VCF's call as its track draws it and its card describes it. `id` is REX's own, for the one clicked, and `event`
    /// the event it is drawn for, by its place in the file.
    static func json(_ variant: Variant, event: Int?) -> [String: Any] {
        let quality = quality(variant.quality)
        return ["id": "\(variant.contig):\(variant.start)-\(variant.end) \(variant.name) \(variant.reference)>\(variant.alternate)" + (event.map { " #\($0)" } ?? ""),
                "name": variant.name, "contig": variant.contig, "start": variant.start, "end": variant.end, "firstBase": variant.firstBase,
                "label": variant.label(from: .one), "kind": variant.kind.rawValue, "interval": variant.kind.isInterval,
                "pass": variant.isPass, "filter": variant.filter, "quality": quality.number, "qualityText": quality.text,
                "reference": variant.reference, "alternate": variant.alternate,
                "mate": variant.partner(from: .one) as Any? ?? NSNull(), "structural": event as Any? ?? NSNull()]
    }
}

/// The coverage track's extras for a window, worked out on another thread, or kept from the last request.
private final class ExtrasLoad: @unchecked Sendable {
    private let group = DispatchGroup()
    private var extras: [String: Any] = [:]

    func keep(_ kept: [String: Any]) { extras = kept }

    func start(_ work: @escaping @Sendable () -> [String: Any]) {
        DispatchQueue.global(qos: .userInitiated).async(group: group) { self.extras = work() }
    }

    func wait() -> [String: Any] {
        group.wait()
        return extras
    }
}

/// Each core's stretch of alleles, in order.
private final class Stretches: @unchecked Sendable {
    private var parts: [[Int]]
    private let lock = NSLock()
    init(count: Int) { parts = Array(repeating: [], count: count) }
    func store(_ part: [Int], at index: Int) { lock.lock(); parts[index] = part; lock.unlock() }
    var all: [[Int]] { lock.lock(); defer { lock.unlock() }; return parts }
}

/// The reference for a window, read on another thread while the reads are.
private final class ReferenceLoad: @unchecked Sendable {
    private let group = DispatchGroup()
    private var bases: [UInt8]?
    /// Whether the bases come over the network, for the wait on them to say so.
    private(set) var streams = false

    var isDone: Bool { group.wait(timeout: .now()) == .success }

    func start(_ reference: WebReferenceBlocks, _ region: Locus) {
        streams = BamReader.isRemote(reference.path)
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            self.bases = reference.bases(contig: region.contig, start: region.start, end: region.end)
        }
    }

    func wait() -> [UInt8]? {
        group.wait()
        return bases
    }
}
