#!/usr/bin/env swift
import AppKit
import CoreGraphics

// REX app icon: the wordmark, with the X drawn as a double helix. The two
// strands cross where the X crosses, and the rungs between them carry the same
// four colours the app draws nucleotides in.

let sizes = [16, 32, 64, 128, 256, 512, 1024]
let outputDirectory = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.iconset"
/// Optional word stamped in the bottom right corner, such as PROD, so a second
/// build can be told apart from the first in the Dock and the app switcher.
let badge = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
try? FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)

func srgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255,
            blue: CGFloat(b) / 255, alpha: a)
}

/// The app's nucleotide palette, so the icon and the pileup agree.
let baseColours = [srgb(0, 190, 80), srgb(60, 130, 255), srgb(240, 170, 20), srgb(235, 60, 110)]
let strandColour = srgb(236, 242, 255)

/// The X, drawn as a length of double helix.
///
/// Flat strokes of equal width read as two ribbons crossing, not as a coil.
/// Depth is what sells it, so the helix is built from short segments, each
/// carrying its own depth, then painted back to front with the nearer segments
/// drawn thicker and brighter. The two strands sit a little under half a turn
/// apart, which is what gives real DNA its major and minor grooves.
func drawHelixX(in context: CGContext, frame: CGRect, scale: CGFloat,
                background: CGColor) {
    // A full turn, which crosses the strands twice and stacks two X shapes on
    // top of each other. Half a turn is a single X and reads as a plain letter;
    // more than one turn stops reading as a letter at all.
    let turns = 1.0
    let steps = 220
    let radius = frame.width / 2
    let centre = frame.midX
    let baseWidth = max(1.6, scale * 0.040)

    // Wide at the top, the middle and the bottom, with a crossing between each
    // pair, which stacks two X shapes. Crossings at the ends instead pinch the
    // glyph top and bottom and it reads as an 8.
    let phase = -Double.pi / 2
    // Opposite each other, so the X is symmetric top to bottom.
    let strandOffset = Double.pi

    func angle(_ fraction: Double, _ offset: Double) -> Double {
        fraction * turns * 2 * .pi + phase + offset
    }

    func point(_ fraction: Double, _ offset: Double) -> CGPoint {
        CGPoint(x: centre + radius * CGFloat(sin(angle(fraction, offset))),
                y: frame.minY + frame.height * CGFloat(fraction))
    }

    /// Minus one behind, plus one in front.
    func depth(_ fraction: Double, _ offset: Double) -> Double {
        cos(angle(fraction, offset))
    }

    /// One piece of the drawing, carrying the depth it should be painted at.
    struct Piece {
        let depth: Double
        let draw: (CGContext) -> Void
    }
    var pieces: [Piece] = []

    // Strand segments. Each is short enough that its own depth is meaningful.
    for offset in [0.0, strandOffset] {
        for step in 0..<steps {
            let a = Double(step) / Double(steps)
            let b = Double(step + 1) / Double(steps)
            let from = point(a, offset)
            let to = point(b, offset)
            let segmentDepth = (depth(a, offset) + depth(b, offset)) / 2

            // Nearer segments are thicker and brighter, which is the whole cue.
            let nearness = (segmentDepth + 1) / 2
            let width = baseWidth * CGFloat(0.80 + 0.20 * nearness)
            let shade = CGFloat(0.78 + 0.22 * nearness)

            pieces.append(Piece(depth: segmentDepth) { context in
                context.setStrokeColor(strandColour.copy(alpha: shade) ?? strandColour)
                context.setLineWidth(width)
                context.setLineCap(.round)
                context.move(to: from)
                context.addLine(to: to)
                context.strokePath()
            })
        }
    }

    // Base pairs, ten to the turn as in B-DNA, evenly spaced along the axis.
    //
    // Picking a few positions by hand was the mistake: in a real helix every
    // pair is drawn and they are evenly spaced, and what varies is their
    // apparent width as they rotate away from the viewer. That foreshortening
    // is the thing that reads as a coil. Only pairs too narrow to register at
    // all are skipped.
    let pairsPerTurn = 10.0
    let pairCount = Int((turns * pairsPerTurn).rounded())
    for index in 0...pairCount {
        let fraction = Double(index) / Double(pairCount)
        var left = point(fraction, 0)
        var right = point(fraction, strandOffset)
        if left.x > right.x { swap(&left, &right) }

        let inset = baseWidth * 0.55
        let span = right.x - left.x - inset * 2
        guard span > baseWidth * 0.35 else { continue }

        let rungDepth = (depth(fraction, 0) + depth(fraction, strandOffset)) / 2
        let nearness = (rungDepth + 1) / 2
        let colour = baseColours[index % baseColours.count]
            .copy(alpha: 0.80 + 0.20 * nearness) ?? baseColours[0]
        let width = max(1, scale * 0.0095)
        let from = CGPoint(x: left.x + inset, y: left.y)
        let to = CGPoint(x: right.x - inset, y: right.y)

        pieces.append(Piece(depth: rungDepth) { context in
            context.setStrokeColor(colour)
            context.setLineWidth(width)
            context.setLineCap(.butt)
            context.move(to: from)
            context.addLine(to: to)
            context.strokePath()
        })
    }

    // Back to front, so nearer pieces cover the ones behind them.
    for piece in pieces.sorted(by: { $0.depth < $1.depth }) {
        piece.draw(context)
    }
    _ = background
}

func draw(size: Int) -> CGImage? {
    let side = CGFloat(size)
    guard let context = CGContext(data: nil, width: size, height: size,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    let inset = side * 0.055
    let body = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let corner = body.width * 0.2237

    context.saveGState()
    context.addPath(CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner,
                           transform: nil))
    context.clip()

    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 colors: [srgb(38, 48, 92), srgb(14, 18, 38)] as CFArray,
                                 locations: [0, 1]) {
        context.drawLinearGradient(gradient,
                                   start: CGPoint(x: body.minX, y: body.maxY),
                                   end: CGPoint(x: body.maxX, y: body.minY),
                                   options: [])
    }

    // Below about 64 points the letters turn to mush, so the helix X carries
    // the icon on its own.
    let showsLetters = size >= 64

    if showsLetters {
        // R, E and the helix each get the same slot and the same gap, so the
        // wordmark is evenly tracked rather than kerned as a pair with a shape
        // hung off the end.
        let available = body.width * 0.78
        let probeFont = NSFont.systemFont(ofSize: 100, weight: .heavy)
        let glyphWidths = ["R", "E"].map {
            ($0 as NSString).size(withAttributes: [.font: probeFont]).width
        }
        let slotProbe = max(glyphWidths[0], glyphWidths[1])
        let trackingShare: CGFloat = 0.14

        // Three slots and two gaps, measured at the probe size then scaled to fit.
        let unitWidth = slotProbe * 3 + slotProbe * trackingShare * 2
        let scaleFactor = available / unitWidth

        let font = NSFont.systemFont(ofSize: 100 * scaleFactor, weight: .heavy)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(cgColor: strandColour)!,
        ]
        let slot = slotProbe * scaleFactor
        let tracking = slot * trackingShare
        let capHeight = font.capHeight

        let totalWidth = slot * 3 + tracking * 2
        let originX = body.midX - totalWidth / 2

        // draw(at:) takes the bounding box origin, so the cap sits a descender
        // above it. Everything is aligned to the cap, not to that origin.
        let probeHeight = ("R" as NSString).size(withAttributes: attributes).height
        let textOrigin = body.midY - probeHeight / 2
        let capBottom = textOrigin - font.descender

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, glyph) in ["R", "E"].enumerated() {
            let text = glyph as NSString
            let width = text.size(withAttributes: attributes).width
            // Centred in its own slot, so uneven glyph widths do not shift the
            // rhythm of the wordmark.
            let slotX = originX + CGFloat(index) * (slot + tracking)
            text.draw(at: NSPoint(x: slotX + (slot - width) / 2, y: textOrigin),
                      withAttributes: attributes)
        }
        NSGraphicsContext.current = previous

        // The helix takes the third slot, a little narrower than a letter so it
        // does not read as heavier than the other two.
        // B-DNA's pitch is about 1.7 times its diameter. Held loosely, because
        // the glyph also has to sit beside two letters.
        let helixWidth = min(slot * 0.94, (capHeight * 1.10) / 1.55)
        let helixX = originX + 2 * (slot + tracking) + (slot - helixWidth) / 2
        let overhang = capHeight * 0.05
        drawHelixX(in: context,
                   frame: CGRect(x: helixX, y: capBottom - overhang,
                                 width: helixWidth, height: capHeight + overhang * 2),
                   scale: side, background: srgb(24, 31, 62))
    } else {
        let span = body.width * 0.58
        drawHelixX(in: context,
                   frame: CGRect(x: body.midX - span / 2, y: body.midY - span / 2,
                                 width: span, height: span),
                   scale: side * 1.5, background: srgb(24, 31, 62))
    }

    context.restoreGState()

    context.addPath(CGPath(roundedRect: body.insetBy(dx: side * 0.006, dy: side * 0.006),
                           cornerWidth: corner, cornerHeight: corner, transform: nil))
    context.setStrokeColor(srgb(255, 255, 255, 0.18))
    context.setLineWidth(max(1, side * 0.005))
    context.strokePath()

    // Below 32 pixels a word is a smudge, so the smallest sizes go without.
    if !badge.isEmpty, size >= 32 {
        let font = NSFont.systemFont(ofSize: side * 0.15, weight: .heavy)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = side * 0.012
        shadow.shadowOffset = NSSize(width: 0, height: -side * 0.004)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(srgbRed: 1.0, green: 0.84, blue: 0.08, alpha: 1),
            .kern: side * 0.004,
            .shadow: shadow,
        ]
        let text = badge as NSString
        let measured = text.size(withAttributes: attributes)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        text.draw(at: NSPoint(x: body.maxX - measured.width - body.width * 0.07,
                              y: body.minY + body.height * 0.035),
                  withAttributes: attributes)
        NSGraphicsContext.current = previous
    }

    return context.makeImage()
}

for size in sizes {
    guard let image = draw(size: size) else { continue }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { continue }
    try? data.write(to: URL(fileURLWithPath: "\(outputDirectory)/icon_\(size)x\(size).png"))
    let half = size / 2
    if sizes.contains(half) {
        try? data.write(to: URL(fileURLWithPath: "\(outputDirectory)/icon_\(half)x\(half)@2x.png"))
    }
}
print("wrote \(outputDirectory)")
