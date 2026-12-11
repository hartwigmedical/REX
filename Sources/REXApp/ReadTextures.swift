import AppKit
import GBCore
import ImageIO
import os
import UniformTypeIdentifiers

/// One of PowerPoint's pattern fills: eight rows of eight pixels, the top row
/// first and each row's left pixel in its top bit, drawn a point a pixel.
struct ReadPattern: Hashable {
    let name: String
    let rows: [UInt8]

    /// In the order of PowerPoint's gallery, eight to a row.
    static let all: [ReadPattern] = [
        ReadPattern(name: "5%", rows: [0x80, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00]),
        ReadPattern(name: "10%", rows: [0x80, 0x00, 0x08, 0x00, 0x80, 0x00, 0x08, 0x00]),
        ReadPattern(name: "20%", rows: [0x88, 0x00, 0x22, 0x00, 0x88, 0x00, 0x22, 0x00]),
        ReadPattern(name: "25%", rows: [0x88, 0x22, 0x88, 0x22, 0x88, 0x22, 0x88, 0x22]),
        ReadPattern(name: "30%", rows: [0xAA, 0x44, 0xAA, 0x11, 0xAA, 0x44, 0xAA, 0x11]),
        ReadPattern(name: "40%", rows: [0xAA, 0x55, 0xAA, 0x44, 0xAA, 0x55, 0xAA, 0x11]),
        ReadPattern(name: "50%", rows: [0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55]),
        ReadPattern(name: "60%", rows: [0x55, 0xAA, 0x55, 0xBB, 0x55, 0xAA, 0x55, 0xEE]),
        ReadPattern(name: "70%", rows: [0x55, 0xBB, 0x55, 0xEE, 0x55, 0xBB, 0x55, 0xEE]),
        ReadPattern(name: "75%", rows: [0x77, 0xDD, 0x77, 0xDD, 0x77, 0xDD, 0x77, 0xDD]),
        ReadPattern(name: "80%", rows: [0x77, 0xFF, 0xDD, 0xFF, 0x77, 0xFF, 0xDD, 0xFF]),
        ReadPattern(name: "90%", rows: [0x7F, 0xFF, 0xF7, 0xFF, 0x7F, 0xFF, 0xF7, 0xFF]),
        ReadPattern(name: "Dark horizontal", rows: [0xFF, 0xFF, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00]),
        ReadPattern(name: "Dark vertical", rows: [0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0xCC, 0xCC]),
        ReadPattern(name: "Dark downward diagonal", rows: [0xCC, 0x66, 0x33, 0x99, 0xCC, 0x66, 0x33, 0x99]),
        ReadPattern(name: "Dark upward diagonal", rows: [0x33, 0x66, 0xCC, 0x99, 0x33, 0x66, 0xCC, 0x99]),
        ReadPattern(name: "Small checker board", rows: [0xCC, 0xCC, 0x33, 0x33, 0xCC, 0xCC, 0x33, 0x33]),
        ReadPattern(name: "Trellis", rows: [0xFF, 0x66, 0xFF, 0x99, 0xFF, 0x66, 0xFF, 0x99]),
        ReadPattern(name: "Light horizontal", rows: [0xFF, 0x00, 0x00, 0x00, 0xFF, 0x00, 0x00, 0x00]),
        ReadPattern(name: "Light vertical", rows: [0x88, 0x88, 0x88, 0x88, 0x88, 0x88, 0x88, 0x88]),
        ReadPattern(name: "Light downward diagonal", rows: [0x88, 0x44, 0x22, 0x11, 0x88, 0x44, 0x22, 0x11]),
        ReadPattern(name: "Light upward diagonal", rows: [0x11, 0x22, 0x44, 0x88, 0x11, 0x22, 0x44, 0x88]),
        ReadPattern(name: "Small grid", rows: [0xFF, 0x88, 0x88, 0x88, 0xFF, 0x88, 0x88, 0x88]),
        ReadPattern(name: "Dotted diamond", rows: [0x80, 0x00, 0x22, 0x00, 0x08, 0x00, 0x22, 0x00]),
        ReadPattern(name: "Wide downward diagonal", rows: [0xC1, 0xE0, 0x70, 0x38, 0x1C, 0x0E, 0x07, 0x83]),
        ReadPattern(name: "Wide upward diagonal", rows: [0x83, 0x07, 0x0E, 0x1C, 0x38, 0x70, 0xE0, 0xC1]),
        ReadPattern(name: "Dashed upward diagonal", rows: [0x00, 0x00, 0x11, 0x22, 0x44, 0x88, 0x00, 0x00]),
        ReadPattern(name: "Dashed downward diagonal", rows: [0x00, 0x00, 0x88, 0x44, 0x22, 0x11, 0x00, 0x00]),
        ReadPattern(name: "Narrow vertical", rows: [0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA]),
        ReadPattern(name: "Narrow horizontal", rows: [0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00]),
        ReadPattern(name: "Dashed vertical", rows: [0x80, 0x80, 0x80, 0x80, 0x08, 0x08, 0x08, 0x08]),
        ReadPattern(name: "Dashed horizontal", rows: [0xF0, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00, 0x00]),
        ReadPattern(name: "Large confetti", rows: [0xC0, 0xC6, 0x06, 0x00, 0x30, 0x33, 0x03, 0x00]),
        ReadPattern(name: "Large grid", rows: [0xFF, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80]),
        ReadPattern(name: "Horizontal brick", rows: [0xFF, 0x80, 0x80, 0x80, 0xFF, 0x08, 0x08, 0x08]),
        ReadPattern(name: "Large checker board", rows: [0xF0, 0xF0, 0xF0, 0xF0, 0x0F, 0x0F, 0x0F, 0x0F]),
        ReadPattern(name: "Small confetti", rows: [0x80, 0x08, 0x40, 0x02, 0x10, 0x01, 0x20, 0x04]),
        ReadPattern(name: "Zig zag", rows: [0x81, 0x42, 0x24, 0x18, 0x81, 0x42, 0x24, 0x18]),
        ReadPattern(name: "Solid diamond", rows: [0x10, 0x38, 0x7C, 0xFE, 0x7C, 0x38, 0x10, 0x00]),
        ReadPattern(name: "Diagonal brick", rows: [0x01, 0x02, 0x04, 0x08, 0x18, 0x24, 0x42, 0x81]),
        ReadPattern(name: "Outlined diamond", rows: [0x82, 0x44, 0x28, 0x10, 0x28, 0x44, 0x82, 0x01]),
        ReadPattern(name: "Plaid", rows: [0xAA, 0x55, 0xAA, 0x55, 0xF0, 0xF0, 0xF0, 0xF0]),
        ReadPattern(name: "Sphere", rows: [0x77, 0x89, 0x8F, 0x8F, 0x77, 0x98, 0xF8, 0xF8]),
        ReadPattern(name: "Weave", rows: [0x88, 0x54, 0x22, 0x45, 0x88, 0x14, 0x22, 0x51]),
        ReadPattern(name: "Dotted grid", rows: [0xAA, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00]),
        ReadPattern(name: "Divot", rows: [0x00, 0x10, 0x08, 0x10, 0x00, 0x01, 0x80, 0x01]),
        ReadPattern(name: "Shingle", rows: [0x03, 0x84, 0x48, 0x30, 0x0C, 0x02, 0x01, 0x01]),
        ReadPattern(name: "Wave", rows: [0x00, 0x60, 0x90, 0x09, 0x06, 0x00, 0x00, 0x00]),
    ]

    static func named(_ name: String) -> ReadPattern? {
        all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func isSet(x: Int, y: Int) -> Bool { rows[y & 7] & (0x80 >> (x & 7)) != 0 }
}

/// What fills a read's body over its colour: nothing, one of the patterns,
/// or an image added in the Colours pane. Saved as its name, the pattern's
/// own or `image:` and the image's id.
enum ReadTexture: Hashable, Codable {
    case none
    case pattern(String)
    case image(UUID)

    init(name: String) {
        if name.hasPrefix("image:"), let id = UUID(uuidString: String(name.dropFirst(6))) {
            self = .image(id)
        } else if let pattern = ReadPattern.named(name) {
            self = .pattern(pattern.name)
        } else {
            self = .none
        }
    }

    var name: String {
        switch self {
        case .none: "None"
        case .pattern(let name): name
        case .image(let id): "image:" + id.uuidString
        }
    }

    init(from decoder: Decoder) throws {
        self.init(name: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}

/// Textures as tiles to fill a read with, each made once and kept, since
/// every band draws them on its own thread.
///
/// A tile is ink only, black over a light theme and white over a dark one,
/// so a read keeps its colour and the pattern shades it. Its rows are stored
/// bottom up for a flipped context, where an image draws upside down.
enum ReadTextureTiles {
    struct Tile {
        let image: CGImage
        /// In points: a pattern's pixel is a point, an image's pixel half of
        /// one, which is a pixel of a Retina screen.
        let size: CGSize
    }

    /// How dark a pattern's pixel makes the read under it, and an image's
    /// darkest.
    static let patternInk = 0.2
    static let imageInk = 0.3

    private struct Key: Hashable {
        let texture: ReadTexture
        let dark: Bool
        let flipped: Bool
    }

    private static let made = OSAllocatedUnfairLock(initialState: [Key: Tile?]())

    static func tile(_ texture: ReadTexture, dark: Bool, flipped: Bool) -> Tile? {
        let key = Key(texture: texture, dark: dark, flipped: flipped)
        if let kept = made.withLockUnchecked({ $0[key] }) { return kept }
        let tile: Tile?
        switch texture {
        case .none: tile = nil
        case .pattern(let name): tile = ReadPattern.named(name).flatMap { patternTile($0, dark: dark, flipped: flipped) }
        case .image(let id): tile = imageTile(ReadTextureStore.url(for: id), dark: dark, flipped: flipped)
        }
        made.withLockUnchecked { $0[key] = tile }
        return tile
    }

    /// Fills the clip with `texture`, a tile's corner on every multiple of
    /// its size from the view's origin, so a band and the view drawing
    /// itself lay the pattern down on the same pixels. Each tile is placed
    /// here: Core Graphics' own tiling starts from the bitmap's corner,
    /// which is a band's, not the view's.
    static func fill(_ texture: ReadTexture, in context: CGContext) {
        guard texture != .none,
              let tile = tile(texture, dark: Theme.mode != .light, flipped: context.ctm.d < 0) else { return }
        let area = context.boundingBoxOfClipPath
        guard !area.isNull, !area.isEmpty else { return }
        context.saveGState()
        context.interpolationQuality = .none
        let width = tile.size.width, height = tile.size.height
        var y = (area.minY / height).rounded(.down) * height
        while y < area.maxY {
            var x = (area.minX / width).rounded(.down) * width
            while x < area.maxX {
                context.draw(tile.image, in: CGRect(x: x, y: y, width: width, height: height))
                x += width
            }
            y += height
        }
        context.restoreGState()
    }

    /// `texture` over `colour`, as the Colours pane offers it.
    static func swatch(_ texture: ReadTexture, colour: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 30, height: 18), flipped: true) { rect in
            colour.setFill()
            rect.fill()
            if let context = NSGraphicsContext.current?.cgContext { fill(texture, in: context) }
            return true
        }
    }

    /// Lets an image be read again, after it is removed.
    static func forget(_ id: UUID) {
        made.withLockUnchecked { kept in kept = kept.filter { $0.key.texture != .image(id) } }
    }

    private static func patternTile(_ pattern: ReadPattern, dark: Bool, flipped: Bool) -> Tile? {
        let big = repeated((0..<64).map { pattern.isSet(x: $0 % 8, y: $0 / 8) ? patternInk : 0 },
                           width: 8, height: 8, toAtLeast: 128)
        return image(ink: big.ink, width: big.width, height: big.height, dark: dark, flipped: flipped)
            .map { Tile(image: $0, size: CGSize(width: big.width, height: big.height)) }
    }

    /// An image's grey, stretched to run from white to black, as ink: its
    /// darkest pixels the most.
    private static func imageTile(_ url: URL, dark: Bool, flipped: Bool) -> Tile? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let grey = ReadTextureStore.grey(picture) else { return nil }
        let width = picture.width, height = picture.height
        guard let lightest = grey.max(), let darkest = grey.min(), lightest > darkest else { return nil }
        let range = Double(lightest - darkest)
        let big = repeated(grey.map { Double(lightest - $0) / range * imageInk }, width: width, height: height,
                           toAtLeast: 256)
        return image(ink: big.ink, width: big.width, height: big.height, dark: dark, flipped: flipped)
            .map { Tile(image: $0, size: CGSize(width: Double(big.width) / 2, height: Double(big.height) / 2)) }
    }

    /// `ink` repeated across and down until it is at least `pixels` a side,
    /// so a view fills in a few dozen draws rather than thousands.
    private static func repeated(_ ink: [Double], width: Int, height: Int,
                                 toAtLeast pixels: Int) -> (ink: [Double], width: Int, height: Int) {
        let bigWidth = width * max(1, (pixels + width - 1) / width)
        let bigHeight = height * max(1, (pixels + height - 1) / height)
        var big = [Double](repeating: 0, count: bigWidth * bigHeight)
        for y in 0..<bigHeight {
            for x in 0..<bigWidth { big[y * bigWidth + x] = ink[(y % height) * width + x % width] }
        }
        return (big, bigWidth, bigHeight)
    }

    /// `ink`, top row first, as premultiplied black or white.
    private static func image(ink: [Double], width: Int, height: Int, dark: Bool, flipped: Bool) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let row = flipped ? height - 1 - y : y
            for x in 0..<width {
                let alpha = UInt8((ink[y * width + x] * 255).rounded())
                let at = (row * width + x) * 4
                let shade = dark ? alpha : 0
                pixels[at] = shade
                pixels[at + 1] = shade
                pixels[at + 2] = shade
                pixels[at + 3] = alpha
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// An image added as a texture, by the name of the file it came from.
struct CustomTexture: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
}

/// Images added as textures, each kept as a small grey PNG in REX's own
/// folder, so a texture stays when its file moves.
enum ReadTextureStore {
    struct Unreadable: Error, CustomStringConvertible {
        let name: String
        var description: String { "\(name) is not an image REX can read" }
    }

    /// The longest side an image is kept at.
    static let largest = 256

    nonisolated(unsafe) static var directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("REX/Textures")
    }()

    static func url(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".png") }

    /// Reads `file`, makes it at most `largest` pixels a side and grey, and
    /// keeps it under a new id. The file itself is only read.
    static func add(_ file: URL, against sources: [String?]) throws -> CustomTexture {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: largest] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let grey = grey(picture),
              let space = CGColorSpace(name: CGColorSpace.linearGray) ?? Optional(CGColorSpaceCreateDeviceGray()),
              let provider = CGDataProvider(data: Data(grey) as CFData),
              let image = CGImage(width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: picture.width, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw Unreadable(name: file.lastPathComponent) }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { throw Unreadable(name: file.lastPathComponent) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Unreadable(name: file.lastPathComponent) }
        let texture = CustomTexture(id: UUID(), name: file.deletingPathExtension().lastPathComponent)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try ReadOnly.write(png as Data, to: url(for: texture.id).path, against: sources)
        return texture
    }

    static func remove(_ id: UUID, against sources: [String?]) throws {
        let file = url(for: id)
        try ReadOnly.check(file.path, against: sources)
        try? FileManager.default.removeItem(at: file)
        ReadTextureTiles.forget(id)
    }

    /// `picture` as one grey byte a pixel, top row first, over white where
    /// it is transparent.
    static func grey(_ picture: CGImage) -> [UInt8]? {
        let width = picture.width, height = picture.height
        var bytes = [UInt8](repeating: 255, count: width * height)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? bytes : nil
    }
}
