import CoreGraphics
import CoreText
import Foundation

/// The picture standing for a file among the icons: its first spectrum or image.
public struct Thumbnail {
    private enum Content {
        case image(CGImage)
        case plot(Plot)
    }

    /// Fits in the requested size, with the proportions of the image.
    public let size: CGSize
    private let content: Content
    private let label: String?

    /// Nil when there is nothing to draw in the file.
    public init?(url: URL, maximumSize: CGSize, scale: CGFloat, options: RenderOptions) {
        guard let file = try? FITSFile(url: url, maxHDUs: 10) else { return nil }
        let pixels = Int(max(maximumSize.width, maximumSize.height) * scale)

        var found: Content?
        for hdu in file.hdus where hdu.hasData {
            // One of many rows does not stand for the file, and one point tells less than an image
            var plot = file.plot(for: hdu)
            plot?.series.removeAll { $0.mark == .limit || $0.mark == .current }
            if let plot = plot, !plot.isOfFirstRow, plot.pointCount > 1 || plot.series.first?.mark == nil {
                found = .plot(plot)
            } else if case .table(1, _) = hdu.content, let cutout = file.cutouts(hdu, row: 0).first,
                      let image = cutout.plane.cgImage(interval: options.interval, stretch: options.stretch, inverted: options.inverted, colours: options.colours) {
                found = .image(image)
            } else if case .image(let axes, _) = hdu.content, axes.count >= 2,
                      let plane = try? file.readPlane(hdu, maxSize: max(pixels, 16), pixelBudget: 20_000_000),
                      let image = plane.cgImage(interval: options.interval, stretch: options.stretch, inverted: options.inverted, colours: options.colours) {
                found = .image(image)
            }
            if found != nil { break }
        }
        guard let content = found else { return nil }
        self.content = content

        var aspect: CGFloat
        switch content {
        case .image(let image): aspect = CGFloat(image.width) / CGFloat(image.height)
        case .plot: aspect = 4 / 3
        }
        // Long strips would leave nothing to see
        aspect = min(max(aspect, 1 / 3), 3)
        let width = min(maximumSize.width, maximumSize.height * aspect)
        size = CGSize(width: width, height: width / aspect)

        let object = file.hdus.prefix(2).lazy.compactMap { $0.header.string("OBJECT") }.first
        label = options.thumbnailLabels && max(size.width, size.height) >= 96 ? object : nil
    }

    public func draw(in context: CGContext) {
        let isImage: Bool
        switch content {
        case .image(let image):
            isImage = true
            context.interpolationQuality = CGFloat(image.width) < size.width ? .none : .high
            context.draw(image, in: CGRect(origin: .zero, size: size))
        case .plot(let plot):
            isImage = false
            Graph(plot, size: size, axes: false, bottomMargin: label == nil ? 0 : size.height * 0.08).draw(in: context, lineWidth: max(0.5, size.width / 250))
        }
        if let label = label { draw(label, onImage: isImage, in: context) }
    }

    private func draw(_ text: String, onImage: Bool, in context: CGContext) {
        let font = CTFontCreateUIFontForLanguage(.system, max(9, size.width / 16), nil)!
        let color = onImage ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0.25, alpha: 1)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes),
              let ellipsis = CFAttributedStringCreate(nil, "…" as CFString, attributes) else { return }
        let room = Double(size.width) * 0.92
        guard let line = CTLineCreateTruncatedLine(CTLineCreateWithAttributedString(string), room, .end,
                                                   CTLineCreateWithAttributedString(ellipsis)) else { return }
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.saveGState()
        if onImage {
            context.setShadow(offset: .zero, blur: 4, color: CGColor(gray: 0, alpha: 1))
        }
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: (size.width - width) / 2, y: size.height * 0.03 + CTFontGetDescent(font))
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
