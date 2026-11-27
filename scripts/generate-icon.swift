#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-icns-path> [optional-preview-512-png-path]\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let previewURL = CommandLine.arguments.count >= 3 ? URL(fileURLWithPath: CommandLine.arguments[2]) : nil
try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

struct Palette {
    static func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

func pt(_ nx: CGFloat, _ ny: CGFloat, in rect: CGRect) -> CGPoint {
    CGPoint(
        x: rect.minX + nx * rect.width,
        y: rect.maxY - ny * rect.height
    )
}

func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
    CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
}

func makePolygonPath(_ points: [CGPoint]) -> NSBezierPath {
    let path = NSBezierPath()
    guard let first = points.first else { return path }
    path.move(to: first)
    for p in points.dropFirst() {
        path.line(to: p)
    }
    path.close()
    return path
}

func fillFacet(
    in cg: CGContext,
    points: [CGPoint],
    colors: [NSColor],
    from startPt: CGPoint,
    to endPt: CGPoint,
    castShadow: (color: NSColor, blur: CGFloat, offset: NSSize)? = nil
) {
    let path = makePolygonPath(points)

    if let sh = castShadow {
        cg.saveGState()
        let shadow = NSShadow()
        shadow.shadowColor = sh.color
        shadow.shadowBlurRadius = sh.blur
        shadow.shadowOffset = sh.offset
        shadow.set()
        NSColor.black.setFill()
        path.fill()
        cg.restoreGState()
    }

    cg.saveGState()
    path.addClip()
    let grad = NSGradient(colors: colors)!
    grad.draw(from: startPt, to: endPt, options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    cg.restoreGState()
}

func drawLuminousEdge(
    in cg: CGContext,
    from p0: CGPoint,
    to p1: CGPoint,
    startColor: NSColor,
    endColor: NSColor,
    width: CGFloat,
    glowColor: NSColor? = nil,
    glowBlur: CGFloat = 0
) {
    let line = CGMutablePath()
    line.move(to: p0)
    line.addLine(to: p1)
    let stroked = line.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4.0)

    if let gc = glowColor, glowBlur > 0 {
        cg.saveGState()
        let sh = NSShadow()
        sh.shadowColor = gc
        sh.shadowBlurRadius = glowBlur
        sh.shadowOffset = .zero
        sh.set()
        cg.addPath(stroked)
        gc.setFill()
        cg.fillPath()
        cg.restoreGState()
    }

    cg.saveGState()
    cg.addPath(stroked)
    cg.clip()
    let grad = NSGradient(colors: [startColor, endColor])!
    grad.draw(from: p0, to: p1, options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    cg.restoreGState()
}

func drawVertexGlint(in cg: CGContext, at point: CGPoint, radius: CGFloat, color: NSColor) {
    let grad = NSGradient(colors: [color.withAlphaComponent(color.alphaComponent * 0.65), color.withAlphaComponent(0.0)])!
    grad.draw(fromCenter: point, radius: 0, toCenter: point, radius: radius * 0.55, options: [])

    let longR = radius * 1.15
    let shortR = radius * 0.11
    let star = NSBezierPath()
    star.move(to: CGPoint(x: point.x, y: point.y + longR))
    star.curve(to: CGPoint(x: point.x + longR, y: point.y), controlPoint1: CGPoint(x: point.x + shortR, y: point.y + shortR), controlPoint2: CGPoint(x: point.x + shortR, y: point.y + shortR))
    star.curve(to: CGPoint(x: point.x, y: point.y - longR), controlPoint1: CGPoint(x: point.x + shortR, y: point.y - shortR), controlPoint2: CGPoint(x: point.x + shortR, y: point.y - shortR))
    star.curve(to: CGPoint(x: point.x - longR, y: point.y), controlPoint1: CGPoint(x: point.x - shortR, y: point.y - shortR), controlPoint2: CGPoint(x: point.x - shortR, y: point.y - shortR))
    star.curve(to: CGPoint(x: point.x, y: point.y + longR), controlPoint1: CGPoint(x: point.x - shortR, y: point.y + shortR), controlPoint2: CGPoint(x: point.x - shortR, y: point.y + shortR))
    star.close()
    color.setFill()
    star.fill()
}

func renderIconPNG(pixelSize: Int) -> Data? {
    let size = CGFloat(pixelSize)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let cg = nsCtx.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    cg.interpolationQuality = .high
    cg.clear(CGRect(x: 0, y: 0, width: size, height: size))

    let bounds = CGRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.094
    let sq = bounds.insetBy(dx: inset, dy: inset)
    let cornerRadius = sq.width * 0.224
    let sqPath = NSBezierPath(roundedRect: sq, xRadius: cornerRadius, yRadius: cornerRadius)

    // Frameless outer ambient drop shadow
    if pixelSize >= 64 {
        cg.saveGState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.36)
        shadow.shadowBlurRadius = size * 0.036
        shadow.shadowOffset = NSSize(width: 0, height: -size * 0.015)
        shadow.set()
        NSColor.black.setFill()
        sqPath.fill()
        cg.restoreGState()
    }

    cg.saveGState()
    sqPath.addClip()

    // Midnight-slate gradient shell (no recessed inner bezel)
    let bgGrad = NSGradient(colors: [
        Palette.color(0x191F2E),
        Palette.color(0x080A0F)
    ])!
    bgGrad.draw(in: sq, angle: -90)

    // Behind-bird steel-blue and ice-silver radial aura
    for (color, centerNorm, radiusFrac) in [
        (Palette.color(0x4D7DF0, alpha: 0.28), CGPoint(x: 0.50, y: 0.45), CGFloat(0.58)),
        (Palette.color(0xDDE8FF, alpha: 0.11), CGPoint(x: 0.44, y: 0.40), CGFloat(0.36))
    ] {
        let g = NSGradient(colors: [color, color.withAlphaComponent(0.0)])!
        let cPt = pt(centerNorm.x, centerNorm.y, in: sq)
        g.draw(fromCenter: cPt, radius: 0, toCenter: cPt, radius: sq.width * radiusFrac, options: [.drawsAfterEndingLocation])
    }

    // Subtle top sheen
    let topSheen = NSGradient(colors: [NSColor.white.withAlphaComponent(0.14), NSColor.clear])!
    topSheen.draw(in: CGRect(x: sq.minX, y: sq.maxY - sq.height * 0.26, width: sq.width, height: sq.height * 0.26), angle: -90)

    // Seamless continuous inner rim stroke
    let rimInset = max(0.8, size * 0.0022)
    let innerRim = NSBezierPath(
        roundedRect: sq.insetBy(dx: rimInset, dy: rimInset),
        xRadius: cornerRadius - rimInset,
        yRadius: cornerRadius - rimInset
    )
    let rimStrokePath = innerRim.cgPath.copy(
        strokingWithWidth: max(1.2, size * 0.0034),
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 4.0
    )
    cg.saveGState()
    cg.addPath(rimStrokePath)
    cg.clip()
    let rimGradient = NSGradient(colors: [
        NSColor.white.withAlphaComponent(0.52),
        NSColor.white.withAlphaComponent(0.12),
        NSColor.black.withAlphaComponent(0.28)
    ])!
    rimGradient.draw(in: sq, angle: -90)
    cg.restoreGState()

    // Orbital arc and starlight pinpoint glints (rendered at >= 64px for clean small-size legibility)
    if pixelSize >= 64 {
        let center = pt(0.50, 0.50, in: sq)
        let orbitR = sq.width * 0.345
        let orbit = NSBezierPath(ovalIn: CGRect(x: center.x - orbitR, y: center.y - orbitR, width: orbitR * 2, height: orbitR * 2))
        orbit.lineWidth = max(1.0, sq.width * 0.0025)
        Palette.color(0x9BB9FF, alpha: 0.11).setStroke()
        orbit.stroke()

        for (nx, ny, rFrac, alpha) in [
            (0.79, 0.19, 0.0085, 0.65),
            (0.82, 0.78, 0.0065, 0.45),
            (0.18, 0.24, 0.0055, 0.35)
        ] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            let p = pt(nx, ny, in: sq)
            let r = sq.width * rFrac
            drawVertexGlint(in: cg, at: p, radius: r * 3.0, color: Palette.color(0x8FB7FF, alpha: alpha * 0.55))
            Palette.color(0xDCE8FF, alpha: alpha).setFill()
            NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)).fill()
        }
    }

    // Origami Swift shared vertices
    let nose = pt(0.815, 0.33, in: sq)
    let crown = pt(0.65, 0.31, in: sq)
    let chest = pt(0.58, 0.46, in: sq)
    let beakMid = lerp(crown, chest, 0.48)
    let shoulder = pt(0.49, 0.42, in: sq)
    let wingPeak = pt(0.24, 0.19, in: sq)
    let wingMid = pt(0.32, 0.49, in: sq)
    let rearWingTip = pt(0.185, 0.44, in: sq)
    let belly = pt(0.42, 0.59, in: sq)
    let rearMid = lerp(shoulder, belly, 0.52)
    let tailRoot = pt(0.46, 0.53, in: sq)
    let tailForkLeft = pt(0.22, 0.74, in: sq)
    let tailNotch = pt(0.36, 0.65, in: sq)
    let tailForkRight = pt(0.38, 0.79, in: sq)

    let birdShadow: (color: NSColor, blur: CGFloat, offset: NSSize)? = pixelSize >= 64 ? (
        color: NSColor.black.withAlphaComponent(0.64),
        blur: sq.width * 0.048,
        offset: NSSize(width: 0, height: -sq.width * 0.024)
    ) : nil

    // 1. Rear lower wing (parent silhouette + two-plane fold)
    fillFacet(in: cg, points: [shoulder, rearWingTip, belly], colors: [Palette.color(0x4F596C), Palette.color(0x232936)], from: shoulder, to: rearWingTip, castShadow: birdShadow)
    fillFacet(in: cg, points: [shoulder, rearWingTip, rearMid], colors: [Palette.color(0x647086), Palette.color(0x363F50)], from: shoulder, to: rearWingTip)
    drawLuminousEdge(in: cg, from: rearWingTip, to: rearMid, startColor: NSColor.white.withAlphaComponent(0.28), endColor: NSColor.white.withAlphaComponent(0.06), width: max(0.8, sq.width * 0.0032))
    drawLuminousEdge(in: cg, from: rearWingTip, to: shoulder, startColor: Palette.color(0xC5D2E8, alpha: 0.45), endColor: Palette.color(0x8898B5, alpha: 0.12), width: max(0.8, sq.width * 0.0035))

    // 2. Forked tail prongs + reflected steel-blue sheen
    fillFacet(in: cg, points: [tailRoot, tailForkLeft, tailNotch], colors: [Palette.color(0x495366), Palette.color(0x212633)], from: tailRoot, to: tailForkLeft, castShadow: birdShadow)
    fillFacet(
        in: cg,
        points: [tailRoot, tailNotch, tailForkRight],
        colors: [Palette.color(0x76839C), Palette.color(0x3D4C6E)],
        from: tailRoot,
        to: tailForkRight,
        castShadow: pixelSize >= 64 ? (NSColor.black.withAlphaComponent(0.55), sq.width * 0.025, NSSize(width: -sq.width * 0.006, height: -sq.width * 0.012)) : nil
    )

    let tailClip = makePolygonPath([tailRoot, tailNotch, tailForkRight])
    cg.saveGState()
    tailClip.addClip()
    let tailBlueTint = NSGradient(colors: [
        Palette.color(0x6C99F5, alpha: 0.24),
        Palette.color(0x4769B5, alpha: 0.0)
    ])!
    tailBlueTint.draw(from: tailForkRight, to: tailRoot, options: [])
    cg.restoreGState()

    drawLuminousEdge(in: cg, from: tailRoot, to: tailForkLeft, startColor: NSColor.white.withAlphaComponent(0.14), endColor: Palette.color(0xA6B8DA, alpha: 0.36), width: max(0.8, sq.width * 0.0032))
    drawLuminousEdge(in: cg, from: tailNotch, to: tailForkRight, startColor: NSColor.white.withAlphaComponent(0.20), endColor: Palette.color(0xA6B8DA, alpha: 0.44), width: max(0.8, sq.width * 0.0034))

    // 3. Central torso (parent silhouette + split fold)
    fillFacet(
        in: cg,
        points: [crown, shoulder, belly, chest],
        colors: [Palette.color(0xD8DFEC), Palette.color(0x8D97AA)],
        from: crown,
        to: belly,
        castShadow: pixelSize >= 64 ? (NSColor.black.withAlphaComponent(0.46), sq.width * 0.028, NSSize(width: 0, height: -sq.width * 0.012)) : nil
    )
    fillFacet(in: cg, points: [crown, shoulder, chest], colors: [Palette.color(0xEFF3FA), Palette.color(0xBBC5D7)], from: crown, to: shoulder)
    fillFacet(in: cg, points: [shoulder, belly, chest], colors: [Palette.color(0xB8C2D2), Palette.color(0x7B869B)], from: chest, to: belly)
    drawLuminousEdge(in: cg, from: chest, to: shoulder, startColor: NSColor.white.withAlphaComponent(0.45), endColor: NSColor.white.withAlphaComponent(0.16), width: max(0.8, sq.width * 0.0034))

    // 4. Two-plane anodized cobalt head/beak
    fillFacet(
        in: cg,
        points: [nose, crown, chest],
        colors: [Palette.color(0x7DA7FA), Palette.color(0x2F57BC)],
        from: nose,
        to: chest,
        castShadow: pixelSize >= 64 ? (NSColor.black.withAlphaComponent(0.48), sq.width * 0.030, NSSize(width: 0, height: -sq.width * 0.014)) : nil
    )
    fillFacet(in: cg, points: [nose, crown, beakMid], colors: [Palette.color(0xA4C7FF), Palette.color(0x5584EB)], from: crown, to: nose)
    fillFacet(in: cg, points: [nose, beakMid, chest], colors: [Palette.color(0x4673DD), Palette.color(0x214196)], from: beakMid, to: chest)
    drawLuminousEdge(
        in: cg,
        from: beakMid,
        to: nose,
        startColor: Palette.color(0xB8D5FF, alpha: 0.60),
        endColor: Palette.color(0xE8F1FF, alpha: 0.92),
        width: max(0.9, sq.width * 0.0040),
        glowColor: pixelSize >= 64 ? Palette.color(0x88B4FF, alpha: 0.55) : nil,
        glowBlur: sq.width * 0.010
    )
    drawLuminousEdge(
        in: cg,
        from: crown,
        to: nose,
        startColor: Palette.color(0xD8E8FF, alpha: 0.80),
        endColor: NSColor.white.withAlphaComponent(0.95),
        width: max(1.0, sq.width * 0.0052),
        glowColor: pixelSize >= 64 ? Palette.color(0x8AB6FF, alpha: 0.60) : nil,
        glowBlur: sq.width * 0.012
    )

    // 5. Two-plane folded platinum foreground wing + diagonal metallic sheen
    fillFacet(
        in: cg,
        points: [crown, wingPeak, wingMid, shoulder],
        colors: [Palette.color(0xFFFFFF), Palette.color(0xB8C2D4)],
        from: wingPeak,
        to: wingMid,
        castShadow: pixelSize >= 64 ? (NSColor.black.withAlphaComponent(0.58), sq.width * 0.042, NSSize(width: sq.width * 0.010, height: -sq.width * 0.020)) : nil
    )
    fillFacet(in: cg, points: [crown, wingPeak, shoulder], colors: [Palette.color(0xFFFFFF), Palette.color(0xDCE4F0)], from: wingPeak, to: crown)
    fillFacet(in: cg, points: [wingPeak, wingMid, shoulder], colors: [Palette.color(0xD8E0EC), Palette.color(0xA4B0C4)], from: wingPeak, to: wingMid)

    let wingClip = makePolygonPath([crown, wingPeak, wingMid, shoulder])
    cg.saveGState()
    wingClip.addClip()
    let wingSheen = NSGradient(
        colors: [
            NSColor.white.withAlphaComponent(0.0),
            NSColor.white.withAlphaComponent(0.32),
            NSColor.white.withAlphaComponent(0.0)
        ],
        atLocations: [0.22, 0.48, 0.74],
        colorSpace: .deviceRGB
    )!
    wingSheen.draw(from: pt(0.22, 0.44, in: sq), to: pt(0.58, 0.22, in: sq), options: [])
    cg.restoreGState()

    // Leading edge and ridge bevel highlights
    drawLuminousEdge(
        in: cg,
        from: wingPeak,
        to: shoulder,
        startColor: NSColor.white.withAlphaComponent(0.95),
        endColor: NSColor.white.withAlphaComponent(0.45),
        width: max(0.9, sq.width * 0.0048),
        glowColor: pixelSize >= 64 ? NSColor.white.withAlphaComponent(0.40) : nil,
        glowBlur: sq.width * 0.010
    )
    drawLuminousEdge(
        in: cg,
        from: wingPeak,
        to: crown,
        startColor: NSColor.white,
        endColor: Palette.color(0xDCE8FF, alpha: 0.92),
        width: max(1.1, sq.width * 0.0068),
        glowColor: pixelSize >= 64 ? NSColor.white.withAlphaComponent(0.55) : nil,
        glowBlur: sq.width * 0.018
    )
    drawLuminousEdge(
        in: cg,
        from: wingPeak,
        to: wingMid,
        startColor: NSColor.white.withAlphaComponent(0.96),
        endColor: Palette.color(0xC5D1E5, alpha: 0.55),
        width: max(0.9, sq.width * 0.0048),
        glowColor: pixelSize >= 64 ? NSColor.white.withAlphaComponent(0.35) : nil,
        glowBlur: sq.width * 0.012
    )
    drawLuminousEdge(
        in: cg,
        from: wingMid,
        to: shoulder,
        startColor: NSColor.white.withAlphaComponent(0.22),
        endColor: NSColor.white.withAlphaComponent(0.48),
        width: max(0.8, sq.width * 0.0032)
    )

    // Cool anodized steel-blue secondary rim lighting along shadowed silhouettes
    let blueRimStart = Palette.color(0x88B4FF, alpha: 0.78)
    let blueRimEnd = Palette.color(0x4774E0, alpha: 0.35)
    let rimGlow: NSColor? = pixelSize >= 64 ? Palette.color(0x6C9CF7, alpha: 0.52) : nil

    drawLuminousEdge(in: cg, from: rearWingTip, to: belly, startColor: blueRimStart, endColor: blueRimEnd, width: max(0.8, sq.width * 0.0040), glowColor: rimGlow, glowBlur: sq.width * 0.012)
    drawLuminousEdge(in: cg, from: tailForkLeft, to: tailNotch, startColor: blueRimStart, endColor: blueRimEnd, width: max(0.8, sq.width * 0.0038), glowColor: rimGlow, glowBlur: sq.width * 0.010)
    drawLuminousEdge(in: cg, from: tailNotch, to: tailForkRight, startColor: blueRimEnd, endColor: blueRimStart, width: max(0.8, sq.width * 0.0040), glowColor: rimGlow, glowBlur: sq.width * 0.012)
    drawLuminousEdge(in: cg, from: belly, to: chest, startColor: blueRimEnd, endColor: blueRimStart, width: max(0.8, sq.width * 0.0040), glowColor: rimGlow, glowBlur: sq.width * 0.012)
    drawLuminousEdge(in: cg, from: nose, to: chest, startColor: Palette.color(0xA6C8FF, alpha: 0.85), endColor: blueRimStart, width: max(0.9, sq.width * 0.0045), glowColor: rimGlow, glowBlur: sq.width * 0.014)

    // 4-point diamond specular glints on wingtip & beak tip
    if pixelSize >= 64 {
        drawVertexGlint(in: cg, at: wingPeak, radius: sq.width * 0.032, color: NSColor.white.withAlphaComponent(0.88))
        drawVertexGlint(in: cg, at: nose, radius: sq.width * 0.026, color: Palette.color(0xDCEBFF, alpha: 0.88))
    }

    cg.restoreGState()
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

func buildNativeICNSViaIconutil(to outputURL: URL) -> Bool {
    let iconsetDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("halcyon-\(UUID().uuidString).iconset", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: iconsetDir) }

    do {
        try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
        let files: [(name: String, px: Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024)
        ]

        var cache: [Int: Data] = [:]
        for entry in files {
            let png: Data
            if let cached = cache[entry.px] {
                png = cached
            } else if let rendered = renderIconPNG(pixelSize: entry.px) {
                cache[entry.px] = rendered
                png = rendered
            } else {
                return false
            }
            try png.write(to: iconsetDir.appendingPathComponent(entry.name), options: .atomic)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        proc.arguments = ["-c", "icns", "-o", outputURL.path, iconsetDir.path]
        proc.standardError = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0,
              let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
              let fileSize = attrs[.size] as? NSNumber,
              fileSize.intValue > 0 else {
            return false
        }
        return true
    } catch {
        return false
    }
}

if !buildNativeICNSViaIconutil(to: outputURL) {
    // Fallback for restricted environments where iconutil -c icns is blocked:
    // emit ONLY Apple's universally PNG-compatible chunk tags (never icp4/icp5 raw PNGs).
    let chunksSpec: [(tag: String, px: Int)] = [
        ("ic11", 32),
        ("ic12", 64),
        ("ic07", 128),
        ("ic13", 256),
        ("ic08", 256),
        ("ic14", 512),
        ("ic09", 512),
        ("ic10", 1024)
    ]

    var cache: [Int: Data] = [:]
    var chunksData = Data()
    for spec in chunksSpec {
        let png: Data
        if let cached = cache[spec.px] {
            png = cached
        } else if let rendered = renderIconPNG(pixelSize: spec.px) {
            cache[spec.px] = rendered
            png = rendered
        } else {
            continue
        }
        let tagData = Data(spec.tag.utf8)
        guard tagData.count == 4 else { continue }
        chunksData.append(tagData)
        appendUInt32BE(UInt32(8 + png.count), to: &chunksData)
        chunksData.append(png)
    }

    var icnsData = Data("icns".utf8)
    appendUInt32BE(UInt32(8 + chunksData.count), to: &icnsData)
    icnsData.append(chunksData)

    try icnsData.write(to: outputURL, options: .atomic)
}

if let previewURL, let previewPNG = renderIconPNG(pixelSize: 512) {
    try FileManager.default.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try previewPNG.write(to: previewURL, options: .atomic)
}
