import S3Core
import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var workspaceManager: WorkspaceManager
    @EnvironmentObject private var transferManager: TransferManager
    @EnvironmentObject private var uiState: AppUIState
    @Environment(\.appTheme) private var theme
    @Namespace private var themePillNamespace

    @State private var connectionToDelete: ConnectionProfile? = nil
    @State private var quickTestResult: (title: String, message: String)? = nil

    // Connection Folders UI state
    @State private var isShowingNewFolderSheet = false
    @State private var newFolderName = ""
    @State private var pendingMoveConnectionId: UUID? = nil
    @State private var folderToRename: ConnectionFolder? = nil
    @State private var renameFolderInput = ""
    @State private var folderToDelete: ConnectionFolder? = nil
    @State private var folderSheetError: String? = nil
    @State private var dropTargetFolderId: UUID? = nil
    @State private var isRootDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            // Brand Header
            HStack(spacing: 8) {
                S3BrandLogoView(size: theme.scaled(24))
                Text("Halcyon")
                    .font(theme.font(.brand, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                if transferManager.activeCount > 0 {
                    PulsingStatusBeacon(color: theme.downlinkPrimary, size: 5.5, isPulsing: true)
                }
                Text("S3")
                    .font(theme.font(.micro, weight: .semibold, design: .monospaced))
                    .foregroundStyle(transferManager.activeCount > 0 ? theme.downlinkPrimary : theme.textMuted)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        transferManager.activeCount > 0 ? theme.downlinkPrimary.opacity(0.14) : theme.hairline,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(theme.sidebarBg)

            ThemeHairline()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("服务器连接")
                                .font(theme.font(.caption, weight: .semibold))
                                .foregroundStyle(theme.textMuted)
                            Spacer()
                            Button {
                                pendingMoveConnectionId = nil
                                newFolderName = ""
                                folderSheetError = nil
                                isShowingNewFolderSheet = true
                            } label: {
                                Image(systemName: "folder.badge.plus")
                                    .font(theme.font(.subhead))
                                    .foregroundStyle(theme.textSecondary)
                                    .frame(width: theme.scaled(22), height: theme.scaled(20))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("新建会话文件夹")
                        }
                        .padding(.horizontal, 8)

                        if connectionStore.connections.isEmpty && connectionStore.folders.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("暂无连接")
                                    .font(theme.font(.subhead, weight: .medium))
                                    .foregroundStyle(theme.textSecondary)
                                Text("点击下方「新建连接」添加 MinIO、Ceph 或 S3 连接，或点击右上角创建文件夹分组管理。")
                                    .font(theme.font(.caption))
                                    .foregroundStyle(theme.textMuted)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.cardBg.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(theme.hairline, lineWidth: 1)
                            )
                        } else {
                            // 1. Connection Folders
                            if !connectionStore.folders.isEmpty {
                                VStack(spacing: 4) {
                                    ForEach(connectionStore.folders) { folder in
                                        connectionFolderSection(folder: folder)
                                    }
                                }
                            }

                            // 2. Ungrouped Root Connections
                            let ungrouped = connectionStore.connections(inFolder: nil)
                            VStack(alignment: .leading, spacing: 4) {
                                if !connectionStore.folders.isEmpty && (!ungrouped.isEmpty || isRootDropTargeted) {
                                    Text("未分组会话")
                                        .font(theme.font(.caption, weight: .medium))
                                        .foregroundStyle(theme.textMuted)
                                        .padding(.horizontal, 8)
                                        .padding(.top, 4)
                                }

                                ForEach(ungrouped) { profile in
                                    connectionRowItem(profile: profile)
                                }

                                if !connectionStore.folders.isEmpty && ungrouped.isEmpty {
                                    Text("拖到此处移出文件夹")
                                        .font(theme.font(.caption))
                                        .foregroundStyle(isRootDropTargeted ? theme.accent : theme.textMuted.opacity(0.75))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                }
                            }
                            .padding(isRootDropTargeted ? 4 : 0)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isRootDropTargeted ? theme.accentSoft : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(isRootDropTargeted ? theme.accentBorder : Color.clear, lineWidth: 1)
                            )
                            .dropDestination(for: String.self) { items, _ in
                                handleDropConnectionStrings(items, intoFolder: nil)
                            } isTargeted: { targeted in
                                isRootDropTargeted = targeted
                            }
                        }
                    }

                    if !connectionStore.bookmarks.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("快捷书签")
                                .font(theme.font(.caption, weight: .semibold))
                                .foregroundStyle(theme.textMuted)
                                .padding(.horizontal, 8)

                            VStack(spacing: 3) {
                                ForEach(connectionStore.bookmarks) { bookmark in
                                    BookmarkSidebarRow(
                                        bookmark: bookmark,
                                        connectionName: connectionStore.connection(for: bookmark.connectionId)?.name ?? "未知连接"
                                    )
                                    .onTapGesture {
                                        workspaceManager.openBookmark(bookmark)
                                    }
                                    .contextMenu {
                                        Button("打开书签") {
                                            workspaceManager.openBookmark(bookmark)
                                        }
                                        Divider()
                                        Button("删除书签", role: .destructive) {
                                            try? connectionStore.deleteBookmark(id: bookmark.id)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }

            ThemeHairline()

            // Sidebar Footer: New Connection + Theme Toggle + Scale Control + Preview Cache
            VStack(spacing: 8) {
                Button {
                    uiState.newConnectionInitialFolderId = nil
                    uiState.isPresentingNewConnection = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(theme.font(.caption, weight: .semibold))
                        Text("新建连接")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(ToolbarButtonStyle())

                themeModeSelector

                fontScaleSelector

                HStack(spacing: 6) {
                    Image(systemName: "internaldrive")
                        .font(theme.font(.caption))
                        .foregroundStyle(theme.textMuted)
                    let cacheStr = ByteCountFormatter.string(fromByteCount: uiState.cacheSizeBytes, countStyle: .file)
                    Text("预览缓存: \(cacheStr)")
                        .font(theme.font(.caption))
                        .foregroundStyle(theme.textMuted)
                    Spacer()
                    if uiState.cacheSizeBytes > 0 {
                        Button("清理") {
                            uiState.clearPreviewCache()
                        }
                        .font(theme.font(.caption, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 2)
            }
            .padding(10)
            .background(theme.sidebarBg)
        }
        .background(theme.sidebarBg)
        .sheet(isPresented: $isShowingNewFolderSheet) {
            newFolderSheet
                .environment(\.appTheme, theme)
                .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
        .sheet(item: $folderToRename) { folder in
            renameFolderSheet(for: folder)
                .environment(\.appTheme, theme)
                .preferredColorScheme(uiState.themeMode.preferredColorScheme)
        }
        .alert("删除会话文件夹", isPresented: Binding(
            get: { folderToDelete != nil },
            set: { if !$0 { folderToDelete = nil } }
        )) {
            Button("取消", role: .cancel) { folderToDelete = nil }
            Button("删除文件夹", role: .destructive) {
                if let target = folderToDelete {
                    try? connectionStore.deleteFolder(id: target.id)
                }
                folderToDelete = nil
            }
        } message: {
            if let target = folderToDelete {
                Text("确定要删除文件夹「\(target.name)」吗？其中的会话连接不会被删除，将自动移回未分组顶层。")
            }
        }
        .alert("删除连接配置", isPresented: Binding(
            get: { connectionToDelete != nil },
            set: { if !$0 { connectionToDelete = nil } }
        )) {
            Button("取消", role: .cancel) { connectionToDelete = nil }
            Button("删除", role: .destructive) {
                if let target = connectionToDelete {
                    workspaceManager.closeSessions(forConnectionId: target.id)
                    try? connectionStore.deleteConnection(id: target.id)
                }
                connectionToDelete = nil
            }
        } message: {
            if let target = connectionToDelete {
                Text("确定要删除连接「\(target.name)」及其保存的密钥与书签吗？远端数据不受影响。")
            }
        }
        .alert(quickTestResult?.title ?? "", isPresented: Binding(
            get: { quickTestResult != nil },
            set: { if !$0 { quickTestResult = nil } }
        )) {
            Button("好", role: .cancel) { quickTestResult = nil }
        } message: {
            Text(quickTestResult?.message ?? "")
        }
    }

    private func connectionFolderSection(folder: ConnectionFolder) -> some View {
        let members = connectionStore.connections(inFolder: folder.id)
        let isDropTargeted = (dropTargetFolderId == folder.id)

        return VStack(alignment: .leading, spacing: 3) {
            ConnectionFolderHeaderRow(
                folder: folder,
                itemCount: members.count,
                isDropTargeted: isDropTargeted,
                onToggleExpand: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        connectionStore.toggleFolderExpanded(id: folder.id)
                    }
                },
                onAddConnection: {
                    uiState.newConnectionInitialFolderId = folder.id
                    uiState.isPresentingNewConnection = true
                }
            )
            .contextMenu {
                Button("在此文件夹新建连接...") {
                    uiState.newConnectionInitialFolderId = folder.id
                    uiState.isPresentingNewConnection = true
                }
                Button("重命名文件夹...") {
                    renameFolderInput = folder.name
                    folderSheetError = nil
                    folderToRename = folder
                }
                Divider()
                Button("删除文件夹（保留会话）", role: .destructive) {
                    folderToDelete = folder
                }
            }

            if folder.isExpanded {
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(theme.hairline)
                        .frame(width: 1)
                        .padding(.leading, 13)
                        .padding(.trailing, 7)

                    if members.isEmpty {
                        Text("拖入或右键移动会话至此")
                            .font(theme.font(.caption))
                            .foregroundStyle(theme.textMuted)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(spacing: 3) {
                            ForEach(members) { profile in
                                connectionRowItem(profile: profile)
                            }
                        }
                    }
                }
                .padding(.bottom, 2)
            }
        }
        .padding(isDropTargeted ? 3 : 0)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDropTargeted ? theme.accentSoft : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isDropTargeted ? theme.accentBorder : Color.clear, lineWidth: 1)
        )
        .dropDestination(for: String.self) { items, _ in
            handleDropConnectionStrings(items, intoFolder: folder.id)
        } isTargeted: { targeted in
            dropTargetFolderId = targeted ? folder.id : (dropTargetFolderId == folder.id ? nil : dropTargetFolderId)
        }
    }

    private func connectionRowItem(profile: ConnectionProfile) -> some View {
        ConnectionSidebarRow(
            profile: profile,
            isActive: workspaceManager.activeSession?.connection.id == profile.id,
            openTabCount: workspaceManager.sessions.filter { $0.connection.id == profile.id }.count
        )
        .onTapGesture {
            workspaceManager.openOrFocusConnection(profile)
        }
        .draggable(profile.id.uuidString)
        .contextMenu {
            Button("在新标签页中打开") {
                workspaceManager.openConnectionInNewTab(profile)
            }
            Button("编辑连接...") {
                uiState.editingConnection = profile
            }
            Button("测试连通性") {
                runQuickTest(for: profile)
            }

            Divider()

            Menu("移动到文件夹") {
                Button {
                    try? connectionStore.moveConnection(id: profile.id, toFolder: nil)
                } label: {
                    HStack {
                        Text("未分组（顶层）")
                        if profile.folderId == nil {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                if !connectionStore.folders.isEmpty {
                    Divider()
                    ForEach(connectionStore.folders) { folder in
                        Button {
                            try? connectionStore.moveConnection(id: profile.id, toFolder: folder.id)
                            connectionStore.setFolderExpanded(id: folder.id, expanded: true)
                        } label: {
                            HStack {
                                Text(folder.name)
                                if profile.folderId == folder.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Divider()
                Button("新建文件夹并移入...") {
                    pendingMoveConnectionId = profile.id
                    newFolderName = ""
                    folderSheetError = nil
                    isShowingNewFolderSheet = true
                }
            }

            Divider()
            Button("删除连接", role: .destructive) {
                connectionToDelete = profile
            }
        }
    }

    private func handleDropConnectionStrings(_ items: [String], intoFolder folderId: UUID?) -> Bool {
        var moved = false
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let uuid = UUID(uuidString: trimmed),
                  connectionStore.connection(for: uuid) != nil
            else { continue }
            try? connectionStore.moveConnection(id: uuid, toFolder: folderId)
            moved = true
        }
        if moved, let folderId {
            connectionStore.setFolderExpanded(id: folderId, expanded: true)
        }
        return moved
    }

    private var newFolderSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pendingMoveConnectionId == nil ? "新建会话文件夹" : "新建文件夹并移入会话")
                .font(theme.font(.heading))
            Text("用于在左侧边栏分组管理不同环境或集群的 S3 连接。")
                .font(theme.font(.caption))
                .foregroundStyle(.secondary)

            TextField("例如：生产备份、测试环境", text: $newFolderName)
                .font(theme.font(.body))
                .textFieldStyle(.roundedBorder)
                .onSubmit { submitNewFolder() }

            if let folderSheetError {
                Text(folderSheetError)
                    .font(theme.font(.caption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") {
                    pendingMoveConnectionId = nil
                    isShowingNewFolderSheet = false
                }
                Button("创建") {
                    submitNewFolder()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(theme.font(.control))
        }
        .padding()
        .frame(width: theme.scaled(360))
    }

    private func submitNewFolder() {
        do {
            let created = try connectionStore.createFolder(named: newFolderName)
            if let connId = pendingMoveConnectionId {
                try? connectionStore.moveConnection(id: connId, toFolder: created.id)
                connectionStore.setFolderExpanded(id: created.id, expanded: true)
            }
            pendingMoveConnectionId = nil
            isShowingNewFolderSheet = false
        } catch {
            folderSheetError = error.localizedDescription
        }
    }

    private func renameFolderSheet(for folder: ConnectionFolder) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重命名会话文件夹")
                .font(theme.font(.heading))

            TextField("文件夹名称", text: $renameFolderInput)
                .font(theme.font(.body))
                .textFieldStyle(.roundedBorder)
                .onSubmit { submitRenameFolder(folder) }

            if let folderSheetError {
                Text(folderSheetError)
                    .font(theme.font(.caption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { folderToRename = nil }
                Button("保存") { submitRenameFolder(folder) }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameFolderInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(theme.font(.control))
        }
        .padding()
        .frame(width: theme.scaled(340))
    }

    private func submitRenameFolder(_ folder: ConnectionFolder) {
        do {
            try connectionStore.renameFolder(id: folder.id, to: renameFolderInput)
            folderToRename = nil
        } catch {
            folderSheetError = error.localizedDescription
        }
    }

    private var themeModeSelector: some View {
        HStack(spacing: 2) {
            themeModePill(mode: .slateLight, title: "石板浅色", icon: "sun.max")
            themeModePill(mode: .graphiteDark, title: "石墨暗色", icon: "moon")
            themeModePill(mode: .system, title: "自动", icon: "circle.lefthalf.filled")
        }
        .padding(2)
        .frame(height: theme.scaled(30))
        .background(theme.inputBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(theme.controlBorder, lineWidth: 1)
        )
    }

    private func themeModePill(mode: AppThemeMode, title: String, icon: String) -> some View {
        let isSelected = (uiState.themeMode == mode)
        return Button {
            withAnimation(AppMotion.snappy) {
                uiState.themeMode = mode
            }
        } label: {
            ZStack {
                if isSelected {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(theme.cardBg)
                        .shadow(color: theme.cardShadow, radius: 1, y: 1)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(theme.controlBorder, lineWidth: 1)
                        )
                        .matchedGeometryEffect(id: "themePill", in: themePillNamespace)
                }

                HStack(spacing: 3) {
                    Image(systemName: icon)
                        .font(theme.font(.caption, weight: .medium))
                    Text(title)
                        .font(theme.font(.caption, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                }
                .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("切换外观主题为\(mode.displayName)")
    }

    private var fontScaleSelector: some View {
        HStack(spacing: 4) {
            Image(systemName: "textformat.size")
                .font(theme.font(.caption))
                .foregroundStyle(theme.textMuted)

            Text("字号")
                .font(theme.font(.caption))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                Button {
                    uiState.decreaseFontScale()
                } label: {
                    Text("A-")
                        .font(theme.font(.caption, weight: .semibold))
                        .frame(width: theme.scaled(24), height: theme.scaled(22))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(uiState.fontScaleMode == .compact ? theme.textMuted.opacity(0.4) : theme.textPrimary)
                .disabled(uiState.fontScaleMode == .compact)
                .help("缩小界面字号 (⌘-)")

                Menu {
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
                } label: {
                    let badgeText = uiState.fontScaleMode == .auto
                        ? "自动 \(uiState.effectiveScalePercent)%"
                        : "\(uiState.effectiveScalePercent)%"
                    Text(badgeText)
                        .font(theme.font(.caption, weight: .medium, monospacedDigits: true))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 6)
                        .frame(height: theme.scaled(22))
                        .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("选择屏幕字号缩放比例 (⌘0 重置为自动)")

                Button {
                    uiState.increaseFontScale()
                } label: {
                    Text("A+")
                        .font(theme.font(.caption, weight: .semibold))
                        .frame(width: theme.scaled(24), height: theme.scaled(22))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(uiState.fontScaleMode == .extraLarge ? theme.textMuted.opacity(0.4) : theme.textPrimary)
                .disabled(uiState.fontScaleMode == .extraLarge)
                .help("放大界面字号 (⌘=)")
            }
            .padding(2)
            .background(theme.inputBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(theme.controlBorder, lineWidth: 1)
            )
        }
        .padding(.horizontal, 2)
    }

    private func runQuickTest(for profile: ConnectionProfile) {
        let secret = connectionStore.secretKey(for: profile.id)
        let token = connectionStore.sessionToken(for: profile.id)
        let service = S3Service(connection: profile, secretKey: secret, sessionToken: token)
        Task {
            do {
                let message = try await service.testConnection()
                quickTestResult = ("测试成功 - \(profile.name)", message)
            } catch {
                quickTestResult = ("测试失败 - \(profile.name)", error.localizedDescription)
            }
        }
    }
}

private struct ConnectionFolderHeaderRow: View {
    let folder: ConnectionFolder
    let itemCount: Int
    let isDropTargeted: Bool
    let onToggleExpand: () -> Void
    let onAddConnection: () -> Void

    @Environment(\.appTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(theme.font(.micro, weight: .semibold))
                .foregroundStyle(theme.textMuted)
                .rotationEffect(.degrees(folder.isExpanded ? 90 : 0))
                .frame(width: theme.scaled(12))

            Image(systemName: folder.isExpanded ? "folder.fill" : "folder")
                .font(theme.font(.subhead))
                .foregroundStyle(theme.folderIcon)

            Text(folder.name)
                .font(theme.font(.subhead, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if isHovered {
                Button {
                    onAddConnection()
                } label: {
                    Image(systemName: "plus")
                        .font(theme.font(.micro, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: theme.scaled(18), height: theme.scaled(18))
                        .background(theme.controlBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("在此文件夹新建连接")
            }

            Text("\(itemCount)")
                .font(theme.font(.micro, weight: .medium, monospacedDigits: true))
                .foregroundStyle(theme.textMuted)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(theme.hairline.opacity(0.7), in: Capsule())
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isDropTargeted ? theme.accentSoft : (isHovered ? theme.rowHoverBg : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onToggleExpand()
        }
        .onHover { isHovered = $0 }
    }
}

private struct ConnectionSidebarRow: View {
    let profile: ConnectionProfile
    let isActive: Bool
    let openTabCount: Int

    @Environment(\.appTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(openTabCount > 0 ? theme.accentSoft : theme.hairline)
                    .frame(width: theme.scaled(30), height: theme.scaled(30))
                Image(systemName: "externaldrive.fill")
                    .font(theme.font(.subhead))
                    .foregroundStyle(openTabCount > 0 ? theme.accent : theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(profile.name)
                        .font(theme.font(.body, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)

                    if openTabCount > 0 {
                        PulsingStatusBeacon(color: theme.statusOnline, size: 6, isPulsing: isActive)
                    }
                }

                HStack(spacing: 4) {
                    Text(profile.displayEndpointHost)
                        .font(theme.font(.monoSmall))
                        .foregroundStyle(theme.textMuted)
                        .lineLimit(1)

                    if profile.allowInsecureSSL {
                        Text("TLS")
                            .font(theme.font(.micro, weight: .semibold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(theme.tlsBadgeBg, in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(theme.tlsBadgeText)
                    }
                }
            }

            Spacer(minLength: 0)

            if openTabCount > 1 {
                Text("\(openTabCount)")
                    .font(theme.font(.caption, monospacedDigits: true))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.accentSoft, in: Capsule())
                    .foregroundStyle(theme.accent)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isActive ? theme.cardBg : (isHovered ? theme.rowHoverBg : Color.clear))
                .shadow(color: isActive ? theme.cardShadow : .clear, radius: 2, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isActive ? theme.accentBorder : (isHovered ? theme.hairline : Color.clear), lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            if isActive {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [theme.uplinkPrimary, theme.downlinkPrimary],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 3)
                    .padding(.vertical, 6)
                    .shadow(color: theme.glowCyan, radius: 3)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(AppMotion.hover) {
                isHovered = hovering
            }
        }
    }
}

private struct BookmarkSidebarRow: View {
    let bookmark: BookmarkItem
    let connectionName: String

    @Environment(\.appTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(theme.bookmarkIcon.opacity(0.14))
                    .frame(width: theme.scaled(26), height: theme.scaled(26))
                Image(systemName: "star.fill")
                    .font(theme.font(.caption))
                    .foregroundStyle(theme.bookmarkIcon)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(bookmark.title)
                    .font(theme.font(.subhead, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text("\(connectionName) / \(bookmark.displayLocation)")
                    .font(theme.font(.caption))
                    .foregroundStyle(theme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? theme.rowHoverBg : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}
