import AppKit
import SwiftUI
import Perception

/// What build.sh wrote into Info.plist about this build.
enum Build {
    private static var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }

    /// REX, or REX PROD.
    static var name: String { info["CFBundleName"] as? String ?? "REX" }
    /// The version tag this build is of, such as v0.2.0, and empty for a
    /// build of any other commit, or of one with local changes.
    static var release: String { info["REXRelease"] as? String ?? "" }
    /// The commit, marked -dirty where the tree had changes besides it.
    static var commit: String { info["REXCommit"] as? String ?? "unknown" }
    /// The day it was built, such as 2026-10-09.
    static var built: String { info["REXBuilt"] as? String ?? "" }

    static let releases = URL(string: "https://github.com/hartwigmedical/REX/releases")!

    /// The release's number, or the latest release a development build is based on.
    static var version: String {
        if !release.isEmpty { return release.hasPrefix("v") ? String(release.dropFirst()) : release }
        return info["CFBundleShortVersionString"] as? String ?? "dev"
    }

    static var summary: String {
        if !release.isEmpty { return "Version \(version)" }
        return version == "dev" ? "Development build" : "Version \(version) · Development build"
    }

    /// Built 9 October 2026, and the commit.
    static var identifiers: String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let day = parser.date(from: built) else { return commit }
        return "Built \(day.formatted(date: .long, time: .omitted))  ·  \(commit)"
    }

    /// One line for a problem report: the build, and the Mac it runs on.
    static var details: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let macOS = "\(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : "")
        #if arch(arm64)
        let chip = "Apple silicon"
        #else
        let chip = "Intel"
        #endif
        return "\(name) \(version)\(release.isEmpty ? " development build" : "") (\(commit))"
            + (built.isEmpty ? "" : ", built \(built)") + ", macOS \(macOS), \(chip)"
    }
}

/// About REX, in place of the system's panel, which ran the version, tag and
/// commit together on one line: the release by its version, what to quote when
/// something goes wrong, and where the releases are.
@MainActor
enum AboutWindow {
    /// Made again for each opening, so it takes the theme in use then.
    private(set) static var window: NSWindow?

    static func show() {
        if let open = window, open.isVisible {
            open.makeKeyAndOrderFront(nil)
            return
        }
        let content = NSHostingView(rootView: AboutView())
        let made = NSWindow(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                            styleMask: [.titled, .closable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        made.title = "About \(Build.name)"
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

private struct AboutView: View {
    @State private var copied = false

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 88 * Theme.uiScale, height: 88 * Theme.uiScale)
            Text(Build.name)
                .font(.ui(size: 17, weight: .semibold))
                .foregroundStyle(Theme.swiftUIText)
                .padding(.top, 8)
            Text(Build.summary)
                .panelNote(size: 12)
                .padding(.top, 2)
            Text(Build.identifiers)
                .panelNote(size: 11)
                .textSelection(.enabled)
                .fixedSize()
                .padding(.top, 14)
            HStack(spacing: 8) {
                Button(action: copy) {
                    Label(copied ? "Copied" : "Copy details", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(ChipButtonStyle(isOn: copied))
                .help("Copies the version, commit, build day and macOS, for a problem report")
                Button { NSWorkspace.shared.open(Build.releases) } label: {
                    Label("Releases", systemImage: "arrow.up.right")
                }
                .buttonStyle(ChipButtonStyle())
                .help(Build.releases.absoluteString)
            }
            .padding(.top, 16)
            Text("Hartwig Medical Foundation")
                .panelNote()
                .padding(.top, 18)
        }
        .padding(.horizontal, 32)
        .padding(.top, 6)
        .padding(.bottom, 18)
        .frame(minWidth: 300 * Theme.uiScale)
        .background(Theme.swiftUIBackground)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Build.details, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
