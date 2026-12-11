import Foundation

/// How two files' names for one contig can differ: chr in front or not, and the mitochondrion as MT, M or chrM.
public enum ContigNames {
    public static func spellings(of name: String) -> [String] {
        let bare = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        var names = [name, name.hasPrefix("chr") ? bare : "chr" + name]
        if bare == "M" || bare == "MT" { names += ["chrM", "MT", "M"] }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    public static func chromosome(_ name: String) -> Int? {
        let bare = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        if let number = Int(bare), (1...22).contains(number) { return number }
        return bare == "X" ? 23 : bare == "Y" ? 24 : nil
    }

    public static func match(_ name: String, length: Int, in lengthOf: (String) -> Int?) -> String? {
        spellings(of: name).first { lengthOf($0) == length }
    }

    public static func agree(_ contigs: [(name: String, length: Int)], with lengthOf: (String) -> Int?) -> Bool {
        var agreeing = 0
        var disagreeing = 0
        for contig in contigs {
            let lengths = spellings(of: contig.name).compactMap(lengthOf)
            if lengths.contains(contig.length) {
                agreeing += contig.length
            } else if !lengths.isEmpty {
                disagreeing += contig.length
            }
        }
        return agreeing > disagreeing
    }
}
