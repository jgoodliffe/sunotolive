#!/usr/bin/env swift
// Draws the app icon at every size macOS needs and writes SunoLive/Assets.xcassets/AppIcon.appiconset.
//   swift scripts/make-icon.swift
// The motif: a waveform (the Suno audio) whose bars sit on a clip grid (the Live set).
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconSet = root.appendingPathComponent("SunoLive/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func drawIcon(size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024 // design on a 1024 canvas

    // macOS icon grid: an 824-pt rounded square centred on the canvas, with a soft drop shadow.
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 28 * s
    shadow.shadowOffset = NSSize(width: 0, height: -12 * s)
    shadow.set()
    color(0x141322).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(colors: [color(0x1B1830), color(0x2A1F4D), color(0x3B2470)])!.draw(in: tile, angle: 90)

    // Clip grid: faint vertical bar lines and horizontal track lanes.
    color(0xFFFFFF, 0.07).setFill()
    for i in 1..<8 {
        NSRect(x: tile.minX + CGFloat(i) * 103 * s, y: tile.minY, width: 3 * s, height: tile.height).fill()
    }
    color(0xFFFFFF, 0.05).setFill()
    for lane in [0.28, 0.72] {
        NSRect(x: tile.minX, y: tile.minY + tile.height * lane, width: tile.width, height: 3 * s).fill()
    }

    // Waveform bars, snapped to the grid columns.
    let heights: [CGFloat] = [0.16, 0.34, 0.58, 0.82, 0.62, 0.92, 0.48, 0.28]
    let barWidth: CGFloat = 62 * s
    let midY = tile.midY
    let warm = NSGradient(colors: [color(0xFFB36B), color(0xFF6FA8), color(0xB57CFF)])!
    for (i, h) in heights.enumerated() {
        let x = tile.minX + (CGFloat(i) * 103 + 103 / 2 - 31 + 1.5) * s
        let height = h * 560 * s
        let bar = NSRect(x: x, y: midY - height / 2, width: barWidth, height: height)
        warm.draw(in: NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2), angle: 90)
    }

    // A subtle top sheen.
    NSGradient(colors: [color(0xFFFFFF, 0), color(0xFFFFFF, 0.08)])!
        .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: 90)
    NSGraphicsContext.restoreGraphicsState()

    // Hairline edge.
    color(0xFFFFFF, 0.12).setStroke()
    shape.lineWidth = max(1, 2 * s)
    shape.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try drawIcon(size: CGFloat(pixels)).write(to: iconSet.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: iconSet.appendingPathComponent("Contents.json"))
try #"{"info":{"author":"xcode","version":1}}"#.data(using: .utf8)!
    .write(to: iconSet.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Wrote \(images.count) icons to \(iconSet.path)")
