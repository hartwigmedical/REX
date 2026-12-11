import AppKit
import SwiftUI

// What REX uses from macOS 14 on, given to macOS 13 as well. On 14 and later
// each is Apple's own.

extension View {
    /// `onChange(of:initial:_:)` on macOS 13 too, whose own handed over the
    /// new value alone: there the one before is kept in the view.
    func onChangeOf<Value: Equatable>(_ value: Value, initial: Bool = false,
                                      _ action: @escaping (_ old: Value, _ new: Value) -> Void) -> some View {
        modifier(ChangeOf(value: value, initial: initial, action: action))
    }

    func onChangeOf<Value: Equatable>(_ value: Value, initial: Bool = false,
                                      _ action: @escaping () -> Void) -> some View {
        modifier(ChangeOf(value: value, initial: initial) { _, _ in action() })
    }
}

private struct ChangeOf<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.onChange(of: value, initial: initial, action)
        } else {
            content.modifier(ChangeOnThirteen(value: value, initial: initial, action: action))
        }
    }
}

private struct ChangeOnThirteen<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var last: Value?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if initial { action(value, value) }
                last = value
            }
            .onChange(of: value) { new in
                action(last ?? new, new)
                last = new
            }
    }
}

extension View {
    /// ↑ and ↓ for a box's list of suggestions, each saying whether it was
    /// used: `onKeyPress` from macOS 14, and on 13, whose text fields keep
    /// those keys to move their cursor, a watch on the window's keys, on only
    /// while `active`. Escape is PanelKeys', which leaves the box, the list
    /// closing with it.
    func listKeys(active: Bool, up: @escaping () -> Bool, down: @escaping () -> Bool) -> some View {
        modifier(ListKeys(active: active, up: up, down: down))
    }
}

private struct ListKeys: ViewModifier {
    let active: Bool
    let up: () -> Bool
    let down: () -> Bool

    /// The latest of the two, which a watch set up earlier calls: the list
    /// it moves through changes as the box is typed in.
    @MainActor private final class Handlers {
        var up: () -> Bool = { false }
        var down: () -> Bool = { false }
        var monitor: Any?
    }
    @State private var handlers = Handlers()

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content
                .onKeyPress(.downArrow) { down() ? .handled : .ignored }
                .onKeyPress(.upArrow) { up() ? .handled : .ignored }
        } else {
            let handlers = handlers
            let _ = (handlers.up = up, handlers.down = down)
            content
                .onChangeOf(active, initial: true) { _, on in
                    if on, handlers.monitor == nil {
                        handlers.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                            let key = event.keyCode
                            let used = MainActor.assumeIsolated { () -> Bool in
                                switch key {
                                case 125: handlers.down()
                                case 126: handlers.up()
                                default: false
                                }
                            }
                            return used ? nil : event
                        }
                    } else if !on, let monitor = handlers.monitor {
                        NSEvent.removeMonitor(monitor)
                        handlers.monitor = nil
                    }
                }
                .onDisappear {
                    if let monitor = handlers.monitor { NSEvent.removeMonitor(monitor) }
                    handlers.monitor = nil
                }
        }
    }
}
