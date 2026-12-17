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

enum AppMotion {
    static let snappy = Animation.spring(response: 0.24, dampingFraction: 0.84)
    static let smooth = Animation.spring(response: 0.34, dampingFraction: 0.86)
    static let hover = Animation.easeOut(duration: 0.14)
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

    let uplinkPrimary: Color
    let uplinkSecondary: Color
    let downlinkPrimary: Color
    let downlinkSecondary: Color
    let relayPrimary: Color
    let relaySecondary: Color
    let tunnelTrackBg: Color
    let tunnelTrackBorder: Color
    let tunnelRailTick: Color
    let glowPrimary: Color
    let glowCyan: Color
    let glowSuccess: Color
    let glassTopHighlight: Color
    let gridOverlay: Color

    var uiScale: CGFloat = 1.0

    var windowChromeNSColor: NSColor {
        if isDark {
            return NSColor(srgbRed: 0.055, green: 0.067, blue: 0.094, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.945, green: 0.957, blue: 0.976, alpha: 1.0)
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

    /// Scheme A: Crisp Optical Lab Light (Linear Light / Transmit 5)
    static let slateLight = AppThemePalette(
        isDark: false,
        sidebarBg: Color(hex: 0xF1F4F9),
        tabRailBg: Color(hex: 0xF3F6FA),
        toolbarBg: Color(hex: 0xF8FAFC),
        surfaceBg: Color(hex: 0xFFFFFF),
        inspectorBg: Color(hex: 0xF6F8FC),
        cardBg: Color(hex: 0xFFFFFF),
        controlBg: Color(hex: 0xFFFFFF),
        controlHoverBg: Color(hex: 0xF1F5F9),
        controlPressedBg: Color(hex: 0xE2E8F0),
        inputBg: Color(hex: 0xFFFFFF),
        hairline: Color(hex: 0xE2E8F0),
        controlBorder: Color(hex: 0xCBD5E1),
        textPrimary: Color(hex: 0x0F172A),
        textSecondary: Color(hex: 0x475569),
        textMuted: Color(hex: 0x7C8798),
        accent: Color(hex: 0x2B63E8),
        accentSoft: Color(hex: 0x2B63E8, alpha: 0.11),
        accentBorder: Color(hex: 0x2B63E8, alpha: 0.30),
        primaryButtonBg: Color(hex: 0x161D2F),
        primaryButtonHoverBg: Color(hex: 0x232E47),
        primaryButtonPressedBg: Color(hex: 0x0E1320),
        primaryButtonText: .white,
        folderIcon: Color(hex: 0x4B70E2),
        fileIcon: Color(hex: 0x64748B),
        statusOnline: Color(hex: 0x10B981),
        bookmarkIcon: Color(hex: 0xC48A2D),
        tlsBadgeBg: Color(hex: 0xECEEF2),
        tlsBadgeText: Color(hex: 0x475569),
        danger: Color(hex: 0xDC2626),
        dangerSoft: Color(hex: 0xDC2626, alpha: 0.10),
        warning: Color(hex: 0xD97706),
        warningSoft: Color(hex: 0xD97706, alpha: 0.12),
        rowHoverBg: Color(hex: 0x2B63E8, alpha: 0.045),
        cardShadow: Color.black.opacity(0.05),
        uplinkPrimary: Color(hex: 0x2563EB),
        uplinkSecondary: Color(hex: 0x0EA5E9),
        downlinkPrimary: Color(hex: 0x0891B2),
        downlinkSecondary: Color(hex: 0x10B981),
        relayPrimary: Color(hex: 0x6366F1),
        relaySecondary: Color(hex: 0x14B8A6),
        tunnelTrackBg: Color(hex: 0x0F172A),
        tunnelTrackBorder: Color(hex: 0x3B82F6, alpha: 0.30),
        tunnelRailTick: Color.white.opacity(0.18),
        glowPrimary: Color(hex: 0x2563EB, alpha: 0.24),
        glowCyan: Color(hex: 0x06B6D4, alpha: 0.24),
        glowSuccess: Color(hex: 0x10B981, alpha: 0.24),
        glassTopHighlight: Color.white.opacity(0.75),
        gridOverlay: Color(hex: 0x2563EB, alpha: 0.055)
    )

    /// Scheme C: Obsidian-Slate Cockpit Dark (Linear Dark / Orbital Telemetry)
    static let graphiteDark = AppThemePalette(
        isDark: true,
        sidebarBg: Color(hex: 0x0E1118),
        tabRailBg: Color(hex: 0x11151E),
        toolbarBg: Color(hex: 0x141923),
        surfaceBg: Color(hex: 0x10141C),
        inspectorBg: Color(hex: 0x121620),
        cardBg: Color(hex: 0x171D2A),
        controlBg: Color(hex: 0x1B2231),
        controlHoverBg: Color(hex: 0x232B3E),
        controlPressedBg: Color(hex: 0x2B354C),
        inputBg: Color(hex: 0x0C0F16),
        hairline: Color(hex: 0x7BA4FF, alpha: 0.11),
        controlBorder: Color(hex: 0x90B4FF, alpha: 0.17),
        textPrimary: Color(hex: 0xEFF3FA),
        textSecondary: Color(hex: 0x9CA7BA),
        textMuted: Color(hex: 0x677489),
        accent: Color(hex: 0x4F8BFF),
        accentSoft: Color(hex: 0x4F8BFF, alpha: 0.17),
        accentBorder: Color(hex: 0x4F8BFF, alpha: 0.38),
        primaryButtonBg: Color(hex: 0x4F8BFF),
        primaryButtonHoverBg: Color(hex: 0x649AFF),
        primaryButtonPressedBg: Color(hex: 0x3C76EA),
        primaryButtonText: .white,
        folderIcon: Color(hex: 0x7BA6FF),
        fileIcon: Color(hex: 0x8C98AD),
        statusOnline: Color(hex: 0x34D399),
        bookmarkIcon: Color(hex: 0xE0AE57),
        tlsBadgeBg: Color(hex: 0xD4A35C, alpha: 0.15),
        tlsBadgeText: Color(hex: 0xE2B26B),
        danger: Color(hex: 0xF87171),
        dangerSoft: Color(hex: 0xF87171, alpha: 0.15),
        warning: Color(hex: 0xFBBF24),
        warningSoft: Color(hex: 0xFBBF24, alpha: 0.15),
        rowHoverBg: Color(hex: 0x6EA8FF, alpha: 0.065),
        cardShadow: Color.black.opacity(0.36),
        uplinkPrimary: Color(hex: 0x5B8CFF),
        uplinkSecondary: Color(hex: 0x38BDF8),
        downlinkPrimary: Color(hex: 0x06B6D4),
        downlinkSecondary: Color(hex: 0x34D399),
        relayPrimary: Color(hex: 0x818CF8),
        relaySecondary: Color(hex: 0x2DD4BF),
        tunnelTrackBg: Color(hex: 0x090D16),
        tunnelTrackBorder: Color(hex: 0x60A5FA, alpha: 0.24),
        tunnelRailTick: Color.white.opacity(0.16),
        glowPrimary: Color(hex: 0x4F8BFF, alpha: 0.45),
        glowCyan: Color(hex: 0x22D3EE, alpha: 0.45),
        glowSuccess: Color(hex: 0x34D399, alpha: 0.45),
        glassTopHighlight: Color.white.opacity(0.11),
        gridOverlay: Color(hex: 0x6EA8FF, alpha: 0.06)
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
