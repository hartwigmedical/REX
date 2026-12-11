import Foundation
import GBCore

/// Somewhere BAMs are kept, saved so the address is typed once.
///
/// A "server" here is just a base address with a label. REX does not browse it,
/// because the things it would browse are object stores with no listing anyone
/// should be triggering by accident; it completes paths against it.
struct SavedLocation: Codable, Identifiable, Hashable {
    var id = UUID()
    var label: String
    var base: String

    /// Joins a relative path onto the base, leaving an absolute URL alone.
    func resolve(_ entry: String) -> String {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        if BamReader.isRemote(trimmed) { return trimmed }
        var prefix = base
        while prefix.hasSuffix("/") { prefix.removeLast() }
        var suffix = trimmed
        while suffix.hasPrefix("/") { suffix.removeFirst() }
        return prefix + "/" + suffix
    }
}

/// What a remote open needs: the data, and where its index lives.
struct RemoteRequest {
    var url: String = ""
    var indexUrl: String = ""

    /// The conventional index name, offered as a starting point: a .crai for
    /// a CRAM, a .bai for a BAM, put before any query. None for a signed URL:
    /// its signature is good for its own object alone, and the address
    /// without it is refused.
    var suggestedIndex: String {
        guard !isSigned, var parts = URLComponents(string: url), !parts.percentEncodedPath.isEmpty else {
            return ""
        }
        parts.percentEncodedPath += parts.percentEncodedPath.lowercased().hasSuffix(".cram") ? ".crai" : ".bai"
        return parts.string ?? ""
    }

    /// Whether the address carries a signature in its query, as Cloud
    /// Storage's and S3's signed URLs do.
    var isSigned: Bool {
        let names = URLComponents(string: url)?.queryItems?.map { $0.name.lowercased() } ?? []
        return names.contains { ["x-goog-signature", "x-amz-signature", "signature"].contains($0) }
    }

    /// A gs:// path finds its own index beside it, with the same login.
    var isCloud: Bool { CloudStorage.isCloud(url) }

    var isUsable: Bool {
        isCloud || ((url.hasPrefix("http://") || url.hasPrefix("https://")) && !indexUrl.isEmpty)
    }

    /// What to show instead of the address, since a signed URL is a credential.
    static func redacted(_ url: String) -> String {
        guard let components = URLComponents(string: url), let host = components.host else {
            return url
        }
        let name = (components.path as NSString).lastPathComponent
        return "\(host)/.../\(name)"
    }
}
