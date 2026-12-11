import AppKit
import QuartzCore
import SwiftUI
import Perception

/// Frames drawn a second, beside the health square: of the display's own
/// refreshes over the last second, those with the ruler or reads drawn anew
/// in them. A view that moves redraws its ruler, and a picture of reads that
/// lands redraws the reads, so between them every frame that shows something
/// new is counted. The display link that counts runs only while REX draws.
@MainActor @Perceptible
final class FrameRate {
    static let shared = FrameRate()

    /// Frames in the last second, or nil when none was drawn in it.
    private(set) var perSecond: Int?

    @PerceptionIgnored private var drawn = false
    @PerceptionIgnored private var frames: [CFTimeInterval] = []
    /// What counts the refreshes: the screen's display link from macOS 14,
    /// and on 13, which has none for a screen, a timer at its refresh rate.
    @PerceptionIgnored private var link: AnyObject?
    @PerceptionIgnored private var ticker: AnyObject?
    @PerceptionIgnored private var shownAt: CFTimeInterval = 0

    /// Said by a view as it draws. A picture of the window, for a screenshot
    /// or a tour's frame, is not drawn to the screen and is not counted.
    func drew() {
        guard NSGraphicsContext.current?.isDrawingToScreen == true else { return }
        drawn = true
        guard link == nil, let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        // Common modes, so a drag's tracking loop is counted too.
        if #available(macOS 14, *) {
            let ticker = self.ticker as? Ticker ?? Ticker { [weak self] link in self?.tick(at: link.timestamp) }
            self.ticker = ticker
            let link = screen.displayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            let timer = Timer(timeInterval: 1 / Double(max(screen.maximumFramesPerSecond, 60)), repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick(at: CACurrentMediaTime()) }
            }
            RunLoop.main.add(timer, forMode: .common)
            link = timer
        }
    }

    private func tick(at now: CFTimeInterval) {
        if drawn {
            frames.append(now)
            drawn = false
        }
        frames.removeAll { now - $0 > 1 }
        guard !frames.isEmpty else {
            if #available(macOS 14, *) { (link as? CADisplayLink)?.invalidate() }
            (link as? Timer)?.invalidate()
            link = nil
            perSecond = nil
            return
        }
        // Four times a second is enough to read, and spares the label a
        // redraw every frame.
        if now - shownAt >= 0.25 {
            shownAt = now
            if perSecond != frames.count { perSecond = frames.count }
        }
    }

    /// The display link's target, called back on the main run loop it was
    /// added to.
    @available(macOS 14, *)
    @MainActor
    private final class Ticker: NSObject {
        let action: (CADisplayLink) -> Void
        init(_ action: @escaping (CADisplayLink) -> Void) { self.action = action }
        @objc func tick(_ link: CADisplayLink) { action(link) }
    }
}

/// The frame rate beside the health square, a dash while nothing moves.
struct FrameRateLabel: View {
    private let rate = FrameRate.shared

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        Text(rate.perSecond.map { "\($0) fps" } ?? "– fps")
            .font(.ui(size: 10).monospacedDigit())
            .foregroundStyle(Theme.swiftUIDim)
            .frame(width: 44 * Theme.uiScale, alignment: .trailing)
            .help("Frames drawn over the last second while the view moves or reads land; a dash while nothing moves")
            .tourTarget("fps")
    }
}
