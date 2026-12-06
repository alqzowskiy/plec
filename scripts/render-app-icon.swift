import AppKit
import CoreGraphics
import Foundation

let canvas: CGFloat = 1024
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tileRadius: CGFloat = 186

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func point(_ x: CGFloat, _ yFromTop: CGFloat) -> CGPoint {
    CGPoint(x: x, y: canvas - yFromTop)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: colors as CFArray,
        locations: locations
    )!
}

let prismApex = point(470, 262)
let prismLeft = point(278, 694)
let prismRight = point(662, 694)
let beamStart = point(176, 574)
let beamEntry = point(388, 506)
let rayWidth: CGFloat = 34
let rays: [(start: CGPoint, end: CGPoint, hex: UInt32)] = [
    (point(548, 462), point(836, 356), 0x3D74C7),
    (point(560, 490), point(848, 452), 0x3A9468),
    (point(572, 518), point(848, 552), 0xCF7F2E),
    (point(584, 546), point(836, 650), 0x7C5BC2),
]

func drawTileBackground(in context: CGContext, tile: CGPath) {
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -12),
        blur: 30,
        color: color(0x1B1E2B, alpha: 0.30)
    )
    context.addPath(tile)
    context.setFillColor(color(0xF4F5F9))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()
    context.drawLinearGradient(
        gradient([color(0xFFFFFF), color(0xF3F4F9), color(0xE2E4EE)], [0, 0.5, 1]),
        start: point(512, 100),
        end: point(512, 924),
        options: []
    )
    context.restoreGState()
}

func drawRays(in context: CGContext) {
    context.saveGState()
    context.setLineWidth(rayWidth)
    context.setLineCap(.round)
    for ray in rays {
        context.setStrokeColor(color(ray.hex))
        context.move(to: ray.start)
        context.addLine(to: ray.end)
        context.strokePath()
    }
    context.restoreGState()
}

func drawIncomingBeam(in context: CGContext) {
    context.saveGState()
    context.setStrokeColor(color(0x2C2F3D))
    context.setLineWidth(rayWidth)
    context.setLineCap(.round)
    context.move(to: beamStart)
    context.addLine(to: beamEntry)
    context.strokePath()
    context.restoreGState()
}

func midpoint(_ first: CGPoint, _ second: CGPoint) -> CGPoint {
    CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
}

func prismPath() -> CGPath {
    let cornerRadius: CGFloat = 34
    let path = CGMutablePath()
    path.move(to: midpoint(prismApex, prismLeft))
    path.addArc(tangent1End: prismLeft, tangent2End: prismRight, radius: cornerRadius)
    path.addArc(tangent1End: prismRight, tangent2End: prismApex, radius: cornerRadius)
    path.addArc(tangent1End: prismApex, tangent2End: prismLeft, radius: cornerRadius)
    path.closeSubpath()
    return path
}

func drawPrism(in context: CGContext) {
    let prism = prismPath()
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -18),
        blur: 38,
        color: color(0x2A3566, alpha: 0.36)
    )
    context.addPath(prism)
    context.setFillColor(color(0xB9C3E6))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(prism)
    context.clip()
    context.drawLinearGradient(
        gradient([color(0xF2F5FF), color(0xC6D0F0), color(0x8F9ED3)], [0, 0.5, 1]),
        start: point(360, 300),
        end: point(600, 700),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    context.beginPath()
    context.move(to: prismApex)
    context.addLine(to: prismLeft)
    context.addLine(to: CGPoint(x: prismLeft.x + 62, y: prismLeft.y))
    context.closePath()
    context.setFillColor(color(0xFFFFFF, alpha: 0.40))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(prism)
    context.setStrokeColor(color(0xFFFFFF, alpha: 0.75))
    context.setLineWidth(5)
    context.strokePath()
    context.restoreGState()
}

func drawTileHighlight(in context: CGContext, tile: CGPath) {
    context.saveGState()
    context.addPath(tile)
    context.clip()
    context.addPath(tile)
    context.setStrokeColor(color(0x1B1E2B, alpha: 0.10))
    context.setLineWidth(4)
    context.strokePath()
    context.restoreGState()
}

func renderIcon(pixels: Int) -> Data? {
    guard
        let context = CGContext(
            data: nil,
            width: pixels,
            height: pixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        return nil
    }
    let scale = CGFloat(pixels) / canvas
    context.scaleBy(x: scale, y: scale)
    context.interpolationQuality = .high
    let tile = CGPath(
        roundedRect: tileRect,
        cornerWidth: tileRadius,
        cornerHeight: tileRadius,
        transform: nil
    )
    drawTileBackground(in: context, tile: tile)
    context.saveGState()
    context.addPath(tile)
    context.clip()
    drawRays(in: context)
    drawIncomingBeam(in: context)
    drawPrism(in: context)
    context.restoreGState()
    drawTileHighlight(in: context, tile: tile)
    guard let image = context.makeImage() else {
        return nil
    }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

struct IconSlot {
    let points: Int
    let scale: Int

    var pixels: Int {
        points * scale
    }

    var fileName: String {
        scale == 1 ? "icon_\(points).png" : "icon_\(points)@\(scale)x.png"
    }

    var manifestEntry: [String: String] {
        [
            "idiom": "mac",
            "scale": "\(scale)x",
            "size": "\(points)x\(points)",
            "filename": fileName,
        ]
    }
}

let slots = [16, 32, 128, 256, 512].flatMap { points in
    [IconSlot(points: points, scale: 1), IconSlot(points: points, scale: 2)]
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: render-app-icon.swift <AppIcon.appiconset>\n".utf8))
    exit(2)
}
let outputFolder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
for slot in slots {
    guard let png = renderIcon(pixels: slot.pixels) else {
        FileHandle.standardError.write(Data("cannot render \(slot.fileName)\n".utf8))
        exit(1)
    }
    try png.write(to: outputFolder.appending(path: slot.fileName))
}
let manifest: [String: Any] = [
    "images": slots.map(\.manifestEntry),
    "info": ["author": "xcode", "version": 1],
]
let manifestData = try JSONSerialization.data(
    withJSONObject: manifest,
    options: [.prettyPrinted, .sortedKeys]
)
try manifestData.write(to: outputFolder.appending(path: "Contents.json"))
print("rendered \(slots.count) icon images into \(outputFolder.path)")
