// Draws the app icon: a couch under a warm light, with a play button for its cushion.
// Run it from apps/mac after changing it:  swift Scripts/draw-icon.swift
import AppKit

let folder = URL(filePath: "App/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(
        srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
        blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(CGColor, Double)]) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.0) as CFArray,
        locations: stops.map { CGFloat($0.1) })!
}

func rounded(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ radius: Double) -> CGPath {
    CGPath(
        roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius, cornerHeight: radius,
        transform: nil)
}

/// Everything is drawn on a 1024 grid, with Apple's margin around the shape.
func draw(in context: CGContext) {
    context.addPath(rounded(100, 100, 824, 824, 186))
    context.clip()
    context.drawLinearGradient(
        gradient([(color(0x3A2616), 0), (color(0x16110D), 1)]), start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100), options: [])
    // The light, falling from the top.
    context.saveGState()
    let beam = CGMutablePath()
    beam.addLines(between: [
        CGPoint(x: 440, y: 924), CGPoint(x: 584, y: 924), CGPoint(x: 930, y: 250), CGPoint(x: 94, y: 250),
    ])
    context.addPath(beam)
    context.clip()
    context.drawLinearGradient(
        gradient([(color(0xFFB454, 0.75), 0), (color(0xFFB454, 0.08), 1)]), start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 250), options: [])
    context.restoreGState()
    // The couch: back, seat, arms and feet.
    let couch = CGMutablePath()
    couch.addPath(rounded(262, 330, 500, 310, 84))
    couch.addPath(rounded(196, 270, 632, 170, 60))
    couch.addPath(rounded(188, 270, 128, 270, 62))
    couch.addPath(rounded(708, 270, 128, 270, 62))
    couch.addPath(rounded(256, 226, 44, 70, 16))
    couch.addPath(rounded(724, 226, 44, 70, 16))
    context.addPath(couch)
    context.setFillColor(color(0xF5EBDD))
    context.fillPath()
    // The play button.
    let play = CGMutablePath()
    play.move(to: CGPoint(x: 466, y: 596))
    play.addLine(to: CGPoint(x: 466, y: 424))
    play.addLine(to: CGPoint(x: 606, y: 510))
    play.closeSubpath()
    context.addPath(play)
    context.setFillColor(color(0xC76A12))
    context.setStrokeColor(color(0xC76A12))
    context.setLineWidth(26)
    context.setLineJoin(.round)
    context.drawPath(using: .fillStroke)
}

try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var images: [[String: String]] = []
for (points, scale) in [16, 32, 128, 256, 512].flatMap({ size in [1, 2].map { (size, $0) } }) {
    let pixels = points * scale
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: Double(pixels) / 1024, y: Double(pixels) / 1024)
    draw(in: context)
    let name = "icon-\(points)@\(scale)x.png"
    try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        .write(to: folder.appending(path: name))
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.appending(path: "Contents.json"))
