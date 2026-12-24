import AppKit
import SwiftUI
import GBCore

/// Reads popped out of the pane, each in a window of its own, so several can
/// be looked at side by side while the pane moves on to the next click.
@MainActor
enum ReadWindows {
    /// Held until each window closes, since nothing else keeps them.
    private static var windows: [NSWindow] = []
    private static let closer = Closer()

    /// Lets a window go from the list as it closes.
    private final class Closer: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            windows.removeAll { $0 === notification.object as? NSWindow }
        }
    }

    static func open(_ read: ReadDetail, sourceName: String?, sourceId: UUID?, point: ReadPoint? = nil,
                     realignment: ReadRealignment, model: BrowserModel) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = read.name
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReadInspector(
            read: read, sourceName: sourceName, sourceId: sourceId,
            onClose: { [weak window] in window?.close() }, onPopOut: nil, point: point,
            realignment: realignment, model: model))
        // Each one a step down and across from the last, so none hides another.
        if let last = windows.last {
            window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 24, y: last.frame.maxY - 24))
        } else {
            window.center()
        }
        windows.append(window)
        window.delegate = closer
        window.makeKeyAndOrderFront(nil)
    }
}
