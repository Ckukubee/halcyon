import AppKit
import S3Core
import SwiftUI

/// Finder-style horizontal Miller Columns browser showing multi-level directories side-by-side.
struct MillerColumnsBrowserView: View {
    @ObservedObject var session: BrowserSession
    let hasClipboard: Bool
    let onInspect: (S3ObjectItem) -> Void
    let onQuickLook: (S3ObjectItem) -> Void
    let onDownload: ([S3ObjectItem]) -> Void
    let onCopy: ([S3ObjectItem]) -> Void
    let onPasteToPrefix: (String) -> Void
    let onNewFolderInPrefix: (String) -> Void
    let onUploadToPrefix: (String) -> Void
    let onRename: (S3ObjectItem) -> Void
    let onMove: ([S3ObjectItem]) -> Void
    let onDelete: ([S3ObjectItem]) -> Void
    let onCopyText: (String, String) -> Void

    @Environment(\.appTheme) private var theme

    var body: some View {
        let columns = session.activeColumns

        GeometryReader { geo in
            let columnHeight = max(120, geo.size.height)

            ScrollViewReader { scrollProxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 0) {
                        ForEach(columns) { column in
                            columnView(for: column)
                                .frame(width: theme.scaled(272), height: columnHeight)
                                .id(column.id)

                            ThemeHairline(axis: .vertical)
                                .frame(height: columnHeight)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minWidth: geo.size.width, minHeight: columnHeight, maxHeight: columnHeight, alignment: .topLeading)
                }
                .frame(width: geo.size.width, height: columnHeight)
                .background(theme.surfaceBg)
                .onAppear {
                    scrollToDeepestColumn(using: scrollProxy, animated: false)
                }
                .onChange(of: session.columnDrillPrefixes) { _, _ in
                    scrollToDeepestColumn(using: scrollProxy, animated: true)
                }
            }
        }
    }

    private func scrollToDeepestColumn(using scrollProxy: ScrollViewProxy, animated: Bool) {
        guard let last = session.activeColumns.last else { return }
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeInOut(duration: 0.18)) {
                    scrollProxy.scrollTo(last.id, anchor: .trailing)
                }
            } else {
                scrollProxy.scrollTo(last.id, anchor: .trailing)
            }
        }
    }

    private func columnView(for column: BrowserColumnData) -> some View {
        let columnError = session.subdirectoryError(for: column.prefix)

        return VStack(spacing: 0) {
            // Column Header
            HStack(spacing: 6) {
                Image(systemName: column.columnIndex == 0 ? "cylinder.split.1x2.fill" : "folder.fill")
                    .font(theme.font(.caption))
                    .foregroundStyle(column.columnIndex == 0 ? theme.accent : theme.folderIcon)
                Text(column.title)
                    .font(theme.font(.subhead, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if column.isLoading {
                    OrbitalScannerLoader(size: theme.scaled(13))
                } else {
                    Text("\(column.items.count)")
                        .font(theme.font(.caption, monospacedDigits: true))
                        .foregroundStyle(theme.textMuted)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: theme.scaled(32))
            .background(theme.toolbarBg)
            .overlay(alignment: .bottom) {
                LaserScanLoadingBar(isActive: column.isLoading)
            }

            ThemeHairline()

            if column.isLoading && column.items.isEmpty {
                VStack(spacing: 10) {
                    OrbitalScannerLoader(size: theme.scaled(30))
                    Text("加载中...")
                        .font(theme.font(.caption))
                        .foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let columnError, column.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: theme.scaled(22)))
                        .foregroundStyle(theme.warning)
                    Text(columnError)
                        .font(theme.font(.caption))
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                    Button("重试") {
                        Task { await session.loadSubdirectory(prefix: column.prefix, reset: true) }
                    }
                    .buttonStyle(ToolbarButtonStyle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if column.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: theme.scaled(26)))
                        .foregroundStyle(theme.textMuted.opacity(0.45))
                    Text("空目录")
                        .font(theme.font(.subhead))
                        .foregroundStyle(theme.textMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .contextMenu {
                    emptyAreaContextMenu(for: column)
                }
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 2) {
                        ForEach(column.items) { item in
                            columnRow(item: item, column: column)
                        }

                        if column.isTruncated {
                            Button {
                                Task { await session.loadMoreInColumn(prefix: column.prefix) }
                            } label: {
                                HStack(spacing: 4) {
                                    if column.isLoading {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text("加载更多...")
                                        .font(theme.font(.caption))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .contextMenu {
                            emptyAreaContextMenu(for: column)
                        }
                )
            }
        }
    }

    private func columnRow(item: S3ObjectItem, column: BrowserColumnData) -> some View {
        let isSelected = session.selectedKeys.contains(item.key)
        let isBranchActive = (column.activeChildFolderKey == item.key)

        return MillerColumnRowView(
            item: item,
            iconName: iconName(for: item),
            iconColor: iconColor(for: item),
            isSelected: isSelected,
            isBranchActive: isBranchActive,
            onTap: {
                let clickCount = NSApp.currentEvent?.clickCount ?? 1
                if item.isFolder {
                    if clickCount >= 2 {
                        Task { await session.enterFolder(item) }
                    } else {
                        Task { await session.selectColumnFolder(item, atColumnIndex: column.columnIndex) }
                    }
                } else {
                    session.selectColumnFile(item, atColumnIndex: column.columnIndex)
                    if clickCount >= 2 {
                        onQuickLook(item)
                    }
                }
            }
        )
        .contextMenu {
            itemContextMenu(item: item, column: column)
        }
    }

    @ViewBuilder
    private func itemContextMenu(item: S3ObjectItem, column: BrowserColumnData) -> some View {
        if item.isFolder {
            Button("以此目录为根路径打开") {
                Task { await session.enterFolder(item) }
            }
            Button("计算文件夹大小") {
                Task { await session.calculateFolderSize(for: item) }
            }
        } else {
            Button("快速预览 (Space)") {
                onQuickLook(item)
            }
            Button("查看详情与在线预览") {
                onInspect(item)
            }
            Button("复制临时分享链接 (1小时)") {
                if let url = try? session.generatePresignedURL(for: item, expiresIn: 3600) {
                    onCopyText(url.absoluteString, "已复制 1 小时临时分享链接")
                }
            }
        }

        Divider()

        Button("复制对象") {
            onCopy([item])
        }
        if hasClipboard {
            Button("粘贴到此列目录") {
                onPasteToPrefix(column.prefix)
            }
        }
        Button("重命名...") {
            onRename(item)
        }
        Button("移动到...") {
            onMove([item])
        }
        Button("下载...") {
            onDownload([item])
        }
        Button("复制完整 Key") {
            onCopyText(item.key, "已复制 Key: \(item.key)")
        }
        Divider()
        Button("删除...", role: .destructive) {
            onDelete([item])
        }
    }

    @ViewBuilder
    private func emptyAreaContextMenu(for column: BrowserColumnData) -> some View {
        Button("在此列新建文件夹...") {
            onNewFolderInPrefix(column.prefix)
        }
        Button("上传文件到此列...") {
            onUploadToPrefix(column.prefix)
        }
        if hasClipboard {
            Button("粘贴到此列") {
                onPasteToPrefix(column.prefix)
            }
        }
        Divider()
        Button("刷新此列") {
            Task { await session.loadSubdirectory(prefix: column.prefix, reset: true) }
        }
    }

    private func iconName(for item: S3ObjectItem) -> String {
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

    private func iconColor(for item: S3ObjectItem) -> Color {
        item.isFolder ? theme.folderIcon : theme.fileIcon
    }
}

private struct MillerColumnRowView: View {
    let item: S3ObjectItem
    let iconName: String
    let iconColor: Color
    let isSelected: Bool
    let isBranchActive: Bool
    let onTap: () -> Void

    @Environment(\.appTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 7) {
                Image(systemName: iconName)
                    .font(theme.font(.body))
                    .foregroundStyle(isSelected ? Color.white : iconColor)
                    .frame(width: theme.scaled(20))

                Text(item.name)
                    .font(theme.font(.body, weight: (isSelected || isBranchActive) ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white : theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if item.isFolder {
                    Image(systemName: "chevron.right")
                        .font(theme.font(.micro, weight: .bold))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.9) : (isBranchActive ? theme.accent : theme.textMuted))
                } else {
                    Text(item.formattedSize)
                        .font(theme.font(.caption, monospacedDigits: true))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : theme.textMuted)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: theme.scaled(31))
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundStyle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? theme.uplinkSecondary.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .shadow(color: isSelected ? theme.glowPrimary.opacity(0.65) : .clear, radius: 4, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(AppMotion.hover) {
                isHovered = hovering
            }
        }
    }

    private var backgroundStyle: AnyShapeStyle {
        if isSelected {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [theme.uplinkPrimary, theme.accent],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
        if isBranchActive {
            return AnyShapeStyle(theme.accentSoft)
        }
        if isHovered {
            return AnyShapeStyle(theme.rowHoverBg)
        }
        return AnyShapeStyle(Color.clear)
    }
}
