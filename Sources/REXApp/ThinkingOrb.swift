// Ported from thinking-orbs 0.3.2: https://github.com/Jakubantalik/thinking-orbs
//
// MIT License
//
// Copyright (c) 2026 Jakub Antalik
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import SwiftUI
import Perception

/// A dotted orb that moves while work is under way.
struct ThinkingOrb: View {
    enum OrbState {
        case working, searching, solving, connecting

        var speed: Double {
            switch self {
            case .working: 3.9
            case .searching: 2.665
            case .solving: 1.95
            case .connecting: 6.63
            }
        }

        var label: String {
            switch self {
            case .working: "Working…"
            case .searching: "Searching…"
            case .solving: "Solving…"
            case .connecting: "Connecting…"
            }
        }
    }

    @MainActor static var shown: Set<OrbState> = []

    let state: OrbState
    var size: CGFloat = 16

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            Canvas { context, canvasSize in
                let scale = min(canvasSize.width, canvasSize.height) / OrbFrame.designSize
                context.scaleBy(x: scale, y: scale)
                let elapsed = max(0, timeline.date.timeIntervalSince(OrbFrame.clockStart))
                paint(OrbFrame(state, at: reduceMotion ? 0.6 : elapsed * state.speed), in: &context)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(state.label)
        .onAppear { Self.shown.insert(state) }
    }

    private func paint(_ frame: OrbFrame, in context: inout GraphicsContext) {
        let dark = colorScheme == .dark
        func ink(_ white: Double, _ alpha: Double) -> Color {
            let level = min(1, max(0, white))
            return Color(white: dark ? 1 - level : level, opacity: alpha)
        }
        for line in frame.lines {
            context.stroke(Path { path in
                path.move(to: line.start)
                path.addLine(to: line.end)
            }, with: .color(ink(line.white, line.alpha)), lineWidth: line.width)
        }
        for dot in frame.dots {
            context.fill(Path(ellipseIn: CGRect(x: dot.x - dot.radius, y: dot.y - dot.radius,
                                                width: dot.radius * 2, height: dot.radius * 2)),
                         with: .color(ink(dot.white, dot.alpha)))
        }
    }
}

struct OrbDot {
    var x: Double
    var y: Double
    var z: Double
    var radius: Double
    var white: Double
    var alpha: Double = 1
}

struct OrbLine {
    let start: CGPoint
    let end: CGPoint
    let white: Double
    let alpha: Double
    let width: Double
}

private struct OrbMove {
    let axis: Int
    let low: Double
    let high: Double
    let angle: Double
}

private struct Projection {
    let cosYaw: Double
    let sinYaw: Double
    let cosTilt: Double
    let sinTilt: Double
    let centre: Double
    let scale: Double

    init(yaw: Double, tilt: Double, centre: Double, scale: Double) {
        cosYaw = cos(yaw)
        sinYaw = sin(yaw)
        cosTilt = cos(tilt)
        sinTilt = sin(tilt)
        self.centre = centre
        self.scale = scale
    }

    func project(_ x: Double, _ y: Double, _ z: Double) -> (x: Double, y: Double, z: Double) {
        let turnedX = x * cosYaw + z * sinYaw
        let turnedZ = -x * sinYaw + z * cosYaw
        let tiltedY = y * cosTilt - turnedZ * sinTilt
        return (centre + turnedX * scale, centre - tiltedY * scale, y * sinTilt + turnedZ * cosTilt)
    }
}

struct OrbFrame {
    static let designSize = 20.0
    static let clockStart = Date()

    private static let centre = designSize / 2
    private static let dotScale = pow(designSize / 300, 0.6)
    private static let minimumRadius = 0.3

    private static let orbitCount = scaledCount(12, by: 0.238)
    private static let orbitGhosts = scaledCount(40, by: 0.238)
    private static let orbitParticles = 3

    private static let globePoints = sphere(rings: scaledPair(17, by: 0.105), density: scaledPair(44, by: 0.105))

    private static let rubikPoints = sphere(rings: scaledPair(15, by: 0.088), density: scaledPair(40, by: 0.088))
    private static let rubikMoves: [OrbMove] = (0..<14).map { index -> OrbMove in
        let move = Double(index)
        let low = -1 + 0.5 * min(3, floor(hash(move, 5.9) * 4))
        return OrbMove(axis: Int(min(2, floor(hash(move, 2.3) * 3))), low: low, high: low + 0.5,
                       angle: (hash(move, 7.7) < 0.5 ? 1 : -1) * .pi / 2)
    }

    private static let webNodes = scaledCount(30, by: 0.25)
    private static let webSignals = scaledCount(5, by: 0.25)

    let dots: [OrbDot]
    let lines: [OrbLine]

    init(dots: [OrbDot], lines: [OrbLine] = []) {
        self.dots = dots.filter { $0.alpha >= 0.02 }
            .map { dot in
                var dot = dot
                dot.radius = max(Self.minimumRadius, dot.radius)
                return dot
            }
            .sorted { $0.z < $1.z }
        self.lines = lines.filter { $0.alpha >= 0.02 }
    }

    init(_ state: ThinkingOrb.OrbState, at time: Double) {
        switch state {
        case .working: self = Self.orbits(time)
        case .searching: self = Self.globe(time)
        case .solving: self = Self.rubik(time)
        case .connecting: self = Self.web(time)
        }
    }

    private static func orbits(_ time: Double) -> OrbFrame {
        let view = Projection(yaw: time * 0.12, tilt: 0.3, centre: centre, scale: 1)
        let radius = designSize / 2 * 0.82
        var dots: [OrbDot] = []
        for orbit in 0..<orbitCount {
            let sizeHash = hash(Double(orbit), 1.7)
            let tiltHash = hash(Double(orbit), 5.2)
            let speedHash = hash(Double(orbit), 8.9)
            let orbitRadius = radius * (0.45 + 0.52 * sizeHash)
            let azimuth = sizeHash * 2 * .pi
            let polar = acos(2 * tiltHash - 1)
            let normal = (x: sin(polar) * cos(azimuth), y: cos(polar), z: sin(polar) * sin(azimuth))
            let flat = max(1e-6, (normal.x * normal.x + normal.y * normal.y).squareRoot())
            let planeX = (x: -normal.y / flat, y: normal.x / flat, z: 0.0)
            let planeY = (x: normal.y * planeX.z - normal.z * planeX.y,
                          y: normal.z * planeX.x - normal.x * planeX.z,
                          z: normal.x * planeX.y - normal.y * planeX.x)
            let speed = (0.25 + 0.55 * speedHash) * (speedHash > 0.5 ? 1 : -1)
            func place(_ angle: Double) -> (x: Double, y: Double, z: Double) {
                view.project((planeX.x * cos(angle) + planeY.x * sin(angle)) * orbitRadius,
                             (planeX.y * cos(angle) + planeY.y * sin(angle)) * orbitRadius,
                             (planeX.z * cos(angle) + planeY.z * sin(angle)) * orbitRadius)
            }
            for ghost in 0..<orbitGhosts {
                let position = place(Double(ghost) / Double(orbitGhosts) * 2 * .pi)
                let depth = (position.z / orbitRadius + 1) / 2
                dots.append(OrbDot(x: position.x, y: position.y, z: position.z, radius: 0.9 * 2.4 * dotScale,
                                   white: 0.72, alpha: 0.5 * (0.4 + 0.6 * depth)))
            }
            for particle in 0..<orbitParticles {
                let position = place(time * speed + Double(particle) / Double(orbitParticles) * 2 * .pi + tiltHash * 6)
                let depth = (position.z / orbitRadius + 1) / 2
                dots.append(OrbDot(x: position.x, y: position.y, z: position.z,
                                   radius: (1.2 + 1.6 * depth) * 2.4 * dotScale, white: 0.3 - 0.22 * depth))
            }
        }
        return OrbFrame(dots: dots)
    }

    private static func globe(_ time: Double) -> OrbFrame {
        let spin = 0.5
        let view = Projection(yaw: time * spin, tilt: 0.4 + 0.06 * sin(time * 0.35), centre: centre,
                              scale: designSize / 2 * 0.82)
        let scan = time * (spin + (1.7 - spin) * 4.335)
        let dots = globePoints.map { point -> OrbDot in
            let position = view.project(point.x, point.y, point.z)
            let depth = (position.z + 1) / 2
            let offset = angleBetween(point.longitude + time * spin, scan)
            let boost = exp(-(offset * offset) / 0.18) * max(0, position.z)
            return OrbDot(x: position.x, y: position.y, z: position.z,
                          radius: ((0.6 + 1.7 * depth) * 1.75 + boost) * dotScale,
                          white: 0.62 - 0.54 * depth, alpha: 0.45 + 0.55 * min(1, boost))
        }
        return OrbFrame(dots: dots)
    }

    private static func rubik(_ time: Double) -> OrbFrame {
        let view = Projection(yaw: time * 0.55, tilt: 0.35 + 0.1 * sin(time * 0.9), centre: centre,
                              scale: designSize / 2 * 0.82)
        let cycle = solveCycle(time, moves: rubikMoves.count, turn: 0.42, rest: 1.2)
        let dots = rubikPoints.map { point -> OrbDot in
            let moved = applyMoves(to: (point.x, point.y, point.z), cycle)
            let position = view.project(moved.x, moved.y, moved.z)
            let depth = (position.z + 1) / 2
            return OrbDot(x: position.x, y: position.y, z: position.z,
                          radius: ((0.6 + 1.7 * depth) * 1.9 + (moved.turning ? 0.3 * 1.9 : 0)) * dotScale,
                          white: 0.62 - 0.54 * depth - (moved.turning ? 0.14 : 0))
        }
        return OrbFrame(dots: dots)
    }

    private static func web(_ time: Double) -> OrbFrame {
        let view = Projection(yaw: time * 0.12, tilt: 0.32, centre: centre, scale: designSize / 2 * 0.8)
        let nodeRadius = 1.4 * 1.52
        let nodeDepthRadius = 1.8 * 1.52
        let reach = 0.72
        let nodes = (0..<webNodes).map { node -> (x: Double, y: Double, z: Double) in
            let home = fibonacciDirection(node, of: webNodes)
            let index = Double(node)
            return unit(home.x + 0.3 * (valueNoise(index * 0.31 + 9, time * 0.24) - 0.5) * 2,
                        home.y + 0.3 * (valueNoise(index * 0.53 + 27, time * 0.21) - 0.5) * 2,
                        home.z + 0.3 * (valueNoise(index * 0.77 + 55, time * 0.27) - 0.5) * 2)
        }
        var lines: [OrbLine] = []
        for first in 0..<webNodes {
            for second in (first + 1)..<webNodes {
                let distance = ((nodes[first].x - nodes[second].x) * (nodes[first].x - nodes[second].x)
                    + (nodes[first].y - nodes[second].y) * (nodes[first].y - nodes[second].y)
                    + (nodes[first].z - nodes[second].z) * (nodes[first].z - nodes[second].z)).squareRoot()
                guard distance < reach else { continue }
                let start = view.project(nodes[first].x, nodes[first].y, nodes[first].z)
                let end = view.project(nodes[second].x, nodes[second].y, nodes[second].z)
                let depth = ((start.z + end.z) / 2 + 1) / 2
                lines.append(OrbLine(start: CGPoint(x: start.x, y: start.y), end: CGPoint(x: end.x, y: end.y),
                                     white: 0.42, alpha: (1 - distance / reach) * (0.3 + 0.55 * depth),
                                     width: max(0.6, 0.8 * dotScale)))
            }
        }
        var dots: [OrbDot] = []
        for (node, position) in nodes.enumerated() {
            let projected = view.project(position.x, position.y, position.z)
            let depth = (projected.z + 1) / 2
            let pulse = 1 + 0.25 * sin(time * 1.4 + Double(node) * 2.7)
            dots.append(OrbDot(x: projected.x, y: projected.y, z: projected.z,
                               radius: (nodeRadius + nodeDepthRadius * depth) * pulse * dotScale,
                               white: 0.55 - 0.45 * depth))
        }
        for signal in 0..<webSignals {
            let travel = time * 0.55 + Double(signal) * 7.31
            let leg = floor(travel)
            let from = min(webNodes - 1, Int(hash(leg, Double(signal) * 3.1 + 1.7) * Double(webNodes)))
            let to = min(webNodes - 1, Int(hash(leg, Double(signal) * 5.7 + 4.2) * Double(webNodes)))
            guard from != to else { continue }
            let fraction = travel - leg
            let position = unit(nodes[from].x + (nodes[to].x - nodes[from].x) * fraction,
                                nodes[from].y + (nodes[to].y - nodes[from].y) * fraction,
                                nodes[from].z + (nodes[to].z - nodes[from].z) * fraction)
            let projected = view.project(position.x, position.y, position.z)
            let depth = (projected.z + 1) / 2
            dots.append(OrbDot(x: projected.x, y: projected.y, z: projected.z,
                               radius: (nodeRadius * 1.5 + nodeDepthRadius * depth) * dotScale,
                               white: 0.05, alpha: 0.5 + 0.5 * depth))
        }
        return OrbFrame(dots: dots, lines: lines)
    }

    private static func solveCycle(_ time: Double, moves: Int, turn: Double,
                                   rest: Double) -> (amounts: [Double], active: Int) {
        let turning = 2 * Double(moves) * turn
        let within = time.truncatingRemainder(dividingBy: turning + rest)
        var amounts = [Double](repeating: 0, count: moves)
        guard within < turning else { return (amounts, -1) }
        let slot = min(2 * moves - 1, Int(within / turn))
        let eased = 1 - pow(1 - min(1, (within - Double(slot) * turn) / turn / 0.7), 3)
        if slot < moves {
            for move in 0..<slot { amounts[move] = 1 }
            amounts[slot] = eased
            return (amounts, slot)
        }
        let undo = 2 * moves - 1 - slot
        for move in 0..<undo { amounts[move] = 1 }
        amounts[undo] = 1 - eased
        return (amounts, undo)
    }

    private static func applyMoves(to point: (x: Double, y: Double, z: Double),
                                   _ cycle: (amounts: [Double], active: Int))
        -> (x: Double, y: Double, z: Double, turning: Bool) {
        var (x, y, z) = point
        var turning = false
        for (index, move) in rubikMoves.enumerated() where cycle.amounts[index] > 0 {
            let coordinate = move.axis == 0 ? x : move.axis == 1 ? y : z
            guard coordinate >= move.low && coordinate < move.high else { continue }
            if index == cycle.active { turning = true }
            let angle = move.angle * cycle.amounts[index]
            let cosine = cos(angle)
            let sine = sin(angle)
            switch move.axis {
            case 0: (y, z) = (y * cosine - z * sine, y * sine + z * cosine)
            case 1: (x, z) = (x * cosine + z * sine, -x * sine + z * cosine)
            default: (x, y) = (x * cosine - y * sine, x * sine + y * cosine)
            }
        }
        return (x, y, z, turning)
    }

    private static func sphere(rings: Int, density: Int) -> [(longitude: Double, x: Double, y: Double, z: Double)] {
        var points: [(longitude: Double, x: Double, y: Double, z: Double)] = []
        for ring in 0...rings {
            let latitude = -Double.pi / 2 + Double(ring) / Double(rings) * .pi
            let around = max(1, Int((abs(cos(latitude)) * Double(density)).rounded()))
            for step in 0..<around {
                let longitude = Double(step) / Double(around) * 2 * .pi
                points.append((longitude, cos(latitude) * cos(longitude), sin(latitude), cos(latitude) * sin(longitude)))
            }
        }
        return points
    }

    private static func scaledPair(_ base: Double, by factor: Double) -> Int {
        max(2, Int((base * factor.squareRoot()).rounded()))
    }

    private static func scaledCount(_ base: Double, by factor: Double) -> Int {
        max(1, Int((base * factor).rounded()))
    }

    private static func hash(_ a: Double, _ b: Double) -> Double {
        let value = sin(a * 12.9898 + b * 78.233) * 43758.5453
        return value - floor(value)
    }

    private static func valueNoise(_ x: Double, _ y: Double) -> Double {
        let left = floor(x)
        let bottom = floor(y)
        let acrossX = (x - left) * (x - left) * (3 - 2 * (x - left))
        let acrossY = (y - bottom) * (y - bottom) * (3 - 2 * (y - bottom))
        let bottomLeft = hash(left, bottom)
        let bottomRight = hash(left + 1, bottom)
        let topLeft = hash(left, bottom + 1)
        let topRight = hash(left + 1, bottom + 1)
        return bottomLeft + (bottomRight - bottomLeft) * acrossX + (topLeft - bottomLeft) * acrossY
            + (bottomLeft - bottomRight - topLeft + topRight) * acrossX * acrossY
    }

    private static func fibonacciDirection(_ index: Int, of count: Int) -> (x: Double, y: Double, z: Double) {
        let y = 1 - 2 * (Double(index) + 0.5) / Double(count)
        let radius = (1 - y * y).squareRoot()
        let angle = Double(index) * .pi * (3 - 5.0.squareRoot())
        return (radius * cos(angle), y, radius * sin(angle))
    }

    private static func angleBetween(_ a: Double, _ b: Double) -> Double {
        atan2(sin(a - b), cos(a - b))
    }

    private static func unit(_ x: Double, _ y: Double, _ z: Double) -> (x: Double, y: Double, z: Double) {
        let length = max(1e-6, (x * x + y * y + z * z).squareRoot())
        return (x / length, y / length, z / length)
    }
}
