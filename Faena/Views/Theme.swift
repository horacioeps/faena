import SwiftUI

/// Things 3-style look: colors, font sizes and the font scale changed with ⌘+ / ⌘− (or the A− / A+ buttons on the Mac, or
/// Ajustes on iPhone and iPad).
enum Theme {
    static let blue = Color(red: 0.11, green: 0.49, blue: 0.96)
    static let yellow = Color(red: 0.99, green: 0.78, blue: 0.10)
    static let red = Color(red: 0.95, green: 0.25, blue: 0.29)
    static let teal = Color(red: 0.20, green: 0.68, blue: 0.70)
    static let green = Color(red: 0.25, green: 0.70, blue: 0.40)
    static let orange = Color(red: 0.98, green: 0.55, blue: 0.13)
    static let indigo = Color(red: 0.36, green: 0.40, blue: 0.85)
    static let beige = Color(red: 0.80, green: 0.68, blue: 0.40)
    static let sidebar = Color(red: 0.95, green: 0.96, blue: 0.98)
    static let pillFill = Color.secondary.opacity(0.13)
    /// Selected row: very light blue, as in Things.
    static let selection = Color(red: 0.11, green: 0.49, blue: 0.96).opacity(0.13)
}

/// Card and panel spacing: 8 within a group, 12 at the edges, 20 between groups, 32 between areas. Each step is about 1.6
/// times the previous one.
enum Gap {
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 20
    static let xl: CGFloat = 32
}

/// Font scale saved in UserDefaults («fontScale»).
enum FontScale {
    static let key = "fontScale"
    static let range: ClosedRange<Double> = 0.8...1.8
    static let step = 0.1

    static func bigger(_ v: Double) -> Double { clamp(v + step) }
    static func smaller(_ v: Double) -> Double { clamp(v - step) }

    /// Rounds to one decimal and stays within range (also fixes old out-of-range values).
    static func clamp(_ v: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, (v * 10).rounded() / 10))
    }
}

extension EnvironmentValues {
    @Entry var fontScale: Double = 1
}

/// Base sizes. On the Mac they are fixed points; on iOS they also follow the system text size.
enum TextRole {
    case listTitle, header, sidebar, title, meta, pill

    var size: CGFloat {
        #if os(macOS)
        switch self {
        case .listTitle: 26
        case .header: 15
        case .sidebar: 15
        case .title: 15
        case .meta: 13
        case .pill: 13
        }
        #else
        switch self {
        case .listTitle: 28
        case .header: 16
        case .sidebar: 17
        case .title: 17
        case .meta: 13
        case .pill: 13
        }
        #endif
    }

    var weight: Font.Weight {
        switch self {
        case .listTitle: .bold
        case .header: .semibold
        case .sidebar: .medium
        default: .regular
        }
    }
}

private struct ScaledText: ViewModifier {
    @Environment(\.fontScale) private var scale
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(_ role: TextRole, weight: Font.Weight?) {
        _size = ScaledMetric(wrappedValue: role.size, relativeTo: .body)
        self.weight = weight ?? role.weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight))
    }
}

/// Measure that grows with the font scale (for checkboxes and icons).
private struct ScaledFrame: ViewModifier {
    @Environment(\.fontScale) private var scale
    @ScaledMetric private var side: CGFloat

    init(_ side: CGFloat) { _side = ScaledMetric(wrappedValue: side, relativeTo: .body) }

    func body(content: Content) -> some View {
        content.frame(width: side * scale, height: side * scale)
    }
}

extension View {
    func textRole(_ role: TextRole, weight: Font.Weight? = nil) -> some View {
        modifier(ScaledText(role, weight: weight))
    }

    func scaledSquare(_ side: CGFloat) -> some View { modifier(ScaledFrame(side)) }
}

/// Button or menu icon with a fixed size that grows with the font scale (menu icons ignore the font, so they are drawn
/// with a frame).
struct ToolIcon: View {
    let name: String
    var side: CGFloat = 16

    init(_ name: String, side: CGFloat = 16) {
        self.name = name
        self.side = side
    }

    var body: some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .scaledSquare(side)
    }
}

/// Gray tag pill, like the ones in Things.
struct Pill: View {
    let text: String
    var selected = false
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .textRole(.pill, weight: selected ? .semibold : .regular)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(selected ? Color.white : tint)
            .background(Capsule().fill(selected ? Theme.blue : Theme.pillFill))
    }
}

/// A− / A+ buttons (Mac toolbar).
struct FontSizeButtons: View {
    @AppStorage(FontScale.key) private var fontScale = 1.0

    var body: some View {
        ControlGroup {
            Button { fontScale = FontScale.smaller(fontScale) } label: {
                Label("Letra más pequeña", systemImage: "textformat.size.smaller")
            }
            .disabled(fontScale <= FontScale.range.lowerBound)
            Button { fontScale = FontScale.bigger(fontScale) } label: {
                Label("Letra más grande", systemImage: "textformat.size.larger")
            }
            .disabled(fontScale >= FontScale.range.upperBound)
        }
        .help("Tamaño de letra (⌘+ y ⌘−; ⌘0 vuelve al normal)")
    }
}
