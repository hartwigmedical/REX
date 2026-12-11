import AppKit
import SwiftUI
import Vision
import GBCore

extension View {
    /// Covers the view's visible area in a redacted screenshot, independently
    /// of text recognition, truncation or the shape of an identifier.
    func namesASample() -> some View { background(ScreenshotRedactionRegion()) }
}

private struct ScreenshotRedactionRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> ScreenshotRedactionView { ScreenshotRedactionView() }
    func updateNSView(_ view: ScreenshotRedactionView, context: Context) {}
}

/// A marker in the captured window's own view tree. It draws nothing and
/// takes no input; its current clipped bounds supply the screenshot mask.
final class ScreenshotRedactionView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A picture of a REX window to share: saved to Downloads and copied, with
/// what could name a sample covered unless asked otherwise. The text is read
/// off the picture itself, on this Mac, so whatever the window shows, and
/// wherever, is found the same way. It is a best effort, not a guarantee.
enum Screenshot {
    /// The window as drawn, the title bar left out. Its own, so no screen
    /// recording permission is needed.
    @MainActor
    static func image(of window: NSWindow) -> CGImage? { capture(window)?.image }

    /// The window as drawn, and where in it, in its pixels from the bottom
    /// left, REX drew a name that could identify a sample.
    @MainActor
    static func capture(_ window: NSWindow) -> (image: CGImage, names: [CGRect])? {
        guard let view = window.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        // The content view runs up under the title bar, which draws nothing
        // here, so the picture is cut to the part the app lays out.
        let area = view.convert(window.contentLayoutRect, from: nil).intersection(view.bounds)
        guard !area.isEmpty else { return nil }
        let image: CGImage
        if #available(macOS 14, *) {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: area) else { return nil }
            // Every read drawn in place, so a render on its way cannot leave a gap.
            ReadsRenderer.inPlace { view.cacheDisplay(in: area, to: rep) }
            guard let drawn = rep.cgImage else { return nil }
            image = drawn
        } else {
            // macOS 13 leaves a system button's title out of a window's views
            // drawn into a picture, so there the window is taken as the screen
            // shows it: REX's own, which needs no permission either.
            guard let shown = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                                                      [.boundsIgnoreFraming, .bestResolution]) else { return nil }
            let inWindow = view.convert(area, to: nil)
            let scale = CGFloat(shown.width) / window.frame.width
            guard let cut = shown.cropping(to: CGRect(x: inWindow.minX * scale,
                                                      y: (window.frame.height - inWindow.maxY) * scale,
                                                      width: inWindow.width * scale,
                                                      height: inWindow.height * scale)) else { return nil }
            image = cut
        }
        let names = redactionRects(in: view, area: area,
                                   imageSize: CGSize(width: image.width, height: image.height))
        return (image, names)
    }

    /// Resolve masks synchronously from this window, after layout. Native
    /// conversions handle scrolling, flipped views and windows independently.
    @MainActor
    static func redactionRects(in view: NSView, area: CGRect, imageSize: CGSize) -> [CGRect] {
        guard !area.isEmpty else { return [] }
        var places: [CGRect] = []
        func visit(_ child: NSView) {
            guard !child.isHiddenOrHasHiddenAncestor else { return }
            if child is ScreenshotRedactionView {
                let rect = view.convert(child.visibleRect.intersection(child.bounds), from: child).intersection(area)
                guard !rect.isEmpty else { return }
                let x = (rect.minX - area.minX) * imageSize.width / area.width
                let y = (view.isFlipped ? area.maxY - rect.maxY : rect.minY - area.minY)
                    * imageSize.height / area.height
                places.append(CGRect(x: x, y: y, width: rect.width * imageSize.width / area.width,
                                     height: rect.height * imageSize.height / area.height))
            }
            for subview in child.subviews { visit(subview) }
        }
        visit(view)
        return places
    }

    /// Where the next one goes: Downloads, named for when it was taken.
    static func destination() -> URL {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                               timeZone: .current, calendar: .current))
        return folder.appendingPathComponent("REX \(stamp).png")
    }

    /// Covers `names`, when given, and the places REX drew one, then writes
    /// the picture to `url` and puts it on the clipboard. Returns how many
    /// stretches were covered.
    static func save(_ image: CGImage, covering names: [String]?, drawn: [CGRect] = [], to url: URL,
                     sources: [String?], copy: Bool = true) throws -> Int {
        let (shown, covered) = try names.map { try redacted(image, names: $0, drawn: drawn) } ?? (image, 0)
        guard let png = NSBitmapImageRep(cgImage: shown).representation(using: .png, properties: [:]) else {
            throw HtsError.ioFailed("could not make a PNG of the window")
        }
        try ReadOnly.write(png, to: url.path, against: sources)
        guard copy else { return covered }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        return covered
    }

    /// The picture with every stretch of text `Redaction` finds blacked out,
    /// and every place in `drawn`, which needs no finding.
    static func redacted(_ image: CGImage, names: [String], drawn: [CGRect] = []) throws -> (CGImage, Int) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Names and IDs are not words, and correcting them would miss them.
        request.usesLanguageCorrection = false
        // The panels' smallest text is a sliver of the window's height, below
        // the default, which leaves out anything under a thirty second of it.
        request.minimumTextHeight = 0
        try VNImageRequestHandler(cgImage: image).perform([request])

        var boxes: [CGRect] = []
        for observation in request.results ?? [] {
            guard let text = observation.topCandidates(1).first else { continue }
            for range in Redaction.ranges(in: text.string, names: names) {
                boxes.append((try? text.boundingBox(for: range))?.boundingBox ?? observation.boundingBox)
            }
        }

        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw HtsError.ioFailed("could not draw the window to cover it")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for place in drawn { context.fill(place.insetBy(dx: -4, dy: -2)) }
        for box in boxes {
            // Vision's boxes are fractions of the picture from its bottom left,
            // as the context's own coordinates are. A little over, so no edge
            // of a letter shows.
            context.fill(CGRect(x: box.minX * CGFloat(width), y: box.minY * CGFloat(height),
                                width: box.width * CGFloat(width), height: box.height * CGFloat(height))
                .insetBy(dx: -4, dy: -3))
        }
        guard let covered = context.makeImage() else { throw HtsError.ioFailed("could not cover the window") }
        return (covered, boxes.count + drawn.count)
    }
}

extension BrowserModel {
    /// Saves `window` to Downloads and copies it, with what could name a
    /// sample covered unless `redacted` is false: the BAMs' and the fusions
    /// file's names, their read groups, and anything shaped like a Hartwig
    /// sample ID, an address or a path. The covering reads the picture's own
    /// text, so it is a best effort, and the picture is worth a look before
    /// it goes anywhere.
    func takeScreenshot(of window: NSWindow?, redacted: Bool) {
        // Taken whatever is open, as a macOS screenshot, covering nothing,
        // could be anyway. What it covers is a best effort, and the person's
        // to check.
        guard let window, let shot = Screenshot.capture(window) else {
            status = "Could not take a screenshot"
            return
        }
        let image = shot.image, drawn = redacted ? shot.names : []
        let names: [String]? = redacted ? screenshotNames() : nil
        let sources: [String?] = self.sources.flatMap { [$0.path, $0.indexPath] }
        let url = Screenshot.destination()
        let job = activity.begin("Taking a screenshot", detail: redacted ? "covering sample names" : "")
        let picture = UncheckedImage(image: image)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try Screenshot.save(picture.image, covering: names, drawn: drawn, to: url, sources: sources) }
            }.value
            self.activity.end(job)
            switch outcome {
            case .success(let covered):
                self.log.info("screenshot", "\(url.lastPathComponent), \(covered) covered")
                self.status = "Screenshot saved to Downloads and copied"
                    + (redacted ? ", \(covered) name\(covered == 1 ? "" : "s") covered. Check it before sharing" : "")
            case .failure(let error):
                self.diagnostics.record(error, what: "Could not take a screenshot")
            }
        }
    }
}

extension BrowserModel {
    /// What a screenshot looks for to cover: the BAMs', the fusions file's and
    /// the tracks' names, their read groups, and the read names on show.
    func screenshotNames() -> [String] {
        var names: [String] = sources.flatMap { source in
            Redaction.names(ofSource: source.path) + (source.indexPath.map(Redaction.names(ofSource:)) ?? [])
                + Redaction.readGroupValues(inHeader: source.reader.headerText)
        }
        names += fusionsFile.map(Redaction.names(ofSource:)) ?? []
        // VCF and table tracks go by their files' names, which can carry a
        // sample's, in the gutter and also in the Tracks panel, the status
        // line and the log, where only matching the text can find them.
        for track in variantTracks.values { names += Redaction.names(ofSource: track.path) + [track.name] }
        for track in featureTracks.values { names += Redaction.names(ofSource: track.table.path) + [track.name] }
        names += stagedTable.map { Redaction.names(ofSource: $0.path) } ?? []
        // Read names, whatever shape their instrument gives them.
        names += [selectedRead?.name, trace?.name, tarsRead].compactMap { $0 } + selectedNames.map(\.name)
        names += fusions.compactMap(\.readId)
        return names
    }
}

/// Carries a captured picture to the work that covers and saves it. It is
/// only ever read there.
private struct UncheckedImage: @unchecked Sendable {
    let image: CGImage
}
