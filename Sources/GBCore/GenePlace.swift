import Foundation

/// Where a base sits in a transcript: before or after it, in which exon or
/// intron counted from its 5' end, and where it is coding, which base of the
/// coding sequence, which amino acid, and the three bases of its codon. What
/// clicking a gene says, as IGV's popup does, and more.
///
/// Positions are 1-based, as Ensembl's are, on the forward strand.
public struct GenePlace: Equatable, Sendable {
    public enum Region: Equatable, Sendable {
        case upstream, downstream
        /// Its rank, counted from the 5' end.
        case exon(Int)
        /// Between exon k and exon k + 1, from the 5' end.
        case intron(Int)
    }

    public enum Untranslated: Equatable, Sendable { case five, three }

    public let region: Region
    public let exonCount: Int
    /// Which base of the coding sequence, from 1, where the base is coding.
    public let coding: Int?
    /// Where an exon's base is not coding: before the start codon or after the stop.
    public let untranslated: Untranslated?
    /// The codon's three bases, in coding order, where the base is coding.
    public let codon: [Int]

    /// Which amino acid, from 1.
    public var aminoAcid: Int? { coding.map { ($0 - 1) / 3 + 1 } }

    public static func at(_ position: Int, in transcript: Transcript) -> GenePlace {
        // Ensembl ranks exons from the 5' end, whichever strand.
        let exons = transcript.exons.sorted { $0.rank < $1.rank }
        let forward = transcript.isForward
        let count = exons.count
        guard let first = exons.first else {
            return GenePlace(region: .upstream, exonCount: 0, coding: nil, untranslated: nil, codon: [])
        }
        if position < transcript.start || position > transcript.end {
            let before = forward ? position < transcript.start : position > transcript.end
            return GenePlace(region: before ? .upstream : .downstream, exonCount: count, coding: nil,
                             untranslated: nil, codon: [])
        }
        guard let index = exons.firstIndex(where: { $0.start <= position && position <= $0.end }) else {
            // An intron: after the last exon, from the 5' end, that it is past.
            let past = exons.lastIndex { forward ? $0.end < position : $0.start > position } ?? 0
            return GenePlace(region: .intron(past + 1), exonCount: count, coding: nil, untranslated: nil, codon: [])
        }
        let region = Region.exon(exons[index].rank)
        // The transcript's coding bounds, written on each of its exons.
        let start = first.codingStart, end = first.codingEnd
        guard start > 0, end >= start else {
            return GenePlace(region: region, exonCount: count, coding: nil, untranslated: nil, codon: [])
        }
        guard start <= position && position <= end else {
            let early = forward ? position < start : position > end
            return GenePlace(region: region, exonCount: count, coding: nil,
                             untranslated: early ? .five : .three, codon: [])
        }
        // Each exon's coding stretch, 5' to 3'.
        let stretches = exons.compactMap { exon -> ClosedRange<Int>? in
            let low = max(exon.start, start), high = min(exon.end, end)
            return low <= high ? low...high : nil
        }
        var before = 0
        var coding: Int?
        for stretch in stretches {
            if stretch.contains(position) {
                coding = before + (forward ? position - stretch.lowerBound : stretch.upperBound - position) + 1
                break
            }
            before += stretch.count
        }
        guard let coding else {
            return GenePlace(region: region, exonCount: count, coding: nil, untranslated: nil, codon: [])
        }
        /// The genomic position of a base of the coding sequence.
        func genomic(_ base: Int) -> Int? {
            var left = base
            for stretch in stretches {
                if left <= stretch.count {
                    return forward ? stretch.lowerBound + left - 1 : stretch.upperBound - left + 1
                }
                left -= stretch.count
            }
            return nil
        }
        let firstBase = (coding - 1) / 3 * 3 + 1
        let codon = (firstBase..<firstBase + 3).compactMap(genomic)
        return GenePlace(region: region, exonCount: count, coding: coding, untranslated: nil,
                         codon: codon.count == 3 ? codon : [])
    }
}

extension GenePlace {
    public struct Codon: Equatable, Sendable {
        public let number: Int
        public let positions: [Int]
    }

    public static func codons(of transcript: Transcript, overlapping range: ClosedRange<Int>) -> [Codon] {
        let exons = transcript.exons.sorted { $0.rank < $1.rank }
        guard let first = exons.first, first.codingStart > 0, first.codingEnd >= first.codingStart else { return [] }
        let forward = transcript.isForward
        let stretches = exons.compactMap { exon -> ClosedRange<Int>? in
            let low = max(exon.start, first.codingStart), high = min(exon.end, first.codingEnd)
            return low <= high ? low...high : nil
        }
        var genomic: [Int] = []
        for stretch in stretches {
            genomic += forward ? Array(stretch) : Array(stretch.reversed())
        }
        var codons: [Codon] = []
        var base = 0
        while base + 3 <= genomic.count {
            let positions = Array(genomic[base..<base + 3])
            if positions.contains(where: range.contains) {
                codons.append(Codon(number: base / 3 + 1, positions: positions))
            }
            base += 3
        }
        return codons
    }
}

/// The standard genetic code.
public enum GeneticCode {
    private static let table: [String: (three: String, one: Character)] = {
        let bases = Array("TCAG")
        let ones = Array("FFLLSSSSYY**CC*WLLLLPPPPHHQQRRRRIIIMTTTTNNKKSSRRVVVVAAAADDEEGGGG")
        let threes: [Character: String] = [
            "A": "Ala", "R": "Arg", "N": "Asn", "D": "Asp", "C": "Cys", "Q": "Gln", "E": "Glu", "G": "Gly",
            "H": "His", "I": "Ile", "L": "Leu", "K": "Lys", "M": "Met", "F": "Phe", "P": "Pro", "S": "Ser",
            "T": "Thr", "W": "Trp", "Y": "Tyr", "V": "Val", "*": "Stop",
        ]
        var table: [String: (String, Character)] = [:]
        var index = 0
        for first in bases { for second in bases { for third in bases {
            let one = ones[index]
            table[String([first, second, third])] = (threes[one] ?? "?", one)
            index += 1
        } } }
        return table
    }()

    /// What a codon, as three letters on the coding strand, codes for.
    public static func aminoAcid(of codon: String) -> (three: String, one: Character)? {
        table[codon.uppercased()]
    }

    /// The base on the other strand.
    public static func complement(_ base: UInt8) -> UInt8 {
        switch base | 0x20 {
        case UInt8(ascii: "a"): UInt8(ascii: "T")
        case UInt8(ascii: "t"): UInt8(ascii: "A")
        case UInt8(ascii: "c"): UInt8(ascii: "G")
        case UInt8(ascii: "g"): UInt8(ascii: "C")
        default: UInt8(ascii: "N")
        }
    }
}
