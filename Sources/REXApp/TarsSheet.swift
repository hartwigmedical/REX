import SwiftUI
import GBCore
import Perception

/// What bwa-mem2 makes of the selected read, alone against the genome as for
/// DNA, or against the genome with transcripts and then lifted to the genome
/// by TARS, as for RNA: each a button of its own in the Read pane. It says
/// which reference, index and sidecar a run used, and where indexes are
/// looked for, which can be changed here.
struct TarsSheet: View {
    @Perception.Bindable var model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var minimumScore = TarsRun.Route.bwaTars.minimumScore
    @State private var xaLimit = TarsRun.Route.bwaTars.xaLimit

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        SheetFrame(title: "Align Read", onClose: { dismiss() }, header: {
                Text(model.realignRoute.rawValue)
                    .panelTag(Theme.swiftUIText)
                    .tourTarget("realignRoute")
                    .help(model.realignRoute == .bwa ? "bwa-mem2 alone against the genome, as DNA reads are aligned"
                          : "bwa-mem2 against the genome with transcripts and then TARS, as RNA reads are")
                if !model.isRunningTars, case .success(let result)? = model.tarsOutcome {
                    CopyButton(value: result.report(readName: model.tarsRead ?? ""),
                               label: "Both outputs as text, as laid out here, and the commands run",
                               title: "Copy All")
                }
            }, content: {
            if let name = model.tarsRead {
                SelectableText(.value(name, Fonts.monospaced(11), .secondaryLabelColor))
                    .namesASample()
            }

            setup

            if model.isRunningTars {
                HStack(spacing: 10) {
                    StatusBadge(state: .working(nil))
                    TimelineView(.periodic(from: .now, by: 0.25)) { context in
                        Text(model.tarsProgress?.line(at: context.date)
                             ?? (model.realignRoute == .bwa ? "Aligning to the genome…" : "Aligning, then lifting to the genome…"))
                            .panelNote(size: 11)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if let outcome = model.tarsOutcome {
                switch outcome {
                case .success(let result):
                    // A read can list dozens of XA places, which would push the
                    // dialog off the screen.
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(result.sections.enumerated()), id: \.offset) { index, section in
                                // What TARS left out is said, where it was simply missing.
                                records(section.title, section.records,
                                        note: index == 1 ? result.notLifted.map { "Not in TARS's output: \($0), which bwa-mem2 wrote." }
                                                         : nil)
                            }
                        }
                    }
                    .frame(maxHeight: 560 * Theme.uiScale)
                    Text(String(format: "%.1f s", result.elapsedSeconds))
                        .panelNote()
                        .help(result.commands.joined(separator: "\n"))
                case .failure(let error):
                    HStack(spacing: 10) {
                        StatusBadge(state: .failed)
                        Text(String(describing: error))
                            .panelNote(size: 11)
                            .fixedSize(horizontal: false, vertical: true)
                            .namesASample()
                    }
                }
            }

            }, footer: {
            HStack(spacing: 6) {
                // Once a run is done, the same read again with other settings.
                if model.tarsOutcome != nil, !model.isRunningTars {
                    Text("\(ranAligner)  -T").font(.ui(size: 11, design: .monospaced))
                    TextField("\(model.realignRoute.minimumScore)", value: $minimumScore, format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 44 * Theme.uiScale)
                        .help("Minimum score to output an alignment; the pipeline uses \(model.realignRoute.minimumScore)")
                    Text("-h").font(.ui(size: 11, design: .monospaced))
                    TextField("\(model.realignRoute.xaLimit)", value: $xaLimit, format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 44 * Theme.uiScale)
                        .help("Most places listed in XA; the pipeline uses \(model.realignRoute.xaLimit)")
                    Button("Run Again") { model.rerunTars(minimumScore: minimumScore, xaLimit: xaLimit) }
                }
            }
            })
        .onAppear {
            minimumScore = model.realignRoute.minimumScore
            xaLimit = model.realignRoute.xaLimit
        }
    }

    /// What the run aligned with, the reference, where its bwa-mem2 index was
    /// and for TARS the contig sidecar, and the index folder, to change. A run
    /// that found no index offers to build one.
    @ViewBuilder private var setup: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !model.isRunningTars, case .success(let result)? = model.tarsOutcome {
                if let reference = result.reference {
                    setupLine("Reference", (reference as NSString).lastPathComponent, help: reference)
                }
                if let sidecar = result.sidecar {
                    setupLine("Sidecar", (sidecar as NSString).lastPathComponent, help: sidecar)
                }
            }
            HStack(spacing: 6) {
                // Where the index was is known once a run has found it.
                if !model.isRunningTars, case .success(let result)? = model.tarsOutcome, let index = result.index {
                    setupLine("Index", "\(result.aligner.rawValue), \(index.place.rawValue)", help: index.prefix)
                } else {
                    Text("Index").font(.ui(size: 10, weight: .medium))
                }
                Spacer()
            }
            // Locked to the pipeline's index: downloaded here, once, then
            // Run Again. Nothing to choose or build.
            if !model.isRunningTars, case .failure(let error)? = model.tarsOutcome,
               let spec = (error as? TarsRun.Problem)?.download {
                AlignerIndexRow(spec: spec)
            }
        }
    }

    /// The aligner the last run used, as its own command names it.
    private var ranAligner: String {
        if case .success(let result)? = model.tarsOutcome { return result.aligner.rawValue }
        return Realigner.Tool.bwaMem2.rawValue
    }

    private func setupLine(_ label: String, _ value: String, help: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.ui(size: 10, weight: .medium))
            Text(value).panelNote(size: 10).cutShort(.middle).help(help)
        }
    }

    private func records(_ title: String, _ lines: [String], note: String? = nil) -> some View {
        let records = lines.compactMap(TarsRun.Record.init)
        let listing = records.filter { !$0.alternatives.isEmpty }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).panelHeading()
                Spacer()
                CopyButton(value: lines.joined(separator: "\n"), label: "Copy as SAM")
            }
            if let note {
                Text(note).panelNote()
            }
            if records.isEmpty {
                Text("No records").panelNote(size: 11)
            } else {
                // The records one text, so a drag takes several, XA places and all.
                SelectableText(Self.text(records)) { index in
                    if listing.indices.contains(index) {
                        let places = listing[index].alternatives
                        CopyButton(value: places.map {
                            "\($0.contig)\t\($0.isReverse ? "-" : "+")\t\($0.position)\t\($0.cigar)\t\($0.editDistance ?? 0)"
                        }.joined(separator: "\n"), label: "Copy the \(places.count) XA places as TSV")
                    }
                }
            }
        }
        .padding(10)
        .cardChrome()
    }

    /// Each record in brief: which of the pair and what kind, where, how,
    /// its tags on a line below, and each place its XA lists as a line of
    /// its own, a copy button for them beside the first.
    private static func text(_ records: [TarsRun.Record]) -> TextBuilder {
        let main = Fonts.monospaced(11), small = Fonts.monospaced(9), places = Fonts.monospaced(10)
        let primary = NSColor.labelColor, secondary = NSColor.secondaryLabelColor
        var built = TextBuilder()
        for (index, record) in records.enumerated() {
            if index > 0 { built.newline() }
            built.paragraph = TextBuilder.paragraph(tabs: [30, 136, 336, 560], before: index > 0 ? 6 : 0, after: 1)
            built.add(record.mate, main, primary, value: true)
            built.add("\t", main)
            built.add(record.kind, main, primary, value: true)
            built.add("\t", main)
            built.add(record.place, main, primary, value: true)
            built.add("\t", main)
            built.addCigars(record.cigar, main, primary)
            built.add("\t", main)
            built.add("MAPQ \(record.mappingQuality)", main, secondary, value: true)
            if !record.otherTags.isEmpty {
                built.newline()
                built.paragraph = TextBuilder.paragraph(after: 1)
                let help = record.otherTags.joined(separator: "\n")
                for (number, tag) in record.readableTags.enumerated() {
                    if number > 0 { built.add(" · ", small, secondary, help: help) }
                    let range = built.add(tag, small, secondary, value: true, help: help)
                    built.mark(range)
                }
            }
            for (number, place) in record.alternatives.enumerated() {
                built.newline()
                built.paragraph = TextBuilder.paragraph(tabs: [56, 216, 236, 346], indent: 30, firstIndent: 30,
                                                        before: number == 0 ? 2 : 0, after: 1)
                let start = built.length
                built.add("XA", places, secondary)
                built.add("\t", places)
                built.add(place.place, places, primary, value: true)
                built.add("\t", places)
                built.add(place.isReverse ? "-" : "+", places, primary, value: true)
                built.add("\t", places)
                built.addCigars(place.cigar, places, primary)
                built.add("\t", places)
                built.add(place.editDistance.map { "NM \($0)" } ?? "", places, secondary, value: true)
                if number == 0 { built.pin(NSRange(location: start, length: built.length - start)) }
            }
        }
        return built
    }
}
