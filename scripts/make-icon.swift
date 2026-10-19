// Draws Sail's app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// Style: a light rounded square with one solid black symbol (like the Vorssaint icon): a sailboat
// seen at an angle, sailing toward us, with a gap between its sails, two minimalist wave lines, and
// two birds as simple curved Vs.
// Standard macOS icon shape: an 824×824 rounded square centred on a 1024×1024 canvas.
import AppKit

let canvas: CGFloat = 1024
let ink = NSColor(white: 0.07, alpha: 1)
let image = NSImage(size: NSSize(width: canvas, height: canvas))
image.lockFocus()
let context = NSGraphicsContext.current!.cgContext

// Body: near-white rounded square with a soft drop shadow and a faint top-to-bottom shade.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: NSColor.black.withAlphaComponent(0.28).cgColor)
NSColor.white.setFill()
shape.fill()
context.restoreGState()
context.saveGState()
shape.addClip()
NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(white: 0.93, alpha: 1))!.draw(in: body, angle: -90)
context.restoreGState()

// Everything below is drawn in solid ink with a soft shadow, like the reference.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: NSColor.black.withAlphaComponent(0.25).cgColor)
context.beginTransparencyLayer(auxiliaryInfo: nil)
// The scene below is drawn bow-left and mirrored, so the boat comes toward us from the left,
// bow at the lower right (and the birds end up at the upper right, clear of the sails).
context.translateBy(x: canvas, y: 0)
context.scaleBy(x: -1, y: 1)
ink.setFill()
ink.setStroke()

// The boat is seen at about 45°: bow toward us (down-left before the mirror), stern further away. Sails are narrowed by the angle and their feet slope down toward the bow.

// Mainsail: masthead → curved leech out to the clew → boom (sloping up toward the stern) → mast.
let main = NSBezierPath()
main.move(to: NSPoint(x: 566, y: 800))
main.curve(to: NSPoint(x: 712, y: 470), controlPoint1: NSPoint(x: 648, y: 690), controlPoint2: NSPoint(x: 706, y: 580))
main.line(to: NSPoint(x: 566, y: 438))
main.close()
main.fill()

// Jib: forestay from near the masthead down to the bow, foot back toward the mast. A clean gap
// separates it from the mainsail (the "ring gap" of the reference icon).
let jib = NSBezierPath()
jib.move(to: NSPoint(x: 532, y: 742))
jib.curve(to: NSPoint(x: 372, y: 418), controlPoint1: NSPoint(x: 452, y: 640), controlPoint2: NSPoint(x: 392, y: 520))
jib.line(to: NSPoint(x: 532, y: 440))
jib.close()
jib.fill()

// Hull in three-quarter view: the bow is nearest, so it's deepest (a rounded "chin" at the lower
// left); the hull tapers to a thin stern further away at the upper right.
let hull = NSBezierPath()
hull.move(to: NSPoint(x: 318, y: 384))                    // bow tip
hull.line(to: NSPoint(x: 730, y: 470))                    // deck edge, rising toward the stern
hull.line(to: NSPoint(x: 718, y: 446))                    // short transom
hull.curve(to: NSPoint(x: 372, y: 316), controlPoint1: NSPoint(x: 626, y: 386), controlPoint2: NSPoint(x: 476, y: 316))
hull.curve(to: NSPoint(x: 318, y: 384), controlPoint1: NSPoint(x: 336, y: 316), controlPoint2: NSPoint(x: 318, y: 350))
hull.close()
hull.fill()

// Deck line: a thin light stroke just below the deck edge, so the deck reads as a surface.
context.saveGState()
context.setShadow(offset: .zero, blur: 0, color: nil)
let deck = NSBezierPath()
deck.lineWidth = 9
deck.lineCapStyle = .round
deck.move(to: NSPoint(x: 348, y: 374))
deck.line(to: NSPoint(x: 700, y: 448))
NSColor(white: 0.97, alpha: 1).setStroke()
deck.stroke()
context.restoreGState()
ink.setStroke()

/// A gentle wave: a smooth up-down line across `width`, stroked with round ends.
func wave(y: CGFloat, from x: CGFloat, width: CGFloat, height: CGFloat, lineWidth: CGFloat) {
    let path = NSBezierPath()
    path.lineWidth = lineWidth
    path.lineCapStyle = .round
    path.move(to: NSPoint(x: x, y: y))
    let humps = 2
    let step = width / CGFloat(humps)
    for i in 0..<humps {
        let x0 = x + CGFloat(i) * step
        path.curve(to: NSPoint(x: x0 + step, y: y),
                   controlPoint1: NSPoint(x: x0 + step * 0.25, y: y + height),
                   controlPoint2: NSPoint(x: x0 + step * 0.75, y: y - height))
    }
    path.stroke()
}
wave(y: 262, from: 330, width: 420, height: 14, lineWidth: 18)
wave(y: 210, from: 440, width: 240, height: 11, lineWidth: 16)

/// A bird: a simple curved V (two arcs meeting at a point), stroked.
func bird(center: NSPoint, span: CGFloat, lineWidth: CGFloat) {
    let path = NSBezierPath()
    path.lineWidth = lineWidth
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    let half = span / 2
    path.move(to: NSPoint(x: center.x - half, y: center.y + span * 0.12))
    path.curve(to: center, controlPoint1: NSPoint(x: center.x - half * 0.6, y: center.y + span * 0.32),
               controlPoint2: NSPoint(x: center.x - half * 0.2, y: center.y + span * 0.22))
    path.curve(to: NSPoint(x: center.x + half, y: center.y + span * 0.12),
               controlPoint1: NSPoint(x: center.x + half * 0.2, y: center.y + span * 0.22),
               controlPoint2: NSPoint(x: center.x + half * 0.6, y: center.y + span * 0.32))
    path.stroke()
}
bird(center: NSPoint(x: 300, y: 748), span: 92, lineWidth: 15)
bird(center: NSPoint(x: 392, y: 806), span: 64, lineWidth: 13)

context.endTransparencyLayer()
context.restoreGState()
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
