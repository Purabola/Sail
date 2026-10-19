// Draws Sail's app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// Style: a light rounded square with one solid black symbol: a flat side-view sailboat heading
// right (two sails split by a mast gap, a separate hull), two wave lines, and two curved-V birds.
// Standard macOS icon shape: an 824×824 rounded square centred on a 1024×1024 canvas.
import AppKit

let canvas: CGFloat = 1024
let ink = NSColor(white: 0.067, alpha: 1).cgColor
let image = NSImage(size: NSSize(width: canvas, height: canvas))
image.lockFocus()
let context = NSGraphicsContext.current!.cgContext

// Body: near-white rounded square with a soft drop shadow and a faint top-to-bottom shade.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: NSColor.black.withAlphaComponent(0.26).cgColor)
NSColor.white.setFill()
shape.fill()
context.restoreGState()
context.saveGState()
shape.addClip()
NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(white: 0.933, alpha: 1))!.draw(in: body, angle: -90)
context.restoreGState()

func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func fill(_ build: (CGMutablePath) -> Void) {
    let path = CGMutablePath()
    build(path)
    path.closeSubpath()
    context.addPath(path)
    context.fillPath()
}

func stroke(width: CGFloat, _ build: (CGMutablePath) -> Void) {
    let path = CGMutablePath()
    build(path)
    context.setLineWidth(width)
    context.addPath(path)
    context.strokePath()
}

// Everything below is drawn in solid ink with one soft shadow under the whole symbol.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -5), blur: 12, color: NSColor.black.withAlphaComponent(0.22).cgColor)
context.beginTransparencyLayer(auxiliaryInfo: nil)
context.setFillColor(ink)
context.setStrokeColor(ink)
context.setLineCap(.round)
context.setLineJoin(.round)

// Mainsail (aft, left): straight luff on the mast, foot along the boom, gently curved leech.
fill { $0.move(to: p(458, 788)); $0.addLine(to: p(458, 458)); $0.addLine(to: p(298, 458))
    $0.addCurve(to: p(458, 788), control1: p(352, 558), control2: p(412, 678)) }

// Jib (forward, right): a mast-width gap separates it from the mainsail.
fill { $0.move(to: p(492, 740)); $0.addLine(to: p(492, 458)); $0.addLine(to: p(672, 458))
    $0.addCurve(to: p(492, 740), control1: p(612, 558), control2: p(550, 654)) }

// Hull: flat deck, rounded bow at the right, softer stern at the left; a gap above it to the sails.
fill { $0.move(to: p(284, 428)); $0.addLine(to: p(718, 436))
    $0.addCurve(to: p(594, 352), control1: p(694, 384), control2: p(654, 354))
    $0.addLine(to: p(376, 352))
    $0.addCurve(to: p(284, 428), control1: p(332, 352), control2: p(300, 382)) }

// Waves: a long line under the hull and a shorter one below it.
stroke(width: 22) { $0.move(to: p(224, 302))
    $0.addCurve(to: p(344, 302), control1: p(264, 324), control2: p(304, 324))
    $0.addCurve(to: p(464, 302), control1: p(384, 280), control2: p(424, 280))
    $0.addCurve(to: p(584, 302), control1: p(504, 324), control2: p(544, 324))
    $0.addCurve(to: p(704, 302), control1: p(624, 280), control2: p(664, 280)) }
stroke(width: 20) { $0.move(to: p(364, 234))
    $0.addCurve(to: p(454, 234), control1: p(394, 250), control2: p(424, 250))
    $0.addCurve(to: p(544, 234), control1: p(484, 218), control2: p(514, 218))
    $0.addCurve(to: p(634, 234), control1: p(574, 250), control2: p(604, 250)) }

// Birds: curved Vs ahead of the boat, the farther one smaller and higher.
stroke(width: 17) { $0.move(to: p(652, 702))
    $0.addQuadCurve(to: p(708, 684), control: p(680, 724))
    $0.addQuadCurve(to: p(764, 702), control: p(736, 724)) }
stroke(width: 13) { $0.move(to: p(772, 762))
    $0.addQuadCurve(to: p(808, 750), control: p(790, 776))
    $0.addQuadCurve(to: p(844, 762), control: p(826, 776)) }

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
