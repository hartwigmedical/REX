import AppKit
import UniformTypeIdentifiers

/// What File, Open BAM or CRAM lists, and lets be chosen.
enum AlignmentFiles {
    static let types = ["bam", "cram"].compactMap { UTType(filenameExtension: $0) }

    /// Whether the panel lets `path` be chosen: a folder, to look in, or a
    /// BAM or CRAM with its index beside it by a name htslib finds it by.
    static func canChoose(_ path: String, isDirectory: Bool) -> Bool {
        if isDirectory { return true }
        let stem = (path as NSString).deletingPathExtension
        let indexes = switch (path as NSString).pathExtension.lowercased() {
        case "bam": [path + ".bai", stem + ".bai", path + ".csi", stem + ".csi"]
        case "cram": [path + ".crai", stem + ".crai"]
        default: [String]()
        }
        return indexes.contains { FileManager.default.fileExists(atPath: $0) }
    }

    /// The panel's delegate, greying out what `canChoose` refuses.
    final class Indexed: NSObject, NSOpenSavePanelDelegate {
        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return AlignmentFiles.canChoose(url.path, isDirectory: isDirectory)
        }
    }
}

extension NSSavePanel {
    /// Shows a file picker as a sheet on REX's window in front, in REX's light
    /// or dark, and hands what was chosen to `done`. Run app-modal it zoomed in
    /// over the window, soft while it scaled and more so on a 1x display, and
    /// came up in the system's appearance rather than REX's.
    @MainActor
    func runOnREX(_ done: @escaping (NSApplication.ModalResponse) -> Void) {
        appearance = NSAppearance(named: Theme.mode == .light ? .aqua : .darkAqua)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow
                ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil }) else {
            done(runModal())
            return
        }
        // A sheet already up, such as a slice's, takes this one on itself.
        beginSheetModal(for: window.attachedSheet ?? window, completionHandler: done)
    }
}
