import AppKit
import SwiftUI

/// Groups shown in Settings so themes are easy to scan.
enum ThemeGroup: String, CaseIterable, Identifiable {
    case system
    case catppuccin
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .catppuccin: "Catppuccin"
        case .dark: "Dark"
        case .light: "Light"
        }
    }
}

/// Color themes available in Relay.
///
/// Raw values are persisted in `UserDefaults`, so they must stay stable.
enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case system
    case catppuccinFrappe = "catppuccin-frappe"
    case catppuccinMocha = "catppuccin-mocha"
    case catppuccinMacchiato = "catppuccin-macchiato"
    case catppuccinLatte = "catppuccin-latte"
    case tokyoNight = "tokyo-night"
    case dracula
    case nord
    case gruvboxDark = "gruvbox-dark"
    case rosePine = "rose-pine"
    case oneDark = "one-dark"
    case solarizedLight = "solarized-light"
    case gruvboxLight = "gruvbox-light"
    case rosePineDawn = "rose-pine-dawn"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .catppuccinFrappe: "Catppuccin Frappé"
        case .catppuccinMocha: "Catppuccin Mocha"
        case .catppuccinMacchiato: "Catppuccin Macchiato"
        case .catppuccinLatte: "Catppuccin Latte"
        case .tokyoNight: "Tokyo Night"
        case .dracula: "Dracula"
        case .nord: "Nord"
        case .gruvboxDark: "Gruvbox Dark"
        case .rosePine: "Rosé Pine"
        case .oneDark: "One Dark"
        case .solarizedLight: "Solarized Light"
        case .gruvboxLight: "Gruvbox Light"
        case .rosePineDawn: "Rosé Pine Dawn"
        }
    }

    /// Shorter label for dense UI like group grids where the group header already says "Catppuccin".
    var shortTitle: String {
        switch self {
        case .catppuccinFrappe: "Frappé"
        case .catppuccinMocha: "Mocha"
        case .catppuccinMacchiato: "Macchiato"
        case .catppuccinLatte: "Latte"
        default: title
        }
    }

    var group: ThemeGroup {
        switch self {
        case .system: .system
        case .catppuccinFrappe, .catppuccinMocha, .catppuccinMacchiato, .catppuccinLatte: .catppuccin
        case .tokyoNight, .dracula, .nord, .gruvboxDark, .rosePine, .oneDark: .dark
        case .solarizedLight, .gruvboxLight, .rosePineDawn: .light
        }
    }

    static func themes(in group: ThemeGroup) -> [AppTheme] {
        allCases.filter { $0.group == group }
    }

    var isCustom: Bool { self != .system }

    var nsAppearance: NSAppearance? {
        guard let palette else { return nil }
        return NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
    }

    var palette: ThemePalette? {
        switch self {
        case .system: nil
        case .catppuccinFrappe: .catppuccinFrappe
        case .catppuccinMocha: .catppuccinMocha
        case .catppuccinMacchiato: .catppuccinMacchiato
        case .catppuccinLatte: .catppuccinLatte
        case .tokyoNight: .tokyoNight
        case .dracula: .dracula
        case .nord: .nord
        case .gruvboxDark: .gruvboxDark
        case .rosePine: .rosePine
        case .oneDark: .oneDark
        case .solarizedLight: .solarizedLight
        case .gruvboxLight: .gruvboxLight
        case .rosePineDawn: .rosePineDawn
        }
    }

    // MARK: - Semantic Surfaces

    var canvasBackground: Color {
        palette.map { Color(hex: $0.canvas) } ?? Color(nsColor: .windowBackgroundColor)
    }

    var sidebarBackground: Color {
        palette.map { Color(hex: $0.sidebar) } ?? Color(nsColor: .underPageBackgroundColor)
    }

    /// Selected sidebar row fill on custom themes, replacing AppKit's unfocused gray highlight.
    var sidebarSelection: Color {
        palette.map { Color(hex: $0.accent).opacity($0.isDark ? 0.22 : 0.16) } ?? Color.accentColor.opacity(0.2)
    }

    /// Muted foreground for sidebar headings and counts, kept above WCAG AA (4.5:1) across every palette.
    var sidebarSecondaryText: Color {
        palette.map { Color(hex: $0.text).opacity($0.isDark ? 0.78 : 0.90) } ?? .secondary
    }

    var cardBackground: Color {
        palette.map { Color(hex: $0.surface) } ?? Color(nsColor: .controlBackgroundColor)
    }

    var cardBorder: Color {
        palette.map { Color(hex: $0.border) } ?? Color.primary.opacity(0.07)
    }

    var cardHoverBorder: Color {
        palette.map { Color(hex: $0.borderHover) } ?? Color.primary.opacity(0.14)
    }

    var subtleSurface: Color {
        palette.map { Color(hex: $0.surface).opacity(0.75) } ?? Color.primary.opacity(0.04)
    }

    var chipBackground: Color {
        palette.map { Color(hex: $0.border).opacity(0.55) } ?? Color.primary.opacity(0.07)
    }

    var hoverFill: Color {
        palette.map { Color(hex: $0.text).opacity($0.isDark ? 0.06 : 0.05) } ?? Color.primary.opacity(0.05)
    }

    var codeBackground: Color {
        palette.map { Color(hex: $0.codeBackground) } ?? Color.primary.opacity(0.05)
    }

    var sectionFill: AnyShapeStyle {
        if let palette {
            return AnyShapeStyle(Color(hex: palette.sidebar))
        }
        return AnyShapeStyle(.quinary)
    }

    // MARK: - Text

    var primaryText: Color {
        palette.map { Color(hex: $0.text) } ?? .primary
    }

    var secondaryText: Color {
        palette.map { Color(hex: $0.subtext) } ?? .secondary
    }

    var tertiaryText: Color {
        palette.map { Color(hex: $0.mutedText) } ?? Color(nsColor: .tertiaryLabelColor)
    }

    var nsTextColor: NSColor {
        palette.map { NSColor(hex: $0.text) } ?? .textColor
    }

    var nsPlaceholderColor: NSColor {
        palette.map { NSColor(hex: $0.mutedText) } ?? .placeholderTextColor
    }

    var nsInsertionPointColor: NSColor {
        palette.map { NSColor(hex: $0.accent) } ?? .controlAccentColor
    }

    // MARK: - Accents & Status

    var accent: Color {
        palette.map { Color(hex: $0.accent) } ?? .accentColor
    }

    /// Readable text/icon color drawn on top of solid accent or alert fills.
    var accentForeground: Color {
        palette.map { Color(hex: $0.accentForeground) } ?? .white
    }

    var green: Color {
        palette.map { Color(hex: $0.green) } ?? Self.systemGreen
    }

    var red: Color {
        palette.map { Color(hex: $0.red) } ?? Self.systemRed
    }

    var amber: Color {
        palette.map { Color(hex: $0.amber) } ?? Self.systemAmber
    }

    var orange: Color {
        palette.map { Color(hex: $0.orange) } ?? Self.systemOrange
    }

    var blue: Color {
        palette.map { Color(hex: $0.blue) } ?? Self.systemBlue
    }

    var purple: Color {
        palette.map { Color(hex: $0.purple) } ?? Self.systemPurple
    }

    var indigo: Color {
        palette.map { Color(hex: $0.indigo) } ?? .indigo
    }

    var taskHues: [Color] {
        if let palette {
            return palette.taskHues.map(Color.init(hex:))
        }
        return [.blue, .purple, .pink, .orange, .teal, .green, .indigo, .brown]
    }

    // MARK: - System Adaptive Status Colors

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }

    private static let systemGreen = adaptive(light: 0x1A7F37, dark: 0x3FB950)
    private static let systemRed = adaptive(light: 0xCF222E, dark: 0xFF6B63)
    private static let systemAmber = adaptive(light: 0x9A6700, dark: 0xE3B341)
    private static let systemOrange = adaptive(light: 0xBC4C00, dark: 0xFF9F43)
    private static let systemBlue = adaptive(light: 0x0969DA, dark: 0x58A6FF)
    private static let systemPurple = adaptive(light: 0x8250DF, dark: 0xBC8CFF)
}

/// Complete sRGB hex palette for a custom theme.
struct ThemePalette: Sendable, Equatable {
    let isDark: Bool

    let canvas: UInt32
    let sidebar: UInt32
    let surface: UInt32
    let border: UInt32
    let borderHover: UInt32
    let codeBackground: UInt32

    let text: UInt32
    let subtext: UInt32
    let mutedText: UInt32

    let accent: UInt32
    let accentForeground: UInt32
    let green: UInt32
    let red: UInt32
    let amber: UInt32
    let orange: UInt32
    let blue: UInt32
    let purple: UInt32
    let indigo: UInt32
    let taskHues: [UInt32]

    // Official Catppuccin v1.8.0 palettes (matching ios/Relay/Theme/CatppuccinPalette.swift).
    static let catppuccinFrappe = ThemePalette(
        isDark: true,
        canvas: 0x303446,
        sidebar: 0x292C3C,
        surface: 0x414559,
        border: 0x51576D,
        borderHover: 0x626880,
        codeBackground: 0x232634,
        text: 0xC6D0F5,
        subtext: 0xA5ADCE,
        mutedText: 0x838BA7,
        accent: 0xCA9EE6,
        accentForeground: 0x232634,
        green: 0xA6D189,
        red: 0xE78284,
        amber: 0xE5C890,
        orange: 0xEF9F76,
        blue: 0x8CAAEE,
        purple: 0xCA9EE6,
        indigo: 0xBABBF1,
        taskHues: [0x8CAAEE, 0xCA9EE6, 0xF4B8E4, 0xEF9F76, 0x81C8BE, 0xA6D189, 0xBABBF1, 0xE5C890]
    )

    static let catppuccinMocha = ThemePalette(
        isDark: true,
        canvas: 0x1E1E2E,
        sidebar: 0x181825,
        surface: 0x313244,
        border: 0x45475A,
        borderHover: 0x585B70,
        codeBackground: 0x11111B,
        text: 0xCDD6F4,
        subtext: 0xA6ADC8,
        mutedText: 0x7F849C,
        accent: 0xCBA6F7,
        accentForeground: 0x11111B,
        green: 0xA6E3A1,
        red: 0xF38BA8,
        amber: 0xF9E2AF,
        orange: 0xFAB387,
        blue: 0x89B4FA,
        purple: 0xCBA6F7,
        indigo: 0xB4BEFE,
        taskHues: [0x89B4FA, 0xCBA6F7, 0xF5C2E7, 0xFAB387, 0x94E2D5, 0xA6E3A1, 0xB4BEFE, 0xF9E2AF]
    )

    static let catppuccinMacchiato = ThemePalette(
        isDark: true,
        canvas: 0x24273A,
        sidebar: 0x1E2030,
        surface: 0x363A4F,
        border: 0x494D64,
        borderHover: 0x5B6078,
        codeBackground: 0x181926,
        text: 0xCAD3F5,
        subtext: 0xA5ADCB,
        mutedText: 0x8087A2,
        accent: 0xC6A0F6,
        accentForeground: 0x181926,
        green: 0xA6DA95,
        red: 0xED8796,
        amber: 0xEED49F,
        orange: 0xF5A97F,
        blue: 0x8AADF4,
        purple: 0xC6A0F6,
        indigo: 0xB7BDF8,
        taskHues: [0x8AADF4, 0xC6A0F6, 0xF5BDE6, 0xF5A97F, 0x8BD5CA, 0xA6DA95, 0xB7BDF8, 0xEED49F]
    )

    static let catppuccinLatte = ThemePalette(
        isDark: false,
        canvas: 0xEFF1F5,
        sidebar: 0xE6E9EF,
        surface: 0xF8F9FB,
        border: 0xCCD0DA,
        borderHover: 0xBCC0CC,
        codeBackground: 0xE6E9EF,
        text: 0x4C4F69,
        subtext: 0x6C6F85,
        mutedText: 0x8C8FA1,
        accent: 0x8839EF,
        accentForeground: 0xEFF1F5,
        green: 0x40A02B,
        red: 0xD20F39,
        amber: 0xDF8E1D,
        orange: 0xFE640B,
        blue: 0x1E66F5,
        purple: 0x8839EF,
        indigo: 0x7287FD,
        taskHues: [0x1E66F5, 0x8839EF, 0xEA76CB, 0xFE640B, 0x179299, 0x40A02B, 0x7287FD, 0xDF8E1D]
    )

    static let tokyoNight = ThemePalette(
        isDark: true,
        canvas: 0x1A1B26,
        sidebar: 0x16161E,
        surface: 0x24283B,
        border: 0x3B4261,
        borderHover: 0x545C7E,
        codeBackground: 0x16161E,
        text: 0xC0CAF5,
        subtext: 0xA9B1D6,
        mutedText: 0x737AA2,
        accent: 0x7AA2F7,
        accentForeground: 0x15161E,
        green: 0x9ECE6A,
        red: 0xF7768E,
        amber: 0xE0AF68,
        orange: 0xFF9E64,
        blue: 0x7AA2F7,
        purple: 0xBB9AF7,
        indigo: 0x9D7CD8,
        taskHues: [0x7AA2F7, 0xBB9AF7, 0xF7768E, 0xFF9E64, 0x7DCFFF, 0x9ECE6A, 0x9D7CD8, 0xE0AF68]
    )

    static let dracula = ThemePalette(
        isDark: true,
        canvas: 0x282A36,
        sidebar: 0x21222C,
        surface: 0x343746,
        border: 0x44475A,
        borderHover: 0x6272A4,
        codeBackground: 0x1E1F29,
        text: 0xF8F8F2,
        subtext: 0xBFBFD0,
        mutedText: 0x7B88B8,
        accent: 0xBD93F9,
        accentForeground: 0x21222C,
        green: 0x50FA7B,
        red: 0xFF5555,
        amber: 0xF1FA8C,
        orange: 0xFFB86C,
        blue: 0x8BE9FD,
        purple: 0xBD93F9,
        indigo: 0xFF79C6,
        taskHues: [0x8BE9FD, 0xBD93F9, 0xFF79C6, 0xFFB86C, 0x50FA7B, 0xF1FA8C, 0xFF5555, 0x9580FF]
    )

    static let nord = ThemePalette(
        isDark: true,
        canvas: 0x2E3440,
        sidebar: 0x272C36,
        surface: 0x3B4252,
        border: 0x4C566A,
        borderHover: 0x5E6B84,
        codeBackground: 0x242933,
        text: 0xECEFF4,
        subtext: 0xD8DEE9,
        mutedText: 0x8F9BB0,
        accent: 0x88C0D0,
        accentForeground: 0x2E3440,
        green: 0xA3BE8C,
        red: 0xBF616A,
        amber: 0xEBCB8B,
        orange: 0xD08770,
        blue: 0x81A1C1,
        purple: 0xB48EAD,
        indigo: 0x5E81AC,
        taskHues: [0x88C0D0, 0xB48EAD, 0xBF616A, 0xD08770, 0x8FBCBB, 0xA3BE8C, 0x81A1C1, 0xEBCB8B]
    )

    static let gruvboxDark = ThemePalette(
        isDark: true,
        canvas: 0x282828,
        sidebar: 0x1D2021,
        surface: 0x3C3836,
        border: 0x504945,
        borderHover: 0x665C54,
        codeBackground: 0x1D2021,
        text: 0xEBDBB2,
        subtext: 0xBDAE93,
        mutedText: 0x928374,
        accent: 0xFABD2F,
        accentForeground: 0x1D2021,
        green: 0xB8BB26,
        red: 0xFB4934,
        amber: 0xFABD2F,
        orange: 0xFE8019,
        blue: 0x83A598,
        purple: 0xD3869B,
        indigo: 0x8EC07C,
        taskHues: [0x83A598, 0xD3869B, 0xFB4934, 0xFE8019, 0x8EC07C, 0xB8BB26, 0xFABD2F, 0xD65D0E]
    )

    static let rosePine = ThemePalette(
        isDark: true,
        canvas: 0x191724,
        sidebar: 0x151320,
        surface: 0x26233A,
        border: 0x403D52,
        borderHover: 0x524F67,
        codeBackground: 0x151320,
        text: 0xE0DEF4,
        subtext: 0x908CAA,
        mutedText: 0x7E7A96,
        accent: 0xC4A7E7,
        accentForeground: 0x191724,
        green: 0x9CCFD8,
        red: 0xEB6F92,
        amber: 0xF6C177,
        orange: 0xEBBCBA,
        blue: 0x6FB1C7,
        purple: 0xC4A7E7,
        indigo: 0x908CAA,
        taskHues: [0x6FB1C7, 0xC4A7E7, 0xEB6F92, 0xF6C177, 0x9CCFD8, 0x3E8FB0, 0xEBBCBA, 0xEA9A97]
    )

    static let oneDark = ThemePalette(
        isDark: true,
        canvas: 0x282C34,
        sidebar: 0x21252B,
        surface: 0x2F343F,
        border: 0x3E4451,
        borderHover: 0x545D6E,
        codeBackground: 0x1D2026,
        text: 0xABB2BF,
        subtext: 0x8A919E,
        mutedText: 0x6B7280,
        accent: 0x61AFEF,
        accentForeground: 0x1D2026,
        green: 0x98C379,
        red: 0xE06C75,
        amber: 0xE5C07B,
        orange: 0xD19A66,
        blue: 0x61AFEF,
        purple: 0xC678DD,
        indigo: 0x56B6C2,
        taskHues: [0x61AFEF, 0xC678DD, 0xE06C75, 0xD19A66, 0x56B6C2, 0x98C379, 0xE5C07B, 0xBE5046]
    )

    static let solarizedLight = ThemePalette(
        isDark: false,
        canvas: 0xFDF6E3,
        sidebar: 0xEEE8D5,
        surface: 0xFFFDF5,
        border: 0xDDD6C1,
        borderHover: 0xC5BEA8,
        codeBackground: 0xEEE8D5,
        text: 0x073642,
        subtext: 0x586E75,
        mutedText: 0x839496,
        accent: 0x268BD2,
        accentForeground: 0xFDF6E3,
        green: 0x859900,
        red: 0xDC322F,
        amber: 0xB58900,
        orange: 0xCB4B16,
        blue: 0x268BD2,
        purple: 0x6C71C4,
        indigo: 0x2AA198,
        taskHues: [0x268BD2, 0x6C71C4, 0xD33682, 0xCB4B16, 0x2AA198, 0x859900, 0xB58900, 0xDC322F]
    )

    static let gruvboxLight = ThemePalette(
        isDark: false,
        canvas: 0xFBF1C7,
        sidebar: 0xF2E5BC,
        surface: 0xFFF9E2,
        border: 0xDFD0A4,
        borderHover: 0xC7B68A,
        codeBackground: 0xEBDBB2,
        text: 0x3C3836,
        subtext: 0x665C54,
        mutedText: 0x928374,
        accent: 0xD65D0E,
        accentForeground: 0xFBF1C7,
        green: 0x79740E,
        red: 0xCC241D,
        amber: 0xB57614,
        orange: 0xAF3A03,
        blue: 0x076678,
        purple: 0x8F3F71,
        indigo: 0x427B58,
        taskHues: [0x076678, 0x8F3F71, 0xCC241D, 0xAF3A03, 0x427B58, 0x79740E, 0xB57614, 0xD65D0E]
    )

    static let rosePineDawn = ThemePalette(
        isDark: false,
        canvas: 0xFAF4ED,
        sidebar: 0xF2E9E1,
        surface: 0xFFFAF3,
        border: 0xDFDAD9,
        borderHover: 0xCECACD,
        codeBackground: 0xF2E9E1,
        text: 0x575279,
        subtext: 0x797593,
        mutedText: 0x9893A5,
        accent: 0x907AA9,
        accentForeground: 0xFFFAF3,
        green: 0x286983,
        red: 0xB4637A,
        amber: 0xEA9D34,
        orange: 0xD7827E,
        blue: 0x56949F,
        purple: 0x907AA9,
        indigo: 0x286983,
        taskHues: [0x56949F, 0x907AA9, 0xB4637A, 0xEA9D34, 0x286983, 0x56949F, 0xD7827E, 0x797593]
    )
}

/// The active color theme, remembered between launches and observed by every themed view.
@MainActor @Observable
final class ThemeStore {
    static let shared = ThemeStore()

    private static let key = "theme"

    var current: AppTheme {
        didSet {
            UserDefaults.standard.set(current.rawValue, forKey: Self.key)
            applyAppAppearance()
        }
    }

    private init() {
        if let saved = UserDefaults.standard.string(forKey: Self.key),
           let theme = AppTheme(rawValue: saved) {
            current = theme
        } else {
            current = .system
        }
    }

    /// Keeps AppKit windows, titlebars, alerts, and popovers aligned with the active theme.
    func applyAppAppearance() {
        NSApp?.appearance = current.nsAppearance
    }
}

extension Color {
    /// Creates an sRGB color from a 24-bit RGB hex literal.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

extension NSColor {
    /// Creates an sRGB NSColor from a 24-bit RGB hex literal.
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Applies the active theme's color scheme, accent tint, text hierarchy, and optional container fill.
enum RelayThemeSurface {
    case window
    case presented
}

private struct RelayThemeModifier: ViewModifier {
    let surface: RelayThemeSurface

    func body(content: Content) -> some View {
        let theme = ThemeStore.shared.current
        let primary: AnyShapeStyle = theme.isCustom ? AnyShapeStyle(theme.primaryText) : AnyShapeStyle(.primary)
        let secondary: AnyShapeStyle = theme.isCustom ? AnyShapeStyle(theme.secondaryText) : AnyShapeStyle(.secondary)
        let tertiary: AnyShapeStyle = theme.isCustom ? AnyShapeStyle(theme.tertiaryText) : AnyShapeStyle(.tertiary)
        let styled = content
            .foregroundStyle(primary, secondary, tertiary)
            .tint(theme.isCustom ? theme.accent : nil)
        // `surface` is fixed per call site, so switching on it keeps structural identity intact
        // across System ↔ custom theme changes (preserving scroll position and sheet state).
        switch surface {
        case .window:
            styled
                .containerBackground(
                    theme.isCustom ? AnyShapeStyle(theme.canvasBackground) : AnyShapeStyle(.windowBackground),
                    for: .window
                )
                // Hide AppKit's opaque system titlebar/toolbar strip so custom themes flow seamlessly to the top edge.
                .toolbarBackgroundVisibility(theme.isCustom ? .hidden : .automatic, for: .windowToolbar)
        case .presented:
            styled.presentationBackground(
                theme.isCustom ? AnyShapeStyle(theme.canvasBackground) : AnyShapeStyle(.regularMaterial)
            )
        }
    }
}

extension View {
    /// Installs the current Relay color theme on a window, sheet, or popover.
    func relayTheme(_ surface: RelayThemeSurface = .window) -> some View {
        modifier(RelayThemeModifier(surface: surface))
    }
}
