import Foundation

public enum HtsError: Error, CustomStringConvertible {
    case openFailed(String)
    case headerFailed(String)
    case indexMissing(String)
    /// An index named apart from its file, as a signed URL's is, that could
    /// not be read: not there, or its signature run out.
    case indexUnreadable(String)
    case badRegion(String)
    case readFailed(Int32)
    case ioFailed(String)
    /// A local file, or its index, written over or replaced since it was
    /// opened, which is not read again.
    case changedOnDisk(String)

    public var description: String {
        switch self {
        case .openFailed(let p):   return "could not open \(p)"
        case .headerFailed(let p): return "could not read header of \(p)"
        // A CRAM's index is a .crai, where a BAM's is a .bai or .csi.
        case .indexMissing(let p):
            let file = p.prefix { $0 != "?" && $0 != "#" }.lowercased()
            return "no index (\(file.hasSuffix(".cram") ? ".crai" : ".bai/.csi")) alongside \(p)"
        case .indexUnreadable(let p): return "could not read the index \(p)"
        case .badRegion(let r):    return "region not found in header: \(r)"
        case .readFailed(let c):   return "record read failed, htslib code \(c)"
        case .ioFailed(let m):     return m
        case .changedOnDisk(let p):
            return "\((p as NSString).lastPathComponent) changed on disk since it was opened: open it again to read the new file"
        }
    }
}
