import AppKit
import S3Core
import SwiftUI
import UniformTypeIdentifiers

struct BrowserContentView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var transferManager: TransferManager
    @EnvironmentObject private var clipboard: ObjectClipboard
    @EnvironmentObject private var uiState: AppUIState
    @Environment(\.appTheme) private var theme

    @State private var isEditingPrefix = false
    @State private var rawPrefixInput = ""
    @State private var isShowingBucketInput = false
    @State private var customBucketInput = ""

    @FocusState private var isSearchFocused: Bool
    @FocusState private var isPrefixFocused: Bool

    // New folder
    @State private var isShowingNewFolderSheet = false
    @State private var newFolderName = ""
    @State private var newFolderTargetPrefix: String? = nil
    @State private var newFolderError: String? = nil

    // Rename
    @State private var renameTarget: S3ObjectItem? = nil
    @State private var renameInput = ""
    @State private var renameError: String? = nil

    // Move
    @State private var itemsToMove: [S3ObjectItem] = []
    @State private var moveDestinationPrefix = ""
    @State private var moveError: String? = nil

    // Upload conflict prompt
    @State private var pendingUploadURLs: [URL] = []
    @State private var uploadTargetPrefix: String? = nil
    @State private var uploadConflictNames: [String] = []
    @State private var isShowingUploadConflictSheet = false

    // Paste conflict prompt
    @State private var pendingPastePayload: ObjectClipboard.Payload? = nil
    @State private var pasteTargetPrefix: String? = nil
    @State private var pasteConflictNames: [String] = []
    @State private var isShowingPasteConflictSheet = false

    // Delete confirmation
    @State private var itemsPendingDelete: [S3ObjectItem] = []
    @State private var isConfirmingDelete = false

    @State private var isDropTargeted = false
    @State private var toastMessage: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            ThemeHairline()
            actionBar
            ThemeHairline()
            objectListArea
        }
        .background(theme.surfaceBg)
        .overlay {
            if isDropTargeted {
                WarpDropPortalOverlay(bucket: session.currentBucket, prefix: session.activeTargetPrefix)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(AppMotion.snappy, value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .sheet(isPresented: $isShowingNewFolderSheet) {
            newFolderSheet
                .environment(\.appTheme, theme)
                .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
        .sheet(item: $renameTarget) { item in
            renameSheet(for: item)
                .environment(\.appTheme, theme)
                .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
        .sheet(isPresented: Binding(
            get: { !itemsToMove.isEmpty },
            set: { if !$0 { itemsToMove = [] } }
        )) {
            moveSheet
                .environment(\.appTheme, theme)
                .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
        .sheet(isPresented: $isShowingUploadConflictSheet) {
            uploadConflictSheet
                .environment(\.appTheme, theme)
                .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
        .sheet(isPresented: $isShowingPasteConflictSheet) {
            pasteConflictSheet
                .environment(\.appTheme, theme)
                .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
        .alert("确认删除", isPresented: $isConfirmingDelete) {
            Button("取消", role: .cancel) { itemsPendingDelete = [] }
            Button("永久删除", role: .destructive) {
                let targets = itemsPendingDelete
                itemsPendingDelete = []
                Task {
                    do {
                        try await session.deleteSelectedItems(targets)
                    } catch {
                        session.errorMessage = error.localizedDescription
                    }
                }
            }
        } message: {
            Text(deleteConfirmationText)
        }
        .overlay(alignment: .bottom) {
            if let toastMessage {
                HStack(spacing: 8) {
                    PulsingStatusBeacon(color: theme.downlinkPrimary, size: 6, isPulsing: true)
                    Text(toastMessage)
                        .font(theme.font(.subhead, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(theme.cardBg.opacity(0.95), in: Capsule())
                .overlay(Capsule().stroke(theme.accentBorder, lineWidth: 1))
                .shadow(color: theme.glowPrimary, radius: 10, y: 3)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(AppMotion.snappy, value: toastMessage)
        .onChange(of: uiState.searchFocusTrigger) { _, _ in
            isSearchFocused = true
        }
        .onChange(of: uiState.prefixEditTrigger) { _, _ in
            rawPrefixInput = session.currentPrefix
            isEditingPrefix = true
            isPrefixFocused = true
        }
        .onChange(of: uiState.copySelectionTrigger) { _, _ in
            copySelectedItemsToClipboard()
        }
        .onChange(of: uiState.pasteTrigger) { _, _ in
            triggerPasteFromClipboard()
        }
        .onChange(of: uiState.deleteSelectionTrigger) { _, _ in
            let targets = session.selectedObjects
            if !targets.isEmpty {
                itemsPendingDelete = targets
                isConfirmingDelete = true
            }
        }
    }

    // MARK: - Unified Address & Breadcrumb Bar

    private var addressBar: some View {
        HStack(spacing: 8) {
            historyNavButtons
            bucketSelectorMenu
            breadcrumbAddressCapsule
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(theme.toolbarBg)
    }

    private var historyNavButtons: some View {
        HStack(spacing: 5) {
            Button {
                Task { await session.goBack() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(theme.font(.subhead, weight: .semibold))
            }
            .buttonStyle(ToolbarButtonStyle(squareIconWidth: true))
            .disabled(!session.canGoBack)
            .help("后退 (⌘[)")

            Button {
                Task { await session.goForward() }
            } label: {
                Image(systemName: "chevron.right")
                    .font(theme.font(.subhead, weight: .semibold))
            }
            .buttonStyle(ToolbarButtonStyle(squareIconWidth: true))
            .disabled(!session.canGoForward)
            .help("前进 (⌘])")

            Button {
                Task { await session.goUp() }
            } label: {
                Image(systemName: "arrow.up")
                    .font(theme.font(.subhead, weight: .semibold))
            }
            .buttonStyle(ToolbarButtonStyle(squareIconWidth: true))
            .disabled(!session.canGoUp)
            .help("上级目录 (⌘↑)")
        }
    }

    private var bucketSelectorMenu: some View {
        let displayBucket: String = {
            guard !session.currentBucket.isEmpty else { return "选择 Bucket" }
            if session.currentBucket.count > 28 {
                return String(session.currentBucket.prefix(26)) + "…"
            }
            return session.currentBucket
        }()

        return ToolbarMenuButton(
            title: displayBucket,
            systemImage: "cylinder.split.1x2.fill"
        ) {
            var list: [ToolbarMenuEntry] = []
            if !session.buckets.isEmpty {
                list.append(.section("切换 Bucket"))
                for bucket in session.buckets {
                    let bName = bucket.name
                    list.append(.item(
                        title: bName,
                        isChecked: bName == session.currentBucket
                    ) {
                        Task { await session.selectBucket(bName) }
                    })
                }
                list.append(.divider)
            }
            list.append(.item(
                title: "手动输入 Bucket 名称...",
                systemImage: "arrow.triangle.2.circlepath"
            ) {
                customBucketInput = session.currentBucket
                isShowingBucketInput = true
            })
            if !session.currentBucket.isEmpty,
               session.connection.customBuckets.contains(session.currentBucket),
               session.currentBucket != session.connection.defaultBucket {
                let targetToRemove = session.currentBucket
                list.append(.item(
                    title: "移除手动 Bucket「\(targetToRemove)」",
                    systemImage: "trash",
                    isDestructive: true
                ) {
                    session.removeCustomBucket(targetToRemove)
                })
            }
            return list
        }
        .help(session.currentBucket.isEmpty ? "选择或手动输入 Bucket" : "当前 Bucket: \(session.currentBucket)")
        .popover(isPresented: $isShowingBucketInput, arrowEdge: .bottom) {
            manualBucketPopover
        }
    }

    private var manualBucketPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("跳转到指定 Bucket")
                .font(theme.font(.heading))
            TextField("Bucket 名称", text: $customBucketInput)
                .font(theme.font(.body))
                .textFieldStyle(.roundedBorder)
                .frame(width: theme.scaled(240))
                .onSubmit {
                    let name = customBucketInput
                    isShowingBucketInput = false
                    Task { await session.selectBucket(name, rememberAsCustom: true) }
                }
            HStack {
                Spacer()
                Button("取消") {
                    isShowingBucketInput = false
                }
                Button("确定") {
                    let name = customBucketInput
                    isShowingBucketInput = false
                    Task { await session.selectBucket(name, rememberAsCustom: true) }
                }
                .buttonStyle(.borderedProminent)
            }
            .font(theme.font(.control))
        }
        .padding()
    }

    private var breadcrumbAddressCapsule: some View {
        let capsuleHeight = theme.scaled(ToolbarMetrics.height)
        return HStack(spacing: 6) {
            if isEditingPrefix {
                TextField("输入前缀路径后回车 (如 logs/2026/)", text: $rawPrefixInput)
                    .textFieldStyle(.plain)
                    .font(theme.font(.monoBody))
                    .focused($isPrefixFocused)
                    .onSubmit {
                        isEditingPrefix = false
                        Task { await session.navigateToPrefix(rawPrefixInput) }
                    }
                    .onExitCommand {
                        isEditingPrefix = false
                    }

                Button("跳转") {
                    isEditingPrefix = false
                    Task { await session.navigateToPrefix(rawPrefixInput) }
                }
                .buttonStyle(.plain)
                .font(theme.font(.caption, weight: .semibold))
                .foregroundStyle(theme.primaryButtonText)
                .padding(.horizontal, 8)
                .frame(height: theme.scaled(22))
                .background(theme.primaryButtonBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

                Button("取消") {
                    isEditingPrefix = false
                }
                .buttonStyle(.plain)
                .font(theme.font(.caption, weight: .medium))
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, 6)
                .frame(height: theme.scaled(22))
                .background(theme.hairline, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        Button {
                            Task { await session.navigateToPrefix("") }
                        } label: {
                            Image(systemName: "house.fill")
                                .font(theme.font(.caption))
                                .foregroundStyle(session.currentPrefix.isEmpty ? theme.accent : theme.textSecondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 3)
                                .background(
                                    session.currentPrefix.isEmpty ? theme.accentSoft : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 4)
                                )
                        }
                        .buttonStyle(.plain)

                        ForEach(session.effectiveBreadcrumbSegments, id: \.prefix) { segment in
                            Image(systemName: "chevron.right")
                                .font(theme.font(.micro, weight: .semibold))
                                .foregroundStyle(theme.textMuted)
                            Button(segment.title) {
                                Task { await session.navigateBreadcrumbInCurrentMode(prefix: segment.prefix) }
                            }
                            .buttonStyle(.plain)
                            .font(theme.font(.control, weight: segment.prefix == session.activeTargetPrefix ? .semibold : .regular))
                            .foregroundStyle(segment.prefix == session.activeTargetPrefix ? theme.textPrimary : theme.textSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                segment.prefix == session.activeTargetPrefix ? theme.accentSoft : Color.clear,
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                        }
                    }
                    .frame(height: capsuleHeight)
                }
                .frame(height: capsuleHeight)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    rawPrefixInput = session.activeTargetPrefix
                    isEditingPrefix = true
                    isPrefixFocused = true
                } label: {
                    Image(systemName: "pencil.line")
                        .font(theme.font(.subhead))
                        .foregroundStyle(theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("输入服务端 Prefix 路径跳转 (⌘L)")
            }

            if !session.currentBucket.isEmpty {
                let targetPrefix = session.activeTargetPrefix
                let bookmarked = connectionStore.isBookmarked(
                    connectionId: session.connection.id,
                    bucket: session.currentBucket,
                    prefix: targetPrefix
                )
                Button {
                    let defaultTitle = session.effectiveBreadcrumbSegments.last?.title ?? session.currentBucket
                    try? connectionStore.toggleBookmark(
                        connectionId: session.connection.id,
                        bucket: session.currentBucket,
                        prefix: targetPrefix,
                        title: defaultTitle
                    )
                    showToast(bookmarked ? "已取消书签收藏" : "已添加到左侧快捷书签")
                } label: {
                    Image(systemName: bookmarked ? "star.fill" : "star")
                        .font(theme.font(.subhead))
                        .foregroundStyle(bookmarked ? theme.bookmarkIcon : theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help(bookmarked ? "取消收藏当前目录" : "收藏当前目录到左侧书签")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: capsuleHeight)
        .background(theme.inputBg, in: RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous)
                .stroke(isEditingPrefix ? theme.accentBorder : theme.controlBorder, lineWidth: 1)
        )
        .shadow(color: isEditingPrefix ? theme.glowPrimary : .clear, radius: 5)
    }

    // MARK: - Action & Filter Bar

    private var actionBar: some View {
        HStack(spacing: 8) {
            ToolbarMenuButton(
                title: "上传",
                systemImage: "arrow.up.circle.fill",
                prominent: true
            ) {
                [
                    .item(title: "上传文件...", systemImage: "doc.badge.plus") {
                        openUploadPanel(chooseDirectories: false)
                    },
                    .item(title: "上传文件夹...", systemImage: "folder.badge.plus") {
                        openUploadPanel(chooseDirectories: true)
                    }
                ]
            }
            .disabled(session.currentBucket.isEmpty)

            Button {
                downloadItems(session.selectedObjects)
            } label: {
                Label("下载", systemImage: "arrow.down.circle")
            }
            .buttonStyle(ToolbarButtonStyle())
            .disabled(session.selectedObjects.isEmpty)

            Button {
                newFolderName = ""
                newFolderTargetPrefix = nil
                newFolderError = nil
                isShowingNewFolderSheet = true
            } label: {
                Label("新建文件夹", systemImage: "folder.badge.plus")
            }
            .buttonStyle(ToolbarButtonStyle())
            .disabled(session.currentBucket.isEmpty)

            if clipboard.payload != nil {
                Button {
                    triggerPasteFromClipboard()
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(ToolbarButtonStyle())
                .disabled(session.currentBucket.isEmpty)
                .help("粘贴已复制的 S3 对象到当前目录 (⌘V / ⇧⌘V)")
            }

            if !session.selectedObjects.isEmpty {
                ToolbarMenuButton(
                    title: "操作",
                    systemImage: "ellipsis.circle"
                ) {
                    var entries: [ToolbarMenuEntry] = []
                    if session.selectedObjects.count == 1, let single = session.selectedObjects.first {
                        entries.append(.item(title: "重命名...", systemImage: "pencil") {
                            beginRename(single)
                        })
                    }
                    entries.append(.item(title: "移动到...", systemImage: "folder") {
                        beginMove(session.selectedObjects)
                    })
                    entries.append(.item(title: "复制对象 (⌘C)", systemImage: "doc.on.doc") {
                        copySelectedItemsToClipboard()
                    })
                    entries.append(.divider)
                    entries.append(.item(title: "删除... (⌘⌫)", systemImage: "trash", isDestructive: true) {
                        itemsPendingDelete = session.selectedObjects
                        isConfirmingDelete = true
                    })
                    return entries
                }
            }

            Spacer()

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.textMuted)
                    .font(theme.font(.caption))
                TextField("过滤当前列表 (⌘F)...", text: $session.searchQuery)
                    .textFieldStyle(.plain)
                    .font(theme.font(.control))
                    .foregroundStyle(theme.textPrimary)
                    .frame(width: theme.scaled(175))
                    .focused($isSearchFocused)
                if !session.searchQuery.isEmpty {
                    Button {
                        session.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: theme.scaled(ToolbarMetrics.height))
            .background(theme.inputBg, in: RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ToolbarMetrics.cornerRadius, style: .continuous)
                    .stroke(isSearchFocused ? theme.accentBorder : theme.controlBorder, lineWidth: 1)
            )
            .shadow(color: isSearchFocused ? theme.glowPrimary : .clear, radius: 5)

            ToolbarSegmentedModePicker(viewMode: $session.viewMode)

            Button {
                Task { await session.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(theme.font(.subhead, weight: .medium))
            }
            .buttonStyle(ToolbarButtonStyle(squareIconWidth: true))
            .help("刷新 (⌘R)")
            .disabled(session.isLoading)

            Button {
                uiState.isInspectorVisible.toggle()
            } label: {
                Image(systemName: "sidebar.right")
                    .font(theme.font(.subhead, weight: .medium))
            }
            .buttonStyle(ToolbarButtonStyle(squareIconWidth: true, isActiveToggle: uiState.isInspectorVisible))
            .help("切换右侧详情与预览面板 (⌥⌘I)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(theme.toolbarBg)
    }

    // MARK: - Object List

    private var objectListArea: some View {
        VStack(spacing: 0) {
            if let error = session.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.danger)
                    Text(error)
                        .font(theme.font(.subhead))
                        .foregroundStyle(theme.danger)
                        .textSelection(.enabled)
                    Spacer()
                    Button("重试") {
                        Task { await session.refresh() }
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(theme.dangerSoft)
                ThemeHairline()
            }

            if session.viewMode == .columns {
                MillerColumnsBrowserView(
                    session: session,
                    hasClipboard: clipboard.payload != nil,
                    onInspect: { item in
                        uiState.isInspectorVisible = true
                        session.inspect(item)
                    },
                    onQuickLook: { item in
                        triggerQuickLook(for: item, toggleIfSame: false)
                    },
                    onDownload: { items in
                        downloadItems(items)
                    },
                    onCopy: { items in
                        copyItemsToClipboard(items)
                    },
                    onPasteToPrefix: { targetPrefix in
                        triggerPasteFromClipboard(toPrefix: targetPrefix)
                    },
                    onNewFolderInPrefix: { targetPrefix in
                        newFolderName = ""
                        newFolderTargetPrefix = targetPrefix
                        newFolderError = nil
                        isShowingNewFolderSheet = true
                    },
                    onUploadToPrefix: { targetPrefix in
                        openUploadPanel(chooseDirectories: false, targetPrefix: targetPrefix)
                    },
                    onRename: { item in
                        beginRename(item)
                    },
                    onMove: { items in
                        beginMove(items)
                    },
                    onDelete: { items in
                        itemsPendingDelete = items
                        isConfirmingDelete = true
                    },
                    onCopyText: { text, toast in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        showToast(toast)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Sortable Column Headers
                HStack(spacing: 8) {
                    sortHeaderButton("名称", field: .name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    sortHeaderButton("大小", field: .size)
                        .frame(width: theme.scaled(140), alignment: .trailing)
                    sortHeaderButton("修改时间", field: .lastModified)
                        .frame(width: theme.scaled(172), alignment: .trailing)
                }
                .font(theme.font(.subhead, weight: .semibold))
                .foregroundStyle(theme.textMuted)
                .padding(.horizontal, 16)
                .padding(.vertical, theme.scaled(7))
                .background(theme.toolbarBg)

                ThemeHairline()

                if session.isLoading && session.displayedItems.isEmpty {
                    VStack(spacing: 12) {
                        OrbitalScannerLoader(size: theme.scaled(42))
                        Text("正在扫描对象空间...")
                            .font(theme.font(.subhead))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.surfaceBg)
                } else if session.displayedItems.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: theme.scaled(36)))
                            .foregroundStyle(theme.textMuted.opacity(0.6))
                        Text(session.searchQuery.isEmpty ? "当前目录为空" : "没有匹配「\(session.searchQuery)」的项目")
                            .font(theme.font(.title, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                        if !session.currentBucket.isEmpty && session.searchQuery.isEmpty {
                            Text("可以从 Finder 直接拖拽文件或文件夹到此处上传，或按 ⌘V 粘贴已复制对象")
                                .font(theme.font(.subhead))
                                .foregroundStyle(theme.textMuted)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.surfaceBg)
                } else {
                    List(selection: $session.selectedKeys) {
                        ForEach(session.flattenedTreeRows) { row in
                            ObjectRowView(
                                item: row.item,
                                depth: row.depth,
                                isExpanded: row.isExpanded,
                                isLoadingChildren: row.isLoadingChildren,
                                folderStats: session.folderStatsByKey[row.item.key],
                                isCalculatingSize: session.calculatingFolderKeys.contains(row.item.key),
                                onToggleExpand: {
                                    Task { await session.toggleFolderExpansion(row.item) }
                                }
                            )
                            .tag(row.item.key)
                            .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: false))
                    .scrollContentBackground(.hidden)
                    .background(theme.surfaceBg)
                    .onKeyPress(.space) {
                        if session.selectedObjects.count == 1,
                           let target = session.selectedObjects.first,
                           !target.isFolder {
                            triggerQuickLook(for: target, toggleIfSame: true)
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPress(.return) {
                        if session.selectedObjects.count == 1,
                           let folder = session.selectedObjects.first,
                           folder.isFolder {
                            Task { await session.enterFolder(folder) }
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPress(.rightArrow) {
                        if session.selectedObjects.count == 1,
                           let folder = session.selectedObjects.first,
                           folder.isFolder {
                            Task { await session.expandFolder(folder) }
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPress(.leftArrow) {
                        if session.selectedObjects.count == 1,
                           let folder = session.selectedObjects.first,
                           folder.isFolder,
                           session.expandedFolderKeys.contains(folder.key) {
                            session.collapseFolder(folder)
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPress(characters: CharacterSet(charactersIn: "cvCV")) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        let ch = press.characters.lowercased()
                        if ch == "c" {
                            if !session.selectedObjects.isEmpty {
                                copySelectedItemsToClipboard()
                                return .handled
                            }
                        } else if ch == "v" {
                            if clipboard.payload != nil {
                                triggerPasteFromClipboard()
                                return .handled
                            }
                        }
                        return .ignored
                    }
                    .onChange(of: session.selectedKeys) { _, newSelection in
                        if newSelection.count == 1,
                           let onlyKey = newSelection.first,
                           let target = session.item(forKey: onlyKey) {
                            session.inspect(target)
                        }
                    }
                    .contextMenu(forSelectionType: String.self) { selected in
                        contextMenuContent(for: selected)
                    } primaryAction: { selected in
                        handlePrimaryAction(for: selected)
                    }
                }
            }

            ThemeHairline()

            // Footer Status & Pagination Bar
            HStack(spacing: 12) {
                Text("共 \(session.folders.count) 个文件夹，\(session.files.count) 个文件")
                    .font(theme.font(.subhead))
                    .foregroundStyle(theme.textMuted)

                if !session.selectedObjects.isEmpty {
                    let selectedFileBytes = session.selectedObjects.filter { !$0.isFolder }.reduce(Int64(0)) { $0 + $1.size }
                    let sizeText = ByteCountFormatter.string(fromByteCount: selectedFileBytes, countStyle: .file)
                    Text("已选中 \(session.selectedObjects.count) 项 (\(sizeText))")
                        .font(theme.font(.subhead, weight: .medium))
                        .foregroundStyle(theme.accent)
                }

                Spacer()

                if session.isTruncated {
                    Button {
                        Task { await session.loadMore() }
                    } label: {
                        HStack(spacing: 4) {
                            if session.isLoading {
                                ProgressView().controlSize(.mini)
                            }
                            Text("加载更多...")
                                .font(theme.font(.caption))
                        }
                    }
                    .controlSize(.small)
                    .disabled(session.isLoading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, theme.scaled(6))
            .background(theme.toolbarBg)
        }
        .overlay(alignment: .top) {
            LaserScanLoadingBar(isActive: session.isLoading)
        }
    }

    private func sortHeaderButton(_ title: String, field: ObjectSortField) -> some View {
        Button {
            if session.sortField == field {
                session.sortAscending.toggle()
            } else {
                session.sortField = field
                session.sortAscending = true
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if session.sortField == field {
                    Image(systemName: session.sortAscending ? "chevron.up" : "chevron.down")
                        .font(theme.font(.micro))
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func contextMenuContent(for selected: Set<String>) -> some View {
        let targets = selected.compactMap { session.item(forKey: $0) }
        if let single = targets.first, targets.count == 1 {
            if single.isFolder {
                let isExpanded = session.expandedFolderKeys.contains(single.key)
                Button(isExpanded ? "折叠子目录" : "向右展开子目录") {
                    Task { await session.toggleFolderExpansion(single) }
                }
                Button("进入文件夹") {
                    Task { await session.enterFolder(single) }
                }
                Button("计算文件夹大小") {
                    Task { await session.calculateFolderSize(for: single) }
                }
            } else {
                Button("快速预览 (Space)") {
                    triggerQuickLook(for: single, toggleIfSame: false)
                }
                Button("查看详情与在线预览") {
                    uiState.isInspectorVisible = true
                    session.inspect(single)
                }
                Button("复制临时分享链接 (1小时)") {
                    copyPresignedLink(for: single, expiresIn: 3600)
                }
            }
        }

        if !targets.isEmpty {
            Divider()
            Button("复制对象 (⌘C)") {
                copyItemsToClipboard(targets)
            }
            if targets.count == 1, let single = targets.first {
                Button("重命名...") {
                    beginRename(single)
                }
            }
            Button("移动到...") {
                beginMove(targets)
            }
            Button("下载...") {
                downloadItems(targets)
            }
            if let single = targets.first, targets.count == 1 {
                Button("复制完整 Key") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(single.key, forType: .string)
                    showToast("已复制 Key: \(single.key)")
                }
            }
            Divider()
            Button("删除... (⌘⌫)", role: .destructive) {
                itemsPendingDelete = targets
                isConfirmingDelete = true
            }
        } else {
            Button("刷新 (⌘R)") {
                Task { await session.refresh() }
            }
            Button("新建文件夹...") {
                newFolderName = ""
                newFolderTargetPrefix = nil
                newFolderError = nil
                isShowingNewFolderSheet = true
            }
            if clipboard.payload != nil {
                Button("粘贴已复制对象到此目录") {
                    triggerPasteFromClipboard()
                }
            }
        }
    }

    private func handlePrimaryAction(for selected: Set<String>) {
        guard selected.count == 1,
              let key = selected.first,
              let item = session.item(forKey: key)
        else { return }

        if item.isFolder {
            Task { await session.enterFolder(item) }
        } else {
            uiState.isInspectorVisible = true
            session.inspect(item)
        }
    }

    // MARK: - Copy / Paste Across Sessions & Connections

    private func copySelectedItemsToClipboard() {
        copyItemsToClipboard(session.selectedObjects)
    }

    private func copyItemsToClipboard(_ items: [S3ObjectItem]) {
        guard !items.isEmpty, !session.currentBucket.isEmpty else { return }
        let secret = connectionStore.secretKey(for: session.connection.id)
        let token = connectionStore.sessionToken(for: session.connection.id)
        clipboard.copy(
            items: items,
            connection: session.connection,
            secretKey: secret,
            sessionToken: token,
            bucket: session.currentBucket,
            prefix: session.activeTargetPrefix
        )
        showToast("已复制 \(items.count) 项，切换到任意标签页按 ⌘V 即可粘贴")
    }

    private func triggerPasteFromClipboard(toPrefix overridePrefix: String? = nil) {
        guard let payload = clipboard.payload, !session.currentBucket.isEmpty else { return }
        let destPrefix = ConnectionProfile.normalizedPrefix(overridePrefix ?? session.activeTargetPrefix)
        let collisions = session.conflictingNames(forTopLevelNames: payload.items.map(\.name), inPrefix: destPrefix)
        if collisions.isEmpty {
            executePaste(payload: payload, targetPrefix: destPrefix, resolution: .overwrite)
        } else {
            pendingPastePayload = payload
            pasteTargetPrefix = destPrefix
            pasteConflictNames = collisions
            isShowingPasteConflictSheet = true
        }
    }

    private func executePaste(
        payload: ObjectClipboard.Payload,
        targetPrefix: String,
        resolution: UploadConflictResolution
    ) {
        let sameConnection = (payload.sourceConnection.id == session.connection.id)
        if sameConnection {
            Task {
                do {
                    try await session.pasteSameConnection(
                        payload: payload,
                        targetPrefix: targetPrefix,
                        conflictResolution: resolution
                    )
                    showToast("服务端复制粘贴完成")
                } catch {
                    session.errorMessage = error.localizedDescription
                }
            }
        } else {
            let destSecret = connectionStore.secretKey(for: session.connection.id)
            let destToken = connectionStore.sessionToken(for: session.connection.id)
            let destConn = session.connection
            let destBucket = session.currentBucket
            let existingNames = session.existingNames(inPrefix: targetPrefix)
            Task {
                await transferManager.enqueueCrossConnectionCopy(
                    payload: payload,
                    destConnection: destConn,
                    destSecretKey: destSecret,
                    destSessionToken: destToken,
                    destBucket: destBucket,
                    destPrefix: targetPrefix,
                    conflictResolution: resolution,
                    existingItemNames: existingNames
                )
            }
            showToast("已加入后台跨集群复制队列")
        }
    }

    // MARK: - Drag & Drop & Conflict-Aware Upload

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !session.currentBucket.isEmpty else { return false }
        let fileTypeId = UTType.fileURL.identifier
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(fileTypeId) }
        guard !matching.isEmpty else { return false }

        Task {
            var collectedURLs: [URL] = []
            for provider in matching {
                if let url = await loadFileURL(from: provider, typeIdentifier: fileTypeId) {
                    collectedURLs.append(url)
                }
            }
            guard !collectedURLs.isEmpty else { return }
            startUploadWithConflictCheck(urls: collectedURLs)
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider, typeIdentifier: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func openUploadPanel(chooseDirectories: Bool, targetPrefix: String? = nil) {
        guard !session.currentBucket.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = !chooseDirectories
        panel.canChooseDirectories = chooseDirectories
        panel.allowsMultipleSelection = true
        panel.prompt = "开始上传"
        panel.title = chooseDirectories ? "选择要上传的文件夹" : "选择要上传的文件"

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        startUploadWithConflictCheck(urls: panel.urls, targetPrefix: targetPrefix)
    }

    private func startUploadWithConflictCheck(urls: [URL], targetPrefix: String? = nil) {
        let resolvedPrefix = ConnectionProfile.normalizedPrefix(targetPrefix ?? session.activeTargetPrefix)
        let topNames = urls.map(\.lastPathComponent).filter { $0 != ".DS_Store" }
        let collisions = session.conflictingNames(forTopLevelNames: topNames, inPrefix: resolvedPrefix)
        if collisions.isEmpty {
            enqueueUpload(urls: urls, targetPrefix: resolvedPrefix, resolution: .overwrite)
        } else {
            pendingUploadURLs = urls
            uploadTargetPrefix = resolvedPrefix
            uploadConflictNames = collisions
            isShowingUploadConflictSheet = true
        }
    }

    private func enqueueUpload(urls: [URL], targetPrefix: String, resolution: UploadConflictResolution) {
        let secret = connectionStore.secretKey(for: session.connection.id)
        let token = connectionStore.sessionToken(for: session.connection.id)
        let conn = session.connection
        let bucket = session.currentBucket
        let existingNames = session.existingNames(inPrefix: targetPrefix)
        Task {
            await transferManager.enqueueUpload(
                urls: urls,
                connection: conn,
                secretKey: secret,
                sessionToken: token,
                bucket: bucket,
                targetPrefix: targetPrefix,
                conflictResolution: resolution,
                existingItemNames: existingNames
            )
        }
    }

    private func downloadItems(_ items: [S3ObjectItem]) {
        guard !items.isEmpty, !session.currentBucket.isEmpty else { return }
        let secret = connectionStore.secretKey(for: session.connection.id)
        let token = connectionStore.sessionToken(for: session.connection.id)
        let conn = session.connection
        let bucket = session.currentBucket
        let prefix = session.currentPrefix

        if items.count == 1, let single = items.first, !single.isFolder {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = single.name
            panel.title = "保存文件"
            panel.prompt = "下载"
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            Task {
                await transferManager.enqueueDownload(
                    items: [single],
                    destinationURL: dest,
                    isSingleFileSaveAs: true,
                    connection: conn,
                    secretKey: secret,
                    sessionToken: token,
                    bucket: bucket,
                    currentPrefix: prefix
                )
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.title = "选择下载保存目录"
            panel.prompt = "下载到此文件夹"
            guard panel.runModal() == .OK, let folderURL = panel.url else { return }
            Task {
                await transferManager.enqueueDownload(
                    items: items,
                    destinationURL: folderURL,
                    isSingleFileSaveAs: false,
                    connection: conn,
                    secretKey: secret,
                    sessionToken: token,
                    bucket: bucket,
                    currentPrefix: prefix
                )
            }
        }
    }

    // MARK: - Sheets (New Folder, Rename, Move, Conflicts)

    private var newFolderSheet: some View {
        let targetPref = newFolderTargetPrefix ?? session.activeTargetPrefix
        return VStack(alignment: .leading, spacing: 12) {
            Text("新建文件夹")
                .font(theme.font(.heading))
            Text("将在 /\(targetPref) 下创建空目录占位对象。")
                .font(theme.font(.caption))
                .foregroundStyle(.secondary)

            TextField("文件夹名称", text: $newFolderName)
                .font(theme.font(.body))
                .textFieldStyle(.roundedBorder)
                .onSubmit { submitNewFolder() }

            if let newFolderError {
                Text(newFolderError)
                    .font(theme.font(.caption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { isShowingNewFolderSheet = false }
                Button("创建") { submitNewFolder() }
                    .buttonStyle(.borderedProminent)
                    .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(theme.font(.control))
        }
        .padding()
        .frame(width: theme.scaled(380))
    }

    private func submitNewFolder() {
        let name = newFolderName
        let targetPref = newFolderTargetPrefix ?? session.activeTargetPrefix
        Task {
            do {
                try await session.createNewFolder(named: name, inPrefix: targetPref)
                isShowingNewFolderSheet = false
                newFolderTargetPrefix = nil
            } catch {
                newFolderError = error.localizedDescription
            }
        }
    }

    private func beginRename(_ item: S3ObjectItem) {
        renameInput = item.name
        renameError = nil
        renameTarget = item
    }

    private func renameSheet(for item: S3ObjectItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.isFolder ? "重命名文件夹" : "重命名文件")
                .font(theme.font(.heading))
            Text("通过服务端 Copy + Delete 零流量完成重命名。")
                .font(theme.font(.caption))
                .foregroundStyle(.secondary)

            TextField("新名称", text: $renameInput)
                .font(theme.font(.body))
                .textFieldStyle(.roundedBorder)
                .onSubmit { submitRename(item) }

            if let renameError {
                Text(renameError)
                    .font(theme.font(.caption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { renameTarget = nil }
                Button("确认重命名") { submitRename(item) }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(theme.font(.control))
        }
        .padding()
        .frame(width: theme.scaled(400))
    }

    private func submitRename(_ item: S3ObjectItem) {
        let targetName = renameInput
        Task {
            do {
                try await session.renameItem(item, to: targetName)
                renameTarget = nil
                showToast("重命名完成")
            } catch {
                renameError = error.localizedDescription
            }
        }
    }

    private func beginMove(_ items: [S3ObjectItem]) {
        moveDestinationPrefix = session.currentPrefix
        moveError = nil
        itemsToMove = items
    }

    private var moveSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("移动 \(itemsToMove.count) 个对象到其他目录")
                .font(theme.font(.heading))
            Text("当前目录: /\(session.currentPrefix)")
                .font(theme.font(.monoSmall))
                .foregroundStyle(.secondary)

            TextField("目标前缀路径 (留空代表根目录)", text: $moveDestinationPrefix)
                .textFieldStyle(.roundedBorder)
                .font(theme.font(.monoBody))

            // Quick destination suggestions
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button("/ (根目录)") {
                        moveDestinationPrefix = ""
                    }
                    .controlSize(.small)

                    if session.canGoUp {
                        let parts = session.currentPrefix.split(separator: "/").dropLast().map(String.init)
                        let parent = parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
                        Button("上级目录") {
                            moveDestinationPrefix = parent
                        }
                        .controlSize(.small)
                    }

                    ForEach(session.folders.filter { folder in
                        !itemsToMove.contains(where: { $0.key == folder.key })
                    }) { sibling in
                        Button(sibling.name + "/") {
                            moveDestinationPrefix = sibling.key
                        }
                        .controlSize(.small)
                    }
                }
            }

            if let moveError {
                Text(moveError)
                    .font(theme.font(.caption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { itemsToMove = [] }
                Button("开始移动") {
                    let targets = itemsToMove
                    let dest = moveDestinationPrefix
                    Task {
                        do {
                            try await session.moveItems(targets, toDestinationPrefix: dest)
                            itemsToMove = []
                            showToast("移动完成")
                        } catch {
                            moveError = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .font(theme.font(.control))
        }
        .padding()
        .frame(width: theme.scaled(460))
    }

    private var uploadConflictSheet: some View {
        let targetPref = uploadTargetPrefix ?? session.activeTargetPrefix
        return conflictResolutionSheet(
            title: "发现 \(uploadConflictNames.count) 个同名对象",
            subtitle: "目标目录 /\(targetPref) 中已存在以下同名文件或文件夹：",
            names: uploadConflictNames,
            onChoose: { resolution in
                let urls = pendingUploadURLs
                let destPref = uploadTargetPrefix ?? session.activeTargetPrefix
                pendingUploadURLs = []
                uploadTargetPrefix = nil
                isShowingUploadConflictSheet = false
                if let resolution {
                    enqueueUpload(urls: urls, targetPrefix: destPref, resolution: resolution)
                }
            }
        )
    }

    private var pasteConflictSheet: some View {
        let targetPref = pasteTargetPrefix ?? session.activeTargetPrefix
        return conflictResolutionSheet(
            title: "粘贴目标存在 \(pasteConflictNames.count) 个同名对象",
            subtitle: "当前目录 /\(targetPref) 中已存在以下同名项目：",
            names: pasteConflictNames,
            onChoose: { resolution in
                let payload = pendingPastePayload
                let destPref = pasteTargetPrefix ?? session.activeTargetPrefix
                pendingPastePayload = nil
                pasteTargetPrefix = nil
                isShowingPasteConflictSheet = false
                if let resolution, let payload {
                    executePaste(payload: payload, targetPrefix: destPref, resolution: resolution)
                }
            }
        )
    }

    private func conflictResolutionSheet(
        title: String,
        subtitle: String,
        names: [String],
        onChoose: @escaping (UploadConflictResolution?) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(theme.font(.heading))
                Text(title)
                    .font(theme.font(.heading))
            }

            Text(subtitle)
                .font(theme.font(.subhead))
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(names.prefix(10), id: \.self) { name in
                        Text(name)
                            .font(theme.font(.monoSmall))
                    }
                    if names.count > 10 {
                        Text("...及其他 \(names.count - 10) 项")
                            .font(theme.font(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(maxHeight: theme.scaled(120))
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

            HStack {
                Button("取消") { onChoose(nil) }
                Spacer()
                Button("跳过同名项") { onChoose(.skip) }
                Button("保留两者") { onChoose(.keepBoth) }
                    .buttonStyle(.borderedProminent)
                Button("覆盖同名项", role: .destructive) { onChoose(.overwrite) }
            }
            .font(theme.font(.control))
        }
        .padding()
        .frame(width: theme.scaled(460))
    }

    private var deleteConfirmationText: String {
        let folderCount = itemsPendingDelete.filter(\.isFolder).count
        let fileCount = itemsPendingDelete.count - folderCount
        if folderCount > 0 {
            return "将永久删除选中的 \(folderCount) 个文件夹（包含其下全部子对象）以及 \(fileCount) 个文件，此操作不可撤销！"
        }
        return "确定要永久删除选中的 \(fileCount) 个文件吗？此操作不可撤销。"
    }

    private func copyPresignedLink(for item: S3ObjectItem, expiresIn: Int) {
        do {
            let url = try session.generatePresignedURL(for: item, expiresIn: expiresIn)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            showToast("已复制 1 小时临时分享链接")
        } catch {
            showToast("生成链接失败: \(error.localizedDescription)")
        }
    }

    private func triggerQuickLook(for item: S3ObjectItem, toggleIfSame: Bool) {
        Task {
            do {
                let url = try await session.prepareQuickLookURL(for: item)
                uiState.refreshCacheSize()
                QuickLookCoordinator.shared.show(url: url, toggleIfSameAndVisible: toggleIfSame)
            } catch {
                showToast("快速预览失败: \(error.localizedDescription)")
            }
        }
    }

    private func showToast(_ message: String) {
        withAnimation { toastMessage = message }
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            withAnimation { toastMessage = nil }
        }
    }
}

private struct ObjectRowView: View {
    let item: S3ObjectItem
    let depth: Int
    let isExpanded: Bool
    let isLoadingChildren: Bool
    let folderStats: FolderStats?
    let isCalculatingSize: Bool
    let onToggleExpand: () -> Void

    @Environment(\.appTheme) private var theme

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        HStack(spacing: 8) {
            if depth > 0 {
                HStack(spacing: 0) {
                    ForEach(0..<depth, id: \.self) { _ in
                        Rectangle()
                            .fill(theme.hairline)
                            .frame(width: 1)
                            .padding(.leading, 8)
                            .padding(.trailing, 9)
                    }
                }
                .frame(height: theme.scaled(26))
            }

            if item.isFolder {
                Button {
                    onToggleExpand()
                } label: {
                    Group {
                        if isLoadingChildren {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.7)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(theme.font(.micro, weight: .semibold))
                                .foregroundStyle(theme.textSecondary)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                .animation(AppMotion.snappy, value: isExpanded)
                        }
                    }
                    .frame(width: theme.scaled(16), height: theme.scaled(22))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "折叠子目录" : "展开查看子目录")
            } else {
                Spacer()
                    .frame(width: theme.scaled(16))
            }

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(item.isFolder ? theme.accentSoft : theme.hairline.opacity(0.65))
                    .frame(width: theme.scaled(26), height: theme.scaled(26))
                Image(systemName: iconName)
                    .font(theme.font(.subhead))
                    .foregroundStyle(iconColor)
            }

            Text(item.name)
                .font(theme.font(.body))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if item.isFolder {
                    if isCalculatingSize {
                        ProgressView().controlSize(.mini)
                    } else if let folderStats {
                        Text(folderStats.formattedSummary)
                            .foregroundStyle(theme.textSecondary)
                    } else {
                        Text("--")
                            .foregroundStyle(theme.textMuted)
                    }
                } else {
                    Text(item.formattedSize)
                        .foregroundStyle(theme.textSecondary)
                }
            }
            .font(theme.font(.subhead, monospacedDigits: true))
            .frame(width: theme.scaled(140), alignment: .trailing)

            Text(item.lastModified.map { Self.dateFormatter.string(from: $0) } ?? "--")
                .font(theme.font(.subhead, monospacedDigits: true))
                .foregroundStyle(theme.textMuted)
                .frame(width: theme.scaled(172), alignment: .trailing)
        }
        .padding(.vertical, theme.scaled(3.5))
    }

    private var iconName: String {
        if item.isFolder { return "folder.fill" }
        if item.isImagePreviewable { return "photo" }
        let ext = item.fileExtension
        if ext == "pdf" { return "doc.viewfinder" }
        if ["xls", "xlsx", "xlsm", "xlt", "xltx", "numbers", "ods"].contains(ext) { return "tablecells.fill" }
        if ["doc", "docx", "docm", "dot", "dotx", "rtf", "pages", "odt"].contains(ext) { return "doc.richtext.fill" }
        if ["ppt", "pptx", "pptm", "pot", "potx", "pps", "ppsx", "key", "odp"].contains(ext) { return "play.rectangle.on.rectangle.fill" }
        if item.isTextPreviewable { return "doc.text" }
        if ["zip", "tar", "gz", "7z", "rar"].contains(ext) { return "doc.zipper" }
        return "doc"
    }

    private var iconColor: Color {
        item.isFolder ? theme.folderIcon : theme.fileIcon
    }
}
