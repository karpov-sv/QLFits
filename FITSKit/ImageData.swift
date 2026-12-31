import Foundation
import Dispatch

/// What the script of the page needs to change the look of an image. The pixels go separately, as `pixels`.
struct ImageData: Encodable {
    let width, height: Int
    /// Pixels of the file averaged into one, along each axis.
    let binning: Int
    /// Of the code to value conversion: center, scale, and the first and the last of `asinh((value - center) / scale)`.
    /// With a zero scale the codes are whole numbers counted from the center.
    let coding: [Double]
    /// For each of the planes.
    let cuts: [[String: [Double]]]
    /// The first and the past the last columns, and the same for the rows from the bottom, of the part that the cuts are to be of.
    let section: [Int]?
    /// Titles of the planes of a cube, or of as many of them as there is room for; one for a plain image.
    let planes: [String]
    /// The plane to start with.
    let current: Int
    let interval, stretch, colours, drag: String
    let inverted, local, pixelGrid, skyGrid, compass: Bool
    let sky: SkyCoordinates?
    /// Whether the pixels summed are outlined.
    let aperture: Bool
    let axis: SpectralAxis.Parameters?
    /// Base64 of little endian 16 bit codes, plane by plane, the bottom row first; 65535 is for undefined.
    let pixels: String

    private enum CodingKeys: CodingKey {
        case width, height, binning, coding, cuts, section, planes, current, interval, stretch, colours, drag, inverted, local, pixelGrid, skyGrid, compass, sky, aperture, axis
    }

    init?(_ planes: [FITSPlane], titles: [String] = [""], current: Int = 0, isInteger: Bool, header: FITSHeader, axis: SpectralAxis.Parameters?, options: RenderOptions, aperture: Bool = false) {
        self.aperture = aperture
        guard let plane = planes.first else { return nil }
        let values = planes.count == 1 ? plane.pixels : planes.flatMap(\.pixels)
        let finite = values.lazy.filter(\.isFinite)
        guard let low = finite.min(), let high = finite.max(), low < high else { return nil }
        width = plane.width
        height = plane.height
        binning = plane.binning
        interval = options.interval.rawValue
        stretch = options.stretch.rawValue
        colours = options.colours.rawValue
        drag = options.drag.rawValue
        inverted = options.inverted
        local = options.localCuts
        pixelGrid = options.pixelGrid
        skyGrid = options.skyGrid
        compass = options.compass
        self.planes = titles
        self.current = current
        section = plane.section.map { [$0.x.lowerBound, $0.x.upperBound, $0.y.lowerBound, $0.y.upperBound] }
        cuts = planes.map { plane in
            Dictionary(uniqueKeysWithValues: DisplayInterval.allCases.map {
                let limits = plane.limits($0)
                return ($0.rawValue, [Double(limits.low), Double(limits.high)])
            })
        }
        sky = SkyCoordinates(header)
        self.axis = axis

        let last = 65534.0
        var codes: [UInt16]
        if isInteger, plane.binning == 1, high - low <= Float(last) {
            coding = [Double(low), 0, 0, 0]
            codes = values.map { $0.isFinite ? UInt16(($0 - low).rounded()) : .max }
        } else {
            // Fine steps where most of the pixels are, and coarser ones for the bright stars
            let step = max(1, values.count / 20_000) | 1
            let sample = stride(from: 0, to: values.count, by: step).map { values[$0] }.filter(\.isFinite).sorted()
            guard !sample.isEmpty else { return nil }
            let center = Double(sample[sample.count / 2])
            var scale = Double(sample[sample.count * 84 / 100] - sample[sample.count * 16 / 100]) / 2
            let range = Double(high) - Double(low)
            if !(scale > range * 1e-9) { scale = range }
            let first = asinh((Double(low) - center) / scale), end = asinh((Double(high) - center) / scale)
            coding = [center, scale, first, end]
            let factor = last / (end - first)
            codes = [UInt16](repeating: .max, count: values.count)
            let (width, height) = (plane.width, plane.height * planes.count)
            values.withUnsafeBufferPointer { pixels in
                codes.withUnsafeMutableBufferPointer { codes in
                    let codes = codes
                    DispatchQueue.concurrentPerform(iterations: height) { row in
                        for i in row * width..<(row + 1) * width where pixels[i].isFinite {
                            let code = (asinh((Double(pixels[i]) - center) / scale) - first) * factor
                            codes[i] = UInt16(min(max(code, 0), last).rounded())
                        }
                    }
                }
            }
        }
        for i in codes.indices { codes[i] = codes[i].littleEndian }
        pixels = codes.withUnsafeBytes { Data($0) }.base64EncodedString()
    }

    var html: String {
        let parameters = (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        return "<script type=\"application/json\">\(parameters)</script><script type=\"text/plain\">\(pixels)</script>"
    }
}
