// Renders Cadence's app icon to a 1024×1024 PNG.
//
// Usage: swift scripts/make-icon.swift <output.png>
//
// `scripts/make-icon.sh` runs this, then turns the PNG into AppIcon.icns.
// The artwork: a deep-blue squircle with a clock dial. Its twelve ticks
// grow and shrink like a rhythm, and a teal-to-lime arc sweeps round to a
// bright dot, the next run arriving.

import AppKit

/// The output canvas size in pixels; the largest size macOS asks for.
let canvas = 1024

// `CommandLine.arguments[0]` is the script itself, so the path is at index 1.
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.png>\n".utf8))
    exit(1)
}
let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])

/// Makes an sRGB colour from 0–255 components.
///
/// - Parameters:
///   - r: Red.
///   - g: Green.
///   - b: Blue.
///   - a: Opacity, 0 to 1.
/// - Returns: The colour.
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// A point on a circle. AppKit angles run counter-clockwise from 3 o'clock.
///
/// - Parameters:
///   - center: The circle's centre.
///   - radius: The radius.
///   - degrees: The angle.
/// - Returns: The point.
func point(_ center: NSPoint, _ radius: Double, _ degrees: Double) -> NSPoint {
    let radians = degrees * .pi / 180
    return NSPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians))
}

// Draw into a bitmap of exactly `canvas` pixels. Drawing into an `NSImage`
// would follow the screen's scale factor and could produce 2048 px on Retina.
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: canvas, pixelsHigh: canvas,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

// Apple's macOS icon grid: an 824 pt rounded square centred on a 1024 canvas,
// leaving room for the system drop shadow.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

// A soft shadow under the tile, so it sits on the Dock like system icons do.
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowBlurRadius = 28
NSGraphicsContext.saveGraphicsState()
shadow.set()
NSColor.black.setFill()
squircle.fill()
NSGraphicsContext.restoreGraphicsState()

// Everything below is clipped to the tile.
NSGraphicsContext.saveGraphicsState()
squircle.addClip()

// Background: deep blue at the top to near-black navy at the bottom.
NSGradient(colors: [rgb(28, 46, 110), rgb(8, 12, 34)])!.draw(in: tile, angle: -90)

// A teal glow behind the dial.
let center = NSPoint(x: 512, y: 512)
NSGradient(colors: [rgb(40, 200, 190, 0.28), rgb(40, 200, 190, 0)])!
    .draw(fromCenter: center, radius: 0, toCenter: center, radius: 420, options: [])

// The dial face: a faint ring.
let face = NSBezierPath(ovalIn: NSRect(x: center.x - 300, y: center.y - 300, width: 600, height: 600))
face.lineWidth = 6
rgb(255, 255, 255, 0.10).setStroke()
face.stroke()

// Twelve ticks whose lengths rise and fall, like beats in a bar.
let lengths: [Double] = [70, 34, 46, 34, 58, 34, 46, 34, 58, 34, 46, 34]
for (index, length) in lengths.enumerated() {
    // Index 0 at 12 o'clock, going clockwise.
    let angle = 90 - Double(index) * 30
    let tick = NSBezierPath()
    tick.move(to: point(center, 262, angle))
    tick.line(to: point(center, 262 - length, angle))
    tick.lineWidth = index % 3 == 0 ? 20 : 12
    tick.lineCapStyle = .round
    rgb(255, 255, 255, index == 0 ? 0.95 : 0.55).setStroke()
    tick.stroke()
}

// The sweep: from 12 o'clock clockwise to about 8 o'clock, teal to lime.
// A gradient can't follow a curve directly, so draw many short segments,
// each a step further along both the arc and the colour range.
let start = 90.0
let end = -150.0
let steps = 120
let teal = rgb(40, 214, 200)
let lime = rgb(186, 246, 90)
for step in 0..<steps {
    let t0 = Double(step) / Double(steps)
    let t1 = Double(step + 1) / Double(steps)
    let segment = NSBezierPath()
    segment.appendArc(withCenter: center, radius: 330,
                      startAngle: start + (end - start) * t0,
                      endAngle: start + (end - start) * t1 - 0.4,
                      clockwise: true)
    segment.lineWidth = 40
    segment.lineCapStyle = step == 0 ? .round : .butt
    teal.blended(withFraction: t1, of: lime)!.setStroke()
    segment.stroke()
}

// The dot at the sweep's end, with a glow: the next run.
let dot = point(center, 330, end)
NSGradient(colors: [rgb(186, 246, 90, 0.6), rgb(186, 246, 90, 0)])!
    .draw(fromCenter: dot, radius: 0, toCenter: dot, radius: 110, options: [])
rgb(240, 255, 210).setFill()
NSBezierPath(ovalIn: NSRect(x: dot.x - 36, y: dot.y - 36, width: 72, height: 72)).fill()

// The hands: hour towards 10, minute towards 2. White, rounded.
for (angle, length, width) in [(150.0, 150.0, 30.0), (30.0, 215.0, 22.0)] {
    let hand = NSBezierPath()
    hand.move(to: center)
    hand.line(to: point(center, length, angle))
    hand.lineWidth = width
    hand.lineCapStyle = .round
    NSColor.white.setStroke()
    hand.stroke()
}
// The hub.
NSColor.white.setFill()
NSBezierPath(ovalIn: NSRect(x: center.x - 30, y: center.y - 30, width: 60, height: 60)).fill()
teal.setFill()
NSBezierPath(ovalIn: NSRect(x: center.x - 12, y: center.y - 12, width: 24, height: 24)).fill()

// A subtle highlight across the top half, for depth.
NSGradient(colors: [rgb(255, 255, 255, 0.10), rgb(255, 255, 255, 0)])!
    .draw(in: NSRect(x: 100, y: 512, width: 824, height: 412), angle: -90)

NSGraphicsContext.restoreGraphicsState()
NSGraphicsContext.restoreGraphicsState()

// `try!` is fine in a build script: a failure here should stop the build loudly.
try! bitmap.representation(using: .png, properties: [:])!.write(to: outputURL)
