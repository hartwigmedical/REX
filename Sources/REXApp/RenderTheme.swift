import AppKit
import SwiftUI
import os
import GBCore

/// The fonts for what REX draws itself, each made once and kept. Asked for on
/// every draw, AppKit now and then handed one back nil, though it says it never
/// does, and Core Text, given the nil to measure with, threw "attempt to insert
/// nil object" and REX crashed: on clicking a fusion, as its markers were
/// labelled. A font that comes back nil is asked for again, then stood in for.
///
/// Each is made Interface size times as large, `Theme.uiScale`, but for text
/// `fitted` to a base or a row, which follows the read height instead.
enum Fonts {
    private static let made = OSAllocatedUnfairLock(uncheckedState: [String: NSFont]())

    static func monospaced(_ size: CGFloat, _ weight: NSFont.Weight = .regular, fitted: Bool = false) -> NSFont {
        let size = fitted ? size : size * Theme.uiScale
        return font("monospaced \(size) \(weight.rawValue)", size) { NSFont.monospacedSystemFont(ofSize: size, weight: weight) }
    }

    static func monospacedDigits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let size = size * Theme.uiScale
        return font("digits \(size) \(weight.rawValue)", size) { NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) }
    }

    static func system(_ size: CGFloat, _ weight: NSFont.Weight = .regular, fitted: Bool = false) -> NSFont {
        let size = fitted ? size : size * Theme.uiScale
        return font("system \(size) \(weight.rawValue)", size) { NSFont.systemFont(ofSize: size, weight: weight) }
    }

    private static func font(_ key: String, _ size: CGFloat, _ make: () -> NSFont) -> NSFont {
        if let kept = made.withLockUnchecked({ $0[key] }) { return kept }
        // Read as handed back, nil or not, whatever its type says.
        func asked() -> NSFont? { unsafeBitCast(make(), to: NSFont?.self) }
        let font = asked() ?? asked() ?? NSFont.userFixedPitchFont(ofSize: size)
            ?? NSFont(name: "Helvetica", size: size)!
        made.withLockUnchecked { $0[key] = font }
        return font
    }
}

enum ThemeMode: String, CaseIterable, Sendable {
    case light, dark, matrix

    var colorScheme: ColorScheme { self == .light ? .light : .dark }

    var symbol: String {
        switch self {
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        case .matrix: "terminal.fill"
        }
    }

    var title: String {
        switch self {
        case .light: "Light"
        case .dark: "Dark"
        case .matrix: "Matrix"
        }
    }

    var next: ThemeMode {
        switch self {
        case .light: .dark
        case .dark: .matrix
        case .matrix: .light
        }
    }
}

/// Three palettes.
///
/// Light and dark follow IGV, so a pileup reads the way people expect. Matrix is
/// a green phosphor terminal: black ground, green rule, with the four bases kept
/// apart rather than all going green.
/// Plain colours and fonts, so the reads can be drawn on any thread. The mode
/// changes on the main thread, and a view drawn in the background in one mode
/// is drawn again in the next, so a render it lands in the middle of is
/// never shown.
enum Theme {
    nonisolated(unsafe) static var mode: ThemeMode = .light
    /// Interface size, from Settings: what panel text, track labels and the
    /// spaces that hold them are multiplied by.
    nonisolated(unsafe) static var uiScale: CGFloat = Preferences.load().interfaceSize.scale

    private static func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: Double = 1) -> NSColor {
        NSColor(srgbRed: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, alpha: a)
    }

    private static func pick(_ light: NSColor, _ dark: NSColor, _ matrix: NSColor) -> NSColor {
        switch mode {
        case .light: light
        case .dark: dark
        case .matrix: matrix
        }
    }

    // Chrome
    static var background: NSColor {
        pick(rgb(255, 255, 255), rgb(24, 26, 31), rgb(0, 8, 4))
    }
    static var panelBackground: NSColor {
        pick(rgb(244, 245, 247), rgb(32, 35, 41), rgb(3, 18, 10))
    }
    static var cardBackground: NSColor {
        pick(rgb(255, 255, 255), rgb(24, 26, 31), rgb(0, 14, 7))
    }
    static var gridLine: NSColor {
        pick(rgb(216, 220, 226), rgb(58, 63, 72), rgb(0, 68, 34))
    }
    static var text: NSColor {
        pick(rgb(27, 32, 40), rgb(222, 228, 238), rgb(0, 255, 102))
    }
    static var dimText: NSColor {
        pick(rgb(103, 113, 126), rgb(140, 150, 165), rgb(0, 150, 70))
    }

    // Alignments
    /// IGV `DEFAULT_ALIGNMENT_COLOR`.
    static var defaultRead: NSColor {
        pick(rgb(185, 185, 185), rgb(120, 126, 138), rgb(0, 92, 46))
    }
    /// IGV `negStrandColor`.
    static var reverseRead: NSColor {
        pick(rgb(150, 150, 230), rgb(118, 130, 205), rgb(0, 128, 72))
    }
    /// IGV `posStrandColor`.
    static var forwardRead: NSColor {
        pick(rgb(230, 150, 150), rgb(198, 128, 128), rgb(0, 176, 88))
    }
    static var coverage: NSColor {
        pick(rgb(175, 175, 175), rgb(110, 118, 130), rgb(0, 112, 56))
    }
    static var deletion: NSColor {
        pick(rgb(0, 0, 0), rgb(214, 220, 230), rgb(0, 255, 102))
    }
    /// IGV `skippedColor`, for N gaps in spliced reads.
    static var referenceSkip: NSColor {
        pick(rgb(150, 184, 200), rgb(118, 146, 162), rgb(0, 130, 100))
    }
    /// IGV `purple`, for insertions.
    static var insertion: NSColor {
        pick(rgb(118, 24, 220), rgb(168, 124, 248), rgb(140, 120, 255))
    }
    /// An Ultima read's indel marks, as IGV colours an indel's quality: blue
    /// at Q0 to red at Q40 and above.
    static var indelQualityLow: NSColor {
        pick(rgb(0, 0, 255), rgb(96, 128, 255), rgb(96, 128, 255))
    }
    static var indelQualityHigh: NSColor {
        pick(rgb(255, 0, 0), rgb(255, 96, 96), rgb(255, 96, 96))
    }
    static func indelQuality(_ quality: Int) -> NSColor {
        indelQualityLow.blended(withFraction: IndelQuality.fraction(quality), of: indelQualityHigh) ?? indelQualityLow
    }
    /// CIGAR colours picked under Display, More, by operation, M for M and
    /// =, H for H and P: kept as the preferences change.
    nonisolated(unsafe) static var cigarColours: [Character: NSColor] = [:]

    /// A CIGAR operation, wherever a CIGAR is written: the colour picked for
    /// it, or the theme's own.
    static func cigar(_ operation: Character, chosen: [Character: NSColor] = cigarColours) -> NSColor {
        chosen[operation == "=" ? "M" : operation == "P" ? "H" : operation] ?? defaultCigar(operation)
    }

    /// A CIGAR operation as the theme colours it: aligned green, a mismatch
    /// orange, an insertion purple as reads draw one, a deletion red, a skip
    /// blue, a soft clip pink, and a hard clip or padding grey.
    static func defaultCigar(_ operation: Character) -> NSColor {
        switch operation {
        case "M", "=": pick(rgb(24, 140, 64), rgb(96, 208, 128), rgb(0, 230, 110))
        case "X": pick(rgb(214, 110, 0), rgb(244, 164, 66), rgb(255, 170, 60))
        case "I": insertion
        case "D": pick(rgb(204, 40, 48), rgb(246, 104, 104), rgb(255, 90, 100))
        case "N": pick(rgb(40, 116, 170), rgb(110, 170, 225), rgb(0, 180, 220))
        case "S": pick(rgb(206, 30, 130), rgb(244, 120, 190), rgb(255, 120, 200))
        default: dimText
        }
    }
    /// A group of reads, by its place among its key's groups: for a junction,
    /// split one way, split the other, discordant, clipped elsewhere, across,
    /// and the rest, each far enough from the next to tell apart.
    static func group(_ index: Int) -> NSColor {
        let colours = [
            pick(rgb(220, 110, 20), rgb(246, 150, 70), rgb(255, 170, 60)),
            pick(rgb(120, 70, 200), rgb(170, 130, 245), rgb(170, 130, 255)),
            pick(rgb(200, 40, 60), rgb(240, 100, 110), rgb(255, 90, 100)),
            pick(rgb(40, 130, 170), rgb(90, 180, 220), rgb(60, 200, 230)),
            pick(rgb(40, 140, 80), rgb(90, 200, 130), rgb(0, 230, 120)),
            pick(rgb(130, 130, 130), rgb(150, 156, 168), rgb(110, 150, 120)),
        ]
        return colours[max(0, index) % colours.count]
    }

    /// A feature of a track made from a TSV.
    static var feature: NSColor {
        pick(rgb(92, 120, 150), rgb(140, 170, 205), rgb(0, 190, 120))
    }
    static var connector: NSColor {
        pick(rgb(200, 200, 200), rgb(76, 82, 92), rgb(0, 72, 40))
    }
    static var highlight: NSColor {
        pick(rgb(255, 200, 0), rgb(255, 214, 51), rgb(190, 255, 0))
    }
    static var guideLine: NSColor {
        pick(rgb(90, 100, 115), rgb(160, 170, 185), rgb(0, 255, 102))
    }
    /// The chromosome bar: a band as dark as its stain, from gneg's to the
    /// darkest G band's, the centromere, and the box around the view.
    static func band(_ darkness: Double) -> NSColor {
        let light = pick(rgb(252, 252, 253), rgb(200, 205, 214), rgb(0, 110, 55))
        let dark = pick(rgb(64, 66, 74), rgb(44, 47, 55), rgb(0, 26, 13))
        return light.blended(withFraction: min(1, max(0, darkness)), of: dark) ?? light
    }
    static var centromere: NSColor {
        pick(rgb(196, 70, 70), rgb(226, 104, 104), rgb(255, 90, 100))
    }
    static var viewBox: NSColor {
        pick(rgb(218, 28, 28), rgb(255, 84, 84), rgb(255, 80, 80))
    }
    /// A mode control that is on, such as an open split: a light tint, so
    /// it reads as on without the weight of the system accent.
    static var chipFill: NSColor {
        pick(rgb(224, 241, 234), rgb(34, 58, 50), rgb(0, 40, 20))
    }
    static var chipEdge: NSColor {
        pick(rgb(166, 208, 190), rgb(64, 106, 90), rgb(0, 120, 60))
    }
    static var chipText: NSColor {
        pick(rgb(31, 102, 76), rgb(160, 222, 196), rgb(0, 255, 102))
    }
    /// A position pinned by holding the pointer on the reads. Warm, so it
    /// stands apart from the grey cursor line and the blue of a selection.
    static var marker: NSColor {
        pick(rgb(232, 118, 46), rgb(255, 152, 92), rgb(255, 200, 0))
    }
    /// The chromosome chart: a green for the chromosomes, and a neutral for the
    /// bars that are not one, Other and Unmapped. Checked against the panel
    /// surface in each theme for contrast and for telling the two apart.
    static var chartBar: NSColor {
        pick(rgb(26, 148, 99), rgb(46, 166, 115), rgb(0, 220, 110))
    }
    static var chartMuted: NSColor {
        pick(rgb(79, 87, 101), rgb(107, 116, 130), rgb(0, 120, 60))
    }
    /// The health square: idle and quick, working, failed.
    static var healthy: NSColor {
        pick(rgb(52, 178, 92), rgb(70, 200, 110), rgb(0, 230, 90))
    }
    static var busy: NSColor {
        pick(rgb(240, 150, 30), rgb(250, 170, 60), rgb(255, 190, 40))
    }
    static var failing: NSColor {
        pick(rgb(220, 50, 50), rgb(240, 90, 90), rgb(255, 80, 70))
    }
    /// Text that says something is to be put right: an amber dark enough to
    /// read at panel sizes on light ground, where the system's orange was
    /// half as legible, and the busy amber on dark.
    static var warning: NSColor {
        pick(rgb(180, 96, 0), rgb(250, 170, 60), rgb(255, 190, 40))
    }
    static var selection: NSColor {
        pick(rgb(0, 122, 255), rgb(74, 158, 255), rgb(190, 255, 0))
    }
    /// Realignment verdicts, ordered from unremarkable to worth a look.
    static func verdict(_ verdict: BatchRealigner.Verdict) -> NSColor {
        switch verdict {
        case .nearby: pick(rgb(185, 185, 185), rgb(120, 126, 138), rgb(0, 92, 46))
        case .ambiguous: pick(rgb(150, 150, 150), rgb(140, 146, 158), rgb(0, 120, 70))
        case .sameContigFar: pick(rgb(230, 170, 40), rgb(238, 182, 66), rgb(240, 200, 40))
        case .sameContigVeryFar: pick(rgb(230, 110, 30), rgb(240, 140, 70), rgb(255, 170, 40))
        case .otherContig: pick(rgb(200, 30, 80), rgb(240, 90, 130), rgb(255, 90, 140))
        }
    }

    /// Genes in the Hartwig driver panel.
    static var driverGene: NSColor {
        pick(rgb(176, 48, 96), rgb(240, 110, 170), rgb(255, 120, 200))
    }

    // Pair orientation and insert size, IGV values in light.
    static var smallInsert: NSColor {
        pick(rgb(0, 0, 150), rgb(90, 120, 235), rgb(60, 200, 255))
    }
    static var largeInsert: NSColor {
        pick(rgb(200, 0, 0), rgb(232, 88, 88), rgb(255, 90, 60))
    }
    /// Colour by Consensus: a read made from both strands' copies, and one
    /// from a single strand's, muted so the bases' colours still stand out.
    static var duplex: NSColor {
        pick(rgb(96, 178, 160), rgb(92, 176, 158), rgb(0, 210, 150))
    }
    static var simplex: NSColor {
        pick(rgb(226, 178, 104), rgb(214, 168, 96), rgb(210, 200, 60))
    }
    static var orientationRL: NSColor {
        pick(rgb(0, 150, 0), rgb(70, 195, 70), rgb(150, 255, 60))
    }
    static var orientationRR: NSColor {
        pick(rgb(20, 50, 200), rgb(80, 118, 235), rgb(80, 180, 255))
    }
    static var orientationLL: NSColor {
        pick(rgb(0, 150, 150), rgb(50, 190, 190), rgb(0, 230, 200))
    }
    static var inversion: NSColor { orientationLL }

    static func chromosome(_ number: Int) -> NSColor {
        let colours: [(Int, Int, Int)] = [
            (80, 80, 255), (206, 61, 50), (116, 155, 88), (220, 200, 90), (70, 105, 131), (186, 99, 56),
            (93, 177, 221), (128, 34, 104), (90, 190, 90), (213, 149, 167), (146, 72, 34), (131, 123, 141),
            (199, 81, 39), (213, 143, 92), (122, 101, 165), (228, 175, 105), (59, 27, 83), (160, 190, 140),
            (97, 42, 121), (174, 31, 99), (220, 180, 80), (90, 101, 94), (204, 153, 0), (153, 204, 0),
        ]
        let (red, green, blue) = colours[max(0, min(colours.count - 1, number - 1))]
        return rgb(red, green, blue)
    }

    /// Variant types, kept few and distinct. Filtered records draw hollow.
    static func variant(_ kind: Variant.Kind) -> NSColor {
        switch kind {
        case .snv: pick(rgb(60, 60, 60), rgb(206, 214, 226), rgb(200, 210, 200))
        case .insertion: pick(rgb(118, 24, 220), rgb(168, 124, 248), rgb(160, 120, 255))
        case .deletion: pick(rgb(200, 30, 30), rgb(238, 96, 84), rgb(255, 90, 70))
        case .duplication: pick(rgb(30, 110, 200), rgb(88, 162, 240), rgb(80, 180, 255))
        case .inversion: pick(rgb(20, 140, 120), rgb(52, 196, 172), rgb(0, 220, 190))
        case .breakend: pick(rgb(220, 120, 0), rgb(246, 168, 60), rgb(255, 180, 60))
        case .copyNumber, .other: pick(rgb(130, 130, 130), rgb(140, 148, 160), rgb(120, 140, 120))
        }
    }

    /// Mismatch colours, exactly IGV's `AlignmentRenderer` defaults.
    ///
    /// IGV uses a brighter green for a mismatched base than for the reference
    /// track, so the two are kept separate here rather than sharing one
    /// palette. C lightens on a dark ground, as IGV does.
    static func base(_ character: UInt8) -> NSColor { referenceBase(character) }

    /// A read's base drawn as a block, too small for its letter. In light
    /// mode a third lighter than the letter's colour: at its full darkness a
    /// run of blocks, a clip zoomed out, read heavy on the pale reads.
    static func baseBlock(_ colour: NSColor) -> NSColor {
        guard mode == .light, let rgb = colour.usingColorSpace(.sRGB) else { return colour.withAlphaComponent(0.82) }
        return (rgb.blended(withFraction: 0.3, of: .white) ?? rgb).withAlphaComponent(0.9)
    }

    /// Reference track colours, exactly IGV's `SequenceRenderer` defaults.
    /// Pushes a base colour apart from the background without moving its hue.
    ///
    /// IGV's A and C sit at the same green level, (0,150,0) and (0,150,255),
    /// and at letter size on white they read as near neighbours. The hue and
    /// saturation are IGV's and stay IGV's; only brightness moves, and only
    /// far enough to clear the background it is drawn on.
    private static func separated(_ colour: NSColor) -> NSColor {
        guard let base = colour.usingColorSpace(.sRGB) else { return colour }
        var hue: CGFloat = 0, saturation: CGFloat = 0
        var brightness: CGFloat = 0, alpha: CGFloat = 0
        base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        guard saturation > 0.05 else { return colour }

        let darkBackground = mode != .light
        let target: CGFloat = darkBackground ? min(1, brightness * 1.18 + 0.06)
                                             : max(0, brightness * 0.82)
        return NSColor(hue: hue, saturation: min(1, saturation * 1.12),
                       brightness: target, alpha: alpha)
    }

    /// Soft-masked reference is lowercase, so the case is folded before
    /// colouring. Without this a repeat region draws entirely grey.
    static func referenceBase(_ character: UInt8) -> NSColor {
        switch character | 0x20 {
        case UInt8(ascii: "a"): return separated(rgb(0, 150, 0))
        // Bluer than IGV's (0,150,255), which shares A's green level and, in
        // blocks zoomed out, read as near A's green.
        case UInt8(ascii: "c"): return separated(rgb(0, 110, 255))
        case UInt8(ascii: "g"): return separated(rgb(209, 113, 5))
        case UInt8(ascii: "t"): return separated(rgb(255, 0, 0))
        default:                return rgb(128, 128, 128)
        }
    }

    /// The font a base letter is drawn in, shared by the reads and the
    /// reference so the two line up letter for letter. Reads only show
    /// letters on expanded rows, so the reference keeps that size when rows
    /// are collapsed rather than shrinking to something unreadable.
    static func baseLetterFont(barHeight: CGFloat) -> NSFont {
        Fonts.monospaced(min(15, max(8, barHeight - 2)), .bold, fitted: true)
    }

    /// The letter an opened insertion's base is drawn in, as IGV draws it: a
    /// capital as tall as the bar and as wide as its cell allow, a gap left
    /// between neighbours, never smaller than the reads' own letters.
    static func insertedLetterFont(across width: CGFloat, height: CGFloat) -> NSFont {
        let unit = Fonts.monospaced(100, .bold, fitted: true)
        let advance = ("G" as NSString).size(withAttributes: [.font: unit]).width
        let size = min((height - 2) / unit.capHeight, 0.85 * width / advance) * 100
        return Fonts.monospaced(max(baseLetterFont(barHeight: height).pointSize, (size * 2).rounded(.down) / 2), .bold,
                                fitted: true)
    }

    static var swiftUIBackground: Color { Color(nsColor: background) }
    static var swiftUICard: Color { Color(nsColor: cardBackground) }
    static var swiftUIPanel: Color { Color(nsColor: panelBackground) }
    static var swiftUIText: Color { Color(nsColor: text) }
    static var swiftUIDim: Color { Color(nsColor: dimText) }
    static var swiftUIGrid: Color { Color(nsColor: gridLine) }
    static var swiftUISelection: Color { Color(nsColor: selection) }
    static var swiftUIChipFill: Color { Color(nsColor: chipFill) }
    static var swiftUIChartBar: Color { Color(nsColor: chartBar) }
    static var swiftUIChartMuted: Color { Color(nsColor: chartMuted) }
    static var swiftUIChipEdge: Color { Color(nsColor: chipEdge) }
    static var swiftUIChipText: Color { Color(nsColor: chipText) }
    static var swiftUIWarning: Color { Color(nsColor: warning) }
    static var swiftUIFailing: Color { Color(nsColor: failing) }
    static var swiftUIHealthy: Color { Color(nsColor: healthy) }
    static var swiftUIBusy: Color { Color(nsColor: busy) }
}

/// A stacked track. The ruler is not listed: it stays pinned under the toolbar.
///
/// Alignment and coverage tracks belong to a specific BAM, so they carry that
/// source's identifier; the reference and gene tracks are shared.
enum TrackKind: Identifiable, Hashable {
    case coverage(UUID)
    case alignments(UUID)
    case sequence
    case genes
    case variants(UUID)
    /// A track made from a TSV in the Tracks panel.
    case features(UUID)

    var id: String {
        switch self {
        case .coverage(let source): "coverage-\(source)"
        case .alignments(let source): "alignments-\(source)"
        case .sequence: "sequence"
        case .genes: "genes"
        case .variants(let track): "variants-\(track)"
        case .features(let track): "features-\(track)"
        }
    }

    var sourceId: UUID? {
        switch self {
        case .coverage(let source), .alignments(let source): source
        default: nil
        }
    }

    var variantId: UUID? {
        if case .variants(let track) = self { return track }
        return nil
    }

    var featureId: UUID? {
        if case .features(let track) = self { return track }
        return nil
    }

    var title: String {
        switch self {
        case .coverage: "Coverage"
        case .alignments: "Alignments"
        case .sequence: "Reference"
        case .genes: "Genes"
        case .variants: "Variants"
        case .features: "Features"
        }
    }

    /// Fixed height, or nil for tracks that share the remaining space.
    var fixedHeight: CGFloat? {
        switch self {
        case .coverage: 52
        case .alignments: nil
        case .sequence: 20
        case .genes: 96
        case .variants: 46
        case .features: 46
        }
    }
}

/// A colour kept in settings, in sRGB.
struct RGB: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(_ colour: NSColor) {
        let srgb = colour.usingColorSpace(.sRGB) ?? colour
        self.init(red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent))
    }

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

struct InsertLimits: Codable, Equatable {
    var small = 150
    var large = 1000
}

/// Where reads insert enough for a dark mark at the foot of the depth
/// histogram, and for Insertions, Opened out, to open a column: at least
/// `reads` reads, and `percent` of the depth there.
struct InsertionCutoff: Codable, Equatable {
    var reads = 2
    var percent = 5

    /// The cut-off, its reads at least 1 and its percent within 0 to 100.
    var clamped: InsertionCutoff { InsertionCutoff(reads: max(1, reads), percent: min(100, max(0, percent))) }
}

/// Where shading by MAPQ starts and stops: a read is at its palest at or
/// below `low`, its own colour from `high`, and greyer and fainter between,
/// a shade for each MAPQ. `top` is where the range strip ends: 60, as BWA's
/// go, raised to 255 for STAR's.
struct MappingQualityShade: Codable, Equatable {
    var low = 0
    var high = 60
    var top = 60
}

extension MappingQualityShade {
    /// The same range on a strip ending at `top`, its ends brought within it.
    init(top: Int, keeping range: MappingQualityShade) {
        self.top = max(1, min(255, top))
        high = min(range.high, self.top)
        low = min(range.low, max(0, high - 1))
    }

    /// A range kept before the strip had an end of its own keeps its ends.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        low = try values.decodeIfPresent(Int.self, forKey: .low) ?? 0
        high = try values.decodeIfPresent(Int.self, forKey: .high) ?? 60
        top = try values.decodeIfPresent(Int.self, forKey: .top) ?? max(60, high)
    }
}

/// The base in hand on the read open in the Read pane boxed, and soft clips banded, each in a colour of the person's
/// choosing.
struct Highlights: Codable, Equatable {
    var selectedBase = false
    var selectedBaseColour = RGB(red: 1, green: 0.78, blue: 0)
    var softClips = false
    var softClipColour = RGB(red: 1, green: 20 / 255, blue: 147 / 255)
}

/// What the alignment canvas draws, separate from how the data was fetched.
///
/// Deliberately smaller than IGV's option set. Anything that is always the right
/// answer is simply done, rather than offered as a choice.
struct ViewSettings: Equatable {
    /// How much of the read sequence is loaded and drawn.
    ///
    /// `off` skips copying SEQ entirely, which is the cheapest the window gets.
    /// Moving between `off` and the others changes what is stored, so it
    /// triggers a refetch rather than just a redraw.
    enum BaseDisplay: String, CaseIterable {
        case off = "Off, no bases loaded"
        case mismatches = "Mismatches only"
        case all = "All bases"

        var loadsSequence: Bool { self != .off }
        var short: String {
            switch self { case .off: "Off"; case .mismatches: "Mismatches"; case .all: "All" }
        }
    }

    /// How a mismatching base is drawn once there is room to draw it at all.
    enum MismatchStyle: String, CaseIterable {
        case both = "Letter on colour"
        case letterOnly = "Letter only"
        case backgroundOnly = "Colour only"
    }

    /// What a read is: its colour.
    enum ColourBy: String, CaseIterable {
        case none = "None"
        case strand = "Strand"
        /// R1's strand for both mates, as IGV's first-of-pair strand.
        case fragmentStrand = "Fragment strand"
        case insertSize = "Insert size"
        case pairOrientation = "Pair orientation"
        case realignment = "Realignment verdict"
        /// The group each read is in, when the reads are grouped.
        case group = "Group"
        /// Duplex and simplex consensus reads apart, by Redux's UT tag, or
        /// fgbio's aD and bD.
        case consensus = "Consensus"

        /// Group and Realignment verdict colour by what one tab alone holds,
        /// its groups and its Realign run's verdicts, so they stay in it.
        var staysInItsTab: Bool { self == .group || self == .realignment }

        /// The tags it colours by, which the reads are then read with.
        var tags: [String] { self == .consensus ? ["UT", "aD", "bD"] : [] }
    }

    /// How sure a read's place is: how strong its colour is, whatever the
    /// colour, as IGV's Shade alignments by.
    enum ShadeBy: String, CaseIterable {
        case none = "None"
        case mappingQuality = "Mapping quality"
        /// The other way round: the reads placed with least certainty whole,
        /// so they stand out, and those placed once faint.
        case mappingQualityLow = "Mapping quality, low stands out"
    }

    struct RowHeight: Equatable, Hashable {
        let points: CGFloat
        init(points: CGFloat) { self.points = points.isFinite ? min(40, max(4, points.rounded())) : 13 }
        static let expanded = Self(points: 13)
        static let collapsed = Self(points: 8)
        static let squished = Self(points: 4)
        var caseName: String { String(Int(points)) }
        static func caseNamed(_ name: String?) -> Self? {
            guard let name else { return nil }
            switch name.lowercased() {
            case "expanded": return .expanded
            case "collapsed": return .collapsed
            case "squished": return .squished
            case "large": return Self(points: 21)
            case "extralarge", "extra large": return Self(points: 27)
            default:
                guard let value = Double(name), value.isFinite, (4...40).contains(value) else { return nil }
                return Self(points: value)
            }
        }
    }

    enum FocusMode: String, CaseIterable { case normal = "Normal", highlight = "Highlight", isolate = "Isolate" }

    var baseDisplay: BaseDisplay = .mismatches
    var mismatchStyle: MismatchStyle = .both
    /// A base fades with its quality, as IGV's do: a tenth below Q5, whole
    /// from Q20, so a call the sequencer doubted reads as noise.
    var shadeByQuality = false
    var mappingQualityShade = MappingQualityShade()
    /// Strand: a pileup is easier to follow with its direction in view. IGV
    /// starts grey.
    var colourBy: ColourBy = .strand {
        didSet { if colourBy.staysInItsTab && !oldValue.staysInItsTab { colourBeneath = oldValue } }
    }
    /// The Colour by every tab shares, kept under this tab's own Group or
    /// Realignment verdict and back when that goes: turning those off set
    /// None, and setting them set them in every tab.
    var colourBeneath: ColourBy = .strand
    /// What every tab colours by, whatever this one colours by of its own.
    var sharedColourBy: ColourBy { colourBy.staysInItsTab ? colourBeneath : colourBy }
    /// Mapping quality, from the start: a read placed anywhere at all must
    /// not look as sure as one placed once. IGV draws MAPQ 0 hollow.
    var shadeBy: ShadeBy = .mappingQuality
    /// A read and its bases fade with its MAPQ, whatever coloured it.
    var shadesByMappingQuality: Bool { shadeBy != .none }
    var rowHeight: RowHeight = .expanded
    var focusMode: FocusMode = .normal
    var viewAsPairs = false
    /// Clipped bases are part of why a read aligned where it did, so they show.
    var showSoftClips = true
    /// The unmapped half of a half-mapped pair, grey beside its mate. Off as
    /// REX starts.
    var showUnmapped = false
    var readColours = ReadColourSettings()
    /// What to draw inside a soft clip.
    ///
    /// A clip is where the aligner gave up, so its sequence is often the most
    /// informative part of the read. Showing only the bases that disagree
    /// with the reference hides the run that agrees, and the whole clip is
    /// sometimes what has to be read.
    enum ClipDetail: String, CaseIterable, Identifiable {
        case band = "Band only"
        case mismatches = "Mismatched bases"
        case all = "Every base"
        var id: String { rawValue }
    }
    var clipDetail: ClipDetail = .mismatches
    var showCursorLine = true
    var inspectsOnHover = false
    /// Hover, beside Split: a card at the pointer for the read under it.
    var showsReadCard = false
    var showsDepthCounts = true
    var expandsInsertions = false
    /// The gene track adds IMGT's VDJ genes, where it has them for the build.
    var expandsVdjGenes = false
    var highlights = Highlights()
    var insertLimits = InsertLimits()
    var insertionCutoff = InsertionCutoff()
    /// The share of a depth column's calls' quality, in percent, another
    /// base must have for the column to take its bases' colours: IGV's 20.
    var alleleCutoff = 20
    var chromosomeOfTid: [Int8] = []
    /// Verdict per read from the last realignment run, so the pileup can be
    /// coloured by it without refetching the window.
    var realignmentVerdicts: [UInt64: BatchRealigner.Verdict] = [:]
    /// Show only reads whose realignment said something worth looking at.
    var onlyInterestingRealignments = false
    var highlighted: Set<UInt64> = []
    /// The names with anything selected, which export and realign go by.
    var selected: Set<UInt64> = []
    /// The records command clicked one by one, without their mates, while
    /// `selectionGrabsMates` is off: what the outline and an export of the
    /// selection take.
    var selectedRecords: Set<AlignmentWindow.RecordKey> = []
    /// Command click takes a read with its mate and its other alignments,
    /// rather than the one record clicked. Off to start with.
    var selectionGrabsMates = false
    /// Whether a window's record is picked: with its name's others, or alone.
    func picks(_ i: Int, of data: AlignmentWindow) -> Bool {
        selectionGrabsMates ? selected.contains(data.nameHash[i])
            : !selectedRecords.isEmpty && selectedRecords.holds(data.recordKey(i))
    }
    var themeMode: ThemeMode = .light
    /// Whether positions are printed counting from zero or from one.
    var coordinateBase: CoordinateBase = .one
    /// Vertical scroll over the reads zooms instead of moving through rows.
    /// Held command does whichever this is not.
    var scrollZooms = false

    /// Stack order, top to bottom. Reorderable from the track name gutter.
    var trackOrder: [TrackKind] = [.sequence, .genes]
    /// Heights the user has dragged, keyed by track id. Anything absent uses
    /// the track's own default.
    var trackHeights: [String: CGFloat] = [:]
    /// How the read tracks split the space the fixed tracks leave, keyed by
    /// track id. Empty is an even split.
    var trackShares: [String: CGFloat] = [:]

    /// The reference a read is realigned against. The aligner and how it
    /// runs are the app's, in Settings.
    var realignReference = ""
}
