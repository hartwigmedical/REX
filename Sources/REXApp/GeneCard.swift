import SwiftUI
import GBCore
import Perception

/// What clicking a gene says about it, beside the click. IGV's popup gives a
/// gene's name, place, strand and ID, and over an exon its number and the
/// amino acid's; this adds the driver panel's say, the cytoband, the RefSeq
/// transcript, an intron's number or a UTR, and where the base is coding,
/// its c. and p. positions with the codon and what it codes for, read off the
/// reference on the coding strand.
struct GeneCard: View {
    let gene: Gene
    let transcript: Transcript?
    let contig: String
    /// Where the click landed, 1-based.
    let position: Int
    let build: Int
    /// The reference at 1-based positions, forward strand.
    let bases: ([Int]) -> [UInt8]?
    /// The codon at 1-based positions as the reads change it, on the coding
    /// strand, with how many calls carry each change of how many.
    let readCodons: ([Int]) -> [(codon: [UInt8], carried: Int, calls: Int)]
    let showWhole: () -> Void

    private var place: GenePlace? { transcript.map { GenePlace.at(position, in: $0) } }

    var body: some View { WithPerceptionTracking { tracked } }

    @ViewBuilder private var tracked: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(gene.name).font(.ui(size: 14, weight: .semibold))
                if gene.isDriver {
                    Text(gene.driverType.isEmpty ? "Driver" : gene.driverType)
                        .panelTag(Color(nsColor: Theme.driverGene))
                        .help("In the driver gene panel")
                }
                Spacer(minLength: 8)
                if !gene.band.isEmpty {
                    // Ensembl gives the band alone, as p13.1.
                    let chromosome = contig.hasPrefix("chr") ? String(contig.dropFirst(3)) : contig
                    Text(chromosome + gene.band).panelNote()
                }
            }

            SelectableText(about)

            if let place {
                Divider()
                SelectableText(self.where(place))
            }

            Divider()
            HStack(spacing: 8) {
                Button("Show the Whole Gene", action: showWhole)
                CopyButton(value: summary, label: "Copy the gene's name, place and IDs")
                Spacer()
                Link(gene.imgt == nil ? "Ensembl" : "IMGT", destination: ensembl)
                    .font(.ui(size: 11))
                    .help(gene.imgt == nil ? "The gene's page on Ensembl" : "The gene's page in IMGT/GENE-DB")
            }
            .uiControlSize(.small)
        }
        .padding(12)
        .frame(width: 390 * Theme.uiScale, alignment: .leading)
    }

    /// Where the gene lies, its ID, and its transcript's names, a double
    /// click taking each whole.
    private var about: TextBuilder {
        let font = Fonts.monospaced(10)
        var built = TextBuilder()
        built.paragraph = TextBuilder.paragraph(after: 2)
        built.add(Locus(contig: contig, start: gene.start - 1, end: gene.end).displayString, font, .labelColor, value: true)
        built.add(" · " + Self.unbroken("\(gene.isForward ? "forward" : "reverse") strand") + " · ", font, .labelColor)
        built.add(Self.unbroken(Self.length(gene.end - gene.start + 1)), font, .labelColor, value: true)
        built.newline()
        built.add(gene.imgt.map { "IMGT, " + $0.summary } ?? gene.id, font, Theme.dimText, value: gene.imgt == nil)
        if let transcript {
            built.newline()
            let parts = [transcript.name, transcript.refSeq, transcript.mane?.rawValue ?? "",
                         transcript.biotype.replacingOccurrences(of: "_", with: " "),
                         "\(transcript.exons.count) exon\(transcript.exons.count == 1 ? "" : "s")"].filter { !$0.isEmpty }
            for (index, part) in parts.enumerated() {
                if index > 0 { built.add(" · ", font, Theme.dimText) }
                built.add(Self.unbroken(part), font, Theme.dimText, value: true)
            }
        }
        return built
    }

    /// Where the click landed in the transcript, and its c. and p. positions.
    private func `where`(_ place: GenePlace) -> TextBuilder {
        let heading = Fonts.system(11, .medium), code = Fonts.monospaced(10)
        var built = TextBuilder()
        built.paragraph = TextBuilder.paragraph(after: 2)
        built.add("At ", heading, .labelColor)
        built.add(Coordinates.format(position - 1), heading, .labelColor, value: true)
        built.add(": \(Self.region(place))", heading, .labelColor)
        if let coding = place.coding, let amino = place.aminoAcid {
            built.newline()
            built.add("c.\(coding)", code, .labelColor, value: true)
            built.add(" · ", code, .labelColor)
            built.add("p.\(amino)", code, .labelColor, value: true)
            built.add(codon(place), code, .labelColor)
            let own = referenceCodon(place).flatMap { GeneticCode.aminoAcid(of: $0)?.one }
            for change in place.codon.count == 3 ? readCodons(place.codon) : [] {
                let letters = String(decoding: change.codon.map { $0 & 0xDF }, as: UTF8.self)
                guard let read = GeneticCode.aminoAcid(of: letters) else { continue }
                built.newline()
                built.add("reads \(letters) → \(read.three) (\(read.one))", code,
                          read.one == own ? NSColor.labelColor : NSColor.systemRed, value: true)
                built.add(" · \(change.carried) of \(change.calls) calls", code, Theme.dimText)
            }
            // What a change needs to show, so a codon with none listed is not
            // taken for one every read agrees on.
            if place.codon.count == 3 {
                built.newline()
                built.add("reads' changes show from \(GeneTrackView.codonReads) reads and "
                          + "\(Int(GeneTrackView.codonShare * 100))% of the calls", code, Theme.dimText)
            }
        }
        return built
    }

    /// The codon on the coding strand and what it codes for.
    private func codon(_ place: GenePlace) -> String {
        guard let letters = referenceCodon(place) else { return "" }
        guard let amino = GeneticCode.aminoAcid(of: letters) else { return " · \(letters)" }
        return " · \(letters) → \(amino.three) (\(amino.one))"
    }

    private func referenceCodon(_ place: GenePlace) -> String? {
        guard place.codon.count == 3, let forward = bases(place.codon) else { return nil }
        let read = gene.isForward ? forward : forward.map(GeneticCode.complement)
        return String(decoding: read.map { $0 & 0xDF }, as: UTF8.self)
    }

    /// Spaces that never break a line, so a line breaks only between parts.
    private static func unbroken(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    private static func region(_ place: GenePlace) -> String {
        switch place.region {
        case .upstream: return "upstream"
        case .downstream: return "downstream"
        case .intron(let number): return "intron \(number) of \(max(0, place.exonCount - 1))"
        case .exon(let number):
            let untranslated = place.untranslated.map { $0 == .five ? ", 5′ UTR" : ", 3′ UTR" } ?? ""
            return "exon \(number) of \(place.exonCount)" + (place.coding == nil ? untranslated : ", coding")
        }
    }

    private static func length(_ bases: Int) -> String {
        bases >= 1_000_000 ? String(format: "%.1f Mb", Double(bases) / 1e6)
            : bases >= 1_000 ? String(format: "%.1f kb", Double(bases) / 1e3) : "\(bases) bp"
    }

    private var summary: String {
        let place = Locus(contig: contig, start: gene.start - 1, end: gene.end).displayString
        return [gene.name, place, gene.id, transcript?.name ?? "", transcript?.refSeq ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var ensembl: URL {
        if gene.imgt != nil {
            let name = gene.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? gene.name
            return URL(string: "https://www.imgt.org/IMGT_GENE-DB/GENElect?query=2+\(name)&species=Homo+sapiens")!
        }
        let host = build == 37 ? "grch37.ensembl.org" : "www.ensembl.org"
        return URL(string: "https://\(host)/Homo_sapiens/Gene/Summary?g=\(gene.id)")!
    }
}
