#!/usr/bin/env swift
import AppKit
import CoreGraphics

// Draws the WebFind app icon: an indigo-to-violet square with a white
// magnifying glass and a small globe in the lens. The PNG has no alpha
// channel, which iOS app icons require.
//
// Usage: swift scripts/MakeIcon.swift <output.png>

let outputPath = CommandLine.arguments.dropFirst().first ?? "AppIcon-1024.png"
let side = 1024

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: side,
    pixelsHigh: side,
    bitsPerSample: 8,
    samplesPerPixel: 3,
    hasAlpha: false,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fatalError("Cannot create the icon bitmap")
}

guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else {
    fatalError("Cannot create the icon graphics context")
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
let ctx = graphics.cgContext
let size = CGFloat(side)

// Background: indigo at the top-left to violet at the bottom-right.
let space = CGColorSpaceCreateDeviceRGB()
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

ctx.setFillColor(CGColor(colorSpace: space, components: [1, 1, 1, 1])!)
ctx.setStrokeColor(CGColor(colorSpace: space, components: [1, 1, 1, 1])!)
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

NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else {
    fatalError("Cannot encode the icon PNG")
}
try data.write(to: URL(fileURLWithPath: outputPath))
print("Wrote \(outputPath) (\(data.count) bytes)")
