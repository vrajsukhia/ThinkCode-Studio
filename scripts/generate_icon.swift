#!/usr/bin/env swift
import AppKit
import Foundation

let outputURL = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.iconset")
try? FileManager.default.removeItem(at: outputURL)
try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

func renderIcon(size: Int) -> NSBitmapImageRep {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    // Clear transparent background
    cg.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // Native macOS squircle padding
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = rect.width * 0.225
    let squircle = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)

    cg.saveGState()
    squircle.addClip()

    // Deep graphite-indigo gradient backdrop
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.18, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.16, green: 0.12, blue: 0.32, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.08, green: 0.22, blue: 0.34, alpha: 1.0).cgColor
    ] as CFArray
    let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.52, 1.0])!
    cg.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.minX, y: rect.maxY),
        end: CGPoint(x: rect.maxX, y: rect.minY),
        options: []
    )

    // Subtle radial glow
    let glowColors = [
        NSColor(calibratedRed: 0.45, green: 0.62, blue: 1.0, alpha: 0.36).cgColor,
        NSColor(calibratedRed: 0.45, green: 0.62, blue: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
    cg.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: s * 0.5, y: s * 0.62),
        startRadius: 0,
        endCenter: CGPoint(x: s * 0.5, y: s * 0.56),
        endRadius: s * 0.42,
        options: []
    )

    cg.restoreGState()

    // Subtle inner rim highlight
    squircle.lineWidth = max(1, s * 0.012)
    NSColor.white.withAlphaComponent(0.18).setStroke()
    squircle.stroke()

    // Code brackets + Spark glyph
    let strokeW = max(2, s * 0.055)
    let leftBracket = NSBezierPath()
    leftBracket.move(to: CGPoint(x: s * 0.34, y: s * 0.64))
    leftBracket.line(to: CGPoint(x: s * 0.21, y: s * 0.50))
    leftBracket.line(to: CGPoint(x: s * 0.34, y: s * 0.36))
    leftBracket.lineWidth = strokeW
    leftBracket.lineCapStyle = .round
    leftBracket.lineJoinStyle = .round
    NSColor(calibratedRed: 0.56, green: 0.84, blue: 1.0, alpha: 0.96).setStroke()
    leftBracket.stroke()

    let rightBracket = NSBezierPath()
    rightBracket.move(to: CGPoint(x: s * 0.66, y: s * 0.64))
    rightBracket.line(to: CGPoint(x: s * 0.79, y: s * 0.50))
    rightBracket.line(to: CGPoint(x: s * 0.66, y: s * 0.36))
    rightBracket.lineWidth = strokeW
    rightBracket.lineCapStyle = .round
    rightBracket.lineJoinStyle = .round
    NSColor(calibratedRed: 0.76, green: 0.60, blue: 1.0, alpha: 0.96).setStroke()
    rightBracket.stroke()

    // Center 4-point thinking spark star
    let cx = s * 0.50
    let cy = s * 0.50
    let outer = s * 0.165
    let inner = s * 0.048
    let spark = NSBezierPath()
    spark.move(to: CGPoint(x: cx, y: cy + outer))
    spark.curve(to: CGPoint(x: cx + outer, y: cy), controlPoint1: CGPoint(x: cx + inner, y: cy + inner), controlPoint2: CGPoint(x: cx + inner, y: cy + inner))
    spark.curve(to: CGPoint(x: cx, y: cy - outer), controlPoint1: CGPoint(x: cx + inner, y: cy - inner), controlPoint2: CGPoint(x: cx + inner, y: cy - inner))
    spark.curve(to: CGPoint(x: cx - outer, y: cy), controlPoint1: CGPoint(x: cx - inner, y: cy - inner), controlPoint2: CGPoint(x: cx - inner, y: cy - inner))
    spark.curve(to: CGPoint(x: cx, y: cy + outer), controlPoint1: CGPoint(x: cx - inner, y: cy + inner), controlPoint2: CGPoint(x: cx - inner, y: cy + inner))
    spark.close()
    NSColor.white.withAlphaComponent(0.95).setFill()
    spark.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let specs: [(String, Int)] = [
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

for (name, px) in specs {
    let rep = renderIcon(size: px)
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: outputURL.appendingPathComponent(name))
}
print("Generated iconset at \(outputURL.path)")
