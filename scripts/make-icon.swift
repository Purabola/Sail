// Draws Sail's app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// Style: "Keys" with the Still palette. A near-black charcoal plate (one faint top-light gradient)
// is the desk; two flat sails stand up off it like raised keys: the off-white mainsail (aft, left)
// and a smaller warm-grey jib (forward, right), split by a thin mast gap. Each sail has a crisp
// small shadow below and to the right and a faint lit top edge. One short low-contrast horizon
// line sits under them. No colour accent, no birds, no waves, no text.
// Standard macOS icon shape: an 824×824 rounded square centred on a 1024×1024 canvas.
import AppKit

let canvas: CGFloat = 1024
func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
let plateTop = rgb(0x2A2A2B), plateBottom = rgb(0x1E1E1F)
let mainsailColor = rgb(0xEDEBE7), jibColor = rgb(0xBEBBB5)
let image = NSImage(size: NSSize(width: canvas, height: canvas))
image.lockFocus()
let context = NSGraphicsContext.current!.cgContext

// Plate: charcoal rounded square with the usual soft drop shadow and one faint top-light gradient.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: NSColor.black.withAlphaComponent(0.30).cgColor)
plateBottom.setFill()
shape.fill()
context.restoreGState()
context.saveGState()
shape.addClip()
NSGradient(starting: plateTop, ending: plateBottom)!.draw(in: body, angle: -90)
context.restoreGState()

func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

// Horizon: one short, low-contrast line on the plate under the sails.
context.saveGState()
context.setStrokeColor(NSColor(white: 1, alpha: 0.12).cgColor)
context.setLineWidth(10)
context.setLineCap(.round)
context.move(to: p(264, 236))
context.addLine(to: p(760, 236))
context.strokePath()
context.restoreGState()

// A raised key in the shape of a sail: crisp shadow below/right, flat fill, lit top edge.
func key(_ path: CGPath, color: NSColor) {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 7, height: -10), blur: 9, color: NSColor.black.withAlphaComponent(0.55).cgColor)
    context.setFillColor(color.cgColor)
    context.addPath(path)
    context.fillPath()
    context.restoreGState()
    // Lit top edge: inside the sail, a lighter sliver where the shape faces up.
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.setFillColor(NSColor(white: 1, alpha: 0.85).cgColor)
    context.addPath(path)
    context.fillPath()
    var down = CGAffineTransform(translationX: 0, y: -6)
    context.setFillColor(color.cgColor)
    context.addPath(path.copy(using: &down)!)
    context.fillPath()
    // A faint bottom shade so the key reads as standing off the plate.
    var up = CGAffineTransform(translationX: 0, y: 5)
    context.addPath(path)
    context.addPath(path.copy(using: &up)!)
    context.setFillColor(NSColor(white: 0, alpha: 0.10).cgColor)
    context.fillPath(using: .evenOdd)
    context.restoreGState()
}

// Mainsail (aft, left): straight luff on the mast, foot along the boom, gently curved leech.
let mainsail = CGMutablePath()
mainsail.move(to: p(482, 818)); mainsail.addLine(to: p(482, 300)); mainsail.addLine(to: p(244, 300))
mainsail.addCurve(to: p(482, 818), control1: p(290, 470), control2: p(372, 680))
mainsail.closeSubpath()

// Jib (forward, right): smaller, a thin mast gap from the mainsail.
let jib = CGMutablePath()
jib.move(to: p(522, 726)); jib.addLine(to: p(522, 300)); jib.addLine(to: p(772, 300))
jib.addCurve(to: p(522, 726), control1: p(724, 440), control2: p(640, 610))
jib.closeSubpath()

key(jib, color: jibColor)
key(mainsail, color: mainsailColor)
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
