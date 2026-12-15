// Draws the app icon: swift Scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import CoreGraphics
import Foundation
import ImageIO

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a].map { CGFloat($0) })!
}

struct Random: RandomNumberGenerator {
    var state: UInt64 = 20261215
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
}

/// Everything is laid out on a canvas of 1024 points, with the margins of the system icons.
func draw(_ context: CGContext, detailed: Bool) {
    let frame = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: frame, cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0, 0, 0.35))
    context.addPath(shape)
    context.setFillColor(color(0.05, 0.07, 0.16))
    context.fillPath()
    context.restoreGState()

    context.addPath(shape)
    context.clip()
    let sky = CGGradient(colorsSpace: space, colors: [color(0.04, 0.05, 0.13), color(0.11, 0.17, 0.36)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(sky, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])

    func glow(_ center: CGPoint, _ radius: CGFloat, _ stops: [(CGColor, CGFloat)]) {
        let gradient = CGGradient(colorsSpace: space, colors: stops.map(\.0) as CFArray, locations: stops.map(\.1))!
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    var random = Random()
    if detailed {
        for _ in 0..<70 {
            let p = CGPoint(x: .random(in: 110...914, using: &random), y: .random(in: 420...914, using: &random))
            let r = CGFloat.random(in: 2...6, using: &random)
            context.setFillColor(color(0.85, 0.9, 1, .random(in: 0.3...0.9, using: &random)))
            context.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
    }

    // A tilted galaxy with two arms
    context.saveGState()
    context.translateBy(x: 512, y: 660)
    context.rotate(by: 0.42)
    context.scaleBy(x: 1, y: 0.5)
    glow(.zero, 330, [(color(0.45, 0.6, 1, 0.5), 0), (color(0.4, 0.5, 1, 0.16), 0.55), (color(0.4, 0.5, 1, 0), 1)])
    for arm in 0..<2 {
        for i in 0..<230 {
            let t = Double(i) / 230
            let angle = Double(arm) * .pi + t * 4.6, radius = 45 + 235 * t
            let spread = 10 + 16 * t
            let p = CGPoint(x: radius * cos(angle) + .random(in: -spread...spread, using: &random),
                            y: radius * sin(angle) + .random(in: -spread...spread, using: &random))
            glow(p, 34 - 14 * t, [(color(0.72, 0.84, 1, 0.30 * (1 - 0.6 * t)), 0), (color(0.6, 0.75, 1, 0), 1)])
        }
    }
    glow(.zero, 130, [(color(1, 0.97, 0.88), 0), (color(1, 0.86, 0.6, 0.75), 0.35), (color(1, 0.75, 0.45, 0), 1)])
    context.restoreGState()

    // Its spectrum, with an emission line
    let curve = CGMutablePath()
    for x in stride(from: 100.0, through: 924.0, by: 4) {
        func line(_ center: Double, _ width: Double, _ height: Double) -> Double { height * exp(-pow((x - center) / width, 2)) }
        var y = 225 + 45 * sin((x - 100) / 824 * .pi)
        y += line(650, 13, 215) + line(400, 10, 70) + line(345, 9, 38) - line(520, 12, 42) - line(780, 14, 50)
        if detailed { y += .random(in: -5...5, using: &random) }
        x == 100 ? curve.move(to: CGPoint(x: x, y: y)) : curve.addLine(to: CGPoint(x: x, y: y))
    }
    let area = curve.mutableCopy()!
    area.addLine(to: CGPoint(x: 924, y: 100))
    area.addLine(to: CGPoint(x: 100, y: 100))
    area.closeSubpath()
    let colors = [color(0.35, 0.45, 1), color(0.2, 0.8, 0.95), color(0.35, 0.9, 0.5), color(1, 0.8, 0.3), color(1, 0.4, 0.3)]
    let rainbow = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    context.saveGState()
    context.addPath(area)
    context.clip()
    context.setAlpha(0.35)
    context.drawLinearGradient(rainbow, start: CGPoint(x: 100, y: 0), end: CGPoint(x: 924, y: 0), options: [])
    context.restoreGState()
    context.saveGState()
    context.addPath(curve)
    context.setLineWidth(detailed ? 13 : 34)
    context.setLineJoin(.round)
    context.replacePathWithStrokedPath()
    context.clip()
    context.drawLinearGradient(rainbow, start: CGPoint(x: 100, y: 0), end: CGPoint(x: 924, y: 0), options: [])
    context.restoreGState()
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale, name = "icon_\(pixels).png"
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw(context, detailed: pixels > 64)
        let destination = CGImageDestinationCreateWithURL(output.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("Contents.json"))
