import Foundation
import os

/// Requester-pays buckets: Cloud Storage bills every read of one to a
/// project the reader names, and refuses a read that names none with a 400.
/// A bucket's project, once set, rides on each gs:// path htslib opens as
/// `userProject`, which htslib keeps when it rewrites the path for Cloud
/// Storage. Paths elsewhere in REX stay as they were.
public enum RequesterPays {
    private static let projects = OSAllocatedUnfairLock(initialState: [String: String]())

    /// Bills reads of `bucket` to `project` from now on.
    public static func bill(_ bucket: String, to project: String) {
        projects.withLock { $0[bucket] = project }
    }

    /// The buckets billed so far.
    public static var buckets: [String] { projects.withLock { Array($0.keys) } }

    /// The project reads of a gs:// path's bucket are billed to, when its
    /// bucket is requester pays.
    public static func project(for path: String) -> String? {
        guard let bucket = bucket(of: path) else { return nil }
        return projects.withLock { $0[bucket] }
    }

    /// `path` as htslib is to open it: with its bucket's project, where it
    /// has one, else as it is.
    public static func billed(_ path: String) -> String {
        guard let project = project(for: path) else { return path }
        return path + (path.contains("?") ? "&" : "?") + "userProject=" + project
    }

    /// The bucket a gs:// path names.
    public static func bucket(of path: String) -> String? {
        guard path.hasPrefix("gs://") else { return nil }
        let bucket = path.dropFirst("gs://".count).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        return bucket.isEmpty ? nil : String(bucket)
    }
}
