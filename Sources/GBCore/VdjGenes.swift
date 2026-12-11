import Foundation

/// IMGT's IG and TR genes, the V, D, J and constant genes CIDER finds VDJ
/// rearrangements by, from its `igtcr_gene.<build>.tsv`: functional ones,
/// open reading frames and pseudogenes, many of which Ensembl leaves out or
/// names otherwise.
public enum VdjGenes {
    /// Each gene placed on the primary assembly, once in each place: alleles
    /// that overlap are one gene over all of them, and the first listed gives
    /// its region and functionality. An allele somewhere else of its own, as
    /// in a duplicated stretch, is another.
    public static func load(path: String) throws -> [Gene] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw HtsError.ioFailed("could not read \(path)")
        }
        return parse(text)
    }

    static func parse(_ text: String) -> [Gene] {
        let lines = text.split(separator: "\n")
        guard let header = lines.first?.split(separator: "\t", omittingEmptySubsequences: false).map(String.init),
              let name = header.firstIndex(of: "gene"), let region = header.firstIndex(of: "region"),
              let functionality = header.firstIndex(of: "functionality"),
              let primary = header.firstIndex(of: "primaryAssembly"), let contig = header.firstIndex(of: "chromosome"),
              let start = header.firstIndex(of: "posStart"), let end = header.firstIndex(of: "posEnd"),
              let strand = header.firstIndex(of: "strand")
        else { return [] }
        var genes: [Gene] = []
        for line in lines.dropFirst() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count > [name, region, functionality, primary, contig, start, end, strand].max() ?? 0,
                  fields[primary] == "true",
                  let from = Int(fields[start]), let to = Int(fields[end]) else { continue }
            let bare = fields[contig].hasPrefix("chr") ? String(fields[contig].dropFirst(3)) : fields[contig]
            if let same = genes.firstIndex(where: {
                $0.name == fields[name] && $0.contig == bare && $0.start <= to && from <= $0.end
            }) {
                let known = genes[same]
                var wider = Gene(id: known.id, name: known.name, contig: bare, start: min(known.start, from),
                                 end: max(known.end, to), isForward: known.isForward, band: "")
                wider.imgt = known.imgt
                genes[same] = wider
                continue
            }
            var gene = Gene(id: "IMGT:" + fields[name], name: fields[name], contig: bare, start: from, end: to,
                            isForward: fields[strand] == "+", band: "")
            gene.imgt = Gene.Imgt(region: fields[region], functionality: fields[functionality])
            genes.append(gene)
        }
        return genes.sorted { ($0.contig, $0.start) < ($1.contig, $1.start) }
    }

    /// A gene as the one block IMGT gives, for the gene track to draw, named
    /// for where it is from and what it is when it is not functional.
    public static func block(_ gene: Gene) -> Transcript {
        let state = ["ORF": " ORF", "P": " pseudogene"][gene.imgt?.functionality ?? ""] ?? ""
        return Transcript(geneId: gene.id, name: "IMGT" + state, biotype: gene.imgt?.region ?? "",
                          start: gene.start, end: gene.end, isForward: gene.isForward, isCanonical: true,
                          exons: [Exon(rank: 1, start: gene.start, end: gene.end, codingStart: 0, codingEnd: 0)])
    }

    /// Whether two names are one gene's, as IMGT writes TRAV14/DV4 and
    /// Ensembl TRAV14DV4.
    public static func sameName(_ a: String, _ b: String) -> Bool {
        a.replacingOccurrences(of: "/", with: "").uppercased() == b.replacingOccurrences(of: "/", with: "").uppercased()
    }
}
