#if os(macOS)
import AppKit
import WebKit

/// The desktop shell owns lifecycle, menus, file picking and downloads; all
/// browser UI is shared.
@MainActor
final class WebAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate,
                            WKScriptMessageHandler {
    private var window: NSWindow!
    private var webView: WKWebView!
    private var process: Process?
    private var pending = Data()
    private var localURL: URL?
    private var stopping = false
    /// `--check`: works the wrapper's own parts as a person would, then quits. See `check()`.
    private let checking = CommandLine.arguments.contains("--check")
    private let dock = TerminalDock()

    func applicationDidFinishLaunching(_ notification: Notification) {
        webView = makeTab(configuration: WKWebViewConfiguration())
        window = webView.window
        if checking {
            // Behind the person's own windows, taking no focus.
            window.orderBack(nil)
        } else {
            window.setFrameAutosaveName("REX Web")
            window.center(); window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        dock.changed = { [weak self] in self?.layoutTabs() }
        dock.watchForDoubleShift { [weak self] in NSApp.keyWindow ?? self?.window }
        menu()
        do { try start() } catch { showError(String(describing: error)) }
    }

    /// A tab: a window of its own that macOS gathers into the first one's tab bar, as desktop REX's tabs are.
    private func makeTab(configuration: WKWebViewConfiguration) -> WKWebView {
        let tab = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        tab.title = "REX Web · Development"
        tab.tabbingMode = .preferred
        tab.isReleasedWhenClosed = false
        // A check keeps nothing, and finds nothing the person's own pages kept.
        if checking { configuration.websiteDataStore = .nonPersistent() }
        // The page asks for the terminal, and says its theme, here. A tab the page opened brings its opener's.
        configuration.userContentController.removeScriptMessageHandler(forName: "rex")
        configuration.userContentController.add(self, name: "rex")
        let view = WKWebView(frame: tab.contentView!.bounds, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        let content = TabContent(webView: view, dock: dock)
        content.autoresizingMask = [.width, .height]
        tab.contentView = content
        tab.delegate = self
        content.pane.colour(dock.colours)
        return view
    }

    /// The tab in front, whose page menu commands act on.
    private var frontView: WKWebView { (NSApp.keyWindow?.contentView as? TabContent)?.webView ?? webView }

    /// Every tab laid out again, the terminal in the one in front.
    private func layoutTabs() {
        let front = NSApp.keyWindow ?? window.tabGroup?.selectedWindow ?? window
        if let content = front?.contentView as? TabContent { content.pane.attach() }
        for tab in NSApp.windows {
            guard let content = tab.contentView as? TabContent else { continue }
            content.pane.colour(dock.colours)
            content.needsLayout = true
        }
        if dock.isShown, let view = dock.view { view.window?.makeFirstResponder(view) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if dock.view != nil { layoutTabs() }
    }

    @objc private func openTerminal() { dock.open(over: NSApp.keyWindow ?? window) }

    /// What the page may ask: the terminal shown, never what it runs, and the theme it is drawn in.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == localURL?.host,
              message.frameInfo.securityOrigin.port == localURL?.port ?? -1,
              let body = message.body as? [String: Any] else { return }
        // The page's copy buttons: the web view's own clipboard API refuses a write it does not count as a click's.
        if let text = body["copy"] as? String {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        switch body["terminal"] as? String {
        case "open": dock.open(over: message.webView?.window)
        case "toggle": if dock.isShown { dock.hide() } else { dock.open(over: message.webView?.window) }
        default: break
        }
        if let name = body["theme"] as? String, let colours = TerminalColours.named(name) {
            dock.colours = colours
            layoutTabs()
        }
    }

    @objc private func newTab() {
        guard let localURL else { return }
        let view = makeTab(configuration: WKWebViewConfiguration())
        if let front = NSApp.keyWindow ?? window, let tab = view.window { front.addTabbedWindow(tab, ordered: .above) }
        view.window?.makeKeyAndOrderFront(nil)
        view.load(URLRequest(url: localURL))
    }

    @objc private func goToTab(_ item: NSMenuItem) {
        let tabs = (NSApp.keyWindow ?? window).tabbedWindows ?? [NSApp.keyWindow ?? window]
        if tabs.indices.contains(item.tag) { tabs[item.tag].makeKeyAndOrderFront(nil) }
    }

    /// Closes every tab of the window in front, as Close Window does on the desktop.
    @objc private func closeWindow() {
        guard let front = NSApp.keyWindow ?? window else { return }
        for tab in front.tabbedWindows ?? [front] { tab.performClose(nil) }
    }

    /// window.open, as New Tab asks for: a tab beside the one that asked. A link to anywhere else, as Check for
    /// Updates' Download, opens in the person's browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        guard url.host == localURL?.host, url.port == localURL?.port else {
            if ["https", "http"].contains(url.scheme ?? ""), navigationAction.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
            return nil
        }
        let view = makeTab(configuration: configuration)
        if let front = webView.window, let tab = view.window { front.addTabbedWindow(tab, ordered: .above) }
        view.window?.makeKeyAndOrderFront(nil)
        return view
    }

    private func start() throws {
        let arguments = CommandLine.arguments
        let root: URL
        if let i = arguments.firstIndex(of: "--root"), arguments.indices.contains(i + 1) {
            root = URL(fileURLWithPath: arguments[i + 1])
        } else {
            root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        if let icon = NSImage(contentsOf: root.appendingPathComponent("Resources/REX.icns")) {
            NSApp.applicationIconImage = icon
        }
        let candidates = [ProcessInfo.processInfo.environment["REX_NODE"], "/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw NSError(domain: "REX", code: 1, userInfo: [NSLocalizedDescriptionKey: "Node.js 22 or later is needed by this development wrapper."])
        }
        let child = Process(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: node)
        // One port, so the page keeps one origin and its saved settings, and any
        // other when another copy holds it.
        child.arguments = [root.appendingPathComponent("WebUI/server.mjs").path, "--port", "5174", "--any-port-if-busy"]
        child.currentDirectoryURL = root
        child.standardOutput = output
        child.standardError = FileHandle.standardError
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // End of file: the server has gone, and the handler would otherwise be called again at once, for ever.
            if data.isEmpty { handle.readabilityHandler = nil; return }
            Task { @MainActor in self?.receive(data) }
        }
        child.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.stopping else { return }
                self.showError("The local web engine stopped. See the launch terminal for its error.")
            }
        }
        process = child
        try child.run()
    }

    private func receive(_ data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 10) {
            let line = pending[..<newline]
            pending.removeSubrange(...newline)
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["ready"] as? Bool == true, let address = object["url"] as? String,
                  let url = URL(string: address) else { continue }
            localURL = url
            webView.load(URLRequest(url: url))
            if checking { Task { await check() } }
        }
    }

    private func showError(_ text: String) {
        let safe = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        webView.loadHTMLString("<body style='font:15px system-ui;padding:50px'><h1>REX Web</h1><p>\(safe)</p><p>Run npm install and npm run build in WebUI, and build the rex executable.</p></body>", baseURL: nil)
    }

    private func menu() {
        let menu = NSMenu()
        let appItem = NSMenuItem(), fileItem = NSMenuItem(), editItem = NSMenuItem()
        let app = NSMenu(), file = NSMenu(title: "File"), edit = NSMenu(title: "Edit")
        app.addItem(withTitle: "Quit REX Web", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        file.addItem(withTitle: "New Tab", action: #selector(newTab), keyEquivalent: "t").target = self
        file.addItem(withTitle: "Open Alignment…", action: #selector(openAlignment), keyEquivalent: "o").target = self
        file.addItem(withTitle: "Open Terminal", action: #selector(openTerminal), keyEquivalent: "").target = self
        file.addItem(.separator())
        file.addItem(withTitle: "Close Tab", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(withTitle: "Close Window", action: #selector(closeWindow), keyEquivalent: "W").target = self
        let tabs = NSMenu(title: "Go to Tab"), tabsItem = NSMenuItem(title: "Go to Tab", action: nil, keyEquivalent: "")
        for number in 1...9 {
            let item = NSMenuItem(title: "Tab \(number)", action: #selector(goToTab(_:)), keyEquivalent: "\(number)")
            item.keyEquivalentModifierMask = [.option]; item.tag = number - 1; item.target = self
            tabs.addItem(item)
        }
        tabsItem.submenu = tabs; file.addItem(tabsItem)
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        appItem.submenu = app; fileItem.submenu = file; editItem.submenu = edit
        menu.addItem(appItem); menu.addItem(fileItem); menu.addItem(editItem); NSApp.mainMenu = menu
    }

    @objc private func openAlignment() {
        let picker = NSOpenPanel(); picker.allowsMultipleSelection = true; picker.canChooseDirectories = false
        let view = frontView
        picker.beginSheetModal(for: view.window ?? window) { response in
            guard response == .OK,
                  let data = try? JSONSerialization.data(withJSONObject: picker.urls.map(\.path)),
                  let paths = String(data: data, encoding: .utf8) else { return }
            view.evaluateJavaScript("for (const path of \(paths)) window.rex.openPath(path)")
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Saved sessions, screenshots and timings are links with a download attribute, to blob: and data: addresses.
        if navigationAction.shouldPerformDownload { decisionHandler(.download); return }
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if url.host == localURL?.host && url.port == localURL?.port || url.scheme == "about" { decisionHandler(.allow) }
        else { if navigationAction.navigationType == .linkActivated { NSWorkspace.shared.open(url) }; decisionHandler(.cancel) }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    /// Asks where, as Safari would for a file the page saves.
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        panel.beginSheetModal(for: NSApp.keyWindow ?? window) { response in completionHandler(response == .OK ? panel.url : nil) }
    }

    /// File inputs: choosing BAMs and indexes, a folder, or a session to open.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = !parameters.allowsDirectories
        panel.beginSheetModal(for: webView.window ?? window) { response in completionHandler(response == .OK ? panel.urls : nil) }
    }

    /// prompt(), which Open Track asks a path with.
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: webView.window ?? window) { response in completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil) }
        answer(alert, typing: "REX check", into: field)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: webView.window ?? window) { _ in completionHandler() }
        answer(alert)
    }

    /// confirm(), which Export asks before replacing a file with, and Settings before deleting the name indexes.
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: webView.window ?? window) { response in completionHandler(response == .alertFirstButtonReturn) }
        answer(alert)
    }

    /// In a check, a panel is answered as a person would: text typed, then its default button clicked.
    private func answer(_ alert: NSAlert, typing text: String? = nil, into field: NSTextField? = nil) {
        guard checking else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if let text { field?.stringValue = text }
            alert.buttons.first?.performClick(nil)
        }
    }

    /// Works New Tab, Go to Tab, the page's confirm, prompt and alert, and Close Tab, then prints what each did as one
    /// line of JSON and quits, failing when any did not do what it should. Only the wrapper is checked: the page opens
    /// nothing.
    private func check() async {
        func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func ready(_ view: WKWebView) async -> Bool {
            for _ in 0..<100 {
                if !view.isLoading, (try? await view.evaluateJavaScript("typeof window.rex === 'object'")) as? Bool == true { return true }
                await pause(0.1)
            }
            return false
        }
        var found: [String: Any] = ["loaded": await ready(webView)]
        newTab()
        let second = ((window.tabbedWindows ?? []).first { $0 !== window }?.contentView as? TabContent)?.webView
        found["tabs"] = window.tabbedWindows?.count ?? 1
        found["secondLoaded"] = second == nil ? false : await ready(second!)
        let goTo = NSMenuItem(); goTo.tag = 0
        goToTab(goTo)
        found["goToTab"] = window.tabGroup?.selectedWindow === window
        found["confirm"] = (try? await webView.evaluateJavaScript("confirm('Replace it?')")) as? Bool ?? false
        found["prompt"] = (try? await webView.evaluateJavaScript("prompt('Path?', '')")) as? String ?? NSNull()
        found["alert"] = (try? await webView.evaluateJavaScript("alert('Done'); true")) as? Bool ?? false
        // Copying: the region box's copy button, through the page's own path, puts the view's region on the
        // pasteboard. What the pasteboard held before is put back.
        let pasteboard = NSPasteboard.general
        let held = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        _ = try? await webView.evaluateJavaScript("document.querySelector('#copy-region').click(); true")
        await pause(0.3)
        found["copy"] = pasteboard.string(forType: .string) == "chr17:7668001-7670000"
        pasteboard.clearContents()
        pasteboard.writeObjects(held.map { pieces in
            let item = NSPasteboardItem()
            for (type, data) in pieces { item.setData(data, forType: type) }
            return item
        })
        second?.window?.performClose(nil)
        await pause(0.3)
        found["tabsAfterClose"] = window.tabbedWindows?.count ?? 1
        // The terminal, in a folder of the check's own: started and docked in the tab in front, then hidden with
        // its shell still running, then ended.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rex-check-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        dock.start(in: folder.path)
        await pause(1)
        let content = window.contentView as? TabContent
        found["terminal"] = dock.isRunning && content?.pane.holdsTerminal == true && content?.pane.isHidden == false
        dock.hide()
        await pause(0.2)
        found["terminalHidden"] = dock.isRunning && content?.pane.isHidden == true
        // The page's File menu offers it in the wrapper, and its asking shows the same shell again.
        found["menuItem"] = (try? await webView.evaluateJavaScript("!document.querySelector('#open-terminal').hidden")) as? Bool ?? false
        _ = try? await webView.evaluateJavaScript("window.webkit.messageHandlers.rex.postMessage({ terminal: 'open' }); true")
        await pause(0.3)
        found["pageOpens"] = dock.isShown && content?.pane.isHidden == false && content?.pane.holdsTerminal == true
        dock.end()
        try? FileManager.default.removeItem(at: folder)
        let passed = found["loaded"] as? Bool == true && found["tabs"] as? Int == 2 && found["secondLoaded"] as? Bool == true
            && found["goToTab"] as? Bool == true && found["confirm"] as? Bool == true && found["prompt"] as? String == "REX check"
            && found["alert"] as? Bool == true && found["copy"] as? Bool == true && found["tabsAfterClose"] as? Int == 1
            && found["terminal"] as? Bool == true && found["terminalHidden"] as? Bool == true
            && found["menuItem"] as? Bool == true && found["pageOpens"] as? Bool == true
        found["passed"] = passed
        if let data = try? JSONSerialization.data(withJSONObject: found, options: [.sortedKeys]) { print(String(decoding: data, as: UTF8.self)) }
        stopping = true; process?.terminate()
        exit(passed ? 0 : 1)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { stopping = true; dock.end(); process?.terminate() }
}

let app = NSApplication.shared
let delegate = WebAppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
#else
import Foundation
FileHandle.standardError.write(Data("REXWebApp is the macOS wrapper. On this platform run WebUI/server.mjs in a browser.\n".utf8))
#endif
