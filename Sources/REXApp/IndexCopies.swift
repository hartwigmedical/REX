import Foundation
import GBCore

/// Where a remote BAM's index is kept once read, so the readers REX opens on
/// it after the first skip the download. Private to this user and to this run
/// of the app, and gone at quit, as the gcloud tokens are.
enum IndexCopies {
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("REX-index-\(ProcessInfo.processInfo.processIdentifier)")

    /// Must run at launch, before any reader opens.
    static func install() {
        let manager = FileManager.default
        // Folders left by runs that did not quit cleanly.
        let parent = directory.deletingLastPathComponent()
        for name in (try? manager.contentsOfDirectory(atPath: parent.path)) ?? []
        where name.hasPrefix("REX-index-") {
            if let pid = Int32(name.dropFirst("REX-index-".count)), kill(pid, 0) != 0 {
                try? manager.removeItem(at: parent.appendingPathComponent(name))
            }
        }
        guard (try? manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])) != nil else { return }
        BamReader.remoteIndexCopies = directory
    }

    static func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
