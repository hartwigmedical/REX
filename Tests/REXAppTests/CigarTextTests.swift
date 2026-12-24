import AppKit
import Testing
@testable import REXApp

/// A CIGAR is written an element at a time in its operation's colour, and
/// copies as it reads.
@MainActor
@Test func aCigarIsWrittenInItsOperationsColours() {
    let pieces = CigarText.pieces("124M1D86M1I54M1I12M")
    #expect(pieces.map { $0.text } == ["124M", "1D", "86M", "1I", "54M", "1I", "12M"])
    #expect(pieces.map { $0.operation } == ["M", "D", "M", "I", "M", "I", "M"])
    let colours = ["M", "X", "I", "D", "N", "S", "H"].map { Theme.cigar(Character($0), chosen: [:]) }
    #expect(Set(colours.map { $0.description }).count == colours.count)
    // Not a CIGAR, nor a tag's name before one: plain.
    #expect(CigarText.pieces("*").allSatisfy { $0.operation == nil })
    #expect(CigarText.pieces("MC:Z:151M").filter { $0.operation != nil }.map { $0.text } == ["151M"])
    // SA's alignments, each its fourth field.
    let sa = "chr2,100,+,50M100S,60,0;chr3,5,-,20S130M,0,1;"
    #expect(CigarText.pieces(sa, at: .field(3)).filter { $0.operation != nil }.map { $0.text }
            == ["50M", "100S", "20S", "130M"])
    #expect(CigarText.pieces(sa, at: .field(3)).map { $0.text }.joined() == sa)
}

/// In a card or a field, a CIGAR is one value a double click takes whole,
/// in its operations' colours.
@MainActor
@Test func aCigarInACardIsOneValueInColours() {
    var built = TextBuilder()
    built.add("CIGAR\t", Fonts.system(10))
    built.addCigars("10M2D", Fonts.monospaced(10))
    let text = built.text
    #expect(text.string == "CIGAR\t10M2D")
    let at = { (index: Int, key: NSAttributedString.Key) in text.attribute(key, at: index, effectiveRange: nil) }
    #expect(at(6, .foregroundColor) as? NSColor == Theme.cigar("M"))
    #expect(at(9, .foregroundColor) as? NSColor == Theme.cigar("D"))
    #expect(at(6, .rexValue) as? Int != nil && at(6, .rexValue) as? Int == at(9, .rexValue) as? Int)
}

/// A colour picked under Display, More, is an operation's wherever a CIGAR is
/// written, M's for = too and H's for P; the rest keep the theme's own.
@MainActor
@Test func aCigarColourPickedIsTheOperationsOwn() {
    let picked: [Character: NSColor] = ["M": .systemTeal, "H": .systemBrown]
    #expect(Theme.cigar("M", chosen: picked) == .systemTeal)
    #expect(Theme.cigar("=", chosen: picked) == .systemTeal)
    #expect(Theme.cigar("P", chosen: picked) == .systemBrown)
    #expect(Theme.cigar("D", chosen: picked) == Theme.defaultCigar("D"))
    // Kept with the base colours, and a saved look from before them opens with none picked.
    let older = try? JSONDecoder().decode(ReadColourSettings.self, from: Data(#"{"baseTint": 0.5}"#.utf8))
    #expect(older?.cigar.isEmpty == true)
}

/// Two keys of one first letter, as a settings file changed by hand can hold,
/// ended REX each time it opened.
@Test func onlyAnOperationsLetterPicksACigarColour() throws {
    let red = #"{"red": 1, "green": 0, "blue": 0}"#
    let saved = #"{"cigar": {"D": \#(red), "Deletion": \#(red), "Z": \#(red), "": \#(red)}}"#
    let colours = try JSONDecoder().decode(ReadColourSettings.self, from: Data(saved.utf8))
    #expect(colours.cigar == ["D": RGB(red: 1, green: 0, blue: 0)])
}
