import SwiftUI

/// Interface size, from Settings: everything with text in it made larger at
/// once, for a monitor where REX reads small. `Theme.uiScale` holds it.
enum InterfaceSize: Int, CaseIterable, Codable {
    case standard = 100, larger = 115, largest = 130

    var scale: CGFloat { CGFloat(rawValue) / 100 }
    var title: String { "\(rawValue)%" }
}

extension Font {
    /// A system font at `size` times Interface size: what every panel's text
    /// is set in, so the setting reaches all of it.
    static func ui(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * Theme.uiScale, weight: weight, design: design)
    }
}

extension View {
    /// A control a size larger once Interface size is past 100%, as the text
    /// in and around it has grown.
    func uiControlSize(_ size: ControlSize) -> some View {
        controlSize(Theme.uiScale < 1.1 ? size : size == .mini ? .small : size == .small ? .regular : size)
    }
}
