// Renders the app icon (Resources/AppIcon.icns) and the Chrome extension icons.
// Usage: swift scripts/make-icons.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent().deletingLastPathComponent()

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// An origami-style bird in flight: flat facets in light blue shades.
/// Points are in a unit square (0,0 bottom-left), facing right.
let birdFacets: [(points: [CGPoint], hex: UInt32)] = [
    // tail (two forked feathers)
    ([CGPoint(x: 0.08, y: 0.60), CGPoint(x: 0.36, y: 0.47), CGPoint(x: 0.30, y: 0.41)], 0x8FCBF2),
    ([CGPoint(x: 0.10, y: 0.33), CGPoint(x: 0.30, y: 0.41), CGPoint(x: 0.38, y: 0.40)], 0x7BBDE9),
    // far wing, behind the body
    ([CGPoint(x: 0.44, y: 0.50), CGPoint(x: 0.66, y: 0.56), CGPoint(x: 0.70, y: 0.90)], 0x9AD2F5),
    // body
    ([CGPoint(x: 0.30, y: 0.41), CGPoint(x: 0.74, y: 0.58), CGPoint(x: 0.74, y: 0.46), CGPoint(x: 0.52, y: 0.32)], 0xCDEBFF),
    ([CGPoint(x: 0.30, y: 0.41), CGPoint(x: 0.52, y: 0.32), CGPoint(x: 0.42, y: 0.33)], 0xB2DDFB),
    // near wing, in front
    ([CGPoint(x: 0.36, y: 0.47), CGPoint(x: 0.62, y: 0.55), CGPoint(x: 0.40, y: 0.88)], 0xE6F5FF),
    ([CGPoint(x: 0.36, y: 0.47), CGPoint(x: 0.40, y: 0.88), CGPoint(x: 0.30, y: 0.70)], 0xBFE4FD),
    // head and beak
    ([CGPoint(x: 0.70, y: 0.57), CGPoint(x: 0.80, y: 0.66), CGPoint(x: 0.84, y: 0.54), CGPoint(x: 0.74, y: 0.46)], 0xD9F0FF),
    ([CGPoint(x: 0.80, y: 0.66), CGPoint(x: 0.95, y: 0.57), CGPoint(x: 0.84, y: 0.54)], 0xA6D8FA),
]

/// A light blue origami bird on a warm orange tile.
func render(size: Int, macInset: Bool) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(size)
    let inset = macInset ? s * 0.098 : s * 0.04
    let tile = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = tile.width * 0.225

    let tilePath = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)
    if macInset {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = s * 0.02
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.01)
        shadow.set()
        color(0xF07A1A).setFill()
        tilePath.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGradient(colors: [color(0xFFB35C), color(0xFF8A2B), color(0xEE6512)],
               atLocations: [0, 0.5, 1], colorSpace: .sRGB)!.draw(in: tilePath, angle: -60)

    // Bird, with a soft shadow so the light facets lift off the orange.
    // The facets span x 0.08–0.95, y 0.32–0.90; scale up a little and center them.
    let box = tile.insetBy(dx: tile.width * 0.06, dy: tile.height * 0.06)
    func point(_ p: CGPoint) -> NSPoint {
        NSPoint(x: box.minX + (p.x - 0.015) * box.width, y: box.minY + (p.y - 0.11) * box.height)
    }
    NSGraphicsContext.saveGraphicsState()
    let birdShadow = NSShadow()
    birdShadow.shadowColor = color(0x9A3A00, 0.35)
    birdShadow.shadowBlurRadius = s * 0.03
    birdShadow.shadowOffset = NSSize(width: 0, height: -s * 0.015)
    birdShadow.set()
    NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
    for facet in birdFacets {
        let path = NSBezierPath()
        path.move(to: point(facet.points[0]))
        for p in facet.points.dropFirst() { path.line(to: point(p)) }
        path.close()
        color(facet.hex).setFill()
        path.fill()
        // Hairline fold edges.
        color(0xFFFFFF, 0.35).setStroke()
        path.lineWidth = max(0.5, s * 0.003)
        path.lineJoinStyle = .round
        path.stroke()
    }
    NSGraphicsContext.current?.cgContext.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func write(_ rep: NSBitmapImageRep, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

// Chrome extension icons
for size in [16, 48, 128] {
    try write(render(size: size, macInset: false),
              to: root.appendingPathComponent("ChromeExtension/icons/icon\(size).png"))
}

// macOS app icon
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Obexis-\(UUID().uuidString).iconset")
for base in [16, 32, 128, 256, 512] {
    try write(render(size: base, macInset: true), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try write(render(size: base * 2, macInset: true), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let output = root.appendingPathComponent("Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try task.run()
task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(task.terminationStatus == 0 ? "Wrote \(output.path) and extension icons" : "iconutil failed")
