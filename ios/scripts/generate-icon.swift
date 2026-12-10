#!/usr/bin/env swift
// Generates Relay's 1024x1024 opaque RGB AppIcon.png (used by both iOS and macos/scripts/make-icon.swift).
// Design: Dark Glass Reminders — three sculpted luminous rows (blue check, teal check, violet AI spark)
// inside a subtle dark-glass frame with fine Reminders-style row dividers.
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

func drawOrb(_ ctx: CGContext, center: CGPoint, radius: CGFloat, topHex: UInt32, botHex: UInt32, glowHex: UInt32) {
    // Soft colored ambient halo
    let halo = CGGradient(
        colorsSpace: cs,
        colors: [hex(glowHex, 0.42), hex(glowHex, 0.10), hex(glowHex, 0)] as CFArray,
        locations: [0, 0.55, 1]
    )!
    ctx.drawRadialGradient(halo, startCenter: center, startRadius: radius * 0.6, endCenter: center, endRadius: radius * 2.1, options: [])

    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    let circle = CGPath(ellipseIn: rect, transform: nil)

    // Grounding drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgba(0, 0, 0, 0.55))
    ctx.addPath(circle)
    ctx.setFillColor(hex(botHex))
    ctx.fillPath()
    ctx.restoreGState()

    // Spherical top-lit gradient + specular highlight
    ctx.saveGState()
    ctx.addPath(circle)
    ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [hex(topHex), hex(botHex)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: center.x, y: center.y + radius), end: CGPoint(x: center.x, y: center.y - radius), options: [])

    let spec = CGGradient(colorsSpace: cs, colors: [rgba(1, 1, 1, 0.45), rgba(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(
        spec,
        startCenter: CGPoint(x: center.x, y: center.y + radius * 0.58),
        startRadius: 0,
        endCenter: CGPoint(x: center.x, y: center.y + radius * 0.40),
        endRadius: radius * 0.95,
        options: []
    )
    ctx.restoreGState()

    // Crisp glass rim
    ctx.saveGState()
    ctx.addPath(circle)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.25))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawCheck(_ ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: center.x - radius * 0.44, y: center.y - radius * 0.02))
    p.addLine(to: CGPoint(x: center.x - radius * 0.12, y: center.y - radius * 0.34))
    p.addLine(to: CGPoint(x: center.x + radius * 0.46, y: center.y + radius * 0.30))
    ctx.saveGState()
    ctx.addPath(p)
    ctx.setStrokeColor(color)
    ctx.setLineWidth(radius * 0.28)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawSpark(_ ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
    let p = CGMutablePath()
    let k = radius * 0.26
    p.move(to: CGPoint(x: center.x, y: center.y + radius))
    p.addQuadCurve(to: CGPoint(x: center.x + radius, y: center.y), control: CGPoint(x: center.x + k, y: center.y + k))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - radius), control: CGPoint(x: center.x + k, y: center.y - k))
    p.addQuadCurve(to: CGPoint(x: center.x - radius, y: center.y), control: CGPoint(x: center.x - k, y: center.y - k))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + radius), control: CGPoint(x: center.x - k, y: center.y + k))
    p.closeSubpath()
    ctx.saveGState()
    ctx.addPath(p)
    ctx.setFillColor(color)
    ctx.fillPath()
    ctx.restoreGState()
}

func drawBar(_ ctx: CGContext, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, leftHex: UInt32, rightHex: UInt32, alpha: CGFloat) {
    let rect = CGRect(x: x, y: y - h / 2, width: w, height: h)
    let path = CGPath(roundedRect: rect, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: rgba(0, 0, 0, 0.35))
    ctx.addPath(path)
    ctx.setFillColor(hex(leftHex, alpha))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [hex(leftHex, alpha), hex(rightHex, alpha)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: x, y: y), end: CGPoint(x: x + w, y: y), options: [])

    let sheen = CGGradient(colorsSpace: cs, colors: [rgba(1, 1, 1, 0.22), rgba(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: x, y: y + h / 2), end: CGPoint(x: x, y: y - h / 2), options: [])
    ctx.restoreGState()
}

let size: CGFloat = 1024
// Opaque 8-bit RGB (noneSkipLast) for App Store Connect compliance (ITMS-90717).
guard let ctx = CGContext(
    data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else {
    fputs("generate-icon: couldn't create CGContext\n", stderr)
    exit(1)
}
ctx.interpolationQuality = .high
ctx.setShouldAntialias(true)
ctx.setAllowsAntialiasing(true)

// Deep midnight-slate gradient backdrop
let bg = CGGradient(colorsSpace: cs, colors: [hex(0x1B1D2C), hex(0x10121E), hex(0x080910)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: size * 0.5, y: size), end: CGPoint(x: size * 0.5, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// Subtle dual-tone ambient auras
let aura1 = CGGradient(colorsSpace: cs, colors: [hex(0x38BDF8, 0.18), hex(0x38BDF8, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(aura1, startCenter: CGPoint(x: 280, y: 740), startRadius: 0, endCenter: CGPoint(x: 280, y: 740), endRadius: 560, options: [])

let aura2 = CGGradient(colorsSpace: cs, colors: [hex(0x34D399, 0.16), hex(0x34D399, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(aura2, startCenter: CGPoint(x: 760, y: 260), startRadius: 0, endCenter: CGPoint(x: 760, y: 260), endRadius: 540, options: [])

// Subtle frosted dark-glass inner frame
let insetRect = CGRect(x: 84, y: 84, width: 856, height: 856)
let cardPath = CGPath(roundedRect: insetRect, cornerWidth: 168, cornerHeight: 168, transform: nil)
ctx.saveGState()
ctx.addPath(cardPath)
ctx.setFillColor(rgba(1, 1, 1, 0.035))
ctx.fillPath()
ctx.addPath(cardPath)
ctx.setStrokeColor(rgba(1, 1, 1, 0.08))
ctx.setLineWidth(3)
ctx.strokePath()
ctx.restoreGState()

let cx: CGFloat = 266
let barX: CGFloat = 392
let r: CGFloat = 76
let h: CGFloat = 52
let ys: [CGFloat] = [736, 512, 288]

// Fine Reminders-style row dividers
for divY in [624.0, 400.0] {
    ctx.saveGState()
    ctx.setFillColor(rgba(1, 1, 1, 0.06))
    ctx.fill(CGRect(x: barX, y: divY - 1.5, width: 446, height: 3))
    ctx.restoreGState()
}

// Row 1: Sky-blue orb with crisp checkmark
drawOrb(ctx, center: CGPoint(x: cx, y: ys[0]), radius: r, topHex: 0x60A5FA, botHex: 0x2563EB, glowHex: 0x3B82F6)
drawCheck(ctx, center: CGPoint(x: cx, y: ys[0]), radius: r * 0.84, color: rgba(1, 1, 1, 0.96))
drawBar(ctx, x: barX, y: ys[0], w: 438, h: h, leftHex: 0xE2E8F0, rightHex: 0xCBD5E1, alpha: 0.92)

// Row 2: Teal-emerald orb with crisp checkmark
drawOrb(ctx, center: CGPoint(x: cx, y: ys[1]), radius: r, topHex: 0x5EEAD4, botHex: 0x0D9488, glowHex: 0x2DD4BF)
drawCheck(ctx, center: CGPoint(x: cx, y: ys[1]), radius: r * 0.84, color: rgba(1, 1, 1, 0.96))
drawBar(ctx, x: barX, y: ys[1], w: 438, h: h, leftHex: 0xCCFBF1, rightHex: 0x5EEAD4, alpha: 0.90)

// Row 3: Violet-indigo orb with luminous 4-point agent spark
drawOrb(ctx, center: CGPoint(x: cx, y: ys[2]), radius: r, topHex: 0xC4B5FD, botHex: 0x7C3AED, glowHex: 0x8B5CF6)
drawSpark(ctx, center: CGPoint(x: cx, y: ys[2]), radius: r * 0.56, color: rgba(1, 1, 1, 0.98))
drawBar(ctx, x: barX, y: ys[2], w: 332, h: h, leftHex: 0xDDD6FE, rightHex: 0xA78BFA, alpha: 0.82)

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
