import AppKit
import S3Core
import SwiftUI

struct ObjectInspectorView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var uiState: AppUIState
    @Environment(\.appTheme) private var theme

    @State private var expiresInSeconds: Int = 3600
    @State private var copiedFeedback = false
    @State private var formatJSON = false
    @State private var isOpeningQuickLook = false
    @State private var quickLookError: String? = nil

    // Inline Text Editor State
    @State private var isEditingText = false
    @State private var editingText = ""
    @State private var isSavingText = false
    @State private var saveTextError: String? = nil
    @State private var savedBanner = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("对象详情与预览")
                    .font(theme.font(.title, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                if session.isLoadingInspector {
                    OrbitalScannerLoader(size: theme.scaled(16))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, theme.scaled(10))
            .background(theme.toolbarBg)
            .overlay(alignment: .bottom) {
                LaserScanLoadingBar(isActive: session.isLoadingInspector)
            }

            ThemeHairline()

            if let item = session.inspectedItem {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        heroCard(item: item)
                        if item.isFolder {
                            folderContentsCard(folder: item)
                            folderStatsCard(folder: item)
                        } else {
                            metadataCard(item: item)
                            presignedCard(item: item)
                            previewCard(item: item)
                        }
                    }
                    .padding(12)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: theme.scaled(34)))
                        .foregroundStyle(theme.textMuted.opacity(0.65))
                    Text("选中任意文件或文件夹")
                        .font(theme.font(.title, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                    Text("可查看元信息、统计目录体积、生成分享链接、在线预览或直接编辑小体积配置文件。")
                        .font(theme.font(.subhead))
                        .foregroundStyle(theme.textMuted)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme.inspectorBg)
        .onChange(of: session.inspectedItem?.key) { _, _ in
            isEditingText = false
            saveTextError = nil
            savedBanner = false
            quickLookError = nil
        }
        .onChange(of: session.isLoadingInspector) { _, loading in
            if !loading {
                uiState.refreshCacheSize()
            }
        }
    }

    // MARK: - Cards

    private func heroCard(item: S3ObjectItem) -> some View {
        inspectorCard {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(theme.accentSoft)
                        .frame(width: theme.scaled(42), height: theme.scaled(42))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(theme.accentBorder.opacity(0.65), lineWidth: 1)
                        )
                        .shadow(color: theme.glowPrimary.opacity(0.5), radius: 5)
                    Image(systemName: item.isFolder ? "folder.fill" : (item.isImagePreviewable ? "photo" : "doc.fill"))
                        .font(.system(size: theme.scaled(19)))
                        .foregroundStyle(item.isFolder ? theme.folderIcon : theme.accent)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name)
                        .font(theme.font(.title, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                        .textSelection(.enabled)

                    HStack(spacing: 6) {
                        Text(item.isFolder ? "文件夹" : (item.fileExtension.isEmpty ? "文件" : item.fileExtension.uppercased()))
                            .font(theme.font(.micro, weight: .semibold))
                            .foregroundStyle(theme.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.hairline, in: Capsule())

                        if !item.isFolder {
                            Text(item.formattedSize)
                                .font(theme.font(.caption, monospacedDigits: true))
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                }
                Spacer(minLength: 0)

                if item.isFolder {
                    Button {
                        Task { await session.enterFolder(item) }
                    } label: {
                        Label("进入", systemImage: "arrow.right.circle")
                    }
                    .buttonStyle(ToolbarButtonStyle())
                    .help("将此目录作为当前根路径打开")
                } else if let parentFolder = session.parentFolderItem(for: item) {
                    Button {
                        session.inspect(parentFolder)
                    } label: {
                        Label("上级", systemImage: "folder")
                    }
                    .buttonStyle(ToolbarButtonStyle())
                    .help("返回查看上级目录「\(parentFolder.name)」的内容列表")
                }
            }
        }
    }

    private func folderContentsCard(folder: S3ObjectItem) -> some View {
        let state = session.subdirectoryState(for: folder.key)
        let children = session.subdirectoryItems(for: folder.key, applySearch: false)
        let isLoading = session.isSubdirectoryLoading(folder.key)
        let subError = session.subdirectoryError(for: folder.key)
        let isTruncated = session.isSubdirectoryTruncated(folder.key)

        return inspectorCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("目录内容")
                        .font(theme.font(.subhead, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if let state {
                        Text("\(state.folders.count) 个目录, \(state.files.count) 个文件")
                            .font(theme.font(.caption, monospacedDigits: true))
                            .foregroundStyle(.tertiary)
                    }

                    Spacer()

                    Button {
                        Task { await session.loadSubdirectory(prefix: folder.key, reset: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(theme.font(.subhead))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(isLoading)
                    .help("重新加载此目录内容")
                }

                if isLoading && children.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取目录内容...")
                            .font(theme.font(.subhead))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                } else if let subError, children.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("读取失败: \(subError)")
                            .font(theme.font(.subhead))
                            .foregroundStyle(.red)
                        Button("重试") {
                            Task { await session.loadSubdirectory(prefix: folder.key, reset: true) }
                        }
                        .controlSize(.small)
                    }
                } else if children.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(theme.font(.subhead))
                            .foregroundStyle(.tertiary)
                        Text("该目录为空")
                            .font(theme.font(.subhead))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 8)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 2) {
                            ForEach(children) { child in
                                Button {
                                    let clickCount = NSApp.currentEvent?.clickCount ?? 1
                                    if child.isFolder && clickCount >= 2 {
                                        Task { await session.enterFolder(child) }
                                    } else {
                                        session.selectChildFromInspector(child, parentFolder: folder)
                                    }
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: inspectorChildIconName(for: child))
                                            .font(theme.font(.body))
                                            .foregroundStyle(inspectorChildIconColor(for: child))
                                            .frame(width: theme.scaled(18))

                                        Text(child.name)
                                            .font(theme.font(.body))
                                            .foregroundStyle(theme.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: .infinity, alignment: .leading)

                                        if child.isFolder {
                                            Image(systemName: "chevron.right")
                                                .font(theme.font(.micro, weight: .semibold))
                                                .foregroundStyle(theme.textMuted)
                                        } else {
                                            Text(child.formattedSize)
                                                .font(theme.font(.caption, monospacedDigits: true))
                                                .foregroundStyle(theme.textMuted)
                                        }
                                    }
                                    .padding(.horizontal, 6)
                                    .frame(height: theme.scaled(28))
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(theme.surfaceBg)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(theme.hairline, lineWidth: 1)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            if isTruncated {
                                Button {
                                    Task { await session.loadSubdirectory(prefix: folder.key, reset: false) }
                                } label: {
                                    HStack(spacing: 4) {
                                        if isLoading {
                                            ProgressView().controlSize(.mini)
                                        }
                                        Text("加载更多...")
                                            .font(theme.font(.caption))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .frame(maxHeight: theme.scaled(300))
                }
            }
        }
        .task(id: folder.key) {
            if session.subdirectoryState(for: folder.key) == nil && !session.isSubdirectoryLoading(folder.key) {
                await session.loadSubdirectory(prefix: folder.key, reset: true)
            }
        }
    }

    private func inspectorChildIconName(for item: S3ObjectItem) -> String {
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

    private func inspectorChildIconColor(for item: S3ObjectItem) -> Color {
        item.isFolder ? theme.folderIcon : theme.fileIcon
    }

    private func folderStatsCard(folder: S3ObjectItem) -> some View {
        inspectorCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("目录统计")
                    .font(theme.font(.subhead, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)

                metaRow(label: "完整前缀", value: folder.key, monospaced: true, copyValue: folder.key)

                let isCalculating = session.calculatingFolderKeys.contains(folder.key)
                if let stats = session.folderStatsByKey[folder.key] {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("总体积")
                                .font(theme.font(.caption))
                                .foregroundStyle(theme.textMuted)
                            Text(ByteCountFormatter.string(fromByteCount: stats.totalBytes, countStyle: .file))
                                .font(theme.font(.heading, weight: .semibold, monospacedDigits: true))
                                .foregroundStyle(theme.textPrimary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("对象数量")
                                .font(theme.font(.caption))
                                .foregroundStyle(theme.textMuted)
                            Text("\(stats.fileCount) 个文件")
                                .font(theme.font(.heading, weight: .semibold, monospacedDigits: true))
                                .foregroundStyle(theme.textPrimary)
                        }
                    }
                    .padding(8)
                    .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(theme.accentBorder, lineWidth: 1)
                    )
                }

                if isCalculating {
                    WarpTunnelProgressBar(
                        mode: .scanning,
                        state: .active(progress: 1.0, bytesPerSecond: 0),
                        height: theme.scaled(10),
                        showPercentOverlay: false
                    )
                }

                Button {
                    Task { await session.calculateFolderSize(for: folder) }
                } label: {
                    HStack(spacing: 6) {
                        if isCalculating {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chart.pie.fill")
                        }
                        Text(isCalculating ? "正在递归统计..." : (session.folderStatsByKey[folder.key] == nil ? "计算目录总大小" : "重新统计"))
                    }
                    .font(theme.font(.control, weight: .medium))
                    .foregroundStyle(theme.primaryButtonText)
                    .frame(maxWidth: .infinity)
                    .frame(height: theme.scaled(32))
                    .background(theme.primaryButtonBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isCalculating)
            }
        }
    }

    private func metadataCard(item: S3ObjectItem) -> some View {
        inspectorCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("基础元信息 (Metadata)")
                    .font(theme.font(.subhead, weight: .semibold))
                    .foregroundStyle(.secondary)

                metaRow(label: "完整 Key", value: item.key, monospaced: true, copyValue: item.key)
                metaRow(
                    label: "精确大小",
                    value: "\(item.formattedSize) (\(session.inspectedMetadata?.contentLength ?? item.size) Bytes)"
                )
                metaRow(
                    label: "Content-Type",
                    value: session.inspectedMetadata?.contentType ?? "读取中...",
                    monospaced: true
                )
                if let etag = session.inspectedMetadata?.etag ?? item.etag {
                    metaRow(label: "ETag", value: etag, monospaced: true, copyValue: etag)
                }
                if let modified = session.inspectedMetadata?.lastModified ?? item.lastModified {
                    metaRow(label: "修改时间", value: Self.dateFormatter.string(from: modified))
                }

                if let userMeta = session.inspectedMetadata?.userMetadata, !userMeta.isEmpty {
                    Divider().padding(.vertical, 2)
                    Text("自定义属性 (x-amz-meta-*)")
                        .font(theme.font(.subhead, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(userMeta.keys.sorted(), id: \.self) { k in
                        metaRow(label: k, value: userMeta[k] ?? "", monospaced: true)
                    }
                }
            }
        }
    }

    private func metaRow(label: String, value: String, monospaced: Bool = false, copyValue: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                    .font(theme.font(.caption))
                    .foregroundStyle(.tertiary)
                Spacer()
                if let copyValue {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copyValue, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(theme.font(.caption))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("复制 \(label)")
                }
            }
            Text(value)
                .font(monospaced ? theme.font(.monoSmall) : theme.font(.subhead))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func presignedCard(item: S3ObjectItem) -> some View {
        inspectorCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("临时分享链接 (Presigned URL)")
                    .font(theme.font(.subhead, weight: .semibold))
                    .foregroundStyle(.secondary)

                HStack {
                    Picker("有效期", selection: $expiresInSeconds) {
                        Text("15 分钟").tag(900)
                        Text("1 小时").tag(3600)
                        Text("24 小时").tag(86400)
                        Text("7 天").tag(604800)
                    }
                    .labelsHidden()
                    .controlSize(.regular)
                    .frame(width: theme.scaled(118))

                    Button {
                        if let url = try? session.generatePresignedURL(for: item, expiresIn: expiresInSeconds) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            copiedFeedback = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                copiedFeedback = false
                            }
                        }
                    } label: {
                        Label(
                            copiedFeedback ? "已复制链接" : "生成并复制",
                            systemImage: copiedFeedback ? "checkmark" : "link"
                        )
                        .font(theme.font(.caption, weight: .medium))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }
        }
    }

    @ViewBuilder
    private func previewCard(item: S3ObjectItem) -> some View {
        inspectorCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("在线预览")
                        .font(theme.font(.subhead, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()

                    if case .text(let content, let isTruncated, _, let isLossyDecoded) = session.inspectedPreview,
                       !isTruncated,
                       !isLossyDecoded {
                        Button(isEditingText ? "返回预览" : "在线编辑") {
                            if isEditingText {
                                isEditingText = false
                            } else {
                                editingText = content
                                saveTextError = nil
                                isEditingText = true
                            }
                        }
                        .font(theme.font(.caption))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Button {
                        openQuickLookPanel(for: item)
                    } label: {
                        HStack(spacing: 4) {
                            if isOpeningQuickLook {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                            }
                            Text("大窗")
                        }
                        .font(theme.font(.caption))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isOpeningQuickLook)
                    .help("使用系统 Quick Look 大窗查看完整排版 (Space)")
                }

                if let quickLookError {
                    Text("快速预览失败: \(quickLookError)")
                        .font(theme.font(.caption))
                        .foregroundStyle(.red)
                }

                if let error = session.inspectorError {
                    Text("加载预览失败: \(error)")
                        .font(theme.font(.subhead))
                        .foregroundStyle(.red)
                } else if let preview = session.inspectedPreview {
                    switch preview {
                    case .image(let data):
                        if let nsImage = NSImage(data: data) {
                            Image(nsImage: nsImage)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: theme.scaled(280))
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        } else {
                            Text("无法解码该图片格式")
                                .font(theme.font(.subhead))
                                .foregroundStyle(.secondary)
                        }

                    case .quickLookFile(let fileURL):
                        Group {
                            if item.isPDF {
                                PDFKitInlineView(url: fileURL)
                                    .id(fileURL)
                            } else {
                                QuickLookInlineView(url: fileURL)
                                    .id(fileURL)
                            }
                        }
                        .frame(height: theme.scaled(340))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                        )

                        Text("提示：点击右上角「大窗」或在列表按空格键，可宽屏查看完整排版与多工作表。")
                            .font(theme.font(.caption))
                            .foregroundStyle(.tertiary)

                    case .deferredQuickLook(let totalSize):
                        let totalText = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("该文档体积为 \(totalText)（超过 30 MB 自动预览阈值），为节省带宽未自动下载。")
                                .font(theme.font(.subhead))
                                .foregroundStyle(.secondary)
                            Button {
                                session.inspect(item, forceDownloadLargeFile: true)
                            } label: {
                                Label("下载并加载预览", systemImage: "arrow.down.doc")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))

                    case .text(let content, let isTruncated, let totalSize, let isLossyDecoded):
                        if isEditingText && !isLossyDecoded {
                            inlineTextEditor(item: item)
                        } else {
                            if item.fileExtension == "json" {
                                Toggle("格式化 JSON", isOn: $formatJSON)
                                    .toggleStyle(.checkbox)
                                    .font(theme.font(.subhead))
                            }

                            if isLossyDecoded {
                                HStack(spacing: 6) {
                                    Image(systemName: "info.circle.fill")
                                        .foregroundStyle(theme.warning)
                                    Text("该文件非标准 UTF-8 编码，已按只读方式展示以避免写回破坏原字符编码。")
                                        .font(theme.font(.caption))
                                        .foregroundStyle(theme.textPrimary)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.warningSoft, in: RoundedRectangle(cornerRadius: 6))
                            } else if isTruncated {
                                let totalText = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
                                HStack(spacing: 6) {
                                    Image(systemName: "info.circle.fill")
                                        .foregroundStyle(theme.warning)
                                    Text("文件总大小 \(totalText)，已通过 Range 仅预览前 512 KB（大文件仅支持只读预览）。")
                                        .font(theme.font(.caption))
                                        .foregroundStyle(theme.textPrimary)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.warningSoft, in: RoundedRectangle(cornerRadius: 6))
                            }

                            let renderedText = renderedPreviewText(content: content, ext: item.fileExtension)
                            ScrollView([.vertical, .horizontal]) {
                                Text(renderedText)
                                    .font(theme.font(.monoBody))
                                    .foregroundStyle(theme.textPrimary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                            }
                            .frame(height: theme.scaled(270))
                            .background(theme.inputBg, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(theme.hairline, lineWidth: 1)
                            )
                        }

                        if savedBanner {
                            Label("已保存并写回 S3 对象存储", systemImage: "checkmark.circle.fill")
                                .font(theme.font(.subhead))
                                .foregroundStyle(theme.statusOnline)
                        }

                    case .unsupported(let reason):
                        Text(reason)
                            .font(theme.font(.subhead))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    }
                } else if session.isLoadingInspector {
                    VStack(alignment: .leading, spacing: 6) {
                        if let progress = session.inspectorDownloadProgress {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                            Text("正在缓存预览文档 \(Int(progress * 100))%...")
                                .font(theme.font(.subhead))
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("正在拉取预览内容...")
                                    .font(theme.font(.subhead))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func inlineTextEditor(item: S3ObjectItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $editingText)
                .font(theme.font(.monoBody))
                .scrollContentBackground(.hidden)
                .frame(height: theme.scaled(270))
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.accentColor.opacity(0.45), lineWidth: 1)
                )

            if let saveTextError {
                Text("保存失败: \(saveTextError)")
                    .font(theme.font(.caption))
                    .foregroundStyle(.red)
            }

            HStack {
                if item.fileExtension == "json" {
                    Button("格式化 JSON") {
                        editingText = renderedPreviewText(content: editingText, ext: "json", forceFormat: true)
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button("取消") {
                    isEditingText = false
                }
                .controlSize(.small)

                Button {
                    saveEditedText(for: item)
                } label: {
                    HStack(spacing: 4) {
                        if isSavingText {
                            ProgressView().controlSize(.mini)
                        }
                        Text(isSavingText ? "保存中..." : "保存到 S3")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSavingText)
            }
        }
    }

    private func saveEditedText(for item: S3ObjectItem) {
        isSavingText = true
        saveTextError = nil
        let textToSave = editingText
        let targetKey = item.key
        Task {
            do {
                try await session.saveEditedText(textToSave, for: item)
                if session.inspectedItem?.key == targetKey {
                    isEditingText = false
                    savedBanner = true
                    Task {
                        try? await Task.sleep(for: .seconds(2.5))
                        if session.inspectedItem?.key == targetKey {
                            savedBanner = false
                        }
                    }
                }
            } catch {
                if session.inspectedItem?.key == targetKey {
                    saveTextError = error.localizedDescription
                }
            }
            if session.inspectedItem?.key == targetKey {
                isSavingText = false
            } else {
                isSavingText = false
            }
        }
    }

    private func openQuickLookPanel(for item: S3ObjectItem) {
        isOpeningQuickLook = true
        quickLookError = nil
        Task {
            do {
                let url = try await session.prepareQuickLookURL(for: item)
                uiState.refreshCacheSize()
                QuickLookCoordinator.shared.show(url: url)
            } catch {
                quickLookError = error.localizedDescription
            }
            isOpeningQuickLook = false
        }
    }

    private func renderedPreviewText(content: String, ext: String, forceFormat: Bool = false) -> String {
        guard (formatJSON || forceFormat), ext == "json", let data = content.data(using: .utf8) else {
            return content
        }
        if let jsonObj = try? JSONSerialization.jsonObject(with: data),
           let prettyData = try? JSONSerialization.data(withJSONObject: jsonObj, options: [.prettyPrinted, .sortedKeys]),
           let pretty = String(data: prettyData, encoding: .utf8) {
            return pretty
        }
        return content
    }

    private func inspectorCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(theme.hairline, lineWidth: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(
                        LinearGradient(colors: [theme.glassTopHighlight, .clear], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                    .padding(0.5)
            )
            .shadow(color: theme.cardShadow, radius: 3, y: 1)
    }
}
