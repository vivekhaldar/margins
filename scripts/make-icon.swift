// Generates assets/AppIcon.png, assets/AppIcon.icns, and site/icon.png
// for the Cobalt Accepted-Stroke "M" icon (matching assets/AppIcon.svg).
//   swift scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let outIcns = root.appendingPathComponent("assets/AppIcon.icns")
let outPng = root.appendingPathComponent("assets/AppIcon.png")
let outSiteIcon = root.appendingPathComponent("site/icon.png")
let outIPadIcon = root.appendingPathComponent("MarginsIPad/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let fm = FileManager.default
let temporary = fm.temporaryDirectory.appendingPathComponent("MarginsIcon-\(UUID().uuidString)")
let iconset = temporary.appendingPathComponent("AppIcon.iconset")

func rgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func fillCapsule(
    _ ctx: CGContext,
    x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, r: CGFloat,
    color: CGColor,
    rotationDeg: CGFloat = 0,
    pivotX: CGFloat = 0,
    pivotY: CGFloat = 0
) {
    ctx.saveGState()
    if rotationDeg != 0 {
        ctx.translateBy(x: pivotX, y: pivotY)
        ctx.rotate(by: rotationDeg * .pi / 180.0)
        ctx.translateBy(x: -pivotX, y: -pivotY)
    }
    let path = CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    ctx.addPath(path)
    ctx.setFillColor(color)
    ctx.fillPath()
    ctx.restoreGState()
}

func renderIcon(px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    let graphicsContext = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = graphicsContext.cgContext
    let size = CGFloat(px)
    let unit = size / 1024.0

    // Flip to top-left origin so SVG coordinates map 1:1.
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let squircleRect = CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let cornerRadius = 185.4 * unit
    let squirclePath = CGPath(roundedRect: squircleRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Subtle macOS icon drop shadow (matches standard .icns depth).
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14 * unit),
        blur: 26 * unit,
        color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.24)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(rgb(0x131EC2))
    ctx.fillPath()
    ctx.restoreGState()

    // Cobalt vertical gradient inside the squircle.
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgb(0x2638FF), rgb(0x131EC2)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: size * 0.5, y: squircleRect.minY),
        end: CGPoint(x: size * 0.5, y: squircleRect.maxY),
        options: []
    )

    // Map Concept 5d's 200x200 squircle coordinates (20..220) onto the 824x824 icon tile.
    ctx.saveGState()
    let scale = (824.0 / 200.0) * unit
    ctx.translateBy(x: 100 * unit - 20 * scale, y: 100 * unit - 20 * scale)
    ctx.scaleBy(x: scale, y: scale)

    // Left coral margin pillar.
    fillCapsule(ctx, x: 54, y: 60, w: 24, h: 120, r: 12, color: rgb(0xFF5A4E))
    // Right warm-bone stem.
    fillCapsule(ctx, x: 162, y: 60, w: 24, h: 120, r: 12, color: rgb(0xF1ECE2))
    // Translucent warm-bone descending diagonal.
    fillCapsule(ctx, x: 107, y: 55, w: 24, h: 90, r: 12, color: rgb(0xF1ECE2, alpha: 0.82), rotationDeg: -31.3, pivotX: 119, pivotY: 100)
    // Electric-lime ascending accepted stroke.
    fillCapsule(ctx, x: 143, y: 54, w: 24, h: 92, r: 12, color: rgb(0xD4FF3A), rotationDeg: 34.2, pivotX: 155, pivotY: 100)
    ctx.restoreGState()

    // Crisp inner rim highlight for edge separation in Dark Mode.
    let rimInset = 2.0 * unit
    let rimRect = squircleRect.insetBy(dx: rimInset, dy: rimInset)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: cornerRadius - rimInset, cornerHeight: cornerRadius - rimInset, transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(1.0, 3.0 * unit))
    ctx.strokePath()
    ctx.restoreGState()

    return rep.representation(using: .png, properties: [:])!
}

func renderIPadIcon(px: Int) -> Data {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
    let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    )!
    let size = CGFloat(px)
    let unit = size / 1024.0

    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgb(0x2638FF), rgb(0x131EC2)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: size * 0.5, y: 0),
        end: CGPoint(x: size * 0.5, y: size),
        options: []
    )

    // Full-bleed M glyph matching assets/AppIcon.svg (iPadOS applies its own squircle mask).
    ctx.saveGState()
    let scale = (1024.0 / 200.0) * unit
    ctx.translateBy(x: -20 * scale, y: -20 * scale)
    ctx.scaleBy(x: scale, y: scale)
    fillCapsule(ctx, x: 54, y: 60, w: 24, h: 120, r: 12, color: rgb(0xFF5A4E))
    fillCapsule(ctx, x: 162, y: 60, w: 24, h: 120, r: 12, color: rgb(0xF1ECE2))
    fillCapsule(ctx, x: 107, y: 55, w: 24, h: 90, r: 12, color: rgb(0xF1ECE2, alpha: 0.82), rotationDeg: -31.3, pivotX: 119, pivotY: 100)
    fillCapsule(ctx, x: 143, y: 54, w: 24, h: 92, r: 12, color: rgb(0xD4FF3A), rotationDeg: 34.2, pivotX: 155, pivotY: 100)
    ctx.restoreGState()

    let cgImage = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])!
}

try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: temporary) }
for size in [16, 32, 128, 256, 512] {
    try renderIcon(px: size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try renderIcon(px: size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try renderIcon(px: 1024).write(to: outPng)
try renderIcon(px: 256).write(to: outSiteIcon)
try fm.createDirectory(at: outIPadIcon.deletingLastPathComponent(), withIntermediateDirectories: true)
try renderIPadIcon(px: 1024).write(to: outIPadIcon)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", outIcns.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
    fatalError("iconutil failed with status \(process.terminationStatus)")
}
print("Wrote assets/AppIcon.png, assets/AppIcon.icns, site/icon.png, and MarginsIPad AppIcon.png")
