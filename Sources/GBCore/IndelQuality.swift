import Foundation

/// How sure an Ultima read is of an insertion or a deletion, as REX marks one:
/// an insertion by the least sure of its inserted bases, a deletion by the base
/// after it, the lower of that base's quality and its t0. Nothing more is read
/// into it: not tp, nor which homopolymer the indel changes.
public enum IndelQuality {
    /// The top of the scale the marks are drawn on: blue at Q0, red here and above.
    public static let top = 40

    /// An insertion's quality: the lowest of its bases' qualities, nil when
    /// none has one.
    public static func insertion<Qualities: Sequence>(_ qualities: Qualities) -> Int? where Qualities.Element == UInt8? {
        qualities.compactMap { $0 }.min().map(Int.init)
    }

    /// A deletion's quality: the lower of the quality and the t0 of the base
    /// after it, nil when it has neither.
    public static func deletion(quality: UInt8?, t0: UInt8?) -> Int? {
        [quality, t0].compactMap { $0 }.min().map(Int.init)
    }

    /// Where a quality lies on the scale, 0 at Q0 to 1 at the top.
    public static func fraction(_ quality: Int) -> Double {
        min(1, max(0, Double(quality) / Double(top)))
    }
}
