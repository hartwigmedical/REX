import AppKit

/// Shift pressed and let go twice in quick succession, with nothing else between, as IntelliJ has it.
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
