import AppKit
import CHTSlib
import Foundation
import SwiftUI
import Testing
@testable import GBCore
@testable import REXApp

/// A folder of a test's own, for the BAMs it makes up.
@MainActor
func withFolder(_ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
}

/// SAM lines written to `name`.bam in `folder`, with its index and, unless
/// not wanted, its read-name index beside it: built here, opening it builds
/// none in REX's own folder.
func madeUpBam(_ name: String, _ records: [String], in folder: URL, nameIndex: Bool = true,
               chr1 length: Int = 200_000) throws -> String {
    let sam = folder.appendingPathComponent(name + ".sam"), bam = folder.appendingPathComponent(name + ".bam").path
    try ("@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:\(length)\n@SQ\tSN:chr2\tLN:200000\n" + records.joined(separator: "\n") + "\n")
        .write(to: sam, atomically: true, encoding: .utf8)
    let input = try #require(hts_open(sam.path, "r"))
    defer { hts_close(input) }
    let header = try #require(sam_hdr_read(input))
    defer { sam_hdr_destroy(header) }
    let record = try #require(bam_init1())
    defer { bam_destroy1(record) }
    let output = try #require(hts_open(bam, "wb"))
    #expect(sam_hdr_write(output, header) >= 0)
    while sam_read1(input, header, record) >= 0 { #expect(sam_write1(output, header, record) >= 0) }
    #expect(hts_close(output) == 0)
    #expect(sam_index_build(bam, 0) == 0)
    if nameIndex { _ = try NameIndexBuilder(bamPath: bam, outputPath: bam + ".rni").build() }
    return bam
}

/// A window never ordered in, so nothing of it is on the screen, holding
/// `view` at its size.
@MainActor
func offScreen<Content: View>(_ view: Content, width: CGFloat, height: CGFloat) -> NSWindow {
    _ = NSApplication.shared
    let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
                          backing: .buffered, defer: true)
    holder.isReleasedWhenClosed = false
    holder.contentView = NSHostingView(rootView: view.frame(width: width, height: height))
    return holder
}

/// What the text views in a window say, as it is laid out now.
@MainActor
func words(in window: NSWindow) -> [String] {
    func words(_ view: NSView) -> [String] {
        (view as? NSTextView).map { [$0.string] } ?? view.subviews.flatMap(words)
    }
    window.contentView?.layoutSubtreeIfNeeded()
    return window.contentView.map(words) ?? []
}

/// Waits until `done`, for ten seconds at most.
@MainActor
func waitUntil(_ done: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(10)
    while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
}

/// Waits for every read under way to land.
@MainActor
func settled(_ model: BrowserModel) async throws {
    try await Task.sleep(for: .milliseconds(350))
    try await waitUntil {
        !model.sources.isEmpty && !model.sources.contains(where: \.isLoading) && !model.isLoading && model.opening.isEmpty
    }
}
