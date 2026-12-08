// Procedurally renders the Everything for macOS app icon (classic warm orange magnifying glass on a native macOS tile)
// and writes Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift [preview.png]

import AppKit
import SwiftUI

let canvas: CGFloat = 1024
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tileRadius: CGFloat = 186
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func drawIcon(in ctx: CGContext) {
    let squircle = RoundedRectangle(cornerRadius: tileRadius, style: .continuous).path(in: tileRect).cgPath

    // Soft macOS contact shadow under the squircle tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x1A1410, 0.24))
    ctx.addPath(squircle)
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    // Clean warm-white macOS utility tile so the orange Everything lens pops in Light & Dark Dock.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let tileGrad = CGGradient(
        colorsSpace: sRGB,
        colors: [rgb(0xFFFFFF), rgb(0xFFFBF5), rgb(0xF5EFE6)] as CFArray,
        locations: [0.0, 0.62, 1.0]
    )!
    ctx.drawLinearGradient(
        tileGrad,
        start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
        end: CGPoint(x: tileRect.midX, y: tileRect.minY),
        options: []
    )

    // Subtle warm ambient halo behind the orange magnifying glass.
    let halo = CGGradient(
        colorsSpace: sRGB,
        colors: [rgb(0xFF9F0A, 0.16), rgb(0xFF9F0A, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        halo,
        startCenter: CGPoint(x: 460, y: 565),
        startRadius: 40,
        endCenter: CGPoint(x: 460, y: 565),
        endRadius: 360,
        options: []
    )

    // Classic Everything orange magnifying glass geometry.
    let lensCenter = CGPoint(x: 446, y: 582)
    let outerR: CGFloat = 224
    let ringWidth: CGFloat = 54
    let innerR: CGFloat = outerR - ringWidth
    let angle: CGFloat = -CGFloat.pi / 4

    // Orange metallic-glass handle extending toward bottom-right with smooth rounded cap.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 26, color: rgb(0xC2410C, 0.34))
    let handleStart = CGPoint(
        x: lensCenter.x + cos(angle) * (outerR - 18),
        y: lensCenter.y + sin(angle) * (outerR - 18)
    )
    let handleEnd = CGPoint(
        x: lensCenter.x + cos(angle) * (outerR + 206),
        y: lensCenter.y + sin(angle) * (outerR + 206)
    )
    let handleLine = CGMutablePath()
    handleLine.move(to: handleStart)
    handleLine.addLine(to: handleEnd)
    let handleShape = handleLine.copy(strokingWithWidth: 74, lineCap: .round, lineJoin: .round, miterLimit: 4)
    ctx.addPath(handleShape)
    ctx.clip()

    // Gradient perpendicular across the handle for crisp cylindrical volume.
    let perpX = -sin(angle) * 44
    let perpY = cos(angle) * 44
    let handleMid = CGPoint(x: (handleStart.x + handleEnd.x) / 2, y: (handleStart.y + handleEnd.y) / 2)
    let handleGrad = CGGradient(
        colorsSpace: sRGB,
        colors: [rgb(0xFDE047), rgb(0xFF9F0A), rgb(0xF97316), rgb(0xC2410C)] as CFArray,
        locations: [0.0, 0.25, 0.65, 1.0]
    )!
    ctx.drawLinearGradient(
        handleGrad,
        start: CGPoint(x: handleMid.x + perpX, y: handleMid.y + perpY),
        end: CGPoint(x: handleMid.x - perpX, y: handleMid.y - perpY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // Crisp darker collar ring where the handle meets the lens bezel.
    ctx.saveGState()
    let collarStart = CGPoint(
        x: lensCenter.x + cos(angle) * (outerR - 4),
        y: lensCenter.y + sin(angle) * (outerR - 4)
    )
    let collarEnd = CGPoint(
        x: lensCenter.x + cos(angle) * (outerR + 34),
        y: lensCenter.y + sin(angle) * (outerR + 34)
    )
    let collarLine = CGMutablePath()
    collarLine.move(to: collarStart)
    collarLine.addLine(to: collarEnd)
    ctx.addPath(collarLine.copy(strokingWithWidth: 78, lineCap: .butt, lineJoin: .miter, miterLimit: 4))
    ctx.setFillColor(rgb(0xB45309, 0.22))
    ctx.fillPath()
    ctx.restoreGState()

    // Crystal-clear tinted glass lens interior (classic Everything bright glass look).
    ctx.saveGState()
    let innerCircle = CGPath(ellipseIn: CGRect(x: lensCenter.x - innerR, y: lensCenter.y - innerR, width: innerR * 2, height: innerR * 2), transform: nil)
    ctx.addPath(innerCircle)
    ctx.clip()

    let glassFill = CGGradient(
        colorsSpace: sRGB,
        colors: [rgb(0xFFFFFF, 0.96), rgb(0xFFF7ED, 0.92), rgb(0xFFEDD5, 0.95)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        glassFill,
        start: CGPoint(x: lensCenter.x - 80, y: lensCenter.y + innerR),
        end: CGPoint(x: lensCenter.x + 90, y: lensCenter.y - innerR),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Classic curved glossy glass highlight inside the top-left of the lens.
    ctx.setFillColor(rgb(0xFFFFFF, 0.78))
    ctx.fillEllipse(in: CGRect(x: lensCenter.x - innerR * 0.78, y: lensCenter.y + innerR * 0.14, width: innerR * 1.48, height: innerR * 0.86))

    // Subtle inner rim depth shadow inside the glass.
    ctx.addPath(innerCircle)
    ctx.setStrokeColor(rgb(0xEA580C, 0.22))
    ctx.setLineWidth(14)
    ctx.strokePath()
    ctx.restoreGState()

    // Signature vibrant orange outer bezel ring.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgb(0xC2410C, 0.36))
    let ringCenterPath = CGMutablePath()
    ringCenterPath.addArc(center: lensCenter, radius: outerR - ringWidth / 2, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    let ringShape = ringCenterPath.copy(strokingWithWidth: ringWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)
    ctx.addPath(ringShape)
    ctx.clip()

    let ringGrad = CGGradient(
        colorsSpace: sRGB,
        colors: [rgb(0xFBBF24), rgb(0xFF9500), rgb(0xF97316), rgb(0xDC2626)] as CFArray,
        locations: [0.0, 0.32, 0.72, 1.0]
    )!
    ctx.drawLinearGradient(
        ringGrad,
        start: CGPoint(x: lensCenter.x - outerR * 0.75, y: lensCenter.y + outerR * 0.85),
        end: CGPoint(x: lensCenter.x + outerR * 0.75, y: lensCenter.y - outerR * 0.85),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Crisp specular arc on top-left of the orange bezel.
    ctx.addArc(center: lensCenter, radius: outerR - ringWidth * 0.30, startAngle: .pi * 0.52, endAngle: .pi * 0.96, clockwise: false)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.55))
    ctx.setLineWidth(10)
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState() // end squircle clip

    // Subtle hairline border so the white tile stays crisp on light wallpapers.
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgb(0x1A1410, 0.08))
    ctx.setLineWidth(2.5)
    ctx.strokePath()
}

func render(size: Int) -> Data {
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    drawIcon(in: ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

if CommandLine.arguments.count > 1 {
    let out = URL(fileURLWithPath: CommandLine.arguments[1])
    try render(size: Int(canvas)).write(to: out)
    exit(0)
}

let iconSrcDir = root.appendingPathComponent("Resources/icon-src")
try fm.createDirectory(at: iconSrcDir, withIntermediateDirectories: true)
try? fm.removeItem(at: iconSrcDir.appendingPathComponent("mac-everything-icon-1024.png"))
try render(size: Int(canvas)).write(to: iconSrcDir.appendingPathComponent("everything-icon-1024.png"))

let iconset = fm.temporaryDirectory.appendingPathComponent("Everything-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }
for (name, size) in [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
] {
    try render(size: size).write(to: iconset.appendingPathComponent(name))
}

let icns = root.appendingPathComponent("Resources/AppIcon.icns")
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
    fputs("iconutil failed\n", stderr)
    exit(1)
}
print("Generated \(icns.path)")
