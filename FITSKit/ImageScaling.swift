import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum DisplayInterval: String, CaseIterable {
    case zscale, percentile, minmax
}

public enum DisplayStretch: String, CaseIterable {
    case linear, sqrt, asinh, log
}

extension FITSPlane {
    /// The range of values to spread between black and white, for the section with the data.
    func limits(_ interval: DisplayInterval) -> (low: Float, high: Float) {
        var pixels = self.pixels
        if let section = section {
            let inside = section.y.flatMap { self.pixels[($0 * width + section.x.lowerBound)..<($0 * width + section.x.upperBound)] }
            if inside.contains(where: \.isFinite) { pixels = inside }
        }
        // An odd step, not to follow the columns of the image
        let step = max(1, pixels.count / 50_000) | 1
        var sample = stride(from: 0, to: pixels.count, by: step).map { pixels[$0] }.filter(\.isFinite)
        sample.sort()
        guard let first = sample.first, let last = sample.last, first < last else {
            let value = sample.first ?? 0
            return (value - 1, value + 1)
        }

        var range: (low: Float, high: Float)
        switch interval {
        case .minmax:
            let finite = pixels.lazy.filter(\.isFinite)
            range = (finite.min()!, finite.max()!)
        case .percentile:
            range = (sample[sample.count / 200], sample[sample.count - 1 - sample.count / 200])
        case .zscale:
            range = Self.zscale(sample)
        }
        // Mostly constant images, like masks, have an empty range of typical values
        return range.low < range.high ? range : (first, last)
    }

    /// The algorithm of IRAF's display task: a line is fitted to the sorted values, leaving
    /// out the deviant ones, and its slope over the contrast gives the range around the median.
    static func zscale(_ sorted: [Float], contrast: Double = 0.25, samples: Int = 1000) -> (low: Float, high: Float) {
        let step = max(1, sorted.count / samples)
        let values = stride(from: 0, to: sorted.count, by: step).map { Double(sorted[$0]) }
        let n = values.count
        guard n > 5 else { return (sorted.first!, sorted.last!) }

        let center = (n - 1) / 2
        let median = n % 2 == 1 ? values[center] : (values[center] + values[center + 1]) / 2
        let minimumLeft = max(5, n / 2)
        let grow = max(1, n / 100)

        var good = [Bool](repeating: true, count: n)
        var left = n, slope = 0.0
        for _ in 0..<5 {
            var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0, count = 0.0
            for i in 0..<n where good[i] {
                let x = Double(i)
                sx += x; sy += values[i]; sxx += x * x; sxy += x * values[i]; count += 1
            }
            let determinant = count * sxx - sx * sx
            guard determinant != 0 else { break }
            slope = (count * sxy - sx * sy) / determinant
            let intercept = (sy - slope * sx) / count

            let residuals = (0..<n).map { values[$0] - intercept - slope * Double($0) }
            var squares = 0.0
            for i in 0..<n where good[i] { squares += residuals[i] * residuals[i] }
            let threshold = 2.5 * (squares / count).squareRoot()

            var next = [Bool](repeating: true, count: n)
            for i in 0..<n where abs(residuals[i]) > threshold || !good[i] {
                let reach = abs(residuals[i]) > threshold ? grow / 2 : 0
                for j in max(0, i - reach)...min(n - 1, i + reach) { next[j] = false }
            }
            let nowLeft = next.lazy.filter { $0 }.count
            if nowLeft < minimumLeft || nowLeft == left {
                left = nowLeft
                break
            }
            good = next
            left = nowLeft
        }

        guard left >= minimumLeft else { return (Float(values[0]), Float(values[n - 1])) }
        slope /= contrast
        return (Float(max(values[0], median - Double(center) * slope)),
                Float(min(values[n - 1], median + Double(n - 1 - center) * slope)))
    }

    /// An 8 bit image, the right way up.
    public func cgImage(interval: DisplayInterval, stretch: DisplayStretch, inverted: Bool = false, colours: Colormap = .grey) -> CGImage? {
        let (low, high) = limits(interval)
        let scale = 1 / (high - low)
        // Stretches go through a table, being slow to compute for every pixel. The logarithm is steep at the start, and needs a fine one
        let table = (0...65535).map { i -> UInt8 in
            let v = Double(i) / 65535
            let s: Double
            switch stretch {
            case .linear: s = v
            case .sqrt: s = v.squareRoot()
            case .asinh: s = Foundation.asinh(v * 10) / Foundation.asinh(10)
            case .log: s = Foundation.log(1 + 1000 * v) / Foundation.log(1001)
            }
            return UInt8(((inverted ? 1 - s : s) * 255).rounded())
        }
        func painted<Pixel>(_ shades: [Pixel], blank: Pixel) -> Data {
            var result = [Pixel](repeating: blank, count: width * height)
            for y in 0..<height {
                let from = y * width, to = (height - 1 - y) * width
                for x in 0..<width {
                    let value = pixels[from + x]
                    if value.isFinite {
                        result[to + x] = shades[Int(min(max((value - low) * scale, 0), 1) * 65535)]
                    }
                }
            }
            return result.withUnsafeBytes { Data($0) }
        }
        let isGrey = colours == .grey, palette = colours.palette
        // Undefined pixels are black, or white if inverted, with any colours
        let data = isGrey ? painted(table, blank: inverted ? 255 : 0)
            : painted(table.map { palette[Int($0)].littleEndian }, blank: UInt32(inverted ? 0xffff_ffff : 0xff00_0000).littleEndian)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: isGrey ? 8 : 32, bytesPerRow: isGrey ? width : 4 * width,
                       space: CGColorSpace(name: isGrey ? CGColorSpace.genericGrayGamma2_2 : CGColorSpace.sRGB)!,
                       bitmapInfo: isGrey ? [] : CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

public func pngData(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
}
