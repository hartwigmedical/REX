import SwiftUI
import AppKit
import GBCore
import Perception

/// Makes a track from any TSV whose rows name places on the genome, as a
/// pivot table is made: read the table, pick the columns that place a row
/// and the one that labels it, in a sheet, then add it beneath the others.
/// A feature clicked in its track shows its whole row here.
struct TrackGeneratorPanel: View {
    @Perception.Bindable var model: BrowserModel
    /// Where the table comes from, as typed or chosen.
    @State private var location = ""

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        PanelFrame(title: "Tracks", trailing: { Button("Open...") { open() }.uiControlSize(.small) }) {
            // Worded and trimmed as the SV and Fusions panels' boxes are.
            TextField("Or paste a gs://, s3://, https:// or file path", text: $location)
                .textFieldStyle(.roundedBorder).font(.ui(size: 11, design: .monospaced))
                .onSubmit { model.stageFeatureTable(path: location.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .help("A TSV, CSV or BED whose rows name places, such as Esvee's junctions. A gs:// or s3:// one is read with your gcloud or AWS login.")

            LoadedFiles(files: model.loadedTableFiles)

            if let selected = model.selectedFeature, let track = model.featureTrack(selected.track) {
                let values = track.values(of: selected.feature)
                let feature = selected.feature
                let place = "\(feature.contig):\(Coordinates.grouped(feature.start + 1))"
                    + (feature.isPoint ? "" : "-\(Coordinates.grouped(feature.end))")
                panelCard(feature.label.isEmpty ? place : "\(place) · \(feature.label)",
                          copyValue: values.map { "\($0.column)\t\($0.value)" }.joined(separator: "\n")) {
                    SelectableFields(rows: values.map { .init(label: $0.column, value: $0.value) })
                }
            }

            Text("Give a table above, or Open one on this Mac, then pick what places and labels its rows.")
                .panelNote()

        }
        // Loading a table is done once, so its layout is a sheet that goes
        // when the track is made, not a form that stayed in the panel.
        .sheet(isPresented: Binding(get: { model.stagedTable != nil },
                                    set: { if !$0 { model.clearStagedTable() } })) {
            WithPerceptionTracking {
                if let table = model.stagedTable { TableSheet(model: model, table: table) }
            }
        }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.message = "Choose a TSV, CSV or BED whose rows name places on the genome."
        panel.runOnREX { response in
            if response == .OK, let url = panel.url {
                location = url.path
                model.stageFeatureTable(path: url.path)
            }
        }
    }
}

/// The pivot: which column is which, how it counts, and what three rows come
/// to, before the track is made.
private struct TableSheet: View {
    let model: BrowserModel
    let table: FeatureTable
    /// The columns picked, first guessed from the header.
    @State private var layout: FeatureLayout
    @State private var name: String

    init(model: BrowserModel, table: FeatureTable) {
        self.model = model
        self.table = table
        _layout = State(initialValue: FeatureLayout.guess(for: table)
                        ?? FeatureLayout(contig: 0, start: min(1, max(0, table.columns.count - 1))))
        _name = State(initialValue: table.name)
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        SheetFrame(title: "Make a track of \(table.name)", width: 460, onClose: { model.clearStagedTable() }) {
            Text("\(Coordinates.grouped(table.rows.count)) rows, \(table.columns.count) columns. Chromosome and "
                 + "start place each row; an end makes it a range rather than a point. The label is drawn "
                 + "beside each, and a click shows the whole row.")
                .panelNote()
                .fixedSize(horizontal: false, vertical: true)
            column("CHROMOSOME", Binding(get: { layout.contig }, set: { layout.contig = $0 ?? layout.contig }),
                   in: table, optional: false)
            column(layout.end == nil ? "POSITION" : "START",
                   Binding(get: { layout.start }, set: { layout.start = $0 ?? layout.start }), in: table, optional: false)
            column("END", $layout.end, in: table, optional: true)
            column("LABEL", $layout.label, in: table, optional: true)
            headedRow("COORDINATES") {
                Picker("", selection: $layout.zeroBased) {
                    Text("From 1, as SAM and VCF").tag(false)
                    Text("From 0, as BED").tag(true)
                }
                .labelsHidden().uiControlSize(.small)
            }
            ForEach(Array(table.rows.prefix(3).enumerated()), id: \.offset) { _, row in
                Text(preview(row)).panelNote(size: 10, design: .monospaced)
                    .cutShort()
            }
            TextField("Track name", text: $name).textFieldStyle(.roundedBorder).font(.ui(size: 11))
        } actions: {
            Button("Add Track") { model.addFeatureTrack(layout: layout, name: name) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func column(_ title: String, _ selection: Binding<Int?>, in table: FeatureTable, optional: Bool) -> some View {
        headedRow(title) {
            Picker("", selection: selection) {
                if optional { Text(title == "END" ? "None, a point" : "None").tag(Int?.none) }
                ForEach(Array(table.columns.enumerated()), id: \.offset) { index, name in
                    Text(name).tag(Int?.some(index))
                }
            }
            .labelsHidden().uiControlSize(.small)
        }
    }

    /// A row as the layout places it: chr:start-end label.
    private func preview(_ row: [String]) -> String {
        func field(_ column: Int?) -> String { column.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? "" }
        let place = "\(field(layout.contig)):\(field(layout.start))" + (layout.end.map { "-\(field($0))" } ?? "")
        return layout.label.map { "\(place)  \(field($0))" } ?? place
    }
}
