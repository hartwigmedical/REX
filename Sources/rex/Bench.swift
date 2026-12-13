import Foundation
import GBCore

/// Validates the synthetic test bench: record counts against the manifest, then
/// scenario-specific invariants that exercise the paths M4 and M5 depend on.
func runBench(directory: String) throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: scratch) }
    func indexPath(_ scenario: String) -> String { scratch.appendingPathComponent(scenario + ".rni").path }

    var failures = 0

    func check(_ label: String, _ condition: Bool, _ detail: String = "") {
        print("  \(condition ? "ok  " : "FAIL") \(label)\(detail.isEmpty ? "" : ", " + detail)")
        if !condition { failures += 1 }
    }

    let manifestPath = directory + "/manifest.tsv"
    guard let manifest = try? String(contentsOfFile: manifestPath, encoding: .utf8) else {
        throw HtsError.ioFailed("no manifest at \(manifestPath), run tools/make_test_bench.sh")
    }

    var expected: [String: (records: Int, notes: [String: String])] = [:]
    for line in manifest.split(separator: "\n").dropFirst() {
        let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard columns.count >= 4, !columns[0].isEmpty, !columns[0].contains("/"),
              expected[columns[0]] == nil, let records = Int(columns[2]), records >= 0 else {
            throw HtsError.ioFailed("invalid or duplicate scenario in manifest.tsv")
        }
        var notes: [String: String] = [:]
        for entry in columns[3].split(separator: ";") {
            let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { notes[parts[0]] = parts[1] }
        }
        expected[columns[0]] = (records, notes)
    }
    for required in ["split_sv", "multimap", "edge", "aligner_a", "aligner_b"] where expected[required] == nil {
        throw HtsError.ioFailed("missing scenario in manifest.tsv: \(required)")
    }
    print("bench, \(expected.count) scenarios from \(manifestPath)\n")

    // Record counts and index invariants, for every scenario.
    for scenario in expected.keys.sorted() {
        let bamPath = "\(directory)/\(scenario).bam"
        guard let want = expected[scenario] else {
            check("\(scenario): missing from manifest", false)
            continue
        }

        let bam = try BamReader(path: bamPath, threads: 4)
        let got = try bam.countRecords()
        check("\(scenario): record count", got == want.records, "\(got)")

        let sidecar = indexPath(scenario)
        let stats = try NameIndexBuilder(bamPath: bamPath, outputPath: sidecar, threads: 4).build()
        check("\(scenario): sidecar is 16 B/record", stats.bytesPerRecord == 16.0)

        let index = try NameIndexReader(path: sidecar)
        var sorted = true
        var previous: UInt64 = 0
        for slot in 0..<index.count {
            let hash = index.record(at: slot).hash
            if hash < previous { sorted = false; break }
            previous = hash
        }
        check("\(scenario): index sorted", sorted, "\(index.count) entries")
    }

    print("")

    // Check every supplementary, including any beyond the expected count.
    let splitBam = try BamReader(path: "\(directory)/split_sv.bam")
    var crossContig = 0
    _ = try splitBam.forEachRecord { record in
        guard record.isSupplementary else { return true }
        crossContig += 1
        return true
    }
    check("split_sv: supplementaries present",
          crossContig == Int(expected["split_sv"]?.notes["supplementary"] ?? "0"),
          "\(crossContig)")

    // multimap: secondaries are absent from SA tags, so only the index finds them.
    let multiBam = try BamReader(path: "\(directory)/multimap.bam")
    var firstName: String?
    _ = try multiBam.forEachRecord { record in
        if record.isPrimary { firstName = record.queryName; return false }
        return true
    }
    guard let name = firstName else { throw HtsError.ioFailed("multimap has no primary alignment") }
    let hits = try NameIndexReader(path: indexPath("multimap")).candidates(for: name)
    check("multimap: index resolves all alignments of a read", hits.count >= 3,
          "\(hits.count) hits")

    // edge: unmapped records are excluded from the index by design.
    let edgeBam = try BamReader(path: "\(directory)/edge.bam")
    var unmapped = 0
    _ = try edgeBam.forEachRecord { record in
        if record.isUnmapped { unmapped += 1 }
        return true
    }
    let edgeIndex = try NameIndexReader(path: indexPath("edge"))
    let edgeTotal = try edgeBam.countRecords()
    check("edge: unmapped excluded from index", edgeIndex.count == edgeTotal - unmapped,
          "\(edgeTotal) records, \(unmapped) unmapped, \(edgeIndex.count) indexed")

    // aligner_a vs aligner_b: the M5 set operations, against known ground truth.
    let indexA = try NameIndexReader(path: indexPath("aligner_a"))
    let indexB = try NameIndexReader(path: indexPath("aligner_b"))

    func hashSet(_ index: NameIndexReader) -> Set<UInt64> {
        var hashes = Set<UInt64>()
        hashes.reserveCapacity(index.count)
        for slot in 0..<index.count { hashes.insert(index.record(at: slot).hash) }
        return hashes
    }
    let setA = hashSet(indexA)
    let setB = hashSet(indexB)

    let notes = expected["aligner_b"]?.notes ?? [:]
    let onlyInA = setA.subtracting(setB).count
    let onlyInB = setB.subtracting(setA).count
    check("aligner A\\B matches ground truth", onlyInA == Int(notes["only_in_a"] ?? "-1"),
          "\(onlyInA) vs \(notes["only_in_a"] ?? "?")")
    check("aligner B\\A matches ground truth", onlyInB == Int(notes["only_in_b"] ?? "-1"),
          "\(onlyInB) vs \(notes["only_in_b"] ?? "?")")

    // Moved templates: shared name, primary position differing by the seeded distance.
    var positionsA: [UInt64: Int32] = [:]
    for slot in 0..<indexA.count {
        let entry = indexA.record(at: slot)
        positionsA[entry.hash] = min(positionsA[entry.hash] ?? .max, entry.position)
    }
    var moved = 0
    var seen = Set<UInt64>()
    for slot in 0..<indexB.count {
        let entry = indexB.record(at: slot)
        guard !seen.contains(entry.hash), let before = positionsA[entry.hash] else { continue }
        var earliest = entry.position
        var probe = slot
        while probe < indexB.count, indexB.record(at: probe).hash == entry.hash {
            earliest = min(earliest, indexB.record(at: probe).position)
            probe += 1
        }
        seen.insert(entry.hash)
        if abs(Int(earliest) - Int(before)) >= 10_000 { moved += 1 }
    }
    check("aligner moved-template count matches ground truth",
          moved == Int(notes["moved"] ?? "-1"), "\(moved) vs \(notes["moved"] ?? "?")")

    print(failures == 0 ? "\nall bench checks passed" : "\n\(failures) check(s) failed")
    if failures > 0 { throw HtsError.ioFailed("synthetic benchmark failed") }
}
