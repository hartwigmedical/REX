import AppKit
import SwiftUI

/// Where a text holds CIGARs, for writing their operations in colour.
enum CigarPlace: Equatable {
    /// The text is one CIGAR, as a read's or its MC tag's.
    case whole
    /// The field at this index in each alignment the text lists, `;` between
    /// them and `,` between their fields, as SA's (3) and XA's (2).
    case field(Int)

    /// Where a tag's value holds CIGARs, if it does.
    static func of(tag: String) -> CigarPlace? {
        switch tag {
        case "MC": .whole
        case "SA": .field(3)
        case "XA": .field(2)
        default: nil
        }
    }
}

/// CIGAR text with each element in its operation's colour, everywhere a
/// CIGAR is written, so what a read does along its length reads at a glance.
enum CigarText {
    /// The text in pieces, each element of a CIGAR with its operation and
    /// everything else with none: `124M1D86M` as `124M`, `1D` and `86M`.
    static func pieces(_ text: String, at place: CigarPlace = .whole) -> [(text: String, operation: Character?)] {
        guard case .field(let wanted) = place else { return elements(text) }
        var pieces: [(text: String, operation: Character?)] = []
        var field = 0, current = ""
        func flush() {
            if field == wanted { pieces += elements(current) } else if !current.isEmpty { pieces.append((current, nil)) }
            current = ""
        }
        for character in text {
            guard character == "," || character == ";" else { current.append(character); continue }
            flush()
            pieces.append((String(character), nil))
            field = character == ";" ? 0 : field + 1
        }
        flush()
        return pieces
    }

    /// A CIGAR's elements, each a length and its operation, and anything
    /// that is not one, such as `*`, a tag's name or a cut-short tail, plain.
    static func elements(_ cigar: String) -> [(text: String, operation: Character?)] {
        var pieces: [(text: String, operation: Character?)] = []
        var digits = ""
        for character in cigar {
            if character.isASCII && character.isNumber {
                digits.append(character)
            } else if !digits.isEmpty, "MIDNSHP=X".contains(character) {
                pieces.append((digits + String(character), character))
                digits = ""
            } else {
                pieces.append((digits + String(character), nil))
                digits = ""
            }
        }
        if !digits.isEmpty { pieces.append((digits, nil)) }
        return pieces
    }

    /// The text for SwiftUI, a CIGAR's elements coloured and the rest left
    /// in the view's own colour.
    static func attributed(_ text: String, at place: CigarPlace = .whole) -> AttributedString {
        var built = AttributedString()
        for piece in pieces(text, at: place) {
            var run = AttributedString(piece.text)
            if let operation = piece.operation { run.foregroundColor = Color(nsColor: Theme.cigar(operation)) }
            built += run
        }
        return built
    }
}

extension TextBuilder {
    /// Text holding CIGARs where `place` says, each element in its
    /// operation's colour and the rest in `colour`: one run a double click
    /// takes whole, as a value.
    @discardableResult
    mutating func addCigars(_ text: String, _ font: NSFont, _ colour: NSColor = Theme.text,
                            at place: CigarPlace = .whole, help: String? = nil) -> NSRange {
        addRuns(CigarText.pieces(text, at: place).map { (text: $0.text, colour: $0.operation.map { Theme.cigar($0) } ?? colour) },
                font, help: help)
    }
}
