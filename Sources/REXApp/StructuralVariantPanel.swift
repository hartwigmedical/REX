import SwiftUI
import AppKit
import UniformTypeIdentifiers
import GBCore
import Perception

/// Structural variants from an SV caller's VCF, as the Fusions panel lists
/// fusions: one to a row, sorted and filtered by any column, and each opened
/// where it can be seen whole, in one view when its ends are near, else
/// across the split.
struct StructuralVariantPanel: View {
    @Perception.Bindable var model: BrowserModel
    @State private var search = ""
    /// Every event to start with, as the SV track draws them; PASS narrows.
    @State private var passingOnly = false
    /// Where the VCF comes from, as typed or chosen.
    @State private var location = ""

    /// A caller's unfiltered VCF runs to tens of thousands of events. Every
    /// one is listed, the rows scrolling in a box of their own so only those
    /// in sight are laid out: in the panel's own scroll, all were, and two
    /// hundred took a third of a second each time the panel opened.
    private static var tableHeight: CGFloat { 460 * Theme.uiScale }

    /// Only the rows in sight, and a screenful either side, are built, the
    /// rest held by space of their height: a lazy stack in a scroller both
    /// ways placed every row, and with HG002's 23,532 held the window about
    /// a second each time the panel opened.
    @State private var firstInSight = 0
    private static let spare = 24

    /// A row's height, fixed: a line of its text and the space round it, so
    /// the rows not built take the room the built ones do.
    private static var rowHeight: CGFloat {
        let font = Fonts.monospaced(10)
        return (font.ascender - font.descender + font.leading).rounded(.up) + 6
    }

    private var built: Range<Int> {
        let last = min(rows.count, firstInSight + Int(Self.tableHeight / Self.rowHeight) + 1 + Self.spare)
        return min(max(0, firstInSight - Self.spare), last)..<last
    }

    private var shown: [StructuralVariant] {
        model.structuralVariants.filter { (!passingOnly || $0.isPass) && $0.matches(search, base: Coordinates.base) && passes($0) }
    }

    /// The rows, filtered and sorted when what they hang on changes rather
    /// than on every drawing of the panel.
    @State private var rows: [StructuralVariant] = []

    private struct RowsKey: Hashable {
        let search: String
        let passingOnly: Bool
        let sortColumn: Column
        let sortDescending: Bool
        let picked: [Column: Set<String>]
        let least: [Column: Int]
        let count: Int
    }

    private var rowsKey: RowsKey {
        RowsKey(search: search, passingOnly: passingOnly, sortColumn: sortColumn, sortDescending: sortDescending,
                picked: picked, least: least, count: model.structuralVariants.count)
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Structural variants",
                   trailing: { Button("Open...") { open() }.uiControlSize(.small) },
                   pinned: { readControls }) {
            TextField("Or paste a gs://, s3://, https:// or file path", text: $location)
                .textFieldStyle(.roundedBorder).font(.ui(size: 11, design: .monospaced))
                .onSubmit { model.openVariants(path: location.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .help("An SV caller's VCF: Esvee, GRIDSS or Manta. A gs:// or s3:// one is read with your gcloud or AWS login.")

            LoadedFiles(files: model.loadedVariantFiles)

            if let variant = model.activeStructuralVariant { active(variant) }

            if model.structuralVariants.isEmpty {
                Text("Open... picks a VCF on this Mac; the box takes one in a bucket, at a URL or on a path.")
                    .panelNote()
            } else {
                HStack(spacing: 6) {
                    TextField("Type, chr, chr:pos or chr:start-end", text: $search)
                        .textFieldStyle(.roundedBorder).font(.ui(size: 11))
                        .help("A type such as DEL, a chromosome, an end within a kilobase of chr:pos, or one in chr:start-end")
                    Toggle("PASS", isOn: $passingOnly).toggleStyle(ChipToggleStyle()).fixedSize()
                        .help("Only variants whose FILTER is PASS")
                }
                Text("\(Coordinates.grouped(rows.count)) of \(Coordinates.grouped(model.structuralVariants.count)), "
                     + listedOrder)
                    .panelNote(size: 9)
                    .help("Every one is listed, in the order the table is sorted. "
                          + "Click a heading to sort by it, or filter to narrow them.")
                if !hidden.isEmpty {
                    Button("\(hidden.count) column\(hidden.count == 1 ? "" : "s") hidden · show all") { hiddenColumns = "" }
                        .buttonStyle(.plain).panelNote(size: 9)
                }
                if filterCount > 0 {
                    Button("\(filterCount) column filter\(filterCount == 1 ? "" : "s") · clear") {
                        picked = [:]
                        least = [:]
                    }
                    .buttonStyle(.plain).panelNote(size: 9)
                }
                // One scroller both ways, its bars at the panel's edges, and
                // the headings pinned over the rows. With the rows in a
                // scroller of their own, its bar off at the table's far
                // right, they sat to the left of their headings.
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            // One child of the lazy stack, of its whole height: the
                            // space either side of the rows built, left to the lazy
                            // stack, was guessed at, and the rows sat out of sight.
                            let built = built
                            VStack(spacing: 0) {
                                Color.clear.frame(height: CGFloat(built.lowerBound) * Self.rowHeight)
                                // Each by its place in the table: an ID need not be
                                // an event's alone, nor be there at all.
                                ForEach(built.map { (index: $0, variant: rows[$0]) }, id: \.index) { index, variant in
                                    row(variant, shaded: index % 2 == 1)
                                }
                                Color.clear.frame(height: CGFloat(rows.count - built.upperBound) * Self.rowHeight)
                            }
                        } header: {
                            header.background(Theme.swiftUICard)
                        }
                    }
                    .frame(width: tableWidth)
                    .background(ScrollOffsetReader { top in
                        let first = max(0, Int(top / Self.rowHeight))
                        if first != firstInSight { firstInSight = first }
                    })
                }
                .tourTarget("svTable")
                .frame(height: min(Self.tableHeight, CGFloat(rows.count) * Self.rowHeight + 2) + 22 * Theme.uiScale)
                .cardChrome()
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
                    if abs(width - available) >= 1 { available = width }
                }
            }
        }
        .onChangeOf(model.structuralVariants.count, initial: true) { _, _ in offer() }
        .onChangeOf(rowsKey, initial: true) { _, key in
            if let kept = model.structuralVariantRows, kept.key == AnyHashable(key) {
                rows = kept.rows
            } else {
                rows = sorted(shown)
                model.structuralVariantRows = (AnyHashable(key), rows)
            }
        }
    }

    /// How the pileup's reads are grouped and put in order, for every view,
    /// set here where SVs are looked at. Both go by the read at the junction
    /// line when one is pinned, else at the view's centre.
    private var readControls: some View {
        let keys = [ReadRules.SortKey.start] + ReadRules.SortKey.byShape
        return VStack(alignment: .leading, spacing: 6) {
            headedRow("GROUP READS") {
                // Colour goes under the menu in a narrow pane, where beside it
                // the row ran wider than the pane and took its others with it.
                FlowLayout(spacing: 6) {
                    Picker("", selection: $model.rules.groupBy) {
                        let offered = ReadRules.GroupKey.offered
                        ForEach(offered.contains(model.rules.groupBy) ? offered : offered + [model.rules.groupBy],
                                id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().uiControlSize(.small)
                    .help("Split the reads into blocks, each under its name")
                    Toggle("Colour", isOn: Binding(get: { model.settings.colourBy == .group },
                                                   set: { model.settings.colourBy = $0 ? .group : model.settings.colourBeneath }))
                        .toggleStyle(ChipToggleStyle()).fixedSize()
                        .help("Colour each read by its group")
                }
            }
            headedRow("SORT") {
                Picker("", selection: $model.rules.sortKey) {
                    ForEach(keys.contains(model.rules.sortKey) ? keys : keys + [model.rules.sortKey], id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
                // Its own width: macOS 13 stretched it past the pane's edge.
                .labelsHidden().uiControlSize(.small).fixedSize()
                .help("Put the rows in order by the read each has at the line")
                SortAgainButton(model: model)
            }
        }
    }

    // MARK: - Table

    // In this order, size and quality come in view beside the start; after
    // the ends, the panel showed nothing of the QUAL it sorts by.
    enum Column: String, CaseIterable {
        case type = "TYPE", chrStart = "CHR", posStart = "POS"
        case length = "LEN", quality = "QUAL", support = "VF"
        case chrEnd = "CHR END", posEnd = "POS END", filter = "FILTER"

        var isNumber: Bool { [.posStart, .posEnd, .length, .quality, .support].contains(self) }
        /// Few enough values to pick among.
        var isCategory: Bool { [.type, .chrStart, .chrEnd, .filter].contains(self) }
        /// A count or size a least can be set on.
        var isMeasure: Bool { [.length, .quality, .support].contains(self) }

        /// The filter takes what the rest leave. Interface size times as
        /// wide, as their text is.
        var width: CGFloat {
            let width: CGFloat = switch self {
            case .type: 34
            case .chrStart, .chrEnd: 52
            case .posStart, .posEnd: 76
            case .length: 62
            case .quality: 44
            case .support: 34
            case .filter: 0
            }
            return width * Theme.uiScale
        }
    }

    @State private var sortColumn: Column = .quality
    @State private var sortDescending = true
    @AppStorage("svHiddenColumns", store: Tour.defaults) private var hiddenColumns = ""
    @State private var available: CGFloat = 0
    @State private var picked: [Column: Set<String>] = [:]
    @State private var least: [Column: Int] = [:]
    /// Each heading's values to pick among, found once for the variants open
    /// rather than on every drawing of the menus that offer them.
    @State private var offered: [Column: [String]] = [:]

    private static let spacing: CGFloat = 6
    private static let inset: CGFloat = 8
    private static var filterMinimum: CGFloat { 80 * Theme.uiScale }

    /// The order the table lists them in, in words.
    private var listedOrder: String {
        sortColumn.isNumber
            ? "\(sortDescending ? "highest" : "lowest") \(sortColumn.rawValue) first"
            : "by \(sortColumn.rawValue)"
    }

    private var hidden: Set<String> { Set(hiddenColumns.split(separator: ",").map(String.init)) }
    private var columns: [Column] { Column.allCases.filter { !hidden.contains($0.rawValue) } }
    private var filterCount: Int { picked.count + least.count }

    private var filterWidth: CGFloat {
        let fixed = columns.reduce(0) { $0 + $1.width } + Self.spacing * CGFloat(columns.count - 1) + Self.inset * 2
        return max(Self.filterMinimum, available - fixed)
    }

    private var tableWidth: CGFloat {
        columns.reduce(0) { $0 + width($1) } + Self.spacing * CGFloat(columns.count - 1) + Self.inset * 2
    }

    private func width(_ column: Column) -> CGFloat { column == .filter ? filterWidth : column.width }

    private func key(_ variant: StructuralVariant, _ column: Column) -> (Int, String) {
        switch column {
        case .type: (0, variant.kind.rawValue)
        case .chrStart: (0, variant.start.contig)
        case .posStart: (variant.start.position, "")
        case .chrEnd: (0, variant.end?.contig ?? "")
        case .posEnd: (variant.end?.position ?? 0, "")
        case .length: (variant.length ?? 0, "")
        // None below every other, and one no whole number holds as the largest.
        case .quality: (variant.quality.map { Int(exactly: $0.rounded(.towardZero)) ?? .max } ?? .min, "")
        case .support: (variant.support ?? 0, "")
        case .filter: (0, variant.filter)
        }
    }

    private func passes(_ variant: StructuralVariant) -> Bool {
        picked.allSatisfy { column, values in values.contains(key(variant, column).1) }
            && least.allSatisfy { column, minimum in key(variant, column).0 >= minimum }
    }

    /// By the column chosen, ties best quality first. Each key is worked out
    /// once, not at every comparison: tens of thousands of events made that
    /// most of the time the panel took to open.
    private func sorted(_ variants: [StructuralVariant]) -> [StructuralVariant] {
        let column = sortColumn, descending = sortDescending
        return variants.map { (variant: $0, key: key($0, column)) }
            .sorted { left, right in
                let (a, b) = (left.key, right.key)
                guard a != b else { return left.variant.quality ?? -.infinity > right.variant.quality ?? -.infinity }
                let before = a.0 != b.0 ? a.0 < b.0 : a.1.localizedStandardCompare(b.1) == .orderedAscending
                return descending ? !before : before
            }
            .map(\.variant)
    }

    private func sort(by column: Column) {
        if sortColumn == column {
            sortDescending.toggle()
        } else {
            sortColumn = column
            sortDescending = column.isMeasure
        }
    }

    private func hide(_ column: Column) {
        guard columns.count > 1 else { return }
        hiddenColumns = hidden.union([column.rawValue]).sorted().joined(separator: ",")
        if sortColumn == column { sortColumn = .quality; sortDescending = true }
        picked[column] = nil
        least[column] = nil
    }

    @ViewBuilder
    private func menu(for column: Column) -> some View {
        Button("Sort Ascending") { sortColumn = column; sortDescending = false }
        Button("Sort Descending") { sortColumn = column; sortDescending = true }
        if column.isCategory {
            Menu("Show Only") {
                ForEach(offered[column] ?? [], id: \.self) { value in
                    Toggle(value.isEmpty ? "(none)" : value, isOn: showing(value, in: column))
                }
                if picked[column] != nil {
                    Divider()
                    Button("Show All") { picked[column] = nil }
                }
            }
        }
        if column.isMeasure {
            Menu("At Least") {
                ForEach(column == .length ? [50, 1_000, 10_000, 100_000, 1_000_000] : [1, 5, 10, 50, 100, 500],
                        id: \.self) { minimum in
                    Toggle(Coordinates.grouped(minimum), isOn: Binding(get: { least[column] == minimum },
                                                                      set: { least[column] = $0 ? minimum : nil }))
                }
            }
        }
        Divider()
        Button("Hide Column") { hide(column) }.disabled(columns.count == 1)
        if !hidden.isEmpty { Button("Show All Columns") { hiddenColumns = "" } }
    }

    /// A column's values across the file, the commonest first, as many as a
    /// menu holds.
    private func values(of column: Column) -> [String] {
        let counts = Dictionary(model.structuralVariants.map { (key($0, column).1, 1) }, uniquingKeysWith: +)
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(30).map(\.key).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Ticking a value shows only the ticked ones; unticking the last shows all.
    private func showing(_ value: String, in column: Column) -> Binding<Bool> {
        Binding(get: { picked[column]?.contains(value) ?? false },
                set: { on in
                    var values = picked[column] ?? []
                    if on { values.insert(value) } else { values.remove(value) }
                    picked[column] = values.isEmpty ? nil : values
                })
    }

    private var header: some View {
        HStack(spacing: Self.spacing) {
            ForEach(columns, id: \.self) { column in
                HStack(spacing: 1) {
                    Text(column.rawValue)
                    if sortColumn == column { Text(sortDescending ? "▾" : "▴") }
                    if picked[column] != nil || least[column] != nil {
                        Image(systemName: "line.3.horizontal.decrease").font(.ui(size: 7, weight: .bold))
                    }
                }
                .font(.ui(size: 9, weight: .semibold)).lineLimit(1)
                .foregroundStyle(sortColumn == column ? Theme.swiftUIText : Theme.swiftUIDim)
                .frame(width: width(column), alignment: column.isNumber ? .trailing : .leading)
                .contentShape(Rectangle())
                // A click sorts: selectable, it took the click as a selection.
                .textSelection(.disabled)
                .onTapGesture { sort(by: column) }
                .contextMenu { menu(for: column) }
                .help("Click to sort, right-click to sort, filter or hide")
            }
        }
        .padding(.horizontal, Self.inset).padding(.vertical, 5)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.swiftUIGrid).frame(height: 1) }
    }

    private func row(_ variant: StructuralVariant, shaded: Bool) -> some View {
        Button { model.showStructuralVariant(variant) } label: {
            HStack(spacing: Self.spacing) {
                ForEach(columns, id: \.self) { column in
                    cell(variant, column)
                        .frame(width: width(column), alignment: column.isNumber ? .trailing : .leading)
                }
            }
            .padding(.horizontal, Self.inset).frame(height: Self.rowHeight)
            .background(model.activeStructuralVariant == variant ? Theme.swiftUIChipFill
                        : shaded ? Theme.swiftUIGrid.opacity(0.25) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(variant.label) · \(variant.start.place)" + (variant.end.map { " to \($0.place)" } ?? ""))
    }

    @ViewBuilder
    private func cell(_ variant: StructuralVariant, _ column: Column) -> some View {
        switch column {
        case .type:
            Text(variant.kind.rawValue).font(.ui(size: 10, weight: .semibold))
                .foregroundStyle(colour(variant.kind))
        case .chrStart, .chrEnd:
            Text(key(variant, column).1).font(.ui(size: 10, design: .monospaced)).lineLimit(1)
        case .posStart, .posEnd:
            let position = key(variant, column).0
            Text(position > 0 ? Coordinates.format(position - 1) : "").font(.ui(size: 10, design: .monospaced)).lineLimit(1)
        case .length:
            Text(variant.length.map(Coordinates.grouped) ?? "").font(.ui(size: 10, design: .monospaced)).lineLimit(1)
        case .quality:
            Text(variant.quality.map(Variant.whole) ?? "").font(.ui(size: 10, design: .monospaced)).lineLimit(1)
        case .support:
            Text(variant.support.map(String.init) ?? "").font(.ui(size: 10, design: .monospaced)).lineLimit(1)
        case .filter:
            Text(variant.filter).panelNote(size: 9).lineLimit(1).truncationMode(.tail)
        }
    }

    private func offer() {
        offered = Dictionary(uniqueKeysWithValues: Column.allCases.filter(\.isCategory).map { ($0, values(of: $0)) })
    }

    /// The type's colour in the track.
    private func colour(_ kind: StructuralVariant.Kind) -> Color {
        let drawn: Variant.Kind = switch kind {
        case .deletion: .deletion
        case .duplication: .duplication
        case .inversion: .inversion
        case .insertion: .insertion
        case .copyNumber: .copyNumber
        case .translocation, .single: .breakend
        }
        return Color(nsColor: Theme.variant(drawn))
    }

    /// The variant on screen: each end, facing which way, and what the
    /// caller says of the junction.
    /// The variant opened, in full, as its card shows it.
    private func active(_ variant: StructuralVariant) -> some View {
        panelCard(variant.label) {
            StructuralVariantDetails(variant: variant)
            Text("\(Variant.label(quality: variant.quality)) · \(variant.filter)")
                .panelNote(size: 9)
        }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.message = "Choose an SV caller's VCF."
        panel.runOnREX { response in
            if response == .OK, let url = panel.url {
                location = url.path
                model.openVariants(path: url.path)
            }
        }
    }
}
