// Draws Sail's app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// Style: the owner's concept (2026-11-30), flat in the Still palette. A charcoal plate with a thin
// lighter rim; an off-white mainsail (aft, left: straight mast edge, gently convex leech) and a grey
// triangular jib (forward, right) split by a mast gap; one grey horizon bar with round ends under
// them. No shadows on the sails, no gradients, no colour accent, no text.
// Standard macOS icon shape: an 824×824 rounded square centred on a 1024×1024 canvas.
import AppKit

let canvas: CGFloat = 1024
func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
let plateColor = rgb(0x1E1E1F), rimColor = rgb(0x3A3A3C)
let mainsailColor = rgb(0xEBEAE5), jibColor = rgb(0x9B9B99), horizonColor = rgb(0x858583)
let image = NSImage(size: NSSize(width: canvas, height: canvas))
image.lockFocus()
let context = NSGraphicsContext.current!.cgContext

// Plate: charcoal rounded square with the usual soft drop shadow, then a thin lighter rim inside it.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: NSColor.black.withAlphaComponent(0.30).cgColor)
plateColor.setFill()
shape.fill()
context.restoreGState()
let rimWidth: CGFloat = 8
let rim = NSBezierPath(roundedRect: body.insetBy(dx: rimWidth / 2, dy: rimWidth / 2),
                       xRadius: 185 - rimWidth / 2, yRadius: 185 - rimWidth / 2)
rim.lineWidth = rimWidth
rimColor.setStroke()
rim.stroke()

func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func fill(_ path: CGPath, _ color: NSColor) {
    context.setFillColor(color.cgColor)
    context.addPath(path)
    context.fillPath()
}

// Mainsail: straight mast edge on the right, foot along the bottom, leech bowed out to the upper left.
let mainsail = CGMutablePath()
mainsail.move(to: p(540, 788))
mainsail.addLine(to: p(540, 356))
mainsail.addLine(to: p(316, 356))
mainsail.addCurve(to: p(540, 788), control1: p(348, 496), control2: p(460, 684))
mainsail.closeSubpath()

// Jib: a straight-sided triangle past the mast gap, shorter than the mainsail.
let jib = CGMutablePath()
jib.move(to: p(576, 656))
jib.addLine(to: p(576, 356))
jib.addLine(to: p(708, 356))
jib.closeSubpath()

fill(jib, jibColor)
fill(mainsail, mainsailColor)

// Horizon: one bar with round ends.
context.setStrokeColor(horizonColor.cgColor)
context.setLineWidth(16)
context.setLineCap(.round)
context.move(to: p(300, 284))
context.addLine(to: p(728, 284))
context.strokePath()
image.unlockFocus()

// Write every size iconutil expects, then build the .icns.
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
let resources = root.appendingPathComponent("Resources")
try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
