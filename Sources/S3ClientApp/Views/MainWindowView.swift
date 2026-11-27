import AppKit
import S3Core
import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var workspaceManager: WorkspaceManager
    @EnvironmentObject private var transferManager: TransferManager
    @EnvironmentObject private var uiState: AppUIState
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.openWindow) private var openWindow

    @State private var sidebarWidth: CGFloat = 264

    var body: some View {
        let theme = AppThemePalette.resolve(
            mode: uiState.themeMode,
            systemColorScheme: systemColorScheme,
            uiScale: uiState.effectiveUIScale
        )
        let minSidebarWidth = theme.scaled(220)
        let maxSidebarWidth = theme.scaled(368)
        let clampedSidebarWidth = min(maxSidebarWidth, max(minSidebarWidth, sidebarWidth))
        let inspectorWidth = theme.scaled(352)

        VStack(spacing: 0) {
            ThemeHairline()

            HStack(spacing: 0) {
                if uiState.isSidebarVisible {
                    SidebarView()
                        .frame(width: clampedSidebarWidth)
                        .frame(maxHeight: .infinity)

                    SidebarResizeHandle(
                        sidebarWidth: $sidebarWidth,
                        minWidth: minSidebarWidth,
                        maxWidth: maxSidebarWidth
                    )
                }

                VStack(spacing: 0) {
                    SessionTabBar()

                    ThemeHairline()

                    if let activeSession = workspaceManager.activeSession {
                        HStack(spacing: 0) {
                            BrowserContentView(session: activeSession)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            if uiState.isInspectorVisible {
                                ThemeHairline(axis: .vertical)
                                ObjectInspectorView(session: activeSession)
                                    .frame(width: inspectorWidth)
                                    .frame(maxHeight: .infinity)
                            }
                        }
                        .id(activeSession.id)
                    } else {
                        EmptyWorkspaceView()
                    }

                    ThemeHairline()

                    TransferDrawerView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme.surfaceBg)
        .background(
            WindowSeparatorConfigurator(
                themeMode: uiState.themeMode,
                theme: theme,
                onScreenChange: { screen in
                    uiState.updateAutoScale(for: screen)
                }
            )
        )
        .onAppear {
            AppDelegate.reopenMainWindow = {
                openWindow(id: "main")
            }
        }
        .environment(\.appTheme, theme)
        .tint(theme.accent)
        .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        .sheet(isPresented: $uiState.isPresentingNewConnection) {
            ConnectionEditorSheet(
                existingConnection: nil,
                initialFolderId: uiState.newConnectionInitialFolderId
            )
            .environment(\.appTheme, theme)
            .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
        .sheet(item: $uiState.editingConnection) { profile in
            ConnectionEditorSheet(
                existingConnection: profile,
                initialFolderId: profile.folderId
            )
            .environment(\.appTheme, theme)
            .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
    }
}

private struct WindowSeparatorConfigurator: NSViewRepresentable {
    let themeMode: AppThemeMode
    let theme: AppThemePalette
    let onScreenChange: @MainActor (NSScreen?) -> Void

    final class Coordinator {
        weak var observedWindow: NSWindow?
        var screenObserver: NSObjectProtocol?
        var screenParamsObserver: NSObjectProtocol?

        func attach(to window: NSWindow, onScreenChange: @escaping @MainActor (NSScreen?) -> Void) {
            if observedWindow === window && screenObserver != nil {
                return
            }
            detachObservers()
            observedWindow = window
            let targetWindowId = ObjectIdentifier(window)

            screenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification,
                object: window,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    let screen = NSApp.windows.first(where: { ObjectIdentifier($0) == targetWindowId })?.screen
                    onScreenChange(screen)
                }
            }

            screenParamsObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    let screen = NSApp.windows.first(where: { ObjectIdentifier($0) == targetWindowId })?.screen ?? NSScreen.main
                    onScreenChange(screen)
                }
            }
        }

        private func detachObservers() {
            if let screenObserver {
                NotificationCenter.default.removeObserver(screenObserver)
                self.screenObserver = nil
            }
            if let screenParamsObserver {
                NotificationCenter.default.removeObserver(screenParamsObserver)
                self.screenParamsObserver = nil
            }
        }

        deinit {
            detachObservers()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            apply(to: view.window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            apply(to: nsView.window, coordinator: context.coordinator)
        }
    }

    private func apply(to window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }
        if window.identifier != AppWindowIdentifier.main {
            window.identifier = AppWindowIdentifier.main
        }
        if window.titlebarSeparatorStyle != .none {
            window.titlebarSeparatorStyle = .none
        }
        let targetAppearance: NSAppearance?
        switch themeMode {
        case .slateLight:
            targetAppearance = NSAppearance(named: .aqua)
        case .graphiteDark:
            targetAppearance = NSAppearance(named: .darkAqua)
        case .system:
            targetAppearance = nil
        }
        if window.appearance?.name != targetAppearance?.name {
            window.appearance = targetAppearance
        }
        window.backgroundColor = theme.windowChromeNSColor
        coordinator.attach(to: window, onScreenChange: onScreenChange)
        onScreenChange(window.screen)
    }
}

private struct SidebarResizeHandle: View {
    @Binding var sidebarWidth: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat

    @Environment(\.appTheme) private var theme
    @State private var dragStartWidth: CGFloat? = nil
    @State private var didPushCursor = false

    var body: some View {
        Rectangle()
            .fill(theme.hairline)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering && !didPushCursor {
                            NSCursor.resizeLeftRight.push()
                            didPushCursor = true
                        } else if !hovering && didPushCursor {
                            NSCursor.pop()
                            didPushCursor = false
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                if dragStartWidth == nil {
                                    dragStartWidth = sidebarWidth
                                }
                                if let start = dragStartWidth {
                                    sidebarWidth = min(maxWidth, max(minWidth, start + value.translation.width))
                                }
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                            }
                    )
            }
            .onDisappear {
                if didPushCursor {
                    NSCursor.pop()
                    didPushCursor = false
                }
            }
    }
}

private struct EmptyWorkspaceView: View {
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var workspaceManager: WorkspaceManager
    @EnvironmentObject private var uiState: AppUIState
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: theme.scaled(18)) {
            S3BrandLogoView(size: theme.scaled(72))

            VStack(spacing: 6) {
                Text("Halcyon")
                    .font(theme.font(.heading, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("从左侧边栏选择任意连接或书签，支持多标签页并行浏览、跨连接复制粘贴与拖拽传输。")
                    .font(theme.font(.body))
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: theme.scaled(460))
            }

            HStack(spacing: 10) {
                Button {
                    uiState.newConnectionInitialFolderId = nil
                    uiState.isPresentingNewConnection = true
                } label: {
                    Label("新建连接", systemImage: "plus")
                }
                .buttonStyle(ToolbarButtonStyle(prominent: true))

                if let first = connectionStore.connections.first {
                    Button {
                        workspaceManager.openConnectionInNewTab(first)
                    } label: {
                        Label("打开「\(first.name)」", systemImage: "arrow.right.circle")
                    }
                    .buttonStyle(ToolbarButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surfaceBg)
    }
}
