import AppKit
import GBCore
import SwiftUI
import Perception
import UniformTypeIdentifiers

struct ReadColourSettings: Codable, Equatable {
    var forward = RGB(red: 0.88, green: 0.65, blue: 0.65)
    var reverse = RGB(red: 0.67, green: 0.67, blue: 0.88)
    var a = RGB(red: 0.08, green: 0.72, blue: 0.25)
    var c = RGB(red: 0.12, green: 0.55, blue: 1)
    var g = RGB(red: 1, green: 0.63, blue: 0.12)
    var t = RGB(red: 1, green: 0.24, blue: 0.30)
    var texture = ReadTexture.none
    var baseTint = 0.45
    /// CIGAR colours picked, by operation, M for M and =, H for H and P; an
    /// operation not here takes the theme's own.
    var cigar: [String: RGB] = [:]

    /// The CIGAR operations a colour is picked for, and what each covers.
    static let cigarOperations: [(key: String, label: String, meaning: String)] = [
        ("M", "M =", "aligned"), ("X", "X", "mismatch"), ("I", "I", "insertion"), ("D", "D", "deletion"),
        ("N", "N", "skip"), ("S", "S", "soft clip"), ("H", "H P", "hard clip, padding"),
    ]

    init() {}

    /// Each field optional on the way in, as the preferences' own are, so a
    /// field added later keeps the colours already saved.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = ReadColourSettings()
        func read<T: Decodable>(_ key: CodingKeys, _ standard: T) -> T {
            ((try? values.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? standard
        }
        forward = read(.forward, fallback.forward)
        reverse = read(.reverse, fallback.reverse)
        a = read(.a, fallback.a)
        c = read(.c, fallback.c)
        g = read(.g, fallback.g)
        t = read(.t, fallback.t)
        texture = read(.texture, fallback.texture)
        baseTint = read(.baseTint, fallback.baseTint)
        // By an operation's letter alone: two keys of one first letter, as a
        // file changed by hand can hold, ended REX as it opened.
        cigar = read(.cigar, fallback.cigar).filter { picked in Self.cigarOperations.contains { $0.key == picked.key } }
    }

    func base(_ call: UInt8) -> NSColor {
        switch call | 0x20 {
        case 97: a.nsColor
        case 99: c.nsColor
        case 103: g.nsColor
        case 116: t.nsColor
        default: NSColor.gray
        }
    }
}

/// The four base colours and how strongly a base's cell is tinted, saved
/// under a name: up to `limit` of them beside the Default.
struct BaseColourSet: Codable, Equatable, Identifiable {
    static let limit = 4
    static let standard = BaseColourSet(name: "Default", from: ReadColourSettings())

    var id = UUID()
    var name: String
    var a: RGB
    var c: RGB
    var g: RGB
    var t: RGB
    var strength: Double

    init(name: String, from colours: ReadColourSettings) {
        self.name = name
        a = colours.a
        c = colours.c
        g = colours.g
        t = colours.t
        strength = colours.baseTint
    }

    func matches(_ colours: ReadColourSettings) -> Bool {
        a == colours.a && c == colours.c && g == colours.g && t == colours.t && strength == colours.baseTint
    }

    func apply(to colours: inout ReadColourSettings) {
        colours.a = a
        colours.c = c
        colours.g = g
        colours.t = t
        colours.baseTint = strength
    }
}

/// The Display panel's More: the texture, the base colours and the clip
/// band, for every tab. The strand colours sit under Colour by.
struct ColoursPane: View {
    @Perception.Bindable var model: BrowserModel
    /// The saved set being renamed, and the name as typed.
    @State private var renaming: UUID?
    @State private var name = ""
    /// The saved set last used or saved, which Update writes the colours to.
    @State private var lastSet: UUID?

    var body: some View { WithPerceptionTracking { tracked } }

    private var tracked: some View {
        // Cards as the panel lays its own out, under its More.
        VStack(alignment: .leading, spacing: 14) {
            panelCard("Texture") { textures }
            panelCard("Bases") { bases }
            panelCard("CIGAR") { cigar }
            panelCard("Clip band") {
                Toggle("Highlight clips", isOn: $model.highlights.softClips)
                ColorPicker("Clip highlight", selection: Binding(
                    get: { Color(nsColor: model.highlights.softClipColour.nsColor) },
                    set: { model.highlights.softClipColour = RGB(NSColor($0)) }), supportsOpacity: false)
            }
            Button("Reset Colours") { model.readColours = ReadColourSettings() }
                .uiControlSize(.small)
        }
    }

    // MARK: Texture

    @ViewBuilder private var textures: some View {
        Text(textureName(model.readColours.texture))
            .font(.ui(size: 11)).cutShort(.middle)
            .namesASample()
        HStack(spacing: 4) {
            swatch(.none, help: "None")
            ForEach(model.preferences.customTextures) { custom in
                WithPerceptionTracking {
                    swatch(.image(custom.id), help: custom.name)
                        .contextMenu { Button("Remove This Image") { removeTexture(custom) } }
                }
            }
            Button { addTexture() } label: {
                Image(systemName: "plus").font(.ui(size: 10, weight: .semibold))
                    .frame(width: 30 * Theme.uiScale, height: 18 * Theme.uiScale)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.swiftUIGrid, lineWidth: 1))
                    .contentShape(Rectangle())
                    .accessibilityLabel("Add an image as a texture")
            }
            .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim)
            .help("Add an image as a texture")
            .tourTarget("texture:add")
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 4) {
            ForEach(ReadPattern.all, id: \.name) { pattern in
                WithPerceptionTracking { swatch(.pattern(pattern.name), help: pattern.name) }
            }
        }
        Text("PowerPoint's patterns, drawn darker over each read's own colour. An image is used in grey, so the colours still show. Right-click an image to remove it.")
            .panelNote()
    }

    private func textureName(_ texture: ReadTexture) -> String {
        guard case .image(let id) = texture else { return texture.name }
        return model.preferences.customTextures.first { $0.id == id }?.name ?? "Missing image"
    }

    private func swatch(_ texture: ReadTexture, help: String) -> some View {
        let selected = model.readColours.texture == texture
        return Button { model.readColours.texture = texture } label: {
            Image(nsImage: ReadTextureTiles.swatch(texture, colour: model.readColours.forward.nsColor))
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .stroke(selected ? Color(nsColor: Theme.selection) : Theme.swiftUIGrid, lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
                .accessibilityLabel(help)
        }
        .buttonStyle(.plain)
        .help(help)
        .tourTarget("texture:\(help)")
    }

    /// An image chosen here is kept in REX's own folder, small and grey.
    private func addTexture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose an image to use as a texture. REX keeps a small grey copy of it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let texture = try ReadTextureStore.add(url, against: model.openFiles)
            model.preferences.customTextures.append(texture)
            model.readColours.texture = .image(texture.id)
        } catch {
            model.diagnostics.record(error, what: "Could not add that image as a texture")
        }
    }

    private func removeTexture(_ custom: CustomTexture) {
        if model.readColours.texture == .image(custom.id) { model.readColours.texture = .none }
        model.preferences.customTextures.removeAll { $0.id == custom.id }
        try? ReadTextureStore.remove(custom.id, against: model.openFiles)
    }

    // MARK: Bases

    @ViewBuilder private var bases: some View {
        let sets = model.preferences.baseColourSets
        baseSetRow(BaseColourSet.standard, saved: false)
        ForEach(sets) { set in
            WithPerceptionTracking { baseSetRow(set, saved: true) }
        }
        HStack(spacing: 12) {
            colour("A", \.a)
            colour("C", \.c)
            colour("G", \.g)
            colour("T", \.t)
        }
        Text("Base background strength").font(.ui(size: 10))
        Slider(value: Binding(get: { model.readColours.baseTint }, set: { model.readColours.baseTint = $0 }), in: 0.15...0.8)
        HStack(spacing: 6) {
            Button("Save as New") { saveNewSet() }
                .disabled(sets.count >= BaseColourSet.limit)
                .tourTarget("bases:save")
            if let last = sets.first(where: { $0.id == lastSet }), !last.matches(model.readColours) {
                Button("Update \u{201C}\(last.name)\u{201D}") { update(last) }
            }
            Spacer()
            Text("\(sets.count) of \(BaseColourSet.limit) saved").panelNote()
        }
        .uiControlSize(.small)
        Text("Click a row to use its colours. Letters use a pale background for contrast; the slider changes blocks and tinted cells.")
            .panelNote()
    }

    private func baseSetRow(_ set: BaseColourSet, saved: Bool) -> some View {
        let inUse = set.matches(model.readColours)
        return HStack(spacing: 6) {
            Image(systemName: inUse ? "largecircle.fill.circle" : "circle")
                .font(.ui(size: 10))
                .foregroundStyle(inUse ? Color(nsColor: Theme.selection) : Theme.swiftUIDim)
            if renaming == set.id {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder).font(.ui(size: 11)).frame(maxWidth: 130 * Theme.uiScale)
                    .onSubmit { rename(set) }
            } else {
                Text(set.name).font(.ui(size: 11)).lineLimit(1)
            }
            Spacer(minLength: 6)
            HStack(spacing: 2) {
                baseChip("A", set.a, strength: set.strength)
                baseChip("C", set.c, strength: set.strength)
                baseChip("G", set.g, strength: set.strength)
                baseChip("T", set.t, strength: set.strength)
            }
            if saved {
                Button { renaming = set.id; name = set.name } label: {
                    Image(systemName: "pencil").accessibilityLabel("Rename \(set.name)")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim).help("Rename")
                Button { remove(set) } label: {
                    Image(systemName: "xmark").accessibilityLabel("Remove \(set.name)")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.swiftUIDim).help("Remove this set")
            }
        }
        .contentShape(Rectangle())
        // A click applies the set, not a selection of its name.
        .textSelection(.disabled)
        .onTapGesture { apply(set, saved: saved) }
        .tourTarget("bases:\(set.name)")
    }

    /// A base as a read shows it with letters on: its letter over a cell
    /// tinted by the set's strength.
    private func baseChip(_ letter: String, _ colour: RGB, strength: Double) -> some View {
        let cell = colour.nsColor.blended(withFraction: 1 - strength, of: Theme.background) ?? colour.nsColor
        return Text(letter)
            .font(.ui(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.mode == .light ? Color.black : Color.white)
            .frame(width: 16 * Theme.uiScale, height: 15 * Theme.uiScale)
            .background(Color(nsColor: cell), in: RoundedRectangle(cornerRadius: 2))
    }

    private func apply(_ set: BaseColourSet, saved: Bool) {
        var colours = model.readColours
        set.apply(to: &colours)
        model.readColours = colours
        lastSet = saved ? set.id : nil
    }

    private func saveNewSet() {
        let names = Set(model.preferences.baseColourSets.map(\.name))
        let free = (1...).lazy.map { "Colours \($0)" }.first { !names.contains($0) } ?? "Colours"
        let set = BaseColourSet(name: free, from: model.readColours)
        model.preferences.baseColourSets.append(set)
        lastSet = set.id
        renaming = set.id
        name = set.name
    }

    private func update(_ set: BaseColourSet) {
        guard let index = model.preferences.baseColourSets.firstIndex(where: { $0.id == set.id }) else { return }
        var updated = BaseColourSet(name: set.name, from: model.readColours)
        updated.id = set.id
        model.preferences.baseColourSets[index] = updated
    }

    private func rename(_ set: BaseColourSet) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let index = model.preferences.baseColourSets.firstIndex(where: { $0.id == set.id }) {
            model.preferences.baseColourSets[index].name = trimmed
        }
        renaming = nil
    }

    private func remove(_ set: BaseColourSet) {
        model.preferences.baseColourSets.removeAll { $0.id == set.id }
        if lastSet == set.id { lastSet = nil }
        if renaming == set.id { renaming = nil }
    }

    // MARK: CIGAR

    /// Each CIGAR operation's colour, wherever a CIGAR is written: the
    /// theme's own until one is picked, and Default puts them all back.
    @ViewBuilder private var cigar: some View {
        let operations = ReadColourSettings.cigarOperations
        // Read here, so a colour picked draws the example again; the theme
        // has it by then.
        let picked = model.readColours.cigar
        HStack(spacing: 12) { ForEach(operations.prefix(4), id: \.key) { cigarWell($0) } }
        HStack(spacing: 12) { ForEach(operations.dropFirst(4), id: \.key) { cigarWell($0) } }
        Text(CigarText.attributed("12S40M2I30M5D20M300N25M1X3H"))
            .font(.ui(size: 11, design: .monospaced))
            .textSelection(.enabled)
        HStack(spacing: 6) {
            Button("Default") { model.readColours.cigar = [:] }
                .disabled(picked.isEmpty)
                .help("REX's own CIGAR colours, which light, dark and Matrix each draw in their way")
                .tourTarget("cigar:default")
            Spacer()
        }
        .uiControlSize(.small)
        Text("Every CIGAR REX writes, in cards, the SAM line, MC, SA and XA, and realignments. A colour picked here is "
             + "used in light, dark and Matrix alike.")
            .panelNote()
    }

    private func cigarWell(_ operation: (key: String, label: String, meaning: String)) -> some View {
        ColorPicker(operation.label, selection: Binding(
            get: { Color(nsColor: model.readColours.cigar[operation.key]?.nsColor ?? Theme.defaultCigar(Character(operation.key))) },
            set: { model.readColours.cigar[operation.key] = RGB(NSColor($0)) }), supportsOpacity: false)
            .font(.ui(size: 10, design: .monospaced))
            .help(operation.meaning.prefix(1).uppercased() + operation.meaning.dropFirst())
            .tourTarget("cigar:\(operation.key)")
    }

    private func colour(_ label: String, _ key: WritableKeyPath<ReadColourSettings, RGB>) -> some View {
        ColorPicker(label, selection: Binding(
            get: { Color(nsColor: model.readColours[keyPath: key].nsColor) },
            set: { model.readColours[keyPath: key] = RGB(NSColor($0)) }), supportsOpacity: false)
            .font(.ui(size: 10))
    }
}
