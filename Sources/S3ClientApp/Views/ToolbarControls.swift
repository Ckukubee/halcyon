import AppKit
import S3Core
import SwiftUI

enum ToolbarMetrics {
    static let height: CGFloat = 30
    static let cornerRadius: CGFloat = 7
}

struct ToolbarSegmentedModePicker: View {
    @Binding var viewMode: BrowserViewMode
    @Environment(\.appTheme) private var theme
    @Namespace private var pickerNamespace

    var body: some View {
        let controlHeight = theme.scaled(ToolbarMetrics.height)
        HStack(spacing: 0) {
            modeButton(
                mode: .treeList,
                systemImage: "list.bullet.indent",
                helpText: "列表树形视图 (⌃⌘1)",
                controlHeight: controlHeight
            )

            ThemeHairline(axis: .vertical)
                .frame(height: theme.scaled(16))

            modeButton(
                mode: .columns,
                systemImage: "rectangle.split.3x1",
                helpText: "多列分栏视图 (⌃⌘2)",
                controlHeight: controlHeight
            )
        }
        .frame(height: controlHeight)
        .background(theme.inputBg, in: RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous)
                .stroke(theme.controlBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous))
    }

    private func modeButton(mode: BrowserViewMode, systemImage: String, helpText: String, controlHeight: CGFloat) -> some View {
        let isSelected = (viewMode == mode)
        return Button {
            withAnimation(AppMotion.snappy) {
                viewMode = mode
            }
        } label: {
            ZStack {
                if isSelected {
                    RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius - 1, style: .continuous)
                        .fill(theme.accentSoft)
                        .overlay(
                            RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius - 1, style: .continuous)
                                .stroke(theme.accentBorder, lineWidth: 1)
                        )
                        .padding(1.5)
                        .matchedGeometryEffect(id: "modePill", in: pickerNamespace)
                }

                Image(systemName: systemImage)
                    .font(theme.font(.subhead, weight: .medium))
                    .foregroundStyle(isSelected ? theme.accent : theme.textSecondary)
            }
            .frame(width: controlHeight, height: controlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

struct ToolbarButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var squareIconWidth: Bool = false
    var isDestructive: Bool = false
    var isActiveToggle: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let controlHeight = theme.scaled(ToolbarMetrics.height)
        configuration.label
            .font(theme.font(.control, weight: .medium))
            .padding(.horizontal, squareIconWidth ? 0 : theme.scaled(10))
            .frame(width: squareIconWidth ? controlHeight : nil, height: controlHeight)
            .foregroundStyle(foregroundColor)
            .background(
                RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous)
                    .fill(backgroundFill(isPressed: configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous)
                    .stroke(borderColor, lineWidth: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [prominent && isEnabled ? Color.white.opacity(0.28) : theme.glassTopHighlight, .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .padding(0.5)
            )
            .shadow(
                color: (prominent && isEnabled && isHovered) ? theme.glowPrimary : .clear,
                radius: 6,
                y: 2
            )
            .scaleEffect((configuration.isPressed && !reduceMotion && isEnabled) ? 0.97 : 1.0)
            .animation(AppMotion.snappy, value: configuration.isPressed)
            .animation(AppMotion.hover, value: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous))
            .onHover { isHovered = $0 }
    }

    private var foregroundColor: Color {
        if prominent {
            return isEnabled ? theme.primaryButtonText : theme.textMuted.opacity(0.6)
        }
        if !isEnabled {
            return theme.textMuted.opacity(0.55)
        }
        if isDestructive {
            return theme.danger
        }
        if isActiveToggle {
            return theme.accent
        }
        return theme.textPrimary
    }

    private func backgroundFill(isPressed: Bool) -> AnyShapeStyle {
        if prominent {
            if !isEnabled {
                return AnyShapeStyle(theme.controlBg.opacity(0.5))
            }
            if isPressed {
                return AnyShapeStyle(theme.primaryButtonPressedBg)
            }
            if isHovered {
                return AnyShapeStyle(
                    LinearGradient(
                        colors: [theme.uplinkPrimary, theme.accent],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }
            return AnyShapeStyle(
                LinearGradient(
                    colors: [theme.primaryButtonBg, theme.primaryButtonHoverBg],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        if isActiveToggle && isEnabled {
            return AnyShapeStyle(isPressed ? theme.accentSoft.opacity(1.3) : theme.accentSoft)
        }
        if !isEnabled {
            return AnyShapeStyle(theme.controlBg.opacity(0.45))
        }
        if isPressed {
            return AnyShapeStyle(theme.controlPressedBg)
        }
        if isHovered {
            return AnyShapeStyle(theme.controlHoverBg)
        }
        return AnyShapeStyle(theme.controlBg)
    }

    private var borderColor: Color {
        if prominent {
            return isEnabled && isHovered ? theme.uplinkSecondary.opacity(0.55) : .clear
        }
        if isActiveToggle && isEnabled { return theme.accentBorder }
        if isHovered && isEnabled { return theme.accentBorder }
        return isEnabled ? theme.controlBorder : theme.hairline.opacity(0.65)
    }
}

enum ToolbarMenuEntry {
    case section(String)
    case item(title: String, systemImage: String? = nil, isChecked: Bool = false, isDestructive: Bool = false, action: () -> Void)
    case divider
}

struct ToolbarMenuButton: View {
    let title: String
    let systemImage: String
    var prominent: Bool = false
    let entries: () -> [ToolbarMenuEntry]

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appTheme) private var theme
    @State private var anchorView: NSView? = nil

    var body: some View {
        Button {
            presentMenu()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(theme.font(.caption, weight: .semibold))
                    .foregroundStyle(iconColor)

                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Image(systemName: "chevron.down")
                    .font(theme.font(.micro, weight: .bold))
                    .opacity(0.75)
            }
        }
        .buttonStyle(ToolbarButtonStyle(prominent: prominent))
        .fixedSize()
        .background(MenuAnchorRepresentable(viewRef: $anchorView))
    }

    private var iconColor: Color {
        if !isEnabled {
            return theme.textMuted.opacity(0.55)
        }
        return prominent ? theme.primaryButtonText : theme.accent
    }

    private func presentMenu() {
        guard let view = anchorView else { return }
        let builtEntries = entries()
        let menu = NSMenu(title: "")
        menu.autoenablesItems = false
        var retainedTargets: [MenuActionTarget] = []

        for entry in builtEntries {
            switch entry {
            case .section(let header):
                let headerItem = NSMenuItem(title: header, action: nil, keyEquivalent: "")
                headerItem.isEnabled = false
                menu.addItem(headerItem)
            case .divider:
                menu.addItem(.separator())
            case .item(let itemTitle, let symbolName, let isChecked, let isDestructive, let action):
                let target = MenuActionTarget(action: action)
                retainedTargets.append(target)
                let item = NSMenuItem(
                    title: itemTitle,
                    action: #selector(MenuActionTarget.invoke(_:)),
                    keyEquivalent: ""
                )
                item.target = target
                item.isEnabled = true
                item.state = isChecked ? .on : .off
                if let symbolName {
                    item.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
                }
                if isDestructive {
                    item.attributedTitle = NSAttributedString(
                        string: itemTitle,
                        attributes: [.foregroundColor: NSColor.systemRed]
                    )
                }
                menu.addItem(item)
            }
        }

        // Keep targets alive across synchronous NSMenu tracking
        _ = withExtendedLifetime(retainedTargets) {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: view)
        }
    }
}

private final class MenuActionTarget: NSObject {
    let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    @objc func invoke(_ sender: Any?) {
        DispatchQueue.main.async {
            self.action()
        }
    }
}

private struct MenuAnchorRepresentable: NSViewRepresentable {
    @Binding var viewRef: NSView?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            self.viewRef = view
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if viewRef !== nsView {
            DispatchQueue.main.async {
                self.viewRef = nsView
            }
        }
    }
}
