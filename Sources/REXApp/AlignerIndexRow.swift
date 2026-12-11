import SwiftUI
import AppKit
import GBCore
import Perception

/// One locked aligner index, the pipeline's own: what it is, where it
/// stands, and its download. The same row in Settings, the Read pane's
/// Realign card and the BWA dialog.
struct AlignerIndexRow: View {
    let spec: AlignerIndexes.Spec
    @State private var confirmingDelete = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        let downloads = AlignerDownloads.shared
        let state = downloads.state(of: spec)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(spec.title).font(.ui(size: 10, weight: .medium)).foregroundStyle(Theme.swiftUIText)
                Text(detail(state))
                    .panelNote(size: 9)
                    .fixedSize(horizontal: false, vertical: true)
                if case .downloading(let done, let total, _) = state {
                    ProgressView(value: Double(min(done, total)), total: Double(max(total, 1)))
                        .tint(Theme.swiftUIDim)
                        .controlSize(.small)
                }
            }
            .help(spec.origin)
            Spacer()
            switch state {
            case .absent:
                Button("Download") { downloads.download(spec) }
                    .help("Downloads \(size(spec.bytes)) of the pipeline's resources into REX's own folder, once")
            case .failed:
                Button("Try Again") { downloads.download(spec) }
            case .downloading:
                Button("Stop") { downloads.stop(spec) }
            case .ready:
                Button("Delete") { confirmingDelete = true }
                    .help("Deletes this downloaded index from REX's folder; it can be downloaded again")
            }
        }
        .uiControlSize(.small)
        .confirmationDialog("Delete the \(spec.title) index?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { downloads.delete(spec) }
        } message: {
            Text("It takes \(size(spec.bytes)) to download again.")
        }
    }

    private func detail(_ state: AlignerDownloads.State) -> String {
        switch state {
        case .absent:
            "Not downloaded: \(size(spec.bytes)) of the pipeline's resources"
                + (spec.kind == .transcripts ? ", read with the gcloud login from the DVC buckets in Settings, Google Cloud" : "")
        case .downloading(let done, let total, let step):
            "\(step), \(size(done)) of \(size(total))"
        case .failed(let why):
            why
        case .ready(let bytes):
            "Downloaded, \(size(bytes)), for \(spec.tool.rawValue)"
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
