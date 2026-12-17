import SwiftUI

enum WarpTunnelMode: Sendable, Equatable {
    case upload
    case download
    case crossCopy
    case scanning

    func colors(in theme: AppThemePalette) -> (primary: Color, secondary: Color, core: Color) {
        switch self {
        case .upload:
            return (theme.uplinkPrimary, theme.uplinkSecondary, Color(hex: 0xE0F2FE))
        case .download:
            return (theme.downlinkPrimary, theme.downlinkSecondary, Color(hex: 0xCCFBF1))
        case .crossCopy:
            return (theme.relayPrimary, theme.relaySecondary, Color(hex: 0xE0E7FF))
        case .scanning:
            return (theme.accent, theme.downlinkPrimary, Color(hex: 0xE0F2FE))
        }
    }

    var flowDirection: CGFloat {
        switch self {
        case .upload, .crossCopy, .scanning:
            return 1.0
        case .download:
            return -1.0
        }
    }
}

enum WarpTunnelVisualState: Equatable {
    case queued
    case active(progress: Double, bytesPerSecond: Double)
    case completed
    case failed
    case cancelled

    var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }

    var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    var isQueued: Bool {
        if case .queued = self { return true }
        return false
    }
}

/// High-contrast photonic warp tunnel progress bar rendered with SwiftUI Canvas.
/// Pauses its TimelineView automatically when idle, completed, or Reduce Motion is enabled.
struct WarpTunnelProgressBar: View {
    let mode: WarpTunnelMode
    let state: WarpTunnelVisualState
    var height: CGFloat = 18
    var showPercentOverlay: Bool = true

    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completionFlashStart: Date? = nil
    @State private var flashClearTask: Task<Void, Never>? = nil

    private var shouldAnimate: Bool {
        guard !reduceMotion else { return false }
        if mode == .scanning && state.isActive { return true }
        if state.isActive || state.isQueued { return true }
        return completionFlashStart != nil
    }

    var body: some View {
        let palette = mode.colors(in: theme)

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldAnimate)) { timeline in
            let now = timeline.date
            let t = shouldAnimate ? now.timeIntervalSinceReferenceDate : 0.0

            ZStack {
                Canvas { ctx, size in
                    drawTunnel(in: &ctx, size: size, time: t, now: now, palette: palette)
                }

                if showPercentOverlay && height >= 14 {
                    overlayLabel(palette: palette)
                }
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(rimColor(palette: palette), lineWidth: 1)
        )
        .shadow(
            color: outerGlowColor(palette: palette),
            radius: state.isActive ? 5 : (completionFlashStart != nil ? 4 : 0),
            y: 0
        )
        .onChange(of: state.isCompleted) { wasCompleted, nowCompleted in
            if !wasCompleted && nowCompleted && !reduceMotion {
                triggerCompletionFlash()
            } else if !nowCompleted {
                flashClearTask?.cancel()
                completionFlashStart = nil
            }
        }
        .onDisappear {
            flashClearTask?.cancel()
        }
    }

    private func triggerCompletionFlash() {
        flashClearTask?.cancel()
        completionFlashStart = Date()
        flashClearTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(720))
            if !Task.isCancelled {
                completionFlashStart = nil
            }
        }
    }

    private func rimColor(palette: (primary: Color, secondary: Color, core: Color)) -> Color {
        switch state {
        case .active:
            return palette.secondary.opacity(0.68)
        case .completed:
            return theme.statusOnline.opacity(0.65)
        case .failed:
            return theme.danger.opacity(0.65)
        case .cancelled:
            return theme.warning.opacity(0.45)
        case .queued:
            return theme.tunnelTrackBorder
        }
    }

    private func outerGlowColor(palette: (primary: Color, secondary: Color, core: Color)) -> Color {
        switch state {
        case .active:
            return mode == .download ? theme.glowCyan : theme.glowPrimary
        case .completed where completionFlashStart != nil:
            return theme.glowSuccess
        default:
            return .clear
        }
    }

    @ViewBuilder
    private func overlayLabel(palette: (primary: Color, secondary: Color, core: Color)) -> some View {
        let labelText: String = {
            if mode == .scanning {
                return "SCAN"
            }
            switch state {
            case .queued:
                return "WAIT"
            case .active(let progress, _):
                let pct = Int((max(0, min(1, progress)) * 100).rounded())
                return "\(pct)%"
            case .completed:
                return "DONE"
            case .failed:
                return "ERR"
            case .cancelled:
                return "STOP"
            }
        }()

        HStack {
            Spacer()
            Text(labelText)
                .font(.system(size: max(9, height * 0.54), weight: .bold, design: .monospaced).monospacedDigit())
                .foregroundStyle(.white.opacity(state.isQueued ? 0.65 : 0.96))
                .shadow(color: Color.black.opacity(0.65), radius: 2, x: 0, y: 1)
                .padding(.horizontal, max(6, height * 0.45))
        }
    }

    private func drawTunnel(
        in ctx: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval,
        now: Date,
        palette: (primary: Color, secondary: Color, core: Color)
    ) {
        let rect = CGRect(origin: .zero, size: size)
        let chamberShape = Capsule()

        // 1. Deep optical chamber background + perspective fiber rails
        ctx.fill(
            chamberShape.path(in: rect),
            with: .linearGradient(
                Gradient(colors: [
                    theme.tunnelTrackBg.opacity(0.96),
                    Color(hex: 0x050811),
                    theme.tunnelTrackBg.opacity(0.98)
                ]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )

        for laneFrac in [0.28, 0.50, 0.72] as [CGFloat] {
            var lanePath = Path()
            let y = size.height * laneFrac
            lanePath.move(to: CGPoint(x: 0, y: y))
            lanePath.addLine(to: CGPoint(x: size.width, y: y))
            ctx.stroke(
                lanePath,
                with: .color(Color.white.opacity(laneFrac == 0.50 ? 0.11 : 0.06)),
                lineWidth: 0.75
            )
        }

        // Precision 10%-interval gauge ticks along top & bottom inner edges
        let tickHeight = max(2.0, size.height * 0.15)
        for step in 1..<10 {
            let x = size.width * CGFloat(step) / 10.0
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: 1))
            tick.addLine(to: CGPoint(x: x, y: 1 + tickHeight))
            tick.move(to: CGPoint(x: x, y: size.height - 1))
            tick.addLine(to: CGPoint(x: x, y: size.height - 1 - tickHeight))
            ctx.stroke(tick, with: .color(theme.tunnelRailTick), lineWidth: 0.8)
        }

        switch state {
        case .queued:
            drawQueuedRadarSweep(in: &ctx, size: size, time: time, palette: palette)

        case .active(let progress, let bytesPerSecond):
            if mode == .scanning {
                drawScanningPulse(in: &ctx, size: size, time: time, palette: palette)
            } else {
                drawActiveWarpTunnel(
                    in: &ctx,
                    size: size,
                    progress: progress,
                    bytesPerSecond: bytesPerSecond,
                    time: time,
                    palette: palette
                )
            }

        case .completed:
            drawCompletedTunnel(in: &ctx, size: size, now: now)

        case .failed:
            drawFailedTunnel(in: &ctx, size: size)

        case .cancelled:
            let cancelRect = CGRect(x: 0, y: 0, width: max(size.height, size.width * 0.35), height: size.height)
            ctx.fill(
                Capsule().path(in: cancelRect),
                with: .linearGradient(
                    Gradient(colors: [theme.warning.opacity(0.42), theme.warning.opacity(0.68)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: cancelRect.maxX, y: 0)
                )
            )
        }
    }

    private func drawQueuedRadarSweep(
        in ctx: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval,
        palette: (primary: Color, secondary: Color, core: Color)
    ) {
        let cycle = reduceMotion ? 0.35 : (time * 0.45).truncatingRemainder(dividingBy: 1.0)
        let beamW = max(size.height * 2.0, size.width * 0.30)
        let centerX = -beamW * 0.5 + (size.width + beamW) * CGFloat(cycle)
        let sweepRect = CGRect(x: centerX - beamW * 0.5, y: 0, width: beamW, height: size.height)
        ctx.fill(
            Path(sweepRect),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: palette.primary.opacity(0.28), location: 0.5),
                    .init(color: .clear, location: 1.0)
                ]),
                startPoint: CGPoint(x: sweepRect.minX, y: 0),
                endPoint: CGPoint(x: sweepRect.maxX, y: 0)
            )
        )
    }

    private func drawScanningPulse(
        in ctx: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval,
        palette: (primary: Color, secondary: Color, core: Color)
    ) {
        let beamW = max(size.height * 2.5, size.width * 0.42)
        let cycle = reduceMotion ? 0.5 : (time * 0.72).truncatingRemainder(dividingBy: 1.0)
        let startX = -beamW + (size.width + beamW) * CGFloat(cycle)
        let beamRect = CGRect(x: startX, y: 0, width: beamW, height: size.height)

        ctx.drawLayer { layer in
            layer.clip(to: Path(beamRect))
            layer.fill(
                Path(beamRect),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: palette.primary.opacity(0.65), location: 0.45),
                        .init(color: palette.secondary.opacity(0.95), location: 0.85),
                        .init(color: palette.core, location: 0.97),
                        .init(color: .clear, location: 1.0)
                    ]),
                    startPoint: CGPoint(x: beamRect.minX, y: 0),
                    endPoint: CGPoint(x: beamRect.maxX, y: 0)
                )
            )
            drawWarpRings(
                in: &layer,
                bounds: beamRect,
                direction: 1.0,
                phase: CGFloat(time * 52.0),
                color: palette.core.opacity(0.55)
            )
        }
    }

    private func drawActiveWarpTunnel(
        in ctx: inout GraphicsContext,
        size: CGSize,
        progress: Double,
        bytesPerSecond: Double,
        time: TimeInterval,
        palette: (primary: Color, secondary: Color, core: Color)
    ) {
        let clampedProgress = max(0.025, min(1.0, progress))
        let fillWidth = max(size.height * 0.75, size.width * CGFloat(clampedProgress))
        let fillRect = CGRect(x: 0, y: 0, width: fillWidth, height: size.height)
        let fillPath = RoundedRectangle(cornerRadius: size.height * 0.5, style: .continuous).path(in: fillRect)

        // Logarithmic velocity boost keeps animations responsive without strobing at gigabit speeds
        let velocityBoost = 1.0 + min(2.2, log10(max(1.0, bytesPerSecond / 12_000.0)) * 0.68)
        let dir = mode.flowDirection
        let ringPhase = reduceMotion ? 0 : CGFloat(time * 44.0 * velocityBoost) * dir

        ctx.drawLayer { layer in
            layer.clip(to: fillPath)

            // Horizontal energy gradient
            let leftColor = dir >= 0 ? palette.primary : palette.secondary
            let rightColor = dir >= 0 ? palette.secondary : palette.primary
            layer.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [leftColor.opacity(0.88), rightColor]),
                    startPoint: CGPoint(x: 0, y: size.height * 0.5),
                    endPoint: CGPoint(x: fillWidth, y: size.height * 0.5)
                )
            )

            // Cylindrical core bloom along center fiber axis
            layer.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color.black.opacity(0.18), location: 0.0),
                        .init(color: palette.core.opacity(0.26), location: 0.5),
                        .init(color: Color.black.opacity(0.22), location: 1.0)
                    ]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )

            // Curved tunnel perspective arches
            drawWarpRings(
                in: &layer,
                bounds: fillRect,
                direction: dir,
                phase: ringPhase,
                color: palette.core.opacity(0.45)
            )

            // Cross-copy draws an opposing counter-wave for bidirectional relay visual
            if mode == .crossCopy {
                drawWarpRings(
                    in: &layer,
                    bounds: fillRect,
                    direction: -1.0,
                    phase: -ringPhase * 0.72,
                    color: palette.secondary.opacity(0.48)
                )
            }

            // Multi-lane high-speed photon data packets
            if !reduceMotion {
                drawPhotonPackets(
                    in: &layer,
                    bounds: fillRect,
                    direction: dir,
                    time: time,
                    velocityBoost: velocityBoost,
                    coreColor: palette.core,
                    secondaryColor: palette.secondary
                )
            }

            // Upper glass-tube specular highlight
            let glintH = max(1.5, size.height * 0.16)
            let glintRect = CGRect(x: 3, y: max(1.5, size.height * 0.12), width: max(0, fillWidth - 6), height: glintH)
            layer.fill(
                Capsule().path(in: glintRect),
                with: .color(Color.white.opacity(0.24))
            )
        }

        // Wavefront plasma flare at progress edge
        let flareX = min(size.width - 1, fillWidth)
        let flareCenter = CGPoint(x: flareX, y: size.height * 0.5)
        let flareRadius = size.height * 0.95
        ctx.fill(
            Path(ellipseIn: CGRect(
                x: flareCenter.x - flareRadius,
                y: flareCenter.y - flareRadius,
                width: flareRadius * 2,
                height: flareRadius * 2
            )),
            with: .radialGradient(
                Gradient(colors: [
                    palette.core.opacity(0.95),
                    palette.secondary.opacity(0.55),
                    .clear
                ]),
                center: flareCenter,
                startRadius: 0,
                endRadius: flareRadius
            )
        )

        var slit = Path()
        slit.move(to: CGPoint(x: flareX - 0.5, y: 1.5))
        slit.addLine(to: CGPoint(x: flareX - 0.5, y: size.height - 1.5))
        ctx.stroke(slit, with: .color(.white.opacity(0.92)), lineWidth: 1.8)

        if !reduceMotion && size.height >= 12 {
            for sparkIdx in 0..<3 {
                let seed = Double(sparkIdx) * 2.13
                let cycle = (time * (1.8 + Double(sparkIdx) * 0.45) + seed).truncatingRemainder(dividingBy: 1.0)
                let driftX = flareX + CGFloat(cycle) * size.height * 0.85 * dir
                let driftY = size.height * (0.28 + 0.44 * CGFloat((sin(seed * 3.7 + time * 4.0) + 1.0) * 0.5))
                let sparkR = max(0.8, size.height * 0.08 * (1.0 - CGFloat(cycle)))
                ctx.fill(
                    Path(ellipseIn: CGRect(x: driftX - sparkR, y: driftY - sparkR, width: sparkR * 2, height: sparkR * 2)),
                    with: .color(palette.core.opacity(0.85 * (1.0 - cycle)))
                )
            }
        }
    }

    private func drawWarpRings(
        in ctx: inout GraphicsContext,
        bounds: CGRect,
        direction: CGFloat,
        phase: CGFloat,
        color: Color
    ) {
        let spacing = max(13.0, bounds.height * 1.1)
        let bow = max(3.5, bounds.height * 0.34) * direction
        let wrappedPhase = phase.truncatingRemainder(dividingBy: spacing)
        var x = bounds.minX - spacing * 2 + wrappedPhase
        let endX = bounds.maxX + spacing * 2

        while x <= endX {
            var arc = Path()
            arc.move(to: CGPoint(x: x - bow * 0.25, y: bounds.minY - 1))
            arc.addQuadCurve(
                to: CGPoint(x: x - bow * 0.25, y: bounds.maxY + 1),
                control: CGPoint(x: x + bow, y: bounds.midY)
            )
            ctx.stroke(
                arc,
                with: .color(color),
                style: StrokeStyle(lineWidth: max(1.1, bounds.height * 0.08), lineCap: .round)
            )
            x += spacing
        }
    }

    private func drawPhotonPackets(
        in ctx: inout GraphicsContext,
        bounds: CGRect,
        direction: CGFloat,
        time: TimeInterval,
        velocityBoost: Double,
        coreColor: Color,
        secondaryColor: Color
    ) {
        let lanes: [CGFloat] = bounds.height >= 14 ? [0.26, 0.50, 0.74] : [0.35, 0.65]
        let span = bounds.width + 44

        for (laneIdx, laneFrac) in lanes.enumerated() {
            let y = bounds.minY + bounds.height * laneFrac
            let packetCount = 4
            for i in 0..<packetCount {
                let speed = (0.72 + Double(laneIdx) * 0.16 + Double(i % 2) * 0.14) * velocityBoost
                let offset = Double(laneIdx) * 0.31 + Double(i) * 0.24
                let raw = (time * speed + offset).truncatingRemainder(dividingBy: 1.0)
                let norm = direction >= 0 ? raw : (1.0 - raw)
                let headX = bounds.minX - 22 + span * CGFloat(norm)
                let streakLen = max(12.0, bounds.height * (0.95 + CGFloat(i % 2) * 0.45))
                let tailX = headX - streakLen * direction

                var streak = Path()
                streak.move(to: CGPoint(x: tailX, y: y))
                streak.addLine(to: CGPoint(x: headX, y: y))

                ctx.stroke(
                    streak,
                    with: .linearGradient(
                        Gradient(colors: [
                            secondaryColor.opacity(0.0),
                            coreColor.opacity(0.95)
                        ]),
                        startPoint: CGPoint(x: tailX, y: y),
                        endPoint: CGPoint(x: headX, y: y)
                    ),
                    style: StrokeStyle(lineWidth: max(1.4, bounds.height * 0.10), lineCap: .round)
                )
            }
        }
    }

    private func drawCompletedTunnel(in ctx: inout GraphicsContext, size: CGSize, now: Date) {
        let fullRect = CGRect(origin: .zero, size: size)
        let fullPath = Capsule().path(in: fullRect)
        ctx.fill(
            fullPath,
            with: .linearGradient(
                Gradient(colors: [theme.statusOnline, Color(hex: 0x2DD4BF)]),
                startPoint: .zero,
                endPoint: CGPoint(x: size.width, y: 0)
            )
        )

        let glintRect = CGRect(x: 4, y: max(1.5, size.height * 0.14), width: max(0, size.width - 8), height: max(1.5, size.height * 0.16))
        ctx.fill(Capsule().path(in: glintRect), with: .color(Color.white.opacity(0.28)))

        if let flashStart = completionFlashStart {
            let elapsed = now.timeIntervalSince(flashStart)
            let progress = max(0, min(1, elapsed / 0.65))
            let bandW = max(24, size.width * 0.28)
            let x = -bandW + (size.width + bandW * 2) * CGFloat(progress)
            let sheenRect = CGRect(x: x, y: 0, width: bandW, height: size.height)
            ctx.fill(
                Path(sheenRect),
                with: .linearGradient(
                    Gradient(colors: [.clear, .white.opacity(0.85), .clear]),
                    startPoint: CGPoint(x: sheenRect.minX, y: 0),
                    endPoint: CGPoint(x: sheenRect.maxX, y: size.height)
                )
            )
        }
    }

    private func drawFailedTunnel(in ctx: inout GraphicsContext, size: CGSize) {
        let fullRect = CGRect(origin: .zero, size: size)
        let fullPath = Capsule().path(in: fullRect)
        ctx.drawLayer { layer in
            layer.clip(to: fullPath)
            layer.fill(
                fullPath,
                with: .linearGradient(
                    Gradient(colors: [theme.danger.opacity(0.75), theme.danger]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: 0)
                )
            )
            let step: CGFloat = max(10, size.height * 0.7)
            var x: CGFloat = -size.height
            while x < size.width + size.height {
                var stripe = Path()
                stripe.move(to: CGPoint(x: x, y: size.height))
                stripe.addLine(to: CGPoint(x: x + size.height * 0.6, y: 0))
                layer.stroke(stripe, with: .color(Color.black.opacity(0.22)), lineWidth: 2)
                x += step
            }
        }
    }
}

/// Top edge high-speed optical data beam across the global transfer drawer.
struct TopEdgeDataStreamView: View {
    let isActive: Bool
    let mode: WarpTunnelMode

    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = mode.colors(in: theme)

        if isActive && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    let fullRect = CGRect(origin: .zero, size: size)
                    ctx.fill(Path(fullRect), with: .color(palette.primary.opacity(0.28)))

                    let dir = mode.flowDirection
                    for idx in 0..<3 {
                        let speed = 0.36 + Double(idx) * 0.14
                        let raw = (t * speed + Double(idx) * 0.33).truncatingRemainder(dividingBy: 1.0)
                        let norm = dir >= 0 ? raw : (1.0 - raw)
                        let cometW = max(90, size.width * 0.20)
                        let centerX = -cometW * 0.5 + (size.width + cometW) * CGFloat(norm)
                        let cometRect = CGRect(x: centerX - cometW * 0.5, y: 0, width: cometW, height: size.height)
                        let stops: [Gradient.Stop] = dir >= 0
                            ? [
                                .init(color: .clear, location: 0.0),
                                .init(color: palette.secondary.opacity(0.85), location: 0.65),
                                .init(color: palette.core, location: 0.94),
                                .init(color: .clear, location: 1.0)
                            ]
                            : [
                                .init(color: .clear, location: 0.0),
                                .init(color: palette.core, location: 0.06),
                                .init(color: palette.secondary.opacity(0.85), location: 0.35),
                                .init(color: .clear, location: 1.0)
                            ]
                        ctx.fill(
                            Path(cometRect),
                            with: .linearGradient(
                                Gradient(stops: stops),
                                startPoint: CGPoint(x: cometRect.minX, y: 0),
                                endPoint: CGPoint(x: cometRect.maxX, y: 0)
                            )
                        )
                    }
                }
            }
            .frame(height: 2.5)
        } else {
            Rectangle()
                .fill(isActive ? palette.secondary.opacity(0.7) : theme.hairline)
                .frame(height: isActive ? 2 : 1)
        }
    }
}

/// Real-time telemetry sparkline showing rolling aggregate transfer throughput.
struct ThroughputSparklineView: View {
    let samples: [Double]
    let color: Color
    let secondaryColor: Color

    @Environment(\.appTheme) private var theme

    var body: some View {
        Canvas { ctx, size in
            let maxSample = max(1.0, samples.max() ?? 1.0)
            let hasSignal = samples.contains(where: { $0 > 0 })
            let count = max(2, samples.count)
            let stepX = size.width / CGFloat(count - 1)
            let midY = size.height * 0.85

            if !hasSignal {
                var base = Path()
                base.move(to: CGPoint(x: 0, y: midY))
                base.addLine(to: CGPoint(x: size.width, y: midY))
                ctx.stroke(base, with: .color(theme.textMuted.opacity(0.3)), lineWidth: 1)
                return
            }

            var linePath = Path()
            var fillPath = Path()
            var points: [CGPoint] = []
            for (idx, val) in samples.enumerated() {
                let x = CGFloat(idx) * stepX
                let norm = max(0.0, min(1.0, val / maxSample))
                let y = size.height - 2 - CGFloat(norm) * max(2, size.height - 5)
                points.append(CGPoint(x: x, y: y))
            }

            guard let first = points.first, let last = points.last else { return }
            linePath.move(to: first)
            fillPath.move(to: CGPoint(x: first.x, y: size.height))
            fillPath.addLine(to: first)

            for i in 1..<points.count {
                let prev = points[i - 1]
                let curr = points[i]
                let ctrlX = (prev.x + curr.x) * 0.5
                linePath.addCurve(to: curr, control1: CGPoint(x: ctrlX, y: prev.y), control2: CGPoint(x: ctrlX, y: curr.y))
                fillPath.addCurve(to: curr, control1: CGPoint(x: ctrlX, y: prev.y), control2: CGPoint(x: ctrlX, y: curr.y))
            }

            fillPath.addLine(to: CGPoint(x: last.x, y: size.height))
            fillPath.closeSubpath()

            ctx.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [secondaryColor.opacity(0.35), color.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            ctx.stroke(
                linePath,
                with: .linearGradient(
                    Gradient(colors: [color, secondaryColor]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: 0)
                ),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )

            // Luminous head dot on latest reading
            let r: CGFloat = 2.2
            ctx.fill(
                Path(ellipseIn: CGRect(x: last.x - r, y: last.y - r, width: r * 2, height: r * 2)),
                with: .color(secondaryColor)
            )
        }
    }
}

/// Radar-style pulsing indicator dot with concentric expanding ring.
struct PulsingStatusBeacon: View {
    let color: Color
    var size: CGFloat = 7
    var isPulsing: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            if isPulsing && !reduceMotion {
                Circle()
                    .stroke(color.opacity(pulse ? 0.0 : 0.72), lineWidth: 1.5)
                    .frame(width: size, height: size)
                    .scaleEffect(pulse ? 2.4 : 1.0)
                    .animation(.easeOut(duration: 1.45).repeatForever(autoreverses: false), value: pulse)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .shadow(color: isPulsing ? color.opacity(0.65) : .clear, radius: 3)
        }
        .frame(width: size * 2.4, height: size * 2.4)
        .onAppear {
            if isPulsing && !reduceMotion {
                pulse = true
            }
        }
        .onChange(of: isPulsing) { _, nowPulsing in
            pulse = nowPulsing && !reduceMotion
        }
    }
}

/// Zero-height-shift 2pt sweeping laser loading beam overlaid along headers.
struct LaserScanLoadingBar: View {
    let isActive: Bool

    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isActive {
                if reduceMotion {
                    Rectangle()
                        .fill(theme.accent)
                        .frame(height: 2)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        Canvas { ctx, size in
                            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.accent.opacity(0.18)))
                            let cycle = (t * 0.95).truncatingRemainder(dividingBy: 1.0)
                            let beamW = max(72, size.width * 0.32)
                            let startX = -beamW + (size.width + beamW) * CGFloat(cycle)
                            let beamRect = CGRect(x: startX, y: 0, width: beamW, height: size.height)
                            ctx.fill(
                                Path(beamRect),
                                with: .linearGradient(
                                    Gradient(stops: [
                                        .init(color: .clear, location: 0.0),
                                        .init(color: theme.uplinkPrimary.opacity(0.7), location: 0.5),
                                        .init(color: theme.downlinkPrimary, location: 0.88),
                                        .init(color: .white, location: 0.97),
                                        .init(color: .clear, location: 1.0)
                                    ]),
                                    startPoint: CGPoint(x: beamRect.minX, y: 0),
                                    endPoint: CGPoint(x: beamRect.maxX, y: 0)
                                )
                            )
                        }
                    }
                    .frame(height: 2)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Dual counter-rotating orbital ring spinner replacing stock system ProgressView.
struct OrbitalScannerLoader: View {
    var size: CGFloat = 36

    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, canvasSize in
                let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                let minDim = min(canvasSize.width, canvasSize.height)
                let outerR = minDim * 0.43
                let innerR = minDim * 0.28
                let strokeW = max(1.4, minDim * 0.068)

                // Subtle static guide ring
                ctx.stroke(
                    Path(ellipseIn: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)),
                    with: .color(theme.accent.opacity(0.16)),
                    lineWidth: max(0.8, strokeW * 0.55)
                )

                // Outer rotating arc
                let outerStart = Angle.radians(t * 3.1)
                let outerEnd = Angle.radians(t * 3.1 + Double.pi * 1.15)
                var outerArc = Path()
                outerArc.addArc(center: center, radius: outerR, startAngle: outerStart, endAngle: outerEnd, clockwise: false)
                ctx.stroke(
                    outerArc,
                    with: .linearGradient(
                        Gradient(colors: [theme.uplinkPrimary.opacity(0.15), theme.downlinkPrimary]),
                        startPoint: CGPoint(x: center.x - outerR, y: center.y - outerR),
                        endPoint: CGPoint(x: center.x + outerR, y: center.y + outerR)
                    ),
                    style: StrokeStyle(lineWidth: strokeW, lineCap: .round)
                )

                // Inner counter-rotating arc
                let innerStart = Angle.radians(-t * 4.2)
                let innerEnd = Angle.radians(-t * 4.2 + Double.pi * 0.9)
                var innerArc = Path()
                innerArc.addArc(center: center, radius: innerR, startAngle: innerStart, endAngle: innerEnd, clockwise: false)
                ctx.stroke(
                    innerArc,
                    with: .color(theme.accent),
                    style: StrokeStyle(lineWidth: max(1.1, strokeW * 0.8), lineCap: .round)
                )

                // Pulsing center telemetry node
                let pulse = 0.72 + 0.28 * sin(t * 4.5)
                let coreR = max(1.5, minDim * 0.08 * CGFloat(pulse))
                ctx.fill(
                    Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
                    with: .color(theme.downlinkSecondary.opacity(pulse))
                )
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

/// Subtle orbital telemetry backdrop grid and drifting satellite nodes for the empty workspace.
struct OrbitalBackdropView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.44)
                let spacing: CGFloat = 34
                let maxDist = hypot(size.width * 0.55, size.height * 0.55)

                // Radial-faded telemetry dot matrix
                let cols = Int(size.width / spacing) + 2
                let rows = Int(size.height / spacing) + 2
                for r in 0...rows {
                    for c in 0...cols {
                        let pt = CGPoint(x: CGFloat(c) * spacing, y: CGFloat(r) * spacing)
                        let dist = hypot(pt.x - center.x, pt.y - center.y)
                        let falloff = max(0.0, 1.0 - dist / max(1.0, maxDist * 0.85))
                        if falloff > 0.02 {
                            ctx.fill(
                                Path(ellipseIn: CGRect(x: pt.x - 0.9, y: pt.y - 0.9, width: 1.8, height: 1.8)),
                                with: .color(theme.gridOverlay.opacity(Double(falloff) * 2.2))
                            )
                        }
                    }
                }

                // Ambient radial cockpit glow behind logo
                let glowR = min(size.width, size.height) * 0.42
                ctx.fill(
                    Path(ellipseIn: CGRect(x: center.x - glowR, y: center.y - glowR, width: glowR * 2, height: glowR * 2)),
                    with: .radialGradient(
                        Gradient(colors: [
                            theme.accent.opacity(theme.isDark ? 0.14 : 0.08),
                            theme.downlinkPrimary.opacity(theme.isDark ? 0.06 : 0.03),
                            .clear
                        ]),
                        center: center,
                        startRadius: 0,
                        endRadius: glowR
                    )
                )

                // Concentric orbital telemetry tracks
                let radii: [CGFloat] = [110, 185, 270]
                for (idx, r) in radii.enumerated() {
                    let ringRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                    ctx.stroke(
                        Path(ellipseIn: ringRect),
                        with: .color(theme.accent.opacity(theme.isDark ? 0.13 - Double(idx) * 0.03 : 0.10 - Double(idx) * 0.02)),
                        style: StrokeStyle(lineWidth: 1, dash: idx == 1 ? [4, 7] : [])
                    )

                    let speed = (idx % 2 == 0 ? 1.0 : -0.65) * (0.22 - Double(idx) * 0.04)
                    let angle = t * speed + Double(idx) * 2.1
                    let satX = center.x + cos(angle) * r
                    let satY = center.y + sin(angle) * r
                    let satR: CGFloat = idx == 0 ? 3.0 : 2.2
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: satX - satR, y: satY - satR, width: satR * 2, height: satR * 2)),
                        with: .color(idx == 1 ? theme.downlinkPrimary.opacity(0.75) : theme.uplinkSecondary.opacity(0.75))
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Converging optical warp portal overlay shown while dragging Finder files over the browser.
struct WarpDropPortalOverlay: View {
    let bucket: String
    let prefix: String

    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(theme.accent.opacity(theme.isDark ? 0.14 : 0.08))
                )

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
                let t = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    let rect = CGRect(origin: .zero, size: size)

                    // Converging warp depth frames
                    let ringCount = 5
                    for i in 0..<ringCount {
                        let phase = (t * 0.65 + Double(i) / Double(ringCount)).truncatingRemainder(dividingBy: 1.0)
                        let insetFactor = CGFloat(phase) * 0.36
                        let insetX = size.width * insetFactor
                        let insetY = size.height * insetFactor
                        let frameRect = rect.insetBy(dx: insetX, dy: insetY)
                        let alpha = sin(phase * Double.pi) * 0.42
                        let path = RoundedRectangle(cornerRadius: max(8, 22 * (1 - insetFactor)), style: .continuous).path(in: frameRect)
                        ctx.stroke(
                            path,
                            with: .linearGradient(
                                Gradient(colors: [theme.uplinkPrimary.opacity(alpha), theme.downlinkPrimary.opacity(alpha)]),
                                startPoint: .zero,
                                endPoint: CGPoint(x: size.width, y: size.height)
                            ),
                            lineWidth: 1.5
                        )
                    }

                    // Rising photonic uplink particles along sides
                    if !reduceMotion {
                        for pIdx in 0..<14 {
                            let seed = Double(pIdx) * 0.77
                            let cycle = (t * (0.55 + Double(pIdx % 3) * 0.18) + seed).truncatingRemainder(dividingBy: 1.0)
                            let normX = (pIdx % 2 == 0 ? 0.06 + Double(pIdx % 5) * 0.04 : 0.94 - Double(pIdx % 5) * 0.04)
                            let x = size.width * CGFloat(normX)
                            let y = size.height * CGFloat(1.0 - cycle)
                            var streak = Path()
                            streak.move(to: CGPoint(x: x, y: y))
                            streak.addLine(to: CGPoint(x: x, y: y + 26))
                            ctx.stroke(
                                streak,
                                with: .linearGradient(
                                    Gradient(colors: [theme.downlinkSecondary.opacity(0.85), .clear]),
                                    startPoint: CGPoint(x: x, y: y),
                                    endPoint: CGPoint(x: x, y: y + 26)
                                ),
                                style: StrokeStyle(lineWidth: 2, lineCap: .round)
                            )
                        }
                    }

                    // Animated outer dashed portal frame
                    let outerPath = RoundedRectangle(cornerRadius: 12, style: .continuous).path(in: rect.insetBy(dx: 1.5, dy: 1.5))
                    ctx.stroke(
                        outerPath,
                        with: .linearGradient(
                            Gradient(colors: [theme.uplinkPrimary, theme.downlinkPrimary]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: size.width, y: size.height)
                        ),
                        style: StrokeStyle(
                            lineWidth: 2.2,
                            lineCap: .round,
                            dash: [10, 6],
                            dashPhase: CGFloat(t * -32.0)
                        )
                    )

                    // 4 HUD corner targeting brackets
                    let bracketLen: CGFloat = 24
                    let pad: CGFloat = 14 + CGFloat(sin(t * 3.5)) * 2.5
                    let corners: [(CGPoint, CGPoint, CGPoint)] = [
                        (CGPoint(x: pad, y: pad + bracketLen), CGPoint(x: pad, y: pad), CGPoint(x: pad + bracketLen, y: pad)),
                        (CGPoint(x: size.width - pad - bracketLen, y: pad), CGPoint(x: size.width - pad, y: pad), CGPoint(x: size.width - pad, y: pad + bracketLen)),
                        (CGPoint(x: pad, y: size.height - pad - bracketLen), CGPoint(x: pad, y: size.height - pad), CGPoint(x: pad + bracketLen, y: size.height - pad)),
                        (CGPoint(x: size.width - pad - bracketLen, y: size.height - pad), CGPoint(x: size.width - pad, y: size.height - pad), CGPoint(x: size.width - pad, y: size.height - pad - bracketLen))
                    ]
                    for (a, b, c) in corners {
                        var bp = Path()
                        bp.move(to: a)
                        bp.addLine(to: b)
                        bp.addLine(to: c)
                        ctx.stroke(bp, with: .color(theme.downlinkPrimary), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    }
                }
            }

            // Center floating HUD destination badge
            VStack(spacing: theme.scaled(12)) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [theme.uplinkPrimary.opacity(0.36), .clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: theme.scaled(36)
                            )
                        )
                        .frame(width: theme.scaled(72), height: theme.scaled(72))

                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: theme.scaled(38)))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [theme.uplinkSecondary, theme.uplinkPrimary],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: theme.glowPrimary, radius: 8)
                }

                VStack(spacing: 6) {
                    Text("松开立即开启隧道上传")
                        .font(theme.font(.heading, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)

                    HStack(spacing: 6) {
                        PulsingStatusBeacon(color: theme.downlinkPrimary, size: 6)
                        Text("s3://\(bucket)/\(prefix)")
                            .font(theme.font(.monoBody, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(theme.cardBg.opacity(0.88), in: Capsule())
                    .overlay(Capsule().stroke(theme.accentBorder, lineWidth: 1))
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
            .background(theme.cardBg.opacity(0.82), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(theme.glassTopHighlight, lineWidth: 1)
            )
            .shadow(color: theme.cardShadow, radius: 18, y: 6)
        }
        .padding(10)
        .allowsHitTesting(false)
    }
}
