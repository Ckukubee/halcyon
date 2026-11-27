import AppKit
import S3Core
import SwiftUI

struct TransferDrawerView: View {
    @EnvironmentObject private var transferManager: TransferManager
    @Environment(\.appTheme) private var theme
    @State private var isExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            // Summary Header Bar
            HStack(spacing: 12) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                            .font(theme.font(.caption, weight: .semibold))
                        Text("全局传输队列")
                            .font(theme.font(.subhead, weight: .semibold))
                    }
                    .foregroundStyle(theme.textPrimary)
                }
                .buttonStyle(.plain)

                if transferManager.isPreparingTasks {
                    ProgressView().controlSize(.mini)
                    Text("正在扫描目录...")
                        .font(theme.font(.caption))
                        .foregroundStyle(theme.textSecondary)
                }

                if transferManager.activeCount > 0 {
                    let speedText = ByteCountFormatter.string(
                        fromByteCount: Int64(transferManager.totalActiveSpeed),
                        countStyle: .file
                    )
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("\(transferManager.activeCount) 个任务进行中")
                            .font(theme.font(.caption))
                            .foregroundStyle(theme.textPrimary)
                        if transferManager.totalActiveSpeed > 0 {
                            Text("(\(speedText)/s)")
                                .font(theme.font(.caption, monospacedDigits: true))
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(transferManager.tasks.isEmpty ? theme.textMuted.opacity(0.5) : theme.statusOnline)
                            .frame(width: 6, height: 6)
                        Text(transferManager.tasks.isEmpty ? "暂无传输任务" : "全部任务已就绪")
                            .font(theme.font(.caption))
                            .foregroundStyle(theme.textSecondary)
                    }
                }

                if transferManager.completedCount > 0 {
                    Text("已完成 \(transferManager.completedCount)")
                        .font(theme.font(.caption, monospacedDigits: true))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.accentSoft, in: Capsule())
                        .foregroundStyle(theme.accent)
                }

                if transferManager.failedCount > 0 {
                    Text("失败 \(transferManager.failedCount)")
                        .font(theme.font(.caption, monospacedDigits: true))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.dangerSoft, in: Capsule())
                        .foregroundStyle(theme.danger)
                }

                Spacer()

                if !transferManager.tasks.isEmpty {
                    Button("清除已完成") {
                        transferManager.clearFinishedTasks()
                    }
                    .font(theme.font(.caption))
                    .foregroundStyle(theme.textSecondary)
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, theme.scaled(7))
            .background(theme.tabRailBg)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            }

            if isExpanded {
                ThemeHairline()
                if transferManager.tasks.isEmpty {
                    Text("拖入文件、使用工具栏上传/下载，或跨连接粘贴对象后，任务将在此独立运行（切换或关闭标签页不会中断传输）。")
                        .font(theme.font(.caption))
                        .foregroundStyle(theme.textMuted)
                        .frame(maxWidth: .infinity)
                        .frame(height: theme.scaled(96))
                        .background(theme.surfaceBg)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(transferManager.tasks) { task in
                                TransferTaskRow(task: task)
                                ThemeHairline()
                            }
                        }
                    }
                    .frame(height: theme.scaled(190))
                    .background(theme.surfaceBg)
                }
            }
        }
        .onChange(of: transferManager.activeCount) { oldCount, newCount in
            if oldCount == 0 && newCount > 0 {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded = true
                }
            }
        }
    }
}

private struct TransferTaskRow: View {
    @EnvironmentObject private var transferManager: TransferManager
    @Environment(\.appTheme) private var theme
    let task: TransferTask

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: directionIcon)
                .foregroundStyle(directionColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(task.fileName)
                        .font(theme.font(.control, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    if task.isMultipart {
                        Text("分片")
                            .font(theme.font(.micro, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(theme.accent)
                    }
                    Text("[\(task.connectionName) / \(task.bucket)]")
                        .font(theme.font(.caption))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }

                Text(task.key)
                    .font(theme.font(.monoSmall))
                    .foregroundStyle(theme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minWidth: theme.scaled(210), maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 3) {
                ProgressView(value: task.progressFraction)
                    .progressViewStyle(.linear)
                    .frame(width: theme.scaled(160))

                HStack(spacing: 6) {
                    statusLabel
                    if !task.formattedSpeed.isEmpty {
                        Text(task.formattedSpeed)
                            .font(theme.font(.caption, monospacedDigits: true))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 4) {
                switch task.status {
                case .queued, .inProgress:
                    Button {
                        transferManager.cancelTask(task.id)
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("取消任务")

                case .failed, .cancelled:
                    Button {
                        transferManager.retryTask(task.id)
                    } label: {
                        Image(systemName: "arrow.clockwise.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("重试")

                case .completed:
                    if task.direction == .download {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([task.localURL])
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help("在 Finder 中显示")
                    }
                }
            }
            .frame(width: 28)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var directionIcon: String {
        switch task.direction {
        case .upload: return "arrow.up.circle.fill"
        case .download: return "arrow.down.circle.fill"
        case .crossCopy: return "arrow.left.arrow.right.circle.fill"
        }
    }

    private var directionColor: Color {
        switch task.direction {
        case .upload: return theme.accent
        case .download: return theme.folderIcon
        case .crossCopy: return theme.textSecondary
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch task.status {
        case .queued:
            Text("排队中")
                .font(theme.font(.caption))
                .foregroundStyle(theme.textMuted)
        case .inProgress:
            let transferred = ByteCountFormatter.string(fromByteCount: task.transferredBytes, countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: task.totalBytes, countStyle: .file)
            Text("\(transferred) / \(total)")
                .font(theme.font(.caption, monospacedDigits: true))
                .foregroundStyle(theme.textSecondary)
        case .completed:
            Text("已完成")
                .font(theme.font(.caption))
                .foregroundStyle(theme.statusOnline)
        case .failed(let msg):
            Text("失败: \(msg)")
                .font(theme.font(.caption))
                .foregroundStyle(theme.danger)
                .lineLimit(1)
                .frame(maxWidth: theme.scaled(180), alignment: .trailing)
        case .cancelled:
            Text("已取消")
                .font(theme.font(.caption))
                .foregroundStyle(theme.warning)
        }
    }
}
