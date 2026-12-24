import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// An IGV session: the .xml IGV desktop saves, of any version, and the .json
/// IGV-Web saves, as tools and people hand them out. REX takes what it can
/// show of one: its files, what it calls each, its genome, its loci, a
/// split for two, its regions of interest as lines, and how its alignment
/// track draws the reads. What IGV draws that REX does not is said, not
/// dropped quietly. REX saves its own sessions in the same .xml, with its
/// whole session in a <REX> element IGV passes over.
public struct IGVSession: Sendable, Equatable {
    /// A file the session opens, its path made whole: a relative one is taken
    /// from the session's own folder, as IGV takes it.
    public struct Resource: Sendable, Equatable {
        public var path: String
        public var index: String?
        /// What the session calls it, as IGV shows it beside its track.
        public var name: String?
        /// IGV's word for what it is, for a URL whose name does not say.
        public var type: String?

        public init(path: String, index: String? = nil, name: String? = nil, type: String? = nil) {
            self.path = path
            self.index = index
            self.name = name
            self.type = type
        }

        /// BAM or CRAM, VCF, BED, another table REX lays out as a track, or
        /// something REX does not read, as a bigWig.
        public enum Kind: Sendable { case alignments, variants, bed, table, other }

        public var kind: Kind {
            let name = String(path.prefix { $0 != "?" }).lowercased()
            func ends(_ endings: [String]) -> Bool {
                endings.contains { ending in [ending, ending + ".gz", ending + ".bgz"].contains { name.hasSuffix($0) } }
            }
            if ends([".bam", ".cram"]) { return .alignments }
            if ends([".vcf", ".bcf"]) { return .variants }
            if ends([".bed", ".bedpe"]) { return .bed }
            if ends(Self.tables) { return .table }
            if ends([".bw", ".bigwig", ".bb", ".bigbed", ".tdf", ".wig", ".genome"]) { return .other }
            switch type?.lowercased() {
            case "bam", "cram", "alignment": return .alignments
            case "vcf", "bcf", "variant": return .variants
            case "bed", "bedpe": return .bed
            case let type? where Self.tables.contains("." + type) || type == "annotation" || type == "seg" || type == "mut":
                return .table
            default: return .other
            }
        }

        /// Tables REX lays out as a track by their columns.
        static let tables = [".gff", ".gff3", ".gtf", ".narrowpeak", ".broadpeak", ".bedgraph", ".seg", ".maf",
                             ".mut", ".tsv", ".txt", ".csv"]
    }

    /// How the session's first alignment track draws its reads, in IGV
    /// desktop's words: EXPANDED, READ_STRAND, PAIR_ORIENTATION and the rest.
    public struct ReadLook: Sendable, Equatable {
        public var displayMode: String?
        public var colourBy: String?
        public var colourByTag: String?
        public var groupBy: String?
        public var groupByTag: String?
        public var viewPairs: Bool?

        public init() {}
    }

    /// A region of interest, counted from 0 with its end left out, as IGV
    /// keeps one.
    public struct Region: Sendable, Equatable {
        public var contig: String
        public var start: Int
        public var end: Int
        public var description: String?

        public init(contig: String, start: Int, end: Int, description: String? = nil) {
            self.contig = contig
            self.start = start
            self.end = end
            self.description = description
        }
    }

    /// The genome as IGV names it, an ID such as hg38, or a file.
    public var genome: String?
    /// Where it stands, as IGV writes it, counted from 1: a region, a gene, or
    /// several of either, apart by spaces.
    public var locus: String?
    public var resources: [Resource] = []
    public var look: ReadLook?
    public var regions: [Region] = []
    /// REX's own session, as JSON, where REX saved this one.
    public var rex: Data?
    /// The files it names with no path, by their name or their index's: a
    /// session one portal writes gives only a BAM's index, and IGV cannot
    /// open it either.
    public var withoutPath: [String] = []

    public init() {}

    public struct Unreadable: Error, CustomStringConvertible {
        public let description: String
    }

    /// IGV's genomes for the two builds REX keeps a reference for.
    public static let genomeBuilds: [String: Int] = [
        "hg38": 38, "hg38_1kg": 38, "grch38": 38, "38": 38, "hg38_no_alt": 38,
        "hg19": 37, "grch37": 37, "b37": 37, "1kg_v37": 37, "hs37d5": 37, "37": 37,
    ]

    /// Whether a file is an IGV session: XML with <Session> at its root, or
    /// <Global>, as IGV's older ones have and some tools still write, or
    /// IGV-Web's JSON, with tracks, a reference or a genome, and no tabs,
    /// which are REX's own.
    public static func isSession(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 4096)
        if isJSON(head) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return isWebSession(object)
        }
        var text = Substring(String(decoding: head, as: UTF8.self))
        // Past the declaration and any comments to the first element.
        while let open = text.firstIndex(of: "<") {
            text = text[text.index(after: open)...]
            if text.hasPrefix("?") || text.hasPrefix("!") { continue }
            return ["Session", "Global"].contains { root in
                text.hasPrefix(root) && text.dropFirst(root.count).first.map { $0.isWhitespace || $0 == ">" || $0 == "/" } == true
            }
        }
        return false
    }

    /// Whether a file's first character, past any spaces, opens XML.
    public static func isXML(_ data: Data) -> Bool { first(data) == UInt8(ascii: "<") }

    static func isJSON(_ data: Data) -> Bool { first(data) == UInt8(ascii: "{") }

    private static func first(_ data: Data) -> UInt8? {
        data.drop { $0 == 0xEF || $0 == 0xBB || $0 == 0xBF || $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }.first
    }

    /// IGV-Web's session: tracks, a reference or a genome, and none of REX's
    /// tabs.
    static func isWebSession(_ object: [String: Any]) -> Bool {
        object["tabs"] == nil && (object["tracks"] != nil || object["reference"] != nil || object["genome"] != nil)
    }

    public static func read(from path: String) throws -> IGVSession {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try parse(data, folder: (path as NSString).deletingLastPathComponent)
    }

    /// A session's XML or JSON, its relative paths taken from `folder`.
    public static func parse(_ data: Data, folder: String) throws -> IGVSession {
        var session = isJSON(data) ? try parseWeb(data, folder: folder) : try parseDesktop(data, folder: folder)
        session.genome = session.genome.map { genome(named: $0, folder: folder) }
        return session
    }

    private static func parseDesktop(_ data: Data, folder: String) throws -> IGVSession {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else {
            throw Unreadable(description: "It is not XML IGV can have written: "
                             + (parser.parserError.map { $0.localizedDescription } ?? "it could not be read"))
        }
        guard var session = reader.session else { throw Unreadable(description: "It holds no IGV <Session>.") }
        session.rex = reader.rex
        session.look = reader.look
        session.regions = reader.regions
        session.withoutPath = reader.withoutPath
        // IGV saves the loci it shows side by side as a gene list, in place
        // of a locus, each where its frame last stood, and opens them so.
        if let loci = reader.geneList, !loci.isEmpty { session.locus = loci.joined(separator: " ") }
        // A file the session does not name is called what its track is
        // called, its alignments' or its features', not its coverage's.
        session.resources = reader.resources.map { written in
            var resource = written
            resource.path = whole(written.path, from: folder)
            resource.index = written.index.map { whole($0, from: folder) }
            if resource.name?.isEmpty ?? true {
                resource.name = reader.tracks.first { track in
                    (track.id == written.path || whole(track.id, from: folder) == resource.path)
                        && !(track.name?.isEmpty ?? true)
                }?.name
            }
            return resource
        }
        return session
    }

    /// IGV-Web's session: its reference or genome, its locus or loci, its
    /// tracks by URL, and its regions of interest, alone or in sets.
    private static func parseWeb(_ data: Data, folder: String) throws -> IGVSession {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], isWebSession(object) else {
            throw Unreadable(description: "It is JSON, but no IGV-Web session: it has no tracks, reference or genome.")
        }
        var session = IGVSession()
        if let genome = object["genome"] as? String {
            session.genome = genome
        } else if let reference = object["reference"] as? [String: Any] {
            session.genome = (reference["id"] as? String) ?? (reference["fastaURL"] as? String)
        }
        if let locus = object["locus"] as? String {
            session.locus = locus
        } else if let loci = object["locus"] as? [String] {
            session.locus = loci.joined(separator: " ")
        }
        for track in object["tracks"] as? [[String: Any]] ?? [] {
            guard let url = (track["url"] as? String) ?? (track["path"] as? String), !url.isEmpty else { continue }
            let type = (track["format"] as? String) ?? (track["type"] as? String)
            let resource = Resource(path: whole(url, from: folder),
                                    index: (track["indexURL"] as? String).map { whole($0, from: folder) },
                                    name: track["name"] as? String, type: type)
            session.resources.append(resource)
            if resource.kind == .alignments, session.look == nil { session.look = webLook(track) }
        }
        for entry in object["roi"] as? [[String: Any]] ?? [] {
            // A set of regions, as newer IGV-Web keeps them, or one alone.
            for feature in entry["features"] as? [[String: Any]] ?? [entry] {
                guard let contig = feature["chr"] as? String, let start = number(feature["start"]),
                      let end = number(feature["end"]) else { continue }
                session.regions.append(Region(contig: contig, start: start, end: end,
                                              description: (feature["name"] as? String) ?? (entry["name"] as? String)))
            }
        }
        return session
    }

    /// Nil for a number too large to be a position, as the desktop's are read.
    private static func number(_ value: Any?) -> Int? {
        ((value as? Double) ?? (value as? String).flatMap { Double($0) }).flatMap { abs($0) < 1e12 ? Int($0) : nil }
    }

    /// An IGV-Web alignment track's look, in IGV desktop's words.
    private static func webLook(_ track: [String: Any]) -> ReadLook {
        var look = ReadLook()
        look.displayMode = (track["displayMode"] as? String)?.uppercased()
        func desktop(_ word: String) -> String {
            ["strand": "READ_STRAND", "firstofpairstrand": "FIRST_OF_PAIR_STRAND", "pairorientation": "PAIR_ORIENTATION",
             "insertsize": "INSERT_SIZE", "unexpectedpair": "UNEXPECTED_PAIR", "none": "NONE", "tag": "TAG"][word.lowercased()]
                ?? word.uppercased()
        }
        // colorBy as a word, "tag:HP", or {type, tag}.
        if let colour = track["colorBy"] as? [String: Any] {
            look.colourBy = (colour["type"] as? String).map(desktop)
            look.colourByTag = colour["tag"] as? String
        } else if let colour = track["colorBy"] as? String {
            let parts = colour.split(separator: ":", maxSplits: 1).map(String.init)
            look.colourBy = parts.first.map(desktop)
            if parts.count > 1 { look.colourByTag = parts[1] }
        }
        if let group = track["groupBy"] as? String {
            let parts = group.split(separator: ":", maxSplits: 1).map(String.init)
            look.groupBy = parts.first.map(desktop).map { $0 == "READ_STRAND" ? "STRAND" : $0 }
            if parts.count > 1 { look.groupByTag = parts[1] }
        }
        look.viewPairs = track["viewAsPairs"] as? Bool
        return look
    }

    /// The genome as REX takes it: an IGV genome .json read for its ID, or
    /// its FASTA where REX does not know the ID; a FASTA or other file from
    /// the session's folder, as IGV finds one; an ID, or a URL, as written.
    private static func genome(named genome: String, folder: String) -> String {
        guard !genome.contains("://") else { return genome }
        guard genome.lowercased().hasSuffix(".json") else {
            let looksLikeFile = genome.contains("/") || genome.contains("\\")
                || fastaEndings.contains { genome.lowercased().hasSuffix($0) }
            return looksLikeFile ? whole(genome, from: folder) : genome
        }
        let path = whole(genome, from: folder)
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return genome }
        if let id = object["id"] as? String, genomeBuilds[id.lowercased()] != nil { return id }
        if let fasta = object["fastaURL"] as? String {
            return whole(fasta, from: (path as NSString).deletingLastPathComponent)
        }
        return genome
    }

    /// A path as it can be opened: a URL or a whole path as it is, a file://
    /// URL as its path, and any other from the session's folder, with a
    /// Windows session's backslashes read as slashes; one starting ~ is
    /// taken from the home folder where the session's folder has nothing by
    /// that name, as IGV takes it.
    static func whole(_ written: String, from folder: String) -> String {
        var path = written.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.lowercased().hasPrefix("file://") { return URL(string: path)?.path ?? path }
        if path.hasPrefix("/") || path.contains("://") { return path }
        if path.contains("\\") { path = path.replacingOccurrences(of: "\\", with: "/") }
        let beside = URL(fileURLWithPath: folder).appendingPathComponent(path).standardizedFileURL.path
        if path.hasPrefix("~"), !FileManager.default.fileExists(atPath: beside) {
            let home = (path as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: home) { return home }
        }
        return beside
    }

    /// The endings of a FASTA, as a session's genome can name one.
    static let fastaEndings = [".fa", ".fasta", ".fna", ".fa.gz", ".fasta.gz", ".fna.gz"]

    /// Its loci, apart by spaces, but for IGV's whole genome, All.
    public var loci: [String] {
        (locus ?? "").split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.lowercased() != "all" }
    }

    /// What REX view opens of it: its BAMs, CRAMs and VCFs with their indexes,
    /// at its first locus and its second beside it, on its genome's build,
    /// against its genome when that is a FASTA, its regions of interest as
    /// lines, and its reads drawn as its alignment track drew them, as far
    /// as REX draws reads that way.
    public var viewRequest: ViewRequest {
        var request = ViewRequest()
        for resource in resources where resource.kind == .alignments || resource.kind == .variants {
            request.files.append(resource.path)
            if let index = resource.index { request.indexes[resource.path] = index }
        }
        if let genome = genome?.trimmingCharacters(in: .whitespaces), !genome.isEmpty {
            let name = genome.lowercased()
            if Self.fastaEndings.contains(where: { name.hasSuffix($0) }) {
                request.reference = genome
            } else {
                request.build = Self.genomeBuilds[name]
            }
        }
        request.locus = loci.first
        request.compare = loci.count > 1 ? loci[1] : nil
        if let look {
            request.rowHeight = look.displayMode.flatMap { Self.rowHeights[$0.uppercased()] }
            request.colourBy = look.colourBy.flatMap { Self.colours[$0.uppercased()] }
            request.groupBy = look.groupBy.flatMap { Self.groups[$0.uppercased()] }
            request.viewAsPairs = look.viewPairs
        }
        let lines = regions.flatMap { region in
            ["\(region.contig):\(region.start + 1)"] + (region.end - region.start > 1 ? ["\(region.contig):\(region.end)"] : [])
        }
        request.lines = lines.isEmpty ? nil : lines
        return request
    }

    /// IGV's display modes, colour options and groupings, as REX view names
    /// REX's own.
    static let rowHeights = ["EXPANDED": "expanded", "FULL": "expanded", "COLLAPSED": "collapsed",
                             "SQUISHED": "squished"]
    static let colours = ["READ_STRAND": "strand", "FIRST_OF_PAIR_STRAND": "fragment", "INSERT_SIZE": "insert",
                          "UNEXPECTED_PAIR": "insert", "PAIR_ORIENTATION": "orientation", "NONE": "none"]
    static let groups: [String: ReadRules.GroupKey] = ["STRAND": .strand, "PAIR_ORIENTATION": .pairOrientation,
                                                       "NONE": ReadRules.GroupKey.none]

    /// The BEDs and tables it opens, each a track of its own.
    public var featureTracks: [Resource] { resources.filter { $0.kind == .bed || $0.kind == .table } }
    /// What REX does not read, such as a bigWig, a TDF or a wig.
    public var skipped: [Resource] { resources.filter { $0.kind == .other } }
    /// What the session calls each file, by its path.
    public var names: [String: String] {
        Dictionary(resources.compactMap { resource in resource.name.map { (resource.path, $0) } }) { first, _ in first }
    }

    /// What it asks of the reads that REX does not draw, in IGV's words, and
    /// its loci past the two REX shows side by side.
    public var notShown: [String] {
        var said: [String] = []
        if let look {
            if let colour = look.colourBy, Self.colours[colour.uppercased()] == nil {
                said.append("colour by " + colour.lowercased().replacingOccurrences(of: "_", with: " ")
                            + (look.colourByTag.map { " \($0)" } ?? ""))
            }
            if let group = look.groupBy, Self.groups[group.uppercased()] == nil {
                said.append("group by " + group.lowercased().replacingOccurrences(of: "_", with: " ")
                            + (look.groupByTag.map { " \($0)" } ?? ""))
            }
        }
        if loci.count > 2 { said.append("loci past the second: " + loci.dropFirst(2).joined(separator: ", ")) }
        return said
    }

    /// Reads the elements REX takes, as IGV 2.16 reads them: the session, its
    /// resources, old or new, the tracks that name them and draw the reads,
    /// its regions, its gene list, and REX's own part. The root is <Session>
    /// or <Global> as written, every element under it by its name in any
    /// case, and a blank value is none.
    private final class Reader: NSObject, XMLParserDelegate {
        var session: IGVSession?
        var resources: [Resource] = []
        var tracks: [(id: String, name: String?)] = []
        var look: ReadLook?
        var regions: [Region] = []
        var rex: Data?
        var withoutPath: [String] = []
        /// The loci of IGV's gene list, each where its frame stood, else as
        /// the list names them; nil where the session has none.
        var geneList: [String]?
        private var inREX = false
        private var inGeneList = false
        private var geneListText = ""
        private var frames: [String] = []
        /// The alignment track being read, its look taken while it is open.
        private var alignmentTrack: ReadLook?

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            if inREX { rex?.append(block) }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inREX {
                rex?.append(Data(string.utf8))
            } else if inGeneList {
                geneListText += string
            }
        }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            if session == nil, element == "Session" || element == "Global" {
                var made = IGVSession()
                made.genome = given(attributes["genome"])
                made.locus = given(attributes["locus"])
                session = made
                return
            }
            switch element.lowercased() {
            case "resource":
                resource(path: given(attributes["path"]), name: given(attributes["name"]) ?? given(attributes["label"]),
                         attributes)
            case "datafile":
                // IGV's oldest kind names its file by name.
                resource(path: given(attributes["name"]) ?? given(attributes["path"]), name: nil, attributes)
            case "track", "datatrack":
                guard let id = given(attributes["id"]) else { return }
                tracks.append((id, given(attributes["name"])))
                if look == nil, attributes["clazz"]?.hasSuffix("AlignmentTrack") == true {
                    var track = ReadLook()
                    track.displayMode = given(attributes["displayMode"])
                    alignmentTrack = track
                }
            case "renderoptions":
                guard alignmentTrack != nil else { return }
                alignmentTrack?.colourBy = given(attributes["colorOption"])
                alignmentTrack?.colourByTag = given(attributes["colorByTag"])
                alignmentTrack?.groupBy = given(attributes["groupByOption"])
                alignmentTrack?.groupByTag = given(attributes["groupByTag"])
                alignmentTrack?.viewPairs = given(attributes["viewPairs"]).map { $0.lowercased() == "true" }
            case "region", "regionofinterest":
                // IGV's own is <Region>; REX wrote <RegionOfInterest> before.
                guard let contig = given(attributes["chromosome"]), let start = coordinate(attributes["start"]),
                      let end = coordinate(attributes["end"]) else { return }
                regions.append(Region(contig: contig, start: start, end: end, description: given(attributes["description"])))
            case "genelist":
                inGeneList = true
                geneListText = ""
                frames = []
            case "frame" where inGeneList:
                // Where a frame stood, from 0, its numbers as IGV writes them,
                // 7668000.0 or 1.2345678E7.
                guard let contig = given(attributes["chr"]), let start = coordinate(attributes["start"]),
                      let end = coordinate(attributes["end"]), end > start else { return }
                frames.append("\(contig):\(start + 1)-\(end)")
            case "rex" where rex == nil:
                inREX = true
                rex = Data()
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            switch element.lowercased() {
            case "rex":
                inREX = false
            case "track", "datatrack":
                if let track = alignmentTrack { look = track }
                alignmentTrack = nil
            case "genelist":
                inGeneList = false
                geneList = frames.isEmpty ? geneListText.split(whereSeparator: \.isWhitespace).map(String.init) : frames
            default:
                break
            }
        }

        /// A file as IGV reads one: by its path alone, never by its url,
        /// which is a link IGV gives its features; with an old writer's type
        /// "local" saying nothing of what it is. One with no path is named,
        /// by what it is called or by its index, which IGV cannot open
        /// either; a signed index's query is a credential, and left out.
        private func resource(path: String?, name: String?, _ attributes: [String: String]) {
            let index = given(attributes["index"])
            guard let path else {
                if let said = name ?? index.flatMap({ URL(string: $0)?.lastPathComponent }) { withoutPath.append(said) }
                return
            }
            let type = given(attributes["type"]).flatMap { $0.lowercased() == "local" ? nil : $0 }
            resources.append(Resource(path: path, index: index, name: name, type: type))
        }

        private func given(_ value: String?) -> String? {
            value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }

        private func coordinate(_ value: String?) -> Int? {
            guard let text = given(value)?.replacingOccurrences(of: ",", with: ""), let number = Double(text),
                  number.isFinite, abs(number) < 1e12 else { return nil }
            return Int(number)
        }
    }
}

// MARK: - Writing

extension IGVSession {
    /// A REX session as IGV's .xml: the tab in front as IGV opens it, its
    /// BAMs, CRAMs, VCFs and BEDs each by the name REX shows, at its place, a
    /// split as IGV's loci side by side, on its genome, its reads drawn as
    /// REX draws them as far as IGV has the same, and its lines as regions of
    /// interest; and the whole session as REX keeps it, in a <REX> element
    /// IGV passes over.
    static func xml(for session: Session, folder: String) throws -> Data {
        let front = session.tabs.indices.contains(session.activeTab) ? session.tabs[session.activeTab] : session.tabs.first
        var head: [(String, String)] = []
        if let front, let genome = genome(of: front) { head.append(("genome", genome)) }
        if let locus = front?.locus {
            head.append(("locus", ([locus] + [front?.compare].compactMap { $0 }).map(written).joined(separator: " ")))
        }
        head.append(("version", "8"))
        var lines = [#"<?xml version="1.0" encoding="UTF-8" standalone="no"?>"#, "<Session \(attributes(head))>",
                     "    <Resources>"]
        let found = front.map { resources(of: $0, folder: folder) } ?? []
        for resource in found {
            var pairs = [("path", resource.path)]
            if let index = resource.index { pairs.append(("index", index)) }
            if let name = resource.name, !name.isEmpty { pairs.append(("name", name)) }
            if let type = resource.type { pairs.append(("type", type)) }
            lines.append("        <Resource \(attributes(pairs))/>")
        }
        lines.append("    </Resources>")
        if let front {
            lines += panels(for: front, resources: found)
            lines += regions(of: front)
        }
        // A CDATA section ends at ]]>, so one in the JSON is split across two.
        let json = String(decoding: try session.json(), as: UTF8.self).replacingOccurrences(of: "]]>", with: "]]]]><![CDATA[>")
        lines.append("    <REX version=\"\(session.version)\"><![CDATA[")
        lines.append(json)
        lines.append("]]></REX>")
        lines.append("</Session>")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// Each BAM's coverage and alignment tracks, as IGV names them, its
    /// reads drawn as REX draws them where IGV has the same, and every other
    /// track IGV is to show, in the panel IGV gives it: IGV 2.16 shows only
    /// the tracks a session's panels name, the genome's own among them.
    private static func panels(for tab: Session.Tab, resources: [Resource]) -> [String] {
        let bams = resources.filter { $0.kind == .alignments }
        guard !bams.isEmpty else { return [] }
        var mode: String?
        if let points = tab.display.rowHeight.flatMap(Double.init) {
            mode = points >= 13 ? "EXPANDED" : (points > 4 ? "COLLAPSED" : "SQUISHED")
        }
        var options: [(String, String)] = []
        let colours = ["strand": "READ_STRAND", "fragmentStrand": "FIRST_OF_PAIR_STRAND", "insertSize": "INSERT_SIZE",
                       "pairOrientation": "PAIR_ORIENTATION", "none": "NONE"]
        if let colour = tab.display.colourBy.flatMap({ colours[$0] }) { options.append(("colorOption", colour)) }
        let groups: [ReadRules.GroupKey: String] = [.strand: "STRAND", .pairOrientation: "PAIR_ORIENTATION", .none: "NONE"]
        if let group = groups[tab.rules.groupBy] { options.append(("groupByOption", group)) }
        if let pairs = tab.display.pairs { options.append(("viewPairs", pairs ? "true" : "false")) }
        var lines = ["    <Panel name=\"DataPanel\">"]
        for bam in bams {
            let name = bam.name ?? (String(bam.path.prefix { $0 != "?" }) as NSString).lastPathComponent
            let coverage = [("clazz", "org.broad.igv.sam.CoverageTrack"), ("id", bam.path + "_coverage"),
                            ("name", name + " Coverage")]
            lines.append("        <Track \(attributes(coverage))/>")
            var track = [("clazz", "org.broad.igv.sam.AlignmentTrack"), ("id", bam.path), ("name", name)]
            if let mode { track.append(("displayMode", mode)) }
            lines.append("        <Track \(attributes(track))>")
            lines.append("            <RenderOptions \(attributes(options))/>")
            lines.append("        </Track>")
        }
        // IGV's annotations go with its genes, VCFs and the rest with the
        // reads, each by the name REX shows, else the one IGV gives it.
        func annotation(_ resource: Resource) -> Bool {
            let name = String(resource.path.prefix { $0 != "?" }).lowercased()
            return [".bed", ".gff", ".gff3", ".gtf"].contains { name.hasSuffix($0) || name.hasSuffix($0 + ".gz") }
        }
        func track(_ clazz: String, _ resource: Resource) -> String {
            var pairs = [("clazz", clazz), ("id", resource.path)]
            if let name = resource.name, !name.isEmpty { pairs.append(("name", name)) }
            return "        <Track \(attributes(pairs))/>"
        }
        let others = resources.filter { $0.kind != .alignments && $0.kind != .other }
        for resource in others where !annotation(resource) {
            lines.append(track(resource.kind == .variants ? "org.broad.igv.variant.VariantTrack"
                                                          : "org.broad.igv.track.DataSourceTrack", resource))
        }
        lines.append("    </Panel>")
        // The reference's bases, and its genes by the ID IGV gives them for
        // hg38 and hg19, each keeping the name IGV gives it.
        lines.append("    <Panel name=\"FeaturePanel\">")
        lines.append("        <Track \(attributes([("clazz", "org.broad.igv.track.SequenceTrack"), ("id", "Reference sequence")]))/>")
        if let genome = genome(of: tab), ["hg38", "hg19"].contains(genome) {
            lines.append("        <Track \(attributes([("clazz", "org.broad.igv.track.FeatureTrack"), ("id", genome + "_genes")]))/>")
        }
        for resource in others where annotation(resource) {
            lines.append(track("org.broad.igv.track.FeatureTrack", resource))
        }
        lines.append("    </Panel>")
        return lines
    }

    /// Its lines, each a region of interest one base long, in IGV's <Region>.
    private static func regions(of tab: Session.Tab) -> [String] {
        guard !tab.markers.isEmpty else { return [] }
        return ["    <Regions>"] + tab.markers.map { marker in
            let region = [("chromosome", marker.contig), ("start", "\(marker.position)"),
                          ("end", "\(marker.position + 1)")]
            return "        <Region \(attributes(region))/>"
        } + ["    </Regions>"]
    }

    /// The genome as IGV names it: hg38 or hg19 for the build, which IGV
    /// fetches on any machine, else the reference FASTA itself.
    private static func genome(of tab: Session.Tab) -> String? {
        switch tab.build {
        case 38: return "hg38"
        case 37: return "hg19"
        default: return tab.reference?.path
        }
    }

    /// A locus as IGV writes it, counted from 1.
    private static func written(_ locus: Locus) -> String { "\(locus.contig):\(locus.start + 1)-\(locus.end)" }

    /// The files IGV can open, in REX's order: a file in the session's folder
    /// or under it by its place from there, as IGV reads a relative path, so
    /// the folder can move with it; any other whole, a URL as it is. An
    /// index named apart is written whole, as IGV takes an index's path as
    /// it is, never from the session's folder.
    private static func resources(of tab: Session.Tab, folder: String) -> [Resource] {
        func placed(_ path: String) -> String {
            guard let relative = Session.relative(path, from: folder), !relative.hasPrefix("..") else { return path }
            return relative
        }
        func ends(_ path: String, _ endings: [String]) -> Bool {
            let name = String(path.prefix { $0 != "?" }).lowercased()
            return endings.contains { name.hasSuffix($0) }
        }
        var found = tab.bams.map { bam in
            Resource(path: placed(bam.path), index: bam.index, name: bam.name,
                     type: ends(bam.path, [".cram"]) ? "cram" : "bam")
        }
        found += tab.variants.map { Resource(path: placed($0.path), index: $0.index, name: $0.name, type: "vcf") }
        // BEDs and the tables IGV lays out itself, GFF, seg and the rest; a
        // TSV laid out by its columns in REX stays in REX's part.
        for table in tab.tables {
            let resource = Resource(path: table.file.path, name: table.name)
            let readByIGV = resource.kind == .bed
                || (resource.kind == .table && !ends(table.file.path, [".tsv", ".txt", ".csv", ".tsv.gz", ".txt.gz", ".csv.gz"]))
            guard readByIGV else { continue }
            // A BEDPE is IGV's own kind, not a BED.
            found.append(Resource(path: placed(table.file.path), name: table.name,
                                  type: resource.kind == .bed && !ends(table.file.path, [".bedpe", ".bedpe.gz"]) ? "bed" : nil))
        }
        return found
    }

    private static func attributes(_ pairs: [(String, String)]) -> String {
        pairs.map { "\($0.0)=\"\(escaped($0.1))\"" }.joined(separator: " ")
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
