import CoreGraphics
import CoreText
import Foundation

/// A plot laid out in a given size, to be written as SVG or drawn in a graphics context.
public struct Graph {
    struct Tick {
        let position: CGFloat
        let label: String
    }

    let plot: Plot
    let size: CGSize
    let frame: CGRect
    let xRange: ClosedRange<Double>
    let yRange: ClosedRange<Double>
    let xTicks: [Tick]
    let yTicks: [Tick]
    let yLabel: String
    /// Polylines, with y counted down from the top: for each of the series, its pieces between undefined points.
    let lines: [[[CGPoint]]]
    let bands: [[CGPoint]]
    /// Whether some points are far enough from the others to be left outside.
    public let isClipped: Bool

    private static let fontSize: CGFloat = 12

    public init(_ plot: Plot, size: CGSize, axes: Bool = true, bottomMargin: CGFloat = 0) {
        self.plot = plot
        self.size = size
        let frame = axes
            ? CGRect(x: 68, y: 12, width: size.width - 84, height: size.height - 58)
            : CGRect(x: size.width * 0.05, y: size.height * 0.08, width: size.width * 0.9, height: size.height * 0.84 - bottomMargin)
        self.frame = frame

        var xMin = Double.infinity, xMax = -Double.infinity
        for series in plot.series {
            for x in series.x { xMin = min(xMin, x); xMax = max(xMax, x) }
        }
        if !(xMax > xMin) { (xMin, xMax) = xMin.isFinite ? (xMin - 1, xMin + 1) : (0, 1) }
        if plot.style == .points {
            let margin = (xMax - xMin) * 0.02
            (xMin, xMax) = (xMin - margin, xMax + margin)
        }

        var (yMin, yMax, clipped) = Self.yRange(plot)
        isClipped = clipped
        let margin = (yMax - yMin) * 0.05
        yMin -= yMin == 0 ? 0 : margin
        yMax += margin
        xRange = xMin...xMax
        yRange = yMin...yMax

        let sx = Double(frame.width) / (xMax - xMin), sy = Double(frame.height) / (yMax - yMin)
        func px(_ x: Double) -> CGFloat { frame.minX + CGFloat((x - xMin) * sx) }
        func py(_ y: Double) -> CGFloat {
            let offset = CGFloat((min(max(y, yMin - margin), yMax + margin) - yMin) * sy)
            return plot.invertedY ? frame.minY + offset : frame.maxY - offset
        }

        // Large or small numbers are shown with a common power of ten in the label
        let magnitude = max(abs(yMin), abs(yMax))
        let exponent = magnitude > 0 ? Int(floor(log10(magnitude))) : 0
        let factor = (-2...4).contains(exponent) ? 0 : exponent
        xTicks = Self.ticks(xMin, xMax, count: max(3, Int(frame.width / 90))).map {
            Tick(position: px($0.value), label: $0.label)
        }
        let scale = pow(10, Double(factor))
        yTicks = Self.ticks(yMin / scale, yMax / scale, count: max(3, Int(frame.height / 50))).map {
            Tick(position: py($0.value * scale), label: $0.label)
        }
        yLabel = factor == 0 ? plot.yLabel : "\(plot.yLabel) × 10\(Self.superscript(factor))"

        var lines: [[[CGPoint]]] = [], bands: [[CGPoint]] = []
        for series in plot.series {
            // Those of a spectrum are dots, too
            if plot.style == .points || series.isFlagged {
                lines.append([Self.thinned(zip(series.x, series.y).map { CGPoint(x: px($0), y: py($1)) })])
                continue
            }
            let pieces = Self.pieces(series, index: { Int(px($0) - frame.minX) })
            switch plot.style {
            case .points: break
            case .line, .steps:
                lines.append(pieces.map { columns in
                    var line: [CGPoint] = []
                    for i in columns.flatMap(\.extremes) {
                        let point = CGPoint(x: px(series.x[i]), y: py(series.y[i]))
                        if plot.style == .steps, let last = line.last { line.append(CGPoint(x: point.x, y: last.y)) }
                        line.append(point)
                    }
                    // A point between two gaps is a line of no length, seen as a dot
                    return line.count == 1 ? line + line : line
                })
            }
            for columns in pieces where plot.style == .line && series.error != nil {
                let known = columns.filter { $0.error.isFinite }
                let upper = known.map { CGPoint(x: px($0.x), y: py($0.mean + $0.error)) }
                let lower = known.map { CGPoint(x: px($0.x), y: py($0.mean - $0.error)) }
                if upper.count > 1 { bands.append(upper + lower.reversed()) }
            }
        }
        self.lines = lines
        self.bands = bands
    }

    // MARK: Layout

    /// The range to show, and whether it leaves something out.
    private static func yRange(_ plot: Plot) -> (Double, Double, Bool) {
        var low = Double.infinity, high = -Double.infinity
        let trusted = plot.series.filter { !$0.isFlagged }.map { $0.y.filter(\.isFinite) }
        for value in trusted.lazy.joined() {
            low = min(low, value)
            high = max(high, value)
        }
        guard low.isFinite, high.isFinite else { return (0, 1, false) }
        guard high > low else {
            let margin = low == 0 ? 1 : abs(low) * 0.1
            return (low - margin, low + margin, false)
        }

        var typical: (low: Double, high: Double)?
        let isInBands = plot.series.contains { $0.band != nil }
        for y in trusted {
            // Bands with a few points are not to be left outside
            let whole = isInBands ? y.min().flatMap { low in y.max().map { (low, $0) } } : nil
            guard let range = plot.style == .line ? spectrumRange(y) : pointRange(y) ?? whole else { continue }
            typical = (min(range.low, typical?.low ?? .infinity), max(range.high, typical?.high ?? -.infinity))
        }
        // Cut only what takes a good part of the graph from everything else
        guard let range = typical, range.high > range.low, range.high - range.low < 0.6 * (high - low) else {
            return (low, high, false)
        }
        return (max(low, range.low), min(high, range.high), true)
    }

    private static func pointRange(_ y: [Double]) -> (low: Double, high: Double)? {
        guard y.count > 50 else { return nil }
        let sorted = y.sorted()
        let p1 = sorted[y.count / 100], p99 = sorted[y.count - 1 - y.count / 100]
        let reach = (p99 - p1) * 5
        return (max(sorted[0], p1 - reach), min(sorted[y.count - 1], p99 + reach))
    }

    /// The range of a spectrum without its spikes, and without the parts that are much noisier than
    /// the rest, as are the ends of the sensitivity curve. Emission lines are neither, and stay whole.
    private static func spectrumRange(_ y: [Double]) -> (low: Double, high: Double)? {
        guard y.count >= 200 else { return nil }

        // Differences of the neighbours show the noise alone, and their median ignores the lines
        let length = max(20, y.count / 100)
        let blocks = stride(from: 0, to: y.count - length / 2, by: length).map { $0..<min($0 + length, y.count) }
        let noise = blocks.map { block -> Double in
            let steps = block.dropFirst().map { abs(y[$0] - y[$0 - 1]) }.sorted()
            return steps[steps.count / 2]
        }
        let typicalNoise = noise.sorted()[noise.count / 2]

        let half = max(1, y.count / 16_000)
        var low = Double.infinity, high = -Double.infinity
        var window: [Double] = []
        for (block, blockNoise) in zip(blocks, noise) where typicalNoise == 0 || blockNoise < 8 * typicalNoise {
            for i in max(block.lowerBound, half)..<min(block.upperBound, y.count - half) {
                window.replaceSubrange(0..., with: y[(i - half)...(i + half)])
                window.sort()
                low = min(low, window[half])
                high = max(high, window[half])
            }
        }
        guard high > low else { return nil }
        let margin = (high - low) * 0.1
        return (low - margin, high + margin)
    }

    private struct Column {
        var extremes: [Int]
        var x, mean, error: Double
    }

    /// What is left of a series with each pixel column reduced to its first, lowest, highest and last points.
    /// Undefined points divide it, unless there are others on both sides of them in the same column.
    private static func pieces(_ series: Plot.Series, index: (Double) -> Int) -> [[Column]] {
        var result: [[Column]] = []
        var start = 0, isBroken = true
        while start < series.x.count {
            guard series.y[start].isFinite else {
                isBroken = true
                start += 1
                continue
            }
            let bin = index(series.x[start])
            var end = start + 1
            while end < series.x.count, index(series.x[end]) == bin { end += 1 }

            var low = start, high = start, last = start, count = 0.0, sum = 0.0, errorSum = 0.0, errorCount = 0.0, xSum = 0.0
            for i in start..<end where series.y[i].isFinite {
                last = i
                count += 1
                if series.y[i] < series.y[low] { low = i }
                if series.y[i] > series.y[high] { high = i }
                sum += series.y[i]
                xSum += series.x[i]
                if let error = series.error?[i], error.isFinite { errorSum += error; errorCount += 1 }
            }
            if isBroken { result.append([]) }
            result[result.count - 1].append(Column(extremes: Set([start, low, high, last]).sorted(), x: xSum / count, mean: sum / count,
                                                   error: errorCount > 0 ? errorSum / errorCount : .nan))
            isBroken = last < end - 1
            start = end
        }
        return result
    }

    /// Points falling on the same pixel are drawn once.
    private static func thinned(_ points: [CGPoint]) -> [CGPoint] {
        var seen = Set<Int>()
        return points.filter { seen.insert(Int($0.x) * 100_000 + Int($0.y)).inserted }
    }

    static func ticks(_ low: Double, _ high: Double, count: Int) -> [(value: Double, label: String)] {
        let raw = (high - low) / Double(count)
        guard raw > 0, raw.isFinite else { return [] }
        let power = pow(10, floor(log10(raw)))
        let step = [1, 2, 5, 10].map { $0 * power }.first { $0 >= raw * 0.999 } ?? raw
        let digits = max(0, -Int(floor(log10(step) + 1e-9)))
        guard digits < 15 else { return [] }
        let first = Int((low / step).rounded(.up)), last = Int((high / step).rounded(.down))
        guard first <= last else { return [] }
        return (first...last).map {
            let value = Double($0) * step
            if abs(value) >= 1e7 { return (value, String(format: "%g", value)) }
            return (value, String(format: "%.\(digits)f", value))
        }
    }

    static func superscript(_ number: Int) -> String {
        let digits: [Character: Character] = ["-": "⁻", "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
                                              "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹"]
        return String(String(number).map { digits[$0]! })
    }

    // MARK: SVG

    /// A wavelength axis to go under an image of the given number of columns, shown at full width.
    static func axisSVG(_ axis: SpectralAxis, columns: Int) -> String {
        let width = 860.0
        let ends = [axis.value(pixel: 0.5), axis.value(pixel: Double(columns) + 0.5)]
        guard ends.allSatisfy(\.isFinite), ends[0] != ends[1] else { return "" }
        var out = "<svg class=\"axis\" viewBox=\"0 0 860 38\" font-size=\"12\">"
        for tick in ticks(ends.min()!, ends.max()!, count: 9) {
            let x = (axis.pixel(value: tick.value) - 0.5) / Double(columns) * width
            guard x.isFinite else { continue }
            let position = String(format: "%.1f", x)
            out += "<line class=\"tick\" x1=\"\(position)\" x2=\"\(position)\" y1=\"0\" y2=\"5\"/>"
            // Labels are centred, so those at the very ends would be cut
            if x > 18, x < width - 18 {
                out += "<text x=\"\(position)\" y=\"17\" text-anchor=\"middle\">\(tick.label)</text>"
            }
        }
        return out + "<text x=\"430\" y=\"33\" text-anchor=\"middle\">\(escapeHTML(axis.label.text))</text></svg>"
    }

    /// How a point is drawn, starting from a place next to it.
    static func shape(_ mark: Plot.Mark?) -> (dx: CGFloat, dy: CGFloat, path: String, isDot: Bool) {
        switch mark {
        case nil, .detection: return (0, 0, "h0", true)
        case .forced: return (-2.5, 0, "a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0", false)
        case .limit: return (-3, -2, "h6l-3 5z", false)
        case .current: return (-6, 0, "a6 6 0 1 0 12 0a6 6 0 1 0-12 0", false)
        }
    }

    /// Colours come from the classes of the surrounding page, to follow its light or dark look.
    public func svg() -> String {
        func n(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        func path(_ points: [CGPoint]) -> String { points.map { "\(n($0.x)),\(n($0.y))" }.joined(separator: " ") }

        var out = "<svg class=\"plot\" viewBox=\"0 0 \(n(size.width)) \(n(size.height))\" font-size=\"\(n(Self.fontSize))\">"
        out += "<clipPath id=\"c\"><rect x=\"\(n(frame.minX))\" y=\"\(n(frame.minY))\" width=\"\(n(frame.width))\" height=\"\(n(frame.height))\"/></clipPath><g class=\"drawing\">"
        for tick in xTicks {
            out += "<line class=\"grid\" x1=\"\(n(tick.position))\" x2=\"\(n(tick.position))\" y1=\"\(n(frame.minY))\" y2=\"\(n(frame.maxY))\"/>"
            out += "<text x=\"\(n(tick.position))\" y=\"\(n(frame.maxY + 16))\" text-anchor=\"middle\">\(tick.label)</text>"
        }
        for tick in yTicks {
            out += "<line class=\"grid\" x1=\"\(n(frame.minX))\" x2=\"\(n(frame.maxX))\" y1=\"\(n(tick.position))\" y2=\"\(n(tick.position))\"/>"
            out += "<text x=\"\(n(frame.minX - 6))\" y=\"\(n(tick.position + 4))\" text-anchor=\"end\">\(tick.label)</text>"
        }
        out += "<g clip-path=\"url(#c)\">"
        for band in bands { out += "<polygon class=\"band\" points=\"\(path(band))\"/>" }
        for (i, pieces) in lines.enumerated() {
            if plot.style == .points || plot.series[i].isFlagged {
                let kind = plot.series[i].isFlagged ? " flagged" : plot.series[i].colour.map { " b\($0.rawValue)" } ?? ""
                let mark = plot.series[i].mark, shape = Self.shape(mark)
                let dots = pieces.joined().map { "M\(n($0.x + shape.dx)) \(n($0.y + shape.dy))\(shape.path)" }.joined()
                out += "<path class=\"\(shape.isDot ? "dots" : "marks")\(mark.map { " \($0.rawValue)" } ?? "")\(kind)\" d=\"\(dots)\"/>"
            } else {
                for line in pieces { out += "<polyline class=\"line\(i % 2)\" points=\"\(path(line))\"/>" }
            }
        }
        out += "</g>"
        out += "<text transform=\"translate(14 \(n(frame.midY))) rotate(-90)\" text-anchor=\"middle\">\(escapeHTML(yLabel))</text></g>"
        out += "<rect class=\"frame\" x=\"\(n(frame.minX))\" y=\"\(n(frame.minY))\" width=\"\(n(frame.width))\" height=\"\(n(frame.height))\"/>"
        out += "<text class=\"xlabel\" x=\"\(n(frame.midX))\" y=\"\(n(size.height - 8))\" text-anchor=\"middle\">\(escapeHTML(plot.xLabel))</text>"
        // Filled by the script of the page
        out += "<g class=\"overlay\"><g class=\"markers\"></g><line class=\"cursor\" y1=\"\(n(frame.minY))\" y2=\"\(n(frame.maxY))\"/>"
            + "<circle class=\"dot\" r=\"3\"/><rect class=\"selection\"/></g>"
        return out + "</svg>"
    }

    // MARK: Core Graphics

    /// Draws the curves alone, as there is no room for the axes in a thumbnail.
    public func draw(in context: CGContext, lineWidth: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.setLineWidth(lineWidth)
        let colors = [CGColor(red: 0.10, green: 0.37, blue: 0.71, alpha: 1), CGColor(red: 0.80, green: 0.36, blue: 0.10, alpha: 1)]

        for (i, pieces) in lines.enumerated() {
            // Dimmed points would only be noise at this size
            if plot.series[i].isFlagged || plot.series[i].mark == .current { continue }
            let color = plot.series[i].colour?.cgColor ?? (plot.style == .points ? colors[0] : colors[i % 2])
            if plot.style == .points {
                context.setFillColor(color)
                // Alerts have few of them
                let r = plot.series[i].mark == .detection ? 2 * lineWidth : lineWidth
                for p in pieces.joined() { context.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)) }
            } else {
                context.setStrokeColor(color)
                for line in pieces { context.addLines(between: line) }
                context.strokePath()
            }
        }
    }
}
