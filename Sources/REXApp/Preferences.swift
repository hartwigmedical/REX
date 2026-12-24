import Foundation
import GBCore
import Perception

/// Paths REX needs that differ per machine, remembered between launches.
///
/// Defaults match the standard Hartwig layout. Anything set here wins, so the
/// app works on a machine laid out differently without editing code.
struct Preferences: Codable, Equatable {
    var referencePath: String = ""
    private var lastReferencePath = ""
    var referencePaths: [String: String] = [:]
    var ensemblDirectory: String = ""
    var driverPanelPath: String = ""
    /// Last place a BAM was opened from, so the picker starts somewhere useful.
    var lastOpenDirectory: String = ""
    /// References registered for realignment, remembered between launches.
    var library = ReferenceLibrary()
    /// Saved base addresses. Only the base is kept, never a signed URL.
    var savedLocations: [SavedLocation] = []
    /// Folder the conventional resource subdirectories hang off. Empty until
    /// the user chooses a folder.
    var resourceRoot: String = ""
    /// Folder aligner indexes are looked for in, under their reference's
    /// name, and built in. Empty for REX's own folder.
    var alignmentIndexFolder: String = ""
    /// Aligner indexes picked by their files, wherever they are.
    var pickedIndexes: [RealignmentIndexStore.PickedIndex] = []
    /// The AWS profile s3:// is read with, empty for the aws CLI's default.
    var awsProfile = ""
    /// The private S3 endpoint s3:// is read through, empty for the
    /// profile's own or AWS's.
    var awsEndpoint = ""
    /// The project requester-pays buckets' reads are billed to, empty for
    /// gcloud's own.
    var billingProject = ""
    /// The pipeline resources' DVC buckets BWA + TARS downloads its index
    /// from, tried in order. None is built in.
    var dvcBuckets = ""
    /// Whether positions are printed counting from zero or from one.
    var coordinateBase: CoordinateBase = .one
    /// Whether a vertical scroll over the reads zooms, rather than moving
    /// through the rows.
    var scrollZooms: Bool = false
    /// How large panel text, track labels and the spaces holding them are.
    var interfaceSize = InterfaceSize.standard
    /// The aligner REX realigns with, and each aligner's further parameters,
    /// set once in Settings for the Read pane and the Realign panel alike.
    var aligners = AlignerSettings()
    /// Executables chosen by hand, by name, as samtools for bwa + TARS where
    /// none is found in the usual places.
    var executables: [String: String] = [:]
    var highlights = Highlights()
    var readColours = ReadColourSettings()
    /// Base colours saved by name in the Colours pane, beside the Default.
    var baseColourSets: [BaseColourSet] = []
    /// Images added as read textures, kept in REX's own folder.
    var customTextures: [CustomTexture] = []
    /// Off as REX starts. A key of its own, so a file saved while it was on
    /// from the start does not keep it on.
    var showsUnmappedMates = false
    var readHeight = 13
    var coverageDepths = [1, 10, 20, 30]
    var exonDepth = 20
    var lowQuality = 20
    var insertLimits = InsertLimits()
    var insertionCutoff = InsertionCutoff()
    var alleleCutoff = 20
    var mappingQualityShade = MappingQualityShade()
    /// Keys chosen in Keybindings in place of the menus' own.
    var keybindings = Keybindings()
    /// Whether a paste into the gene or region box replaces all it holds,
    /// rather than going in at the caret.
    var pasteReplacesRegion = true
    /// Whether a key alone, as F for Filter, opens its panel in REX's window.
    /// Off, the letters do nothing there, and Escape still leaves a box.
    var keysAlone = true

    static let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("REX/settings.json")
    }()

    static func load(from url: URL = fileURL) -> Preferences {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(Preferences.self, from: data) else {
            return Preferences()
        }
        return decoded
    }

    func save() {
        let directory = Self.fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? ReadOnly.write(data, to: Self.fileURL.path, against: [])
    }

    // MARK: - Resolution

    /// Reference candidates in priority order: the one chosen for the build,
    /// then those chosen for the others, then a FASTA beside the BAM, then
    /// whatever the resource root turns up.
    func referenceCandidates(besideBam bamPath: String?, build: Int? = nil) -> [String] {
        var candidates = [38, 37].compactMap { referencePaths[String($0)] }
        if !referencePath.isEmpty { candidates.append(referencePath) }
        // An empty tab has no build yet. Use the most recent explicit choice
        // while it is still configured. A known build takes precedence.
        if candidates.contains(lastReferencePath) { candidates.insert(lastReferencePath, at: 0) }
        if let build, let path = referencePaths[String(build)] { candidates.insert(path, at: 0) }

        if let bamPath {
            candidates += ReferenceFiles.fastas(
                in: URL(fileURLWithPath: bamPath).deletingLastPathComponent().path)
        }

        candidates += ResourcePaths.references(configuredRoot: resourceRoot)
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    mutating func rememberReference(_ path: String, build: Int?) {
        lastReferencePath = path
        if let build { referencePaths[String(build)] = path } else { referencePath = path }
    }

    func ensemblCandidate(build: Int) -> String? {
        if !ensemblDirectory.isEmpty, GeneCatalog.isCacheDirectory(ensemblDirectory),
           ResourcePaths.build(namedIn: ensemblDirectory).map({ $0 == build }) ?? true {
            return ensemblDirectory
        }
        return ResourcePaths.ensemblDirectory(configuredRoot: resourceRoot, build: build)
    }

    func driverPanelCandidate(build: Int) -> String? {
        if !driverPanelPath.isEmpty, FileManager.default.fileExists(atPath: driverPanelPath),
           ResourcePaths.build(namedIn: driverPanelPath).map({ $0 == build }) ?? true {
            return driverPanelPath
        }
        return ResourcePaths.driverPanel(configuredRoot: resourceRoot, build: build)
    }

}

extension Preferences {
    /// Every field is optional on the way in.
    ///
    /// The synthesised decoder demands every key, and a failed decode starts
    /// from defaults, so adding any field made each existing settings file
    /// unreadable and silently threw away its saved paths, library and
    /// locations. A field that is missing or unreadable now falls back to its
    /// default on its own, and the rest are kept.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Preferences()
        func read<T: Decodable>(_ key: CodingKeys, _ standard: T) -> T {
            ((try? values.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? standard
        }
        referencePath = read(.referencePath, fallback.referencePath)
        lastReferencePath = read(.lastReferencePath, fallback.lastReferencePath)
        referencePaths = read(.referencePaths, fallback.referencePaths)
        ensemblDirectory = read(.ensemblDirectory, fallback.ensemblDirectory)
        driverPanelPath = read(.driverPanelPath, fallback.driverPanelPath)
        lastOpenDirectory = read(.lastOpenDirectory, fallback.lastOpenDirectory)
        library = read(.library, fallback.library)
        savedLocations = read(.savedLocations, fallback.savedLocations)
        resourceRoot = read(.resourceRoot, fallback.resourceRoot)
        alignmentIndexFolder = read(.alignmentIndexFolder, fallback.alignmentIndexFolder)
        pickedIndexes = read(.pickedIndexes, fallback.pickedIndexes)
        awsProfile = read(.awsProfile, fallback.awsProfile)
        awsEndpoint = read(.awsEndpoint, fallback.awsEndpoint)
        billingProject = read(.billingProject, fallback.billingProject)
        dvcBuckets = read(.dvcBuckets, fallback.dvcBuckets)
        coordinateBase = read(.coordinateBase, fallback.coordinateBase)
        scrollZooms = read(.scrollZooms, fallback.scrollZooms)
        interfaceSize = read(.interfaceSize, fallback.interfaceSize)
        aligners = read(.aligners, fallback.aligners)
        executables = read(.executables, fallback.executables)
        highlights = read(.highlights, fallback.highlights)
        readColours = read(.readColours, fallback.readColours)
        baseColourSets = read(.baseColourSets, fallback.baseColourSets)
        customTextures = read(.customTextures, fallback.customTextures)
        showsUnmappedMates = read(.showsUnmappedMates, fallback.showsUnmappedMates)
        readHeight = read(.readHeight, fallback.readHeight)
        coverageDepths = read(.coverageDepths, fallback.coverageDepths)
        exonDepth = read(.exonDepth, fallback.exonDepth)
        lowQuality = read(.lowQuality, fallback.lowQuality)
        insertLimits = read(.insertLimits, fallback.insertLimits)
        insertionCutoff = read(.insertionCutoff, fallback.insertionCutoff)
        alleleCutoff = read(.alleleCutoff, fallback.alleleCutoff)
        mappingQualityShade = read(.mappingQualityShade, fallback.mappingQualityShade)
        keybindings = read(.keybindings, fallback.keybindings)
        pasteReplacesRegion = read(.pasteReplacesRegion, fallback.pasteReplacesRegion)
        keysAlone = read(.keysAlone, fallback.keysAlone)
    }
}

/// A named aligner and its parameters, usable with any reference.
struct AlignerProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var tool: Realigner.Tool
    var arguments: String
    var reporting: Realigner.Reporting
}

/// The aligner a realignment runs and how: one choice, where the Read pane
/// kept one a tab and each Realign library entry its own.
struct AlignerSettings: Codable, Equatable {
    var tool: Realigner.Tool = .bwaMem2
    /// What the Read pane's Realign runs: BWA alone, for DNA, or BWA + TARS.
    var route: TarsRun.Route = .bwaTars
    /// Reporting options shared by one-read and batch runs.
    var reporting = Realigner.Reporting()
    /// Further parameters for each aligner, by its name, added to every run.
    var extraArguments: [String: String] = [:]
    var profiles: [AlignerProfile] = []
    var selectedProfileID: UUID?

    var activeProfile: AlignerProfile? { profiles.first { $0.id == selectedProfileID } }

    func extra(for tool: Realigner.Tool) -> String {
        if let profile = activeProfile, profile.tool == tool { return profile.arguments }
        return extraArguments[tool.rawValue] ?? ""
    }

    mutating func setExtra(_ value: String, for tool: Realigner.Tool) {
        if let index = profiles.firstIndex(where: { $0.id == selectedProfileID && $0.tool == tool }) {
            profiles[index].arguments = value
        } else { extraArguments[tool.rawValue] = value }
    }

    init() {}

    /// Each field optional on the way in, as the preferences' own are.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AlignerSettings()
        profiles = (try? values.decodeIfPresent([AlignerProfile].self, forKey: .profiles)) ?? []
        selectedProfileID = try? values.decodeIfPresent(UUID.self, forKey: .selectedProfileID)
        tool = ((try? values.decodeIfPresent(Realigner.Tool.self, forKey: .tool)) ?? nil) ?? fallback.tool
        route = ((try? values.decodeIfPresent(TarsRun.Route.self, forKey: .route)) ?? nil) ?? fallback.route
        reporting = ((try? values.decodeIfPresent(Realigner.Reporting.self, forKey: .reporting)) ?? nil) ?? fallback.reporting
        extraArguments = ((try? values.decodeIfPresent([String: String].self, forKey: .extraArguments)) ?? nil)
            ?? fallback.extraArguments
    }
}

/// The one copy of the preferences, which every tab and window reads and
/// writes. Each tab kept its own, so a change in one went unseen in the
/// rest, and the next change there wrote the old values back.
@MainActor @Perceptible
final class PreferencesStore {
    static let shared = PreferencesStore()

    /// Saved as they change, except during a tour, which plays with settings
    /// to show them and must leave the person's own as they were.
    var preferences = Preferences.load() {
        didSet {
            if preferences != oldValue, !Tour.isActive { preferences.save() }
            if preferences.interfaceSize != oldValue.interfaceSize { Theme.uiScale = preferences.interfaceSize.scale }
            let chosen = preferences.executables
            Realigner.chosenExecutables.withLock { $0 = chosen }
            let folder = preferences.alignmentIndexFolder
            RealignmentIndexStore.chosenFolder.withLock { $0 = folder }
            let picked = preferences.pickedIndexes
            RealignmentIndexStore.picked.withLock { $0 = picked }
            let profile = preferences.awsProfile
            CloudStorage.awsProfile.withLock { $0 = profile }
            let endpoint = preferences.awsEndpoint
            CloudStorage.awsEndpoint.withLock { $0 = endpoint }
            let billing = preferences.billingProject
            CloudStorage.chosenBillingProject.withLock { $0 = billing }
            if billing != oldValue.billingProject { Task { await CloudStorage.shared.rebill(choosing: billing) } }
            let buckets = preferences.dvcBuckets
            AlignerIndexes.chosenDvcBuckets.withLock { $0 = buckets }
            if preferences.readColours.cigar != oldValue.readColours.cigar { Self.takeCigarColours(preferences) }
        }
    }

    init() {
        let chosen = preferences.executables
        Realigner.chosenExecutables.withLock { $0 = chosen }
        let folder = preferences.alignmentIndexFolder
        RealignmentIndexStore.chosenFolder.withLock { $0 = folder }
        let picked = preferences.pickedIndexes
        RealignmentIndexStore.picked.withLock { $0 = picked }
        let profile = preferences.awsProfile
        CloudStorage.awsProfile.withLock { $0 = profile }
        let endpoint = preferences.awsEndpoint
        CloudStorage.awsEndpoint.withLock { $0 = endpoint }
        let billing = preferences.billingProject
        CloudStorage.chosenBillingProject.withLock { $0 = billing }
        let buckets = preferences.dvcBuckets
        AlignerIndexes.chosenDvcBuckets.withLock { $0 = buckets }
        Self.takeCigarColours(preferences)
    }

    /// The CIGAR colours picked, where the theme writes every CIGAR from.
    private static func takeCigarColours(_ preferences: Preferences) {
        Theme.cigarColours = Dictionary(uniqueKeysWithValues: preferences.readColours.cigar.compactMap { key, colour in
            key.first.map { ($0, colour.nsColor) }
        })
    }
}
