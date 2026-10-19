// Draws Sail's app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// A white sail on an indigo→teal gradient (the two default Space colors), inside the standard
// macOS icon shape: an 824×824 rounded square centred on a 1024×1024 canvas.
import AppKit

let canvas: CGFloat = 1024
let image = NSImage(size: NSSize(width: canvas, height: canvas))
image.lockFocus()
let context = NSGraphicsContext.current!.cgContext

// Body: rounded square with a soft shadow.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
NSColor.black.setFill()
shape.fill()
context.restoreGState()

shape.addClip()
let gradient = NSGradient(colors: [
    NSColor(red: 0.35, green: 0.34, blue: 0.84, alpha: 1),  // #5856D6
    NSColor(red: 0.19, green: 0.69, blue: 0.78, alpha: 1),  // #30B0C7
])!
gradient.draw(in: body, angle: -60)

// Sail: a tall curved triangle (mainsail) and a smaller jib, above a gentle hull line.
NSColor.white.setFill()
let main = NSBezierPath()
main.move(to: NSPoint(x: 500, y: 790))                 // masthead
main.curve(to: NSPoint(x: 700, y: 330),                 // clew, with a full curve (wind in the sail)
           controlPoint1: NSPoint(x: 620, y: 650), controlPoint2: NSPoint(x: 700, y: 470))
main.line(to: NSPoint(x: 500, y: 330))                  // tack
main.close()
main.fill()

let jib = NSBezierPath()
jib.move(to: NSPoint(x: 470, y: 700))
jib.curve(to: NSPoint(x: 330, y: 360), controlPoint1: NSPoint(x: 400, y: 600), controlPoint2: NSPoint(x: 340, y: 460))
jib.line(to: NSPoint(x: 470, y: 360))
jib.close()
NSColor.white.withAlphaComponent(0.85).setFill()
jib.fill()

let hull = NSBezierPath()
hull.move(to: NSPoint(x: 290, y: 290))
hull.line(to: NSPoint(x: 740, y: 290))
hull.curve(to: NSPoint(x: 640, y: 215), controlPoint1: NSPoint(x: 715, y: 245), controlPoint2: NSPoint(x: 685, y: 215))
hull.line(to: NSPoint(x: 380, y: 215))
hull.curve(to: NSPoint(x: 290, y: 290), controlPoint1: NSPoint(x: 335, y: 215), controlPoint2: NSPoint(x: 305, y: 245))
hull.close()
NSColor.white.setFill()
hull.fill()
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
