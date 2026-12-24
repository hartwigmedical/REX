import Foundation
import GBCore

/// The rules an engine keeps on a shared server, `REX_WEB_HOSTED=1`, where each person's session has an engine of its
/// own and nobody signs in. So that the server grants nobody anything, the engine reads only what the person's own
/// credentials open: gs:// with the token they give, https only from the storage hosts allowed, and from the server's
/// own disk only under the folders the operator allows for shared resources such as a reference, never patient data.
/// Where resources are, what programs run and where files are written are the server's to set.
enum WebHosting {
    private static let environment = ProcessInfo.processInfo.environment
    static let isHosted = environment["REX_WEB_HOSTED"] == "1"
    /// Folders on the server a session may read, colon separated.
    static let allowedRoots = (environment["REX_WEB_ALLOW"] ?? "").split(separator: ":").map { real(String($0)) }.filter { $0 != "/" }
    /// Hosts an https address may name, comma separated, a leading dot for any under it: Google's storage unless the
    /// server says otherwise, so a session cannot have the server fetch from the network it sits on.
    static let urlHosts = (environment["REX_WEB_URL_HOSTS"] ?? "storage.googleapis.com,.storage.googleapis.com,.storage-download.googleapis.com")
        .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    /// The session's own folder, removed with it: exports wait there to be downloaded.
    static let scratch = environment["REX_WEB_SCRATCH"].map(real)

    /// What a session may not ask a shared server's engine for at all.
    private static let refused: [String: String] = [
        "reveal": "show a file in Finder",
        "build-index": "build aligner indexes",
        "delete-name-indexes": "delete read-name indexes",
        "pick-index": "pick aligner indexes by their files",
        "aligner-indexes": "list aligner indexes on its disk",
        "delete-aligner-index": "delete aligner indexes",
    ]
    /// Where resources are and what programs run, which only the server sets on a shared server.
    private static let serverKeys = ["resourceRoot", "ensemblDirectory", "driverPanel", "directory", "jar", "executables", "alignerIndexFolder", "pickedIndexes"]
    private static let readKeys = ["path", "index", "reference", "referenceIndex"]
    private static let readLists = ["references", "sidecars"]

    struct Refusal: Error, CustomStringConvertible { let description: String }

    /// Run once, before anything is opened: tokens only from the person, read-name indexes in the session's folder.
    static func install() {
        guard isHosted else { return }
        CloudStorage.tokenSource = .given
        if let scratch { NameIndexStore.override = URL(fileURLWithPath: scratch).appendingPathComponent("name-indexes") }
    }

    /// A request as a shared server's engine takes it, or a refusal.
    static func check(_ request: inout [String: Any]) throws {
        guard isHosted else { return }
        let method = request["method"] as? String ?? ""
        if let what = refused[method] { throw Refusal(description: "A shared REX server does not \(what)") }
        for key in serverKeys { request[key] = nil }
        for path in readPaths(of: request) { try allow(path) }
        for key in readLists { for path in request[key] as? [String] ?? [] { try allow(path) } }
        // An export or slice is written to the session's folder, under the name asked for, to be downloaded from there.
        if let output = request["output"] as? String { request["output"] = try exportPath(output) }
    }

    /// The files and addresses a request reads, those of each BAM of a batch too.
    static func readPaths(of request: [String: Any]) -> [String] {
        ([request] + (request["bams"] as? [[String: Any]] ?? [])).flatMap { part in readKeys.compactMap { part[$0] as? String } }.filter { !$0.isEmpty }
    }

    /// Whether a session may read a path or address.
    static func allow(_ path: String) throws {
        if path.hasPrefix("gs://") { return }
        if let url = URL(string: path), let scheme = url.scheme?.lowercased(), scheme.count > 1 {
            guard scheme == "https", let host = url.host?.lowercased(),
                  urlHosts.contains(where: { $0.hasPrefix(".") ? host.hasSuffix($0) : host == $0 }) else {
                throw Refusal(description: "A shared REX server reads gs:// addresses, and https ones only from \(urlHosts.joined(separator: ", "))")
            }
            return
        }
        let resolved = real(path)
        let inside = { (root: String) in resolved == root || resolved.hasPrefix(root + "/") }
        guard allowedRoots.contains(where: inside) || scratch.map(inside) == true else {
            throw Refusal(description: "A shared REX server reads files by gs:// or https address; a path on the server only in the folders it allows")
        }
    }

    static func exportPath(_ asked: String) throws -> String {
        guard let scratch else { throw Refusal(description: "This shared server has no folder for exports") }
        let name = URL(fileURLWithPath: asked).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw Refusal(description: "Name the file to export") }
        let folder = URL(fileURLWithPath: scratch).appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder.appendingPathComponent(name).path
    }

    /// A path with `~`, `..` and links resolved, so a link inside an allowed folder cannot lead out of it.
    static func real(_ path: String) -> String {
        URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
