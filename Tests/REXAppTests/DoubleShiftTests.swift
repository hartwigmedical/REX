import AppKit
import Testing
@testable import REXApp

private func taps(_ steps: [(DoubleShift.Input, TimeInterval)], within interval: TimeInterval = 0.5) -> [Bool] {
    var doubleShift = DoubleShift()
    return steps.map { doubleShift.take($0.0, at: $0.1, within: interval) }
}

@MainActor
private func flagsChanged(keyCode: UInt16, held: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: held, timestamp: 0, windowNumber: 0,
                     context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                     keyCode: keyCode)!
}

@Test func opensOnTheSecondOfTwoQuickTaps() {
    #expect(taps([(.shiftDown, 0), (.shiftUp, 0.08), (.shiftDown, 0.2), (.shiftUp, 0.28)])
            == [false, false, false, true])
}

@Test func tapsFurtherApartThanTheDoubleClickSpeedDoNotOpen() {
    let slow: [(DoubleShift.Input, TimeInterval)] = [(.shiftDown, 0), (.shiftUp, 0.08), (.shiftDown, 0.9),
                                                     (.shiftUp, 1.0)]
    #expect(!taps(slow).contains(true))
    #expect(taps(slow, within: 1.2).last == true)
}

@Test func aKeyOrClickBetweenTheTapsStopsIt() {
    #expect(!taps([(.shiftDown, 0), (.shiftUp, 0.08), (.other, 0.15), (.shiftDown, 0.2), (.shiftUp, 0.28)])
        .contains(true))
}

@Test func aKeyTypedWithShiftHeldIsNotATap() {
    #expect(!taps([(.shiftDown, 0), (.other, 0.05), (.shiftUp, 0.1), (.shiftDown, 0.2), (.shiftUp, 0.28)])
        .contains(true))
}

@Test func aReleaseWithNoPressSeenIsNotATap() {
    #expect(!taps([(.shiftUp, 0), (.shiftDown, 0.1), (.shiftUp, 0.2)]).contains(true))
}

@Test func eachPairOfQuickTapsOpensOnce() {
    let tap: (TimeInterval) -> [(DoubleShift.Input, TimeInterval)] = { [(.shiftDown, $0), (.shiftUp, $0 + 0.05)] }
    #expect(taps(tap(0) + tap(0.1) + tap(0.2)).filter { $0 }.count == 1)
    #expect(taps(tap(0) + tap(0.1) + tap(0.2) + tap(0.3)).filter { $0 }.count == 2)
}

@MainActor @Test func eitherShiftKeyTapsWhateverCapsLockSays() {
    #expect(DoubleShift.input(for: flagsChanged(keyCode: 56, held: .shift)) == .shiftDown)
    #expect(DoubleShift.input(for: flagsChanged(keyCode: 60, held: .shift)) == .shiftDown)
    #expect(DoubleShift.input(for: flagsChanged(keyCode: 56, held: [.shift, .capsLock])) == .shiftDown)
    #expect(DoubleShift.input(for: flagsChanged(keyCode: 56, held: [])) == .shiftUp)
    #expect(DoubleShift.input(for: flagsChanged(keyCode: 56, held: .capsLock)) == .shiftUp)
}

@MainActor @Test func shiftWithAnotherModifierOrAnyOtherKeyIsNotATap() {
    #expect(DoubleShift.input(for: flagsChanged(keyCode: 56, held: [.shift, .command])) == .other)
    #expect(DoubleShift.input(for: flagsChanged(keyCode: 55, held: .command)) == .other)
    let letter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0,
                                  context: nil, characters: "A", charactersIgnoringModifiers: "a", isARepeat: false,
                                  keyCode: 0)!
    #expect(DoubleShift.input(for: letter) == .other)
}
