import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: make_icon <out-dir>\n".utf8))
    exit(1)
}

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

func makeImage(_ size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }

    let inset = size * 0.045
    let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = size * 0.225

    let background = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    if let context = NSGraphicsContext.current?.cgContext {
        context.saveGState()
        context.setShadow(offset: .zero, blur: size * 0.05, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        NSColor(calibratedRed: 0.04, green: 0.08, blue: 0.09, alpha: 1).setFill()
        background.fill()
        context.restoreGState()
    }

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.12, green: 0.18, blue: 0.23, alpha: 1),
        NSColor(calibratedRed: 0.04, green: 0.11, blue: 0.12, alpha: 1)
    ])
    gradient?.draw(in: background, angle: -90)

    NSColor.white.withAlphaComponent(0.10).setStroke()
    background.lineWidth = max(1, size * 0.004)
    background.stroke()

    let rows: [(CGFloat, NSColor)] = [
        (0.615, NSColor(calibratedRed: 0.20, green: 0.83, blue: 0.60, alpha: 1)),
        (0.455, NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.24, alpha: 1)),
        (0.295, NSColor(calibratedRed: 0.97, green: 0.44, blue: 0.42, alpha: 1))
    ]

    for (y, color) in rows {
        let rowRect = NSRect(
            x: size * 0.185,
            y: size * y,
            width: size * 0.63,
            height: size * 0.105
        )
        let rowPath = NSBezierPath(roundedRect: rowRect, xRadius: size * 0.032, yRadius: size * 0.032)
        NSColor.white.withAlphaComponent(0.075).setFill()
        rowPath.fill()
        NSColor.white.withAlphaComponent(0.06).setStroke()
        rowPath.lineWidth = max(0.5, size * 0.002)
        rowPath.stroke()

        let dotSize = size * 0.040
        let dotRect = NSRect(
            x: rowRect.minX + size * 0.035,
            y: rowRect.midY - dotSize / 2,
            width: dotSize,
            height: dotSize
        )
        color.setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        let barX = dotRect.maxX + size * 0.032
        NSColor.white.withAlphaComponent(0.40).setFill()
        let bar1 = NSRect(
            x: barX,
            y: rowRect.midY + size * 0.010,
            width: size * 0.25,
            height: size * 0.020
        )
        NSBezierPath(roundedRect: bar1, xRadius: size * 0.010, yRadius: size * 0.010).fill()

        NSColor.white.withAlphaComponent(0.16).setFill()
        let bar2 = NSRect(
            x: barX,
            y: rowRect.midY - size * 0.030,
            width: size * 0.16,
            height: size * 0.016
        )
        NSBezierPath(roundedRect: bar2, xRadius: size * 0.008, yRadius: size * 0.008).fill()
    }

    return image
}

func savePNG(pixelSize: Int, name: String) {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        FileHandle.standardError.write(Data("无法创建位图：\(name)\n".utf8))
        exit(1)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let image = makeImage(CGFloat(pixelSize))
    image.draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    NSGraphicsContext.restoreGraphicsState()

    guard let data = rep.representation(using: .png, properties: [:]) else {
        FileHandle.standardError.write(Data("无法生成 PNG：\(name)\n".utf8))
        exit(1)
    }
    try? data.write(to: outputDirectory.appendingPathComponent(name))
}

let variants: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (pixelSize, name) in variants {
    savePNG(pixelSize: pixelSize, name: name)
}

print("图标已生成：\(outputDirectory.path)")
