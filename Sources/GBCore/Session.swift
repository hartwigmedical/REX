import Foundation

/// A REX session: the tabs open, each with its files, where it stood and how
/// it drew its reads, so a view can be put away and opened again, here or on
/// another Mac. Saved as an IGV session's .xml, which IGV opens on any
/// platform as the tab in front, with REX's whole session inside it as JSON,
/// in a part IGV passes over. A .rexsession, the JSON alone, as REX wrote
/// before, still opens.
///
/// It holds what is on screen, not what REX knows of the machine: the theme,
/// the coordinate base and the aligner are Settings, and stay the person's own
/// when they open a session someone else saved. A signed URL is never written,
/// since its signature is a credential.
///
/// Every field is optional on the way in, as Settings are. A session saved by
/// an older REX lacks the newer fields, and one value that cannot be read
/// takes its default rather than losing the rest.
public struct Session: Sendable, Equatable, Codable {
    /// The JSON alone, as REX saved a session before, and keeps its own
    /// last session.
    public static let fileExtension = "rexsession"
    /// What Save Session writes: an IGV session with REX's part inside.
    public static let sharedExtension = "xml"
    /// Raised only for a change an older REX would read wrongly.
    public static let currentVersion = 1

    public var version = Session.currentVersion
    /// The tab in front, from 0.
    public var activeTab = 0
    public var tabs: [Tab] = []

    public init(activeTab: Int = 0, tabs: [Tab] = []) {
        self.activeTab = activeTab
        self.tabs = tabs
    }

    /// One tab: its files, top to bottom, and everything that puts it back as
    /// it was.
    public struct Tab: Sendable, Equatable, Codable {
        /// The BAMs and CRAMs, in the order they were asked for.
        public var bams: [File] = []
        public var reference: File?
        /// Where the view stood, and the split's right half, counted from 0
        /// with the end left out, as BED counts.
        public var locus: Locus?
        public var compare: Locus?
        /// The share of the width the left half took.
        public var compareSplit: Double?
        public var variants: [File] = []
        public var tables: [Table] = []
        public var fusions: File?
        /// The structural variant or fusion opened from its table.
        public var structuralVariant: Event?
        public var fusion: Event?
        public var markers: [Marker] = []
        /// The tracks top to bottom, each by a name that outlives the run:
        /// `coverage 0` and `alignments 0` for the first BAM, `variants 0`
        /// for the first VCF, `table 0`, `sequence` and `genes`.
        public var tracks: [String] = []
        /// Heights dragged, and how the read tracks share the rest, by those
        /// names.
        public var heights: [String: Double] = [:]
        public var shares: [String: Double] = [:]
        public var display = Display()
        public var rules = ReadRules()
        /// Reads lit up, by their names' hashes in hex.
        public var highlighted: [String] = []
        /// The Selection list, and the names it outlines, by hash in hex: a
        /// name added by hand is listed but outlines nothing until found.
        public var selection: [Pick] = []
        public var selected: [String] = []
        /// Whether a ⌘-click takes a read with its mate and other alignments.
        public var selectionGrabsMates = false
        /// The read open in the Read pane, and the read traced.
        public var read: Read?
        public var trace: String?
        /// The side panel open, by its name in REX's code, and how wide it,
        /// the rail and the track names were.
        public var panel: String?
        public var panelWidth: Double?
        public var railWidth: Double?
        public var gutterWidth: Double?
        /// The reference a read is realigned against.
        public var realignReference: String?
        /// The genome build of the reads, 37 or 38, for the genome an IGV
        /// session names.
        public var build: Int?

        public init() {}
    }

    /// A file a tab has open.
    public struct File: Sendable, Equatable, Codable {
        public var path: String
        /// Its index, when it was named apart from it, as a URL's must be.
        public var index: String?
        /// Where it sat from the session's folder, so a folder moved whole,
        /// to another volume or another Mac, still finds its files.
        public var relative: String?
        /// What its track is called in place of the file's name, as an IGV
        /// session named it.
        public var name: String?

        public init(path: String, index: String? = nil) {
            self.path = path
            self.index = index
        }

        /// The file and its index as they can be opened now: where they were,
        /// else where the file sits from the session's folder, its index then
        /// found beside it. A file in neither place keeps its path, for its
        /// open to say it is missing.
        public func located(from folder: String) -> (path: String, index: String?) {
            let manager = FileManager.default
            guard !BamReader.isRemote(path), !manager.fileExists(atPath: path), let relative else {
                return (path, index)
            }
            let moved = URL(fileURLWithPath: folder).appendingPathComponent(relative).standardizedFileURL.path
            guard manager.fileExists(atPath: moved) else { return (path, index) }
            return (moved, index.flatMap { BamReader.isRemote($0) || manager.fileExists(atPath: $0) ? $0 : nil })
        }
    }

    /// How a tab drew its reads, each choice by its name in REX's code.
    /// Anything missing keeps REX's own default.
    public struct Display: Sendable, Equatable, Codable {
        public var bases: String?
        public var mismatches: String?
        public var shadeByQuality: Bool?
        public var colourBy: String?
        public var rowHeight: String?
        public var focus: String?
        public var pairs: Bool?
        public var softClips: Bool?
        public var clipDetail: String?
        public var cursorLine: Bool?
        /// Kept beside `shadeBy` for a REX from before Shade by.
        public var shadeByMappingQuality: Bool?
        public var shadeBy: String?
        public var inspectsOnHover: Bool?
        public var readCard: Bool?
        public var depthCounts: Bool?
        public var expandsInsertions: Bool?
        public var reverseStrand: Bool?
        public var expandsVdjGenes: Bool?

        public init() {}
    }

    /// A table laid out as a track, its layout by column heading, so the
    /// same layout finds its columns in a file whose columns moved.
    public struct Table: Sendable, Equatable, Codable {
        public var file: File
        public var name: String
        public var contig: String
        public var start: String
        public var end: String?
        public var label: String?
        public var zeroBased: Bool

        public init(file: File, name: String, layout: FeatureLayout, columns: [String]) {
            func heading(_ index: Int?) -> String? {
                index.flatMap { columns.indices.contains($0) ? columns[$0] : nil }
            }
            self.file = file
            self.name = name
            contig = heading(layout.contig) ?? ""
            start = heading(layout.start) ?? ""
            end = heading(layout.end)
            label = heading(layout.label)
            zeroBased = layout.zeroBased
        }

        /// The layout over a table's columns, or nil when a heading it needs
        /// is not among them.
        public func layout(over columns: [String]) -> FeatureLayout? {
            guard let contig = columns.firstIndex(of: contig), let start = columns.firstIndex(of: start) else {
                return nil
            }
            let end = end.flatMap { columns.firstIndex(of: $0) }
            if self.end != nil, end == nil { return nil }
            return FeatureLayout(contig: contig, start: start, end: end,
                                 label: label.flatMap { columns.firstIndex(of: $0) }, zeroBased: zeroBased)
        }
    }

    /// A structural variant or a fusion, by what finds it again in its file:
    /// its ID and its first end.
    public struct Event: Sendable, Equatable, Codable {
        public var id: String
        public var contig: String
        public var position: Int

        public init(id: String, contig: String, position: Int) {
            self.id = id
            self.contig = contig
            self.position = position
        }
    }

    /// A line pinned down the tracks, before the base `position`, from 0.
    public struct Marker: Sendable, Equatable, Codable {
        public var contig: String
        public var position: Int

        public init(contig: String, position: Int) {
            self.contig = contig
            self.position = position
        }
    }

    /// A read in the Selection list.
    public struct Pick: Sendable, Equatable, Codable {
        public var name: String
        /// Where it was picked, as chr:position counting from 1, or nothing.
        public var locus: String
        public var bam: String
        /// The one record, when it was picked without its mate: its first
        /// base, from 0, its flag and its CIGAR, hashed.
        public var position: Int?
        public var flag: Int?
        public var cigar: UInt32?

        public init(name: String, locus: String, bam: String, position: Int? = nil, flag: Int? = nil, cigar: UInt32? = nil) {
            self.name = name
            self.locus = locus
            self.bam = bam
            self.position = position
            self.flag = flag
            self.cigar = cigar
        }
    }

    /// The read open in the Read pane: which BAM, from 0, and which of its
    /// name's records, by its first base, from 0, its flag and its CIGAR,
    /// hashed.
    public struct Read: Sendable, Equatable, Codable {
        public var bam: Int
        public var name: String
        public var position: Int
        public var flag: Int
        public var cigar: UInt32?

        public init(bam: Int, name: String, position: Int, flag: Int, cigar: UInt32? = nil) {
            self.bam = bam
            self.name = name
            self.position = position
            self.flag = flag
            self.cigar = cigar
        }
    }

    // MARK: - Reading and writing

    /// A session from its file: an IGV session's .xml with REX's part in it,
    /// or a .rexsession.
    public static func read(from path: String) throws -> Session {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        if IGVSession.isJSON(data), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           IGVSession.isWebSession(object) {
            throw IGVSession.Unreadable(description: "It is an IGV-Web session, which opens as IGV's.")
        }
        guard IGVSession.isXML(data) else { return try JSONDecoder().decode(Session.self, from: data) }
        let igv = try IGVSession.parse(data, folder: (path as NSString).deletingLastPathComponent)
        guard let rex = igv.rex else {
            throw IGVSession.Unreadable(description: "It is an IGV session REX did not save, which opens as IGV's.")
        }
        return try JSONDecoder().decode(Session.self, from: rex)
    }

    /// Writes the session to `path`, each local file given its place from the
    /// session's folder, unless `path` is one of the files it names or an
    /// index beside one: REX writes nothing over what it reads.
    public func write(to path: String) throws {
        let folder = (path as NSString).deletingLastPathComponent
        var placed = self
        func place(_ file: inout File) { file.relative = Self.relative(file.path, from: folder) }
        for tab in placed.tabs.indices {
            for bam in placed.tabs[tab].bams.indices { place(&placed.tabs[tab].bams[bam]) }
            for variant in placed.tabs[tab].variants.indices { place(&placed.tabs[tab].variants[variant]) }
            for table in placed.tabs[tab].tables.indices { place(&placed.tabs[tab].tables[table].file) }
            if placed.tabs[tab].reference != nil { place(&placed.tabs[tab].reference!) }
            if placed.tabs[tab].fusions != nil { place(&placed.tabs[tab].fusions!) }
        }
        let data = (path as NSString).pathExtension.lowercased() == Self.sharedExtension
            ? try IGVSession.xml(for: placed, folder: folder)
            : try placed.json()
        try ReadOnly.write(data, to: path, against: files)
    }

    /// The session as JSON, as a .rexsession holds it and REX's part of an .xml.
    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Every file the session names, and each index named apart.
    public var files: [String] {
        tabs.flatMap { tab -> [String] in
            let named = tab.bams + tab.variants + tab.tables.map(\.file)
                + [tab.reference, tab.fusions].compactMap { $0 }
            return named.flatMap { [$0.path] + ($0.index.map { [$0] } ?? []) }
        }
    }

    /// Whether a path can be written to a session: anything but a URL with a
    /// query, which is how a signed URL carries its signature.
    public static func canKeep(_ path: String) -> Bool {
        !((path.hasPrefix("https://") || path.hasPrefix("http://")) && path.contains("?"))
    }

    /// `path` from `folder`, as `..` and names, or nil when the two share no
    /// folder but the root, and nothing would move with the session.
    static func relative(_ path: String, from folder: String) -> String? {
        guard !BamReader.isRemote(path), path.hasPrefix("/") else { return nil }
        let to = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        let from = URL(fileURLWithPath: folder).standardizedFileURL.pathComponents
        var shared = 0
        while shared < min(to.count, from.count), to[shared] == from[shared] { shared += 1 }
        guard shared > 1 else { return nil }
        return (Array(repeating: "..", count: from.count - shared) + to[shared...]).joined(separator: "/")
    }

    /// A name hash as a session writes it, and back.
    public static func hex(_ hash: UInt64) -> String { String(hash, radix: 16) }
    public static func hash(_ hex: String) -> UInt64? { UInt64(hex, radix: 16) }
}

// MARK: - Lenient reading

extension Session {
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = values.read(.version, or: version)
        activeTab = values.read(.activeTab, or: activeTab)
        tabs = values.readEach(.tabs)
    }
}

extension Session.Tab {
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        bams = values.readEach(.bams)
        reference = values.read(.reference, or: nil)
        locus = values.read(.locus, or: nil)
        compare = values.read(.compare, or: nil)
        compareSplit = values.read(.compareSplit, or: nil)
        variants = values.readEach(.variants)
        tables = values.readEach(.tables)
        fusions = values.read(.fusions, or: nil)
        structuralVariant = values.read(.structuralVariant, or: nil)
        fusion = values.read(.fusion, or: nil)
        markers = values.readEach(.markers)
        tracks = values.read(.tracks, or: tracks)
        heights = values.read(.heights, or: heights)
        shares = values.read(.shares, or: shares)
        display = values.read(.display, or: display)
        rules = values.read(.rules, or: rules)
        highlighted = values.read(.highlighted, or: highlighted)
        selection = values.readEach(.selection)
        selected = values.read(.selected, or: selected)
        selectionGrabsMates = values.read(.selectionGrabsMates, or: selectionGrabsMates)
        read = values.read(.read, or: nil)
        trace = values.read(.trace, or: nil)
        panel = values.read(.panel, or: nil)
        panelWidth = values.read(.panelWidth, or: nil)
        railWidth = values.read(.railWidth, or: nil)
        gutterWidth = values.read(.gutterWidth, or: nil)
        realignReference = values.read(.realignReference, or: nil)
        build = values.read(.build, or: nil)
    }
}

extension Session.Display {
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        bases = values.read(.bases, or: nil)
        mismatches = values.read(.mismatches, or: nil)
        shadeByQuality = values.read(.shadeByQuality, or: nil)
        colourBy = values.read(.colourBy, or: nil)
        rowHeight = values.read(.rowHeight, or: nil)
        focus = values.read(.focus, or: nil)
        pairs = values.read(.pairs, or: nil)
        softClips = values.read(.softClips, or: nil)
        clipDetail = values.read(.clipDetail, or: nil)
        cursorLine = values.read(.cursorLine, or: nil)
        shadeByMappingQuality = values.read(.shadeByMappingQuality, or: nil)
        shadeBy = values.read(.shadeBy, or: nil)
        inspectsOnHover = values.read(.inspectsOnHover, or: nil)
        readCard = values.read(.readCard, or: nil)
        depthCounts = values.read(.depthCounts, or: nil)
        expandsInsertions = values.read(.expandsInsertions, or: nil)
        reverseStrand = values.read(.reverseStrand, or: nil)
        expandsVdjGenes = values.read(.expandsVdjGenes, or: nil)
    }
}

extension KeyedDecodingContainer {
    /// The value under `key`, or `standard` when it is missing or cannot be
    /// read.
    func read<T: Decodable>(_ key: Key, or standard: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? standard
    }

    /// Each element under `key` that can be read, the rest left out, so one
    /// bad entry costs only itself.
    func readEach<T: Decodable>(_ key: Key) -> [T] {
        ((try? decodeIfPresent([Lenient<T>].self, forKey: key)) ?? nil)?.compactMap(\.value) ?? []
    }
}

private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

// MARK: - Choices by name

extension CaseIterable {
    /// A choice's name in REX's code, which a session writes rather than the
    /// title a menu shows, so the menu can be reworded without a saved
    /// session losing what was picked.
    public var caseName: String { "\(self)" }

    public static func caseNamed(_ name: String?) -> Self? {
        guard let name else { return nil }
        return allCases.first { $0.caseName == name }
    }

    static func decodeCase(_ decoder: Decoder) throws -> Self {
        let name = try decoder.singleValueContainer().decode(String.self)
        guard let found = caseNamed(name) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "no choice called \(name)"))
        }
        return found
    }

    func encodeCase(_ encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(caseName)
    }
}
