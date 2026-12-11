import AppKit
import Foundation
import GBCore
import ImageIO
import Testing
@testable import REXApp

@Test func thePatternsArePowerPointsGallery() {
    #expect(ReadPattern.all.count == 48)
    #expect(Set(ReadPattern.all.map(\.name)).count == 48)
    for pattern in ReadPattern.all {
        #expect(pattern.rows.count == 8)
        #expect(pattern.rows.contains { $0 != 0 }, "\(pattern.name) draws nothing")
    }
    // Downward runs from the top left to the bottom right.
    let down = ReadPattern.named("light downward diagonal")
    #expect(down?.isSet(x: 0, y: 0) == true && down?.isSet(x: 1, y: 1) == true && down?.isSet(x: 1, y: 0) == false)
}

@Test func aTextureIsSavedAsItsName() throws {
    let id = UUID()
    for texture in [ReadTexture.none, .pattern("Zig zag"), .image(id)] {
        let saved = try JSONEncoder().encode(texture)
        #expect(try JSONDecoder().decode(ReadTexture.self, from: saved) == texture)
    }
    #expect(ReadTexture(name: "zig zag") == .pattern("Zig zag"))
    // Names this build does not know, such as the earlier Stripes, fall back to none.
    #expect(ReadTexture(name: "Stripes") == .none)
    #expect(ReadTexture(name: "image:not-an-id") == .none)
}

@Test func savedColoursSurviveAFieldTheyDoNotKnow() throws {
    let saved = #"{"forward": {"red": 0.1, "green": 0.2, "blue": 0.3}, "texture": "Dots"}"#
    let colours = try JSONDecoder().decode(ReadColourSettings.self, from: Data(saved.utf8))
    #expect(colours.forward == RGB(red: 0.1, green: 0.2, blue: 0.3))
    #expect(colours.texture == .none)
    #expect(colours.a == ReadColourSettings().a)
    #expect(colours.baseTint == ReadColourSettings().baseTint)
}

@Test func aBaseColourSetPutsBackWhatItSaved() {
    var colours = ReadColourSettings()
    colours.g = RGB(red: 0.2, green: 0.9, blue: 0.1)
    colours.baseTint = 0.7
    let set = BaseColourSet(name: "Mine", from: colours)
    #expect(set.matches(colours))
    #expect(!BaseColourSet.standard.matches(colours))
    var changed = ReadColourSettings()
    changed.texture = .pattern("Weave")
    set.apply(to: &changed)
    #expect(set.matches(changed))
    #expect(changed.texture == .pattern("Weave"))
    #expect(BaseColourSet.standard.matches(ReadColourSettings()))
}

/// A flipped context, as every read view draws in, shows the pattern the
/// right way up: a downward diagonal runs down to the right.
@Test func aPatternIsDrawnTheRightWayUp() throws {
    let side = 16
    let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: CGFloat(side))
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    ReadTextureTiles.fill(.pattern("Light downward diagonal"), in: context)
    let pixels = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
    func inked(_ x: Int, _ y: Int) -> Bool { pixels[(y * side + x) * 4] < 255 }
    #expect(inked(0, 0) && inked(1, 1) && inked(2, 2) && inked(4, 0))
    #expect(!inked(1, 0) && !inked(0, 1))
}

/// An image is kept small and grey in REX's own folder, the file chosen is
/// only read, and nothing is written or removed over a source.
@Test func anImageTextureIsKeptApartFromItsFile() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let width = 600, height = 400
    let drawing = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for x in 0..<width {
        drawing.setFillColor(CGColor(red: CGFloat(x % 37) / 37, green: 0.4, blue: 0.6, alpha: 1))
        drawing.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    let chosen = folder.appendingPathComponent("chosen.png")
    let destination = try #require(CGImageDestinationCreateWithURL(chosen as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(drawing.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    let before = try Data(contentsOf: chosen)

    let was = ReadTextureStore.directory
    ReadTextureStore.directory = folder.appendingPathComponent("Textures")
    defer { ReadTextureStore.directory = was }
    let texture = try ReadTextureStore.add(chosen, against: [chosen.path])
    #expect(texture.name == "chosen")
    let kept = ReadTextureStore.url(for: texture.id)
    let source = try #require(CGImageSourceCreateWithURL(kept as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(max(image.width, image.height) == ReadTextureStore.largest)
    #expect(image.colorSpace?.model == .monochrome)
    #expect(try Data(contentsOf: chosen) == before)
    #expect(ReadTextureTiles.tile(.image(texture.id), dark: false, flipped: true) != nil)

    #expect(throws: ReadOnly.Refused.self) { try ReadTextureStore.remove(texture.id, against: [kept.path]) }
    #expect(FileManager.default.fileExists(atPath: kept.path))
    try ReadTextureStore.remove(texture.id, against: [chosen.path])
    #expect(!FileManager.default.fileExists(atPath: kept.path))
    #expect(try Data(contentsOf: chosen) == before)
}
