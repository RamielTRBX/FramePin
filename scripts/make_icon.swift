import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift make_icon.swift <output-1024.png>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()

guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: cs,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

// CoreGraphics origin is bottom-left; flip to top-left for intuitive layout
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: iconRect, cornerWidth: 185, cornerHeight: 185, transform: nil)

// 1. Subtle drop shadow for macOS icon depth
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 36, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42))
ctx.addPath(squircle)
ctx.setFillColor(CGColor(red: 0.08, green: 0.10, blue: 0.15, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// 2. Clipped Studio Obsidian Gradient Background
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()

let bgColors = [
    CGColor(red: 0.14, green: 0.17, blue: 0.25, alpha: 1.0),
    CGColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1.0)
] as CFArray
if let bgGrad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: 512, y: 100),
        end: CGPoint(x: 512, y: 924),
        options: []
    )
}

// Subtle top ambient blue glow
let glowColors = [
    CGColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 0.26),
    CGColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 0.0)
] as CFArray
if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: 512, y: 260),
        startRadius: 20,
        endCenter: CGPoint(x: 512, y: 360),
        endRadius: 460,
        options: []
    )
}

// 3. Cinema Viewfinder 16:9 Frame Brackets
let frameRect = CGRect(x: 222, y: 274, width: 580, height: 372)
let innerCard = CGPath(roundedRect: frameRect, cornerWidth: 34, cornerHeight: 34, transform: nil)
ctx.addPath(innerCard)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.055))
ctx.fillPath()
ctx.addPath(innerCard)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
ctx.setLineWidth(4)
ctx.strokePath()

// Crisp L-shaped viewfinder corners
let cornerLen: CGFloat = 68
let inset: CGFloat = 24
let vf = frameRect.insetBy(dx: inset, dy: inset)
ctx.setStrokeColor(CGColor(red: 0.92, green: 0.95, blue: 1.0, alpha: 0.90))
ctx.setLineWidth(14)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

func drawCorner(x: CGFloat, y: CGFloat, dx: CGFloat, dy: CGFloat) {
    ctx.beginPath()
    ctx.move(to: CGPoint(x: x + dx * cornerLen, y: y))
    ctx.addLine(to: CGPoint(x: x, y: y))
    ctx.addLine(to: CGPoint(x: x, y: y + dy * cornerLen))
    ctx.strokePath()
}

drawCorner(x: vf.minX, y: vf.minY, dx: 1, dy: 1)
drawCorner(x: vf.maxX, y: vf.minY, dx: -1, dy: 1)
drawCorner(x: vf.minX, y: vf.maxY, dx: 1, dy: -1)
drawCorner(x: vf.maxX, y: vf.maxY, dx: -1, dy: -1)

// 4. Bottom NLE Timeline Bar & Highlighted Range Segment
let trackRect = CGRect(x: 222, y: 716, width: 580, height: 54)
let trackPath = CGPath(roundedRect: trackRect, cornerWidth: 16, cornerHeight: 16, transform: nil)
ctx.addPath(trackPath)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
ctx.fillPath()

let rangeRect = CGRect(x: 410, y: 724, width: 220, height: 38)
let rangePath = CGPath(roundedRect: rangeRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
let rangeColors = [
    CGColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 0.95),
    CGColor(red: 0.25, green: 0.78, blue: 0.98, alpha: 0.95)
] as CFArray
ctx.saveGState()
ctx.addPath(rangePath)
ctx.clip()
if let rg = CGGradient(colorsSpace: cs, colors: rangeColors, locations: [0, 1]) {
    ctx.drawLinearGradient(rg, start: CGPoint(x: 410, y: 743), end: CGPoint(x: 630, y: 743), options: [])
}
ctx.restoreGState()

// 5. Crisp Apple Red NLE Playhead Line
let playheadX: CGFloat = 520
ctx.setStrokeColor(CGColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 0.95))
ctx.setLineWidth(10)
ctx.setLineCap(.round)
ctx.beginPath()
ctx.move(to: CGPoint(x: playheadX, y: 678))
ctx.addLine(to: CGPoint(x: playheadX, y: 786))
ctx.strokePath()

// Playhead cap
let capPath = CGMutablePath()
capPath.move(to: CGPoint(x: playheadX - 24, y: 664))
capPath.addLine(to: CGPoint(x: playheadX + 24, y: 664))
capPath.addLine(to: CGPoint(x: playheadX + 24, y: 684))
capPath.addLine(to: CGPoint(x: playheadX, y: 704))
capPath.addLine(to: CGPoint(x: playheadX - 24, y: 684))
capPath.closeSubpath()
ctx.addPath(capPath)
ctx.setFillColor(CGColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 1.0))
ctx.fillPath()

// 6. Signature Luminous Pin Marker Inside Cinema Frame
let pinCenter = CGPoint(x: 520, y: 452)
let pinRadius: CGFloat = 92

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 32, color: CGColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 0.55))
let pinCircle = CGRect(x: pinCenter.x - pinRadius, y: pinCenter.y - pinRadius, width: pinRadius * 2, height: pinRadius * 2)
ctx.addEllipse(in: pinCircle)
ctx.setFillColor(CGColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 1.0))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addEllipse(in: pinCircle)
ctx.clip()
if let pinGrad = CGGradient(colorsSpace: cs, colors: rangeColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        pinGrad,
        start: CGPoint(x: pinCenter.x - 70, y: pinCenter.y - 90),
        end: CGPoint(x: pinCenter.x + 70, y: pinCenter.y + 90),
        options: []
    )
}
ctx.restoreGState()

// Crisp white border ring & inner dot
ctx.addEllipse(in: pinCircle)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
ctx.setLineWidth(14)
ctx.strokePath()

let dotR: CGFloat = 28
ctx.addEllipse(in: CGRect(x: pinCenter.x - dotR, y: pinCenter.y - dotR, width: dotR * 2, height: dotR * 2))
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.98))
ctx.fillPath()

ctx.restoreGState()

// 7. Outer Glass Rim Highlight
ctx.addPath(squircle)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
ctx.setLineWidth(3)
ctx.strokePath()

guard let cgImage = ctx.makeImage() else {
    fatalError("Failed to create CGImage")
}

let rep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to encode PNG")
}
try pngData.write(to: URL(fileURLWithPath: outputPath))
print("Generated icon PNG: \(outputPath)")
