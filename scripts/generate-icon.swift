#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate-icon.swift <output.icns>\n", stderr)
    exit(2)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("habittoll-icon-\(UUID().uuidString.prefix(8))", isDirectory: true)
let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

defer {
    try? FileManager.default.removeItem(at: tempDir)
}

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data {
    let size = CGFloat(pixelSize)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS icon inset + squircle rounded rect
    let inset = size * 0.08
    let tileRect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let cornerRadius = tileRect.width * 0.225
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Subtle drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.015),
        blur: size * 0.035,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(red: 0.09, green: 0.13, blue: 0.22, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Background deep navy-slate gradient clipped to tile
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.13, green: 0.19, blue: 0.31, alpha: 1.0),
        CGColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1.0)
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
            end: CGPoint(x: tileRect.midX, y: tileRect.minY),
            options: []
        )
    }

    // Subtle top highlight sheen
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
    ctx.setLineWidth(max(1.0, size * 0.012))
    ctx.addPath(tilePath)
    ctx.strokePath()
    ctx.restoreGState()

    // Shield emblem path (centered)
    let cx = size * 0.5
    let topY = size * 0.77
    let shoulderY = size * 0.69
    let midY = size * 0.44
    let bottomY = size * 0.22
    let halfW = size * 0.245

    let shield = CGMutablePath()
    shield.move(to: CGPoint(x: cx, y: topY))
    shield.addLine(to: CGPoint(x: cx + halfW, y: shoulderY))
    shield.addLine(to: CGPoint(x: cx + halfW, y: midY))
    shield.addQuadCurve(
        to: CGPoint(x: cx, y: bottomY),
        control: CGPoint(x: cx + halfW * 0.92, y: size * 0.29)
    )
    shield.addQuadCurve(
        to: CGPoint(x: cx - halfW, y: midY),
        control: CGPoint(x: cx - halfW * 0.92, y: size * 0.29)
    )
    shield.addLine(to: CGPoint(x: cx - halfW, y: shoulderY))
    shield.closeSubpath()

    // Shield soft translucent fill
    ctx.saveGState()
    ctx.addPath(shield)
    ctx.setFillColor(CGColor(red: 0.20, green: 0.80, blue: 0.56, alpha: 0.14))
    ctx.fillPath()

    // Shield crisp border
    ctx.addPath(shield)
    ctx.setStrokeColor(CGColor(red: 0.92, green: 0.96, blue: 1.0, alpha: 0.92))
    ctx.setLineWidth(max(1.2, size * 0.034))
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // Bold emerald checkmark inside shield
    let check = CGMutablePath()
    check.move(to: CGPoint(x: cx - size * 0.105, y: size * 0.495))
    check.addLine(to: CGPoint(x: cx - size * 0.025, y: size * 0.415))
    check.addLine(to: CGPoint(x: cx + size * 0.12, y: size * 0.575))

    ctx.saveGState()
    ctx.addPath(check)
    ctx.setStrokeColor(CGColor(red: 0.22, green: 0.87, blue: 0.60, alpha: 1.0))
    ctx.setLineWidth(max(1.5, size * 0.052))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else {
        fatalError("Failed to make CGImage")
    }
    let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
    bitmapRep.size = NSSize(width: pixelSize, height: pixelSize)
    guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    return pngData
}

let iconSpecs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in iconSpecs {
    let data = renderIcon(pixelSize: spec.pixels)
    try data.write(to: iconsetURL.appendingPathComponent(spec.name))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
try process.run()
process.waitUntilExit()

guard process.terminationStatus == 0 else {
    try? FileManager.default.removeItem(at: tempDir)
    fputs("Error: iconutil exited with status \(process.terminationStatus)\n", stderr)
    exit(1)
}
