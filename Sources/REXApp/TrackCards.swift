import SwiftUI
import GBCore
import Perception

/// What a structural variant is, for its card and the SV panel: both ends
/// and which side of each the joined sequence keeps, then what the caller
/// says about it, every INFO field included.
struct StructuralVariantDetails: View {
    let variant: StructuralVariant

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 2) {
            SelectableText(details)
            if !variant.fields.isEmpty {
                DisclosureGroup("All INFO, \(variant.fields.count) fields") {
                    SelectableFields(rows: variant.fields.map { .init(label: $0.key, value: $0.value.isEmpty ? "set" : $0.value) },
                                     labelWidth: 70, labelSize: 9, valueSize: 10, spacing: 1,
                                     labelColour: .secondaryLabelColor, valueColour: .labelColor)
                        .padding(.top, 2)
                }
                .font(.ui(size: 9))
                .padding(.top, 4)
            }
        }
    }

    /// Both ends, and which side of each the kept sequence lies, then what
    /// the caller says of it, as label and value rows.
    private var details: TextBuilder {
        let secondary = NSColor.secondaryLabelColor, value = Fonts.monospaced(10)
        var built = TextBuilder()
        func end(_ label: String, _ breakend: StructuralVariant.Breakend) {
            if built.length > 0 { built.newline() }
            built.paragraph = TextBuilder.paragraph(tabs: [42], indent: 42, after: 2)
            built.add(label + "\t", Fonts.system(9, .semibold), secondary)
            built.add(breakend.place, value, .labelColor, value: true)
            // Which side of the junction the kept sequence lies.
            built.add("  " + (breakend.orientation == 1 ? "keeps left ⟩" : "⟨ keeps right"), Fonts.system(9), secondary)
        }
        func row(_ label: String, _ text: String) {
            built.newline()
            built.paragraph = TextBuilder.paragraph(tabs: [70], indent: 70, after: 2, wrapsWords: text.contains(" "))
            built.add(label + "\t", Fonts.system(9), secondary)
            built.add(text, value, .labelColor, value: true)
        }
        end("FROM", variant.start)
        if let other = variant.end { end("TO", other) }
        if variant.id != "." { row("ID", variant.id) }
        if let length = variant.length { row("Length", "\(Coordinates.grouped(length)) bp") }
        if !variant.homology.isEmpty { row("Homology", variant.homology) }
        if !variant.inserted.isEmpty {
            row("Inserted", variant.inserted.count > 40
                ? "\(variant.inserted.prefix(40))…, \(variant.inserted.count) bp" : variant.inserted)
        }
        if let support = variant.support { row("Support", "\(support) fragments") }
        if let window = variant.field("CIPOS") { row("CIPOS", window) }
        if let window = variant.field("CIEND") { row("CIEND", window) }
        return built
    }
}

/// What clicking a variant says, beside the click, as a gene's card does: a
/// structural one in full, with Open to see its ends; any other, its
/// record's own columns.
struct VariantCard: View {
    let variant: Variant
    let open: () -> Void
    let showInPanel: () -> Void

    /// Where it lies and what it changes, its ID and its mate's.
    private var about: TextBuilder {
        let font = Fonts.monospaced(10)
        var built = TextBuilder()
        built.paragraph = TextBuilder.paragraph(after: 2)
        built.add("\(variant.contig):\(Coordinates.format(variant.start))", font, .labelColor, value: true)
        built.add("  ", font)
        built.add("\(variant.reference) > \(variant.alternate)", font, .labelColor, value: true)
        if variant.name != "." {
            built.newline()
            built.add(variant.name, font, Theme.dimText, value: true)
        }
        if let partner = variant.partner {
            built.newline()
            built.add("Mate ", font, Theme.dimText)
            built.add(partner, font, Theme.dimText, value: true)
        }
        return built
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(variant.label).font(.ui(size: 14, weight: .semibold))
                Text(variant.isPass ? "PASS" : variant.filter)
                    .panelTag(variant.isPass ? Theme.swiftUIHealthy : Theme.swiftUIWarning)
                Spacer(minLength: 8)
                Text(Variant.label(quality: variant.quality)).panelNote()
            }

            if let structural = variant.structural {
                StructuralVariantDetails(variant: structural)
            } else {
                SelectableText(about)
            }

            Divider()
            HStack(spacing: 8) {
                if variant.structural != nil {
                    Button("Open", action: open)
                        .help("See both ends: in one view when they are near, else across the split")
                    Button("Show in SVs", action: showInPanel)
                }
                CopyButton(value: summary, label: "Copy the variant")
                Spacer()
            }
            .uiControlSize(.small)
        }
        .padding(12)
        .frame(width: 330 * Theme.uiScale, alignment: .leading)
    }

    private var summary: String { Self.summary(variant) }

    /// The variant on a line, as Copy puts it, here and in its track's menu.
    static func summary(_ variant: Variant) -> String {
        [variant.label, "\(variant.contig):\(Coordinates.show(variant.start))", variant.name, variant.filter]
            .filter { !$0.isEmpty && $0 != "." }.joined(separator: " ")
    }
}

/// What clicking a feature of a table track says, beside the click: its
/// place and its row, column by column.
struct FeatureCard: View {
    let feature: FeatureTrack.Feature
    let track: String
    /// The heading of the column the label comes from, to say what it is:
    /// a junction's is its orientation, a bare 1 or -1 on its own.
    var labelHeading = ""
    /// The row's columns, by heading, as the table has them.
    let row: [(heading: String, value: String)]
    let pinEnds: () -> Void
    let showInPanel: () -> Void

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.place).font(.ui(size: 14, weight: .semibold))
                Text([labelHeading.isEmpty || feature.label.isEmpty ? feature.label : "\(labelHeading) \(feature.label)",
                      track].filter { !$0.isEmpty }.joined(separator: " · "))
                    .panelNote()
                    .lineLimit(1).truncationMode(.middle)
            }
            ScrollView {
                SelectableFields(rows: row.map { .init(label: $0.heading, value: $0.value) },
                                 labelWidth: 116, labelSize: 9, valueSize: 10, spacing: 1,
                                 labelColour: .secondaryLabelColor, valueColour: .labelColor)
            }
            .frame(maxHeight: 220 * Theme.uiScale)
            Divider()
            HStack(spacing: 8) {
                Button(feature.isPoint ? "Pin a Line Here" : "Pin Its Ends", action: pinEnds)
                    .help("A line down every track at its \(feature.isPoint ? "place" : "start and end")")
                Button("Show in Tracks", action: showInPanel)
                CopyButton(value: row.map(\.value).joined(separator: "\t"), label: "Copy the row")
                Spacer()
            }
            .uiControlSize(.small)
        }
        .padding(12)
        .frame(width: 330 * Theme.uiScale, alignment: .leading)
    }
}

extension FeatureTrack.Feature {
    /// Where it lies, a position or a range.
    @MainActor var place: String {
        isPoint ? "\(contig):\(Coordinates.format(start))" : Locus(contig: contig, start: start, end: end).displayString
    }
}
