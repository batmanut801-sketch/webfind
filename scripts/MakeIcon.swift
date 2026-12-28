#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Draws the WebFind app icon: an indigo-to-violet square with a white
// magnifying glass and a small globe in the lens.
//
// Usage: swift scripts/MakeIcon.swift <output.png>
//
// The PNG is written with RGBA bytes where alpha is skipped, so the result has
// no alpha channel. The build workflow also converts the PNG to JPEG and back
// with `sips` and checks that the result has no alpha.

let outputPath = CommandLine.arguments.dropFirst().first ?? "AppIcon-1024.png"
let side = 1024
let size = CGFloat(side)
let space = CGColorSpaceCreateDeviceRGB()

guard let ctx = CGContext(
    data: nil,
    width: side,
    height: side,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: space,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else {
    fatalError("Cannot create the icon bitmap context")
}

// Background: indigo at the top-left to violet at the bottom-right.
let colors = [
    CGColor(colorSpace: space, components: [0.22, 0.20, 0.70, 1.0])!,
    CGColor(colorSpace: space, components: [0.43, 0.24, 0.68, 1.0])!
] as CFArray
if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: size),
        end: CGPoint(x: size, y: 0),
        options: []
    )
}

// A soft brighter glow behind the lens.
if let glow = CGGradient(
    colorsSpace: space,
    colors: [
        CGColor(colorSpace: space, components: [1.0, 1.0, 1.0, 0.16])!,
        CGColor(colorSpace: space, components: [1.0, 1.0, 1.0, 0.0])!
    ] as CFArray,
    locations: [0.0, 1.0]
) {
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: 560, y: 640),
        startRadius: 0,
        endCenter: CGPoint(x: 560, y: 640),
        endRadius: 520,
        options: []
    )
}

let white = CGColor(colorSpace: space, components: [1, 1, 1, 1])!
ctx.setFillColor(white)
ctx.setStrokeColor(white)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

let center = CGPoint(x: 590, y: 610)

// Handle: a thick white line from the lower-left of the lens to the corner.
let handleStart = CGPoint(x: 446, y: 466)
let handleEnd = CGPoint(x: 236, y: 256)
ctx.setLineWidth(84)
ctx.move(to: handleStart)
ctx.addLine(to: handleEnd)
ctx.strokePath()

// Lens ring.
ctx.setLineWidth(48)
ctx.addArc(center: center, radius: 196, startAngle: 0, endAngle: .pi * 2, clockwise: false)
ctx.strokePath()

// Globe inside the lens.
let globeRadius: CGFloat = 132
ctx.setLineWidth(22)
ctx.addArc(center: center, radius: globeRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
ctx.strokePath()

// Vertical ellipse (one pair of meridian lines).
let meridian = CGRect(x: center.x - 58, y: center.y - globeRadius, width: 116, height: globeRadius * 2)
ctx.addEllipse(in: meridian)
ctx.strokePath()

// Horizontal lines: the equator and two shorter latitude lines.
ctx.move(to: CGPoint(x: center.x - globeRadius, y: center.y))
ctx.addLine(to: CGPoint(x: center.x + globeRadius, y: center.y))
ctx.strokePath()

let offset: CGFloat = 58
let chord = sqrt(globeRadius * globeRadius - offset * offset)
for y in [center.y + offset, center.y - offset] {
    ctx.move(to: CGPoint(x: center.x - chord, y: y))
    ctx.addLine(to: CGPoint(x: center.x + chord, y: y))
    ctx.strokePath()
}

guard let image = ctx.makeImage() else {
    fatalError("Cannot make the icon image")
}
let url = URL(fileURLWithPath: outputPath)
guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Cannot create the icon PNG at \(outputPath)")
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else {
    fatalError("Cannot write the icon PNG at \(outputPath)")
}
let bytes = (try? Data(contentsOf: url).count) ?? 0
print("Wrote \(outputPath) (\(bytes) bytes)")
