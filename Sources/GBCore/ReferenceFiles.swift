import Foundation

/// Reference FASTAs and the index they need, found the same way everywhere.
public enum ReferenceFiles {
    /// Conventional folders under the resource root chosen by the user.
    public static func resourceDirectories(root: String) -> [String] {
            ["data/rna/ref_genome/38", "data/rna/ref_genome/37",
             "reference_genome/38", "reference_genome/37",
             "ref_genome/38", "ref_genome/37",
             // A DVC resources checkout keeps its references a level deeper,
             // and that is where an aligner index is most likely to already be.
             "pipeline-resources/reference_genome/38",
             "pipeline-resources/reference_genome/37",
             "pipeline-resources/reference_genome_rna/38",
             "pipeline-resources/reference_genome_rna/37"].map { root + "/" + $0 }
    }

    public static let suffixes = [".fasta", ".fa", ".fna"]

    /// The FASTAs in a folder, in name order.
    public static func fastas(in directory: String) -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory) else {
            return []
        }
        return entries
            .filter { name in suffixes.contains { name.hasSuffix($0) } }
            .sorted()
            .map { directory + "/" + $0 }
    }

    /// The first FASTA of a listing, such as a bucket folder's, in name
    /// order, whose .fai is listed beside it.
    public static func indexedFasta(in listing: [String]) -> String? {
        let listed = Set(listing)
        return listing.sorted().first { path in
            suffixes.contains { path.hasSuffix($0) } && listed.contains(path + ".fai")
        }
    }

    /// Files named with any of `suffixes` up to `depth` folders below `root`,
    /// for resources that sit apart from the references they go with.
    public static func files(endingWith suffixes: [String], under root: String, depth: Int) -> [String] {
        guard let walker = FileManager.default.enumerator(
            at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.path
        var found: [String] = []
        for case let url as URL in walker {
            if suffixes.contains(where: url.lastPathComponent.hasSuffix) { found.append(url.path) }
            // A folder deeper than that is not looked into.
            if walker.level > depth || url.path == library { walker.skipDescendants() }
        }
        return found.sorted()
    }

    /// A FASTA that is there with the .fai beside it that random access needs.
    public static func isIndexed(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
            && FileManager.default.fileExists(atPath: path + ".fai")
    }

    public static func contigLengths(ofIndexed path: String) -> [String: Int] {
        guard let text = try? String(contentsOfFile: path + ".fai", encoding: .utf8) else { return [:] }
        var lengths: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2)
            if fields.count > 1, let length = Int(fields[1]) { lengths[String(fields[0])] = length }
        }
        return lengths
    }
}
