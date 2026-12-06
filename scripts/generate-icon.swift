// Renders the app icon (1024×1024 PNG) with CoreGraphics.
// Usage: swift scripts/generate-icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.dropFirst().first ?? "AppIcon-1024.png"

// Exact pixel size regardless of the current display's scale.
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("No context") }
NSGraphicsContext.current = graphics
let context = graphics.cgContext

// macOS icon grid: 824pt rounded rect centered in 1024 canvas.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Soft drop shadow.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
context.addPath(tilePath)
context.setFillColor(NSColor.black.cgColor)
context.fillPath()
context.restoreGState()

// Background gradient (deep blue-violet "wallpaper").
context.saveGState()
context.addPath(tilePath)
context.clip()
let colors = [
    NSColor(calibratedRed: 0.36, green: 0.42, blue: 0.95, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.62, green: 0.33, blue: 0.86, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.95, green: 0.45, blue: 0.55, alpha: 1).cgColor,
] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])

// The island hanging from the top edge of the tile.
let islandWidth: CGFloat = 600
let islandHeight: CGFloat = 250
let flare: CGFloat = 26
let radius: CGFloat = 96
let top = tile.maxY
let left = tile.midX - islandWidth / 2
let right = tile.midX + islandWidth / 2
let bottom = top - islandHeight
let island = CGMutablePath()
island.move(to: CGPoint(x: left - flare, y: top))
island.addQuadCurve(to: CGPoint(x: left, y: top - flare), control: CGPoint(x: left, y: top))
island.addLine(to: CGPoint(x: left, y: bottom + radius))
island.addQuadCurve(to: CGPoint(x: left + radius, y: bottom), control: CGPoint(x: left, y: bottom))
island.addLine(to: CGPoint(x: right - radius, y: bottom))
island.addQuadCurve(to: CGPoint(x: right, y: bottom + radius), control: CGPoint(x: right, y: bottom))
island.addLine(to: CGPoint(x: right, y: top - flare))
island.addQuadCurve(to: CGPoint(x: right + flare, y: top), control: CGPoint(x: right, y: top))
island.closeSubpath()
context.addPath(island)
context.setFillColor(NSColor.black.cgColor)
context.fillPath()

// Content: app tile + two text lines.
let iconRect = CGRect(x: left + 56, y: bottom + 52, width: 110, height: 110)
context.addPath(CGPath(roundedRect: iconRect, cornerWidth: 26, cornerHeight: 26, transform: nil))
context.setFillColor(NSColor(calibratedRed: 0.20, green: 0.80, blue: 0.40, alpha: 1).cgColor)
context.fillPath()
// Speech bubble glyph on the tile.
let bubble = CGRect(x: iconRect.minX + 24, y: iconRect.minY + 30, width: 62, height: 50)
context.addPath(CGPath(roundedRect: bubble, cornerWidth: 22, cornerHeight: 22, transform: nil))
context.setFillColor(NSColor.white.cgColor)
context.fillPath()

let textX = iconRect.maxX + 40
let line1 = CGRect(x: textX, y: bottom + 122, width: 250, height: 30)
let line2 = CGRect(x: textX, y: bottom + 66, width: 330, height: 26)
context.addPath(CGPath(roundedRect: line1, cornerWidth: 15, cornerHeight: 15, transform: nil))
context.setFillColor(NSColor.white.cgColor)
context.fillPath()
context.addPath(CGPath(roundedRect: line2, cornerWidth: 13, cornerHeight: 13, transform: nil))
context.setFillColor(NSColor.white.withAlphaComponent(0.55).cgColor)
context.fillPath()
context.restoreGState()

NSGraphicsContext.current = nil

guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("Encoding failed") }
try png.write(to: URL(fileURLWithPath: output))
print("Wrote \(output)")
