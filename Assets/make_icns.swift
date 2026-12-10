// Builds Assets/AppIcon.icns from Assets/AppIcon-source.png (a full-bleed square piece of artwork).
//   swift Assets/make_icns.swift
// The artwork is placed on the standard macOS icon grid (824pt body on a 1024pt canvas), clipped to a
// rounded square, and given a soft drop shadow, at every size the icon set needs.
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let sourceURL = root.appendingPathComponent("AppIcon-source.png")
guard let source = NSImage(contentsOf: sourceURL), let cgSource = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("Can't read \(sourceURL.path)")
}
let sourceRep = NSBitmapImageRep(cgImage: cgSource)
let hasTransparentCorners = (sourceRep.colorAt(x: 0, y: 0)?.alphaComponent ?? 1.0) < 0.5

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    let s = CGFloat(pixels) / 1024
    let body = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)

    if hasTransparentCorners {
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 22 * s, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        cg.interpolationQuality = .high
        cg.draw(cgSource, in: body)
        cg.restoreGState()
    } else {
        let path = CGPath(roundedRect: body, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)

        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 22 * s, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        cg.addPath(path)
        cg.setFillColor(NSColor.black.cgColor)
        cg.fillPath()
        cg.restoreGState()

        cg.saveGState()
        cg.addPath(path)
        cg.clip()
        cg.interpolationQuality = .high
        cg.draw(cgSource, in: body)
        cg.restoreGState()
    }

    return rep.representation(using: .png, properties: [:])!
}

let iconset = root.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    try render(pixels: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(pixels: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("AppIcon.icns").path]
try task.run()
task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(task.terminationStatus == 0 ? "Wrote Assets/AppIcon.icns" : "iconutil failed")
