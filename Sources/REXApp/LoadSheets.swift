import SwiftUI
import AppKit
import GBCore
import Perception

/// Opening a BAM or CRAM over https.
///
/// The index address is asked for separately, because a signed URL's
/// signature is good for its own object alone. Neither address is saved.
struct OpenURLSheet: View {
    @Perception.Bindable var model: BrowserModel
    var dismiss: () -> Void

    @State private var request = RemoteRequest()
    @State private var selectedLocation: UUID?
    @State private var relativePath = ""
    @State private var region = ""

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        SheetFrame(title: "Open a BAM or CRAM by URL", onClose: dismiss) {
            if !model.savedLocations.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("SAVED LOCATION")
                        .panelHeading()
                    Picker("", selection: $selectedLocation) {
                        Text("None").tag(UUID?.none)
                        ForEach(model.savedLocations) { location in
                            Text(location.label).tag(UUID?.some(location.id))
                        }
                    }
                    .labelsHidden().uiControlSize(.small)

                    if let id = selectedLocation,
                       let location = model.savedLocations.first(where: { $0.id == id }) {
                        TextField("path/within/the/location.bam", text: $relativePath)
                            .textFieldStyle(.roundedBorder)
                            .font(.ui(size: 11, design: .monospaced))
                            .onChangeOf(relativePath) { _, value in
                                request.url = location.resolve(value)
                                request.indexUrl = request.suggestedIndex
                            }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("BAM OR CRAM URL")
                    .panelHeading()
                TextField("gs:// or s3://bucket/path.bam or .cram, or a signed https:// URL", text: $request.url)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(size: 11, design: .monospaced))
                    .namesASample()
            }

            if request.isCloud {
                Label(CloudStorage.isS3(request.url)
                      ? "Opens with your AWS login, or unsigned for a public bucket, and finds the index beside the BAM or CRAM."
                      : "Opens with your gcloud login, and finds the index beside the BAM or CRAM.",
                      systemImage: "person.badge.key")
                    .panelNote(size: 9)
                    .fixedSize(horizontal: false, vertical: true)
            } else if request.url.hasPrefix("http://") || request.url.hasPrefix("https://") {
            // Asked for only once the address is one that needs it: before,
            // it stood there, explained, for a gs:// address that finds its own.
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("INDEX URL")
                        .panelHeading()
                    Spacer()
                    Button("Suggest") { request.indexUrl = request.suggestedIndex }
                        .uiControlSize(.mini)
                        .disabled(request.suggestedIndex.isEmpty)
                        .help(request.isSigned ? "A signed URL's index needs a signed URL of its own"
                                               : "The index beside it, by its usual name")
                }
                TextField("https:// URL of its .bai, .csi or .crai", text: $request.indexUrl)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(size: 11, design: .monospaced))
                Text("A signed URL carries its signature in its query, good for that one object alone, so the index needs a signed URL of its own.")
                    .panelNote(size: 9)
                    .fixedSize(horizontal: false, vertical: true)
            }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("OPEN AT")
                    .panelHeading()
                TextField("chr17:7,668,000-7,688,000, or empty for the first read", text: $region)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(size: 11, design: .monospaced))
                    .help("Goes straight there once the BAM is open, rather than looking for its first read")
            }

            Divider()

            Label("Region queries work over the network. Read name search, export and the realignment library need a local copy.",
                  systemImage: "info.circle")
                .panelNote(size: 9)
                .fixedSize(horizontal: false, vertical: true)

            Label("Addresses are not saved. A signed URL is a credential.",
                  systemImage: "lock")
                .panelNote(size: 9)
                .fixedSize(horizontal: false, vertical: true)

        } actions: {
            Button("Open") {
                model.openRemote(request, at: region, base: Coordinates.base)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!request.isUsable)
        }
    }
}

/// Loading a reference genome by URL, as IGV's Load Genome from URL does: a
/// gs:// FASTA or the folder it is in, or a signed URL with its .fai's own.
struct ReferenceURLSheet: View {
    @Perception.Bindable var model: BrowserModel
    var dismiss: () -> Void

    @State private var url = ""
    @State private var indexUrl = ""

    private var isWeb: Bool { url.hasPrefix("http://") || url.hasPrefix("https://") }
    /// A signed URL's index has a signed URL of its own; any other finds its .fai beside it.
    private var isUsable: Bool { CloudStorage.isCloud(url) || (isWeb && (!url.contains("?") || !indexUrl.isEmpty)) }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        SheetFrame(title: "Load a Genome by URL", onClose: dismiss) {
            VStack(alignment: .leading, spacing: 5) {
                Text("FASTA OR FOLDER URL")
                    .panelHeading()
                TextField("gs:// or s3://bucket/ref_genome/, or its genome.fasta, or a signed https:// URL", text: $url)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(size: 11, design: .monospaced))
                    .tourTarget("referenceURL")
            }

            if CloudStorage.isCloud(url) {
                Label((CloudStorage.isS3(url) ? "Opens with your AWS login, or unsigned for a public bucket."
                                              : "Opens with your gcloud login.")
                      + " A folder is looked in for a FASTA with its .fai beside it.",
                      systemImage: "person.badge.key")
                    .panelNote(size: 9)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isWeb {
                VStack(alignment: .leading, spacing: 5) {
                    Text("INDEX URL")
                        .panelHeading()
                    TextField("https:// URL of its .fai, for a signed URL", text: $indexUrl)
                        .textFieldStyle(.roundedBorder)
                        .font(.ui(size: 11, design: .monospaced))
                    Text("A signed URL's signature is good for that one object alone, so its .fai needs a signed URL of its own.")
                        .panelNote(size: 9)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            Label("Bases are read over the network a view at a time, as IGV reads a remote genome. "
                  + "Realigning a read needs a local copy and its aligner index.",
                  systemImage: "info.circle")
                .panelNote(size: 9)
                .fixedSize(horizontal: false, vertical: true)

            Label("A gs:// or s3:// reference is remembered for its genome build. A signed URL is a credential, and is not saved.",
                  systemImage: "lock")
                .panelNote(size: 9)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            Button("Load") {
                model.loadRemoteReference(url.trimmingCharacters(in: .whitespaces),
                                          indexUrl: indexUrl.isEmpty ? nil : indexUrl.trimmingCharacters(in: .whitespaces))
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!isUsable)
        }
    }
}

/// Managing the saved base addresses.
struct LocationsSheet: View {
    @Perception.Bindable var model: BrowserModel
    var dismiss: () -> Void

    @State private var label = ""
    @State private var base = ""

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        // Named as File names it. Return adds what is typed; Done, or
        // Escape, closes it.
        SheetFrame(title: "Saved Locations", close: "Done", onClose: dismiss) {
            Text("A base address, so it is typed once. Only the base is kept, never a signed URL.")
                .panelNote()
                .fixedSize(horizontal: false, vertical: true)

            if model.savedLocations.isEmpty {
                Text("Nothing saved yet.")
                    .panelNote(size: 11)
            } else {
                ForEach(model.savedLocations) { location in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(location.label).font(.ui(size: 11, weight: .medium))
                            Text(location.base)
                                .panelNote(size: 9, design: .monospaced)
                                .cutShort(.middle)
                        }
                        Spacer()
                        Button { model.removeSavedLocation(location.id) } label: {
                            Image(systemName: "xmark.circle").font(.ui(size: 11))
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
                    }
                    .padding(.vertical, 2)
                }
            }

            Divider()

            HStack(spacing: 6) {
                TextField("Label", text: $label)
                    .textFieldStyle(.roundedBorder).frame(width: 130 * Theme.uiScale)
                // A bucket's folder as much as a server's: either is joined to
                // the path typed after it.
                TextField("gs://bucket/folder or https://base/address", text: $base)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(size: 11, design: .monospaced))
                Button("Add") {
                    model.addSavedLocation(label: label, base: base)
                    label = ""
                    base = ""
                }
                .keyboardShortcut(.defaultAction)
                .disabled(base.isEmpty)
            }
        } actions: {}
    }
}

/// Cuts a few regions out of a BAM, local or remote, into a small indexed BAM
/// to work on without the whole file.
struct SliceSheet: View {
    @Perception.Bindable var model: BrowserModel
    var dismiss: () -> Void

    @State private var source = ""
    @State private var indexUrl = ""
    @State private var regions = ""
    @State private var output = ""
    /// Asking whether to write over a file of the slice's name.
    @State private var replacing = false

    private var isSignedUrl: Bool {
        source.hasPrefix("http://") || source.hasPrefix("https://")
    }

    /// Where it goes unless another place is chosen: Downloads, named after
    /// the BAM and the regions, as chr2-29415640-29446394.
    private var suggestedOutput: String {
        let stem = URL(string: source)?.deletingPathExtension().lastPathComponent
            ?? URL(fileURLWithPath: source).deletingPathExtension().lastPathComponent
        let names = Slicer.entries(in: regions).prefix(4).map {
            $0.replacingOccurrences(of: ",", with: "")
                .split(whereSeparator: { $0 == ":" || $0.isWhitespace }).joined(separator: "-")
        }.joined(separator: "_")
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory()
        return downloads + "/" + [stem.isEmpty ? "slice" : stem, names].filter { !$0.isEmpty }
            .joined(separator: ".") + ".bam"
    }

    private var outputInUse: String { output.isEmpty ? suggestedOutput : output }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        // Closing while it cuts leaves it running, shown in the toolbar.
        SheetFrame(title: "Slice a BAM",
                   close: model.sliceProgress != nil ? "Close" : model.sliceOutcome == nil ? "Cancel" : "Done",
                   closeHelp: model.sliceProgress != nil ? "Keeps slicing in the background" : "",
                   onClose: dismiss) {
            // Paths name their samples: covered in a screenshot.
            field("BAM") {
                TextField("gs://bucket/sample.bam, a signed https:// URL, or a path", text: $source)
                    .namesASample()
            }
            if isSignedUrl {
                field("INDEX URL") {
                    TextField("the index's own signed https:// URL", text: $indexUrl)
                }
            }
            // One to a line, as pasted from a list, or ; between them.
            field("REGIONS") {
                TextField("chr2:29,415,640-29,446,394; chr2 42396490 42559688",
                          text: $regions, axis: .vertical)
                    .lineLimit(1...6)
            }
            field("SAVE TO") {
                HStack {
                    TextField(suggestedOutput, text: $output)
                        .namesASample()
                    Button("Choose...") { chooseOutput() }.uiControlSize(.small)
                }
            }

            // A yellow ring that fills while it cuts, then a green OK that stays:
            // a small local slice is done in a blink, and a bar that had come
            // and gone looked like none at all.
            if let progress = model.sliceProgress {
                HStack(spacing: 10) {
                    StatusBadge(state: .working(progress.fraction))
                    Text(progress.text).panelNote(size: 11)
                }
            } else if let outcome = model.sliceOutcome {
                outcomeView(outcome)
            }

        } actions: {
            if model.sliceProgress != nil {
                Button("Stop") { model.stopSlice() }
            } else {
                Button("Slice") {
                    if FileManager.default.fileExists(atPath: outputInUse) { replacing = true } else { slice() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(source.isEmpty || regions.isEmpty)
                .help("Every read over the regions, with its mate, supplementaries and "
                      + "secondaries wherever they align")
            }
        }
        .onAppear {
            if source.isEmpty, let open = model.sources.first { source = open.path }
        }
        // As Export asks, and in the words a Mac uses.
        .alert("“\(URL(fileURLWithPath: outputInUse).lastPathComponent)” already exists. Do you want to replace it?",
               isPresented: $replacing) {
            Button("Replace", role: .destructive) { slice() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A file with the same name already exists in "
                 + FileManager.default.displayName(atPath: (outputInUse as NSString).deletingLastPathComponent)
                 + ". Replacing it overwrites what it holds.")
        }
    }

    /// Started, it goes on in the background and the dialog closes: as a
    /// sheet it held the whole window, every tab with it, for as long as the
    /// slice took. What it is doing shows in the toolbar, with Stop, and how
    /// it went in the status line. Refused before it starts, the dialog
    /// stays, saying why.
    private func slice() {
        model.slice(source: source.trimmingCharacters(in: .whitespaces),
                    indexPath: isSignedUrl && !indexUrl.isEmpty ? indexUrl : nil,
                    regions: regions, to: outputInUse)
        if model.sliceProgress != nil { dismiss() }
    }

    @ViewBuilder
    private func outcomeView(_ outcome: Result<Slicer.Summary, Error>) -> some View {
        switch outcome {
        case .success(let summary):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    StatusBadge(state: .done)
                    Text("\(Coordinates.grouped(summary.recordsWritten)) records · "
                         + URL(fileURLWithPath: summary.outputPath).lastPathComponent)
                        .font(.ui(size: 11))
                }
                if summary.indexPath == nil {
                    Text("Its index could not be written. REX needs one to open it: samtools index makes it.").panelWarning()
                }
                HStack {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(
                            [URL(fileURLWithPath: summary.outputPath)])
                    }
                    Button("Open") {
                        model.open(path: summary.outputPath)
                        dismiss()
                    }
                }
                .uiControlSize(.small)
            }
        case .failure(is Stopped):
            Text("Stopped. Nothing was written.").panelNote(size: 11)
        case .failure(let error):
            HStack(spacing: 10) {
                StatusBadge(state: .failed)
                Text(String(describing: error))
                    .panelNote(size: 11)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).panelHeading()
            content()
                .textFieldStyle(.roundedBorder)
                .font(.ui(size: 11, design: .monospaced))
        }
    }

    private func chooseOutput() {
        let panel = NSSavePanel()
        panel.title = "Save the slice"
        panel.allowedContentTypes = [.init(filenameExtension: "bam")].compactMap { $0 }
        panel.nameFieldStringValue = URL(fileURLWithPath: outputInUse).lastPathComponent
        panel.directoryURL = URL(fileURLWithPath: outputInUse).deletingLastPathComponent()
        panel.runOnREX { if $0 == .OK, let url = panel.url { output = url.path } }
    }
}

/// How a job is going, at a glance: a yellow ring filling as it goes, or
/// turning when there is no telling how far, a green OK when it is done, a
/// red ! when it could not be.
struct StatusBadge: View {
    enum Phase { case working(Double?), done, failed }
    let state: Phase
    @State private var turning = false

    init(state: Phase) { self.state = state }

    private static var yellow: Color { Theme.swiftUIBusy }
    private static var red: Color { Theme.swiftUIFailing }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        ZStack {
            switch state {
            case .working(let fraction?):
                Circle().stroke(Self.yellow.opacity(0.25), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(0.04, fraction))
                    .stroke(Self.yellow, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.25), value: fraction)
            case .working(nil):
                Circle().stroke(Self.yellow.opacity(0.25), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(Self.yellow, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(turning ? 270 : -90))
                    .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: turning)
                    .onAppear { turning = true }
            case .done:
                Circle().fill(Theme.swiftUIChartBar)
                Text("OK").font(.ui(size: 9, weight: .heavy)).foregroundStyle(.white)
            case .failed:
                Circle().fill(Self.red)
                Text("!").font(.ui(size: 13, weight: .heavy)).foregroundStyle(.white)
            }
        }
        .frame(width: 24 * Theme.uiScale, height: 24 * Theme.uiScale)
    }
}
