#if os(macOS)
import AppKit
#endif
import MarginsCore
import SwiftUI

private struct MarginsThemeKey: EnvironmentKey {
    static let defaultValue = ResolvedTheme.fallback
}

public extension EnvironmentValues {
    /// The active Margins theme for this window's appearance; SwiftUI chrome reads colors from it.
    var marginsTheme: ResolvedTheme {
        get { self[MarginsThemeKey.self] }
        set { self[MarginsThemeKey.self] = newValue }
    }
}

public extension Color {
    init(hex: String) {
        guard let rgba = ThemeColor.parse(hex) else {
            self = .primary
            return
        }
        self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }
}

public extension ResolvedTheme {
    func swiftUIColor(_ token: String) -> Color { Color(hex: color(token)) }
}

#if os(macOS)
/// Native sidebar material behind the instruction pane for themes that opt into vibrancy.
public struct SidebarMaterial: NSViewRepresentable {
    public init() {}
    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
#else
public struct SidebarMaterial: View {
    public init() {}
    public var body: some View {
        Rectangle().fill(.ultraThinMaterial)
    }
}
#endif

/// Paints a rail-style surface: the theme's rail color, or sidebar vibrancy tinted by it.
public struct ThemedRailBackground: View {
    @Environment(\.marginsTheme) private var theme

    public init() {}

    public var body: some View {
        if theme.chrome.sidebarVibrancy {
            ZStack {
                SidebarMaterial()
                theme.swiftUIColor("railBg").opacity(0.55)
            }
        } else {
            theme.swiftUIColor("railBg")
        }
    }
}

/// A theme palette token usable anywhere SwiftUI takes a ShapeStyle (fill, foregroundStyle, background).
public struct ThemeToken: ShapeStyle {
    public let name: String

    public init(name: String) {
        self.name = name
    }

    public func resolve(in environment: EnvironmentValues) -> Color {
        environment.marginsTheme.swiftUIColor(name)
    }
}

public extension ShapeStyle where Self == ThemeToken {
    static var themeRail: ThemeToken { ThemeToken(name: "railBg") }
    static var themeSheet: ThemeToken { ThemeToken(name: "sheetBg") }
    static var themeLine: ThemeToken { ThemeToken(name: "line") }
    static var themeAccent: ThemeToken { ThemeToken(name: "accent") }
    static var themeAccentBg: ThemeToken { ThemeToken(name: "accentBg") }
    static var themeThreadBg: ThemeToken { ThemeToken(name: "threadBg") }
    static var themeThreadAccent: ThemeToken { ThemeToken(name: "threadAccent") }
}
