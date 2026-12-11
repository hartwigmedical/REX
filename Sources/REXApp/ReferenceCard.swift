import SwiftUI
import AppKit
import GBCore
import Perception

/// The empty window's card for the reference genome: whether REX has one, and a folder to find it in.
struct ReferenceCard: View {
    let model: BrowserModel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        if model.showsReferenceCard {
            panelCard("Reference genome") {
                found
                if let folder = model.referenceSearchFolder {
                    HStack(spacing: 6) {
                        ThinkingOrb(state: .searching, size: 12)
                        Text("Looking in \(Self.name(folder))…")
                            .panelNote()
                            .cutShort(.middle)
                            .namesASample()
                    }
                } else {
                    HStack(spacing: 8) {
                        Button("Choose Folder…") { chooseReferenceFolder(for: model) }
                            .buttonStyle(ChipButtonStyle()).fixedSize()
                            .tourTarget("reference:choose")
                        Text("the folder it sits in, or any folder above it")
                            .panelNote()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let result = model.referenceSearchResult {
                        if result.candidates.count > 1 {
                            candidates(result.candidates)
                        } else if result.reference.path == nil {
                            missed(result)
                        }
                    }
                }
                if model.referencePathInUse.isEmpty {
                    HStack(spacing: 8) {
                        Text("Don't have it?").panelNote()
                        CopyButton(value: ResourcePaths.downloadCommands,
                                   label: "Copy the commands that download it", title: "Copy Commands")
                    }
                }
            }
            .frame(width: 340 * Theme.uiScale)
            .task(id: model.referencePathInUse.isEmpty) {
                while model.referencePathInUse.isEmpty, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    model.lookForReference()
                }
            }
        }
    }

    private var found: some View {
        let path = model.referencePathInUse
        return HStack(spacing: 6) {
            Image(systemName: path.isEmpty ? "xmark.circle.fill" : "checkmark.circle.fill")
                .font(.ui(size: 11))
                .foregroundStyle(path.isEmpty ? Theme.swiftUIWarning : Theme.swiftUIHealthy)
            Text(path.isEmpty ? "None found" : Self.name(path))
                .font(.ui(size: 11, design: path.isEmpty ? .default : .monospaced))
                .foregroundStyle(path.isEmpty ? Theme.swiftUIWarning : Theme.swiftUIText)
                .cutShort(.middle)
                .help(path)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func candidates(_ list: [ResourcePaths.Found.Candidate]) -> some View {
        Text("\(list.count) genomes there. Use the one your BAMs were aligned to; REX keeps one for each build.")
            .panelNote()
            .fixedSize(horizontal: false, vertical: true)
        ForEach(list) { candidate in
            WithPerceptionTracking {
                HStack(spacing: 6) {
                    Text("GRCh\(candidate.build)").panelTag(Theme.swiftUIChipText)
                    Text(Self.name(candidate.path))
                        .font(.ui(size: 10, design: .monospaced)).foregroundStyle(Theme.swiftUIText)
                        .cutShort(.middle)
                        .help(candidate.path)
                    Spacer(minLength: 4)
                    if candidate.path == model.referencePathInUse {
                        Image(systemName: "checkmark").font(.ui(size: 10)).foregroundStyle(Theme.swiftUIHealthy)
                            .accessibilityLabel("In use")
                    } else {
                        Button("Use") { model.loadReference(path: candidate.path) }
                            .buttonStyle(ChipButtonStyle()).fixedSize()
                            .tourTarget("reference:use:\(Self.name(candidate.path))")
                    }
                }
            }
        }
    }

    @ViewBuilder private func missed(_ result: ResourcePaths.Found) -> some View {
        Text("No reference genome in \(Self.name(result.root)).")
            .panelWarning()
            .cutShort(.middle)
            .namesASample()
        if let unindexed = result.unindexed {
            let command = "samtools faidx " + Exporter.shellQuoted(unindexed)
            Text("\(Self.name(unindexed)) has no .fai beside it, which this builds:")
                .panelNote()
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                Text(command)
                    .font(.ui(size: 9, design: .monospaced)).foregroundStyle(Theme.swiftUIText)
                    .cutShort(.middle)
                    .textSelection(.enabled)
                CopyButton(value: command, label: "Copy the command that builds the .fai")
            }
        }
    }

    private static func name(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

/// An aligner index's files, any of them, or the FASTA they sit beside.
@MainActor
func chooseAlignerIndexFiles(for model: BrowserModel) {
    let panel = NSOpenPanel()
    panel.message = "Choose an aligner index: any of its files, such as its .bwt, .0123 or .pac, or the FASTA it sits "
        + "beside. bwa-mem2's and bwa's are both taken."
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = true
    panel.runOnREX { if $0 == .OK { model.pickIndexes(panel.urls.map(\.path)) } }
}

/// The folder aligner indexes are looked for in and built in.
@MainActor
func chooseAlignmentIndexFolder(for model: BrowserModel) {
    let panel = NSOpenPanel()
    panel.message = "Choose the folder your aligner indexes are in, under their reference's name, or where REX should build them."
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.runOnREX { if $0 == .OK, let url = panel.url { model.setAlignmentIndexFolder(url.path) } }
}

@MainActor
func chooseReferenceFolder(for model: BrowserModel) {
    let panel = NSOpenPanel()
    panel.message = "Choose the folder the reference genome sits in, or any folder above it."
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.runOnREX { if $0 == .OK, let url = panel.url { model.findReference(in: url.path) } }
}
