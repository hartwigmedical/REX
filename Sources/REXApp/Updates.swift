import AppKit
import CryptoKit
import Perception
import Sparkle
import GBCore

/// New versions of REX.
///
/// From GitHub: the newest release of hartwigmedical/REX, found and fetched
/// with the person's own gh login, as the repository is Hartwig's and private.
/// Installing one checks it against the digest GitHub lists and against its
/// own signature, puts it in this copy's place with this copy kept aside, and
/// opens REX again with its tabs as they were. Nothing is looked for or
/// fetched unless asked, and a check asks GitHub for the release alone: no
/// profile of the Mac, nothing about what is open.
///
/// Through Sparkle instead, once a build names a feed and carries the key its
/// updates are signed with.
@MainActor
@Perceptible
final class Updates {
    static let shared = Updates()

    nonisolated static let repository = "hartwigmedical/REX"
    /// The release's own bundle: a PROD build has an identifier of its own.
    nonisolated static let releaseIdentifier = "nl.hartwigmedicalfoundation.REX"

    enum State: Equatable {
        case idle
        case checking
        /// The newest release, no newer than this copy.
        case current(String)
        case available(Release)
        case installing(String)
        case failed(String)
    }

    struct Release: Equatable, Sendable {
        let tag: String
        let version: String
        /// The zip of REX.app, and its SHA-256 as GitHub lists it.
        let asset: String
        let digest: String?
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private(set) var state = State.idle

    @PerceptionIgnored private let controller: SPUStandardUpdaterController?

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = info["SUFeedURL"] as? String ?? ""
        let key = info["SUPublicEDKey"] as? String ?? ""
        // A tour runs while someone else uses the Mac, so it asks nothing.
        controller = feed.isEmpty || key.isEmpty || Tour.isActive
            ? nil
            : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    /// Whether this build can be updated at all.
    var isAvailable: Bool { !Tour.isActive }

    /// This copy's version, as About shows it.
    var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }

    private var isBusy: Bool {
        switch state {
        case .checking, .installing: true
        default: false
        }
    }

    /// Why this copy cannot put a release in its own place, or nil when it
    /// can: a development or PROD build is updated from its source.
    var cannotInstall: String? {
        let release = Bundle.main.infoDictionary?["REXRelease"] as? String ?? ""
        if Bundle.main.bundleIdentifier != Self.releaseIdentifier {
            return "This is a PROD build, made from the source with tools/release_prod.sh: it is updated that way."
        }
        if release.isEmpty {
            return "This is a development build, made from the source with ./build.sh: it is updated that way."
        }
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().path
        if !FileManager.default.isWritableFile(atPath: folder) {
            return "REX cannot write to \(folder), where this copy is. Move it to Applications, then install."
        }
        return nil
    }

    /// The menu's Check for Updates: Sparkle's, where this build has it, else
    /// GitHub's, its answer in an alert.
    func checkNow() {
        if let controller {
            controller.checkForUpdates(nil)
            return
        }
        Task {
            await check()
            answer()
        }
    }

    func check() async {
        guard !isBusy else { return }
        state = .checking
        do {
            let release = try await Self.latest()
            state = Self.isNewer(release.version, than: version) ? .available(release) : .current(release.version)
        } catch {
            state = .failed("\(error)")
        }
    }

    /// Settings' Install Latest: the newest release looked for and, when it
    /// is newer and this copy can take it, installed at once.
    func installLatest() async {
        await check()
        if case .available(let release) = state, cannotInstall == nil { install(release) }
    }

    /// Fetches the release, checks it and puts it in this copy's place; then
    /// REX quits and opens again, its tabs as they were.
    func install(_ release: Release) {
        guard cannotInstall == nil, !isBusy, !Tour.isActive else { return }
        let target = Bundle.main.bundleURL
        let identifier = Bundle.main.bundleIdentifier ?? Self.releaseIdentifier
        // What is open, which nothing may be written over.
        let sources = Workspace.shared?.tabs.flatMap { $0.sources.flatMap { [$0.path, $0.indexPath].compactMap { $0 } } } ?? []
        state = .installing("Fetching REX \(release.version)")
        Task {
            do {
                let zip = try await Self.fetch(release, sources: sources)
                state = .installing("Checking REX \(release.version)")
                let app = try await Self.unpack(zip, version: release.version, identifier: identifier)
                state = .installing("Installing REX \(release.version)")
                try Self.place(app, over: target, sources: sources)
                relaunch(target)
            } catch {
                state = .failed("\(error)")
            }
        }
    }

    private func answer() {
        let alert = NSAlert()
        switch state {
        case .available(let release):
            alert.messageText = "REX \(release.version) is out"
            if let reason = cannotInstall {
                alert.informativeText = "You have \(version). " + reason
                alert.addButton(withTitle: "OK")
                alert.runModal()
            } else {
                alert.informativeText = "You have \(version). Installing it opens REX again with its tabs as they are."
                alert.addButton(withTitle: "Install and Relaunch")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { install(release) }
            }
        case .current(let latest):
            alert.messageText = "REX is up to date"
            alert.informativeText = "\(latest) is the newest release."
            alert.runModal()
        case .failed(let reason):
            alert.messageText = "Could not look for updates"
            alert.informativeText = reason
            alert.runModal()
        default:
            return
        }
    }

    /// Opens `app` once this REX has gone, with the tabs it saves as it quits,
    /// and quits.
    private func relaunch(_ app: URL) {
        let waiting = Process()
        waiting.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path as $0, which no quoting can break.
        waiting.arguments = ["-c", "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; "
                             + "do /bin/sleep 0.2; done; /usr/bin/open \"$0\" --args \(Self.reopenFlag)", app.path]
        do {
            try waiting.run()
        } catch {
            state = .failed("REX \(version) is installed, but could not open again: open it from "
                            + app.deletingLastPathComponent().path)
            return
        }
        AppDelegate.quit()
    }

    /// Given to REX opened again after an update, for it to reopen its tabs.
    nonisolated static let reopenFlag = "--reopen-last-session"

    // MARK: - GitHub

    /// Where updates are fetched and unpacked, and the copy they replace kept:
    /// REX's own folder, never beside anything it reads.
    nonisolated static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("REX/Updates")
    }

    /// Whether `tag`, as v0.3.8 or 0.3.8, is a later version than `current`.
    nonisolated static func isNewer(_ tag: String, than current: String) -> Bool {
        func parts(_ version: String) -> [Int] {
            version.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." }.split(separator: ".").map { Int($0) ?? 0 }
        }
        let new = parts(tag), old = parts(current)
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : 0, b = index < old.count ? old[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    private struct Latest: Decodable {
        let tagName: String
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let digest: String?
        }
        enum CodingKeys: String, CodingKey { case tagName = "tag_name", assets }
    }

    private nonisolated static func latest() async throws -> Release {
        let answer: Data
        do {
            answer = try await gh(["api", "repos/\(repository)/releases/latest"], timeout: 30)
        } catch let failure as Failure where failure.description.contains("404") {
            throw Failure("GitHub has no release of REX, or your gh login cannot see \(repository)")
        }
        let found = try JSONDecoder().decode(Latest.self, from: answer)
        guard let zip = found.assets.first(where: { $0.name == "REX.zip" })
                ?? found.assets.first(where: { $0.name.hasSuffix(".zip") }) else {
            throw Failure("\(found.tagName) has no zip of REX to install")
        }
        return Release(tag: found.tagName, version: String(found.tagName.drop { !$0.isNumber }),
                       asset: zip.name, digest: zip.digest)
    }

    private nonisolated static func fetch(_ release: Release, sources: [String]) async throws -> URL {
        let into = folder.appendingPathComponent(release.tag)
        let zip = into.appendingPathComponent(release.asset)
        try ReadOnly.check(zip.path, against: sources)
        try? FileManager.default.removeItem(at: into)
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        _ = try await gh(["release", "download", release.tag, "--repo", repository, "--pattern", release.asset,
                          "--dir", into.path], timeout: 900)
        guard FileManager.default.fileExists(atPath: zip.path) else { throw Failure("gh fetched nothing for \(release.tag)") }
        // Older releases list no digest; a newer one must match it.
        if let digest = release.digest?.lowercased(), digest.hasPrefix("sha256:") {
            guard try sha256(of: zip) == digest.dropFirst("sha256:".count) else {
                throw Failure("\(release.asset) is not the file GitHub lists for \(release.tag): its SHA-256 differs")
            }
        }
        return zip
    }

    /// The REX.app in the zip, once it is the version asked for, this app and
    /// signed as it was built.
    private nonisolated static func unpack(_ zip: URL, version: String, identifier: String) async throws -> URL {
        let into = zip.deletingLastPathComponent().appendingPathComponent("unpacked")
        let unzipped = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/ditto"),
                                                arguments: ["-x", "-k", zip.path, into.path], timeout: 300)
        guard unzipped.status == 0 else { throw Failure("\(zip.lastPathComponent) could not be unzipped") }
        let app = into.appendingPathComponent("REX.app")
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else {
            throw Failure("\(zip.lastPathComponent) holds no REX.app")
        }
        guard info["CFBundleIdentifier"] as? String == identifier else {
            throw Failure("\(zip.lastPathComponent) holds another app, not this REX")
        }
        let found = info["CFBundleShortVersionString"] as? String ?? "no version"
        guard found == version else { throw Failure("\(zip.lastPathComponent) holds REX \(found), not \(version)") }
        let signature = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/codesign"),
                                                 arguments: ["--verify", "--deep", "--strict", app.path], timeout: 120)
        guard signature.status == 0 else {
            throw Failure("REX \(version) is not as it was signed: something in it changed after it was built")
        }
        return app
    }

    /// Puts `app` where `target` is, `target` kept aside in REX's own folder,
    /// and back in its place if the move fails.
    nonisolated static func place(_ app: URL, over target: URL, sources: [String],
                                  aside folder: URL = Updates.folder) throws {
        try ReadOnly.check(target.path, against: sources)
        let manager = FileManager.default
        let kept = folder.appendingPathComponent("previous").appendingPathComponent(target.lastPathComponent)
        try? manager.removeItem(at: kept)
        try manager.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: target, to: kept)
        do {
            try manager.moveItem(at: app, to: target)
        } catch {
            try? manager.moveItem(at: kept, to: target)
            throw error
        }
    }

    private nonisolated static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Runs GitHub's gh, which holds the person's own login.
    private nonisolated static func gh(_ arguments: [String], timeout: TimeInterval) async throws -> Data {
        guard let gh = Realigner.resolveExecutable("gh") else {
            throw Failure("REX finds its releases with GitHub's gh, which is not installed: brew install gh, "
                          + "then gh auth login, or choose it in Settings")
        }
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        let output = try await Subprocess.run(URL(fileURLWithPath: gh), arguments: arguments,
                                              environment: environment, timeout: timeout)
        guard output.status == 0 else {
            let said = String(decoding: output.stderr, as: UTF8.self)
                .split(separator: "\n").first.map(String.init) ?? ""
            throw Failure(said.isEmpty ? "gh stopped with status \(output.status)" : said.hasPrefix("gh") ? said : "gh: " + said)
        }
        return output.stdout
    }
}
