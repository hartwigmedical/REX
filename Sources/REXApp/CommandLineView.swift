import Foundation
import GBCore

/// `REX view`: REX opened at a BAM, a place and a way of showing its reads,
/// from a terminal or a script, as IGV's command line opens one.
///
/// The command writes what it is asked into REX's own folder, hands that to
/// the REX of its own app bundle through macOS, running or not, and returns
/// at once. REX opens it in a tab of its own, or goes there in the tab that
/// shows those BAMs already. igv.sh's arguments work as they are.
enum CommandLineView {
    static let usage = """
        Usage: REX view <bam or cram>... [<locus>] [options]

        Opens the BAMs in REX at the locus, in a tab of their own, and starts REX
        if it is not running. A tab showing those BAMs already goes to the locus
        instead. A VCF opens as a track. Files are named apart or with commas, as
        a.bam,b.bam, and positions count from 1. The options change what they
        name, in every tab, and the rest stays as set in REX.

          <locus>, -l <locus>      a region, chr17:7,668,000-7,688,000, a position,
                                   chr17:7675088, or a gene, TP53
          -i, --index <index>,...  each file's index in turn, where it is not beside
                                   the file
          -g, --genome <genome>    hg38 or hg19, as GRCh38, 38, GRCh37, b37 or 37,
                                   Problems saying so if the reads are on the other;
                                   or a FASTA with its .fai, as the reference
          --sort <key>             start, strand, fragment, clip, orientation, junction,
                                   base, mapq, insert, or a tag, as tag:HP; base at a
                                   position sorts on that base and pins a line on it
          --line <[chr:]position>  pin a line on a base
          --group <key>            none, junction, clips, strand or orientation
          --colour-by <scheme>     none, strand, fragment, insert, orientation or group;
                                   fragment is R1's strand for both mates
          --shade-by <shade>       none, mapq, reads greyer and fainter as MAPQ
                                   falls, or mapq-low, as it rises
          --mapq <n>               leave out reads below this MAPQ
          --shade-mapq <on|off>    as --shade-by mapq or none, for older scripts
          --rule "<when> | <colour>"
                                   colour the reads an expression picks, as a Filter
                                   panel rule does, as --rule "mapq < 20 | orange"
          --duplicates             show duplicates
          --pairs                  view as pairs

        As igv.sh takes them:
          REX view -g hg38 -l chr17:7675038-7675138 -i reads.bam.bai reads.bam

        From Python:
          subprocess.run(["/Applications/REX.app/Contents/MacOS/REX", "view", "tumour.bam",
                          "chr17:7675088", "--sort", "base", "--shade-by", "mapq"], check=True)
        """

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// Each choice by the short name the tours use too.
    static let colours: [String: ViewSettings.ColourBy] = [
        "none": .none, "strand": .strand, "fragment": .fragmentStrand, "insert": .insertSize,
        "orientation": .pairOrientation, "group": .group, "consensus": .consensus,
    ]
    static let shades: [String: ViewSettings.ShadeBy] = [
        "none": .none, "mapq": .mappingQuality, "mapq-low": .mappingQualityLow,
    ]
    static let sorts: [String: ReadRules.SortKey] = [
        "start": .start, "strand": .strand, "fragment": .fragmentStrand, "clip": .softClip,
        "orientation": .pairOrientation,
        "junction": .junction, "base": .base, "mapq": .mappingQuality, "insert": .insertSize,
    ]
    static let groups: [String: ReadRules.GroupKey] = [
        "none": .none, "junction": .junction, "clips": .clips, "strand": .strand, "orientation": .pairOrientation,
    ]

    /// igv.sh's genomes for the two builds REX keeps a reference for.
    private static let builds = IGVSession.genomeBuilds

    private static let alignments = [".bam", ".cram"]
    private static let variants = [".vcf", ".vcf.gz", ".vcf.bgz", ".bcf"]
    private static let indexes = [".bai", ".csi", ".crai", ".tbi"]
    private static let fastas = [".fa", ".fasta", ".fna", ".fa.gz", ".fasta.gz", ".fna.gz"]

    /// Whether a file opens as a variant track rather than as reads.
    static func isVariants(_ file: String) -> Bool { ends(file, with: variants) }

    /// Runs `REX view` when the arguments ask for it, and gives its exit
    /// status; nil for the app itself.
    static func runIfAsked(_ arguments: [String]) -> Int32? {
        guard arguments.count > 1 else { return nil }
        // REX --help says what the command does, rather than opening the app.
        if ["--help", "-h", "help"].contains(arguments[1]) {
            print(usage)
            return 0
        }
        guard arguments[1] == "view" else { return nil }
        let words = Array(arguments.dropFirst(2))
        if words.isEmpty || words.contains("--help") || words.contains("-h") {
            print(usage)
            return words.isEmpty ? 2 : 0
        }
        do {
            let request = try parse(words, in: FileManager.default.currentDirectoryPath)
            // This bundle, not whichever REX macOS finds first: a PROD build
            // and a release can sit side by side.
            let app = Bundle.main.bundleURL
            guard app.pathExtension == "app" else {
                throw Failure("run it from inside REX.app, as /Applications/REX.app/Contents/MacOS/REX view")
            }
            try FileManager.default.createDirectory(at: ViewRequest.folder, withIntermediateDirectories: true)
            let file = ViewRequest.folder.appendingPathComponent(UUID().uuidString + "." + ViewRequest.fileExtension)
            try request.write(to: file.path)
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-a", app.path, file.path]
            try open.run()
            open.waitUntilExit()
            guard open.terminationStatus == 0 else {
                try? FileManager.default.removeItem(at: file)
                throw Failure("macOS could not hand the view to \(app.lastPathComponent)")
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("REX view: \(error)\n".utf8))
            return 1
        }
    }

    /// The request the words make, a file's path found from `folder`, where
    /// the command was run.
    static func parse(_ words: [String], in folder: String,
                      exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> ViewRequest {
        var request = ViewRequest()
        var indexPaths: [String] = []
        var rest = words[...]
        func value(of option: String) throws -> String {
            guard let next = rest.popFirst() else { throw Failure("\(option) needs a value") }
            return next
        }
        func names<Value>(_ map: [String: Value]) -> String { map.keys.sorted().joined(separator: ", ") }

        while let word = rest.popFirst() {
            switch word {
            case "-l":
                let locus = try value(of: word).trimmingCharacters(in: .whitespaces)
                guard request.locus == nil, !locus.contains(where: \.isWhitespace) else {
                    throw Failure("one locus at a time, not \([request.locus, locus].compactMap { $0 }.joined(separator: " and "))")
                }
                request.locus = locus
            case "-i", "--index":
                for index in list(try value(of: word), of: indexes) {
                    let remote = BamReader.isRemote(index)
                    let path = remote ? index : wholePath(index, in: folder)
                    guard remote || exists(path) else { throw Failure("there is no index at \(path)") }
                    indexPaths.append(path)
                }
            case "-g", "--genome":
                let genome = try value(of: word)
                if let build = builds[genome.lowercased()] {
                    request.build = build
                } else if ends(genome, with: fastas), !BamReader.isRemote(genome) {
                    let path = wholePath(genome, in: folder)
                    guard exists(path) else { throw Failure("there is no FASTA at \(path)") }
                    guard exists(path + ".fai") else { throw Failure("\(path) has no .fai: samtools faidx makes one") }
                    request.reference = path
                } else {
                    throw Failure("-g takes hg38 or hg19, or a FASTA on this Mac with its .fai, not \(genome)")
                }
            case "--sort":
                let name = try value(of: word)
                if name.hasPrefix("tag:") {
                    let tag = String(name.dropFirst(4))
                    guard ReadRules.isTag(tag) else { throw Failure("--sort tag: takes a two letter tag, as tag:HP") }
                    request.sortKey = .tag
                    request.sortTag = tag
                } else {
                    guard let key = sorts[name] else { throw Failure("--sort takes \(names(sorts)) or tag:HP, not \(name)") }
                    request.sortKey = key
                }
            case "--group":
                let name = try value(of: word)
                guard let key = groups[name] else { throw Failure("--group takes \(names(groups)), not \(name)") }
                request.groupBy = key
            case "--colour-by", "--color-by":
                let name = try value(of: word)
                // mapq was a colour until Shade by took it: the strand colours,
                // shaded, for older scripts.
                guard colours[name] != nil || name == "mapq" else {
                    throw Failure("--colour-by takes \(names(colours)), not \(name)")
                }
                request.colourBy = name == "mapq" ? "strand" : name
                if name == "mapq", !words.contains("--shade-by") { request.shadeBy = "mapq" }
            case "--shade-by":
                let name = try value(of: word)
                guard shades[name] != nil else { throw Failure("--shade-by takes \(names(shades)), not \(name)") }
                request.shadeBy = name
            case "--mapq":
                let text = try value(of: word)
                guard let mapq = Int(text), (0...255).contains(mapq) else { throw Failure("--mapq takes 0 to 255, not \(text)") }
                request.minimumMappingQuality = mapq
            case "--shade-mapq":
                let text = try value(of: word)
                guard text == "on" || text == "off" else { throw Failure("--shade-mapq takes on or off, not \(text)") }
                // A --shade-by given as well, before or after, is the one that
                // counts.
                if !words.contains("--shade-by") { request.shadeBy = text == "on" ? "mapq" : "none" }
            case "--rule":
                let text = try value(of: word)
                let halves = text.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                var rule = ReadRules.TagRule()
                rule.whenExpression = halves.first ?? ""
                rule.colourExpression = halves.count > 1 ? halves[1] : ""
                guard rule.usesExpressions else { throw Failure("--rule takes \"<when> | <colour>\", as \"mapq < 20 | orange\"") }
                if let problem = rule.expressionProblem { throw Failure("--rule \(text): \(problem)") }
                request.tagRules = (request.tagRules ?? []) + [rule]
            case "--line":
                request.line = try value(of: word)
            case "--duplicates":
                request.showsDuplicates = true
            case "--pairs":
                request.viewAsPairs = true
            default:
                guard !word.hasPrefix("-") else { throw Failure("there is no option \(word): REX view --help lists them") }
                for piece in list(word, of: alignments + variants) {
                    if let file = try file(piece, in: folder, exists: exists) {
                        request.files.append(file)
                    } else if let locus = request.locus {
                        throw Failure("one locus at a time, not \(locus) and \(piece)")
                    } else {
                        request.locus = piece
                    }
                }
            }
        }
        guard !request.files.isEmpty else { throw Failure("name a BAM or CRAM to open") }
        guard indexPaths.count <= request.files.count else {
            throw Failure("more indexes than files: -i takes each file's index in turn")
        }
        for (file, index) in zip(request.files, indexPaths) { request.indexes[file] = index }
        try placeLine(&request)
        return request
    }

    /// A word as a file to open, by its whole path, or nil for the locus.
    private static func file(_ word: String, in folder: String, exists: (String) -> Bool) throws -> String? {
        guard ends(word, with: alignments + variants) else { return nil }
        // A signed URL is refused as the request is written.
        if BamReader.isRemote(word) { return word }
        let path = wholePath(word, in: folder)
        guard exists(path) else { throw Failure("there is no file at \(path)") }
        return path
    }

    /// A path from `folder`, where the command was run, made whole.
    private static func wholePath(_ word: String, in folder: String) -> String {
        URL(fileURLWithPath: word, relativeTo: URL(fileURLWithPath: folder, isDirectory: true)).standardizedFileURL.path
    }

    /// Whether a word names a file with one of these endings, before any query.
    private static func ends(_ word: String, with endings: [String]) -> Bool {
        let name = String(word.prefix { $0 != "?" }).lowercased()
        return endings.contains(where: name.hasSuffix)
    }

    /// The files a word names, several with commas as igv.sh takes them,
    /// a.bam,b.bam: split only when every piece names one, so a region keeps
    /// its commas.
    private static func list(_ word: String, of endings: [String]) -> [String] {
        let pieces = word.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        return pieces.count > 1 && pieces.allSatisfy({ ends($0, with: endings) }) ? pieces : [word]
    }

    /// A line given as a position alone goes on the locus's contig. Sorting
    /// by base at a position pins one there, as Sort by Base Here does.
    private static func placeLine(_ request: inout ViewRequest) throws {
        guard let line = request.line?.replacingOccurrences(of: ",", with: "") else {
            if request.sortKey == .base, let locus = request.locus, let at = onePosition(locus) {
                request.line = "\(at.contig):\(at.position)"
            }
            return
        }
        if let at = onePosition(line) {
            request.line = "\(at.contig):\(at.position)"
        } else if let position = Int(line), position > 0 {
            guard let contig = request.locus.flatMap(contigOf) else {
                throw Failure("--line takes chr:position where the locus names no contig, as a gene does")
            }
            request.line = "\(contig):\(position)"
        } else {
            throw Failure("--line takes a position, as chr17:7675088 or 7675088, not \(line)")
        }
    }

    /// The contig a region or a position names, chr17 in chr17:7675088.
    private static func contigOf(_ locus: String) -> String? {
        guard let colon = locus.lastIndex(of: ":"), colon > locus.startIndex else { return nil }
        return String(locus[..<colon])
    }

    /// The contig and base of a locus that is one position, chr17:7,675,088.
    private static func onePosition(_ locus: String) -> (contig: String, position: Int)? {
        guard let contig = contigOf(locus), let colon = locus.lastIndex(of: ":"),
              let base = Int(locus[locus.index(after: colon)...].replacingOccurrences(of: ",", with: "")),
              base > 0 else { return nil }
        return (contig, base)
    }
}
