import AppKit
import SwiftUI
import GBCore

/// Drives REX through a scripted sequence and snapshots its own window.
///
/// The GIFs in HOW_IT_WORKS.md are produced by this rather than recorded by
/// hand, so they can be regenerated whenever the interface changes instead of
/// quietly going stale. It calls the same model methods the controls call, and
/// captures the window's own views, so what lands in a frame is exactly what
/// the app draws. No synthetic input and no screen recording permission.
///
/// Runs only when launched with `--tour <script> --tour-out <dir>`; nothing
/// here is reachable in normal use. The script format is described in
/// tools/tour/README.md.
@MainActor
final class Tour {

    struct Request {
        let script: URL
        let output: URL
        /// Relative paths in a script resolve against this.
        let root: URL
    }

    static let request: Request? = {
        let arguments = CommandLine.arguments
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
                return nil
            }
            return arguments[index + 1]
        }
        guard let script = value(after: "--tour"), let output = value(after: "--tour-out") else {
            return nil
        }
        let root = value(after: "--tour-root") ?? FileManager.default.currentDirectoryPath
        return Request(script: URL(fileURLWithPath: script),
                       output: URL(fileURLWithPath: output),
                       root: URL(fileURLWithPath: root))
    }()

    static var isActive: Bool { request != nil }

    /// Where a view remembers a choice of its own: the person's defaults, or
    /// during a tour a domain of the tour's own, emptied as it starts, so a
    /// tour leaves the person's settings as they were.
    static let defaults: UserDefaults = {
        let domain = "nl.hartwigmedicalfoundation.REX.tour"
        guard isActive, let tour = UserDefaults(suiteName: domain) else { return .standard }
        tour.removePersistentDomain(forName: domain)
        return tour
    }()

    /// A theme change rebuilds the browser view and runs its onAppear again,
    /// which must not start a second tour.
    private static var started = false

    static func startOnce(model: BrowserModel) {
        guard let request, !started else { return }
        started = true
        let tour = Tour(model: model, request: request)
        Task { @MainActor in
            await tour.run()
            // Not NSApp.terminate: AppKit will not quit while a sheet is up, as a
            // tour can leave one, and nothing is saved after a tour.
            exit(0)
        }
    }

    /// The tab in front, as a person acts on it: the one the tour began
    /// with, until a tab or a session takes its place.
    private var model: BrowserModel { Workspace.shared?.active ?? first }
    private let first: BrowserModel
    private let request: Request
    private var frames: [(file: String, hold: Double)] = []
    private var problems: [String] = []
    /// What a `drag` measured, written beside the frames.
    private var measurements: [String] = []
    private lazy var stalls = StallWatch(samples: request.output)

    // What is drawn over a frame to show what is being done, as distinct from
    // what the app draws. All of it in window coordinates.
    private var pointer: NSPoint?
    private var pressed = false
    private var ripple: CGFloat?
    private var badge: String?
    private var caption: String?
    private var highlight: String?
    private var sweep: (from: NSPoint, to: NSPoint)?
    /// A control the pointer stays on while it moves, as a divider does when
    /// dragged.
    private var following: String?
    /// The last snapshot of the app, reused while only the pointer moves.
    private var base: NSBitmapImageRep?
    private var lastField = ""
    private var typed: [String: String] = [:]

    private init(model: BrowserModel, request: Request) {
        first = model
        self.request = request
    }

    // MARK: - Running

    private func run() async {
        try? FileManager.default.createDirectory(at: request.output,
                                                 withIntermediateDirectories: true)
        guard let text = try? String(contentsOf: request.script, encoding: .utf8) else {
            problems.append("could not read \(request.script.path)")
            finish()
            return
        }

        // Whoever is using the machine keeps their mouse: the window lets it
        // pass straight through, so no hover, guide line or stray click from
        // the real pointer lands in a frame. Set before the first layout, so
        // a pointer already over the window has nothing to catch.
        window?.ignoresMouseEvents = true

        // Let the window finish its first layout before anything is asked of it.
        try? await Task.sleep(for: .milliseconds(600))
        window?.ignoresMouseEvents = true

        // Nothing holds keyboard focus, so a focus ring is not in every frame
        // and no keystroke meant for another app can land in a text field.
        window?.makeFirstResponder(nil)
        // A tour runs behind other windows, where App Nap would throttle it:
        // frames would wait on timers, and every pause would look like a hang.
        let awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Recording a tour")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        stalls.start()

        for (number, raw) in text.split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            stalls.command = line
            do {
                try await perform(line)
            } catch {
                problems.append("line \(number + 1): \(line): \(error)")
            }
        }
        finish()
    }

    private func finish() {
        // The concat demuxer ignores the duration of the last entry unless the
        // file is named once more after it.
        var list = frames.map { "file '\($0.file)'\nduration \($0.hold)" }
        if let last = frames.last { list.append("file '\(last.file)'") }
        try? list.joined(separator: "\n").appending("\n")
            .write(to: request.output.appendingPathComponent("frames.txt"),
                   atomically: true, encoding: .utf8)
        if !problems.isEmpty {
            try? problems.joined(separator: "\n").appending("\n")
                .write(to: request.output.appendingPathComponent("problems.txt"),
                       atomically: true, encoding: .utf8)
        }
        // A quarter of a second is where a pause starts to feel like one;
        // the spinning pointer comes after about two.
        measurements += stalls.worst(over: 0.25).map {
            String(format: "stall %.2f s during %@", $0.seconds, $0.command)
        }
        if !measurements.isEmpty {
            try? measurements.joined(separator: "\n").appending("\n")
                .write(to: request.output.appendingPathComponent("measurements.txt"),
                       atomically: true, encoding: .utf8)
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: - Commands

    private func perform(_ line: String, settles: Bool = true) async throws {
        let split = line.split(separator: " ", maxSplits: 1).map(String.init)
        let command = split[0].lowercased()
        let rest = split.count > 1 ? split[1].trimmingCharacters(in: .whitespaces) : ""
        let words = rest.split(separator: " ").map(String.init)

        switch command {
        case "during":
            // during <command> : run it, then a frame every half second
            // until the app is idle, to show what it looks like meanwhile.
            try await perform(rest, settles: false)
            for _ in 0..<60 where isBusy {
                capture(hold: 0.5)
                try? await Task.sleep(for: .milliseconds(500))
            }

        case "size":
            guard words.count == 2, let width = Double(words[0]), let height = Double(words[1])
            else { throw Failure("size <width> <height>") }
            window?.setContentSize(NSSize(width: width, height: height))
            window?.center()

        case "open":
            model.open(path: resolve(rest))
            // The open runs off the main actor, and the jump to the first read
            // runs once it lands.
            for _ in 0..<300 where !model.opening.isEmpty {
                try await Task.sleep(for: .milliseconds(100))
            }
            try await Task.sleep(for: .milliseconds(800))

        case "opensession":
            // opensession <file> : what File, Open Session does with it: a
            // session REX saved, an .xml or a .rexsession, in place of the
            // tabs, waited for until every tab is as it was saved; or IGV's
            // own .xml as a tab of its own, waited for until its files open.
            guard let workspace = Workspace.shared else { throw Failure("opensession: no window") }
            let url = URL(fileURLWithPath: resolve(rest))
            if Sessions.isIGVsOwn(url) {
                Sessions.openIGV(url, into: workspace)
                try await Task.sleep(for: .milliseconds(300))
                for _ in 0..<300 where !model.opening.isEmpty {
                    try await Task.sleep(for: .milliseconds(100))
                }
                try await Task.sleep(for: .milliseconds(800))
            } else {
                guard let task = Sessions.open(url, into: workspace) else { throw Failure("could not open \(rest)") }
                await task.value
            }

        case "goto":
            model.goToAnything(rest)

        case "savesession":
            // savesession <path> : what Save Session As does, to that file.
            guard let workspace = Workspace.shared else { throw Failure("no workspace") }
            Sessions.save(workspace, to: URL(fileURLWithPath: resolve(rest)))

        case "sessioncheck":
            // sessioncheck : the tabs saved, opened again in their place and
            // taken down once more; every field that came back otherwise is
            // listed.
            guard let workspace = Workspace.shared else { throw Failure("no workspace") }
            await settle()
            let file = request.output.appendingPathComponent("check.\(Session.sharedExtension)")
            let before = workspace.session().session
            try before.write(to: file.path)
            guard let task = Sessions.open(file, into: workspace) else { throw Failure("could not open the check") }
            await task.value
            await settle()
            let differences = Self.differences(before, workspace.session().session)
            measurements.append("sessioncheck \(counted(before.tabs.count, "tab")): "
                                + (differences.isEmpty ? "the same" : differences.joined(separator: "; ")))

        case "frame":
            await settle()
            capture(hold: Double(rest) ?? 1.2)

        case "sleep":
            try await Task.sleep(for: .seconds(Double(rest) ?? 0.5))

        case "drawcheck":
            // drawcheck : each read view drawn with its paths built as before
            // and as now, and the two bitmaps held to each other byte by byte.
            await settle()
            measurements += drawChecks()

        case "timed":
            // timed <label> <command> : runs the command and times it until the
            // view has landed and every read view shows its whole picture, and
            // how long the main thread was held at most meanwhile.
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw Failure("timed <label> <command>") }
            let watch = MainThreadWatch()
            watch.start()
            let began = DispatchTime.now().uptimeNanoseconds
            try await perform(parts[1], settles: false)
            let deadline = Date().addingTimeInterval(120)
            var landedAt: UInt64?
            while Date() < deadline {
                let landed = !model.isLoading && model.opening.isEmpty && model.renderedLocus == model.locus
                if landed, landedAt == nil { landedAt = DispatchTime.now().uptimeNanoseconds }
                if landed, readViews().allSatisfy({ $0.viewLocus == model.renderedLocus && $0.showsItsPicture }) {
                    break
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            window?.displayIfNeeded()
            let now = DispatchTime.now().uptimeNanoseconds
            let elapsed = Double(now - began) / 1e6, landed = Double((landedAt ?? now) - began) / 1e6
            measurements.append(String(format: "timed %@ %.1f ms, held %.1f ms, landed %.1f ms", parts[0], elapsed,
                                       watch.stop() * 1000, landed))

        case "pickbases":
            // pickbases <from> <to> [hold] : what Select Bases and a drag
            // across a read do, on the topmost read of the first view covering
            // both; with hold, the drag is not let go.
            let ends = words.compactMap { Int($0.replacingOccurrences(of: ",", with: "")) }
            guard ends.count == 2 else { throw Failure("pickbases <from> <to> [hold]") }
            let hold = words.last == "hold"
            guard readViews().contains(where: { $0.tourPickBases(from: ends[0] - 1, to: ends[1] - 1, hold: hold) }) else {
                throw Failure("no read covers \(rest)")
            }

        case "redactedshot":
            // redactedshot : what the screenshot button saves, names covered,
            // written beside the frames rather than to Downloads, and not copied.
            await settle()
            guard let window, let shot = Screenshot.capture(window) else { throw Failure("no window") }
            let name = String(format: "redacted-%04d.png", frames.count + 1)
            let covered = try Screenshot.save(shot.image, covering: model.screenshotNames(), drawn: shot.names,
                                              to: request.output.appendingPathComponent(name),
                                              sources: model.sources.flatMap { [$0.path, $0.indexPath] }, copy: false)
            measurements.append("redactedshot \(name): \(covered) covered, \(shot.names.count) of them drawn names")

        case "menu":
            // menu <title> : each item of that menu, with its keys.
            guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == rest })?.submenu else {
                throw Failure("no menu called \(rest)")
            }
            for item in menu.items where !item.isSeparatorItem {
                let flags = item.keyEquivalentModifierMask
                let keys = (flags.contains(.command) ? "⌘" : "") + (flags.contains(.shift) ? "⇧" : "")
                    + (flags.contains(.option) ? "⌥" : "") + item.keyEquivalent
                measurements.append("menu \(rest): \(item.title) \(keys)")
            }

        case "setkey":
            // setkey <command> <key|none> : a key chosen in Keybindings, as
            // typing it there does, the menus brought up to date with it.
            guard words.count == 2, let chosen = KeyCommand.named(words[0]),
                  words[1] == "none" || Shortcut(words[1]) != nil else {
                throw Failure("setkey <command> <key|none>, with a command from KeyCommand.all or KeyCommand.alone")
            }
            PreferencesStore.shared.preferences.keybindings.set(Shortcut(words[1]), for: chosen)
            Keybindings.refreshMenus()
            await settle()

        case "keybindings":
            // keybindings : the Keybindings window, its picture written beside
            // the frames as keybindings.png and each command's key to
            // measurements.txt.
            KeybindingsWindow.show()
            await settle()
            guard let view = KeybindingsWindow.window?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("no Keybindings window") }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw Failure("no picture of Keybindings") }
            try ReadOnly.write(png, to: request.output.appendingPathComponent("keybindings.png").path,
                               against: model.sources.flatMap { [$0.path, $0.indexPath] })
            for command in KeyCommand.all + KeyCommand.alone {
                measurements.append("keybindings: \(command.name) \(command.shortcut?.description ?? "none")")
            }
            measurements.append("keybindings: single keys \(model.preferences.keysAlone ? "on" : "off")")
            KeybindingsWindow.window?.close()

        case "about":
            // about : the window About REX opens, its picture written beside
            // the frames as about.png and its lines to measurements.txt.
            AboutWindow.show()
            await settle()
            guard let view = AboutWindow.window?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("no About window") }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw Failure("no picture of About") }
            try ReadOnly.write(png, to: request.output.appendingPathComponent("about.png").path,
                               against: model.sources.flatMap { [$0.path, $0.indexPath] })
            measurements.append("about: \(Build.summary); \(Build.identifiers)")
            AboutWindow.window?.close()

        case "onboarding":
            // onboarding [page] : the onboarding window at a page, from 1, its
            // picture written beside the frames as onboarding-<page>.png.
            let page = max(1, Int(rest.trimmingCharacters(in: .whitespaces)) ?? 1)
            Onboarding.show(model: model, page: page - 1)
            await settle()
            guard let view = Onboarding.window?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw Failure("no onboarding window")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw Failure("no picture of onboarding") }
            try ReadOnly.write(png, to: request.output.appendingPathComponent("onboarding-\(page).png").path,
                               against: model.sources.flatMap { [$0.path, $0.indexPath] })
            Onboarding.window?.close()

        case "sheet":
            // sheet <openurl|genomeurl|locations|slice> : the dialog the File menu opens.
            let names: [String: Notification.Name] = [
                "openurl": .rexOpenURL, "genomeurl": .rexLoadGenomeURL, "locations": .rexLocations, "slice": .rexSlice,
            ]
            guard let name = names[rest] else { throw Failure("no sheet called \(rest)") }
            NotificationCenter.default.post(name: name, object: nil)
            try await Task.sleep(for: .milliseconds(500))

        case "sheetcheck":
            // sheetcheck [shown|none] : writes whether a sheet is up, and is a
            // problem if that is not as given.
            let shown = window?.attachedSheet?.isVisible == true
            measurements.append("sheetcheck: " + (shown ? "shown" : "none"))
            if !rest.isEmpty, rest != (shown ? "shown" : "none") {
                throw Failure("a sheet is \(shown ? "shown" : "not shown"), where \(rest) was expected")
            }

        case "contextmenu":
            // contextmenu <target> : each item of the menu a right click there
            // opens, greyed ones marked, with a line between the groups.
            for item in try contextMenu(at: rest).items {
                measurements.append("contextmenu \(rest): " + (item.isSeparatorItem ? "—"
                    : item.title + (item.isEnabled ? "" : " (greyed)")))
            }

        case "menupick":
            // menupick <item> @ <target> : what choosing that item of the menu
            // a right click there opens does.
            let parts = rest.components(separatedBy: " @ ")
            guard parts.count == 2 else { throw Failure("menupick <item> @ <target>") }
            guard let item = try contextMenu(at: parts[1]).items.first(where: { $0.title == parts[0] }),
                  item.isEnabled, let action = item.action else {
                throw Failure("no \(parts[0]) to choose at \(parts[1])")
            }
            NSApp.sendAction(action, to: item.target, from: item)

        case "tab":
            // tab new|<number>|close <number> : what ⌘T, ⌥ and the number,
            // or the tab's X does.
            guard let workspace = Workspace.shared else { throw Failure("no workspace") }
            if words.first == "close", words.count == 2, let number = Int(words[1]) {
                workspace.closeTab(at: number - 1)
            } else if rest == "new" {
                workspace.addTab(duplicating: workspace.active)
            } else {
                workspace.show(tab: Int(rest) ?? 1)
            }
            try await Task.sleep(for: .milliseconds(300))

        case "stripto":
            // stripto <left|right> <position> : drags the newest strip of
            // bases onto that view's reference, its first base at the position.
            guard words.count == 2, let position = Int(words[1].replacingOccurrences(of: ",", with: "")),
                  let strip = BaseStrip.newest, let window else { throw Failure("stripto <left|right> <position>") }
            var pending: [NSView] = window.contentView.map { [$0] } ?? []
            var references: [SequenceView] = []
            while let view = pending.popLast() {
                if let reference = view as? SequenceView { references.append(reference) }
                pending.append(contentsOf: view.subviews)
            }
            references.sort { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
            guard let reference = words[0] == "right" ? references.last : references.first else {
                throw Failure("no reference track")
            }
            let x = Scale(locus: reference.locus, in: reference).x(position - 1)
            let point = window.convertPoint(toScreen: reference.convert(NSPoint(x: x, y: reference.bounds.midY), to: nil))
            strip.strip.place(at: NSPoint(x: point.x - BaseStripView.lead, y: point.y - BaseStripView.height / 2))

        case "strip":
            // strip : writes where the newest strip of bases sits, the base
            // under its first cell, and how many of its bases the reference
            // under it shares, as its tab counts them.
            guard let strip = BaseStrip.newest?.strip else { throw Failure("no strip of bases") }
            try await Task.sleep(for: .milliseconds(200))
            let shared = strip.reference.map { reference in
                zip(strip.bases, reference).filter { $0 & 0xDF == $1 & 0xDF }.count
            }
            measurements.append("strip: " + (strip.seatedPosition.map { "first base at \($0 + 1)" } ?? "on no track")
                                + ", \(strip.bases.count) bases" + (shared.map { ", \($0) shared with the reference" } ?? ""))

        case "panshown":
            // panshown <bases> <steps> : pans as a drag does, a step at a time
            // with no wait for anything, and after each step records how much
            // of each read view shows reads, as the screen would show it.
            guard let bases = words.first.flatMap(Int.init) else { throw Failure("panshown <bases> <steps>") }
            let steps = words.count > 1 ? Int(words[1]) ?? 1 : 1
            var shares: [String] = []
            for _ in 0..<steps {
                model.pan(by: bases)
                try await Task.sleep(for: .milliseconds(16))
                window?.contentView?.layoutSubtreeIfNeeded()
                for view in readViews() { shares.append(String(format: "%.0f%%", shownShare(view) * 100)) }
            }
            measurements.append("panshown \(bases) x \(steps): reads cover " + shares.joined(separator: " "))

        case "rendercheck":
            // rendercheck : each read view drawn in the background and held
            // byte by byte to the view drawing itself.
            await settle()
            measurements += renderChecks()

        case "rendertime":
            // rendertime [times] : how long a background render of each read view takes.
            await settle()
            measurements += renderTimes(times: Int(rest) ?? 10)

        case "drawtime":
            // drawtime [times] : each read view drawn whole into a bitmap, as
            // the screen draws it, again and again: its median and best time.
            await settle()
            measurements += drawTimes(times: Int(rest) ?? 20)

        case "memory":
            // memory <label> : the app's memory now and at its highest, as
            // Activity Monitor's Memory column counts it.
            await settle()
            measurements.append(memoryLine(label: rest))

        case "zoom":
            // zoom <factor> <steps> [hold] : one frame per step, about the view's centre.
            guard let factor = words.first.flatMap(Double.init) else {
                throw Failure("zoom <factor> <steps> [hold]")
            }
            let steps = words.count > 1 ? Int(words[1]) ?? 1 : 1
            let hold = words.count > 2 ? Double(words[2]) ?? 0.08 : 0.08
            // A pinch zooms about the base under the fingers, so when the
            // pointer is on the canvas it is the anchor.
            let anchor = pointer.flatMap { canvasPosition(at: $0) }
            for _ in 0..<steps {
                model.zoom(by: factor, around: anchor ?? model.locus.centre)
                await settle(0.05)
                capture(hold: hold)
            }

        case "pan":
            // pan <bases> <steps> [hold]
            guard let bases = words.first.flatMap(Int.init) else {
                throw Failure("pan <bases> <steps> [hold]")
            }
            let steps = words.count > 1 ? Int(words[1]) ?? 1 : 1
            let hold = words.count > 2 ? Double(words[2]) ?? 0.06 : 0.06
            for _ in 0..<steps {
                model.pan(by: bases)
                await settle(0.03)
                // Dragging moves the pointer the other way to the view.
                if pressed, let here = pointer, let canvas = alignmentViews.first {
                    pointer = NSPoint(x: here.x - CGFloat(bases) * canvas.tourPointsPerBase,
                                      y: here.y)
                }
                capture(hold: hold)
            }

        case "range":
            // range <from> <to> : what dragging across the ruler does.
            guard words.count == 2,
                  let from = Int(words[0].replacingOccurrences(of: ",", with: "")),
                  let to = Int(words[1].replacingOccurrences(of: ",", with: ""))
            else { throw Failure("range <from> <to>") }
            model.zoomToRange(from: from - 1, to: to)

        case "panel":
            if rest == "none" {
                NotificationCenter.default.post(name: .rexShowPanel, object: nil)
            } else if let panel = SidePanel(rawValue: rest) {
                NotificationCenter.default.post(name: .rexShowPanel, object: panel)
            } else {
                throw Failure("no panel called \(rest)")
            }
            try await Task.sleep(for: .milliseconds(400))

        case "scroll":
            // scroll bottom | top | <fraction> | to <target> : the open side panel.
            // scroll reads bottom | top | <fraction> : the reads of the first view.
            if rest.hasPrefix("reads") {
                let how = rest.dropFirst("reads".count).trimmingCharacters(in: .whitespaces)
                try scrollReads(to: how == "top" ? 0 : Double(how) ?? 1)
            } else if rest.hasPrefix("to ") {
                try scrollPanel(toShow: String(rest.dropFirst(3)))
            } else {
                let fraction = rest == "bottom" ? 1 : rest == "top" ? 0 : Double(rest) ?? 1
                scrollPanel(to: fraction)
            }

        case "set":
            try applySetting(words)

        case "panelkey":
            // panelkey <letter> : what that key alone does in REX's window, F the Filter panel, H Hover.
            guard words.count == 1, let key = words[0].lowercased().first, PanelKeys.act(on: key, in: model) else {
                throw Failure("panelkey <letter>: no panel or Hover for it here")
            }

        case "height":
            // height <sequence|genes> <points> [steps]
            guard words.count >= 2, let target = Double(words[1]) else {
                throw Failure("height <sequence|genes> <points> [steps]")
            }
            let kind: TrackKind = words[0] == "genes" ? .genes : .sequence
            let steps = words.count > 2 ? Int(words[2]) ?? 1 : 1
            let from = model.height(of: kind)
            for step in 1...max(1, steps) {
                let value = from + (target - from) * Double(step) / Double(max(1, steps))
                model.setHeight(value, of: kind)
                await settle(0.03)
                if let following, let target = try? centre(of: following), let here = pointer {
                    pointer = NSPoint(x: here.x, y: target.y)
                }
                capture(hold: 0.05)
            }

        case "tap":
            // tap <target> : a click on the control under the target.
            try await tap(rest)

        case "slice":
            // slice <region;region> <output> [stop] : cut the regions out of the first
            // BAM, as File, Slice a BAM does, with its dialog up to show how it
            // goes. With stop, it is stopped as it starts, as Stop does.
            var parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            let stopping = parts.count == 2 && parts[1].hasSuffix(" stop")
            if stopping { parts[1].removeLast(" stop".count) }
            guard parts.count == 2, let source = model.sources.first?.path else {
                throw Failure("slice <region;region> <output> [stop], with a BAM open")
            }
            NotificationCenter.default.post(name: .rexSlice, object: nil)
            model.slice(source: source, indexPath: nil, regions: parts[0], to: resolve(parts[1]))
            if stopping { model.stopSlice() }
            for _ in 0..<600 where model.sliceProgress != nil {
                capture(hold: 0.1)
                try await Task.sleep(for: .milliseconds(250))
            }

        case "variants":
            // variants <vcf> : a VCF opened as a track, as File, Open Track does.
            let before = model.variantTracks.count
            model.openVariants(path: resolve(rest))
            for _ in 0..<600 where model.variantTracks.count == before { try await Task.sleep(for: .milliseconds(100)) }

        case "sv":
            // sv <type> <chr:pos> : the first variant of that type there, opened
            // as a click in the SV table opens it.
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, let variant = model.structuralVariants.first(where: {
                $0.kind.rawValue == parts[0].uppercased() && $0.matches(parts[1])
            }) else { throw Failure("no \(rest) among the structural variants open") }
            model.showStructuralVariant(variant)

        case "table":
            // table <file> [add] : a table read into the Tracks panel, and with
            // add, laid out as its guess has it and added as a track.
            let parts = rest.split(separator: " ").map(String.init)
            guard let file = parts.first else { throw Failure("table <file> [add]") }
            model.stageFeatureTable(path: resolve(file))
            for _ in 0..<300 where model.stagedTable?.path != resolve(file) { try await Task.sleep(for: .milliseconds(100)) }
            if parts.count > 1, let table = model.stagedTable, let layout = FeatureLayout.guess(for: table) {
                let before = model.featureTracks.count
                model.addFeatureTrack(layout: layout, name: "")
                for _ in 0..<300 where model.featureTracks.count == before { try await Task.sleep(for: .milliseconds(100)) }
            }

        case "feature":
            // feature <n> : the nth feature in view of the last track made from
            // a table, clicked.
            guard let id = model.settings.trackOrder.compactMap(\.featureId).last,
                  let track = model.featureTrack(id), let n = Int(rest) else { throw Failure("feature <n>, with a track made") }
            let shown = track.features(in: model.renderedLocus)
            guard shown.indices.contains(n) else { throw Failure("no feature \(n) in view") }
            model.selectFeature(shown[n], in: id)
            NotificationCenter.default.post(name: .rexShowPanel, object: SidePanel.tracks)

        case "newfusion":
            // newfusion <chr:pos> <1|-1> <chr:pos> <1|-1> : a fusion made up, as
            // the Fusions panel's New does.
            let parts = rest.split(separator: " ").map(String.init)
            func place(_ text: String) -> (String, Int)? {
                let cleaned = text.replacingOccurrences(of: ",", with: "")
                guard let colon = cleaned.lastIndex(of: ":"),
                      let position = Int(cleaned[cleaned.index(after: colon)...]) else { return nil }
                return (String(cleaned[..<colon]), position)
            }
            guard parts.count == 4, let up = place(parts[0]), let down = place(parts[2]),
                  let upFacing = Int(parts[1]), let downFacing = Int(parts[3]) else {
                throw Failure("newfusion <chr:pos> <1|-1> <chr:pos> <1|-1>")
            }
            NotificationCenter.default.post(name: .rexShowPanel, object: SidePanel.fusions)
            model.addFabricatedFusion(up: ("", up.0, up.1, upFacing), down: ("", down.0, down.1, downFacing))
            for _ in 0..<40 where model.fusionSupport.isEmpty { try await Task.sleep(for: .milliseconds(250)) }

        case "quit":
            // quit : what ⌘Q does, sheet or no sheet.
            AppDelegate.quit()

        case "terminal":
            try await terminal(words)

        case "resources":
            try await resources(words)

        case "orbs":
            let shown = ThinkingOrb.shown.map { "\($0)" }.sorted()
            measurements.append("orbs shown: " + (shown.isEmpty ? "none" : shown.joined(separator: ", ")))
            for word in words where !shown.contains(word) {
                problems.append("orbs: \(word) never shown")
            }

        case "fusion":
            // fusion <file> [<row>] : an Isofox fusion file opened and one of its
            // fusions shown, as the Fusions panel does, with what each BAM holds
            // for it noted in the measurements.
            let parts = rest.split(separator: " ").map(String.init)
            guard let file = parts.first else { throw Failure("fusion <file> [<row>]") }
            model.loadFusions(path: resolve(file))
            for _ in 0..<40 where model.fusions.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
            let row = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            guard model.fusions.indices.contains(row) else { throw Failure("no fusion \(row) in \(file)") }
            NotificationCenter.default.post(name: .rexShowPanel, object: SidePanel.fusions)
            model.showFusion(model.fusions[row])
            for _ in 0..<40 where model.fusionSupport.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
            measurements.append("fusion support " + model.sources.map {
                "\($0.fileName) \(model.fusionSupport[$0.id].map(String.init) ?? "none")"
            }.joined(separator: ", "))

        case "tars":
            // tars [bwa] [<T> <h>] : the inspected read through bwa-mem2 and
            // TARS, or bwa-mem2 alone with bwa, as the read pane's button runs
            // it, or its dialog's Run again with -T and -h given; noted in the
            // measurements, records in bwa-tars.sam, and the dialog's Copy All
            // text in bwa-tars.txt.
            guard let read = model.selectedRead else { throw Failure("tars, with a read inspected") }
            var words = words
            model.realignRoute = words.first == "bwa" ? .bwa : .bwaTars
            if words.first == "bwa" { words.removeFirst() }
            if words.count == 2, let score = Int(words[0]), let limit = Int(words[1]) {
                model.runTars(read, from: model.selectedReadSource, minimumScore: score, xaLimit: limit)
            } else {
                model.runTars(read, from: model.selectedReadSource)
            }
            for _ in 0..<2_400 where model.isRunningTars {
                try await Task.sleep(for: .milliseconds(250))
            }
            switch model.tarsOutcome {
            case .success(let result)?:
                measurements.append("tars \(result.aligned.count) aligned, \(result.lifted.count) lifted, "
                                    + String(format: "%.1f s", result.elapsedSeconds))
                try (result.commands + result.aligned + ["--"] + result.lifted).joined(separator: "\n")
                    .write(to: request.output.appendingPathComponent("bwa-tars.sam"), atomically: true, encoding: .utf8)
                try result.report(readName: read.name)
                    .write(to: request.output.appendingPathComponent("bwa-tars.txt"), atomically: true, encoding: .utf8)
            case .failure(let error)?:
                throw Failure("tars: \(error)")
            case nil:
                throw Failure("tars did not finish")
            }

        case "hold":
            // hold <target> [<seconds>s] : press and keep still, as mouse
            // events. The time carries an s, since a target can end in a number.
            let parts = rest.split(separator: " ")
            let seconds = parts.last.flatMap { $0.hasSuffix("s") ? Double($0.dropLast()) : nil }
            let target = seconds == nil ? rest : parts.dropLast().joined(separator: " ")
            try await hold(target, seconds: seconds ?? 3.4)

        case "doubleclick":
            // doubleclick <target> : two clicks in quick succession, as mouse events.
            try await doubleClick(rest)

        case "count":
            // count : for each read view, how many reads it holds over the view
            // and how many of those are MAPQ 0, into measurements.txt, to hold
            // the Filter panel to samtools view -c over the same region.
            for source in model.sources {
                guard let window = source.window else { continue }
                let view = model.renderedLocus
                var held = 0, zero = 0
                for i in 0..<window.count where Int(window.start[i]) < view.end && Int(window.end[i]) > view.start {
                    held += 1
                    if window.mapq[i] == 0 { zero += 1 }
                }
                measurements.append("count \(view.displayString): \(held) reads, \(zero) at MAPQ 0")
            }

        case "pool":
            // pool : how many readers the pool has opened and lent again, into
            // measurements.txt: over a network each opened is a download.
            measurements.append("pool \(ReaderPool.shared.summary)")

        case "textdrag":
            // textdrag <target> <x> <y> <x> <y> : a drag across text, as mouse
            // events, from and to fractions of the target's width and height
            // from its top left. Text follows a drag itself, taking the events
            // from the queue, so they are queued before the press is sent.
            let fractions = words.dropFirst().compactMap { Double($0) }
            guard words.count == 5, fractions.count == 4, let window else {
                throw Failure("textdrag <target> <x> <y> <x> <y>")
            }
            let frame = try rect(of: words[0])
            func at(_ x: Double, _ y: Double) -> NSPoint {
                NSPoint(x: frame.minX + frame.width * x, y: frame.maxY - frame.height * y)
            }
            let start = at(fractions[0], fractions[1]), end = at(fractions[2], fractions[3])
            await snapshotBase()
            await glide(to: start)
            func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                   clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            }
            window.ignoresMouseEvents = false
            let hit = window.contentView?.hitTest(start)
            if let hit { Self.acceptFirstMouse(in: type(of: hit)) }
            let steps = 12
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                if let drag = event(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * t,
                                                               y: start.y + (end.y - start.y) * t)) {
                    NSApp.postEvent(drag, atStart: false)
                }
            }
            if let up = event(.leftMouseUp, end) { NSApp.postEvent(up, atStart: false) }
            if let down = event(.leftMouseDown, start) { window.sendEvent(down) }
            window.ignoresMouseEvents = true
            measurements.append("textdrag \(words[0]): pressed on \(hit.map { "\(type(of: $0))" } ?? "nothing"), "
                + "the window's first responder now \(window.firstResponder.map { "\(type(of: $0))" } ?? "none")")
            await glide(to: end)

        case "textclick":
            // textclick <target> <x> <y> [clicks] : a click, or that many in a
            // row, on text, as mouse events, at fractions of the target's width
            // and height from its top left. Each release is queued before its
            // press is sent, as text waits on the queue for it.
            let numbers = words.dropFirst().compactMap { Double($0) }
            guard words.count >= 3, numbers.count >= 2, let window else {
                throw Failure("textclick <target> <x> <y> [clicks]")
            }
            let frame = try rect(of: words[0])
            let point = NSPoint(x: frame.minX + frame.width * numbers[0], y: frame.maxY - frame.height * numbers[1])
            await snapshotBase()
            await glide(to: point)
            window.ignoresMouseEvents = false
            let hit = window.contentView?.hitTest(point)
            if let hit { Self.acceptFirstMouse(in: type(of: hit)) }
            defer {
                measurements.append("textclick \(words[0]): pressed on \(hit.map { "\(type(of: $0))" } ?? "nothing"), "
                    + "its selection \((hit as? NSTextView).map { NSStringFromRange($0.selectedRange()) } ?? "none")")
            }
            for click in 1...max(1, numbers.count > 2 ? Int(numbers[2]) : 1) {
                func event(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: click, pressure: type == .leftMouseUp ? 0 : 1)
                }
                if let up = event(.leftMouseUp) { NSApp.postEvent(up, atStart: false) }
                if let down = event(.leftMouseDown) { window.sendEvent(down) }
            }
            window.ignoresMouseEvents = true

        case "selection":
            // selection : what Copy takes from each text holding a selection,
            // and as which types, into measurements.txt. Read off the text
            // itself, so the person's clipboard is left be; and found by its
            // selection, since taking a frame takes keyboard focus away.
            let held = views(of: NSTextView.self).filter { $0.selectedRange().length > 0 }
            guard !held.isEmpty else { throw Failure("selection: no text holds a selection") }
            for text in held {
                let copied = (text.string as NSString).substring(with: text.selectedRange())
                let types = text.writablePasteboardTypes.map(\.rawValue).joined(separator: ", ")
                measurements.append("selection [\(types)]: "
                    + copied.replacingOccurrences(of: "\t", with: "\\t").replacingOccurrences(of: "\n", with: "\\n"))
            }

        case "card":
            // card : whether Hover's card is up, into measurements.txt, and its
            // picture beside the frames as card.png.
            measurements.append("card: " + (ReadCard.isShowing ? "shown" : "none"))
            if let view = ReadCard.view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try ReadOnly.write(png, to: request.output.appendingPathComponent("card.png").path,
                                       against: model.sources.flatMap { [$0.path, $0.indexPath] })
                }
            }

        case "pinchpath":
            // pinchpath <factor> <steps> <target> : a pinch's steps from the target,
            // as the reads view works them out and the model takes them, and how
            // far the base first under the pointer strays on screen, in points.
            guard words.count >= 3, let factor = Double(words[0]), let steps = Int(words[1]),
                  let reads = alignmentViews.first else { throw Failure("pinchpath <factor> <steps> <target>") }
            let point = reads.convert(try centre(of: words.dropFirst(2).joined(separator: " ")), from: nil)
            let start = model.locus
            let anchor = Scale(locus: start, in: reads).exactPosition(point.x)
            var gesture = ZoomGesture(locus: start, anchor: anchor, fraction: Double(point.x / reads.bounds.width))
            var stray = 0.0
            for _ in 0..<max(1, steps) {
                let step = gesture.step(by: factor)
                model.zoom(to: step.locus, shift: step.shift)
                await settle(0.02)
                let scale = Scale(locus: model.locus, in: reads)
                let x = (anchor - Double(scale.locus.start) - scale.shift) / scale.basesPerPoint
                stray = max(stray, abs(x - Double(point.x)))
            }
            measurements.append(String(format: "pinchpath %@ to %@: the base under the pointer strayed %.3f points",
                                       start.displayString, model.locus.displayString, stray))

        case "zoomkey":
            // zoomkey in|out : what Zoom In and Zoom Out do from the keys or the
            // View menu: about the base under the pointer, after a hover there,
            // else a line pinned in view, else the centre.
            guard let way = words.first, way == "in" || way == "out" else { throw Failure("zoomkey in|out") }
            model.zoomInPlace(by: way == "in" ? 0.5 : 2)

        case "hover":
            // hover <target> : the pointer rests there, told to the view under it,
            // since a tour's window is never key and so gets no mouse-moved events.
            try await hover(rest)

        case "drag":
            // drag <target> <points> [steps] : a real drag, sent as mouse
            // events, that many points down (negative is up).
            guard words.count >= 2, let distance = Double(words[1]) else {
                throw Failure("drag <target> <points> [steps]")
            }
            let steps = words.count > 2 ? max(1, Int(words[2]) ?? 12) : 12
            try await drag(words[0], by: CGFloat(distance), steps: steps)

        case "realpan":
            // realpan <points> <steps> <target> : a real drag sideways, sent as
            // mouse events from the target, that many points right (negative
            // is left). Writes how many bases the view moved, how many the
            // pointer crossed, and whether a read was open after it.
            guard words.count >= 3, let distance = Double(words[0]), let steps = Int(words[1]) else {
                throw Failure("realpan <points> <steps> <target>")
            }
            try await realPan(words.dropFirst(2).joined(separator: " "), by: CGFloat(distance), steps: max(1, steps))

        case "swipe":
            // swipe <across> <up> <events> [wheel] <target> : scroll events to
            // the view under the target, as a trackpad sends them, in points
            // with a began and an ended, or with wheel as a mouse wheel does,
            // in lines. Writes how many bases the view moved, and its zoom.
            guard words.count >= 4, let across = Int32(words[0]), let up = Int32(words[1]),
                  let events = Int(words[2]) else {
                throw Failure("swipe <across> <up> <events> [wheel] <target>")
            }
            let wheel = words[3] == "wheel"
            try await swipe(words.dropFirst(wheel ? 4 : 3).joined(separator: " "), across: across, up: up,
                            events: max(1, events), wheel: wheel)

        case "clickraw":
            // clickraw <target> : a press and release sent as a window not in
            // front gets them, with no help taking the first click.
            guard let window else { throw Failure("no window") }
            let point = try centre(of: rest)
            await snapshotBase()
            await glide(to: point)
            window.ignoresMouseEvents = false
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                  clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                    window.sendEvent(event)
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
            window.ignoresMouseEvents = true

        case "realclick":
            // realclick <target> [cmd] [shift] [option] : a click sent as mouse
            // events with those keys held, as a ⌘-click on a read is.
            let held: [String: NSEvent.ModifierFlags] = ["cmd": .command, "shift": .shift, "option": .option]
            var spec = words
            var keys: NSEvent.ModifierFlags = []
            while let last = spec.last, let key = held[last] { keys.insert(key); spec.removeLast() }
            guard let window, !spec.isEmpty else { throw Failure("realclick <target> [cmd] [shift] [option]") }
            let point = try centre(of: spec.joined(separator: " "))
            await snapshotBase()
            await glide(to: point)
            await withMouseEvents(pressedAt: point, in: window, holding: keys) { send in
                send(.leftMouseDown, point, 1)
                try? await Task.sleep(for: .milliseconds(40))
                send(.leftMouseUp, point, 1)
            }

        case "focus":
            // focus <target> [quiet] : the window made key and the text box
            // under the target given the keyboard, as a click in it does. It
            // takes the keyboard from whoever is at the Mac, so is for a VM or
            // an idle one. Quiet, the box takes the keys `key` sends and REX
            // stays behind whatever is in front.
            guard let window else { throw Failure("no window") }
            let quiet = words.last == "quiet"
            let field = try textBox(at: quiet ? words.dropLast().joined(separator: " ") : rest)
            if !quiet {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
            window.makeFirstResponder(field)
            try await Task.sleep(for: .milliseconds(300))

        case "boxclick":
            // boxclick <target> : a click in the text box under the target,
            // its release queued first for AppKit's own tracking of a click
            // in text to read, as it reads a person's.
            guard let window else { throw Failure("no window") }
            let point = try centre(of: rest)
            await snapshotBase()
            await glide(to: point)
            try await withMouseEvents(pressedAt: point, in: window) { send in
                if let release = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 0) {
                    NSApp.postEvent(release, atStart: false)
                }
                send(.leftMouseDown, point, 1)
                try await Task.sleep(for: .milliseconds(300))
            }

        case "boxtext":
            // boxtext <target> : what the text box under the target says, and
            // what of it is selected while it is typed in, into measurements.txt.
            let field = try textBox(at: rest)
            let point = try centre(of: rest)
            // SwiftUI's boxes edit in a field editor of their own, which is
            // not the box's current editor.
            let typing = (window?.firstResponder as? NSTextView)
                .flatMap { $0.isFieldEditor && $0.convert($0.bounds, to: nil).contains(point) ? $0 : nil }
            guard let editor = field.currentEditor() ?? typing else {
                measurements.append("box \(rest): \(field.stringValue)")
                break
            }
            let selected = editor.selectedRange
            let whole = (editor.string as NSString).length
            measurements.append("box \(rest): \(editor.string), "
                + (selected.length == whole && whole > 0 ? "all selected"
                   : selected.length > 0 ? "\(selected.length) of \(whole) selected" : "caret at \(selected.location)"))

        case "key":
            // key <down|up|escape|return|shift> [times] | key text <characters> :
            // keys pressed, as events through the app's own queue to the window
            // with the keyboard, a sheet when one is up, where a watch on the
            // keys sees them.
            guard let window, let first = words.first else { throw Failure("key <name> [times] | key text <characters>") }
            let keyed = window.attachedSheet ?? window
            // key copy|cut|selectall, key paste <text> : Edit's keys, ⌘ held.
            let edits: [String: (key: String, code: UInt16)] = [
                "copy": ("c", 8), "cut": ("x", 7), "paste": ("v", 9), "selectall": ("a", 0),
            ]
            if let edit = edits[first] {
                let pasting = first == "paste" ? String(rest.dropFirst(first.count)).trimmingCharacters(in: .whitespaces) : nil
                try await editKey(edit.key, code: edit.code, named: first, pasting: pasting, in: keyed)
                break
            }
            let named: [String: (code: UInt16, characters: String)] = [
                "down": (125, "\u{F701}"), "up": (126, "\u{F700}"), "escape": (53, "\u{1B}"), "return": (36, "\r"),
                "shift": (56, ""),
            ]
            let presses: [(code: UInt16, characters: String)]
            if first == "text" {
                presses = rest.dropFirst("text ".count).map { (0, String($0)) }
            } else if let key = named[first] {
                presses = Array(repeating: key, count: words.count > 1 ? Int(words[1]) ?? 1 : 1)
            } else {
                throw Failure("unknown key \(first)")
            }
            for press in presses {
                let strokes: [(type: NSEvent.EventType, flags: NSEvent.ModifierFlags)] = press.code == 56
                    ? [(.flagsChanged, .shift), (.flagsChanged, [])] : [(.keyDown, []), (.keyUp, [])]
                for stroke in strokes {
                    if let event = NSEvent.keyEvent(with: stroke.type, location: .zero, modifierFlags: stroke.flags,
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: keyed.windowNumber, context: nil,
                                                    characters: press.characters,
                                                    charactersIgnoringModifiers: press.characters,
                                                    isARepeat: false, keyCode: press.code) {
                        // A window that is not key, after a quiet focus, gets
                        // them itself: the app's queue sends keys to the key one.
                        // REX's own watch on the keys sees them first, as it
                        // sees a person's: Escape leaving a box, a single key.
                        if keyed.isKeyWindow {
                            NSApp.postEvent(event, atStart: false)
                        } else if stroke.type != .keyDown || !PanelKeys.take(event, in: keyed) {
                            keyed.sendEvent(event)
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(120))
            }
            try await Task.sleep(for: .milliseconds(300))

        case "suggestions":
            // suggestions : whether a box's list is up, what it holds and which
            // ↑ and ↓ have reached, into measurements.txt.
            let list = SuggestionsPanel.shared
            measurements.append("suggestions: " + (list.isShowingList
                ? "\(list.shownLabels.count) shown, highlighted \(list.highlightedIndex.map { "\($0)" } ?? "none"): "
                    + list.shownLabels.prefix(6).joined(separator: ", ")
                : "none shown"))

        case "state":
            // state : where the view stands and what is picked, into measurements.txt.
            let windows = NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.count
            let tabs = Workspace.shared.map { ", tab \($0.activeIndex + 1) of \($0.tabs.count)" } ?? ", no workspace"
            measurements.append("state: \(model.locus.regionString)" + tabs
                + ", \(model.sources.count) BAM\(model.sources.count == 1 ? "" : "s"), \(model.settings.trackOrder.count) rows"
                + (windows > 1 ? ", \(windows) windows" : "")
                + (model.compareLocus.map { " | split \($0.regionString)" } ?? "")
                + ", \(model.settings.selected.count) selected, \(model.settings.highlighted.count) lit"
                + (model.selectedRead.map { ", read pane \($0.name)" } ?? "")
                + (model.selectedReadPoint.map { ", " + describe($0, of: model.selectedRead) } ?? "")
                + (model.insertionColumns[model.renderedLocus].map { ", columns " + $0.map {
                    "after \(Coordinates.format($0.position - 1)) \($0.width) wide" }.joined(separator: ", ") } ?? "")
                + (model.openPanel.map { ", panel \($0.rawValue)" } ?? ""))

        case "genomeurl":
            // genomeurl <url> : what Load Genome from URL does, waited for until the reference is in.
            guard words.count == 1 else { throw Failure("genomeurl <url>") }
            model.loadRemoteReference(words[0])
            try await Task.sleep(for: .milliseconds(200))
            for _ in 0..<1200 where model.activity.jobs.contains(where: { $0.name == "Loading a reference" }) {
                try await Task.sleep(for: .milliseconds(100))
            }
            try await Task.sleep(for: .milliseconds(500))

        case "openurl":
            // openurl <url> <index url> : what Open URL does, waited for.
            guard words.count == 2 else { throw Failure("openurl <url> <index url>") }
            model.openRemote(RemoteRequest(url: words[0], indexUrl: words[1]))
            for _ in 0..<1200 where !model.opening.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
            try await Task.sleep(for: .milliseconds(800))

        case "pickercheck":
            // pickercheck : opens File, Open BAM or CRAM and says how it came up, then puts it away.
            guard let window else { throw Failure("no window") }
            NotificationCenter.default.post(name: .rexOpenFiles, object: nil)
            try await Task.sleep(for: .milliseconds(800))
            if let sheet = window.attachedSheet {
                measurements.append("pickercheck: a sheet on the window, in \(sheet.appearance?.name.rawValue ?? "the window's") appearance")
                window.endSheet(sheet)
            } else {
                measurements.append("pickercheck: NOT a sheet on the window")
            }

        case "hdrag":
            // hdrag <points> <steps> <target> : a real drag, sent as mouse
            // events, that many points to the right (negative is left).
            let parts = rest.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count == 3, let distance = Double(parts[0]), let steps = Int(parts[1]), let window else {
                throw Failure("hdrag <points> <steps> <target>")
            }
            let start = try centre(of: parts[2])
            await snapshotBase()
            await glide(to: start)
            await withMouseEvents(pressedAt: start, in: window) { send in
                send(.leftMouseDown, start, 1)
                for step in 1...max(1, steps) {
                    try? await Task.sleep(for: .milliseconds(16))
                    send(.leftMouseDragged, NSPoint(x: start.x + CGFloat(distance) * CGFloat(step) / CGFloat(max(1, steps)),
                                                    y: start.y), 1)
                }
                send(.leftMouseUp, NSPoint(x: start.x + CGFloat(distance), y: start.y), 1)
            }

        case "view":
            // view <file>... [locus] [options] : what REX view asks, written as
            // the command writes it, from the tour's root, and opened as macOS
            // hands it over; whether the request was then removed, and where
            // the tab stands, into measurements.txt.
            let request = try CommandLineView.parse(words, in: resolve("."))
            try FileManager.default.createDirectory(at: ViewRequest.folder, withIntermediateDirectories: true)
            let file = ViewRequest.folder.appendingPathComponent(UUID().uuidString + "." + ViewRequest.fileExtension)
            try request.write(to: file.path)
            guard let workspace = Workspace.shared else { throw Failure("no workspace") }
            Sessions.openView(file, into: workspace)
            measurements.append("view: request " + (FileManager.default.fileExists(atPath: file.path) ? "kept" : "removed")
                + ", tab \(workspace.activeIndex + 1) of \(workspace.tabs.count)")

        case "problems":
            // problems : what the Problems panel of the tab in front lists, newest first, into measurements.txt.
            let problems = model.diagnostics.problems
            measurements.append("problems: " + (problems.isEmpty ? "none" : problems.map(\.what).joined(separator: " | ")))

        case "slide":
            // slide <points> <target> : a press on the slider under the target
            // and a drag that many points to the right (negative is left), the
            // drag and release queued first for AppKit's own tracking of a
            // slider to read, as it reads a person's.
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, let distance = Double(parts[0]), let window else {
                throw Failure("slide <points> <target>")
            }
            let start = try centre(of: parts[1])
            let end = NSPoint(x: start.x + CGFloat(distance), y: start.y)
            await snapshotBase()
            await glide(to: start)
            try await withMouseEvents(pressedAt: start, in: window) { send in
                for (type, point) in [(NSEvent.EventType.leftMouseDragged, end), (.leftMouseUp, end)] {
                    if let queued = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil,
                                                       eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                        NSApp.postEvent(queued, atStart: false)
                    }
                }
                send(.leftMouseDown, start, 1)
                try await Task.sleep(for: .milliseconds(300))
            }

        case "search":
            model.focus(onReadNamed: rest, at: nil)

        case "removetrack":
            // removetrack <row from 1> [row] : the row's X, or with row its
            // option-click, which removes that row alone.
            guard let number = words.first.flatMap(Int.init), model.settings.trackOrder.indices.contains(number - 1)
            else { throw Failure("removetrack <row from 1> [row]") }
            model.removeTrack(model.settings.trackOrder[number - 1], rowOnly: words.count > 1 && words[1] == "row")

        case "inspect":
            // inspect <read> [at|after <position>] : a click on the read, on its
            // base at that position or on its insertion after it.
            if words.count == 3, let position = Int(words[2].replacingOccurrences(of: ",", with: "")) {
                let (source, index, point) = try find(words[0], words[1] == "after", position - 1)
                model.inspect(sourceId: source.id, index: index, point: point)
            } else {
                let (source, index) = try find(rest)
                model.inspect(sourceId: source.id, index: index)
            }

        case "alsoin":
            await settle()
            for _ in 0..<40 where !model.traceIsFull { try await Task.sleep(for: .milliseconds(250)) }
            guard let read = model.selectedRead else { throw Failure("alsoin: no read open in the Read pane") }
            guard let trace = model.trace, trace.name == read.name else {
                problems.append("alsoin: no other BAMs listed for the read open")
                break
            }
            let own = model.selectedReadSource.flatMap { model.source($0)?.name }
            var found = 0
            for other in model.sources.map(\.name) where other != own {
                let entries = trace.entries(from: other)
                found += entries.count
                measurements.append("also in \(other): " + (entries.isEmpty ? "none" : entries.map {
                    "\($0.locusString) \($0.pairEnd) \($0.kind.rawValue) MAPQ \($0.mappingQuality)"
                }.joined(separator: ", ")))
            }
            if let expected = words.first.flatMap(Int.init), expected != found {
                problems.append("alsoin: \(found) alignments in the other BAMs, not \(expected)")
            }

        case "select":
            // select every <n> : every nth read of the first BAM, by place
            // rather than name, so a check can outline many without naming any.
            if words.count == 2, words[0] == "every", let step = Int(words[1]), step > 0,
               let source = model.sources.first, let window = source.window {
                for index in stride(from: 0, to: window.count, by: step)
                where !model.settings.selected.contains(window.nameHash[index]) {
                    model.toggleSelection(sourceId: source.id, index: index)
                }
                break
            }
            let (source, index) = try find(rest)
            if !model.settings.selected.contains(NameHash.of(rest)) {
                model.toggleSelection(sourceId: source.id, index: index)
            }

        case "isolate":
            if rest == "off" {
                model.settings.focusMode = .normal
                model.settings.highlighted.removeAll()
            } else {
                model.settings.highlighted = model.settings.selected
                model.settings.focusMode = .isolate
            }

        case "clear":
            switch rest {
            case "selection": model.clearSelection()
            case "ghost": model.clearGhost()
            case "focus": model.clearFocus()
            default:
                model.clearSelection()
                model.clearGhost()
                model.clearFocus()
            }

        case "ghost":
            // ghost <read> <contig> <position> <cigar> <+|->
            guard words.count == 5, let position = Int(words[2].replacingOccurrences(of: ",", with: ""))
            else { throw Failure("ghost <read> <contig> <position> <cigar> <+|->") }
            model.showGhost(BrowserModel.GhostAlignment(
                readName: words[0], contig: words[1], position: position,
                cigar: words[3], isReverse: words[4] == "-", origin: "XA"))

        case "beside":
            switch rest {
            case "close":
                model.closeCompare()
            case "mate":
                guard let read = model.selectedRead, read.mappedMate != nil else {
                    throw Failure("no mate to open beside")
                }
                model.openMateBeside(of: read)
            default:
                model.openCompare(rest)
            }

        case "realign":
            if let read = model.selectedRead {
                model.realign(read, from: model.selectedReadSource, mate: model.mateLookup, into: model.realignment)
            }
            await settle(0.5, timeout: 120)

        case "librarybatch":
            // librarybatch <fasta> <tool> [full] : the Realign panel's Realign
            // over the view, against that reference with that aligner; with
            // full, whole reads go too, not only their clips.
            let words = rest.split(separator: " ").map(String.init)
            guard words.count >= 2, let tool = Realigner.Tool(rawValue: words[1]) else {
                throw Failure("librarybatch <fasta> <bwa-mem2|bwa|minimap2> [full]")
            }
            model.realignTool = tool
            model.setLibraryReference(resolve(words[0]), enabled: true)
            if words.count > 2, words[2] == "full", !model.library.sources.contains(.fullRead) {
                model.toggleLibrarySource(.fullRead)
            }
            model.batchScope = .view
            let started = Date()
            model.runLibraryBatch()
            var midway = false
            for _ in 0..<6000 where model.isRealigningBatch {
                try await Task.sleep(for: .milliseconds(100))
                // What the panel says while it runs, once it has had time to tick.
                if !midway, Date().timeIntervalSince(started) > 3.5 {
                    midway = true
                    measurements.append("librarybatch under way: " + model.libraryStatus)
                }
            }
            measurements.append(String(format: "librarybatch %.1f s: ", Date().timeIntervalSince(started))
                                + model.libraryStatus)

        case "rule":
            // rule <when> | <colour>
            let halves = rest.split(separator: "|", maxSplits: 1)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            var rule = ReadRules.TagRule()
            rule.whenExpression = halves.first ?? ""
            rule.colourExpression = halves.count > 1 ? halves[1] : ""
            rule.enabled = true
            model.rules.tagRules.append(rule)

        case "dismiss":
            model.diagnostics.dismissBanner()

        // MARK: Showing what is being done

        case "caption":
            caption = rest == "off" || rest.isEmpty ? nil : rest

        case "highlight":
            highlight = rest == "off" || rest.isEmpty ? nil : rest

        case "point":
            // point <target> : glide there, a frame per step.
            let target = try centre(of: rest)
            await snapshotBase()
            await glide(to: target)

        case "click":
            // click [cmd] : a ripple where the pointer is.
            await snapshotBase()
            badge = rest == "cmd" ? "⌘ click" : nil
            for step in 0..<4 {
                ripple = CGFloat(step) / 3
                emit(hold: 0.07)
            }
            ripple = nil

        case "press":
            // press [target] : button held, optionally staying on a control.
            pressed = true
            following = rest.isEmpty ? nil : rest

        case "release":
            pressed = false
            following = nil
            badge = nil

        case "pointer":
            if rest == "off" { pointer = nil; badge = nil }

        case "type":
            // type <locus|read> <text> : into the toolbar box, as typed.
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw Failure("type <locus|read> <text>") }
            lastField = parts[0]
            let text = parts[1]
            typed[lastField] = text
            let chunks = max(1, min(text.count, 6))
            for chunk in 1...chunks {
                let shown = String(text.prefix(text.count * chunk / chunks))
                NotificationCenter.default.post(name: .rexTourType, object: nil,
                                                userInfo: ["field": lastField, "text": shown])
                await settle(0.05)
                capture(hold: 0.12)
            }

        case "pick":
            // pick <n> : the nth of the suggestions under a box, as a click on it.
            guard let index = Int(rest), SuggestionsPanel.shared.chooseShown(at: index - 1) else {
                throw Failure("no suggestion \(rest) showing")
            }

        case "enter":
            // Submits what the last type command put in its box.
            guard let text = typed[lastField] else { throw Failure("nothing typed yet") }
            switch lastField {
            case "locus": model.goToAnything(text)
            case "read": model.focus(onReadNamed: text, at: nil)
            default: throw Failure("no box called \(lastField)")
            }

        case "sweep":
            // sweep <from> <to> : drag across the ruler, then zoom to the range.
            guard words.count == 2,
                  let from = Int(words[0].replacingOccurrences(of: ",", with: "")),
                  let to = Int(words[1].replacingOccurrences(of: ",", with: ""))
            else { throw Failure("sweep <from> <to>") }
            let start = try centre(of: "ruler \(from)")
            let end = try centre(of: "ruler \(to)")
            await snapshotBase()
            await glide(to: start)
            pressed = true
            for step in 1...8 {
                let t = CGFloat(step) / 8
                let here = NSPoint(x: start.x + (end.x - start.x) * t, y: start.y)
                pointer = here
                sweep = (start, here)
                emit(hold: 0.05)
            }
            emit(hold: 0.35)
            pressed = false
            sweep = nil
            model.zoomToRange(from: from - 1, to: to)

        default:
            throw Failure("unknown command \(command)")
        }

        // Every command leaves the app idle before the next one, so a frame
        // never catches a half finished fetch.
        if settles { await settle(0.05) }
        model.diagnostics.dismissBanner()
    }

    private func applySetting(_ words: [String]) throws {
        switch words.first {
        case "where":
            // set where <expression>|off : the Filter panel's Where, an expression of any length.
            let expression = words.dropFirst().joined(separator: " ")
            model.rules.filter.onlyExpression = expression == "off" ? "" : expression
            return
        case "kind":
            // set kind <duplicates|secondary|supplementary|unmapped|clipped|split|elsewhere> <show|hide|only> :
            // a kind of read in the Filter panel's Kinds of read.
            let kinds: [String: ReadRules.Filter.Kind] = [
                "duplicates": .duplicate, "secondary": .secondary, "supplementary": .supplementary,
                "unmapped": .unmappedMate, "clipped": .clipped, "split": .split, "elsewhere": .mateElsewhere,
            ]
            guard words.count == 3, let kind = kinds[words[1]], let choice = ReadRules.Filter.Choice(rawValue: words[2]) else {
                throw Failure("set kind <duplicates|secondary|supplementary|unmapped|clipped|split|elsewhere> <show|hide|only>")
            }
            model.setChoice(choice, for: kind)
            return
        case "motif":
            // set motif <letters>|off [anywhere|start|end] : the Filter panel's Motif and where it is.
            guard words.count == 2 || words.count == 3 else { throw Failure("set motif <letters>|off [anywhere|start|end]") }
            model.rules.filter.motif = words[1] == "off" ? "" : words[1].uppercased()
            if words.count == 3 {
                guard let place = ReadRules.Filter.MotifPlace(rawValue: words[2]) else {
                    throw Failure("set motif <letters>|off [anywhere|start|end]")
                }
                model.rules.filter.motifPlace = place
            }
            return
        default:
            break
        }
        guard words.count == 2 else { throw Failure("set <name> <value>") }
        let value = words[1]
        switch words[0] {
        case "colour":
            // mapq, a colour until Shade by took it, is the strand colours shaded.
            if value == "mapq" {
                model.settings.colourBy = .strand
                model.settings.shadeBy = .mappingQuality
                return
            }
            guard let colour = CommandLineView.colours[value] else { throw Failure("unknown colour \(value)") }
            model.settings.colourBy = colour
        case "shade":
            // set shade none|mapq|mapq-low : the Display panel's Shade by.
            guard let shade = CommandLineView.shades[value] else { throw Failure("set shade none|mapq|mapq-low") }
            model.settings.shadeBy = shade
        case "singlekeys":
            // set singlekeys on|off : Keybindings' Single keys, as its switch does.
            model.preferences.keysAlone = value == "on"
        case "basehighlight":
            model.highlights.selectedBase = value == "on"
        case "cliphighlight":
            model.highlights.softClips = value == "on"
        case "pairs":
            model.settings.viewAsPairs = value == "on"
            model.reload()
        case "basequality":
            // set basequality on|off : the Filter panel's Shade by base quality.
            model.settings.shadeByQuality = value == "on"
        case "insertions":
            model.settings.expandsInsertions = value == "expand"
        case "hoverpane":
            model.settings.inspectsOnHover = value == "on"
        case "displaymore":
            // set displaymore on|off : the Display panel's More, its textures, base colours and clip band.
            guard value == "on" || value == "off" else { throw Failure("set displaymore on|off") }
            Self.defaults.set(value == "on", forKey: "DisplayShowsMore")
        case "interface":
            // set interface 100|115|130 : Settings, Interface size.
            guard let size = Int(value).flatMap(InterfaceSize.init(rawValue:)) else {
                throw Failure("set interface 100|115|130")
            }
            model.setInterfaceSize(size)
        case "unmapped":
            // set unmapped on|off : the Filter panel's Unmapped mates, the unmapped halves of half-mapped pairs.
            model.showUnmapped = value == "on"
        case "mapq":
            // set mapq <n> : the Filter panel's MAPQ, at least, by its slider or typed to 255.
            guard let threshold = Int(value) else { throw Failure("set mapq <number>") }
            model.rules.filter.minimumMappingQuality = threshold
        case "insertsize":
            // set insertsize <n> : the Filter panel's insert ≥, 0 for off.
            guard let size = Int(value) else { throw Failure("set insertsize <number>") }
            model.rules.filter.minimumInsertSize = size
        case "insertmax":
            // set insertmax <n> : the Filter panel's insert ≤, 0 for off.
            guard let size = Int(value) else { throw Failure("set insertmax <number>") }
            model.rules.filter.maximumInsertSize = size
        case "lengthmin", "lengthmax":
            // set lengthmin|lengthmax <n> : the Filter panel's length ≥ and ≤, 0 for off.
            guard let length = Int(value) else { throw Failure("set \(words[0]) <number>") }
            if words[0] == "lengthmin" { model.rules.filter.minimumReadLength = length }
            else { model.rules.filter.maximumReadLength = length }
        case "hovercard":
            // set hovercard on|off : Hover, beside Split, its card at the pointer.
            model.settings.showsReadCard = value == "on"
        case "mapqrange":
            // set mapqrange <low>-<high> : Shade by's MAPQ range, palest to full.
            let ends = value.split(separator: "-").compactMap { Int($0) }
            guard ends.count == 2 else { throw Failure("set mapqrange <low>-<high>") }
            model.mappingQualityShade = MappingQualityShade(low: ends[0], high: ends[1],
                                                            top: max(model.mappingQualityShade.top, ends[1]))
        case "mapqtop":
            // set mapqtop <n> : where Shade by's range strip ends, 60 for BWA's MAPQs, 255 for STAR's.
            guard let top = Int(value), (1...255).contains(top) else { throw Failure("set mapqtop <1 to 255>") }
            model.mappingQualityShade = MappingQualityShade(top: top, keeping: model.mappingQualityShade)
        case "mapqzero":
            // set mapqzero on|off : MAPQ at least 0, or 1 when off, as the Filter panel's MAPQ 0 reads did.
            let threshold = model.rules.filter.minimumMappingQuality
            model.rules.filter.minimumMappingQuality = value == "off" ? max(1, threshold) : 0
        case "texture":
            // set texture none|<pattern> : a pattern's name with - for its spaces, as light-downward-diagonal.
            let texture = ReadTexture(name: value.replacingOccurrences(of: "-", with: " "))
            guard texture != .none || value == "none" else { throw Failure("unknown texture \(value)") }
            model.readColours.texture = texture
        case "textureimage":
            // set textureimage <path> : an image as the texture, kept in a folder of the tour's own.
            ReadTextureStore.directory = FileManager.default.temporaryDirectory.appendingPathComponent("REX tour textures")
            let texture = try ReadTextureStore.add(URL(fileURLWithPath: value),
                                                   against: model.sources.flatMap { [$0.path, $0.indexPath] })
            model.readColours.texture = .image(texture.id)
        case "clips":
            if value == "off" {
                model.settings.showSoftClips = false
            } else {
                model.settings.showSoftClips = true
                let map: [String: ViewSettings.ClipDetail] = [
                    "all": .all, "mismatches": .mismatches, "band": .band,
                ]
                guard let detail = map[value] else { throw Failure("unknown clip detail \(value)") }
                model.settings.clipDetail = detail
            }
        case "bases":
            let map: [String: ViewSettings.BaseDisplay] = [
                "off": .off, "mismatches": .mismatches, "all": .all,
            ]
            guard let display = map[value] else { throw Failure("unknown bases \(value)") }
            model.apply(baseDisplay: display)
        case "rows":
            guard let rows = ViewSettings.RowHeight.caseNamed(value) else {
                throw Failure("unknown rows \(value)")
            }
            model.settings.rowHeight = rows
        case "export":
            guard let format = BrowserModel.ExportFormat.allCases.first(where: { $0.rawValue.lowercased() == value })
            else { throw Failure("unknown export \(value)") }
            model.exportFormat = format
        case "exportfolder":
            // A folder of the tour's own, so an export it makes lands nowhere
            // the person keeps things.
            model.exportFolder = resolve(value)
        case "exportscope":
            // set exportscope view|selection|names : the Export panel's What to export.
            let scopes: [String: BrowserModel.ExportScope] = ["view": .view, "selection": .selection, "names": .names]
            guard let scope = scopes[value] else { throw Failure("set exportscope view|selection|names") }
            model.exportScope = scope
        case "terminalfolder":
            TerminalPanel.shared.folder = resolve(value)
        case "coordinates":
            // set coordinates 0|1 : Settings, positions counted from 0 or from 1.
            guard let base = ["0": CoordinateBase.zero, "1": .one][value] else { throw Failure("set coordinates 0|1") }
            model.setCoordinateBase(base)
        case "theme":
            guard let mode = ThemeMode(rawValue: value) else { throw Failure("unknown theme \(value)") }
            model.settings.themeMode = mode
            Theme.mode = mode
        case "strand":
            model.showReverseStrand = value == "reverse"
        case "group":
            guard let group = CommandLineView.groups[value] else { throw Failure("unknown group \(value)") }
            model.rules.groupBy = group
        case "sort":
            if value.hasPrefix("tag:") {
                model.rules.sortTag = String(value.dropFirst(4))
                model.rules.sortKey = .tag
            } else {
                guard let key = CommandLineView.sorts[value] else { throw Failure("unknown sort \(value)") }
                model.rules.sortKey = key
            }
        case "awsendpoint":
            model.preferences.awsEndpoint = value == "none" ? "" : value
        default:
            throw Failure("unknown setting \(words[0])")
        }
    }

    // MARK: - Helpers

    /// Where two sessions differ, field by field.
    private static func differences(_ one: Session, _ other: Session) -> [String] {
        let encoder = JSONEncoder()
        guard let first = try? JSONSerialization.jsonObject(with: encoder.encode(one)),
              let second = try? JSONSerialization.jsonObject(with: encoder.encode(other)) else {
            return ["could not compare"]
        }
        var found: [String] = []
        func walk(_ left: Any?, _ right: Any?, _ path: String) {
            switch (left, right) {
            case let (left as [String: Any], right as [String: Any]):
                for key in Set(left.keys).union(right.keys).sorted() {
                    walk(left[key], right[key], path.isEmpty ? key : path + "." + key)
                }
            case let (left as [Any], right as [Any]) where left.count == right.count:
                for index in left.indices { walk(left[index], right[index], "\(path)[\(index)]") }
            default:
                let was = left.map { "\($0)" } ?? "nothing", now = right.map { "\($0)" } ?? "nothing"
                if was != now { found.append("\(path): \(was) -> \(now)") }
            }
        }
        walk(first, second, "")
        return found
    }

    private func resolve(_ path: String) -> String {
        path.hasPrefix("/") || path.contains("://") ? path : request.root.appendingPathComponent(path).path
    }

    private func terminal(_ words: [String]) async throws {
        let terminal = TerminalPanel.shared
        switch words.first {
        case "open":
            terminal.open()
        case "close":
            terminal.hide()
        case "type":
            terminal.type(words.dropFirst().joined(separator: " "))
        case "ask":
            terminal.open()
            try await Task.sleep(for: .milliseconds(800))
            let panel = NSApp.windows.compactMap { $0 as? NSOpenPanel }.first { $0.isVisible }
            panel?.cancel(nil)
            try await Task.sleep(for: .milliseconds(300))
            measurements.append("terminal ask: " + (panel == nil ? "no folder asked for" : "a folder asked for")
                                + (terminal.shellID == nil ? ", no shell after a cancel" : ", a shell started"))
        case "check":
            let expected = words.count > 1 ? URL(fileURLWithPath: resolve(words[1])).resolvingSymlinksInPath().path : nil
            var folder = terminal.shellID.flatMap { Self.folder(of: $0) }
            for _ in 0..<20 where expected != nil && folder != expected {
                try await Task.sleep(for: .milliseconds(250))
                folder = terminal.shellID.flatMap { Self.folder(of: $0) }
            }
            measurements.append("terminal: \(terminal.isShown ? "shown" : "hidden"), shell "
                                + (terminal.shellID.map { "\($0)" } ?? "none")
                                + (folder.map { ", in \(relative($0))" } ?? ""))
            if let expected, folder != expected {
                problems.append("terminal: shell in \(folder.map { relative($0) } ?? "no folder"), not \(relative(expected))")
            }
        case "shows":
            let expected = URL(fileURLWithPath: resolve(words.dropFirst().joined(separator: " ")))
                .resolvingSymlinksInPath().path
            for _ in 0..<20 where !terminal.screenText.contains(expected) {
                try await Task.sleep(for: .milliseconds(250))
            }
            let shown = terminal.screenText.contains(expected)
            measurements.append("terminal shows \(relative(expected)): \(shown ? "yes" : "no")")
            if !shown {
                problems.append("terminal: \(relative(expected)) never shown")
            }
        case "focused":
            measurements.append("terminal has the keyboard: \(terminal.hasKeyboard ? "yes" : "no")")
            if !terminal.hasKeyboard {
                problems.append("terminal: shown without the keyboard")
            }
        case "hidden":
            measurements.append("terminal hidden: \(terminal.isShown ? "no" : "yes")")
            if terminal.isShown {
                problems.append("terminal: still shown")
            }
        case "gone":
            for _ in 0..<20 where terminal.shellID != nil || terminal.isShown {
                try await Task.sleep(for: .milliseconds(250))
            }
            let gone = terminal.shellID == nil && !terminal.isShown
            measurements.append("terminal gone: \(gone ? "yes" : "no")")
            if !gone {
                problems.append("terminal: still shown, or its shell still running")
            }
        default:
            throw Failure("terminal open|close|type <text>|ask|check [<folder>]|focused|hidden|gone|shows <folder>")
        }
    }

    private func resources(_ words: [String]) async throws {
        switch words.first {
        case "none":
            let empty = request.output.appendingPathComponent("no-resources")
            try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            model.preferences.resourceRoot = empty.path
            model.preferences.referencePath = ""
            model.preferences.referencePaths = [:]
            model.preferences.ensemblDirectory = ""
            model.preferences.driverPanelPath = ""
            model.lookForReference(forgettingLastSearch: true)
            await settle()
        case "fixture":
            let folder = request.output.appendingPathComponent("stand-in")
            let fasta = folder.appendingPathComponent("refs/v38/genome.fa")
            try FileManager.default.createDirectory(at: fasta.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ">chr1\nACGT\n".write(to: fasta, atomically: true, encoding: .utf8)
            try "chr1\t248956422\t6\t60\t61\n".write(toFile: fasta.path + ".fai", atomically: true, encoding: .utf8)
            model.findReference(in: folder.path)
            await settle()
        case "find":
            model.findReference(in: resolve(words.dropFirst().joined(separator: " ")))
            await settle()
        case "use":
            model.loadReference(path: resolve(words.dropFirst().joined(separator: " ")))
            await settle()
        case "check":
            let reference = model.referencePathInUse.isEmpty
                ? "none" : URL(fileURLWithPath: model.referencePathInUse).lastPathComponent
            let card = model.showsReferenceCard ? "shown" : "hidden"
            let build = model.build?.rawValue ?? 38
            let genes = [model.preferences.ensemblCandidate(build: build), model.preferences.driverPanelCandidate(build: build)]
                .map { $0.map { ResourcePaths.isBuiltIn($0) ? "built in" : "elsewhere" } ?? "none" }
            let bases = model.sources.isEmpty ? "" : ", bases " + (model.referenceBases.map { "\($0.count) bp" }
                ?? model.referenceNote(for: model.renderedLocus))
            measurements.append("reference \(reference), build \(model.build.map { "GRCh\($0.rawValue)" } ?? "unknown"), "
                                + "card \(card), genes \(genes[0]), driver panel \(genes[1])" + bases)
            if words.count > 1, words[1] != reference {
                problems.append("resources: reference \(reference), not \(words[1])")
            }
            if words.count > 2, words[2] != card {
                problems.append("resources: card \(card), not \(words[2])")
            }
        case "genes":
            measurements.append("genes loaded \(model.geneCatalog?.count ?? 0), drivers \(model.geneCatalog?.driverCount ?? 0)")
        default:
            throw Failure("resources none|fixture|find <folder>|use <fasta>|check [<reference>|none] [shown|hidden]|genes")
        }
    }

    private func relative(_ path: String) -> String {
        let root = request.root.resolvingSymlinksInPath().path + "/"
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }

    private static func folder(of process: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(process, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) {
            String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
    }

    /// The first loaded record carrying this read name, in the view.
    private func find(_ name: String, _ insertion: Bool, _ position: Int) throws -> (BamSource, Int, ReadPoint) {
        let hash = NameHash.of(name)
        for source in model.sources {
            guard let window = source.window else { continue }
            for index in window.nameHash.indices where window.nameHash[index] == hash {
                let point = insertion ? window.insertion(index, after: position)
                    : window.point(index, at: position, softClips: model.settings.showSoftClips)
                if let point { return (source, index, point) }
            }
        }
        throw Failure("\(name) has nothing \(insertion ? "inserted after" : "at") \(position + 1) in view")
    }

    private func describe(_ point: ReadPoint, of read: ReadDetail?) -> String {
        let sequence = Array(read?.sequence ?? "")
        let qualities = read?.qualities ?? []
        let ultima = UltimaTags.perBase(read?.tags ?? [])
        func bases(_ offsets: Range<Int>) -> String {
            offsets.map { at in
                (sequence.indices.contains(at) ? String(sequence[at]) : "?")
                    + (qualities.indices.contains(at) ? " Q\(qualities[at])" : "")
                    + (ultima.tp.indices.contains(at) ? " tp \(ultima.tp[at])" : "")
                    + (ultima.t0.indices.contains(at) ? " t0 \(ultima.t0[at])" : "")
            }.joined(separator: ", ")
        }
        switch point {
        case .base(let position, let offset, let clipped):
            return "base at \(position + 1): \(bases(offset..<offset + 1))" + (clipped ? ", soft clipped" : "")
        case .deletion(let position):
            return "deletion at \(position + 1)"
        case .insertion(let after, let offset, let length):
            return "\(length) inserted after \(after + 1): \(bases(offset..<offset + length))"
        }
    }

    private func find(_ name: String) throws -> (BamSource, Int) {
        let hash = NameHash.of(name)
        for source in model.sources {
            if let window = source.window, let index = window.nameHash.firstIndex(of: hash) {
                return (source, index)
            }
        }
        throw Failure("\(name) is not in view")
    }

    /// Waits until nothing is fetching, loading or realigning, then a little
    /// longer so SwiftUI has drawn the result.
    private func settle(_ extra: Double = 0.3, timeout: Double = 30) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !isBusy { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        if isBusy {
            let jobs = model.activity.jobs.map(\.name).joined(separator: ", ")
            problems.append("still busy after \(Int(timeout)) s: loading \(model.isLoading), jobs [\(jobs)], "
                            + "opening \(model.opening.count)")
        }
        try? await Task.sleep(for: .seconds(extra))
    }

    private var isBusy: Bool {
        model.isLoading || model.realignment.isRunning || model.activity.count > 0
            || model.sources.contains { $0.isLoading } || !model.opening.isEmpty
    }

    private var window: NSWindow? {
        NSApp.windows
            .filter { $0.isVisible && $0.contentView != nil }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// Snapshots the app and composes the overlay on it as the next frame.
    private func capture(hold: Double) {
        base = snapshot()
        emit(hold: hold)
    }

    /// Refreshes the snapshot once the app is idle, before a pointer move.
    private func snapshotBase() async {
        await settle(0.05)
        base = snapshot()
    }

    /// Writes the current snapshot plus overlay as a frame.
    private func emit(hold: Double) {
        guard let base, let composed = compose(base),
              let data = TourCaptures.shared.during({ composed.representation(using: .png, properties: [:]) })
        else { return }
        let name = String(format: "frame-%04d.png", frames.count + 1)
        do {
            try data.write(to: request.output.appendingPathComponent(name))
            frames.append((name, hold))
        } catch {
            problems.append("could not write \(name): \(error)")
        }
    }

    /// Clicks the control under a target, once the pointer has glided there.
    ///
    /// A tour's window is never key, and a press sent to an AppKit button
    /// there is tracked to its release without the button's action ever
    /// running. So an AppKit control found at the point is clicked the way
    /// accessibility clicks one, and runs its own action. A control SwiftUI
    /// draws itself has no such loop, and gets a press and a release, as a
    /// drag does.
    private func tap(_ name: String) async throws {
        guard let window else { throw Failure("no window") }
        let point = try centre(of: name)
        await snapshotBase()
        await glide(to: point)
        var hit = window.contentView?.hitTest(point)
        while let view = hit, !(view is NSControl) { hit = view.superview }
        if let control = hit as? NSControl {
            control.performClick(nil)
        } else {
            await withMouseEvents(pressedAt: point, in: window) { send in
                send(.leftMouseDown, point, 1)
                try? await Task.sleep(for: .milliseconds(40))
                send(.leftMouseUp, point, 1)
            }
        }
        for step in 0..<4 {
            ripple = CGFloat(step) / 3
            emit(hold: 0.07)
        }
        ripple = nil
    }

    /// Presses a point and keeps still, as mouse events, with a frame every
    /// half second so the wait shows.
    private func hold(_ name: String, seconds: Double) async throws {
        guard let window else { throw Failure("no window") }
        let point = try centre(of: name)
        await snapshotBase()
        await glide(to: point)
        await withMouseEvents(pressedAt: point, in: window) { send in
            send(.leftMouseDown, point, 1)
            pressed = true
            for _ in 0..<max(1, Int(seconds * 2)) {
                try? await Task.sleep(for: .milliseconds(500))
                capture(hold: 0.1)
            }
            send(.leftMouseUp, point, 1)
            pressed = false
        }
    }

    /// The menu a right click at a target opens: the view under the point's,
    /// or the nearest above it with one, as a view without its own passes the
    /// click up.
    private func contextMenu(at name: String) throws -> NSMenu {
        guard let window else { throw Failure("no window") }
        let point = try centre(of: name)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: 1)
        else { throw Failure("no event") }
        var view = window.contentView?.hitTest(point)
        while let current = view {
            if let menu = current.menu(for: event) { return menu }
            view = current.superview
        }
        throw Failure("no menu at \(name)")
    }

    private func hover(_ name: String) async throws {
        guard let window else { throw Failure("no window") }
        let point = try centre(of: name)
        await snapshotBase()
        await glide(to: point)
        guard let view = window.contentView?.hitTest(point),
              let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 0, pressure: 0)
        else { throw Failure("nothing under \(name)") }
        view.mouseMoved(with: event)
    }

    private func scrollReads(to fraction: Double) throws {
        guard let reads = alignmentViews.first, let scroll = reads.enclosingScrollView else {
            throw Failure("no reads to scroll")
        }
        let room = max(0, reads.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: room * min(max(fraction, 0), 1)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Clicks a point twice in quick succession, as mouse events.
    private func doubleClick(_ name: String) async throws {
        guard let window else { throw Failure("no window") }
        let point = try centre(of: name)
        await snapshotBase()
        await glide(to: point)
        await withMouseEvents(pressedAt: point, in: window) { send in
            for clicks in 1...2 {
                send(.leftMouseDown, point, clicks)
                try? await Task.sleep(for: .milliseconds(40))
                send(.leftMouseUp, point, clicks)
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        for step in 0..<4 {
            ripple = CGFloat(step) / 3
            emit(hold: 0.07)
        }
        ripple = nil
    }

    /// Drags a control with mouse events sent to the window, so the gesture
    /// code runs exactly as it does under a hand, and notes how far the
    /// control ends up from the pointer at each step. A divider that keeps
    /// up with the pointer stays within a point of it.
    private func drag(_ name: String, by distance: CGFloat, steps: Int) async throws {
        guard let window else { throw Failure("no window") }
        let start = try centre(of: name)
        await snapshotBase()
        await glide(to: start)
        // The other numbered controls of the same kind, which a drag should
        // leave where they are: dragging one boundary moves only that one.
        let family = name.prefix { $0 != ":" }
        func others() -> [String: CGFloat] {
            var found: [String: CGFloat] = [:]
            for probe in TourTarget.Probe.all.allObjects
            where probe.name.hasPrefix(family + ":") && probe.name != name && probe.window != nil
                && Int(probe.name.dropFirst(family.count + 1)) != nil {
                found[probe.name] = probe.convert(probe.bounds, to: nil).midY
            }
            return found
        }
        let before = others()
        var gaps: [CGFloat] = []
        try await withMouseEvents(pressedAt: start, in: window) { send in
            send(.leftMouseDown, start, 1)
            pressed = true
            var here = start
            for step in 1...steps {
                // Window coordinates run bottom up, so down is minus.
                here = NSPoint(x: start.x, y: start.y - distance * CGFloat(step) / CGFloat(steps))
                send(.leftMouseDragged, here, 1)
                try? await Task.sleep(for: .milliseconds(30))
                window.contentView?.layoutSubtreeIfNeeded()
                gaps.append(try centre(of: name).y - here.y)
                pointer = here
                capture(hold: 0.04)
            }
            send(.leftMouseUp, here, 1)
            pressed = false
        }
        let after = others()
        let strayed = before.compactMap { key, y -> String? in
            guard let now = after[key], abs(now - y) > 0.5 else { return nil }
            return "\(key) \(String(format: "%.1f", now - y))"
        }.sorted()
        func text(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        let worst = gaps.map(abs).max() ?? 0
        measurements.append("drag \(name) \(text(distance)): worst \(text(worst)), "
                            + "others moved [\(strayed.joined(separator: ", "))], "
                            + "gaps \(gaps.map(text).joined(separator: " "))")
    }

    /// A sideways drag sent as real mouse events, and how far it moved the view.
    private func realPan(_ spec: String, by distance: CGFloat, steps: Int) async throws {
        guard let window else { throw Failure("no window") }
        let start = try centre(of: spec)
        guard let view = window.contentView?.hitTest(start) else { throw Failure("nothing at \(spec)") }
        let crossed = Scale(locus: model.renderedLocus, in: view).basesPerPoint * Double(distance)
        let before = model.locus.start
        await snapshotBase()
        await glide(to: start)
        await withMouseEvents(pressedAt: start, in: window) { send in
            send(.leftMouseDown, start, 1)
            pressed = true
            var here = start
            for step in 1...steps {
                here = NSPoint(x: start.x + distance * CGFloat(step) / CGFloat(steps), y: start.y)
                send(.leftMouseDragged, here, 1)
                try? await Task.sleep(for: .milliseconds(30))
                pointer = here
                capture(hold: 0.04)
            }
            send(.leftMouseUp, here, 1)
            pressed = false
        }
        await settle(0.3, timeout: 30)
        measurements.append("realpan \(spec) \(Int(distance)) in \(steps): moved \(before - model.locus.start) bases, "
                            + "the pointer crossed \(String(format: "%.1f", crossed)), "
                            + "read open \(model.selectedRead == nil ? "no" : "yes")")
    }

    /// Scroll events sent to the view under a target, and how far they moved
    /// the view: a trackpad's in points with phases, or a wheel's in lines.
    private func swipe(_ spec: String, across: Int32, up: Int32, events: Int, wheel: Bool) async throws {
        guard let window else { throw Failure("no window") }
        let point = try centre(of: spec)
        guard let view = window.contentView?.hitTest(point) else { throw Failure("nothing at \(spec)") }
        let before = model.locus
        for index in 0..<events {
            guard let made = CGEvent(scrollWheelEvent2Source: nil, units: wheel ? .line : .pixel, wheelCount: 2,
                                     wheel1: up, wheel2: across, wheel3: 0) else { continue }
            if !wheel {
                let phase: CGScrollPhase = index == 0 ? .began : index == events - 1 ? .ended : .changed
                made.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            }
            guard let event = NSEvent(cgEvent: made) else { continue }
            view.scrollWheel(with: event)
            try? await Task.sleep(for: .milliseconds(16))
        }
        await settle(0.3, timeout: 30)
        measurements.append("swipe \(spec) \(across),\(up) x\(events)\(wheel ? " wheel" : ""): "
                            + "moved \(before.start - model.locus.start) bases, "
                            + (before.length == model.locus.length ? "same zoom" : "zoomed to \(model.locus.length) bp"))
    }

    /// Runs `body` with real mouse events let into the window, and a press at
    /// `point` accepted by whatever view is there, handing it a `send` that
    /// delivers one event through the window, as the system delivers them,
    /// since that is where SwiftUI picks gestures up.
    private func withMouseEvents<T>(pressedAt point: NSPoint, in window: NSWindow,
                                    holding keys: NSEvent.ModifierFlags = [],
                                    _ body: @MainActor (@MainActor (NSEvent.EventType, NSPoint, Int) -> Void)
                                        async throws -> T)
        async rethrows -> T {
        window.ignoresMouseEvents = false
        defer { window.ignoresMouseEvents = true }
        if let hit = window.contentView?.hitTest(point) { Self.acceptFirstMouse(in: type(of: hit)) }
        return try await body { type, at, clicks in
            guard let event = NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: keys,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)
            else { return }
            window.sendEvent(event)
        }
    }

    /// Lets a press reach a view in a window that is not key.
    ///
    /// A tour runs in the background, so its window never becomes key, and
    /// AppKit spends a press on a window that is not key on making it key.
    /// Views that take that first press, such as a window's close button,
    /// answer yes here; the hosting view does not, so a drag needs it to.
    private static func acceptFirstMouse(in viewClass: AnyClass) {
        let selector = #selector(NSView.acceptsFirstMouse(for:))
        let yes: @convention(block) (NSView, NSEvent?) -> Bool = { _, _ in true }
        let implementation = imp_implementationWithBlock(yes)
        if !class_addMethod(viewClass, selector, implementation, "B@:@"),
           let method = class_getInstanceMethod(viewClass, selector) {
            method_setImplementation(method, implementation)
        }
    }

    /// Glides the pointer to a point with an ease, a frame per step.
    private func glide(to target: NSPoint) async {
        let start = pointer ?? NSPoint(x: target.x + 160, y: target.y - 90)
        let steps = 8
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let eased = t * t * (3 - 2 * t)
            pointer = NSPoint(x: start.x + (target.x - start.x) * eased,
                              y: start.y + (target.y - start.y) * eased)
            emit(hold: step == steps ? 0.25 : 0.04)
        }
    }

    /// Each read view drawn with its paths built in NSBezierPath, as before,
    /// and as Core Graphics paths, as now: whether every byte agrees.
    private func drawChecks() -> [String] {
        // The line under the pointer is drawn over either picture alike.
        HoverEdge.set(nil)
        var lines: [String] = []
        for view in readViews() {
            let area = view.visibleRect
            // In place, both: the paths and colours made as before, then as now.
            ReadsRenderer.enabled = false
            ReadPath.legacy = true
            ReadColours.legacy = true
            let before = drawn(view, area)
            ReadPath.legacy = false
            ReadColours.legacy = false
            let now = drawn(view, area)
            ReadsRenderer.enabled = true
            guard let before, let now, !area.isEmpty else { lines.append("drawcheck: nothing drawn"); continue }
            let differing = zip(before, now).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
            let place = (view.viewLocus ?? view.window_?.locus)?.displayString ?? ""
            lines.append(differing == 0 && before.count == now.count
                ? "drawcheck \(view.window_?.count ?? 0) reads of \(place): identical, \(now.count) bytes"
                : "drawcheck \(view.window_?.count ?? 0) reads of \(place): \(differing) of \(now.count) bytes DIFFER")
        }
        return lines
    }

    /// Each read view's reads drawn by the background renderer, in the
    /// format a bitmap of the view is drawn in, held to that bitmap.
    private func renderChecks() -> [String] {
        // The line under the pointer is drawn over either picture alike.
        HoverEdge.set(nil)
        var lines: [String] = []
        for view in readViews() {
            guard let picture = view.picture(), let area = pixelArea(view),
                  let rep = view.bitmapImageRepForCachingDisplay(in: area) else { continue }
            // The view drawing itself, in place, not showing a render; its
            // pinned lines are drawn over either picture alike, so left out.
            let markers = view.markers
            view.markers = []
            ReadsRenderer.enabled = false
            view.cacheDisplay(in: area, to: rep)
            ReadsRenderer.enabled = true
            view.markers = markers
            guard let space = rep.colorSpace.cgColorSpace, rep.bitsPerSample == 8, rep.samplesPerPixel == 4,
                  let drawn = rep.bitmapData,
                  let image = ReadsRenderer.render(picture, rect: area, scale: view.pixelScale, space: space,
                                                   background: Theme.background)
                      .flatMap({ ReadsRenderer.addingLabels($0, picture: picture, rect: area, scale: view.pixelScale,
                                                            space: space) }),
                  let bytes = image.dataProvider?.data, let rendered = CFDataGetBytePtr(bytes) else {
                lines.append("rendercheck: could not compare (\(rep.bitsPerSample) bits, \(rep.samplesPerPixel) samples)")
                continue
            }
            // A background picture is drawn in bands, so a pixel may come out
            // one shade from the view's own, never more.
            var differing = 0, furthest = 0
            var worst: (column: Int, row: Int)?
            let rowBytes = min(rep.bytesPerRow, image.bytesPerRow)
            for row in 0..<min(rep.pixelsHigh, image.height) {
                let a = drawn + row * rep.bytesPerRow, b = rendered + row * image.bytesPerRow
                for column in 0..<rowBytes where a[column] != b[column] {
                    differing += 1
                    let apart = abs(Int(a[column]) - Int(b[column]))
                    if apart > furthest { furthest = apart; worst = (column / 4, row) }
                }
            }
            if let worst, furthest > 1 {
                let a = drawn + worst.row * rep.bytesPerRow + worst.column * 4
                let b = rendered + worst.row * image.bytesPerRow + worst.column * 4
                lines.append("  pixel \(worst.column),\(worst.row): drawn \((0..<4).map { a[$0] }) rendered \((0..<4).map { b[$0] })")
                // Both pictures beside the frames, to see where they part.
                let sources = model.sources.flatMap { [$0.path, $0.indexPath] }
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? ReadOnly.write(png, to: request.output.appendingPathComponent("rendercheck-drawn.png").path, against: sources)
                }
                if let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try? ReadOnly.write(png, to: request.output.appendingPathComponent("rendercheck-rendered.png").path,
                                        against: sources)
                }
            }
            let place = (view.viewLocus ?? view.window_?.locus)?.displayString ?? ""
            let sizes = rep.pixelsWide == image.width && rep.pixelsHigh == image.height
            let pixels = image.width * image.height
            lines.append(!sizes
                ? "rendercheck \(view.window_?.count ?? 0) reads of \(place): sizes DIFFER"
                : furthest <= 1
                ? "rendercheck \(view.window_?.count ?? 0) reads of \(place): within one shade, "
                    + "\(differing) of \(pixels * 4) bytes a shade apart, \(image.width) x \(image.height) pixels"
                : "rendercheck \(view.window_?.count ?? 0) reads of \(place): \(differing) bytes DIFFER, by up to \(furthest)")
        }
        return lines
    }

    private func renderTimes(times: Int) -> [String] {
        var lines: [String] = []
        for view in readViews() {
            guard let picture = view.picture(), let area = pixelArea(view),
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { continue }
            var elapsed: [Double] = []
            for _ in 0..<max(1, times) {
                let began = DispatchTime.now().uptimeNanoseconds
                _ = ReadsRenderer.render(picture, rect: area, scale: view.pixelScale, space: space,
                                         background: Theme.background)
                elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6)
            }
            elapsed.sort()
            lines.append(String(format: "render %d reads of %@ in the background: median %.2f ms, best %.2f ms",
                                view.window_?.count ?? 0,
                                (view.viewLocus ?? view.window_?.locus)?.displayString ?? "",
                                elapsed[elapsed.count / 2], elapsed[0]))
        }
        return lines
    }

    /// How much of a read view's visible part is not background, drawn as the
    /// screen draws it: a picture from the background, or one standing in.
    private func shownShare(_ view: AlignmentView) -> Double {
        let area = view.visibleRect
        guard !area.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: area) else { return 0 }
        view.cacheDisplay(in: area, to: rep)
        guard let bytes = rep.bitmapData, rep.samplesPerPixel >= 3 else { return 0 }
        let first = (bytes[0], bytes[1], bytes[2])
        var other = 0, total = 0
        for row in stride(from: 0, to: rep.pixelsHigh, by: 4) {
            let line = bytes + row * rep.bytesPerRow
            for column in stride(from: 0, to: rep.pixelsWide, by: 4) {
                let at = line + column * rep.samplesPerPixel
                total += 1
                if (at[0], at[1], at[2]) != first { other += 1 }
            }
        }
        return total == 0 ? 0 : Double(other) / Double(total)
    }

    /// The view's visible part with whole pixels at its edges.
    private func pixelArea(_ view: NSView) -> NSRect? {
        let visible = view.visibleRect
        let scale = view.pixelScale
        guard !visible.isEmpty else { return nil }
        func down(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.down) / scale }
        func up(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.up) / scale }
        return NSRect(x: down(visible.minX), y: down(visible.minY),
                      width: up(visible.maxX) - down(visible.minX), height: up(visible.maxY) - down(visible.minY))
    }

    /// What a view draws over `area`, as bytes.
    private func drawn(_ view: NSView, _ area: NSRect) -> Data? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: area) else { return nil }
        view.cacheDisplay(in: area, to: rep)
        guard let bytes = rep.bitmapData else { return nil }
        return Data(bytes: bytes, count: rep.bytesPerRow * rep.pixelsHigh)
    }

    private func readViews() -> [AlignmentView] {
        guard let root = window?.contentView else { return [] }
        var found: [AlignmentView] = []
        var pending = [root]
        while let view = pending.popLast() {
            if let reads = view as? AlignmentView { found.append(reads) }
            pending.append(contentsOf: view.subviews)
        }
        return found
    }

    /// How long each read view on screen takes to draw what it shows.
    private func drawTimes(times: Int) -> [String] {
        var lines: [String] = []
        for view in readViews() {
            let area = view.visibleRect
            guard !area.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: area) else { continue }
            var elapsed: [Double] = []
            for _ in 0..<max(1, times) {
                let began = DispatchTime.now().uptimeNanoseconds
                view.cacheDisplay(in: area, to: rep)
                elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6)
            }
            elapsed.sort()
            lines.append(String(format: "draw %d reads of %@ in %.0f x %.0f points: median %.2f ms, best %.2f ms",
                                view.window_?.count ?? 0,
                                (view.viewLocus ?? view.window_?.locus)?.displayString ?? "",
                                area.width, area.height, elapsed[elapsed.count / 2], elapsed[0]))
        }
        return lines
    }

    /// The process's physical footprint, now and at its peak, in bytes.
    private func memoryLine(label: String) -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return "memory \(label): unknown" }
        return "memory \(label): footprint \(info.phys_footprint) bytes, peak \(info.ledger_phys_footprint_peak) bytes"
    }

    /// The window's content as a bitmap, cropped to what the app lays out.
    private func snapshot() -> NSBitmapImageRep? {
        guard let window, let view = window.contentView else { return nil }
        window.makeFirstResponder(nil)
        view.layoutSubtreeIfNeeded()
        // What has changed is drawn here as the screen would draw it, which
        // is the app's time; drawing the whole window again into the frame,
        // with every read in place, is the tour's.
        window.displayIfNeeded()
        return TourCaptures.shared.during { () -> NSBitmapImageRep? in
            // The content view runs up under the title bar, which draws nothing
            // here, so the frame is cut to the part the app actually lays out.
            let area = view.convert(window.contentLayoutRect, from: nil).intersection(view.bounds)
            guard !area.isEmpty,
                  let rep = view.bitmapImageRepForCachingDisplay(in: area) else { return nil }
            // Every read drawn in place, so a render on its way cannot leave a gap.
            ReadsRenderer.inPlace { view.cacheDisplay(in: area, to: rep) }
            // A strip of bases floats in a window of its own, over this one,
            // and a sheet in one attached to it.
            for child in (window.childWindows ?? []) + [window.attachedSheet].compactMap({ $0 }) where child.isVisible {
                guard let strip = child.contentView,
                      let piece = strip.bitmapImageRepForCachingDisplay(in: strip.bounds) else { continue }
                strip.cacheDisplay(in: strip.bounds, to: piece)
                let place = view.convert(window.convertFromScreen(child.frame), from: nil)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                let y = view.isFlipped ? area.maxY - place.maxY : place.minY - area.minY
                piece.draw(in: NSRect(x: place.minX - area.minX, y: y, width: place.width, height: place.height))
                NSGraphicsContext.restoreGraphicsState()
            }
            return rep
        }
    }

    /// Scrolls whatever holds a control so the control sits near its top.
    private func scrollPanel(toShow name: String) throws {
        guard let probe = TourTarget.Probe.named(name) else {
            throw Failure("no control called \(name) on screen")
        }
        var ancestor = probe.superview
        while let view = ancestor, !(view is NSScrollView) { ancestor = view.superview }
        guard let scroll = ancestor as? NSScrollView, let document = scroll.documentView else {
            throw Failure("\(name) is not inside anything that scrolls")
        }
        let frame = probe.convert(probe.bounds, to: document)
        let clip = scroll.contentView
        let overflow = max(0, document.frame.height - clip.bounds.height)
        let y = document.isFlipped
            ? frame.minY - 12
            : frame.maxY + 12 - clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: min(overflow, max(0, y))))
        scroll.reflectScrolledClipView(clip)
    }

    /// Scrolls the open side panel, the rightmost wide scroll view with more
    /// content than it shows, to a fraction of the way down.
    private func scrollPanel(to fraction: Double) {
        guard let root = window?.contentView else { return }
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(root)

        let panel = found
            .filter { scroll in
                scroll.bounds.width > 200
                    && (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height + 1
            }
            .max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        guard let panel, let document = panel.documentView else { return }

        let clip = panel.contentView
        let overflow = max(0, document.frame.height - clip.bounds.height)
        let share = CGFloat(min(1, max(0, fraction)))
        let y = document.isFlipped ? overflow * share : overflow * (1 - share)
        clip.scroll(to: NSPoint(x: 0, y: y))
        panel.reflectScrolledClipView(clip)
    }
}

// MARK: - Overlay

extension Tour {

    /// Where a target is, in window coordinates.
    ///
    /// `read <name> [right]` is where that read is drawn, `pos <n>` a position
    /// on the canvas, `ruler <n>` a position on the ruler. Anything else names
    /// a control marked with `tourTarget`, optionally `[i/n]` for the i-th of
    /// n equal rows within it, such as one option of a radio group.
    fileprivate func rect(of spec: String) throws -> NSRect {
        let words = spec.split(separator: " ").map(String.init)
        switch words.first {
        case "read":
            guard words.count >= 2 else { throw Failure("read <name>") }
            let hash = NameHash.of(words[1])
            let place = words.count == 4 ? Int(words[3].replacingOccurrences(of: ",", with: "")) : nil
            let at = words.count == 4 && words[2] == "at" ? place : nil
            // In the column open for the insertion after that base.
            let after = words.count == 4 && words[2] == "after" ? place : nil
            let found = alignmentViews.compactMap { view -> NSPoint? in
                guard var point = view.tourPoint(forRead: hash),
                      view.visibleRect.contains(point) else { return nil }
                if let at { point.x = view.tourPoint(forPosition: at) }
                if let after {
                    guard let x = view.tourPoint(forInsertionAfter: after) else { return nil }
                    point.x = x
                }
                return view.convert(point, to: nil)
            }
            let pick = words.count > 2 && words[2] == "right"
                ? found.max { $0.x < $1.x } : found.min { $0.x < $1.x }
            guard let pick else { throw Failure("\(words[1]) is not on screen") }
            return NSRect(x: pick.x - 1, y: pick.y - 1, width: 2, height: 2)

        case "pos":
            guard words.count == 2, let position = Int(words[1].replacingOccurrences(of: ",", with: "")),
                  let canvas = alignmentViews.min(by: { $0.convert($0.bounds, to: nil).minX
                                                      < $1.convert($1.bounds, to: nil).minX })
            else { throw Failure("pos <position>") }
            let shown = canvas.visibleRect
            let local = NSPoint(x: canvas.tourPoint(forPosition: position), y: shown.midY)
            let point = canvas.convert(local, to: nil)
            return NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)

        case "coverage", "gene":
            // A position on the first coverage track, or on the gene track on
            // the row of the gene there.
            guard words.count == 2, let position = Int(words[1].replacingOccurrences(of: ",", with: "")) else {
                throw Failure("\(words[0]) <position>")
            }
            let track: NSView? = words[0] == "coverage"
                ? views(of: CoverageView.self).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
                : views(of: GeneTrackView.self).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
            guard let track, let locus = (track as? LocusTrack)?.trackLocus else { throw Failure("no \(words[0]) track") }
            let local = (track as? GeneTrackView)?.tourPoint(forPosition: position)
                ?? NSPoint(x: Scale(locus: locus, in: track).x(position - 1), y: track.visibleRect.midY)
            let point = track.convert(local, to: nil)
            return NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)

        case "insertionbox":
            // The mark at the foot of the first depth histogram over the
            // insertion site after a 1-based position.
            guard words.count == 2, let after = Int(words[1].replacingOccurrences(of: ",", with: "")),
                  let track = views(of: CoverageView.self).min(by: { $0.convert($0.bounds, to: nil).minX
                                                                  < $1.convert($1.bounds, to: nil).minX }),
                  let local = track.tourPoint(forInsertionAfter: after)
            else { throw Failure("no mark over an insertion after \(words.dropFirst().joined())") }
            let point = track.convert(local, to: nil)
            return NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)

        case "features":
            // A position on the first table track, in its first lane.
            guard words.count == 2, let position = Int(words[1].replacingOccurrences(of: ",", with: "")),
                  let track = views(of: FeatureTrackView.self).min(by: { $0.convert($0.bounds, to: nil).minX
                                                                      < $1.convert($1.bounds, to: nil).minX })
            else { throw Failure("features <position>") }
            let x = Scale(locus: track.locus, in: track).x(position - 1)
            let point = track.convert(NSPoint(x: x, y: 8), to: nil)
            return NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)

        case "variant":
            // A position on the first variant track, in its first lane.
            guard words.count == 2, let position = Int(words[1].replacingOccurrences(of: ",", with: "")),
                  let track = views(of: VariantTrackView.self).min(by: { $0.convert($0.bounds, to: nil).minX
                                                                      < $1.convert($1.bounds, to: nil).minX })
            else { throw Failure("variant <position>") }
            let x = Scale(locus: track.locus, in: track).x(position - 1)
            let point = track.convert(NSPoint(x: x, y: 8), to: nil)
            return NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)

        case "sequence":
            // A position on the first reference strip.
            guard words.count == 2, let position = Int(words[1].replacingOccurrences(of: ",", with: "")),
                  let strip = views(of: SequenceView.self).min(by: { $0.convert($0.bounds, to: nil).minX
                                                                  < $1.convert($1.bounds, to: nil).minX })
            else { throw Failure("sequence <position>") }
            let x = Scale(locus: strip.locus, in: strip).x(position - 1)
            let point = strip.convert(NSPoint(x: x, y: strip.bounds.midY), to: nil)
            return NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)

        case "centre":
            // A position on the strip above the ruler, which names the middle.
            guard words.count == 2, let position = Int(words[1].replacingOccurrences(of: ",", with: "")),
                  let strip = views(of: CentreView.self).min(by: { $0.convert($0.bounds, to: nil).minX
                                                                < $1.convert($1.bounds, to: nil).minX })
            else { throw Failure("centre <position>") }
            let x = Scale(locus: strip.locus, in: strip).x(position - 1)
            let point = strip.convert(NSPoint(x: x, y: strip.bounds.midY), to: nil)
            return NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)

        case "ruler":
            guard words.count == 2, let position = Int(words[1].replacingOccurrences(of: ",", with: "")),
                  let ruler = views(of: RulerView.self).min(by: { $0.convert($0.bounds, to: nil).minX
                                                               < $1.convert($1.bounds, to: nil).minX })
            else { throw Failure("ruler <position>") }
            let point = ruler.convert(ruler.tourPoint(forPosition: position), to: nil)
            return NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)

        default:
            var name = spec
            var slice: (index: Int, of: Int)?
            if let open = spec.lastIndex(of: "["), spec.hasSuffix("]") {
                let inner = spec[spec.index(after: open)..<spec.index(before: spec.endIndex)]
                let parts = inner.split(separator: "/").compactMap { Int($0) }
                if parts.count == 2 { slice = (parts[0], parts[1]) }
                name = String(spec[..<open])
            }
            guard let probe = TourTarget.Probe.named(name), probe.window != nil else {
                throw Failure("no control called \(name) on screen")
            }
            var frame = probe.convert(probe.bounds, to: nil)
            if let slice, slice.of > 0 {
                // Window coordinates run bottom up, rows are counted top down.
                let height = frame.height / CGFloat(slice.of)
                frame = NSRect(x: frame.minX, y: frame.maxY - height * CGFloat(slice.index + 1),
                               width: frame.width, height: height)
            }
            return frame
        }
    }

    fileprivate func centre(of spec: String) throws -> NSPoint {
        let frame = try rect(of: spec)
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    fileprivate var alignmentViews: [AlignmentView] { views(of: AlignmentView.self) }

    /// The editable text box under a target, the smallest where they nest.
    private func textBox(at target: String) throws -> NSTextField {
        let point = try centre(of: target)
        let field = views(of: NSTextField.self)
            .filter { $0.isEditable && $0.convert($0.bounds, to: nil).contains(point) }
            .min { $0.bounds.width < $1.bounds.width }
        guard let field else { throw Failure("no text box at \(target)") }
        return field
    }

    /// ⌘C, ⌘X, ⌘V or ⌘A pressed in `window`, as AppKit takes a key with ⌘
    /// held: offered to the window's own views first, then to Edit, whose
    /// item sends its action along the responder chain from the first
    /// responder. A key window gets it through the app's queue, as a person's
    /// key; one that is not, after a quiet focus, is walked through the same
    /// steps here. What it did goes in measurements.txt. `pasting` is put on
    /// the clipboard first, and the clipboard is put back as it was after.
    private func editKey(_ key: String, code: UInt16, named name: String, pasting: String?,
                         in window: NSWindow) async throws {
        let board = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = board.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        defer {
            board.clearContents()
            board.writeObjects(saved.map { pairs in
                let item = NSPasteboardItem()
                for (type, data) in pairs { item.setData(data, forType: type) }
                return item
            })
        }
        if let pasting {
            board.clearContents()
            board.setString(pasting, forType: .string)
        }
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           characters: key, charactersIgnoringModifiers: key,
                                           isARepeat: false, keyCode: code) else { throw Failure("no ⌘\(key) event") }
        let pressedIn = window.firstResponder.map { "\(type(of: $0))" } ?? "nothing"
        let before = board.changeCount
        let route: String
        if window.isKeyWindow {
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(300))
            route = "sent through the app"
        } else if window.performKeyEquivalent(with: event) {
            route = "taken by a view in the window before Edit"
        } else if let item = Self.menuItem(withKey: key, in: NSApp.mainMenu), let action = item.action {
            var target = window.firstResponder
            while let responder = target, !responder.responds(to: action) { target = responder.nextResponder }
            let enabled = target.map { responder in
                (responder as? NSMenuItemValidation)?.validateMenuItem(item)
                    ?? (responder as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
            } ?? false
            route = "Edit's \(item.title) reaching \(target.map { "\(type(of: $0))" } ?? "nothing")"
                + (target != nil && !enabled ? ", which turned it down" : "")
            if let target, enabled { _ = NSApp.sendAction(action, to: target, from: item) }
        } else {
            route = "no menu item on ⌘\(key.uppercased())"
        }
        var line = "key \(name) in \(pressedIn): \(route)"
        if name == "copy" || name == "cut" {
            line += board.changeCount == before ? ", the clipboard unchanged"
                : ", the clipboard [\(board.types?.map(\.rawValue).joined(separator: ", ") ?? "")] "
                    + (board.string(forType: .string) ?? "")
                        .replacingOccurrences(of: "\t", with: "\\t").replacingOccurrences(of: "\n", with: "\\n")
        }
        if let text = window.firstResponder as? NSTextView {
            line += ", its text " + text.string.replacingOccurrences(of: "\n", with: "\\n")
                + ", \(NSStringFromRange(text.selectedRange())) selected"
        }
        measurements.append(line)
    }

    private static func menuItem(withKey key: String, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.keyEquivalent == key, item.keyEquivalentModifierMask == .command { return item }
            if let found = menuItem(withKey: key, in: item.submenu) { return found }
        }
        return nil
    }

    fileprivate func views<V: NSView>(of type: V.Type) -> [V] {
        guard let root = window?.contentView else { return [] }
        var found: [V] = []
        func walk(_ view: NSView) {
            if let match = view as? V { found.append(match) }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// The reference position under a window point, when it is on the canvas.
    fileprivate func canvasPosition(at point: NSPoint) -> Int? {
        for canvas in alignmentViews {
            let local = canvas.convert(point, from: nil)
            if canvas.visibleRect.contains(local) { return canvas.tourPosition(at: local) }
        }
        return nil
    }

    /// The snapshot with the pointer, highlight, ripple and caption drawn on.
    fileprivate func compose(_ snapshot: NSBitmapImageRep) -> NSBitmapImageRep? {
        guard let copy = snapshot.copy() as? NSBitmapImageRep,
              let window, let view = window.contentView,
              let context = NSGraphicsContext(bitmapImageRep: copy) else { return nil }
        let area = view.convert(window.contentLayoutRect, from: nil).intersection(view.bounds)

        // A context made from the bitmap already works in its point size, so
        // everything below is laid out in points with no further scaling.
        func local(_ point: NSPoint) -> NSPoint {
            let p = view.convert(point, from: nil)
            return NSPoint(x: p.x - area.minX,
                           y: view.isFlipped ? area.maxY - p.y : p.y - area.minY)
        }
        func local(_ rect: NSRect) -> NSRect {
            let a = local(NSPoint(x: rect.minX, y: rect.minY))
            let b = local(NSPoint(x: rect.maxX, y: rect.maxY))
            return NSRect(x: min(a.x, b.x), y: min(a.y, b.y),
                          width: abs(b.x - a.x), height: abs(b.y - a.y))
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let accent = NSColor.controlAccentColor

        if let highlight, let target = try? rect(of: highlight) {
            let box = local(target).insetBy(dx: -4, dy: -3)
            let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            accent.withAlphaComponent(0.10).setFill()
            path.fill()
            accent.setStroke()
            path.lineWidth = 2.5
            path.stroke()
        }

        if let sweep {
            let a = local(sweep.from)
            let b = local(sweep.to)
            if let ruler = views(of: RulerView.self).first {
                let band = local(ruler.convert(ruler.bounds, to: nil))
                accent.withAlphaComponent(0.28).setFill()
                NSRect(x: min(a.x, b.x), y: band.minY, width: abs(b.x - a.x),
                       height: band.height).fill()
            }
        }

        if let pointer {
            let at = local(pointer)
            if let ripple {
                let radius = 6 + 20 * ripple
                let circle = NSBezierPath(ovalIn: NSRect(x: at.x - radius, y: at.y - radius,
                                                         width: radius * 2, height: radius * 2))
                accent.withAlphaComponent(0.30 * (1 - ripple)).setFill()
                circle.fill()
                accent.withAlphaComponent(0.9 * (1 - ripple)).setStroke()
                circle.lineWidth = 2.5
                circle.stroke()
            }
            if pressed {
                accent.withAlphaComponent(0.35).setFill()
                NSBezierPath(ovalIn: NSRect(x: at.x - 8, y: at.y - 8, width: 16, height: 16)).fill()
            }
            drawArrow(at: at)
            if let badge { drawPill(badge, at: NSPoint(x: at.x + 22, y: at.y - 30), size: 11) }
        }

        if let caption {
            drawPill(caption, at: NSPoint(x: area.width / 2, y: 74), size: 15, centred: true)
        }

        NSGraphicsContext.restoreGraphicsState()
        return copy
    }

    /// The system arrow, larger than life so it reads at GIF size.
    private func drawArrow(at hotSpot: NSPoint) {
        let cursor = NSCursor.arrow
        let image = cursor.image
        let grow: CGFloat = 1.45
        let size = NSSize(width: image.size.width * grow, height: image.size.height * grow)
        let origin = NSPoint(x: hotSpot.x - cursor.hotSpot.x * grow,
                             y: hotSpot.y - (image.size.height - cursor.hotSpot.y) * grow)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        image.draw(in: NSRect(origin: origin, size: size))
        NSGraphicsContext.restoreGraphicsState()
    }

    /// White text on a dark rounded plate, for captions and badges.
    private func drawPill(_ text: String, at point: NSPoint, size: CGFloat, centred: Bool = false) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Fonts.system(size, .semibold),
            .foregroundColor: NSColor.white,
        ]
        let label = text as NSString
        let measured = label.size(withAttributes: attributes)
        let padding = NSSize(width: size * 0.9, height: size * 0.5)
        var plate = NSRect(x: point.x, y: point.y,
                           width: measured.width + padding.width * 2,
                           height: measured.height + padding.height * 2)
        if centred { plate.origin.x -= plate.width / 2 }
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: plate, xRadius: plate.height / 2.4, yRadius: plate.height / 2.4).fill()
        label.draw(at: NSPoint(x: plate.minX + padding.width, y: plate.minY + padding.height),
                   withAttributes: attributes)
    }
}

// MARK: - Stalls

/// Notices when the main thread stops answering, which is what the spinning
/// pointer means, and which command it happened during.
///
/// A background timer sends the main thread a note every 50 ms and the note
/// records how late it ran. A blocked main thread runs a queue of late notes
/// once it is free, and the first of them shows how long it was gone.
private final class StallWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var current = "start"
    private var worstByCommand: [String: Double] = [:]
    private var order: [String] = []
    private let queue = DispatchQueue(label: "rex.tour.stalls")
    /// Where a stall's sample goes: what the main thread was doing, taken
    /// while it was still stuck, since afterwards there is nothing to see.
    private let samples: URL
    private var lastAnswer = DispatchTime.now().uptimeNanoseconds
    private var sampled = false
    private var sampleCount = 0

    init(samples: URL) { self.samples = samples }

    var command: String {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    func start() { ping() }

    private func ping() {
        let sent = DispatchTime.now().uptimeNanoseconds
        let during = command
        // An answer can land between reading the clock and taking the lock.
        let silent = lock.withLock { sent > lastAnswer ? Double(sent - lastAnswer) / 1e9 : 0 }
        if silent > 1, lock.withLock({ !sampled && sampleCount < 3 }) {
            lock.withLock { sampled = true; sampleCount += 1 }
            let sample = Process()
            sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sample.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "2", "-file",
                                samples.appendingPathComponent("stall-\(sampleCount).txt").path]
            sample.standardOutput = FileHandle.nullDevice
            sample.standardError = FileHandle.nullDevice
            try? sample.run()
        }
        let before = TourCaptures.shared.spentSoFar
        DispatchQueue.main.async {
            let now = DispatchTime.now().uptimeNanoseconds
            let late = TourCaptures.shared.appWait(sent: sent, before: before)
            self.lock.withLock {
                self.lastAnswer = now
                self.sampled = false
                if self.worstByCommand[during] == nil { self.order.append(during) }
                self.worstByCommand[during] = max(self.worstByCommand[during] ?? 0, late)
            }
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in self?.ping() }
    }

    func worst(over threshold: Double) -> [(command: String, seconds: Double)] {
        lock.withLock {
            order.compactMap { command in
                worstByCommand[command].flatMap { $0 > threshold ? (command, $0) : nil }
            }
        }
    }
}

// MARK: - Targets

/// Marks a control so a tour can point at it.
///
/// A transparent AppKit view sits behind the control at exactly its size, and
/// the tour reads its frame. It never takes a click and does nothing unless a
/// tour is running, so it costs normal use nothing.
struct TourTarget: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.name = name
        if Tour.isActive { Probe.all.add(probe) }
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.name = name
    }

    final class Probe: NSView {
        var name = ""
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        @MainActor static let all = NSHashTable<Probe>.weakObjects()

        /// The probe on screen with that name, the newest if there are several.
        @MainActor static func named(_ name: String) -> Probe? {
            all.allObjects.last { $0.name == name && $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
        }
    }
}

extension View {
    /// Names this control for the tour, which can then point at it.
    func tourTarget(_ name: String) -> some View {
        background(TourTarget(name: name))
    }
}

extension Notification.Name {
    /// Puts text in a toolbar box, as typing it would.
    static let rexTourType = Notification.Name("rex.tourType")
}

/// How long the main thread keeps a note waiting, at most, while it runs: a
/// note every 2 ms from another thread, each timed until the main thread
/// gets to it.
/// The tour's own time on the main thread: drawing the whole window into a
/// frame, every read in place, and writing it as a PNG. A watch waiting
/// behind that took it for the app's stall: a gene click, 6 ms of the
/// app's, read as 0.4 s.
final class TourCaptures: @unchecked Sendable {
    static let shared = TourCaptures()
    private let lock = NSLock()
    private var spent: UInt64 = 0
    private var began: UInt64?
    private var depth = 0

    /// Nanoseconds the tour has spent capturing, the capture under way
    /// included up to now. A wait less what this grew by over it is the app's.
    var spentSoFar: UInt64 {
        let now = DispatchTime.now().uptimeNanoseconds
        return lock.withLock { spent + (began.map { now - $0 } ?? 0) }
    }

    @discardableResult
    func during<T>(_ body: () -> T) -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            if depth == 0 { began = start }
            depth += 1
        }
        defer {
            let end = DispatchTime.now().uptimeNanoseconds
            lock.withLock {
                depth -= 1
                if depth == 0, let began { spent += end - began }
                if depth == 0 { began = nil }
            }
        }
        return body()
    }

    /// How long a ping sent at `sent` waited because of the app, with what
    /// the tour spent capturing since `before` taken off.
    func appWait(sent: UInt64, before: UInt64) -> Double {
        let waited = DispatchTime.now().uptimeNanoseconds - sent
        let own = spentSoFar - before
        return Double(waited - min(waited, own)) / 1e9
    }
}

final class MainThreadWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var worst: Double = 0
    private var running = true
    private let queue = DispatchQueue(label: "rex.tour.watch")

    func start() { ping() }

    private func ping() {
        guard lock.withLock({ running }) else { return }
        let sent = DispatchTime.now().uptimeNanoseconds
        let before = TourCaptures.shared.spentSoFar
        DispatchQueue.main.async {
            let late = TourCaptures.shared.appWait(sent: sent, before: before)
            self.lock.withLock { self.worst = max(self.worst, late) }
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in self?.ping() }
    }

    /// Stops it and gives the longest wait, in seconds.
    func stop() -> Double {
        lock.withLock {
            running = false
            return worst
        }
    }
}
