#!/usr/bin/env swift
// Generates Relay's 1024x1024 AppIcon.png (used by both the iPhone app and macos/scripts/make-icon.swift).
// Usage: swift ios/scripts/generate-icon.swift [output.png]
import AppKit
import CoreGraphics
import Foundation

let defaultOut = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Relay/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let outURL = CommandLine.arguments.count >= 2 ? URL(filePath: CommandLine.arguments[1]) : defaultOut

let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}

func hex(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    rgba(
        CGFloat((h >> 16) & 0xFF) / 255.0,
        CGFloat((h >> 8) & 0xFF) / 255.0,
        CGFloat(h & 0xFF) / 255.0,
        a
    )
}

/// Draws a sculpted, satin-lit rounded stroke with smooth ambient glow, grounding shadow,
/// top-lit dimensional gradient, and a clean top-bevel highlight (no self-intersecting stroke seams).
func drawSculptedStroke(
    _ ctx: CGContext,
    path: CGPath,
    width: CGFloat,
    start: CGPoint,
    end: CGPoint,
    colors: [CGColor],
    locations: [CGFloat],
    glowColor: CGColor,
    glowBlur: CGFloat,
    rimAlpha: CGFloat
) {
    let body = path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)

    // 1. Soft colored ambient glow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: glowBlur, color: glowColor)
    ctx.addPath(body)
    ctx.setFillColor(glowColor)
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Grounding dark drop shadow for crisp separation from obsidian backdrop
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 32, color: rgba(0, 0, 0, 0.58))
    ctx.addPath(body)
    ctx.setFillColor(rgba(0, 0, 0, 0.9))
    ctx.fillPath()
    ctx.restoreGState()

    // 3. Clean top-bevel specular edge: render into an offscreen mask shifted +3.5px up and subtract the main body
    //    so only the crisp upper rim shows, with zero internal corner overlap artifacts.
    ctx.saveGState()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.saveGState()
    ctx.translateBy(x: 0, y: 3.5)
    ctx.addPath(body)
    ctx.setFillColor(rgba(1, 1, 1, rimAlpha))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.setBlendMode(.destinationOut)
    ctx.addPath(body)
    ctx.setFillColor(rgba(0, 0, 0, 1))
    ctx.fillPath()
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // 4. Main satin gradient fill + subtle top-to-bottom lighting modulation
    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locations)!
    ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

    let shade = CGGradient(
        colorsSpace: cs,
        colors: [rgba(1, 1, 1, 0.22), rgba(1, 1, 1, 0.0), rgba(0, 0, 0, 0.22)] as CFArray,
        locations: [0.0, 0.46, 1.0]
    )!
    let bbox = body.boundingBoxOfPath
    ctx.drawLinearGradient(shade, start: CGPoint(x: bbox.midX, y: bbox.maxY), end: CGPoint(x: bbox.midX, y: bbox.minY), options: [])
    ctx.restoreGState()
}

func drawSpark(_ ctx: CGContext, center: CGPoint, radius: CGFloat, topHex: UInt32, botHex: UInt32, glowHex: UInt32) {
    let p = CGMutablePath()
    let inner = radius * 0.24
    p.move(to: CGPoint(x: center.x, y: center.y + radius))
    p.addQuadCurve(to: CGPoint(x: center.x + radius, y: center.y), control: CGPoint(x: center.x + inner, y: center.y + inner))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - radius), control: CGPoint(x: center.x + inner, y: center.y - inner))
    p.addQuadCurve(to: CGPoint(x: center.x - radius, y: center.y), control: CGPoint(x: center.x - inner, y: center.y - inner))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + radius), control: CGPoint(x: center.x - inner, y: center.y + inner))
    p.closeSubpath()

    let glow = CGGradient(colorsSpace: cs, colors: [hex(glowHex, 0.55), hex(glowHex, 0.16), hex(glowHex, 0)] as CFArray, locations: [0, 0.45, 1])!
    ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius * 2.25, options: [])

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgba(0, 0, 0, 0.55))
    ctx.addPath(p)
    ctx.setFillColor(hex(botHex))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(p)
    ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [hex(topHex), hex(botHex)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: center.x, y: center.y + radius), end: CGPoint(x: center.x, y: center.y - radius), options: [])
    ctx.restoreGState()
}

let size: CGFloat = 1024
guard let ctx = CGContext(
    data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("generate-icon: couldn't create CGContext\n", stderr)
    exit(1)
}
ctx.interpolationQuality = .high
ctx.setShouldAntialias(true)
ctx.setAllowsAntialiasing(true)

// Deep midnight-obsidian gradient backdrop
let bg = CGGradient(colorsSpace: cs, colors: [hex(0x1A1E32), hex(0x0E101D), hex(0x070810)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: size * 0.5, y: size), end: CGPoint(x: size * 0.5, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// Ambient dual-tone depth auras
let aura1 = CGGradient(colorsSpace: cs, colors: [hex(0x6366F1, 0.25), hex(0x6366F1, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(aura1, startCenter: CGPoint(x: 340, y: 740), startRadius: 0, endCenter: CGPoint(x: 340, y: 740), endRadius: 620, options: [])

let aura2 = CGGradient(colorsSpace: cs, colors: [hex(0x2DD4BF, 0.17), hex(0x2DD4BF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(aura2, startCenter: CGPoint(x: 720, y: 310), startRadius: 0, endCenter: CGPoint(x: 720, y: 310), endRadius: 560, options: [])

// Subtle dark vignette for rich depth
let vig = CGGradient(colorsSpace: cs, colors: [rgba(0, 0, 0, 0), rgba(0, 0, 0, 0.36)] as CFArray, locations: [0.58, 1])!
ctx.drawRadialGradient(vig, startCenter: CGPoint(x: 512, y: 512), startRadius: 320, endCenter: CGPoint(x: 512, y: 512), endRadius: 780, options: [.drawsAfterEndLocation])

// Delicate concentric orbital hairline
ctx.saveGState()
ctx.addPath(CGPath(ellipseIn: CGRect(x: 112, y: 112, width: 800, height: 800), transform: nil))
ctx.setStrokeColor(rgba(1, 1, 1, 0.055))
ctx.setLineWidth(2.5)
ctx.strokePath()
ctx.restoreGState()

// Back parallel relay-check (violet-indigo agent stream)
let backCheck = CGMutablePath()
backCheck.move(to: CGPoint(x: 244, y: 628))
backCheck.addLine(to: CGPoint(x: 374, y: 498))
backCheck.addLine(to: CGPoint(x: 634, y: 758))
drawSculptedStroke(
    ctx,
    path: backCheck,
    width: 84,
    start: CGPoint(x: 244, y: 498),
    end: CGPoint(x: 634, y: 758),
    colors: [hex(0x6366F1, 0.78), hex(0x8B5CF6, 0.96), hex(0xC4B5FD, 1.0)],
    locations: [0.0, 0.55, 1.0],
    glowColor: hex(0x8B5CF6, 0.38),
    glowBlur: 40,
    rimAlpha: 0.42
)

// Front hero relay-check (platinum -> sky -> emerald)
let heroCheck = CGMutablePath()
heroCheck.move(to: CGPoint(x: 242, y: 432))
heroCheck.addLine(to: CGPoint(x: 416, y: 258))
heroCheck.addLine(to: CGPoint(x: 786, y: 628))
drawSculptedStroke(
    ctx,
    path: heroCheck,
    width: 104,
    start: CGPoint(x: 242, y: 258),
    end: CGPoint(x: 786, y: 628),
    colors: [hex(0xF0F9FF), hex(0x38BDF8), hex(0x34D399)],
    locations: [0.0, 0.48, 1.0],
    glowColor: hex(0x38BDF8, 0.46),
    glowBlur: 50,
    rimAlpha: 0.55
)

// Luminous 4-point agent spark in the lower-right balance pocket
drawSpark(ctx, center: CGPoint(x: 734, y: 312), radius: 86, topHex: 0xFFFFFF, botHex: 0xDDD6FE, glowHex: 0xA78BFA)

guard let image = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(outURL as CFURL, "public.png" as CFString, 1, nil) else {
    fputs("generate-icon: couldn't write \(outURL.path)\n", stderr)
    exit(1)
}
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else {
    fputs("generate-icon: finalize failed\n", stderr)
    exit(1)
}
print("Wrote \(outURL.path)")
