#if os(macOS)
import AppKit
import SwiftTerm
import WebKit

/// The one terminal the wrapper keeps for the whole app, along the bottom of its window, as desktop REX's
/// TerminalPanel: the person's login shell in the folder they chose, opened from File or with Shift pressed twice.
/// Only the person types into it. The page can ask for it to be shown, never what it runs.
@MainActor
final class TerminalDock: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
    static let startHeight: CGFloat = 260

    private(set) var view: LocalProcessTerminalView?
    private(set) var isShown = false
    var height = startHeight
    /// Lays the tabs out again: the terminal shown, hidden, or moved to the tab in front.
    var changed: () -> Void = {}
    var colours = TerminalColours.light { didSet { apply() } }
    private var asking = false
    private var doubleShift = DoubleShift()
    private var monitor: Any?

    var folder: String? {
        get { UserDefaults.standard.string(forKey: "TerminalFolder") }
        set { UserDefaults.standard.set(newValue, forKey: "TerminalFolder") }
    }

    var isRunning: Bool { view?.process.running ?? false }

    func open(over window: NSWindow?) {
        if let view {
            isShown = true
            changed()
            view.window?.makeFirstResponder(view)
            return
        }
        var isFolder: ObjCBool = false
        if let folder, FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue {
            start(in: folder)
            return
        }
        guard !asking, let window else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the folder the terminal opens in."
        panel.prompt = "Open Terminal"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        asking = true
        panel.beginSheetModal(for: window) { response in
            self.asking = false
            guard response == .OK, let url = panel.url else { return }
            self.folder = url.path
            self.start(in: url.path)
        }
    }

    func hide() {
        isShown = false
        changed()
    }

    /// Ends the shell, as quitting does.
    func end() {
        view?.process.terminate()
        view = nil
        isShown = false
    }

    func watchForDoubleShift(over window: @escaping () -> NSWindow?) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: DoubleShift.watched) { event in
            let input = DoubleShift.input(for: event), time = event.timestamp
            MainActor.assumeIsolated {
                if self.doubleShift.take(input, at: time, within: NSEvent.doubleClickInterval) {
                    if self.isShown { self.hide() } else { self.open(over: window()) }
                }
            }
            return event
        }
    }

    /// Starts the shell where it is told to, without asking: for a check, in a folder of its own.
    func start(in folder: String) {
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
        apply()
        isShown = true
        changed()
        view.window?.makeFirstResponder(view)
    }

    private func apply() {
        view?.nativeBackgroundColor = colours.background
        view?.nativeForegroundColor = colours.text
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        view = nil
        isShown = false
        changed()
    }
}

/// The page's theme, as style.css has its tokens, for the pane the terminal sits in.
struct TerminalColours {
    let background: NSColor, panel: NSColor, text: NSColor, dim: NSColor, grid: NSColor

    static let light = TerminalColours(background: rgb(0xffffff), panel: rgb(0xf4f5f7), text: rgb(0x1b2028), dim: rgb(0x67717e), grid: rgb(0xd8dce2))
    static let dark = TerminalColours(background: rgb(0x181a1f), panel: rgb(0x202329), text: rgb(0xdee4ee), dim: rgb(0x8c96a5), grid: rgb(0x3a3f48))
    static let matrix = TerminalColours(background: rgb(0x000804), panel: rgb(0x03120a), text: rgb(0x00ff66), dim: rgb(0x009646), grid: rgb(0x004422))

    static func named(_ name: String) -> TerminalColours? {
        ["light": light, "dark": dark, "matrix": matrix][name]
    }

    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 0xff) / 255, green: CGFloat(value >> 8 & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

/// Two taps of Shift with nothing between them, as desktop REX's DoubleShift counts them.
struct DoubleShift {
    enum Input {
        case shiftDown, shiftUp, other
    }

    static let watched: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown,
                                                 .otherMouseDown, .scrollWheel]

    private var lastTap: TimeInterval?
    private var held = false
    private var clean = false

    static func input(for event: NSEvent) -> Input {
        guard event.type == .flagsChanged, event.keyCode == 56 || event.keyCode == 60 else { return .other }
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        if modifiers == .shift { return .shiftDown }
        return modifiers.isEmpty ? .shiftUp : .other
    }

    mutating func take(_ input: Input, at time: TimeInterval, within interval: TimeInterval) -> Bool {
        switch input {
        case .shiftDown:
            held = true
            clean = true
        case .other:
            lastTap = nil
            clean = false
        case .shiftUp:
            guard held else { return false }
            held = false
            guard clean else { return false }
            if let lastTap, time - lastTap <= interval {
                self.lastTap = nil
                return true
            }
            lastTap = time
        }
        return false
    }
}

/// A tab: its page above, and the terminal under it while one is shown, as IntelliJ docks its own.
@MainActor
final class TabContent: NSView {
    let webView: WKWebView
    let pane: TerminalPane

    init(webView: WKWebView, dock: TerminalDock) {
        self.webView = webView
        pane = TerminalPane(dock: dock)
        super.init(frame: webView.frame)
        addSubview(webView)
        addSubview(pane)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let height = pane.dock.isShown && pane.holdsTerminal ? min(pane.dock.height, bounds.height * 0.75) : 0
        pane.isHidden = height == 0
        pane.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        webView.frame = NSRect(x: 0, y: height, width: bounds.width, height: bounds.height - height)
    }
}

/// The docked pane: a divider to drag it taller, a TERMINAL header with a button that hides it, and the shell.
@MainActor
final class TerminalPane: NSView {
    let dock: TerminalDock
    private let header = NSView(), title = NSTextField(labelWithString: "TERMINAL"), host = NSView(), divider = NSView()
    private let hideButton = NSButton()
    private var dragStart: (location: CGFloat, height: CGFloat)?
    private static let headerHeight: CGFloat = 24

    init(dock: TerminalDock) {
        self.dock = dock
        super.init(frame: .zero)
        wantsLayer = true
        header.wantsLayer = true
        divider.wantsLayer = true
        title.font = .systemFont(ofSize: 9, weight: .semibold)
        hideButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Hide the terminal")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        hideButton.isBordered = false
        hideButton.toolTip = "Hide. The shell keeps running"
        hideButton.target = self
        hideButton.action = #selector(hide)
        header.addSubview(title)
        header.addSubview(hideButton)
        addSubview(host)
        addSubview(header)
        addSubview(divider)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var holdsTerminal: Bool { dock.view?.superview === host }

    /// Takes the one terminal view, so the shell outlives the pane each time a tab comes to the front.
    func attach() {
        guard let view = dock.view, view.superview !== host else { return }
        view.removeFromSuperview()
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)
    }

    func colour(_ colours: TerminalColours) {
        layer?.backgroundColor = colours.background.cgColor
        header.layer?.backgroundColor = colours.panel.cgColor
        divider.layer?.backgroundColor = colours.grid.cgColor
        title.textColor = colours.dim
        hideButton.contentTintColor = colours.dim
    }

    override func layout() {
        super.layout()
        let top = bounds.height
        divider.frame = NSRect(x: 0, y: top - 1, width: bounds.width, height: 1)
        header.frame = NSRect(x: 0, y: top - 1 - Self.headerHeight, width: bounds.width, height: Self.headerHeight)
        title.sizeToFit()
        title.frame.origin = NSPoint(x: 14, y: (Self.headerHeight - title.frame.height) / 2)
        hideButton.frame = NSRect(x: bounds.width - 30, y: 4, width: 16, height: 16)
        host.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, top - 1 - Self.headerHeight))
    }

    @objc private func hide() { dock.hide() }

    // Dragging the pane's top edge sets its height; a double click puts it back.
    override func resetCursorRects() {
        addCursorRect(NSRect(x: 0, y: bounds.height - 5, width: bounds.width, height: 5), cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.y >= bounds.height - 5 else { return super.mouseDown(with: event) }
        if event.clickCount == 2 {
            dock.height = TerminalDock.startHeight
            dock.changed()
            return
        }
        dragStart = (event.locationInWindow.y, dock.height)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart, let content = window?.contentView else { return super.mouseDragged(with: event) }
        dock.height = min(content.bounds.height * 0.75, max(120, dragStart.height + event.locationInWindow.y - dragStart.location))
        dock.changed()
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        super.mouseUp(with: event)
    }
}
#endif
