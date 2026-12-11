import Foundation

/// What `REX view` hands the app: files to open, where to go, and how the
/// reads are put in order and coloured, as IGV's command line opens a BAM at
/// a locus for a script. The command writes it into REX's own folder, and the
/// app reads it once and removes it.
public struct ViewRequest: Sendable, Equatable, Codable {
    public static let fileExtension = "rexview"

    /// BAMs, CRAMs and VCFs: local ones by their whole paths, or gs:// and
    /// plain https URLs. A signed URL is never written down, as its
    /// signature is a credential.
    public var files: [String] = []
    /// Indexes named apart, by the file each is for, as igv.sh's -i gives
    /// them. A VCF's goes unused: REX reads a VCF whole.
    public var indexes: [String: String] = [:]
    /// A FASTA, by its whole path, to be the tab's reference.
    public var reference: String?
    /// The build the reads were said to be on, 37 or 38, as igv.sh's -g hg19
    /// or hg38. REX still picks the reference the reads' own contigs match.
    public var build: Int?
    /// A region, a position or a gene, as the region box takes them, counted
    /// from 1.
    public var locus: String?
    /// A line pinned on a base, counted from 1, as `chr17:7675088`.
    public var line: String?
    /// More lines, as an IGV session's regions of interest give them.
    public var lines: [String]?
    /// A second region beside the first, as an IGV session's second locus.
    public var compare: String?
    /// How tall each read's row is: expanded, collapsed or squished.
    public var rowHeight: String?
    /// How the reads are put in order, grouped, left out and coloured, each
    /// only where the command named it: the rest stays as set in REX.
    public var sortKey: ReadRules.SortKey?
    public var sortTag: String?
    public var groupBy: ReadRules.GroupKey?
    public var minimumMappingQuality: Int?
    public var showsDuplicates: Bool?
    /// In place of the colour rules set in REX, when any is named.
    public var tagRules: [ReadRules.TagRule]?
    /// A Colour by scheme by its short name: none, strand, insert,
    /// orientation or group.
    public var colourBy: String?
    /// A Shade by by its short name: none, mapq or mapq-low.
    public var shadeBy: String?
    public var viewAsPairs: Bool?

    public init() {}

    public struct Refused: Error, CustomStringConvertible {
        public let description: String
    }

    /// Where requests wait to be read: REX's own folder, never beside a file.
    public static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("REX/Views")
    }

    public static func read(from path: String) throws -> ViewRequest {
        try JSONDecoder().decode(ViewRequest.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// Writes the request, unless `path` is one of the files it names or an
    /// index beside one, or it names a signed URL.
    public func write(to path: String) throws {
        let named = files + indexes.values.sorted() + [reference].compactMap { $0 }
        if let signed = named.first(where: { !Session.canKeep($0) }) {
            // Its host and name alone: the rest is the credential.
            let components = URLComponents(string: signed)
            let name = (components?.path).map { ($0 as NSString).lastPathComponent } ?? ""
            throw Refused(description: "\(components?.host ?? "a host")/.../\(name) is a signed URL, and its "
                          + "signature is a credential never written "
                          + "to a file: open it with File, Open URL")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try ReadOnly.write(encoder.encode(self), to: path, against: named)
    }
}
