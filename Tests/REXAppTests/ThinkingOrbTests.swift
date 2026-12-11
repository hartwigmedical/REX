import Foundation
import Testing
@testable import REXApp

private let states: [ThinkingOrb.OrbState] = [.working, .searching, .solving, .connecting]

private let upstream: [(state: ThinkingOrb.OrbState, time: Double, dots: Int, checksum: Double)] = [
    (.working, 0.6, 39, 39681.60119993), (.working, 5.3, 39, 38401.76651094),
    (.working, 123.456, 39, 39051.82257648), (.working, 1000.25, 39, 38433.84229889),
    (.searching, 0.6, 54, 60820.72775021), (.searching, 5.3, 54, 60465.78140746),
    (.searching, 123.456, 54, 61221.55308120), (.searching, 1000.25, 54, 60444.05714885),
    (.solving, 0.6, 30, 21260.42550065), (.solving, 5.3, 30, 23013.62615624),
    (.solving, 123.456, 30, 22285.83734632), (.solving, 1000.25, 30, 21355.11316208),
    (.connecting, 0.6, 9, 2191.29858409), (.connecting, 5.3, 9, 2170.39728367),
    (.connecting, 123.456, 9, 2045.52771727), (.connecting, 1000.25, 9, 2209.95400665),
]

private func checksum(_ frame: OrbFrame) -> Double {
    let dots = frame.dots.enumerated().map { index, dot in
        Double(index + 1) * (dot.x + 2 * dot.y + 3 * dot.z + 5 * dot.radius + 7 * dot.white + 11 * dot.alpha)
    }
    let lines = frame.lines.enumerated().map { index, line in
        Double(index + 1) * (Double(line.start.x) + 2 * Double(line.start.y) + 3 * Double(line.end.x)
                             + 5 * Double(line.end.y) + 7 * line.white + 11 * line.alpha + 13 * line.width)
    }
    return (dots + lines).reduce(0, +)
}

@Test func drawsWhatThinkingOrbsDraws() {
    for frame in upstream {
        let drawn = OrbFrame(frame.state, at: frame.time)
        #expect(drawn.dots.count == frame.dots, "\(frame.state) at \(frame.time)")
        #expect(abs(checksum(drawn) - frame.checksum) < 1e-6, "\(frame.state) at \(frame.time)")
    }
}

@Test func staysInsideItsSquareHoweverLongREXStaysOpen() {
    let day = 86_400.0
    let square = 0...OrbFrame.designSize
    var outside: [String] = []
    for state in states {
        for elapsed in Array(stride(from: 0.0, to: 300, by: 0.37)) + [day, 7 * day, 30 * day, 365 * day] {
            let frame = OrbFrame(state, at: elapsed * state.speed)
            let inside = !frame.dots.isEmpty
                && frame.dots.allSatisfy { square.contains($0.x - $0.radius) && square.contains($0.x + $0.radius)
                                           && square.contains($0.y - $0.radius) && square.contains($0.y + $0.radius) }
                && frame.lines.allSatisfy { [$0.start.x, $0.start.y, $0.end.x, $0.end.y].allSatisfy { square.contains($0) } }
            if !inside {
                outside.append("\(state) after \(elapsed) s")
            }
        }
    }
    #expect(outside.isEmpty)
}

@Test func movesFromOneFrameToTheNext() {
    for state in states {
        #expect(checksum(OrbFrame(state, at: 3 * state.speed)) != checksum(OrbFrame(state, at: (3 + 1.0 / 30) * state.speed)),
                "\(state)")
    }
}
