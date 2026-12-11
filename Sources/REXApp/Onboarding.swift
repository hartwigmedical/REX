import AppKit
import SwiftUI
import Perception

/// The first time REX starts for someone, a short tour of it in a window of
/// its own, a page at a time: what it is and whose, how files open, how to
/// move around, the panels and the reference genome. Shown once; File,
/// Re-run Onboarding shows it again.
enum Onboarding {
    /// Set once it has been shown, in REX's own defaults.
    private static let shownKey = "onboardingShown"

    /// Whether REX had settings of its own before this launch: someone who
    /// has used it before, and is not shown it on updating.
    private static let usedBefore = FileManager.default.fileExists(atPath: Preferences.fileURL.path)

    /// Notes at launch, before anything saves a setting, whether REX has
    /// been used here before.
    static func noteLaunch() { _ = usedBefore }

    /// Shows it if REX has never started here before, once its window is up.
    /// Never in a tour, which has defaults of its own.
    @MainActor static func showOnFirstLaunch(model: BrowserModel) {
        let defaults = UserDefaults.standard
        guard !Tour.isActive, !defaults.bool(forKey: shownKey) else { return }
        defaults.set(true, forKey: shownKey)
        if !usedBefore { show(model: model) }
    }

    /// Made again for each opening, so it takes the theme in use then.
    @MainActor private(set) static var window: NSWindow?

    @MainActor static func show(model: BrowserModel, page: Int = 0) {
        window?.close()
        let content = NSHostingView(rootView: OnboardingView(model: model, page: page) { window?.close() })
        let made = NSWindow(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                            styleMask: [.titled, .closable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        made.title = "Welcome to REX"
        made.titleVisibility = .hidden
        made.titlebarAppearsTransparent = true
        made.isMovableByWindowBackground = true
        made.isReleasedWhenClosed = false
        made.isRestorable = false
        made.appearance = NSAppearance(named: Theme.mode == .light ? .aqua : .darkAqua)
        made.backgroundColor = Theme.background
        made.contentView = content
        made.center()
        window = made
        made.makeKeyAndOrderFront(nil)
    }
}

private struct OnboardingView: View {
    let model: BrowserModel
    @State private var page: Int
    let close: () -> Void

    private static let pages = 5

    init(model: BrowserModel, page: Int, close: @escaping () -> Void) {
        self.model = model
        _page = State(initialValue: min(max(0, page), Self.pages - 1))
        self.close = close
    }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case 0: welcome
                case 1: opening
                case 2: moving
                case 3: panels
                default: reference
                }
            }
            .frame(width: 560 * Theme.uiScale, height: 318 * Theme.uiScale, alignment: .top)
            .id(page)
            .transition(.opacity)
            footer.padding(.top, 14)
        }
        .padding(.horizontal, 28)
        .padding(.top, 34)
        .padding(.bottom, 18)
        .background(Theme.swiftUIBackground)
    }

    private var isLast: Bool { page == Self.pages - 1 }

    private func go(to index: Int) {
        withAnimation(.easeOut(duration: 0.15)) { page = min(max(0, index), Self.pages - 1) }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if isLast {
                Text("File, Re-run Onboarding shows this again.").panelNote(size: 11)
            } else {
                Button("Skip", action: close)
                    .buttonStyle(ChipButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                ForEach(0..<Self.pages, id: \.self) { index in
                    Circle()
                        .fill(index == page ? Theme.swiftUIChipText : Theme.swiftUIGrid)
                        .frame(width: 7, height: 7)
                        .contentShape(Rectangle().inset(by: -4))
                        .onTapGesture { go(to: index) }
                        .accessibilityLabel("Page \(index + 1) of \(Self.pages)")
                }
            }
            Spacer(minLength: 8)
            if page > 0 {
                Button("Back") { go(to: page - 1) }
                    .buttonStyle(ChipButtonStyle())
            }
            Button(isLast ? "Start" : "Next") { isLast ? close() : go(to: page + 1) }
                .buttonStyle(ChipButtonStyle(isOn: true))
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Pages

    private var welcome: some View {
        VStack(spacing: 8) {
            RexMark(height: 64, showsWordmark: true)
            RexExpansion(size: 12)
            Text("Welcome to REX")
                .font(.ui(size: 19, weight: .semibold))
                .foregroundStyle(Theme.swiftUIText)
                .padding(.top, 18)
            lead("A viewer for BAMs and CRAMs on the Mac, from Hartwig Medical Foundation. "
                 + "Four short pages show you around.")
            HStack(spacing: 8) {
                fact("Never writes to a BAM")
                fact("Local files or buckets")
                fact("No telemetry")
            }
            .padding(.top, 14)
        }
        .frame(maxWidth: .infinity)
    }

    private var opening: some View {
        VStack(spacing: 18) {
            heading("tray.and.arrow.down", "Open your reads",
                    "Drop files on the window, or use the keys. A BAM or CRAM needs its index beside it.")
            card {
                keyRow(key("openAlignments"), "A BAM or CRAM")
                keyRow(key("openTrack"), "Variants, BEDs, tables, fusions or a reference FASTA")
                keyRow(key("openURL"), "A file in a bucket: gs:// with your gcloud login, s3:// with your AWS login, "
                       + "or a signed URL")
            }
        }
    }

    private var moving: some View {
        VStack(spacing: 18) {
            heading("location.magnifyingglass", "Find your way",
                    "Say where to go in the toolbar's boxes, and zoom and pan on the reads.")
            card {
                symbolRow("magnifyingglass", "A gene, as TP53, a range, as chr17:7,668,000-7,688,000, "
                          + "or a width, as chr17:7,670,000+2000")
                symbolRow("barcode", "A read's name finds it and pins it at the top, with its mate and supplementaries")
                keyRow([key("zoomIn"), key("zoomOut")].filter { !$0.isEmpty }.joined(separator: "  "),
                       "zoom in and out, as the slider at the top right and a pinch do")
                symbolRow("hand.draw", "Drag the reads to pan, and across the ruler to zoom to that stretch")
                keyRow("esc", "stops a read that is taking too long")
            }
        }
    }

    private var panels: some View {
        VStack(spacing: 18) {
            heading("sidebar.right", "The panels",
                    "Each opens from the rail at the window's right, or with its key when you are not typing in a box.")
            card {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible())],
                          alignment: .leading, spacing: 7) {
                    ForEach(PanelKeys.panels.map(\.panel), id: \.self) { panel in
                        WithPerceptionTracking {
                            HStack(spacing: 8) {
                                railMark(panel)
                                Text(panel.title)
                                    .font(.ui(size: 11))
                                    .foregroundStyle(Theme.swiftUIText)
                                    .cutShort()
                                Spacer(minLength: 4)
                                if let letter = PanelKeys.key(for: panel) { keycap(String(letter).uppercased()) }
                            }
                        }
                    }
                }
            }
        }
    }

    private var reference: some View {
        let path = model.referencePathInUse
        return VStack(spacing: 18) {
            heading(nil, "The reference genome",
                    "Mismatches and the reference are drawn against the genome your BAMs were aligned to. "
                    + "REX looks for it in the usual places by itself.")
            card {
                HStack(spacing: 8) {
                    Image(systemName: path.isEmpty ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .font(.ui(size: 12))
                        .foregroundStyle(path.isEmpty ? Theme.swiftUIWarning : Theme.swiftUIHealthy)
                    Text(path.isEmpty ? "None found yet" : (path as NSString).lastPathComponent)
                        .font(.ui(size: 12, design: path.isEmpty ? .default : .monospaced))
                        .foregroundStyle(path.isEmpty ? Theme.swiftUIWarning : Theme.swiftUIText)
                        .cutShort(.middle)
                        .help(path)
                }
                if path.isEmpty {
                    Text("Choose the folder it sits in on the Reference genome card under the window's drop area, "
                         + "or with File, Load Genome.")
                        .panelNote(size: 11)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Parts

    /// A page's head: its symbol, or with none REX's own helix, its title and
    /// what it is about.
    private func heading(_ symbol: String?, _ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.ui(size: 19, weight: .medium))
                        .foregroundStyle(Theme.swiftUIChipText)
                } else {
                    RexMark(height: 26)
                }
            }
            .frame(width: 44, height: 44)
            .background(Theme.swiftUIChipFill, in: Circle())
            .overlay(Circle().strokeBorder(Theme.swiftUIChipEdge))
            Text(title)
                .font(.ui(size: 18, weight: .semibold))
                .foregroundStyle(Theme.swiftUIText)
            lead(text)
        }
        .frame(maxWidth: .infinity)
    }

    private func lead(_ text: String) -> some View {
        Text(text)
            .panelNote(size: 12)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 470 * Theme.uiScale)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardChrome(cornerRadius: 10)
    }

    private func fact(_ text: String) -> some View {
        Text(text)
            .font(.ui(size: 11, weight: .medium))
            .foregroundStyle(Theme.swiftUIChipText)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Theme.swiftUIChipFill, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.swiftUIChipEdge))
    }

    /// A command's key now, as Keybindings has it, or nothing while it has none.
    private func key(_ id: String) -> String {
        KeyCommand.named(id)?.shortcut.map { "\($0)" } ?? ""
    }

    private func keyRow(_ keys: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(keys.split(separator: " ").map(String.init), id: \.self) { keycap($0) }
            }
            .frame(width: 78 * Theme.uiScale, alignment: .leading)
            Text(text)
                .font(.ui(size: 12))
                .foregroundStyle(Theme.swiftUIText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func symbolRow(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.ui(size: 12, weight: .medium))
                .foregroundStyle(Theme.swiftUIChipText)
                .frame(width: 78 * Theme.uiScale, alignment: .leading)
            Text(text)
                .font(.ui(size: 12))
                .foregroundStyle(Theme.swiftUIText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func keycap(_ key: String) -> some View {
        Text(key)
            .font(.ui(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.swiftUIText)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.swiftUICard, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.swiftUIGrid))
    }

    @ViewBuilder private func railMark(_ panel: SidePanel) -> some View {
        Group {
            switch panel.icon {
            case .letters(let code): Text(code).font(.ui(size: 9, weight: .bold))
            case .glyph: Image(systemName: "text.magnifyingglass").font(.ui(size: 10, weight: .semibold))
            case .symbol(let name): Image(systemName: name).font(.ui(size: 10, weight: .semibold))
            }
        }
        .foregroundStyle(Theme.swiftUIChipText)
        .frame(width: 34, height: 20)
        .background(Theme.swiftUIChipFill, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.swiftUIChipEdge))
    }
}
