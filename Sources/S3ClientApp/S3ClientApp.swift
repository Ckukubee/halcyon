import AppKit
import Combine
import QuickLookUI
import S3Core
import SwiftUI

enum AppWindowIdentifier {
    static let main = NSUserInterfaceItemIdentifier("halcyon.main")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var reopenMainWindow: (() -> Void)?
    @MainActor static var onWillTerminate: (() -> Void)?
    private var windowCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = iconImage
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let closingWindow = note.object as? NSWindow,
                  closingWindow.identifier == AppWindowIdentifier.main else {
                return
            }
            if QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible {
                QLPreviewPanel.shared().orderOut(nil)
            }
            let closingId = ObjectIdentifier(closingWindow)
            DispatchQueue.main.async {
                let hasRemainingMainWindow = NSApp.windows.contains { window in
                    ObjectIdentifier(window) != closingId &&
                    window.identifier == AppWindowIdentifier.main &&
                    (window.isVisible || window.isMiniaturized)
                }
                if !hasRemainingMainWindow {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let existing = sender.windows.first(where: { $0.identifier == AppWindowIdentifier.main }) {
                if existing.isMiniaturized {
                    existing.deminiaturize(nil)
                }
                existing.makeKeyAndOrderFront(nil)
            } else {
                MainActor.assumeIsolated {
                    AppDelegate.reopenMainWindow?()
                }
            }
            sender.activate(ignoringOtherApps: true)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            Self.onWillTerminate?()
        }
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
            self.windowCloseObserver = nil
        }
        PreviewCacheManager.shared.clearAll()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = QuickLookCoordinator.shared
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
    }
}

@MainActor
final class AppUIState: ObservableObject {
    private static let themeModeDefaultsKey = "S3Client.themeMode"
    private static let fontScaleModeDefaultsKey = "S3Client.fontScaleMode"

    @Published var isPresentingNewConnection = false
    @Published var newConnectionInitialFolderId: UUID? = nil
    @Published var editingConnection: ConnectionProfile? = nil
    @Published var isSidebarVisible = true
    @Published var isInspectorVisible = true
    @Published var cacheSizeBytes: Int64 = 0
    @Published var themeMode: AppThemeMode {
        didSet {
            UserDefaults.standard.set(themeMode.rawValue, forKey: Self.themeModeDefaultsKey)
        }
    }
    @Published var fontScaleMode: AppFontScaleMode {
        didSet {
            UserDefaults.standard.set(fontScaleMode.rawValue, forKey: Self.fontScaleModeDefaultsKey)
        }
    }
    @Published private(set) var detectedScreenAutoScale: CGFloat

    var effectiveUIScale: CGFloat {
        fontScaleMode.fixedScale ?? detectedScreenAutoScale
    }

    var effectiveScalePercent: Int {
        Int((effectiveUIScale * 100).rounded())
    }

    // One-shot action triggers for keyboard commands targeting the active browser pane
    @Published var searchFocusTrigger = UUID()
    @Published var prefixEditTrigger = UUID()
    @Published var copySelectionTrigger = UUID()
    @Published var pasteTrigger = UUID()
    @Published var deleteSelectionTrigger = UUID()

    init() {
        if let raw = UserDefaults.standard.string(forKey: Self.themeModeDefaultsKey),
           let saved = AppThemeMode(rawValue: raw) {
            self.themeMode = saved
        } else {
            self.themeMode = .slateLight
        }

        if let rawScale = UserDefaults.standard.string(forKey: Self.fontScaleModeDefaultsKey),
           let savedScale = AppFontScaleMode(rawValue: rawScale) {
            self.fontScaleMode = savedScale
        } else {
            self.fontScaleMode = .auto
        }

        self.detectedScreenAutoScale = AppScreenScaleResolver.autoScale(for: NSScreen.main)
    }

    func updateAutoScale(for screen: NSScreen?) {
        let candidate = AppScreenScaleResolver.autoScale(for: screen ?? NSScreen.main)
        if abs(candidate - detectedScreenAutoScale) > 0.001 {
            detectedScreenAutoScale = candidate
        }
    }

    func increaseFontScale() {
        let presets = AppFontScaleMode.manualPresets
        if fontScaleMode == .auto {
            let current = detectedScreenAutoScale
            fontScaleMode = presets.first(where: { ($0.fixedScale ?? 1.0) > current + 0.01 }) ?? .extraLarge
            return
        }
        guard let idx = presets.firstIndex(of: fontScaleMode) else {
            fontScaleMode = .comfortable
            return
        }
        fontScaleMode = presets[min(presets.count - 1, idx + 1)]
    }

    func decreaseFontScale() {
        let presets = AppFontScaleMode.manualPresets
        if fontScaleMode == .auto {
            let current = detectedScreenAutoScale
            fontScaleMode = presets.last(where: { ($0.fixedScale ?? 1.0) < current - 0.01 }) ?? .compact
            return
        }
        guard let idx = presets.firstIndex(of: fontScaleMode) else {
            fontScaleMode = .standard
            return
        }
        fontScaleMode = presets[max(0, idx - 1)]
    }

    func resetFontScaleToAuto() {
        fontScaleMode = .auto
        updateAutoScale(for: NSApp.keyWindow?.screen ?? NSScreen.main)
    }

    func toggleLightDark() {
        switch themeMode {
        case .slateLight:
            themeMode = .graphiteDark
        case .graphiteDark:
            themeMode = .slateLight
        case .system:
            let isSystemDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            themeMode = isSystemDark ? .slateLight : .graphiteDark
        }
    }

    func refreshCacheSize() {
        cacheSizeBytes = PreviewCacheManager.shared.currentCacheSizeBytes()
    }

    func clearPreviewCache() {
        PreviewCacheManager.shared.clearAll()
        refreshCacheSize()
    }
}

@main
struct S3ClientApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var connectionStore: ConnectionStore
    @StateObject private var workspaceManager: WorkspaceManager
    @StateObject private var transferManager: TransferManager
    @StateObject private var clipboard = ObjectClipboard()
    @StateObject private var uiState = AppUIState()

    init() {
        let store = ConnectionStore()
        let workspace = WorkspaceManager(connectionStore: store)
        let transfers = TransferManager(maxConcurrent: 4)
        transfers.onUploadCompleted = { [weak workspace] connId, bucket, prefix in
            workspace?.notifyUploadCompleted(connectionId: connId, bucket: bucket, parentPrefix: prefix)
        }
        _connectionStore = StateObject(wrappedValue: store)
        _workspaceManager = StateObject(wrappedValue: workspace)
        _transferManager = StateObject(wrappedValue: transfers)
    }

    var body: some Scene {
        WindowGroup("Halcyon", id: "main") {
            MainWindowView()
                .environmentObject(connectionStore)
                .environmentObject(workspaceManager)
                .environmentObject(transferManager)
                .environmentObject(clipboard)
                .environmentObject(uiState)
                .frame(minWidth: 1040, minHeight: 680)
                .task {
                    AppDelegate.onWillTerminate = {
                        workspaceManager.persistWorkspaceState()
                    }
                    workspaceManager.restoreSessionsIfNeeded()
                    uiState.refreshCacheSize()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建连接...") {
                    uiState.isPresentingNewConnection = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("新建会话标签页") {
                    if let current = workspaceManager.activeSession {
                        workspaceManager.openConnectionInNewTab(current.connection)
                    } else if let first = connectionStore.connections.first {
                        workspaceManager.openConnectionInNewTab(first)
                    }
                }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(connectionStore.connections.isEmpty && workspaceManager.activeSession == nil)

                Button("关闭当前标签页") {
                    if let activeId = workspaceManager.activeSessionId {
                        workspaceManager.closeSession(activeId)
                    }
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(workspaceManager.activeSessionId == nil)
            }

            CommandGroup(after: .toolbar) {
                Button("刷新当前目录") {
                    if let session = workspaceManager.activeSession {
                        Task { await session.refresh() }
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(workspaceManager.activeSession == nil)

                Button(uiState.isSidebarVisible ? "隐藏连接侧栏" : "显示连接侧栏") {
                    uiState.isSidebarVisible.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])

                Button(uiState.isInspectorVisible ? "隐藏详情预览栏" : "显示详情预览栏") {
                    uiState.isInspectorVisible.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

                Button("列表树形视图") {
                    workspaceManager.activeSession?.viewMode = .treeList
                }
                .keyboardShortcut("1", modifiers: [.command, .control])
                .disabled(workspaceManager.activeSession == nil)

                Button("多列分栏视图") {
                    workspaceManager.activeSession?.viewMode = .columns
                }
                .keyboardShortcut("2", modifiers: [.command, .control])
                .disabled(workspaceManager.activeSession == nil)

                Divider()

                Button("切换浅色/暗色主题") {
                    uiState.toggleLightDark()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("石板浅色主题") {
                    uiState.themeMode = .slateLight
                }

                Button("石墨暗色主题") {
                    uiState.themeMode = .graphiteDark
                }

                Button("外观跟随系统") {
                    uiState.themeMode = .system
                }

                Divider()

                Menu("界面字号缩放 (\(uiState.effectiveScalePercent)%)") {
                    ForEach(AppFontScaleMode.allCases) { scaleMode in
                        Button {
                            uiState.fontScaleMode = scaleMode
                        } label: {
                            let labelText = scaleMode == .auto
                                ? "自动适配屏幕 (当前 \(Int((uiState.detectedScreenAutoScale * 100).rounded()))%)"
                                : scaleMode.menuTitle
                            if uiState.fontScaleMode == scaleMode {
                                Label(labelText, systemImage: "checkmark")
                            } else {
                                Text(labelText)
                            }
                        }
                    }
                }

                Button("放大界面字号") {
                    uiState.increaseFontScale()
                }
                .keyboardShortcut("=", modifiers: .command)

                Button("缩小界面字号") {
                    uiState.decreaseFontScale()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("重置字号为自动适配") {
                    uiState.resetFontScaleToAuto()
                }
                .keyboardShortcut("0", modifiers: .command)
            }

            CommandMenu("导航") {
                Button("过滤当前列表") {
                    uiState.searchFocusTrigger = UUID()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(workspaceManager.activeSession == nil)

                Button("跳转路径前缀") {
                    uiState.prefixEditTrigger = UUID()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(workspaceManager.activeSession == nil)

                Divider()

                Button("后退") {
                    if let session = workspaceManager.activeSession {
                        Task { await session.goBack() }
                    }
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(workspaceManager.activeSession?.canGoBack != true)

                Button("前进") {
                    if let session = workspaceManager.activeSession {
                        Task { await session.goForward() }
                    }
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(workspaceManager.activeSession?.canGoForward != true)

                Button("返回上级目录") {
                    if let session = workspaceManager.activeSession {
                        Task { await session.goUp() }
                    }
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(workspaceManager.activeSession?.canGoUp != true)

                Button("进入选中文件夹") {
                    if let session = workspaceManager.activeSession,
                       session.selectedObjects.count == 1,
                       let folder = session.selectedObjects.first,
                       folder.isFolder {
                        Task { await session.enterFolder(folder) }
                    }
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(workspaceManager.activeSession == nil)
            }

            CommandMenu("对象操作") {
                Button("复制选中 S3 对象") {
                    uiState.copySelectionTrigger = UUID()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(workspaceManager.activeSession?.selectedKeys.isEmpty != false)

                Button("粘贴 S3 对象到当前目录") {
                    uiState.pasteTrigger = UUID()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(workspaceManager.activeSession == nil || clipboard.payload == nil)

                Divider()

                Button("删除选中对象...") {
                    uiState.deleteSelectionTrigger = UUID()
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(workspaceManager.activeSession?.selectedKeys.isEmpty != false)
            }

            CommandMenu("标签页") {
                ForEach(1...9, id: \.self) { index in
                    Button("切换到标签页 \(index)") {
                        workspaceManager.selectTab(at: index - 1)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                    .disabled(index > workspaceManager.sessions.count)
                }
            }
        }
    }
}
