import S3Core
import SwiftUI

struct SessionTabBar: View {
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var workspaceManager: WorkspaceManager
    @EnvironmentObject private var clipboard: ObjectClipboard
    @EnvironmentObject private var uiState: AppUIState
    @Environment(\.appTheme) private var theme

    private var scaledMaxTabWidth: CGFloat { theme.scaled(228) }
    private var scaledMinTabWidth: CGFloat { theme.scaled(124) }
    private var barHeight: CGFloat { theme.scaled(42) }
    private var controlSize: CGFloat { theme.scaled(28) }
    private let tabSpacing: CGFloat = 6

    var body: some View {
        HStack(spacing: 6) {
            if !uiState.isSidebarVisible {
                Button {
                    uiState.isSidebarVisible = true
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(theme.font(.subhead, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: controlSize, height: controlSize)
                        .background(theme.controlBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(theme.controlBorder, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 8)
                .help("显示连接侧栏 (⌃⌘S)")
            }

            tabStripView
                .frame(maxWidth: .infinity, maxHeight: barHeight)

            if let summary = clipboard.summaryText {
                clipboardBadge(summary: summary)
            }

            if workspaceManager.sessions.count > 1 {
                overflowTabsMenu
            }

            ThemeHairline(axis: .vertical)
                .frame(height: theme.scaled(16))

            themeQuickToggleButton

            newTabMenu
                .padding(.trailing, 10)
        }
        .frame(height: barHeight)
        .background(theme.tabRailBg)
    }

    // MARK: - Adaptive + Auto-Scrolling Tab Strip

    private var tabStripView: some View {
        GeometryReader { geo in
            let metrics = computeTabMetrics(containerWidth: geo.size.width)

            HStack(spacing: 4) {
                ScrollViewReader { scrollProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: tabSpacing) {
                            ForEach(Array(workspaceManager.sessions.enumerated()), id: \.element.id) { index, session in
                                SessionTabItemView(
                                    session: session,
                                    width: metrics.tabWidth,
                                    shortcutHint: index < 9 ? "⌘\(index + 1)" : nil,
                                    isSelected: workspaceManager.activeSessionId == session.id,
                                    onSelect: {
                                        workspaceManager.activeSessionId = session.id
                                    },
                                    onClose: {
                                        workspaceManager.closeSession(session.id)
                                    }
                                )
                                .id(session.id)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .clipped()
                    .onChange(of: workspaceManager.activeSessionId) { _, newId in
                        scrollToActiveTab(proxy: scrollProxy, targetId: newId, anchor: .center)
                    }
                    .onChange(of: workspaceManager.sessions.count) { _, _ in
                        scrollToActiveTab(proxy: scrollProxy, targetId: workspaceManager.activeSessionId, anchor: .trailing)
                    }
                }

                if metrics.isOverflowing {
                    stepTabButtons
                }
            }
            .frame(height: barHeight, alignment: .center)
        }
    }

    private var themeQuickToggleButton: some View {
        Button {
            uiState.toggleLightDark()
        } label: {
            Image(systemName: theme.isDark ? "sun.max" : "moon")
                .font(theme.font(.caption, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
                .frame(width: controlSize, height: controlSize)
                .background(theme.controlBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(theme.controlBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help(theme.isDark ? "切换到石板浅色主题 (⇧⌘D)" : "切换到石墨暗色主题 (⇧⌘D)")
    }

    private var stepTabButtons: some View {
        let activeIdx = workspaceManager.activeSessionId.flatMap { id in
            workspaceManager.sessions.firstIndex(where: { $0.id == id })
        } ?? 0
        let canGoPrev = activeIdx > 0
        let canGoNext = activeIdx < workspaceManager.sessions.count - 1

        return HStack(spacing: 2) {
            Button {
                workspaceManager.selectTab(at: activeIdx - 1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(theme.font(.micro, weight: .semibold))
                    .frame(width: theme.scaled(22), height: theme.scaled(26))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canGoPrev ? theme.textPrimary : theme.textMuted.opacity(0.4))
            .disabled(!canGoPrev)
            .help("切换到上一个标签页")

            Button {
                workspaceManager.selectTab(at: activeIdx + 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(theme.font(.micro, weight: .semibold))
                    .frame(width: theme.scaled(22), height: theme.scaled(26))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canGoNext ? theme.textPrimary : theme.textMuted.opacity(0.4))
            .disabled(!canGoNext)
            .help("切换到下一个标签页")
        }
        .padding(.horizontal, 2)
    }

    private func clipboardBadge(summary: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "doc.on.clipboard.fill")
                .font(theme.font(.caption))
                .foregroundStyle(theme.accent)
            Text(summary)
                .font(theme.font(.caption, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: theme.scaled(185), alignment: .leading)
            Button {
                clipboard.clear()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(theme.font(.caption))
                    .foregroundStyle(theme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("清空剪贴板")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.accentSoft, in: Capsule())
        .overlay(Capsule().stroke(theme.accentBorder, lineWidth: 1))
    }

    private var overflowTabsMenu: some View {
        Menu {
            Section("已打开的标签页 (\(workspaceManager.sessions.count))") {
                ForEach(Array(workspaceManager.sessions.enumerated()), id: \.element.id) { index, session in
                    let prefix = session.id == workspaceManager.activeSessionId ? "✓ " : ""
                    let title = "\(prefix)\(index + 1). \(session.tabTitle)"
                    Button(title) {
                        workspaceManager.activeSessionId = session.id
                    }
                }
            }
            if let activeId = workspaceManager.activeSessionId, workspaceManager.sessions.count > 1 {
                Divider()
                Button("关闭其他标签页") {
                    workspaceManager.closeOtherSessions(keeping: activeId)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text("\(workspaceManager.sessions.count)")
                    .font(theme.font(.caption, weight: .semibold, monospacedDigits: true))
                    .foregroundStyle(theme.textSecondary)
                Image(systemName: "chevron.down")
                    .font(theme.font(.micro, weight: .bold))
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(.horizontal, 7)
            .frame(height: controlSize)
            .background(theme.controlBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(theme.controlBorder, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("查看并切换全部已打开的标签页")
    }

    private var newTabMenu: some View {
        Menu {
            if connectionStore.connections.isEmpty {
                Button("新建连接...") {
                    uiState.isPresentingNewConnection = true
                }
            } else {
                Section("打开新会话标签页") {
                    ForEach(connectionStore.connections) { profile in
                        Button("\(profile.name) (\(profile.displayEndpointHost))") {
                            workspaceManager.openConnectionInNewTab(profile)
                        }
                    }
                }
                Divider()
                Button("新建连接...") {
                    uiState.isPresentingNewConnection = true
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(theme.font(.subhead, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .frame(width: controlSize, height: controlSize)
                .background(theme.controlBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(theme.controlBorder, lineWidth: 1)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("基于任意连接打开新的会话标签页 (⌘T)")
    }

    // MARK: - Helpers

    private func computeTabMetrics(containerWidth: CGFloat) -> (tabWidth: CGFloat, isOverflowing: Bool) {
        let count = workspaceManager.sessions.count
        guard count > 0 else { return (scaledMaxTabWidth, false) }

        let usableWidth = max(140, containerWidth - 16)
        let totalSpacing = CGFloat(max(0, count - 1)) * tabSpacing
        let rawTabWidth = (usableWidth - totalSpacing) / CGFloat(count)
        let isOverflowing = rawTabWidth < scaledMinTabWidth

        let effectiveUsableWidth = isOverflowing ? max(120, usableWidth - 46) : usableWidth
        let adjustedRaw = (effectiveUsableWidth - totalSpacing) / CGFloat(count)
        let clamped = min(scaledMaxTabWidth, max(scaledMinTabWidth, floor(adjustedRaw)))
        return (clamped, isOverflowing)
    }

    private func scrollToActiveTab(proxy: ScrollViewProxy, targetId: UUID?, anchor: UnitPoint) {
        guard let targetId else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.18)) {
                proxy.scrollTo(targetId, anchor: anchor)
            }
        }
    }
}

private struct SessionTabItemView: View {
    @ObservedObject var session: BrowserSession
    let width: CGFloat
    let shortcutHint: String?
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @Environment(\.appTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            if session.isLoading {
                OrbitalScannerLoader(size: theme.scaled(11))
            } else if isSelected {
                PulsingStatusBeacon(color: theme.accent, size: 6, isPulsing: true)
            } else {
                Circle()
                    .fill(theme.textMuted.opacity(0.55))
                    .frame(width: 6, height: 6)
            }

            Text(session.tabTitle)
                .font(theme.font(.control, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let shortcutHint, isHovered && !isSelected && width >= theme.scaled(160) {
                Text(shortcutHint)
                    .font(theme.font(.micro, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.textMuted)
            }

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(theme.font(.micro, weight: .bold))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: theme.scaled(16), height: theme.scaled(16))
                    .background(
                        isHovered ? theme.rowHoverBg : Color.clear,
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .opacity(isSelected || isHovered ? 1 : 0.45)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? theme.cardBg : (isHovered ? theme.rowHoverBg : Color.clear))
                .shadow(color: isSelected ? theme.cardShadow : .clear, radius: 2, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isSelected ? theme.controlBorder : (isHovered ? theme.hairline : Color.clear), lineWidth: 1)
        )
        .overlay(alignment: .bottom) {
            if isSelected {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [theme.uplinkPrimary, theme.downlinkPrimary],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 2)
                    .padding(.horizontal, 10)
                    .shadow(color: theme.glowCyan, radius: 3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover { hovering in
            withAnimation(AppMotion.hover) {
                isHovered = hovering
            }
        }
        .help(shortcutHint.map { "\(session.tabTitle) (\($0))" } ?? session.tabTitle)
    }
}
