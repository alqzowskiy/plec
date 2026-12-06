import AppKit
import CoreGraphics
import Foundation

let canvas: CGFloat = 1024
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tileRadius: CGFloat = 186

struct LogoShape {
    let points: [CGPoint]
    let fill: CGColor
}

struct Logo {
    let viewBox: CGSize
    let background: CGColor
    let shapes: [LogoShape]
}

enum LogoFailure: Error {
    case unreadable(String)
}

func color(named name: String) -> CGColor? {
    switch name.lowercased() {
    case "white": return CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    case "black": return CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    default: break
    }
    guard name.hasPrefix("#"), name.count == 7, let value = UInt32(name.dropFirst(), radix: 16) else {
        return nil
    }
    return CGColor(
        srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
        green: CGFloat((value >> 8) & 0xFF) / 255,
        blue: CGFloat(value & 0xFF) / 255,
        alpha: 1
    )
}

func attribute(_ name: String, in element: String) -> String? {
    guard let start = element.range(of: " \(name)=\"") else {
        return nil
    }
    let rest = element[start.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else {
        return nil
    }
    return String(rest[..<end])
}

func elements(named name: String, in svg: String) -> [String] {
    svg.components(separatedBy: "<\(name)").dropFirst().compactMap { piece in
        piece.firstIndex(of: ">").map { " " + String(piece[..<$0]) }
    }
}

func polygonPoints(fromPathData data: String) throws -> [CGPoint] {
    let numbers = data
        .split(whereSeparator: { "MLZ, ".contains($0) })
        .compactMap { Double($0) }
    let usesOnlyStraightLines = data.allSatisfy { character in
        character.isNumber || "MLZ., -".contains(character)
    }
    guard usesOnlyStraightLines, numbers.count >= 6, numbers.count.isMultiple(of: 2) else {
        throw LogoFailure.unreadable("only absolute straight-line paths are supported")
    }
    return stride(from: 0, to: numbers.count, by: 2).map { index in
        CGPoint(x: numbers[index], y: numbers[index + 1])
    }
}

func loadLogo(from file: URL) throws -> Logo {
    let svg = try String(contentsOf: file, encoding: .utf8)
    guard let root = elements(named: "svg", in: svg).first,
        let box = attribute("viewBox", in: root)?.split(separator: " ").compactMap({ Double($0) }),
        box.count == 4
    else {
        throw LogoFailure.unreadable("the logo has no viewBox")
    }
    let background = elements(named: "rect", in: svg).first
        .flatMap { attribute("fill", in: $0) }
        .flatMap(color(named:))
    let shapes = try elements(named: "path", in: svg).map { element in
        guard let data = attribute("d", in: element),
            let fill = attribute("fill", in: element).flatMap(color(named:))
        else {
            throw LogoFailure.unreadable("a path lacks its outline or fill")
        }
        return LogoShape(points: try polygonPoints(fromPathData: data), fill: fill)
    }
    guard !shapes.isEmpty else {
        throw LogoFailure.unreadable("the logo has no shapes")
    }
    return Logo(
        viewBox: CGSize(width: box[2], height: box[3]),
        background: background ?? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
        shapes: shapes
    )
}

func drawLogo(_ logo: Logo, in context: CGContext) {
    let tile = CGPath(
        roundedRect: tileRect,
        cornerWidth: tileRadius,
        cornerHeight: tileRadius,
        transform: nil
    )
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -12),
        blur: 30,
        color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35)
    )
    context.addPath(tile)
    context.setFillColor(logo.background)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()
    let scale = tileRect.width / logo.viewBox.width
    for shape in logo.shapes {
        context.beginPath()
        for (index, point) in shape.points.enumerated() {
            let placed = CGPoint(
                x: tileRect.minX + point.x * scale,
                y: tileRect.maxY - point.y * scale
            )
            if index == 0 {
                context.move(to: placed)
            } else {
                context.addLine(to: placed)
            }
        }
        context.closePath()
        context.setFillColor(shape.fill)
        context.fillPath()
    }
    context.addPath(tile)
    context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10))
    context.setLineWidth(4)
    context.strokePath()
    context.restoreGState()
}

func renderIcon(_ logo: Logo, pixels: Int) -> Data? {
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
    drawLogo(logo, in: context)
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

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(
        Data("usage: render-app-icon.swift <logo.svg> <AppIcon.appiconset>\n".utf8)
    )
    exit(2)
}
let logo = try loadLogo(from: URL(fileURLWithPath: CommandLine.arguments[1]))
let outputFolder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
for slot in slots {
    guard let png = renderIcon(logo, pixels: slot.pixels) else {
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
