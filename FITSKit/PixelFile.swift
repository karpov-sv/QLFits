import CFITSIO
import Foundation

/// A table with the pixels around a star at each time, as the target pixel files of Kepler and TESS and the cutouts of TESScut.
struct PixelFile {
    let table: FITSHDU
    let width, height, count: Int
    /// That of the images, as far as coordinates go.
    let header: FITSHeader
    /// Whether the pipeline has taken the background off already.
    let isBackgroundSubtracted: Bool
    let time, flux: FITSColumn
    let error, quality: FITSColumn?
    /// Of the star, in pixels from the corner. Nil if it is not known.
    let target: (x: Double, y: Double)?

    /// Nil if it is another kind of table.
    init?(_ hdu: FITSHDU, primary: FITSHDU?) {
        guard case .table(let rows, let columns) = hdu.content, rows > 0 else { return nil }
        func find(_ name: String) -> FITSColumn? { columns.first { $0.normalizedName == name && $0.isNumeric } }
        guard let time = find("time"), time.repeatCount == 1, let flux = find("flux"), let text = hdu.header.string("TDIM\(flux.index)") else { return nil }
        let size = text.trimmingCharacters(in: CharacterSet(charactersIn: "() ")).split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        guard size.count == 2, size.allSatisfy({ (2...2000).contains($0) }), size[0] * size[1] == flux.repeatCount else { return nil }
        (table, self.time, self.flux) = (hdu, time, flux)
        (width, height, count) = (size[0], size[1], rows)
        error = find("flux_err").flatMap { $0.repeatCount == flux.repeatCount ? $0 : nil }
        quality = find("quality").flatMap { $0.repeatCount == 1 ? $0 : nil }
        func value(_ key: String) -> String? { hdu.header.string(key) ?? primary?.header.string(key) }
        // Those of TESScut have a zero there instead of a logical value
        isBackgroundSubtracted = ["T", "1"].contains(value("BACKAPP"))

        // The coordinates of a column: 1CRPX5 and 12PC5 are CRPIX1 and PC1_2 of an image
        var cards: [FITSCard] = []
        func add(_ key: String, _ old: String) {
            guard let card = hdu.header.cards.first(where: { $0.key == old }) else { return }
            cards.append(FITSCard(key.padding(toLength: 8, withPad: " ", startingAt: 0) + card.raw.dropFirst(8)))
        }
        for axis in 1...2 {
            for (key, old) in [("CTYPE", "CTYP"), ("CRPIX", "CRPX"), ("CRVAL", "CRVL"), ("CDELT", "CDLT"), ("CUNIT", "CUNI")] { add("\(key)\(axis)", "\(axis)\(old)\(flux.index)") }
            for other in 1...2 { for key in ["PC", "CD"] { add("\(key)\(axis)_\(other)", "\(axis)\(other)\(key)\(flux.index)") } }
        }
        add("LONPOLE", "LONP\(flux.index)")
        header = FITSHeader(cards: cards)

        var target: (x: Double, y: Double)?
        if let ra = value("RA_OBJ").flatMap(Double.init), let dec = value("DEC_OBJ").flatMap(Double.init), let at = SkyCoordinates(header)?.pixelOnTangentPlane(ra, dec),
           (0.5...Double(size[0]) + 0.5).contains(at.x), (0.5...Double(size[1]) + 0.5).contains(at.y) { target = (at.x - 0.5, at.y - 0.5) }
        self.target = target
    }

    /// The pixels of a star: from the brightest one next to it downhill, not to go over to its neighbours, while they stand out from the background and are not too faint for it.
    /// - Parameter reach: How far from there it may begin: the coordinates are good to a tenth of a pixel, and further on it would be a brighter neighbour.
    static func aperture(_ image: [Double], width: Int, height: Int, around target: (x: Double, y: Double), reach: Double) -> [Bool] {
        var result = [Bool](repeating: false, count: image.count)
        let sorted = image.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return result }
        let level = sorted[sorted.count / 2], deviations = sorted.map { abs($0 - level) }.sorted()
        let near = image.indices.filter { image[$0].isFinite && hypot(Double($0 % width) + 0.5 - target.x, Double($0 / width) + 0.5 - target.y) <= reach }
        guard let peak = near.max(by: { image[$0] < image[$1] }) else { return result }
        func neighbours(_ i: Int) -> [Int] {
            let x = i % width, y = i / width
            return (x > 0 ? [i - 1] : []) + (x < width - 1 ? [i + 1] : []) + (y > 0 ? [i - width] : []) + (y < height - 1 ? [i + width] : [])
        }
        let least = max(level + 3 * 1.4826 * deviations[deviations.count / 2], level + 0.05 * (image[peak] - level))
        var next = [peak], found = 1
        result[peak] = true
        while let i = next.popLast() {
            for other in neighbours(i) where !result[other] && image[other] > least && image[other] <= image[i] {
                result[other] = true
                found += 1
                next.append(other)
            }
        }
        // Too faint for that
        if found < 4 { for i in neighbours(peak) where image[i].isFinite { result[i] = true } }
        return result
    }

    /// A plane at x = y = 0, fitted without what stands out from it. The median if there are not enough pixels for a plane.
    static func level(_ values: [Double], _ xs: [Double], _ ys: [Double]) -> Double {
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return sorted.isEmpty ? .nan : (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        }
        let all = values.indices.filter { values[$0].isFinite }
        var used = all, result = median(all.map { values[$0] })
        for _ in 0..<3 {
            guard used.count >= 8 else { break }
            let n = Double(used.count)
            var mx = 0.0, my = 0.0, mv = 0.0
            for i in used { mx += xs[i] / n; my += ys[i] / n; mv += values[i] / n }
            var xx = 0.0, xy = 0.0, yy = 0.0, xv = 0.0, yv = 0.0
            for i in used {
                let x = xs[i] - mx, y = ys[i] - my, v = values[i] - mv
                xx += x * x; xy += x * y; yy += y * y; xv += x * v; yv += y * v
            }
            // Not if they are nearly in a line
            let determinant = xx * yy - xy * xy
            guard determinant > 0.01 * pow((xx + yy) / 2, 2), xx + yy > n else { break }
            let a = (xv * yy - yv * xy) / determinant, b = (yv * xx - xv * xy) / determinant, c = mv - a * mx - b * my
            result = c
            let left = all.map { abs(values[$0] - c - a * xs[$0] - b * ys[$0]) }, limit = 3 * 1.4826 * median(left)
            let kept = zip(all, left).filter { $0.1 <= limit }.map(\.0)
            if kept == used { break }
            used = kept
        }
        return result
    }

    /// The edges of the chosen pixels, as an SVG path with y going down.
    static func outline(_ pixels: [Bool], width: Int, height: Int) -> String {
        func isIn(_ x: Int, _ y: Int) -> Bool { (0..<width).contains(x) && (0..<height).contains(y) && pixels[y * width + x] }
        var path = ""
        for i in pixels.indices where pixels[i] {
            let x = i % width, y = i / width, top = height - 1 - y
            if !isIn(x, y + 1) { path += "M\(x) \(top)h1" }
            if !isIn(x, y - 1) { path += "M\(x) \(top + 1)h1" }
            if !isIn(x - 1, y) { path += "M\(x) \(top)v1" }
            if !isIn(x + 1, y) { path += "M\(x + 1) \(top)v1" }
        }
        return path
    }
}

private extension SkyCoordinates {
    /// The way back from the sky, only for the plain projection that these files have.
    func pixelOnTangentPlane(_ longitude: Double, _ latitude: Double) -> (x: Double, y: Double)? {
        guard projection == "TAN", a.isEmpty, b.isEmpty, xi.isEmpty, eta.isEmpty else { return nil }
        let d = latitude * .pi / 180, d0 = center[1] * .pi / 180, da = (longitude - center[0]) * .pi / 180
        let depth = sin(d) * sin(d0) + cos(d) * cos(d0) * cos(da), determinant = matrix[0] * matrix[3] - matrix[1] * matrix[2]
        guard depth > 0, determinant != 0 else { return nil }
        let x = cos(d) * sin(da) / depth * 180 / .pi, y = (sin(d) * cos(d0) - cos(d) * sin(d0) * cos(da)) / depth * 180 / .pi
        return (pixel[0] + (matrix[3] * x - matrix[1] * y) / determinant, pixel[1] + (matrix[0] * y - matrix[2] * x) / determinant)
    }
}

/// What there is to show of such a file.
struct PixelCurve {
    let file: PixelFile
    /// The median of the good images, or of some of them.
    let typical: [Double]
    /// The pixels summed.
    let aperture: [Bool]
    let plot: Plot
}

extension FITSFile {
    /// More values than that take too long to read.
    private static let mostPixels = 40_000_000

    /// Values of a column in some rows, by pieces that fit the memory.
    private func forRows(_ column: FITSColumn, of file: PixelFile, _ rows: [Int], _ body: (Int, UnsafeBufferPointer<Float>) -> Void) throws {
        let size = file.width * file.height, most = max(1, 2_000_000 / size)
        var values: [Float] = [], start = 0
        while start < rows.count {
            // Those next to each other are read at once
            var end = start + 1
            while end < rows.count, end - start < most, rows[end] == rows[end - 1] + 1 { end += 1 }
            let count = (end - start) * size
            if values.count < count { values = [Float](repeating: .nan, count: count) }
            try readFloats(column, of: file.table, row: rows[start], into: &values, count: count)
            values.withUnsafeBufferPointer { values in for i in start..<end { body(i, UnsafeBufferPointer(rebasing: values[((i - start) * size)..<((i - start + 1) * size)])) } }
            start = end
        }
    }

    /// The light of the star at each time, in the pixels chosen by the pipeline or found here. Nil if it is not such a table.
    func pixelCurve(_ hdu: FITSHDU) -> PixelCurve? {
        guard let file = PixelFile(hdu, primary: hdus.first) else { return nil }
        return try? pixelCurve(file)
    }

    private func pixelCurve(_ file: PixelFile) throws -> PixelCurve? {
        let size = file.width * file.height, step = max(1, (file.count * size + Self.mostPixels - 1) / Self.mostPixels), rows = Array(stride(from: 0, to: file.count, by: step))
        let allTimes = try readColumn(file.time, of: file.table, count: file.count), allFlags = try file.quality.map { try readColumn($0, of: file.table, count: file.count) }
        let times = rows.map { allTimes[$0] }, flags = allFlags.map { flags in rows.map { flags[$0] } }

        // Those with no flags, unless there are too few
        var good = rows.indices.filter { times[$0].isFinite && flags?[$0] ?? 0 == 0 }
        if good.count < 5 { good = rows.indices.filter { times[$0].isFinite } }
        let sampled = stride(from: 0, to: good.count, by: max(1, good.count / 200)).map { rows[good[$0]] }
        var samples: [[Float]] = []
        try forRows(file.flux, of: file, sampled) { _, values in if values.contains(where: \.isFinite) { samples.append(Array(values)) } }
        guard !samples.isEmpty else { return nil }
        let typical = (0..<size).map { i -> Double in
            let values = samples.map { $0[i] }.filter(\.isFinite).sorted()
            return values.isEmpty ? .nan : Double(values[values.count / 2])
        }

        var pipeline: [Bool]?
        if let hdu = hdus.first(where: { $0.name?.uppercased() == "APERTURE" }), case .image(let axes, _) = hdu.content, axes == [file.width, file.height] {
            let chosen = try readPixels(hdu, start: [1, 1], count: size).map { (Int64(exactly: $0) ?? 0) & 2 != 0 }
            if chosen.contains(true) { pipeline = chosen }
        }
        let aperture = pipeline ?? PixelFile.aperture(typical, width: file.width, height: file.height, around: file.target ?? (Double(file.width) / 2, Double(file.height) / 2),
                                                      reach: file.target == nil ? 1.6 : 0.75)
        let chosen = aperture.indices.filter { aperture[$0] }
        guard !chosen.isEmpty else { return nil }

        // The background is that of the fainter half of the pixels, about the middle of those summed
        let sorted = typical.filter(\.isFinite).sorted(), middle = sorted[sorted.count / 2], width = file.width
        var sky = file.isBackgroundSubtracted ? [] : typical.indices.filter { typical[$0] < middle && !aperture[$0] }
        if sky.count > 1000 { sky = stride(from: 0, to: sky.count, by: sky.count / 500).map { [sky] in sky[$0] } }
        let x0 = chosen.reduce(0) { $0 + Double($1 % width) } / Double(chosen.count), y0 = chosen.reduce(0) { $0 + Double($1 / width) } / Double(chosen.count)
        let xs = sky.map { Double($0 % width) - x0 }, ys = sky.map { Double($0 / width) - y0 }, usual = sky.map { typical[$0] }
        // What the image has always is found once, and only its changes in each one: stars that are in these pixels would distort them otherwise
        let always = sky.isEmpty ? 0 : PixelFile.level(usual, xs, ys)
        var flux = [Double](repeating: .nan, count: rows.count)
        try forRows(file.flux, of: file, rows) { row, values in
            let level = sky.isEmpty ? 0 : always + PixelFile.level(sky.indices.map { Double(values[sky[$0]]) - usual[$0] }, xs, ys)
            // Where any of them has no value there is no sum
            flux[row] = chosen.reduce(0) { $0 + Double(values[$1]) } - level * Double(chosen.count)
        }

        let series = Plot.Series(x: times, y: flux)
        var plot = Plot(kind: "Light curve", series: [series], style: .points, xLabel: Self.label(file.time.name, unit: file.time.unit), yLabel: Self.label(file.flux.name, unit: file.flux.unit))
        plot.dates = DateAxis(file.time, file.table.header, times: times)
        plot.notes = ["the sum of the \(chosen.count) pixels outlined below, " + (pipeline != nil ? "chosen by the pipeline" : file.target != nil ? "found around the target" : "found around the middle")
            + (file.isBackgroundSubtracted || sky.isEmpty ? "" : ", without the background")]
        if step > 1 { plot.notes.append("one of every \(step) images is used") }
        separate(&plot, series, flags: flags, bands: nil)
        return PixelCurve(file: file, typical: typical, aperture: aperture, plot: plot)
    }

    /// The typical image, and then as many of the others as asked for, evenly spread, with their titles.
    func pixelPlanes(_ curve: PixelCurve, atMost count: Int) throws -> (planes: [FITSPlane], titles: [String]) {
        let file = curve.file, count = max(0, min(count, file.count))
        func plane(_ pixels: [Float]) -> FITSPlane {
            FITSPlane(width: file.width, height: file.height, pixels: pixels, binning: 1, planeIndex: 0, planeCount: 1, isIncomplete: false)
        }
        var planes = [plane(curve.typical.map(Float.init))], titles = ["median of the images"]
        let rows = count > 1 ? (0..<count).map { $0 * (file.count - 1) / (count - 1) } : []
        guard !rows.isEmpty else { return (planes, titles) }
        let times = try readColumn(file.time, of: file.table, count: file.count), format = ISO8601DateFormatter()
        format.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withSpaceBetweenDateAndTime]
        try forRows(file.flux, of: file, rows) { i, values in
            // Some have nothing in them
            guard values.contains(where: \.isFinite) else { return }
            planes.append(plane(Array(values)))
            let time = times[rows[i]], date = curve.plot.dates.map { $0.zero + time * $0.unit }.flatMap { $0.isFinite && abs($0) < 1e11 ? format.string(from: Date(timeIntervalSince1970: $0)) : nil }
            titles.append("image \(rows[i] + 1) of \(file.count)" + (time.isFinite ? String(format: ", %@ %.4f", file.time.name, time) : "") + (date.map { ", " + $0 } ?? ""))
        }
        return (planes, titles)
    }
}
