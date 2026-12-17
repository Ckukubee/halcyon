import AppKit
import S3Core
import SwiftUI

struct TransferDrawerView: View {
    @EnvironmentObject private var transferManager: TransferManager
    @Environment(\.appTheme) private var theme

    @State private var isExpanded = false
    @State private var speedHistory: [Double] = Array(repeating: 0, count: 28)
    @State private var isDemoMode = false
    @State private var demoTasks: [TransferTask] = []
    @State private var demoHoldTicks = 0
    @State private var demoStepCounter = 0

    private var displayedTasks: [TransferTask] {
        (isDemoMode && transferManager.tasks.isEmpty) ? demoTasks : transferManager.tasks
    }

    private var showingDemoTasks: Bool {
        isDemoMode && transferManager.tasks.isEmpty
    }

    private var effectiveActiveTasks: [TransferTask] {
        displayedTasks.filter { $0.status.isActive }
    }

    private var effectiveInProgressTasks: [TransferTask] {
        displayedTasks.filter { $0.status == .inProgress }
    }

    private var effectiveActiveCount: Int {
        effectiveActiveTasks.count
    }

    private var effectiveCompletedCount: Int {
        showingDemoTasks
            ? demoTasks.filter { $0.status == .completed }.count
            : transferManager.completedCount
    }

    private var effectiveFailedCount: Int {
        showingDemoTasks ? 0 : transferManager.failedCount
    }

    private var effectiveTotalSpeed: Double {
        effectiveInProgressTasks.reduce(0) { $0 + $1.bytesPerSecond }
    }

    private var aggregateProgress: Double {
        let relevant = effectiveActiveTasks
        guard !relevant.isEmpty else {
            return effectiveCompletedCount > 0 ? 1.0 : 0.0
        }
        let total = relevant.reduce(Int64(0)) { $0 + max(1, $1.totalBytes) }
        let transferred = relevant.reduce(Int64(0)) { $0 + min($1.transferredBytes, max(1, $1.totalBytes)) }
        guard total > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(transferred) / Double(total)))
    }

    private var dominantActiveMode: WarpTunnelMode {
        if transferManager.isPreparingTasks {
            return .scanning
        }
        let active = effectiveInProgressTasks.isEmpty ? effectiveActiveTasks : effectiveInProgressTasks
        guard let first = active.first else { return .upload }
        switch first.direction {
        case .upload: return .upload
        case .download: return .download
        case .crossCopy: return .crossCopy
        }
    }

    private var isStreamingActive: Bool {
        transferManager.isPreparingTasks || effectiveActiveCount > 0
    }

    private var telemetrySamplingActive: Bool {
        transferManager.activeCount > 0 || showingDemoTasks
    }

    var body: some View {
        let modePalette = dominantActiveMode.colors(in: theme)

        VStack(spacing: 0) {
            TopEdgeDataStreamView(isActive: isStreamingActive, mode: dominantActiveMode)

            // Telemetry Summary Header Bar
            HStack(spacing: 10) {
                Button {
                    withAnimation(AppMotion.snappy) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.up")
                            .font(theme.font(.caption, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                            .animation(AppMotion.snappy, value: isExpanded)
                        Text("全局传输队列")
                            .font(theme.font(.subhead, weight: .semibold))
                    }
                    .foregroundStyle(theme.textPrimary)
                }
                .buttonStyle(.plain)

                if transferManager.isPreparingTasks {
                    HStack(spacing: 6) {
                        OrbitalScannerLoader(size: theme.scaled(14))
                        Text("正在扫描目录...")
                            .font(theme.font(.caption, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                } else if effectiveActiveCount > 0 {
                    HStack(spacing: 8) {
                        PulsingStatusBeacon(color: modePalette.secondary, size: 6.5, isPulsing: true)

                        Text("\(effectiveActiveCount) 条隧道传输中")
                            .font(theme.font(.caption, weight: .medium))
                            .foregroundStyle(theme.textPrimary)

                        WarpTunnelProgressBar(
                            mode: dominantActiveMode,
                            state: .active(progress: aggregateProgress, bytesPerSecond: effectiveTotalSpeed),
                            height: theme.scaled(10),
                            showPercentOverlay: false
                        )
                        .frame(width: theme.scaled(96))

                        ThroughputSparklineView(
                            samples: speedHistory,
                            color: modePalette.primary,
                            secondaryColor: modePalette.secondary
                        )
                        .frame(width: theme.scaled(58), height: theme.scaled(16))

                        if effectiveTotalSpeed > 0 {
                            let speedText = ByteCountFormatter.string(
                                fromByteCount: Int64(effectiveTotalSpeed),
                                countStyle: .file
                            )
                            Text("\(speedText)/s")
                                .font(theme.font(.caption, weight: .semibold, monospacedDigits: true))
                                .foregroundStyle(modePalette.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(modePalette.primary.opacity(0.14), in: Capsule())
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        PulsingStatusBeacon(
                            color: displayedTasks.isEmpty ? theme.textMuted.opacity(0.55) : theme.statusOnline,
                            size: 6,
                            isPulsing: false
                        )
                        Text(displayedTasks.isEmpty ? "暂无传输任务" : "全部隧道已就绪")
                            .font(theme.font(.caption))
                            .foregroundStyle(theme.textSecondary)
                    }
                }

                if effectiveCompletedCount > 0 {
                    Text("已完成 \(effectiveCompletedCount)")
                        .font(theme.font(.caption, weight: .medium, monospacedDigits: true))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.statusOnline.opacity(0.14), in: Capsule())
                        .foregroundStyle(theme.statusOnline)
                }

                if effectiveFailedCount > 0 {
                    Text("失败 \(effectiveFailedCount)")
                        .font(theme.font(.caption, weight: .medium, monospacedDigits: true))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.dangerSoft, in: Capsule())
                        .foregroundStyle(theme.danger)
                }

                Spacer(minLength: 8)

                if transferManager.tasks.isEmpty {
                    Button {
                        toggleDemoMode()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isDemoMode ? "stop.circle.fill" : "sparkles")
                                .font(theme.font(.caption))
                            Text(isDemoMode ? "停止预览" : "隧道动效演示")
                                .font(theme.font(.caption, weight: .medium))
                        }
                        .foregroundStyle(isDemoMode ? theme.downlinkPrimary : theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (isDemoMode ? theme.downlinkPrimary : theme.accent).opacity(0.12),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                (isDemoMode ? theme.downlinkPrimary : theme.accent).opacity(0.32),
                                lineWidth: 1
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .help("预览上传、下载与跨集群双向光束隧道动效")
                }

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
                withAnimation(AppMotion.snappy) {
                    isExpanded.toggle()
                }
            }

            if isExpanded {
                ThemeHairline()
                if displayedTasks.isEmpty {
                    VStack(spacing: 10) {
                        Text("拖入文件、使用工具栏上传/下载，或跨连接粘贴对象后，任务将在此独立运行（切换或关闭标签页不会中断传输）。")
                            .font(theme.font(.caption))
                            .foregroundStyle(theme.textMuted)
                            .multilineTextAlignment(.center)

                        Button {
                            toggleDemoMode()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                Text("点击开启科幻隧道传输演示")
                            }
                            .font(theme.font(.caption, weight: .semibold))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(theme.accentSoft, in: Capsule())
                            .overlay(Capsule().stroke(theme.accentBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                    .frame(height: theme.scaled(104))
                    .background(theme.surfaceBg)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(displayedTasks) { task in
                                TransferTaskRow(task: task, isDemo: showingDemoTasks)
                                ThemeHairline()
                            }
                        }
                    }
                    .frame(height: theme.scaled(224))
                    .background(theme.surfaceBg)
                }
            }
        }
        .onChange(of: transferManager.activeCount) { oldCount, newCount in
            if newCount > 0 && isDemoMode {
                isDemoMode = false
                demoTasks = []
            }
            if oldCount == 0 && newCount > 0 {
                withAnimation(AppMotion.snappy) {
                    isExpanded = true
                }
            }
        }
        .onChange(of: transferManager.tasks.isEmpty) { _, isEmpty in
            if !isEmpty && isDemoMode {
                isDemoMode = false
                demoTasks = []
            }
        }
        .task(id: telemetrySamplingActive) {
            guard telemetrySamplingActive else {
                speedHistory = Array(repeating: 0, count: 28)
                return
            }
            while !Task.isCancelled {
                if showingDemoTasks {
                    stepDemoSimulation()
                }
                speedHistory.removeFirst()
                speedHistory.append(effectiveTotalSpeed)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func toggleDemoMode() {
        if isDemoMode {
            withAnimation(AppMotion.snappy) {
                isDemoMode = false
                demoTasks = []
            }
        } else {
            resetDemoTasks()
            speedHistory = Array(repeating: 0, count: 28)
            withAnimation(AppMotion.snappy) {
                isDemoMode = true
                isExpanded = true
            }
        }
    }

    private func resetDemoTasks() {
        demoHoldTicks = 0
        demoStepCounter = 0
        let dummyConnId = UUID()
        demoTasks = [
            TransferTask(
                direction: .upload,
                connectionId: dummyConnId,
                connectionName: "US-East-Cluster",
                bucket: "ai-models-prod",
                key: "checkpoints/v4/model-weights-fp16.safetensors",
                parentPrefix: "checkpoints/v4/",
                localURL: URL(fileURLWithPath: "/tmp/model-weights-fp16.safetensors"),
                isMultipart: true,
                totalBytes: 256 * 1024 * 1024,
                transferredBytes: 42 * 1024 * 1024,
                bytesPerSecond: 48_500_000,
                status: .inProgress
            ),
            TransferTask(
                direction: .download,
                connectionId: dummyConnId,
                connectionName: "Singapore-Obs",
                bucket: "telemetry-lake",
                key: "parquet/2026-12/prod-analytics-2026.parquet",
                parentPrefix: "parquet/2026-12/",
                localURL: URL(fileURLWithPath: "/tmp/prod-analytics-2026.parquet"),
                isMultipart: false,
                totalBytes: 180 * 1024 * 1024,
                transferredBytes: 76 * 1024 * 1024,
                bytesPerSecond: 62_400_000,
                status: .inProgress
            ),
            TransferTask(
                direction: .crossCopy,
                connectionId: dummyConnId,
                connectionName: "EU-Central-Mirror",
                bucket: "releases",
                key: "artifacts/v1.0.2/release-archive-v2.tar.zst",
                parentPrefix: "artifacts/v1.0.2/",
                localURL: URL(fileURLWithPath: "/tmp/release-archive-v2.tar.zst"),
                isMultipart: true,
                totalBytes: 120 * 1024 * 1024,
                transferredBytes: 74 * 1024 * 1024,
                bytesPerSecond: 31_200_000,
                status: .inProgress
            )
        ]
    }

    private func stepDemoSimulation() {
        guard !demoTasks.isEmpty else { return }
        demoStepCounter += 1

        if demoTasks.allSatisfy({ $0.status == .completed }) {
            demoHoldTicks += 1
            if demoHoldTicks >= 8 {
                resetDemoTasks()
            }
            return
        }

        for idx in demoTasks.indices {
            guard demoTasks[idx].status == .inProgress else { continue }
            let phase = Double(demoStepCounter) * 0.42 + Double(idx) * 1.6
            let baseSpeed: Double = idx == 1 ? 58_000_000 : (idx == 0 ? 46_000_000 : 29_000_000)
            let waveSpeed = baseSpeed + sin(phase) * (baseSpeed * 0.24)
            let stepBytes = Int64(waveSpeed * 0.20)
            let nextBytes = demoTasks[idx].transferredBytes + stepBytes

            if nextBytes >= demoTasks[idx].totalBytes {
                demoTasks[idx].transferredBytes = demoTasks[idx].totalBytes
                demoTasks[idx].bytesPerSecond = 0
                demoTasks[idx].status = .completed
            } else {
                demoTasks[idx].transferredBytes = nextBytes
                demoTasks[idx].bytesPerSecond = waveSpeed
            }
        }
    }
}

private struct TransferTaskRow: View {
    @EnvironmentObject private var transferManager: TransferManager
    @Environment(\.appTheme) private var theme
    @State private var isHovered = false

    let task: TransferTask
    var isDemo: Bool = false

    private var warpMode: WarpTunnelMode {
        switch task.direction {
        case .upload: return .upload
        case .download: return .download
        case .crossCopy: return .crossCopy
        }
    }

    private var warpState: WarpTunnelVisualState {
        switch task.status {
        case .queued:
            return .queued
        case .inProgress:
            return .active(progress: task.progressFraction, bytesPerSecond: task.bytesPerSecond)
        case .completed:
            return .completed
        case .failed:
            return .failed
        case .cancelled:
            return .cancelled
        }
    }

    private var directionTitle: String {
        switch task.direction {
        case .upload: return "上行"
        case .download: return "下行"
        case .crossCopy: return "中继"
        }
    }

    var body: some View {
        let palette = warpMode.colors(in: theme)
        let isInProgress = (task.status == .inProgress)

        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.primary.opacity(isInProgress ? 0.18 : 0.10))
                    .frame(width: theme.scaled(30), height: theme.scaled(30))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(palette.secondary.opacity(isInProgress ? 0.45 : 0.18), lineWidth: 1)
                    )
                    .shadow(color: isInProgress ? palette.primary.opacity(0.35) : .clear, radius: 5)

                Image(systemName: directionIcon)
                    .font(theme.font(.subhead, weight: .semibold))
                    .foregroundStyle(isInProgress ? palette.secondary : palette.primary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(task.fileName)
                        .font(theme.font(.control, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)

                    Text(directionTitle)
                        .font(theme.font(.micro, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(palette.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(palette.secondary)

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
            .frame(minWidth: theme.scaled(160), maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                WarpTunnelProgressBar(
                    mode: warpMode,
                    state: warpState,
                    height: theme.scaled(18),
                    showPercentOverlay: true
                )
                .frame(width: theme.scaled(214))

                HStack(spacing: 6) {
                    statusLabel
                    if !task.formattedSpeed.isEmpty {
                        Text(task.formattedSpeed)
                            .font(theme.font(.caption, weight: .semibold, monospacedDigits: true))
                            .foregroundStyle(palette.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(palette.primary.opacity(0.13), in: Capsule())
                    }
                }
            }

            HStack(spacing: 4) {
                if isDemo {
                    Text("DEMO")
                        .font(.system(size: theme.scaled(9), weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.textMuted)
                } else {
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
            }
            .frame(width: theme.scaled(32))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isHovered ? theme.rowHoverBg : Color.clear)
        .overlay(alignment: .leading) {
            if isInProgress {
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [palette.primary, palette.secondary],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 2.5)
                    .shadow(color: palette.secondary.opacity(0.7), radius: 3)
            }
        }
        .onHover { hovering in
            withAnimation(AppMotion.hover) {
                isHovered = hovering
            }
        }
    }

    private var directionIcon: String {
        switch task.direction {
        case .upload: return "arrow.up.circle.fill"
        case .download: return "arrow.down.circle.fill"
        case .crossCopy: return "arrow.left.arrow.right.circle.fill"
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
            Text("传输完成")
                .font(theme.font(.caption, weight: .medium))
                .foregroundStyle(theme.statusOnline)
        case .failed(let msg):
            Text("失败: \(msg)")
                .font(theme.font(.caption))
                .foregroundStyle(theme.danger)
                .lineLimit(1)
                .frame(maxWidth: theme.scaled(160), alignment: .trailing)
        case .cancelled:
            Text("已取消")
                .font(theme.font(.caption))
                .foregroundStyle(theme.warning)
        }
    }
}
