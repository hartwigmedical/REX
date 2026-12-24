import SwiftUI
import AppKit
import UniformTypeIdentifiers
import GBCore
import Perception

/// Fusions from an Isofox file, each opened across the split: its up
/// breakend on the left, its down on the right, and the fragments that reach
/// both picked out in each BAM open.
struct FusionPanel: View {
    @Perception.Bindable var model: BrowserModel
    @State private var search = ""
    /// Every fusion to start with, as the SV table starts; PASS narrows.
    @State private var passingOnly = false
    /// Where the fusions come from, as typed or chosen.
    @State private var location = ""
    /// A fusion being made up by hand: each end's gene, place and way it faces.
    @State private var making = false
    @State private var made = (upGene: "", upPlace: "", upOrientation: 1, downGene: "", downPlace: "", downOrientation: -1)

    /// A file of every candidate runs to tens of thousands of rows.
    private static let listed = 500

    private var shown: [IsofoxFusion] {
        // One made up here is shown whatever the filters say of it.
        model.fusions.filter { (!passingOnly || $0.isPassing || $0.isFabricated) && $0.matches(search, base: Coordinates.base) && passes($0) }
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Fusions",
                   trailing: { HStack(spacing: 6) {
                       Button("New...") { making.toggle() }.uiControlSize(.small).tourTarget("fusionsNew")
                           .help("Make up a fusion to look for in the BAMs")
                       Button("Open...") { open() }.uiControlSize(.small)
                   } }) {
            if making { newFusion }

            TextField("Or paste a gs://, s3://, https:// or file path", text: $location)
                .textFieldStyle(.roundedBorder).font(.ui(size: 11, design: .monospaced))
                .onSubmit { model.loadFusions(path: location.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .help("An Isofox fusions.tsv or pass_fusions.tsv. A gs:// or s3:// one is read with your gcloud or AWS login.")
                .tourTarget("fusionsFile")

            LoadedFiles(files: model.loadedFusionFiles)

            if let fusion = model.activeFusion { active(fusion) }

            if model.fusions.isEmpty {
                Text("Give an Isofox fusions.tsv or pass_fusions.tsv above, or Open one on this Mac.")
                    .panelNote()
            } else {
                let shown = shown
                HStack(spacing: 6) {
                    TextField("Gene, chr, chr:pos or chr:start-end", text: $search)
                        .textFieldStyle(.roundedBorder).font(.ui(size: 11))
                        .help("A gene, a chromosome, a fusion end within a kilobase of chr:pos, or one in chr:start-end")
                    Toggle("PASS", isOn: $passingOnly).toggleStyle(ChipToggleStyle()).fixedSize()
                        .help("Only fusions that pass Isofox's filters")
                        .tourTarget("fusionsPassing")
                }
                Text("\(shown.count) of \(model.fusions.count)"
                     + (shown.count > Self.listed ? ", the first \(Self.listed) listed" : ""))
                    .panelNote(size: 9)
                if !hidden.isEmpty {
                    Button("\(hidden.count) column\(hidden.count == 1 ? "" : "s") hidden · show all") {
                        hiddenColumns = ""
                    }
                    .buttonStyle(.plain).panelNote(size: 9)
                    .tourTarget("fusionsShowAll")
                }
                if filterCount > 0 {
                    Button("\(filterCount) column filter\(filterCount == 1 ? "" : "s") · clear") {
                        picked = [:]
                        least = [:]
                    }
                    .buttonStyle(.plain).panelNote(size: 9)
                    .tourTarget("fusionsClearFilters")
                }
                // Wider than the panel, the table scrolls sideways, and the
                // fusion keeps a width it can be read at.
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        header
                        LazyVStack(spacing: 0) {
                            ForEach(Array(sorted(shown).prefix(Self.listed).enumerated()), id: \.element.id) { index, fusion in
                                row(fusion, shaded: index % 2 == 1)
                            }
                        }
                    }
                    .frame(width: tableWidth)
                    .cardChrome()
                }
                // Only a real change: a width that moved with the table
                // would lay the window out again and again.
                .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
                    if abs(width - available) >= 1 { available = width }
                }
            }
        }
    }

    // MARK: - Table

    /// A column of the table. All but the genes have a width of their own;
    /// the genes share what is left. In this order the pair and its support
    /// come in view first, the places last: after both ends, the TOTAL it
    /// sorts by was never in view.
    enum Column: String, CaseIterable {
        case geneUp = "GENE UP", geneDown = "GENE DOWN"
        case total = "TOTAL", split = "SPLIT", realigned = "REALN", discordant = "DISC"
        /// Each end's junction as Isofox types it: KNOWN, CANONICAL or UNKNOWN.
        case junctionUp = "JUNC UP", junctionDown = "JUNC DOWN"
        case sv = "SV", known = "KNOWN", filter = "FILTER"
        case chrUp = "CHR UP", posUp = "POS UP", chrDown = "CHR DOWN", posDown = "POS DOWN"

        var isCount: Bool { [.split, .realigned, .discordant, .total].contains(self) }
        var isNumber: Bool { isCount || self == .posUp || self == .posDown }
        var isGene: Bool { self == .geneUp || self == .geneDown }
        /// Few enough values to pick among.
        var isCategory: Bool { [.chrUp, .chrDown, .junctionUp, .junctionDown, .sv, .known, .filter].contains(self) }

        /// Interface size times as wide, as their text is.
        var width: CGFloat {
            let width: CGFloat = switch self {
            case .geneUp, .geneDown: 0
            case .chrUp, .chrDown: 58
            case .posUp, .posDown: 70
            case .known: 72
            case .filter, .junctionUp, .junctionDown: 64
            case .total: 40
            default: 34
            }
            return width * Theme.uiScale
        }
    }

    @State private var sortColumn: Column = .total
    @State private var sortDescending = true
    /// Columns hidden, remembered between launches.
    @AppStorage("fusionHiddenColumns", store: Tour.defaults) private var hiddenColumns = ""
    @State private var available: CGFloat = 0
    /// Per column, the values shown when some are picked, and for a count the
    /// least shown. Set from a heading's menu, and not kept between launches.
    @State private var picked: [Column: Set<String>] = [:]
    @State private var least: [Column: Int] = [:]

    private static let spacing: CGFloat = 9
    private static let inset: CGFloat = 8
    private static var geneMinimum: CGFloat { 64 * Theme.uiScale }

    private var hidden: Set<String> { Set(hiddenColumns.split(separator: ",").map(String.init)) }
    private var columns: [Column] { Column.allCases.filter { !hidden.contains($0.rawValue) } }

    private var geneWidth: CGFloat {
        let genes = columns.filter(\.isGene).count
        let fixed = columns.reduce(0) { $0 + $1.width } + Self.spacing * CGFloat(columns.count - 1) + Self.inset * 2
        return genes == 0 ? 0 : max(Self.geneMinimum, (available - fixed) / CGFloat(genes))
    }

    private var tableWidth: CGFloat {
        columns.reduce(0) { $0 + width($1) } + Self.spacing * CGFloat(columns.count - 1) + Self.inset * 2
    }

    private func width(_ column: Column) -> CGFloat { column.isGene ? geneWidth : column.width }

    /// A line down the middle of each gap between columns, header and rows
    /// alike, so a number set right never runs into the name set left beside it.
    private var columnLines: some View {
        let edges = columns.dropLast().reduce(into: [CGFloat]()) { edges, column in
            edges.append((edges.last.map { $0 + Self.spacing } ?? Self.inset) + width(column))
        }
        return Canvas { context, size in
            for edge in edges {
                let x = (edge + Self.spacing / 2).rounded(.down)
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(Theme.swiftUIGrid))
            }
        }
        .allowsHitTesting(false)
    }

    private func hide(_ column: Column) {
        // One column stays, so there is always something to show the rest from.
        guard columns.count > 1 else { return }
        hiddenColumns = (hidden.union([column.rawValue])).sorted().joined(separator: ",")
        if sortColumn == column { sortColumn = .total; sortDescending = true }
        picked[column] = nil
        least[column] = nil
    }

    private var filterCount: Int { picked.count + least.count }

    private func passes(_ fusion: IsofoxFusion) -> Bool {
        picked.allSatisfy { column, values in values.contains(key(fusion, column).1) }
            && least.allSatisfy { column, minimum in key(fusion, column).0 >= minimum }
    }

    /// What a heading's right click offers: its sort either way, the values
    /// to show when it has few, a least count when it counts, and hiding.
    @ViewBuilder
    private func menu(for column: Column) -> some View {
        Button("Sort Ascending") { sortColumn = column; sortDescending = false }
        Button("Sort Descending") { sortColumn = column; sortDescending = true }
        if column.isCategory {
            Menu("Show Only") {
                ForEach(values(of: column), id: \.self) { value in
                    Toggle(value.isEmpty ? "(none)" : value, isOn: showing(value, in: column))
                }
                if picked[column] != nil {
                    Divider()
                    Button("Show All") { picked[column] = nil }
                }
            }
        }
        if column.isCount {
            Menu("At Least") {
                ForEach([1, 2, 5, 10, 20, 50], id: \.self) { minimum in
                    Toggle("\(minimum)", isOn: Binding(get: { least[column] == minimum },
                                                       set: { least[column] = $0 ? minimum : nil }))
                }
            }
        }
        Divider()
        Button("Hide Column") { hide(column) }.disabled(columns.count == 1)
        if !hidden.isEmpty { Button("Show All Columns") { hiddenColumns = "" } }
    }

    /// A column's values across the file, most of them first, as few as a
    /// menu can hold.
    private func values(of column: Column) -> [String] {
        let counts = Dictionary(model.fusions.map { (key($0, column).1, 1) }, uniquingKeysWith: +)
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

    private func sort(by column: Column) {
        if sortColumn == column {
            sortDescending.toggle()
        } else {
            // Counts biggest first, names and places from the start.
            sortColumn = column
            sortDescending = column.isCount
        }
    }

    private func key(_ fusion: IsofoxFusion, _ column: Column) -> (Int, String) {
        switch column {
        case .geneUp: (0, name(fusion.up))
        case .chrUp: (0, fusion.up.chromosome)
        case .posUp: (fusion.up.position, "")
        case .geneDown: (0, name(fusion.down))
        case .chrDown: (0, fusion.down.chromosome)
        case .posDown: (fusion.down.position, "")
        case .sv: (0, fusion.svType)
        case .split: (fusion.split, "")
        case .realigned: (fusion.realigned, "")
        case .discordant: (fusion.discordant, "")
        case .total: (fusion.total, "")
        case .junctionUp: (0, fusion.up.junctionType)
        case .junctionDown: (0, fusion.down.junctionType)
        case .known: (0, fusion.knownType)
        case .filter: (0, fusion.filter)
        }
    }

    /// By the column chosen, ties most supported first.
    private func sorted(_ fusions: [IsofoxFusion]) -> [IsofoxFusion] {
        fusions.sorted { left, right in
            let (a, b) = (key(left, sortColumn), key(right, sortColumn))
            guard a != b else { return left.total > right.total }
            let before = a.0 != b.0 ? a.0 < b.0 : a.1.localizedStandardCompare(b.1) == .orderedAscending
            return sortDescending ? !before : before
        }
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
                .tourTarget("fusionColumn:\(column)")
            }
        }
        .padding(.horizontal, Self.inset).padding(.vertical, 5)
        .overlay { columnLines }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.swiftUIGrid).frame(height: 1) }
    }

    private func row(_ fusion: IsofoxFusion, shaded: Bool) -> some View {
        Button { model.showFusion(fusion) } label: {
            HStack(spacing: Self.spacing) {
                ForEach(columns, id: \.self) { column in
                    cell(fusion, column)
                        .frame(width: width(column), alignment: column.isNumber ? .trailing : .leading)
                }
            }
            .padding(.horizontal, Self.inset).padding(.vertical, 3)
            .background(model.activeFusion == fusion ? Theme.swiftUIChipFill
                        : shaded ? Theme.swiftUIGrid.opacity(0.25) : Color.clear)
            .overlay { columnLines }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(title(fusion)) · \(counts(fusion)) · \(fusion.filter)")
    }

    @ViewBuilder
    private func cell(_ fusion: IsofoxFusion, _ column: Column) -> some View {
        switch column {
        case .geneUp, .geneDown:
            Text(key(fusion, column).1)
                .font(.ui(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle)
        case .chrUp, .chrDown:
            Text(key(fusion, column).1).font(.ui(size: 10, design: .monospaced)).lineLimit(1)
        case .posUp, .posDown:
            Text(Coordinates.format(key(fusion, column).0 - 1)).font(.ui(size: 10, design: .monospaced)).lineLimit(1)
        case .junctionUp, .junctionDown, .sv, .known, .filter:
            Text(key(fusion, column).1)
                .panelNote(size: 9).lineLimit(1).truncationMode(.tail)
        default:
            let count = key(fusion, column).0
            Text("\(count)")
                .font(.ui(size: 11, weight: column == .total ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(count == 0 ? Theme.swiftUIDim : Theme.swiftUIText)
        }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.message = "Choose an Isofox fusions.tsv or pass_fusions.tsv."
        panel.allowedContentTypes = [.tabSeparatedText, .commaSeparatedText]
        panel.runOnREX { response in
            if response == .OK, let url = panel.url {
                location = url.path
                model.loadFusions(path: url.path)
            }
        }
    }

    /// Each end of a fusion to make up: its gene, if any, where it is, and
    /// which side of the junction it keeps.
    private var newFusion: some View {
        panelCard("New fusion", info: "Made up here, not called by Isofox. It is listed as MADE and opened across the split, and each BAM's fragments reaching both ends are counted as for a called one.") {
            end("UP", gene: $made.upGene, place: $made.upPlace, orientation: $made.upOrientation)
            end("DOWN", gene: $made.downGene, place: $made.downPlace, orientation: $made.downOrientation)
            // Said as it is typed, once something unreadable is, and Add waits
            // for both ends: it said what was wrong only once pressed.
            let unreadable = [made.upPlace, made.downPlace].contains { !$0.isEmpty && Self.place($0) == nil }
            if unreadable {
                Text("Give each end as chr:position, as chr2:42,296,000.")
                    .panelNote(size: 9)
            }
            HStack {
                Spacer()
                Button("Cancel") { making = false }.uiControlSize(.small)
                Button("Add") { addMade() }.uiControlSize(.small).keyboardShortcut(.defaultAction)
                    .disabled(Self.place(made.upPlace) == nil || Self.place(made.downPlace) == nil)
            }
        }
    }

    private func end(_ label: String, gene: Binding<String>, place: Binding<String>, orientation: Binding<Int>) -> some View {
        headedRow(label, width: 36) {
            TextField("gene", text: gene).textFieldStyle(.roundedBorder).font(.ui(size: 11)).frame(width: 70 * Theme.uiScale)
            // Short enough to show whole: the example was cut to chr2:42,296.
            TextField("chr:position", text: place).textFieldStyle(.roundedBorder)
                .font(.ui(size: 11, design: .monospaced))
            Picker("", selection: orientation) {
                Text("keeps left ⟩").tag(1)
                Text("⟨ keeps right").tag(-1)
            }
            .labelsHidden().uiControlSize(.small).fixedSize()
        }
    }

    /// An end typed as chr:position, its commas allowed, or nil.
    private static func place(_ text: String) -> (String, Int)? {
        let cleaned = text.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard let colon = cleaned.lastIndex(of: ":"), let position = Int(cleaned[cleaned.index(after: colon)...]),
              position > 0, colon != cleaned.startIndex else { return nil }
        return (String(cleaned[..<colon]), position)
    }

    private func addMade() {
        guard let up = Self.place(made.upPlace), let down = Self.place(made.downPlace) else { return }
        making = false
        model.addFabricatedFusion(up: (made.upGene, up.0, up.1, made.upOrientation),
                                  down: (made.downGene, down.0, down.1, made.downOrientation))
    }

    private func title(_ fusion: IsofoxFusion) -> String {
        "\(name(fusion.up)) → \(name(fusion.down))"
    }

    /// The gene, or where the breakend is when no gene is named.
    private func name(_ breakend: IsofoxFusion.Breakend) -> String {
        breakend.gene.isEmpty ? "\(breakend.chromosome):\(Coordinates.format(breakend.position - 1))" : breakend.gene
    }

    private func counts(_ fusion: IsofoxFusion) -> String {
        "split \(fusion.split) · realigned \(fusion.realigned) · discordant \(fusion.discordant)"
    }

    /// The fusion on screen: each breakend as Isofox has it, its counts, and
    /// what each BAM open holds for it.
    private func active(_ fusion: IsofoxFusion) -> some View {
        panelCard(title(fusion)) {
            breakend("UP", fusion.up, supported: fusion.split + fusion.realigned)
            breakend("DOWN", fusion.down, supported: fusion.split + fusion.realigned)
            Text(counts(fusion) + " · \(fusion.total) in all" + (fusion.isPassing ? "" : " · \(fusion.filter)"))
                .panelNote()
                .fixedSize(horizontal: false, vertical: true)

            if model.fusionSupport.isEmpty {
                Text("Finding the fragments that reach both breakends...")
                    .panelNote()
            }
            ForEach(model.sources) { source in
                WithPerceptionTracking {
                    if let found = model.fusionSupport[source.id] {
                        Text("\(source.fileName): \(found) fragment\(found == 1 ? "" : "s") here reach both breakends")
                            .font(.ui(size: 10)).cutShort(.middle, lines: 2)
                            .namesASample()
                            .help("Fragments with a read in both halves: split reads, discordant pairs and reads spliced across. Isofox's realigned fragments sit on one side only, so are not among them.")
                    }
                }
            }

            if let read = fusion.readId {
                HStack(spacing: 6) {
                    // Whole, on a line of its own, and selected as the Read
                    // pane's values are: cut short, a click drew it whole
                    // over the buttons beside it.
                    SelectableText(.value(read, Fonts.monospaced(10)))
                        .tourTarget("fusionRead")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CopyButton(value: read, label: "Copy read name")
                }
                // Lit among the fusion's fragments is not pinned.
                let pinned = model.isPinned(read)
                Button(pinned ? "Unpin read" : "Pin read") {
                    if pinned { model.clearFocus() } else { model.focus(onReadNamed: read, at: nil) }
                }
                .uiControlSize(.small)
                .help(pinned ? "Lets the read go back to its place in the pile"
                             : "Pins the read Isofox took this fusion from, as searching it does")
                .tourTarget("fusionPin")
            }
        }
    }

    private func breakend(_ label: String, _ breakend: IsofoxFusion.Breakend, supported: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(label).panelHeading()
                    .frame(width: 36 * Theme.uiScale, alignment: .leading)
                Text(breakend.gene.isEmpty ? "no gene" : breakend.gene).font(.ui(size: 11, weight: .medium))
                Text("\(breakend.chromosome):\(Coordinates.format(breakend.position - 1))")
                    .font(.ui(size: 10, design: .monospaced))
                Spacer()
            }
            // Isofox's allele frequency: (split + realigned) / coverage.
            let frequency = breakend.coverage > 0
                ? String(format: "AF %.3f", Double(supported) / Double(breakend.coverage)) : "AF -"
            // Named, where KNOWN alone read as the fusion's known type. A file
            // without junction types left the line starting with a ·.
            Text([breakend.junctionType.isEmpty ? "" : "junction \(breakend.junctionType)",
                  "orientation \(breakend.orientation)", "coverage \(breakend.coverage)",
                  frequency, "anchor \(breakend.maxAnchor)"].filter { !$0.isEmpty }.joined(separator: " · "))
                .panelNote(size: 9).padding(.leading, 42)
        }
    }
}
