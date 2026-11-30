import AppKit
import CoreGraphics
import Foundation

// Draws the MinaMouse icon with CoreGraphics paths. SF Symbols are not used;
// their license does not allow them in an app icon.
//
// Design (user, 2026-12-01): white tile, a rounded top-view mouse with a white
// fill and a blue gradient outline; the seam and the wheel use the same blue.

struct IconSize {
    var name: String
    var pixels: Int
    var simplified: Bool
}

let sizes = [
    IconSize(name: "icon_16x16.png", pixels: 16, simplified: true),
    IconSize(name: "icon_16x16@2x.png", pixels: 32, simplified: true),
    IconSize(name: "icon_32x32.png", pixels: 32, simplified: true),
    IconSize(name: "icon_32x32@2x.png", pixels: 64, simplified: true),
    IconSize(name: "icon_128x128.png", pixels: 128, simplified: false),
    IconSize(name: "icon_128x128@2x.png", pixels: 256, simplified: false),
    IconSize(name: "icon_256x256.png", pixels: 256, simplified: false),
    IconSize(name: "icon_256x256@2x.png", pixels: 512, simplified: false),
    IconSize(name: "icon_512x512.png", pixels: 512, simplified: false),
    IconSize(name: "icon_512x512@2x.png", pixels: 1024, simplified: false),
]

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    fputs("用法: swift scripts/make_icon.swift <输出目录>\n", stderr)
    exit(1)
}

let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
let iconset = output.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let fileManager = FileManager.default

do {
    if fileManager.fileExists(atPath: iconset.path) {
        try fileManager.removeItem(at: iconset)
    }
    try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)
    for size in sizes {
        let png = try renderIcon(pixels: size.pixels, simplified: size.simplified)
        try png.write(to: iconset.appendingPathComponent(size.name), options: .atomic)
    }
} catch {
    fputs("生成 iconset 失败: \(error.localizedDescription)\n", stderr)
    exit(1)
}

let icns = output.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
do {
    try iconutil.run()
} catch {
    fputs("无法运行 iconutil: \(error.localizedDescription)\n", stderr)
    exit(1)
}
iconutil.waitUntilExit()
if iconutil.terminationStatus != 0 {
    fputs("iconutil 失败，退出码 \(iconutil.terminationStatus)\n", stderr)
    exit(iconutil.terminationStatus)
}

// MARK: - Drawing (1024 × 1024 design units, scaled per size)

/// Blue used for the outline, seam and wheel: light at the top, deep at the
/// bottom. Computed properties, not stored globals: in script mode the
/// top-level code above runs before later globals are initialized.
var blueTop: Int { 0x5AA2FF }
var blueBottom: Int { 0x2D63E0 }

func renderIcon(pixels: Int, simplified: Bool) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: pixels * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw IconError.canvas
    }

    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    // Tile: macOS icon grid, 100 px margin, 824 px rounded square.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Soft drop shadow under the tile, like system icons (large sizes only).
    if !simplified {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x000000, alpha: 0.16))
        context.addPath(tilePath)
        context.setFillColor(rgb(0xFFFFFF))
        context.fillPath()
        context.restoreGState()
    }

    // White tile with a faint top-to-bottom shade so it does not look flat.
    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    try drawVerticalGradient(context, in: tile, top: 0xFFFFFF, bottom: 0xEEF2F7, colorSpace: colorSpace)
    context.restoreGState()

    // Hairline edge so the white tile still reads on a white desktop or window.
    context.saveGState()
    context.addPath(CGPath(
        roundedRect: tile.insetBy(dx: 1, dy: 1),
        cornerWidth: 184,
        cornerHeight: 184,
        transform: nil
    ))
    context.setStrokeColor(rgb(0x000000, alpha: 0.10))
    context.setLineWidth(2)
    context.strokePath()
    context.restoreGState()

    // Outline width: 26 design units at large sizes; at least about 1.5 device
    // pixels at small sizes so the outline does not fade away.
    let outline = min(max(26, 1.5 / scale), 64)

    let body = mouseBodyPath()
    let bounds = body.boundingBoxOfPath.insetBy(dx: -outline, dy: -outline)

    // White fill with a gentle shadow for depth.
    context.saveGState()
    if !simplified {
        context.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0x1E3A8A, alpha: 0.14))
    }
    context.addPath(body)
    context.setFillColor(rgb(0xFFFFFF))
    context.fillPath()
    context.restoreGState()

    // Blue gradient outline: stroke the body, clip to the stroke, fill with the gradient.
    context.saveGState()
    context.addPath(body)
    context.setLineWidth(outline)
    context.setLineJoin(.round)
    context.replacePathWithStrokedPath()
    context.clip()
    try drawVerticalGradient(context, in: bounds, top: blueTop, bottom: blueBottom, colorSpace: colorSpace)
    context.restoreGState()

    // Seam and wheel, in the same gradient. The seam runs from the front edge
    // down to just above the wheel, so the two never overlap.
    let seamWidth = max(outline * 0.55, simplified ? 1.2 / scale : 0)
    let wheelWidth = max(36, simplified ? 2.4 / scale : 0)
    let wheelHeight = wheelWidth * 2.1
    let gap = max(12, simplified ? 0.8 / scale : 0)
    let geometry = MouseGeometry.standard
    let innerTop = geometry.maxY - outline / 2
    let wheelCenterY = geometry.maxY - geometry.height * 0.25
    let wheel = CGRect(
        x: geometry.centerX - wheelWidth / 2,
        y: wheelCenterY - wheelHeight / 2,
        width: wheelWidth,
        height: wheelHeight
    )
    let marks = CGMutablePath()
    marks.addRect(CGRect(
        x: geometry.centerX - seamWidth / 2,
        y: wheel.maxY + gap,
        width: seamWidth,
        height: max(0, innerTop - (wheel.maxY + gap))
    ))
    marks.addRoundedRect(in: wheel, cornerWidth: wheelWidth / 2, cornerHeight: wheelWidth / 2)

    context.saveGState()
    context.addPath(body)
    context.clip()
    context.addPath(marks)
    context.clip()
    try drawVerticalGradient(context, in: bounds, top: blueTop, bottom: blueBottom, colorSpace: colorSpace)
    context.restoreGState()

    guard let image = context.makeImage() else { throw IconError.canvas }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { throw IconError.canvas }
    return png
}

func drawVerticalGradient(
    _ context: CGContext,
    in rect: CGRect,
    top: Int,
    bottom: Int,
    colorSpace: CGColorSpace
) throws {
    guard let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgb(bottom), rgb(top)] as CFArray,
        locations: [0, 1]
    ) else {
        throw IconError.canvas
    }
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.midX, y: rect.minY),
        end: CGPoint(x: rect.midX, y: rect.maxY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

/// Mouse body size and position in design units (CoreGraphics: origin at the bottom).
struct MouseGeometry {
    var centerX: CGFloat
    var minY: CGFloat
    var height: CGFloat
    var halfWidth: CGFloat
    var maxY: CGFloat { minY + height }

    static let standard = MouseGeometry(centerX: 512, minY: 512 - 215, height: 430, halfWidth: 150)
}

/// Top-view mouse: one smooth closed shape of four cubic Béziers, joined at the
/// top, right, bottom and left. At each joint both handles are colinear with
/// the joint, so the outline has no corners.
///
/// The widest point sits 58% of the way down from the top. The front (top) is
/// a little narrower than the back but stays broad and round: its handles use
/// 92% of the half-width with long, square-ish handles, so it reads as a mouse,
/// not an egg.
func mouseBodyPath() -> CGPath {
    let g = MouseGeometry.standard
    let wideY = g.minY + g.height * 0.42
    let top = CGPoint(x: g.centerX, y: g.maxY)
    let right = CGPoint(x: g.centerX + g.halfWidth, y: wideY)
    let bottom = CGPoint(x: g.centerX, y: g.minY)
    let left = CGPoint(x: g.centerX - g.halfWidth, y: wideY)

    // Horizontal handles at the top and bottom, vertical handles at the sides.
    let topHandle = g.halfWidth * 0.92 * 0.78
    let bottomHandle = g.halfWidth * 0.74
    let upperHandle = (g.maxY - wideY) * 0.78
    let lowerHandle = (wideY - g.minY) * 0.70

    let path = CGMutablePath()
    path.move(to: top)
    path.addCurve(
        to: right,
        control1: CGPoint(x: g.centerX + topHandle, y: g.maxY),
        control2: CGPoint(x: right.x, y: wideY + upperHandle)
    )
    path.addCurve(
        to: bottom,
        control1: CGPoint(x: right.x, y: wideY - lowerHandle),
        control2: CGPoint(x: g.centerX + bottomHandle, y: g.minY)
    )
    path.addCurve(
        to: left,
        control1: CGPoint(x: g.centerX - bottomHandle, y: g.minY),
        control2: CGPoint(x: left.x, y: wideY - lowerHandle)
    )
    path.addCurve(
        to: top,
        control1: CGPoint(x: left.x, y: wideY + upperHandle),
        control2: CGPoint(x: g.centerX - topHandle, y: g.maxY)
    )
    path.closeSubpath()
    return path
}

func rgb(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

enum IconError: Error {
    case canvas
}
