import SwiftUI
import AppKit
import GBCore
import Perception

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Files named on the command line or dropped on the icon, handed to the
    /// window once it exists.
    nonisolated(unsafe) static var pendingFiles: [String] = []

    /// Held so the monitor lives as long as the app.
    private var middleClick: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // Before anything opens a BAM: htslib reads where tokens live once.
        CloudStorage.install()
        IndexCopies.install()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The tabs as they are, for Reopen Last Session.
        MainActor.assumeIsolated {
            if let workspace = Workspace.shared { Sessions.saveLast(workspace) }
            TerminalPanel.shared.end()
        }
        CloudStorage.removeTokens()
        IndexCopies.remove()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        middleClick = Self.treatMiddleClickAsClick()
        TerminalPanel.shared.watchForDoubleShift()
        MainActor.assumeIsolated {
            PinchesBehind.start()
            PanelKeys.start()
        }
        // A tour names its own files in its script; its flag values are paths
        // too, and must not be opened as BAMs.
        guard !Tour.isActive else { return }
        Self.pendingFiles += CommandLine.arguments.dropFirst().filter {
            !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0)
        }
        // Opened again after an update, with the tabs it had.
        MainActor.assumeIsolated {
            if CommandLine.arguments.contains(Updates.reopenFlag), FileManager.default.fileExists(atPath: Sessions.last.path) {
                Self.pendingFiles.append(Sessions.last.path)
            }
        }
        NotificationCenter.default.post(name: .rexOpenPending, object: nil)
    }

    /// A click of the scroll wheel does what a click does, everywhere: on a
    /// read, a button, a ruler or a text box. Middle button events are turned
    /// into left button events before anything sees them, modifiers kept, so
    /// a command middle click is a command click.
    private static func treatMiddleClickAsClick() -> Any? {
        NSEvent.addLocalMonitorForEvents(
            matching: [.otherMouseDown, .otherMouseUp, .otherMouseDragged]) { event in
            guard event.buttonNumber == 2 else { return event }
            let type: NSEvent.EventType
            switch event.type {
            case .otherMouseDown: type = .leftMouseDown
            case .otherMouseUp: type = .leftMouseUp
            default: type = .leftMouseDragged
            }
            return NSEvent.mouseEvent(with: type,
                                      location: event.locationInWindow,
                                      modifierFlags: event.modifierFlags,
                                      timestamp: event.timestamp,
                                      windowNumber: event.windowNumber,
                                      context: nil,
                                      eventNumber: event.eventNumber,
                                      clickCount: event.clickCount,
                                      pressure: event.pressure) ?? event
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Self.pendingFiles += urls.map(\.path)
        // Opened at once while REX runs, where they waited for the window to
        // be built again.
        NotificationCenter.default.post(name: .rexOpenPending, object: nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    /// Quits whatever is under way. AppKit will not quit while a sheet is up,
    /// as it is while a slice or a bwa + TARS run shows its progress, so any
    /// sheet is ended first. Nothing in one is kept for later.
    @MainActor
    static func quit() {
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        NSApp.terminate(nil)
    }
}

/// REX as a command, `REX view`, or else the app.
@main
@MainActor
enum Launch {
    static func main() {
        if let status = CommandLineView.runIfAsked(CommandLine.arguments) { exit(status) }
        REXApp.main()
    }
}

struct REXApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// One model for the whole app, so analysis windows share the loaded BAMs
    /// rather than opening their own readers.
    @State private var workspace = Workspace()

    private var model: BrowserModel { workspace.active }

    init() {
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true,
                                                  "NSTreatUnknownArgumentsAsOpen": "NO"])
        Onboarding.noteLaunch()
    }

    var body: some Scene {
        WindowGroup("REX") {
            WorkspaceView(workspace: workspace)
                .frame(minWidth: 900 * Theme.uiScale, minHeight: 560 * Theme.uiScale)
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        .handlesExternalEvents(matching: ["*"])
        .defaultSize(width: 1400, height: 880)
        .commands {
            WithPerceptionTracking {
                CommandGroup(replacing: .appInfo) {
                    Button("About \(Build.name)") { AboutWindow.show() }
                }
                CommandGroup(after: .appInfo) {
                    Button("Check for Updates...") { Updates.shared.checkNow() }
                        .disabled(!Updates.shared.isAvailable)
                }
                // Where a Mac app's settings are, on the key they are on: the
                // panel was reached from the rail alone.
                CommandGroup(replacing: .appSettings) {
                    Button("Settings...") {
                        NotificationCenter.default.post(name: .rexShowPanel, object: SidePanel.settings)
                    }
                    .keyboardShortcut(",", modifiers: .command)
                    Button("Keybindings...") { KeybindingsWindow.show() }
                }
                CommandGroup(replacing: .appTermination) {
                    Button("Quit REX") { AppDelegate.quit() }
                        .keyboardShortcut("q", modifiers: .command)
                }
                // File as a Mac app has it: new and open, then export, then close.
                CommandGroup(replacing: .newItem) {
                    Button("New Tab") { workspace.addTab(duplicating: workspace.active) }
                        .keyCommand("newTab")
                        .disabled(!workspace.canAddTab)

                    Button("Open BAM or CRAM...") {
                        NotificationCenter.default.post(name: .rexOpenFiles, object: nil)
                    }
                    .keyCommand("openAlignments")

                    // Everything else a file can be: variants, BEDs, tables,
                    // fusions, a reference or a session.
                    Button("Open Track...") {
                        NotificationCenter.default.post(name: .rexOpenTrack, object: nil)
                    }
                    .keyCommand("openTrack")

                    Button("Open URL...") {
                        NotificationCenter.default.post(name: .rexOpenURL, object: nil)
                    }
                    .keyCommand("openURL")

                    Button("Open Terminal") { TerminalPanel.shared.open() }

                    Divider()

                    Button("Open Session...") { Sessions.choose(into: workspace) }
                    Menu("Open Recent Session") {
                        ForEach(SessionHistory.shared.available, id: \.self) { path in
                            Button((path as NSString).lastPathComponent) {
                                Sessions.openAny(URL(fileURLWithPath: path), into: workspace)
                            }
                        }
                        Divider()
                        Button("Clear Menu") { SessionHistory.shared.clear() }
                    }
                    .disabled(SessionHistory.shared.available.isEmpty)
                    Button("Reopen Last Session") { Sessions.open(Sessions.last, into: workspace) }
                        .disabled(!SessionHistory.shared.hasLast)

                    Divider()

                    Button("Load Genome...") {
                        NotificationCenter.default.post(name: .rexLoadGenome, object: nil)
                    }
                    .keyCommand("loadGenome")

                    // From a bucket or a URL, as IGV's Load Genome from URL.
                    Button("Load Genome from URL...") {
                        NotificationCenter.default.post(name: .rexLoadGenomeURL, object: nil)
                    }

                    Button("Saved Locations...") {
                        NotificationCenter.default.post(name: .rexLocations, object: nil)
                    }

                    Divider()

                    Button("Re-run Onboarding") { Onboarding.show(model: model) }
                }
                CommandGroup(replacing: .importExport) {
                    // To the panel that does it.
                    Button("Export Reads...") {
                        NotificationCenter.default.post(name: .rexShowPanel, object: SidePanel.export)
                    }
                    .keyCommand("exportReads")
                    .disabled(model.sources.isEmpty)

                    Button("Slice a BAM...") {
                        NotificationCenter.default.post(name: .rexSlice, object: nil)
                    }

                    // The toolbar's camera, where every toolbar command also is.
                    Button("Take Screenshot") { model.takeScreenshot(of: NSApp.keyWindow, redacted: true) }
                }
                // In place of the system's own Close, which sat keyless beside
                // these, and two items both called Close Window.
                CommandGroup(replacing: .saveItem) {
                    // ⌘W closes the tab, and the window with its last tab, as a
                    // browser does; ⌘⇧W the window, whatever it holds.
                    Button(workspace.tabs.count > 1 ? "Close Tab" : "Close Window") {
                        if workspace.tabs.count > 1 {
                            workspace.closeTab(at: workspace.activeIndex)
                        } else {
                            NSApp.keyWindow?.performClose(nil)
                        }
                    }
                    .keyCommand("closeTab")
                    if workspace.tabs.count > 1 {
                        Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                            .keyCommand("closeWindow")
                    }
                    Menu("Go to Tab") {
                        ForEach(1...Workspace.most, id: \.self) { number in
                            WithPerceptionTracking {
                                Button("Tab \(number)") { workspace.show(tab: number) }
                                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .option)
                                    .disabled(number > workspace.tabs.count)
                            }
                        }
                    }
                    Divider()
                    // Every tab's files, places and settings, as IGV saves a session.
                    Button("Save Session") { Sessions.save(workspace) }
                        .keyCommand("saveSession")
                        .disabled(workspace.tabs.allSatisfy { $0.sources.isEmpty })
                    Button("Save Session As...") { Sessions.saveAs(workspace) }
                        .keyCommand("saveSessionAs")
                        .disabled(workspace.tabs.allSatisfy { $0.sources.isEmpty })
                }
                // A selection is undone in Edit, where a Mac puts it.
                CommandGroup(after: .pasteboard) {
                    Divider()
                    Button("Clear Selected Reads") {
                        NotificationCenter.default.post(name: .rexClearSelection, object: nil)
                    }
                    .keyCommand("clearSelection")
                }
                // The bar's moves, here too, as the Mac has them: on their keys
                // and in this menu whatever room the bar has to show them.
                CommandGroup(before: .toolbar) {
                    // Into the box, its region selected to type over, as a
                    // browser's address bar on ⌘L.
                    Button("Go to Region") {
                        NotificationCenter.default.post(name: .rexGoToRegion, object: nil)
                    }
                    .keyCommand("goToRegion")
                    Button("Back") { model.goBack() }
                        .keyCommand("back")
                        .disabled(!model.canGoBack)
                    Button("Forward") { model.goForward() }
                        .keyCommand("forward")
                        .disabled(!model.canGoForward)
                    // As a browser's: the reads read again, for when a view is stuck.
                    Button("Reload") { model.reloadFresh() }
                        .keyCommand("reload")
                        .disabled(model.sources.isEmpty)
                    Divider()
                    Button("Zoom In") { model.zoomInPlace(by: 0.5) }
                        .keyCommand("zoomIn")
                        .disabled(model.sources.isEmpty)
                    Button("Zoom Out") { model.zoomInPlace(by: 2.0) }
                        .keyCommand("zoomOut")
                        .disabled(model.sources.isEmpty)
                    // Rows are put in order when a window is built: this does
                    // it again at the line or centre where it is now.
                    Button("Sort Again") { model.resort() }
                        .keyCommand("sortAgain")
                        .disabled(model.sources.isEmpty)
                    Divider()
                    Button(model.isComparing ? "Close Split" : "Split") {
                        if model.isComparing { model.closeCompare() } else { model.openCompare(model.locus) }
                    }
                    .disabled(model.sources.isEmpty)
                    Divider()
                    Button("Next Theme") { model.nextTheme() }
                        .keyCommand("nextTheme")
                    Divider()
                }
                // Multimap and Homology are parked for now: SidePanel.parked.
                CommandMenu("Analysis") {
                    Button("Coverage") {
                        NotificationCenter.default.post(name: .rexShowPanel, object: SidePanel.coverage)
                    }
                }
            }
        }
        // No Services in the REX menu: what other apps put there, Ask Claude
        // and Send to Claude among them, has no business with a read viewer.
        .commands {
            CommandGroup(replacing: .systemServices) {}
        }

    }

}
