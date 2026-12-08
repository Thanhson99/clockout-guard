import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Generate the app icon from the same clock and check shapes used by the menu mark.
enum IconError: Error { case context, png, iconutil }

func color(_ rgb: UInt32) -> CGColor {
    CGColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

func render(_ pixels: Int, to url: URL) throws {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw IconError.context }
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    let tile = CGRect(x: 88, y: 88, width: 848, height: 848)
    let silhouette = CGPath(roundedRect: tile, cornerWidth: 194, cornerHeight: 194, transform: nil)
    context.addPath(silhouette)
    context.setFillColor(color(0x16243B))
    context.fillPath()
    context.addPath(CGPath(roundedRect: tile.insetBy(dx: 7, dy: 7), cornerWidth: 187, cornerHeight: 187, transform: nil))
    context.setStrokeColor(color(0x344766))
    context.setLineWidth(14)
    context.strokePath()

    context.setLineWidth(54)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(color(0xF7FAFF))
    context.move(to: CGPoint(x: 485, y: 291))
    context.addCurve(to: CGPoint(x: 267, y: 522), control1: CGPoint(x: 359, y: 297), control2: CGPoint(x: 267, y: 395))
    context.addCurve(to: CGPoint(x: 500, y: 755), control1: CGPoint(x: 267, y: 651), control2: CGPoint(x: 371, y: 755))
    context.addCurve(to: CGPoint(x: 731, y: 522), control1: CGPoint(x: 628, y: 755), control2: CGPoint(x: 732, y: 651))
    context.strokePath()
    context.move(to: CGPoint(x: 500, y: 660))
    context.addLine(to: CGPoint(x: 500, y: 522))
    context.addLine(to: CGPoint(x: 608, y: 522))
    context.strokePath()

    context.setStrokeColor(color(0x50DDC1))
    context.setLineWidth(63)
    context.move(to: CGPoint(x: 565, y: 386))
    context.addLine(to: CGPoint(x: 642, y: 307))
    context.addLine(to: CGPoint(x: 790, y: 458))
    context.strokePath()

    guard let image = context.makeImage(),
          let png = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw IconError.png }
    CGImageDestinationAddImage(png, image, nil)
    guard CGImageDestinationFinalize(png) else { throw IconError.png }
}

let manager = FileManager.default
let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try manager.createDirectory(at: directory, withIntermediateDirectories: false)
defer { try? manager.removeItem(at: directory) }
let iconset = directory.appendingPathComponent("AppIcon.iconset")
try manager.createDirectory(at: iconset, withIntermediateDirectories: false)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try render(points * scale, to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
let output = CommandLine.arguments.dropFirst().first ?? "app/ClockOutGuard/Resources/AppIcon.icns"
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { throw IconError.iconutil }
