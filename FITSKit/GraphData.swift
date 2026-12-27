import Foundation

/// What the script of the page needs to redraw a graph. Without the script the graph is just a picture.
struct GraphData: Encodable {
    struct Series: Encodable {
        let x, y: [Rounded]
        let e: [Rounded]?
        let flagged: Bool
        let band: String?
        let colour: Int?
        let mark: String?
    }

    /// Of a point that is not a dot: from where next to it, and the path.
    struct Shape: Encodable {
        let dx, dy: Double
        let path: String
    }

    /// A number written with no more digits than needed, to keep the page small.
    struct Rounded: Encodable {
        let value: Double
        let digits: Int

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            guard value.isFinite else { return try container.encodeNil() }
            try container.encode(Decimal(string: String(format: "%.\(digits)g", value)) ?? 0)
        }
    }

    /// Points kept for a graph: enough to zoom many times, and quick to load.
    static let maxPoints = 40_000

    let frame: [Double]
    let range: [Double]
    let style: String
    let inverted: Bool
    let yLabel: String
    /// Of the wavelengths, for graphs where spectral lines make sense.
    let unit: String?
    let vacuum: Bool
    let drag: String
    let dates: DateAxis?
    let showsDates: Bool
    let series: [Series]
    let shapes: [String: Shape]

    init(_ graph: Graph, maxPoints: Int = maxPoints, drag: DragMode = .zoom, showsDates: Bool = false) {
        self.showsDates = showsDates
        self.drag = drag.rawValue
        let plot = graph.plot
        frame = [graph.frame.minX, graph.frame.minY, graph.frame.width, graph.frame.height].map(Double.init)
        range = [graph.xRange.lowerBound, graph.xRange.upperBound, graph.yRange.lowerBound, graph.yRange.upperBound]
        switch plot.style {
        case .line: style = "line"
        case .steps: style = "steps"
        case .points: style = "points"
        }
        inverted = plot.invertedY
        yLabel = plot.yLabel
        unit = plot.wavelengthUnit
        vacuum = plot.isVacuum
        dates = plot.dates

        let step = plot.pointCount / maxPoints + 1
        // Julian dates to a second need more
        let digits = plot.dates == nil ? 11 : 14
        series = plot.series.map { series in
            let kept = Self.reduced(series.y, step: step)
            return Series(x: kept.map { Rounded(value: series.x[$0], digits: digits) },
                          y: kept.map { Rounded(value: series.y[$0], digits: 7) },
                          e: series.error.map { error in kept.map { Rounded(value: error[$0], digits: 3) } },
                          flagged: series.isFlagged, band: series.band.map(Self.bandName), colour: series.colour?.rawValue, mark: series.mark?.rawValue)
        }
        let marks = Set(plot.series.compactMap(\.mark))
        shapes = Dictionary(uniqueKeysWithValues: marks.compactMap { mark in
            let shape = Graph.shape(mark)
            return shape.isDot ? nil : (mark.rawValue, Shape(dx: Double(shape.dx), dy: Double(shape.dy), path: shape.path))
        })
    }

    /// The lowest and the highest of every `2 * step` points, so that narrow lines survive, and undefined ones where there are gaps.
    static func reduced(_ y: [Double], step: Int) -> [Int] {
        guard step > 1 else { return Array(y.indices) }
        var result: [Int] = []
        for start in stride(from: 0, to: y.count, by: 2 * step) {
            let block = start..<min(start + 2 * step, y.count)
            let known = block.filter { y[$0].isFinite }, isGap = { (i: Int) in !y[i].isFinite }
            let kept = [known.min { y[$0] < y[$1] }, known.max { y[$0] < y[$1] }, block.first(where: isGap), block.last(where: isGap)]
            for i in Set(kept.compactMap { $0 }).sorted() {
                // One is enough for a gap
                if isGap(i), let last = result.last, isGap(last) { continue }
                result.append(i)
            }
        }
        return result
    }

    static func bandName(_ band: String) -> String { band.isEmpty ? "none" : band }

    /// Safe inside a script element, as the encoder escapes slashes.
    var json: String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}
