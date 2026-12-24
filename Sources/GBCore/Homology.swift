import Foundation

/// Microhomology at a junction: bases that could have come from either side.
///
/// At a breakpoint the aligner has to choose where to cut, and when the two
/// sides share sequence that choice is arbitrary. The shared run is the
/// microhomology, and its length is a signature of the repair mechanism.
public struct HomologyResult: Sendable {
    public let leftLocus: String
    public let rightLocus: String
    public let homologyLength: Int
    public let homologySequence: String
    /// Reference either side, for showing the junction in context.
    public let leftContext: String
    public let rightContext: String
    /// Where the shared run sits inside each context string.
    public let leftHomologyOffset: Int
    public let rightHomologyOffset: Int
    public let insertedSequence: String

    public var summary: String {
        if homologyLength == 0 && insertedSequence.isEmpty { return "Blunt junction" }
        var parts: [String] = []
        if homologyLength > 0 { parts.append("\(homologyLength) bp microhomology") }
        if !insertedSequence.isEmpty { parts.append("\(insertedSequence.count) bp inserted") }
        return parts.joined(separator: ", ")
    }
}

public enum Homology {

    /// Compares reference either side of a junction and measures the shared run.
    ///
    /// `leftEnd` is the last reference base of the left segment; `rightStart` is
    /// the first reference base of the right segment, both 0 based. Orientation
    /// flags say whether each side arrives reverse complemented.
    public static func analyse(reference: ReferenceSequence,
                               leftContig: String, leftEnd: Int, leftIsReverse: Bool,
                               rightContig: String, rightStart: Int, rightIsReverse: Bool,
                               window: Int = 40,
                               insertedSequence: String = "") -> HomologyResult? {
        analyse(bases: { reference.bases(contig: $0, start: $1, end: $2) },
                leftContig: leftContig, leftEnd: leftEnd, leftIsReverse: leftIsReverse,
                rightContig: rightContig, rightStart: rightStart, rightIsReverse: rightIsReverse,
                window: window, insertedSequence: insertedSequence)
    }

    /// The same, with the reference's bases for a contig and a 0-based half
    /// open interval from wherever they are read.
    public static func analyse(bases: (String, Int, Int) -> [UInt8]?,
                               leftContig: String, leftEnd: Int, leftIsReverse: Bool,
                               rightContig: String, rightStart: Int, rightIsReverse: Bool,
                               window: Int = 40,
                               insertedSequence: String = "") -> HomologyResult? {
        guard let leftBases = bases(leftContig, max(0, leftEnd - window + 1), leftEnd + window + 1),
              let rightBases = bases(rightContig, max(0, rightStart - window), rightStart + window)
        else { return nil }

        let leftText = String(decoding: leftBases, as: UTF8.self).uppercased()
        let rightText = String(decoding: rightBases, as: UTF8.self).uppercased()

        let leftArray = Array(leftIsReverse ? reverseComplement(leftText) : leftText)
        let rightArray = Array(rightIsReverse ? reverseComplement(rightText) : rightText)

        // The junction sits at the centre of each context by construction.
        let leftJunction = min(window, leftArray.count)
        let rightJunction = min(window, rightArray.count)

        // Bases immediately right of the left breakpoint that also sit
        // immediately right of the right breakpoint could belong to either side.
        var shared = 0
        while leftJunction + shared < leftArray.count,
              rightJunction + shared < rightArray.count,
              leftArray[leftJunction + shared] == rightArray[rightJunction + shared],
              shared < window {
            shared += 1
        }

        let sequence = shared > 0
            ? String(leftArray[leftJunction..<(leftJunction + shared)])
            : ""

        return HomologyResult(
            leftLocus: "\(leftContig):\(leftEnd + 1)",
            rightLocus: "\(rightContig):\(rightStart + 1)",
            homologyLength: shared,
            homologySequence: sequence,
            leftContext: String(leftArray),
            rightContext: String(rightArray),
            leftHomologyOffset: leftJunction,
            rightHomologyOffset: rightJunction,
            insertedSequence: insertedSequence)
    }

    public static func reverseComplement(_ sequence: String) -> String {
        String(sequence.reversed().map { base in
            switch base {
            case "A": "T"; case "T": "A"; case "C": "G"; case "G": "C"
            case "a": "t"; case "t": "a"; case "c": "g"; case "g": "c"
            default: "N"
            }
        })
    }

    /// Junctions implied by a read's supplementary alignments.
    ///
    /// A split read crosses a breakpoint, so each pair of adjacent segments is a
    /// candidate junction to measure homology across.
    public static func junctions(from read: ReadDetail) -> [(leftContig: String, leftEnd: Int,
                                                             leftIsReverse: Bool,
                                                             rightContig: String, rightStart: Int,
                                                             rightIsReverse: Bool)] {
        var out: [(String, Int, Bool, String, Int, Bool)] = []
        for other in read.supplementaryAlignments {
            out.append((read.contig, read.endPosition - 1, read.isReverse,
                        other.contig, other.position - 1, other.strand == "-"))
        }
        return out
    }
}
