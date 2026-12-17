import SwiftUI

/// Bespoke precision vector logo matching the macOS AppIcon:
/// frameless midnight-slate squircle housing a multi-facet origami swift with luminous steel-blue rim highlights.
struct S3BrandLogoView: View {
    let size: CGFloat
    var isAnimated: Bool = false
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cornerRadius = size * 0.224
        let animateNow = isAnimated && !reduceMotion

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animateNow)) { timeline in
            let t = animateNow ? timeline.date.timeIntervalSinceReferenceDate : 0.0

            Canvas { ctx, canvasSize in
                let rect = CGRect(origin: .zero, size: canvasSize)
                let squircle = Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)

                ctx.drawLayer { layer in
                    layer.clip(to: squircle)

                    // Frameless midnight-slate background gradient
                    let bgGradient = Gradient(colors: [
                        Color(hex: 0x191F2E),
                        Color(hex: 0x080A0F)
                    ])
                    layer.fill(
                        squircle,
                        with: .linearGradient(
                            bgGradient,
                            startPoint: CGPoint(x: rect.midX, y: 0),
                            endPoint: CGPoint(x: rect.midX, y: rect.height)
                        )
                    )

                    // Behind-bird steel-blue and ice-silver radial glow
                    let glowAlpha = animateNow ? (0.26 + 0.08 * sin(t * 1.4)) : 0.28
                    layer.fill(
                        squircle,
                        with: .radialGradient(
                            Gradient(colors: [
                                Color(hex: 0x4D7DF0, alpha: glowAlpha),
                                Color(hex: 0x4D7DF0, alpha: 0.0)
                            ]),
                            center: pt(0.50, 0.45, in: rect),
                            startRadius: 0,
                            endRadius: rect.width * 0.58
                        )
                    )
                    layer.fill(
                        squircle,
                        with: .radialGradient(
                            Gradient(colors: [
                                Color(hex: 0xDDE8FF, alpha: 0.11),
                                Color(hex: 0xDDE8FF, alpha: 0.0)
                            ]),
                            center: pt(0.44, 0.40, in: rect),
                            startRadius: 0,
                            endRadius: rect.width * 0.36
                        )
                    )

                    // Subtle orbital arc and starlight pinpoint glints
                    let orbitR = rect.width * 0.345
                    let orbitCenter = pt(0.50, 0.50, in: rect)
                    let orbitRect = CGRect(x: orbitCenter.x - orbitR, y: orbitCenter.y - orbitR, width: orbitR * 2, height: orbitR * 2)
                    layer.stroke(
                        Path(ellipseIn: orbitRect),
                        with: .color(Color(hex: 0x9BB9FF, alpha: animateNow ? 0.18 : 0.12)),
                        lineWidth: max(0.4, rect.width * 0.004)
                    )

                    if animateNow && rect.width >= 40 {
                        let angle = t * 0.85 - 0.65
                        var trail = Path()
                        trail.addArc(
                            center: orbitCenter,
                            radius: orbitR,
                            startAngle: Angle.radians(angle - 0.55),
                            endAngle: Angle.radians(angle),
                            clockwise: false
                        )
                        layer.stroke(
                            trail,
                            with: .color(Color(hex: 0x7DD3FC, alpha: 0.55)),
                            style: StrokeStyle(lineWidth: max(1.0, rect.width * 0.014), lineCap: .round)
                        )

                        let satX = orbitCenter.x + cos(angle) * orbitR
                        let satY = orbitCenter.y + sin(angle) * orbitR
                        let satR = max(1.4, rect.width * 0.022)
                        layer.fill(
                            Path(ellipseIn: CGRect(x: satX - satR, y: satY - satR, width: satR * 2, height: satR * 2)),
                            with: .color(Color(hex: 0xE0F2FE))
                        )
                    }

                    if rect.width >= 28 {
                        for (nx, ny, rFrac, alpha) in [
                            (0.79, 0.19, 0.011, 0.65),
                            (0.82, 0.78, 0.0085, 0.45),
                            (0.18, 0.24, 0.0075, 0.35)
                        ] as [(CGFloat, CGFloat, CGFloat, Double)] {
                            let p = pt(nx, ny, in: rect)
                            let r = max(0.7, rect.width * rFrac)
                            layer.fill(
                                Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                                with: .color(Color(hex: 0xDCE8FF, alpha: alpha))
                            )
                        }
                    }

                    drawOrigamiSwift(in: &layer, rect: rect)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(theme.isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: theme.cardShadow, radius: max(1, size * 0.06), y: max(1, size * 0.03))
    }

    private func pt(_ nx: CGFloat, _ ny: CGFloat, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + nx * rect.width, y: rect.minY + ny * rect.height)
    }

    private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private func poly(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for p in points.dropFirst() {
            path.addLine(to: p)
        }
        path.closeSubpath()
        return path
    }

    private func fillPoly(
        in ctx: inout GraphicsContext,
        points: [CGPoint],
        colors: [Color],
        from startPt: CGPoint,
        to endPt: CGPoint,
        shadowAlpha: Double = 0,
        shadowRadius: CGFloat = 0,
        shadowY: CGFloat = 0
    ) {
        let shape = poly(points)
        if shadowAlpha > 0 && shadowRadius > 0 {
            ctx.drawLayer { layer in
                layer.addFilter(.shadow(color: Color.black.opacity(shadowAlpha), radius: shadowRadius, x: 0, y: shadowY))
                layer.fill(
                    shape,
                    with: .linearGradient(Gradient(colors: colors), startPoint: startPt, endPoint: endPt)
                )
            }
        } else {
            ctx.fill(
                shape,
                with: .linearGradient(Gradient(colors: colors), startPoint: startPt, endPoint: endPt)
            )
        }
    }

    private func strokeEdge(
        in ctx: inout GraphicsContext,
        from p0: CGPoint,
        to p1: CGPoint,
        colors: [Color],
        lineWidth: CGFloat
    ) {
        var edge = Path()
        edge.move(to: p0)
        edge.addLine(to: p1)
        ctx.stroke(
            edge,
            with: .linearGradient(Gradient(colors: colors), startPoint: p0, endPoint: p1),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    private func drawDiamondGlint(in ctx: inout GraphicsContext, at point: CGPoint, radius: CGFloat, color: Color) {
        let longR = radius * 1.15
        let shortR = radius * 0.12
        var star = Path()
        star.move(to: CGPoint(x: point.x, y: point.y - longR))
        star.addQuadCurve(to: CGPoint(x: point.x + longR, y: point.y), control: CGPoint(x: point.x + shortR, y: point.y - shortR))
        star.addQuadCurve(to: CGPoint(x: point.x, y: point.y + longR), control: CGPoint(x: point.x + shortR, y: point.y + shortR))
        star.addQuadCurve(to: CGPoint(x: point.x - longR, y: point.y), control: CGPoint(x: point.x - shortR, y: point.y + shortR))
        star.addQuadCurve(to: CGPoint(x: point.x, y: point.y - longR), control: CGPoint(x: point.x - shortR, y: point.y - shortR))
        star.closeSubpath()
        ctx.fill(star, with: .color(color))
    }

    private func drawOrigamiSwift(in ctx: inout GraphicsContext, rect: CGRect) {
        let nose = pt(0.835, 0.315, in: rect)
        let crown = pt(0.655, 0.295, in: rect)
        let chest = pt(0.580, 0.455, in: rect)
        let beakMid = lerp(crown, chest, 0.48)
        let shoulder = pt(0.485, 0.415, in: rect)
        let wingPeak = pt(0.215, 0.165, in: rect)
        let wingMid = pt(0.305, 0.490, in: rect)
        let rearWingTip = pt(0.160, 0.435, in: rect)
        let belly = pt(0.410, 0.595, in: rect)
        let rearMid = lerp(shoulder, belly, 0.52)
        let tailRoot = pt(0.455, 0.530, in: rect)
        let tailForkLeft = pt(0.195, 0.760, in: rect)
        let tailNotch = pt(0.350, 0.660, in: rect)
        let tailForkRight = pt(0.370, 0.815, in: rect)

        let shadowR = max(0.8, rect.width * 0.032)
        let shadowY = max(0.5, rect.height * 0.018)

        // 1. Rear lower wing (parent silhouette + two-plane fold)
        fillPoly(in: &ctx, points: [shoulder, rearWingTip, belly], colors: [Color(hex: 0x4F596C), Color(hex: 0x232936)], from: shoulder, to: rearWingTip, shadowAlpha: 0.50, shadowRadius: shadowR, shadowY: shadowY)
        fillPoly(in: &ctx, points: [shoulder, rearWingTip, rearMid], colors: [Color(hex: 0x647086), Color(hex: 0x363F50)], from: shoulder, to: rearWingTip)

        // 2. Forked tail + reflected blue sheen
        fillPoly(in: &ctx, points: [tailRoot, tailForkLeft, tailNotch], colors: [Color(hex: 0x495366), Color(hex: 0x212633)], from: tailRoot, to: tailForkLeft, shadowAlpha: 0.48, shadowRadius: shadowR, shadowY: shadowY)
        fillPoly(in: &ctx, points: [tailRoot, tailNotch, tailForkRight], colors: [Color(hex: 0x76839C), Color(hex: 0x3D4C6E)], from: tailRoot, to: tailForkRight, shadowAlpha: 0.42, shadowRadius: shadowR * 0.6, shadowY: shadowY * 0.6)

        ctx.drawLayer { tailLayer in
            tailLayer.clip(to: poly([tailRoot, tailNotch, tailForkRight]))
            tailLayer.fill(
                poly([tailRoot, tailNotch, tailForkRight]),
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0x6C99F5, alpha: 0.24), Color(hex: 0x4769B5, alpha: 0.0)]),
                    startPoint: tailForkRight,
                    endPoint: tailRoot
                )
            )
        }

        // 3. Central torso
        fillPoly(in: &ctx, points: [crown, shoulder, belly, chest], colors: [Color(hex: 0xD8DFEC), Color(hex: 0x8D97AA)], from: crown, to: belly, shadowAlpha: 0.40, shadowRadius: shadowR * 0.7, shadowY: shadowY * 0.6)
        fillPoly(in: &ctx, points: [crown, shoulder, chest], colors: [Color(hex: 0xEFF3FA), Color(hex: 0xBBC5D7)], from: crown, to: shoulder)
        fillPoly(in: &ctx, points: [shoulder, belly, chest], colors: [Color(hex: 0xB8C2D2), Color(hex: 0x7B869B)], from: chest, to: belly)

        // 4. Two-plane faceted cobalt head/beak
        fillPoly(in: &ctx, points: [nose, crown, chest], colors: [Color(hex: 0x7DA7FA), Color(hex: 0x2F57BC)], from: nose, to: chest, shadowAlpha: 0.42, shadowRadius: shadowR * 0.7, shadowY: shadowY * 0.6)
        fillPoly(in: &ctx, points: [nose, crown, beakMid], colors: [Color(hex: 0xA4C7FF), Color(hex: 0x5584EB)], from: crown, to: nose)
        fillPoly(in: &ctx, points: [nose, beakMid, chest], colors: [Color(hex: 0x4673DD), Color(hex: 0x214196)], from: beakMid, to: chest)

        // 5. Two-plane folded platinum foreground wing + diagonal metallic sheen
        fillPoly(in: &ctx, points: [crown, wingPeak, wingMid, shoulder], colors: [Color(hex: 0xFFFFFF), Color(hex: 0xB8C2D4)], from: wingPeak, to: wingMid, shadowAlpha: 0.50, shadowRadius: shadowR * 0.9, shadowY: shadowY * 0.9)
        fillPoly(in: &ctx, points: [crown, wingPeak, shoulder], colors: [Color(hex: 0xFFFFFF), Color(hex: 0xDCE4F0)], from: wingPeak, to: crown)
        fillPoly(in: &ctx, points: [wingPeak, wingMid, shoulder], colors: [Color(hex: 0xD8E0EC), Color(hex: 0xA4B0C4)], from: wingPeak, to: wingMid)

        ctx.drawLayer { wingLayer in
            let wingPoly = poly([crown, wingPeak, wingMid, shoulder])
            wingLayer.clip(to: wingPoly)
            wingLayer.fill(
                wingPoly,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .white.opacity(0.0), location: 0.22),
                        .init(color: .white.opacity(0.32), location: 0.48),
                        .init(color: .white.opacity(0.0), location: 0.74)
                    ]),
                    startPoint: pt(0.20, 0.44, in: rect),
                    endPoint: pt(0.58, 0.20, in: rect)
                )
            )
        }

        // Edge highlights
        let primaryW = max(0.6, rect.width * 0.012)
        let ridgeW = max(0.5, rect.width * 0.009)
        let rimW = max(0.45, rect.width * 0.008)

        strokeEdge(in: &ctx, from: wingPeak, to: shoulder, colors: [.white.opacity(0.95), .white.opacity(0.45)], lineWidth: ridgeW)
        strokeEdge(in: &ctx, from: wingPeak, to: crown, colors: [.white, Color(hex: 0xDCE8FF, alpha: 0.92)], lineWidth: primaryW)
        strokeEdge(in: &ctx, from: wingPeak, to: wingMid, colors: [.white.opacity(0.96), Color(hex: 0xC5D1E5, alpha: 0.55)], lineWidth: ridgeW)
        strokeEdge(in: &ctx, from: crown, to: nose, colors: [Color(hex: 0xD8E8FF, alpha: 0.80), .white.opacity(0.95)], lineWidth: ridgeW)
        strokeEdge(in: &ctx, from: beakMid, to: nose, colors: [Color(hex: 0xB8D5FF, alpha: 0.60), Color(hex: 0xE8F1FF, alpha: 0.92)], lineWidth: rimW)

        // Cool steel-blue secondary rim highlights on shadowed silhouettes
        let blueStart = Color(hex: 0x88B4FF, alpha: 0.82)
        let blueEnd = Color(hex: 0x4774E0, alpha: 0.40)
        strokeEdge(in: &ctx, from: rearWingTip, to: belly, colors: [blueStart, blueEnd], lineWidth: rimW)
        strokeEdge(in: &ctx, from: tailForkLeft, to: tailNotch, colors: [blueStart, blueEnd], lineWidth: rimW)
        strokeEdge(in: &ctx, from: tailNotch, to: tailForkRight, colors: [blueEnd, blueStart], lineWidth: rimW)
        strokeEdge(in: &ctx, from: belly, to: chest, colors: [blueEnd, blueStart], lineWidth: rimW)
        strokeEdge(in: &ctx, from: nose, to: chest, colors: [Color(hex: 0xA6C8FF, alpha: 0.85), blueStart], lineWidth: rimW)

        if rect.width >= 24 {
            drawDiamondGlint(in: &ctx, at: wingPeak, radius: max(1.6, rect.width * 0.036), color: .white.opacity(0.90))
            drawDiamondGlint(in: &ctx, at: nose, radius: max(1.4, rect.width * 0.028), color: Color(hex: 0xDCEBFF, alpha: 0.90))
        }
    }
}
