import AppKit
import SwiftUI

enum AppFontScaleMode: String, CaseIterable, Identifiable, Sendable {
    case auto
    case compact
    case standard
    case comfortable
    case large
    case extraLarge

    var id: String { rawValue }

    var fixedScale: CGFloat? {
        switch self {
        case .auto: return nil
        case .compact: return 0.92
        case .standard: return 1.00
        case .comfortable: return 1.10
        case .large: return 1.20
        case .extraLarge: return 1.30
        }
    }

    var menuTitle: String {
        switch self {
        case .auto: return "自动适配屏幕 (推荐)"
        case .compact: return "紧凑 (92%)"
        case .standard: return "标准 (100%)"
        case .comfortable: return "舒适 4K (110%)"
        case .large: return "较大 (120%)"
        case .extraLarge: return "超大 (130%)"
        }
    }

    var shortBadgeTitle: String {
        switch self {
        case .auto: return "自动"
        case .compact: return "92%"
        case .standard: return "100%"
        case .comfortable: return "110%"
        case .large: return "120%"
        case .extraLarge: return "130%"
        }
    }

    static let manualPresets: [AppFontScaleMode] = [
        .compact, .standard, .comfortable, .large, .extraLarge
    ]
}

enum AppScreenScaleResolver {
    /// Computes an automatic UI scale factor tailored for the screen's logical resolution and HiDPI backing factor.
    static func autoScale(for screen: NSScreen?) -> CGFloat {
        guard let screen else { return 1.0 }
        let logicalWidth = screen.frame.width
        let logicalHeight = screen.frame.height
        let backingScale = screen.backingScaleFactor

        // High-density 4K/5K/6K HiDPI workspaces (e.g. 3008x1692, 3360x1890, 3840x2160)
        // pack far more points per physical inch than standard MacBook/FHD panes.
        if logicalWidth >= 3360 || logicalHeight >= 1890 {
            return 1.20
        }
        if logicalWidth >= 2900 || logicalHeight >= 1650 {
            return 1.14
        }
        if logicalWidth >= 2500 || (logicalWidth >= 2200 && backingScale >= 2.0) {
            return 1.06
        }
        return 1.00
    }
}

enum AppFontRole: Sendable {
    case brand
    case heading
    case title
    case body
    case control
    case subhead
    case caption
    case micro
    case monoBody
    case monoSmall

    var baseSize: CGFloat {
        switch self {
        case .brand: return 14.5
        case .heading: return 16.0
        case .title: return 14.0
        case .body: return 13.5
        case .control: return 13.0
        case .subhead: return 12.5
        case .caption: return 11.5
        case .micro: return 10.5
        case .monoBody: return 12.5
        case .monoSmall: return 11.5
        }
    }

    var defaultWeight: Font.Weight {
        switch self {
        case .brand: return .semibold
        case .heading: return .semibold
        case .title: return .semibold
        case .body: return .regular
        case .control: return .medium
        case .subhead: return .regular
        case .caption: return .regular
        case .micro: return .medium
        case .monoBody: return .regular
        case .monoSmall: return .regular
        }
    }

    var defaultDesign: Font.Design {
        switch self {
        case .monoBody, .monoSmall: return .monospaced
        default: return .default
        }
    }
}

enum AppThemeMode: String, CaseIterable, Codable, Sendable {
    case slateLight
    case graphiteDark
    case system

    var displayName: String {
        switch self {
        case .slateLight: return "石板浅色"
        case .graphiteDark: return "石墨暗色"
        case .system: return "跟随系统"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .slateLight: return .light
        case .graphiteDark: return .dark
        case .system: return nil
        }
    }
}

struct AppThemePalette: Sendable {
    let isDark: Bool

    let sidebarBg: Color
    let tabRailBg: Color
    let toolbarBg: Color
    let surfaceBg: Color
    let inspectorBg: Color
    let cardBg: Color

    let controlBg: Color
    let controlHoverBg: Color
    let controlPressedBg: Color
    let inputBg: Color

    let hairline: Color
    let controlBorder: Color

    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color

    let accent: Color
    let accentSoft: Color
    let accentBorder: Color

    let primaryButtonBg: Color
    let primaryButtonHoverBg: Color
    let primaryButtonPressedBg: Color
    let primaryButtonText: Color

    let folderIcon: Color
    let fileIcon: Color
    let statusOnline: Color
    let bookmarkIcon: Color

    let tlsBadgeBg: Color
    let tlsBadgeText: Color

    let danger: Color
    let dangerSoft: Color
    let warning: Color
    let warningSoft: Color

    let rowHoverBg: Color
    let cardShadow: Color
    var uiScale: CGFloat = 1.0

    var windowChromeNSColor: NSColor {
        if isDark {
            return NSColor(srgbRed: 0.078, green: 0.082, blue: 0.094, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.953, green: 0.957, blue: 0.965, alpha: 1.0)
    }

    func scaled(_ baseValue: CGFloat) -> CGFloat {
        (baseValue * uiScale).rounded(.toNearestOrAwayFromZero)
    }

    func fontSize(for role: AppFontRole) -> CGFloat {
        let raw = role.baseSize * uiScale
        return max(10.0, (raw * 2.0).rounded() / 2.0)
    }

    func font(
        _ role: AppFontRole,
        weight: Font.Weight? = nil,
        design: Font.Design? = nil,
        monospacedDigits: Bool = false
    ) -> Font {
        let baseFont = Font.system(
            size: fontSize(for: role),
            weight: weight ?? role.defaultWeight,
            design: design ?? role.defaultDesign
        )
        return monospacedDigits ? baseFont.monospacedDigit() : baseFont
    }

    func withScale(_ scale: CGFloat) -> AppThemePalette {
        var copy = self
        copy.uiScale = max(0.85, min(1.50, scale))
        return copy
    }

    static func resolve(
        mode: AppThemeMode,
        systemColorScheme: ColorScheme,
        uiScale: CGFloat = 1.0
    ) -> AppThemePalette {
        let base: AppThemePalette
        switch mode {
        case .slateLight:
            base = .slateLight
        case .graphiteDark:
            base = .graphiteDark
        case .system:
            base = systemColorScheme == .dark ? .graphiteDark : .slateLight
        }
        return base.withScale(uiScale)
    }

    /// Scheme A: Crisp Precision Light (Linear Light / Transmit 5)
    static let slateLight = AppThemePalette(
        isDark: false,
        sidebarBg: Color(hex: 0xF3F4F6),
        tabRailBg: Color(hex: 0xF4F5F7),
        toolbarBg: Color(hex: 0xFAFAFB),
        surfaceBg: Color(hex: 0xFFFFFF),
        inspectorBg: Color(hex: 0xF9FAFB),
        cardBg: Color(hex: 0xFFFFFF),
        controlBg: Color(hex: 0xFFFFFF),
        controlHoverBg: Color(hex: 0xF3F4F6),
        controlPressedBg: Color(hex: 0xEAECEF),
        inputBg: Color(hex: 0xFFFFFF),
        hairline: Color(hex: 0xE5E7EB),
        controlBorder: Color(hex: 0xD9DCE1),
        textPrimary: Color(hex: 0x18181B),
        textSecondary: Color(hex: 0x525866),
        textMuted: Color(hex: 0x8B929E),
        accent: Color(hex: 0x3B6CE7),
        accentSoft: Color(hex: 0x3B6CE7, alpha: 0.11),
        accentBorder: Color(hex: 0x3B6CE7, alpha: 0.30),
        primaryButtonBg: Color(hex: 0x18181B),
        primaryButtonHoverBg: Color(hex: 0x2C2C32),
        primaryButtonPressedBg: Color(hex: 0x0F0F12),
        primaryButtonText: .white,
        folderIcon: Color(hex: 0x5E7CE2),
        fileIcon: Color(hex: 0x646C7A),
        statusOnline: Color(hex: 0x3B9E6D),
        bookmarkIcon: Color(hex: 0xB0843B),
        tlsBadgeBg: Color(hex: 0xECEEF2),
        tlsBadgeText: Color(hex: 0x525866),
        danger: Color(hex: 0xD64545),
        dangerSoft: Color(hex: 0xD64545, alpha: 0.10),
        warning: Color(hex: 0xC78529),
        warningSoft: Color(hex: 0xC78529, alpha: 0.12),
        rowHoverBg: Color.black.opacity(0.035),
        cardShadow: Color.black.opacity(0.045)
    )

    /// Scheme C: Graphite Precision Dark (Linear Dark / TablePlus Dark)
    static let graphiteDark = AppThemePalette(
        isDark: true,
        sidebarBg: Color(hex: 0x141518),
        tabRailBg: Color(hex: 0x16181C),
        toolbarBg: Color(hex: 0x191B1F),
        surfaceBg: Color(hex: 0x1B1D22),
        inspectorBg: Color(hex: 0x17191D),
        cardBg: Color(hex: 0x1F2127),
        controlBg: Color(hex: 0x22252C),
        controlHoverBg: Color(hex: 0x2A2E37),
        controlPressedBg: Color(hex: 0x323742),
        inputBg: Color(hex: 0x131519),
        hairline: Color.white.opacity(0.08),
        controlBorder: Color.white.opacity(0.11),
        textPrimary: Color(hex: 0xECEEF2),
        textSecondary: Color(hex: 0x9AA1AE),
        textMuted: Color(hex: 0x68707E),
        accent: Color(hex: 0x5C87E6),
        accentSoft: Color(hex: 0x5C87E6, alpha: 0.17),
        accentBorder: Color(hex: 0x5C87E6, alpha: 0.36),
        primaryButtonBg: Color(hex: 0x5C87E6),
        primaryButtonHoverBg: Color(hex: 0x6D94EB),
        primaryButtonPressedBg: Color(hex: 0x4D77D6),
        primaryButtonText: .white,
        folderIcon: Color(hex: 0x7FA2EA),
        fileIcon: Color(hex: 0x8E95A2),
        statusOnline: Color(hex: 0x55B985),
        bookmarkIcon: Color(hex: 0xCFA257),
        tlsBadgeBg: Color(hex: 0xD4A35C, alpha: 0.14),
        tlsBadgeText: Color(hex: 0xD4A35C),
        danger: Color(hex: 0xE05D5D),
        dangerSoft: Color(hex: 0xE05D5D, alpha: 0.14),
        warning: Color(hex: 0xD4A35C),
        warningSoft: Color(hex: 0xD4A35C, alpha: 0.14),
        rowHoverBg: Color.white.opacity(0.045),
        cardShadow: Color.black.opacity(0.28)
    )
}

private struct AppThemeKey: EnvironmentKey {
    static let defaultValue: AppThemePalette = .slateLight
}

extension EnvironmentValues {
    var appTheme: AppThemePalette {
        get { self[AppThemeKey.self] }
        set { self[AppThemeKey.self] = newValue }
    }
}

struct ThemeHairline: View {
    enum Axis {
        case horizontal
        case vertical
    }

    var axis: Axis = .horizontal
    @Environment(\.appTheme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.hairline)
            .frame(
                width: axis == .vertical ? 1 : nil,
                height: axis == .horizontal ? 1 : nil
            )
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}
