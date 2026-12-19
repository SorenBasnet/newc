// Renders newc's app icon ("Ribbon n", black and white) into app/mac/newc.iconset and builds
// app/mac/newc.icns with iconutil. The artwork is defined here, in Apple's 1024 pt icon grid
// (body 824×824 at offset 100, rounded corners, soft drop shadow), so it is reproducible.
//
// Usage: swift scripts/make_icon.swift   (then commit app/mac/newc.icns)
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = root.appendingPathComponent("app/mac/newc.iconset")
let icns = root.appendingPathComponent("app/mac/newc.icns")

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

/// Draws the icon into a `px`×`px` bitmap. Coordinates below are in the 1024 grid, y down.
func render(px: Int) -> Data {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    ctx.translateBy(x: 0, y: CGFloat(px))
    ctx.scaleBy(x: s, y: -s)   // 1024 grid, origin top-left
    ctx.interpolationQuality = .high

    // Body: rounded square with a soft shadow (Big Sur+ template proportions).
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    // Shadow offset and blur are in device pixels (not affected by the CTM); negative y = downward.
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * s), blur: 28 * s, color: CGColor(gray: 0, alpha: 0.3))
    ctx.addPath(shape)
    ctx.setFillColor(color(0xffffff))
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle top-to-bottom white → light grey.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [color(0xffffff), color(0xeceef2)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

    // Ribbon "n": left stem, lighter arch (the fold), right stem drawn over the arch.
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 0.805, y: 0.805)
    ctx.translateBy(x: -512 + 32, y: -512 - 23)
    ctx.setLineWidth(130)
    ctx.setLineCap(.round)

    ctx.setStrokeColor(color(0x15171a))
    ctx.move(to: CGPoint(x: 300, y: 770)); ctx.addLine(to: CGPoint(x: 300, y: 470)); ctx.strokePath()

    ctx.setStrokeColor(color(0x5b5f66))
    ctx.move(to: CGPoint(x: 300, y: 470))
    ctx.addCurve(to: CGPoint(x: 480, y: 300), control1: CGPoint(x: 300, y: 360), control2: CGPoint(x: 370, y: 300))
    ctx.addCurve(to: CGPoint(x: 660, y: 470), control1: CGPoint(x: 590, y: 300), control2: CGPoint(x: 660, y: 360))
    ctx.strokePath()

    ctx.setStrokeColor(color(0x15171a))
    ctx.move(to: CGPoint(x: 660, y: 470)); ctx.addLine(to: CGPoint(x: 660, y: 770)); ctx.strokePath()
    ctx.restoreGState()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(px: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(px: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try! p.run(); p.waitUntilExit()
guard p.terminationStatus == 0 else { fatalError("iconutil failed") }
try? fm.removeItem(at: iconset)
print("Wrote \(icns.path)")
