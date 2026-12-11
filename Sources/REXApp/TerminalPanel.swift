import AppKit
import Perception
import SwiftTerm
import SwiftUI

/// The one terminal REX keeps for the whole app, along the bottom of its window, opened from File or with Shift pressed twice.
@MainActor
@Perceptible
final class TerminalPanel {
    static let shared = TerminalPanel()
    static let startHeight: CGFloat = 260

    private(set) var isShown = false
    var height = startHeight

    @PerceptionIgnored private(set) var view: LocalProcessTerminalView?
    @PerceptionIgnored private var doubleShift = DoubleShift()
    @PerceptionIgnored private var monitor: Any?
    @PerceptionIgnored private var asking = false

    var folder: String? {
        get { Tour.defaults.string(forKey: "TerminalFolder") }
        set { Tour.defaults.set(newValue, forKey: "TerminalFolder") }
    }

    var shellID: pid_t? {
        guard let process = view?.process, process.running else { return nil }
        return process.shellPid
    }

    var screenText: String {
        view.map { String(decoding: $0.getTerminal().getBufferAsData(), as: UTF8.self) } ?? ""
    }

    var hasKeyboard: Bool {
        view.map { $0.window?.firstResponder === $0 } ?? false
    }

    func open() {
        if let view {
            isShown = true
            view.window?.makeFirstResponder(view)
            return
        }
        var isFolder: ObjCBool = false
        if let folder, FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue {
            start(in: folder)
            return
        }
        guard !asking else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the folder the terminal opens in."
        panel.prompt = "Open Terminal"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        asking = true
        panel.runOnREX { response in
            self.asking = false
            guard response == .OK, let url = panel.url else { return }
            self.folder = url.path
            self.start(in: url.path)
        }
    }

    func type(_ line: String) {
        view?.send(txt: line + "\r")
    }

    func hide() {
        isShown = false
    }

    func end() {
        view?.process.terminate()
        view = nil
    }

    func watchForDoubleShift() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: DoubleShift.watched) { event in
            let input = DoubleShift.input(for: event)
            let time = event.timestamp
            MainActor.assumeIsolated { TerminalPanel.shared.notice(input, at: time) }
            return event
        }
    }

    private func notice(_ input: DoubleShift.Input, at time: TimeInterval) {
        if doubleShift.take(input, at: time, within: NSEvent.doubleClickInterval) {
            if isShown { hide() } else { open() }
        }
    }

    private func start(in folder: String) {
        let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: height))
        view.processDelegate = self
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        let shell = getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) } ?? "/bin/zsh"
        view.startProcess(executable: shell, environment: environment.map { "\($0.key)=\($0.value)" },
                          execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: folder)
        self.view = view
        isShown = true
    }
}

extension TerminalPanel: @preconcurrency LocalProcessTerminalViewDelegate {
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        view = nil
        isShown = false
    }
}

/// The terminal under every tab, as IntelliJ docks its own, with a divider to drag it taller.
struct TerminalPane: View {
    let terminal: TerminalPanel

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        if terminal.isShown, let view = terminal.view {
            VStack(spacing: 0) {
                TrackDivider(begin: {
                    let start = terminal.height
                    let most = (view.window?.contentView?.bounds.height ?? 800) * 0.75
                    return { terminal.height = min(most, max(120, start - $0)) }
                }, reset: { terminal.height = TerminalPanel.startHeight })
                HStack {
                    Text("TERMINAL")
                        .panelHeading()
                    Spacer()
                    CloseMark(label: "Hide the terminal", help: "Hide. The shell keeps running") { terminal.hide() }
                }
                .padding(.horizontal, 14).padding(.vertical, 5)
                .background(Theme.swiftUIPanel)
                TerminalHost(terminal: view).namesASample()
            }
            .frame(height: terminal.height)
        }
    }
}

private struct TerminalHost: NSViewRepresentable {
    let terminal: LocalProcessTerminalView

    func makeNSView(context: Context) -> TerminalContainer { TerminalContainer(terminal) }

    func updateNSView(_ container: TerminalContainer, context: Context) {}
}

/// Holds the one terminal view, so the shell outlives the panel each time it is hidden or redrawn for a theme.
private final class TerminalContainer: NSView {
    private let terminal: LocalProcessTerminalView

    init(_ terminal: LocalProcessTerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        terminal.removeFromSuperview()
        terminal.frame = bounds
        terminal.autoresizingMask = [.width, .height]
        addSubview(terminal)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        terminal.nativeBackgroundColor = Theme.background
        terminal.nativeForegroundColor = Theme.text
        window.makeFirstResponder(terminal)
    }
}
