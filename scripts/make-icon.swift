#!/usr/bin/env swift

// Renders the app icon from code so the artwork lives in the repository as a
// diff-able source rather than as an opaque binary. Produces
// Packaging/AppIcon.iconset (every size macOS asks for), Packaging/AppIcon.icns,
// and Docs/icon.png for the README.
//
//     swift scripts/make-icon.swift
//
// The mark is a miniature treemap — one big block and its smaller neighbours,
// a compact picture of disk usage. The geometry is shared with the in-app
// `TreemapMarkGeometry` (Sources/SpaceHog/Components.swift); if one changes,
// change the other, or the Dock icon and the sidebar badge stop matching.

import AppKit
import CoreGraphics
import Foundation

// MARK: - Geometry, as fractions of the canvas side

/// Apple's macOS icon grid: the rounded plate is 824 pt inside a 1024 pt canvas.
private let plateInset = 100.0 / 1024.0
private let plateCornerRadius = 185.0 / 1024.0

/// The mark's blocks in unit coordinates (y down), with their emphasis —
/// mirrors `TreemapMarkGeometry.blocks`.
private let markBlocks: [(rect: CGRect, emphasis: Double)] = [
    (CGRect(x: 0, y: 0, width: 0.615, height: 0.655), 1.0),
    (CGRect(x: 0.655, y: 0, width: 0.345, height: 0.415), 0.34),
    (CGRect(x: 0.655, y: 0.455, width: 0.345, height: 0.545), 0.72),
    (CGRect(x: 0, y: 0.695, width: 0.615, height: 0.305), 0.52)
]
/// How far the mark sits inside the plate, as a fraction of the plate side.
private let markInset = 0.215
private let blockCornerRadius = 0.030

private let brandTop = CGColor(red: 0.424, green: 0.537, blue: 1.000, alpha: 1)      // #6C89FF
private let brandBottom = CGColor(red: 0.239, green: 0.357, blue: 0.933, alpha: 1)   // #3D5BEE

// MARK: - Drawing

private func drawIcon(in context: CGContext, side: CGFloat) {
    func scaled(_ value: Double) -> CGFloat { CGFloat(value) * side }

    context.setAllowsAntialiasing(true)
    context.interpolationQuality = .high
    context.clear(CGRect(x: 0, y: 0, width: side, height: side))

    let plateRect = CGRect(
        x: scaled(plateInset),
        y: scaled(plateInset),
        width: side - scaled(plateInset) * 2,
        height: side - scaled(plateInset) * 2
    )
    let plate = CGPath(
        roundedRect: plateRect,
        cornerWidth: scaled(plateCornerRadius),
        cornerHeight: scaled(plateCornerRadius),
        transform: nil
    )

    // No baked drop shadow: it lands on transparent pixels outside the plate,
    // so it reads as a dirty grey rim wherever the icon sits on a dark
    // background. Depth comes from the gradient and the wedge instead.
    //
    // Brand gradient plate.
    context.saveGState()
    context.addPath(plate)
    context.clip()
    if let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [brandTop, brandBottom] as CFArray,
        locations: [0, 1]
    ) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: plateRect.minX, y: plateRect.maxY),
            end: CGPoint(x: plateRect.maxX, y: plateRect.minY),
            options: []
        )
    }
    // A single diagonal sheen keeps the plate from reading as flat vinyl.
    if let sheen = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.16),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0)
        ] as CFArray,
        locations: [0, 1]
    ) {
        context.drawLinearGradient(
            sheen,
            start: CGPoint(x: plateRect.minX, y: plateRect.maxY),
            end: CGPoint(x: plateRect.midX, y: plateRect.midY),
            options: []
        )
    }
    context.restoreGState()

    // The mark. Unit coordinates are y-down (matching the in-app SwiftUI
    // Canvas); CGContext is y-up, so each block's y is flipped here.
    let markSide = plateRect.width * (1 - markInset * 2)
    let markOrigin = CGPoint(
        x: plateRect.minX + plateRect.width * markInset,
        y: plateRect.minY + plateRect.height * markInset
    )

    func blockPath(_ rect: CGRect) -> CGPath {
        let flippedY = 1 - rect.maxY
        return CGPath(
            roundedRect: CGRect(
                x: markOrigin.x + rect.minX * markSide,
                y: markOrigin.y + flippedY * markSide,
                width: rect.width * markSide,
                height: rect.height * markSide
            ),
            cornerWidth: scaled(blockCornerRadius),
            cornerHeight: scaled(blockCornerRadius),
            transform: nil
        )
    }

    for block in markBlocks where block.emphasis < 1 {
        context.addPath(blockPath(block.rect))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.30 + block.emphasis * 0.70))
        context.fillPath()
    }

    // The big chunk carries the only shadow, which is what makes it read as
    // sitting proud of the rest.
    if let big = markBlocks.first(where: { $0.emphasis >= 1 }) {
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -scaled(0.006)),
            blur: scaled(0.022),
            color: CGColor(red: 0.06, green: 0.10, blue: 0.32, alpha: 0.34)
        )
        context.addPath(blockPath(big.rect))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fillPath()
        context.restoreGState()
    }
}

private func renderPNG(side: Int) -> Data {
    guard let context = CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Could not create a \(side)×\(side) bitmap context")
    }
    drawIcon(in: context, side: CGFloat(side))
    guard let image = context.makeImage() else { fatalError("Could not render \(side)px") }
    let representation = NSBitmapImageRep(cgImage: image)
    representation.size = NSSize(width: side, height: side)
    guard let data = representation.representation(using: .png, properties: [:]) else {
        fatalError("Could not encode \(side)px as PNG")
    }
    return data
}

// MARK: - Output

private let projectDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
private let packagingDirectory = projectDirectory.appendingPathComponent("Packaging", isDirectory: true)
private let iconsetDirectory = packagingDirectory.appendingPathComponent("AppIcon.iconset", isDirectory: true)
private let docsDirectory = projectDirectory.appendingPathComponent("Docs", isDirectory: true)

private let fileManager = FileManager.default
try? fileManager.removeItem(at: iconsetDirectory)
try fileManager.createDirectory(at: iconsetDirectory, withIntermediateDirectories: true)
try fileManager.createDirectory(at: docsDirectory, withIntermediateDirectories: true)

/// (point size, scale) pairs `iconutil` expects in an `.iconset`.
private let variants: [(points: Int, scale: Int)] = [
    (16, 1), (16, 2),
    (32, 1), (32, 2),
    (128, 1), (128, 2),
    (256, 1), (256, 2),
    (512, 1), (512, 2)
]

for variant in variants {
    let pixels = variant.points * variant.scale
    let suffix = variant.scale == 1 ? "" : "@\(variant.scale)x"
    let name = "icon_\(variant.points)x\(variant.points)\(suffix).png"
    try renderPNG(side: pixels).write(to: iconsetDirectory.appendingPathComponent(name))
}

try renderPNG(side: 1_024).write(to: docsDirectory.appendingPathComponent("icon.png"))

private let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = [
    "--convert", "icns",
    "--output", packagingDirectory.appendingPathComponent("AppIcon.icns").path,
    iconsetDirectory.path
]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write(Data("iconutil failed\n".utf8))
    exit(1)
}

print("Wrote Packaging/AppIcon.icns, Packaging/AppIcon.iconset, Docs/icon.png")
