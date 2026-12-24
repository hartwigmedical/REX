import Foundation
import GBCore

/// Display rows belong to a view, not to the interval fetched for it: a read
/// keeps its row as the view pans and zooms, and a read met for the first time
/// takes its packed row when that is free, else the first free span. A read
/// whose span grows, as a pair's does when its mate comes into view, moves only
/// when it would otherwise overlap another.
final class WebReadLayout {
    private struct Key: Hashable {
        var name: UInt64
        var flag: UInt16
        var start: Int32
        var end: Int32
        var occurrence: Int32
        var group: Int16

        /// The name is a hash already, and few reads share both it and a start: == tells those apart by the rest.
        func hash(into hasher: inout Hasher) {
            hasher.combine(name)
            hasher.combine(start)
        }
    }
    private struct Span { var from: Int64; var to: Int64; var key: Key }
    private struct Placement { var row: Int32; var from: Int64; var to: Int64 }
    private var placements: [Key: Placement] = [:]
    /// Each row's spans, by where they start, kept from one request to the next.
    private var spans: [[Span]] = []
    private var rowGroups: [Int16] = []
    private var groupIDs: [String: Int16] = [:]
    private var contig = ""
    private var signature = Data()
    /// The rows last worked out, for the window they were worked out for: a
    /// page of rows asks for the same window again.
    private var lastSerial = -1
    private var last: (values: [Int32], count: Int) = ([], 0)

    func rows(for window: AlignmentWindow, pairs: Bool, signature: Data, reset: Bool) -> (values: [Int32], count: Int) {
        if reset || contig != window.locus.contig || self.signature != signature || placements.count > 200_000 {
            placements.removeAll(keepingCapacity: true)
            spans.removeAll(keepingCapacity: true)
            rowGroups.removeAll(keepingCapacity: true)
            lastSerial = -1
            contig = window.locus.contig
            self.signature = signature
        }
        if window.serial == lastSerial { return last }

        let groupsHere = window.groups.map { group in
            if let id = groupIDs[group.name] { return id }
            let id = Int16(groupIDs.count)
            groupIDs[group.name] = id
            return id
        }
        let n = window.count
        var unitOf = [Int32](repeating: 0, count: n)
        var keys: [Key] = [], froms: [Int64] = [], tos: [Int64] = [], preferred: [Int32] = []
        var unitByKey: [Key: Int32] = [:]
        unitByKey.reserveCapacity(n)
        for i in 0..<n {
            let paired = pairs && window.sharesRowWithMate(i)
            let groupIndex = window.groupOf.indices.contains(i) ? Int(window.groupOf[i]) : -1
            let group: Int16 = groupIndex >= 0 && groupIndex < groupsHere.count ? groupsHere[groupIndex] : -1
            var key = Key(name: window.nameHash[i], flag: paired ? 0 : window.flag[i], start: paired ? 0 : window.start[i],
                          end: paired ? 0 : window.end[i], occurrence: 0, group: group)
            let from = Int64(window.drawnFrom[i])
            var to = Int64(window.drawnTo[i])
            if paired, let mate = window.mateAhead(i) { to = max(to, Int64(mate) + Int64(window.end[i] - window.start[i])) }
            if paired, let unit = unitByKey[key] {
                // A pair is one unit, as wide as both its mates.
                unitOf[i] = unit
                froms[Int(unit)] = min(froms[Int(unit)], from)
                tos[Int(unit)] = max(tos[Int(unit)], to)
                continue
            }
            // Identical records stay apart, by the order they come in. Only a pair's unit is looked up again, and a
            // pair's key is new here, so a key already taken can be written over on the way to a free one.
            while unitByKey.updateValue(Int32(keys.count), forKey: key) != nil { key.occurrence += 1 }
            unitOf[i] = Int32(keys.count)
            keys.append(key); froms.append(from); tos.append(to); preferred.append(window.row[i])
        }

        var unitRows = [Int32](repeating: 0, count: keys.count)
        if placements.isEmpty {
            // The first window keeps the packing it was fetched with.
            placements.reserveCapacity(keys.count)
            for unit in keys.indices {
                let row = preferred[unit]
                placements[keys[unit]] = Placement(row: row, from: froms[unit], to: tos[unit])
                addRow(row, group: keys[unit].group)
                spans[Int(row)].append(Span(from: froms[unit], to: tos[unit], key: keys[unit]))
                unitRows[unit] = row
            }
            for row in spans.indices { spans[row].sort { $0.from < $1.from } }
        } else {
            // Known reads first, so new ones fit around them. Spans outside the
            // interval fetched are kept, so returning to a region or zooming
            // back out cannot move a known read.
            var fresh: [Int] = []
            for unit in keys.indices {
                guard var placed = placements[keys[unit]] else { fresh.append(unit); continue }
                let from = min(placed.from, froms[unit]), to = max(placed.to, tos[unit])
                if from < placed.from || to > placed.to {
                    remove(keys[unit], from: placed.from, in: placed.row)
                    placed.row = insertion(in: placed.row, from: from, to: to, group: keys[unit].group) != nil
                        ? placed.row : freeRow(preferring: placed.row, from: from, to: to, group: keys[unit].group)
                    placed.from = from; placed.to = to
                    insert(Span(from: from, to: to, key: keys[unit]), in: placed.row)
                    placements[keys[unit]] = placed
                }
                unitRows[unit] = placed.row
            }
            for unit in fresh {
                let row = freeRow(preferring: preferred[unit], from: froms[unit], to: tos[unit], group: keys[unit].group)
                insert(Span(from: froms[unit], to: tos[unit], key: keys[unit]), in: row)
                placements[keys[unit]] = Placement(row: row, from: froms[unit], to: tos[unit])
                unitRows[unit] = row
            }
        }

        var values = [Int32](repeating: 0, count: n), count = 0
        for i in 0..<n {
            let row = unitRows[Int(unitOf[i])]
            values[i] = row
            count = max(count, Int(row) + 1)
        }
        lastSerial = window.serial
        last = (values, count)
        return last
    }

    private func addRow(_ row: Int32, group: Int16) {
        while spans.count <= Int(row) { spans.append([]); rowGroups.append(-2) }
        if rowGroups[Int(row)] == -2 { rowGroups[Int(row)] = group }
    }

    /// Where a span would go in a row, or nil when it would overlap a span
    /// there, or the row holds another group.
    private func insertion(in row: Int32, from: Int64, to: Int64, group: Int16) -> Int? {
        guard Int(row) < spans.count else { return 0 }
        if rowGroups[Int(row)] != -2 && rowGroups[Int(row)] != group { return nil }
        let row = spans[Int(row)]
        var low = 0, high = row.count
        while low < high { let mid = (low + high) / 2; if row[mid].from < from { low = mid + 1 } else { high = mid } }
        if low > 0 && row[low - 1].to + 2 > from { return nil }
        if low < row.count && to + 2 > row[low].from { return nil }
        return low
    }

    private func freeRow(preferring wanted: Int32, from: Int64, to: Int64, group: Int16) -> Int32 {
        if insertion(in: wanted, from: from, to: to, group: group) != nil { return wanted }
        for row in 0..<Int32(spans.count) where insertion(in: row, from: from, to: to, group: group) != nil { return row }
        return Int32(spans.count)
    }

    private func insert(_ span: Span, in row: Int32) {
        addRow(row, group: span.key.group)
        let at = insertion(in: row, from: span.from, to: span.to, group: span.key.group)
            ?? spans[Int(row)].firstIndex { $0.from >= span.from } ?? spans[Int(row)].count
        spans[Int(row)].insert(span, at: at)
    }

    private func remove(_ key: Key, from: Int64, in row: Int32) {
        guard Int(row) < spans.count else { return }
        var low = 0, high = spans[Int(row)].count
        while low < high { let mid = (low + high) / 2; if spans[Int(row)][mid].from < from { low = mid + 1 } else { high = mid } }
        while low < spans[Int(row)].count && spans[Int(row)][low].from == from {
            if spans[Int(row)][low].key == key { spans[Int(row)].remove(at: low); return }
            low += 1
        }
    }
}
