import SwiftUI
import GBCore
import Perception

/// A file a panel has read, by name, and how to close it.
struct LoadedFile: Identifiable {
    /// Its kind and place in its panel's list, as `variants 0`.
    let id: String
    let name: String
    /// What was read from it, as a count.
    let detail: String
    let close: () -> Void
}

/// The files a panel has read, at its top where what it shows comes from,
/// each closed with its cross, and everything read from it with it. The
/// panels read files in but had no way to put one away.
struct LoadedFiles: View {
    let files: [LoadedFile]

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        if !files.isEmpty {
            panelCard(files.count == 1 ? "Loaded" : "Loaded, \(files.count) files") {
                ForEach(files) { file in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text").panelNote()
                        Text(file.name).font(.ui(size: 11)).cutShort(.middle)
                            .namesASample()
                        Spacer(minLength: 6)
                        Text(file.detail).panelNote(size: 10, design: .monospaced)
                            .lineLimit(1).fixedSize()
                        Button(action: file.close) {
                            Image(systemName: "xmark").accessibilityLabel("Close \(file.name)")
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                        .help("Close this file, and what was read from it")
                        .tourTarget("close:\(file.id)")
                    }
                }
            }
        }
    }
}

extension VariantTrack {
    /// What it holds in words, an SV called what is given: some callers write
    /// both kinds to one file.
    func holds(_ structural: String) -> String {
        let events = structuralVariants.count
        return [callCount > 0 || events == 0 ? counted(callCount, "variant") : nil,
                events > 0 ? counted(events, structural) : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

extension BrowserModel {
    /// A file as a panel lists it: its name, or a URL's host and name, since
    /// a signed URL's address is a credential.
    func loadedName(_ path: String) -> String {
        BamReader.isRemote(path) ? RemoteRequest.redacted(path) : URL(fileURLWithPath: path).lastPathComponent
    }

    /// Every VCF open, as the SV panel lists them.
    var loadedVariantFiles: [LoadedFile] {
        settings.trackOrder.compactMap(\.variantId).filter { variantTracks[$0] != nil }.enumerated().map { index, id in
            let track = variantTracks[id]!
            return LoadedFile(id: "variants \(index)", name: track.name, detail: track.holds("SV")) { [weak self] in
                self?.removeTrack(.variants(id))
            }
        }
    }

    /// Every table laid out as a track, as the Tracks panel lists them.
    var loadedTableFiles: [LoadedFile] {
        settings.trackOrder.compactMap(\.featureId).filter { featureTracks[$0] != nil }.enumerated().map { index, id in
            let track = featureTracks[id]!
            let file = loadedName(track.table.path)
            return LoadedFile(id: "table \(index)", name: track.name == file ? file : "\(track.name) · \(file)",
                              detail: counted(track.count, "feature")) { [weak self] in
                self?.removeTrack(.features(id))
            }
        }
    }

    /// The fusions file, and any fusion made up here, as the Fusions panel
    /// lists them.
    var loadedFusionFiles: [LoadedFile] {
        guard !fusions.isEmpty || fusionsFile != nil else { return [] }
        let name = fusionsFile.map(loadedName) ?? "Made up here"
        return [LoadedFile(id: "fusions", name: name, detail: counted(fusions.count, "fusion")) { [weak self] in
            self?.closeFusions()
        }]
    }
}
