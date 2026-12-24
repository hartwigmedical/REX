import Foundation

/// Whether positions are shown counting from zero or from one.
///
/// The formats disagree with each other: BAM stores 0-based half-open
/// coordinates, SAM and VCF print 1-based inclusive ones, BED is 0-based
/// half-open. REX stores everything the way BAM does and converts only when
/// showing a number, so this setting never changes what is fetched, only what
/// is printed.
public enum CoordinateBase: String, CaseIterable, Sendable, Codable {
    case one = "1-based"
    case zero = "0-based"

    /// Added to an internal 0-based position to get a displayed one.
    public var offset: Int { self == .one ? 1 : 0 }

    public var explanation: String {
        switch self {
        case .one: "As SAM, VCF and IGV print them. The first base of a contig is 1."
        case .zero: "As BAM and BED store them. The first base of a contig is 0."
        }
    }

    /// A place a file writes counting from 1, chr:position, counted from this
    /// base. Pure, so it reads the same from any thread.
    public func place(_ contig: String, _ position: Int) -> String {
        "\(contig):\(Coordinates.grouped(position - 1 + offset))"
    }
}

/// The base in force for display.
///
/// Held statically because the drawing code is AppKit and reaches for it deep
/// inside a draw call, where threading a setting through would be noise. It is
/// only ever read on the main thread.
@MainActor
public enum Coordinates {
    public static var base: CoordinateBase = .one

    /// A position for display, from an internal 0-based one.
    public static func show(_ zeroBased: Int) -> Int { zeroBased + base.offset }

    /// Thousands separated, for display.
    public static func format(_ zeroBased: Int) -> String {
        grouped(show(zeroBased))
    }

    /// A place a file writes counting from 1, chr:position, as REX shows it.
    public static func place(_ contig: String, _ position: Int) -> String { base.place(contig, position) }

    /// The edge before a base, by the bases either side: 55,796,093|094.
    public static func edge(before zeroBased: Int) -> String {
        let right = format(zeroBased)
        return "\(format(zeroBased - 1))|\(right.split(separator: ",").last.map(String.init) ?? right)"
    }

    /// Pure, so it reads the same from any thread, unlike the base setting.
    nonisolated public static func grouped(_ value: Int) -> String {
        let negative = value < 0
        let text = String(abs(value))
        var out = ""
        for (offset, character) in text.enumerated() {
            if offset > 0 && (text.count - offset) % 3 == 0 { out.append(",") }
            out.append(character)
        }
        return negative ? "-" + out : out
    }
}
