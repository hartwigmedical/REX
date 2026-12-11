import Foundation
import CHTSlib

/// A text file read whole through htslib: on this Mac, or at gs:// with the
/// gcloud login in place, or at a signed https:// URL, plain or bgzipped.
/// htslib hands over what an uncompressed file holds as it is.
public enum TextFile {
    public static func contents(of path: String) throws -> String {
        guard let file = bgzf_open(path, "r") else {
            // Over a network the reason is the useful part: a refused login
            // and a missing object both arrive here.
            let reason = errno == 0 ? "" : " (\(String(cString: strerror(errno))))"
            throw HtsError.openFailed(path + reason)
        }
        defer { bgzf_close(file) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let read = bgzf_read(file, &buffer, buffer.count)
            guard read >= 0 else { throw HtsError.ioFailed("could not read \(path)") }
            if read == 0 { break }
            data.append(contentsOf: buffer[0..<read])
            if data.count <= 1 << 16, buffer[0..<read].contains(0) {
                throw HtsError.ioFailed("\(URL(fileURLWithPath: path).lastPathComponent) is not text")
            }
        }
        return String(decoding: data, as: UTF8.self)
    }
}
