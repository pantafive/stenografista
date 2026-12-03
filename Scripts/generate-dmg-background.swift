#!/usr/bin/env swift

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: \(args[0]) <output.png> [width] [height]\n", stderr)
    exit(1)
}

let outputPath = args[1]
let width = args.count > 2 ? Int(args[2]) ?? 660 : 660
let height = args.count > 3 ? Int(args[3]) ?? 440 : 440
let scale = 2
let pxW = width * scale
let pxH = height * scale

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil, width: pxW, height: pxH,
    bitsPerComponent: 8, bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
let w = CGFloat(width)
let h = CGFloat(height)

ctx.translateBy(x: 0, y: h)
ctx.scaleBy(x: 1, y: -1)

let gradientColors = [
    CGColor(red: 0.039, green: 0.039, blue: 0.043, alpha: 1.0),
    CGColor(red: 0.055, green: 0.055, blue: 0.063, alpha: 1.0),
    CGColor(red: 0.039, green: 0.039, blue: 0.043, alpha: 1.0)
] as CFArray
if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: [0.0, 0.5, 1.0]) {
    ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
}

ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.018))
ctx.setLineWidth(0.5)
let gridSpacing: CGFloat = 30
var gx: CGFloat = 0
while gx < w { ctx.move(to: CGPoint(x: gx, y: 0)); ctx.addLine(to: CGPoint(x: gx, y: h)); gx += gridSpacing }
var gy: CGFloat = 0
while gy < h { ctx.move(to: CGPoint(x: 0, y: gy)); ctx.addLine(to: CGPoint(x: w, y: gy)); gy += gridSpacing }
ctx.strokePath()

let glowCenter = CGPoint(x: w / 2, y: h / 2 - 10)
let glowColors = [
    CGColor(red: 1.0, green: 0.31, blue: 0.545, alpha: 0.10),
    CGColor(red: 1.0, green: 0.31, blue: 0.545, alpha: 0.0)
] as CFArray
if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(glowGrad, startCenter: glowCenter, startRadius: 0,
                           endCenter: glowCenter, endRadius: 200, options: [])
}

let circleColor = CGColor(red: 1.0, green: 0.31, blue: 0.545, alpha: 0.04)
ctx.setFillColor(circleColor)
ctx.fillEllipse(in: CGRect(x: -40, y: -40, width: 200, height: 200))
ctx.fillEllipse(in: CGRect(x: w - 120, y: h - 120, width: 180, height: 180))

func drawText(
    _ text: String, at point: CGPoint,
    fontSize: CGFloat, color: CGColor,
    bold: Bool = false, tracking: CGFloat = 0
) {
    let fontName = bold ? "HelveticaNeue-Medium" : "HelveticaNeue-Light"
    let font = CTFontCreateWithName(fontName as CFString, fontSize, nil)

    var attrs: [CFString: Any] = [
        kCTFontAttributeName: font,
        kCTForegroundColorAttributeName: color
    ]
    if tracking != 0 { attrs[kCTKernAttributeName] = tracking }

    // CFAttributedStringCreate returns non-nil for valid CFString and CFDictionary
    // swiftlint:disable:next force_unwrapping
    let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
    let line = CTLineCreateWithAttributedString(attrStr)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

    ctx.saveGState()
    ctx.translateBy(x: point.x, y: point.y)
    ctx.scaleBy(x: 1, y: -1)
    ctx.textPosition = CGPoint(x: -bounds.width / 2, y: -bounds.height / 2)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

let arrowY: CGFloat = h / 2 + 5
let arrowStartX: CGFloat = 230
let arrowEndX: CGFloat = 430
let arrowHeadLen: CGFloat = 16
let arrowColor = CGColor(red: 1.0, green: 0.31, blue: 0.545, alpha: 0.30)

ctx.setStrokeColor(arrowColor)
ctx.setLineWidth(2.0)
ctx.setLineDash(phase: 0, lengths: [8, 6])
ctx.move(to: CGPoint(x: arrowStartX, y: arrowY))
ctx.addLine(to: CGPoint(x: arrowEndX - arrowHeadLen, y: arrowY))
ctx.strokePath()

ctx.setLineDash(phase: 0, lengths: [])
ctx.setFillColor(arrowColor)
ctx.move(to: CGPoint(x: arrowEndX, y: arrowY))
ctx.addLine(to: CGPoint(x: arrowEndX - arrowHeadLen, y: arrowY - 8))
ctx.addLine(to: CGPoint(x: arrowEndX - arrowHeadLen, y: arrowY + 8))
ctx.closePath()
ctx.fillPath()

let logoPath = "Resources/dmg-logo.png"
if FileManager.default.fileExists(atPath: logoPath),
   let logoURL = CFURLCreateWithFileSystemPath(nil, logoPath as CFString, .cfurlposixPathStyle, false),
   let logoSource = CGImageSourceCreateWithURL(logoURL, nil),
   let logoImage = CGImageSourceCreateImageAtIndex(logoSource, 0, nil) {
    let logoH: CGFloat = 64
    let logoW = logoH * CGFloat(logoImage.width) / CGFloat(logoImage.height)
    let logoX = (w - logoW) / 2
    let logoY: CGFloat = 18
    ctx.saveGState()
    ctx.translateBy(x: 0, y: logoY + logoH)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(logoImage, in: CGRect(x: logoX, y: 0, width: logoW, height: logoH))
    ctx.restoreGState()
}

drawText("Stenografista",
    at: CGPoint(x: w / 2, y: 95),
    fontSize: 26, color: CGColor(red: 0.91, green: 0.91, blue: 0.93, alpha: 0.9),
    bold: true, tracking: 2.0)

drawText("Drag to Applications to install",
    at: CGPoint(x: w / 2, y: h - 48),
    fontSize: 14, color: CGColor(red: 0.66, green: 0.66, blue: 0.68, alpha: 0.55),
    tracking: 1.0)

guard let image = ctx.makeImage() else {
    fputs("Failed to create image\n", stderr); exit(1)
}

let url = URL(fileURLWithPath: outputPath) as CFURL
guard let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
    fputs("Failed to create image destination\n", stderr); exit(1)
}

let properties: [CFString: Any] = [
    kCGImagePropertyDPIWidth: 144,
    kCGImagePropertyDPIHeight: 144
]
CGImageDestinationAddImage(dest, image, properties as CFDictionary)
guard CGImageDestinationFinalize(dest) else {
    fputs("Failed to write PNG\n", stderr); exit(1)
}

print("Generated: \(outputPath) (\(pxW)x\(pxH)px @2x)")
