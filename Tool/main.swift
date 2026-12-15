// Renders what the QuickLook extensions would show, to check it without installing them.
import CoreGraphics
import FITSKit
import Foundation

let arguments = CommandLine.arguments.dropFirst()
guard let input = arguments.first, arguments.count >= 2 else {
    print("Usage: fitsrender <file.fits> <output.html | output.png> [thumbnail size]")
    exit(2)
}
let url = URL(fileURLWithPath: input)
let output = URL(fileURLWithPath: arguments[arguments.startIndex + 1])

if output.pathExtension == "png" {
    let side = arguments.count > 2 ? Double(arguments.last!) ?? 512 : 512
    guard let thumbnail = Thumbnail(url: url, maximumSize: CGSize(width: side, height: side), scale: 1, options: .init()),
          let context = CGContext(data: nil, width: Int(thumbnail.size.width), height: Int(thumbnail.size.height),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        print("Nothing to draw")
        exit(1)
    }
    thumbnail.draw(in: context)
    try pngData(context.makeImage()!)!.write(to: output)
} else {
    let page = PreviewPage(options: .init()) { png, _ in "data:image/png;base64,\(png.base64EncodedString())" }
    try page.html(for: url).write(to: output, atomically: true, encoding: .utf8)
}
