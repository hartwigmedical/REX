import AppKit
import SwiftUI
import Testing
@testable import REXApp

@Suite(.serialized) @MainActor
struct ScreenshotTests {
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    @Test func screenshotMasksUseOnlyTheCapturedViewAndItsCurrentLayout() {
        let first = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let second = NSView(frame: first.frame)
        let marker = ScreenshotRedactionView(frame: CGRect(x: 30, y: 15, width: 40, height: 12))
        first.addSubview(marker)
        let size = CGSize(width: 400, height: 200)
        #expect(Screenshot.redactionRects(in: first, area: first.bounds, imageSize: size)
                == [CGRect(x: 60, y: 30, width: 80, height: 24)])
        #expect(Screenshot.redactionRects(in: second, area: second.bounds, imageSize: size).isEmpty)
        marker.frame.origin = CGPoint(x: 70, y: 50)
        #expect(Screenshot.redactionRects(in: first, area: first.bounds, imageSize: size)
                == [CGRect(x: 140, y: 100, width: 80, height: 24)])
        marker.isHidden = true
        #expect(Screenshot.redactionRects(in: first, area: first.bounds, imageSize: size).isEmpty)
    }

    @Test func masksAccountForFlippedViewsCroppingAndScrollPosition() {
        let root = FlippedView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let scroll = NSScrollView(frame: root.bounds)
        let document = FlippedView(frame: CGRect(x: 0, y: 0, width: 200, height: 400))
        root.addSubview(scroll)
        scroll.documentView = document
        let marker = ScreenshotRedactionView(frame: CGRect(x: 20, y: 150, width: 50, height: 20))
        document.addSubview(marker)
        #expect(Screenshot.redactionRects(in: root, area: root.bounds, imageSize: root.bounds.size).isEmpty)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 140))
        let masks = Screenshot.redactionRects(in: root, area: root.bounds, imageSize: root.bounds.size)
        #expect(masks == [CGRect(x: 20, y: 70, width: 50, height: 20)])
        let cropped = CGRect(x: 30, y: 15, width: 100, height: 50)
        #expect(Screenshot.redactionRects(in: root, area: cropped, imageSize: cropped.size)
                == [CGRect(x: 0, y: 35, width: 40, height: 15)])
    }

    @Test func logScreenshotsCoverUnknownNamesWithoutOcrMatching() async throws {
        _ = NSApplication.shared
        for expanded in [false, true] {
            let log = EventLog()
            // Short, arbitrary identifiers, and a closed source not present in
            // the current model: OCR and known-name patterns cannot protect these.
            log.info("open", "sample xy, read r7, /custom/archive/old-sample.bam")
            log.isOpen = expanded
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 240),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: LogDrawer(log: log))
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let shot = try #require(Screenshot.capture(window))
            #expect(shot.names.count >= (expanded ? 2 : 1))
            let (image, _) = try Screenshot.redacted(shot.image, names: [], drawn: shot.names)
            let rep = NSBitmapImageRep(cgImage: image)
            for mask in shot.names {
                // Bitmap rows start at the top; screenshot masks start at the bottom.
                let x = Int(mask.midX), y = image.height - 1 - Int(mask.midY)
                let pixel = try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                #expect(pixel.redComponent == 0 && pixel.greenComponent == 0 && pixel.blueComponent == 0)
            }
        }
    }
}
