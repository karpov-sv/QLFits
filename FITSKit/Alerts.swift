import CFITSIO
import CoreGraphics
import Foundation

/// Finds the light curves in the cells of a table, as alerts of ZTF and Rubin have them, by the names of the columns.
extension FITSColumn {
    /// Whether the cells may have files in them.
    var isBinary: Bool { typeCode == -TBYTE }
    /// Whether the cells have any number of texts, one after another.
    private var isTextList: Bool { typeCode == -TSTRING }
    /// Whether the cells have any number of values.
    private var isList: Bool { isNumeric && !isBinary && isVariableLength }
    fileprivate var isNumber: Bool { isNumeric && !isVariableLength && repeatCount == 1 }
    private var isReal: Bool { [TFLOAT, TDOUBLE].contains(abs(typeCode)) }

    /// What it is a field of, for columns made of structures.
    private var group: String { name.lastIndex(of: ".").map { String(name[..<$0]) } ?? "" }
    var ownName: String { name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? name }

    private func isAlong(_ other: FITSColumn) -> Bool { isList == other.isList && (!isList || group == other.group) }
    private func has(_ parts: String...) -> Bool {
        let own = ownName.lowercased()
        return parts.contains { own.contains($0) }
    }

    private var isError: Bool { has("err", "sig", "unc") }
    private var isTime: Bool { has("jd", "time", "tai") && !isError }
    private var isBrightness: Bool { (has("flux") || isMagnitude) && !isError && !has("lim", "ratio", "zp", "flag") }

    /// The times and the brightness among the lists that go together.
    static func lightCurve(in columns: [FITSColumn]) -> (x: FITSColumn, y: FITSColumn)? {
        let all = columns.filter(\.isList)
        // The forced photometry of ZTF is as counted in the images, and makes no light curve by itself
        let lists = all.filter { !$0.group.hasPrefix("fp_hist") } + all.filter { $0.group.hasPrefix("fp_hist") }
        for first in lists where first.isTime {
            let group = lists.filter(first.isAlong), bright = group.filter(\.isBrightness)
            // Next to that of the observation there may be times of its processing, with longer names
            guard let x = group.filter(\.isTime).min(by: { $0.name.count < $1.name.count }),
                  let y = bright.first(where: { $0.has("psf", "psflux") }) ?? bright.first else { continue }
            return (x, y)
        }
        return nil
    }

    /// The value of the alert itself, which is not in the list of the previous ones:
    /// candidate.magpsf for prv_candidates.magpsf, diaSource.psfFlux for prvDiaSources.psfFlux.
    func current(in columns: [FITSColumn]) -> FITSColumn? {
        func plain(_ group: String) -> String { group.lowercased().replacingOccurrences(of: "_", with: "") }
        let previous = plain(group)
        guard previous.hasPrefix("prv") || previous.hasPrefix("prev") else { return nil }
        return columns.first { column in
            let own = plain(column.group)
            return !own.isEmpty && !column.isVariableLength && column.ownName == ownName
                && ["prv", "prev", "previous"].contains { previous == $0 + own || previous == $0 + own + "s" }
        }
    }

    /// The same measured at the known place of the object, whether it was detected or not: prvDiaForcedSources.psfFlux for prvDiaSources.psfFlux.
    func forced(in columns: [FITSColumn]) -> FITSColumn? {
        let own = group.lowercased()
        guard isList, !own.isEmpty else { return nil }
        return columns.first {
            let other = $0.group.lowercased()
            return $0.isList && $0.ownName == ownName && other != own && other.replacingOccurrences(of: "forced", with: "") == own
        }
    }

    /// The forced photometry of ZTF, which is in counts, with the zero points that make them magnitudes.
    struct ForcedCounts {
        let x, counts, error, zeroPoint: FITSColumn
    }

    static func forcedCounts(x: FITSColumn, y: FITSColumn, in columns: [FITSColumn]) -> ForcedCounts? {
        guard y.isMagnitude, y.has("magpsf"), y.group.lowercased().hasPrefix("prv_candidate"),
              let counts = columns.first(where: { $0.isList && $0.ownName == "forcediffimflux" }) else { return nil }
        func other(_ name: String) -> FITSColumn? { columns.first { $0.isList && $0.isAlong(counts) && $0.ownName == name } }
        guard let time = other(x.ownName), let error = other("forcediffimfluxunc"), let zeroPoint = other("magzpsci") else { return nil }
        return ForcedCounts(x: time, counts: counts, error: error, zeroPoint: zeroPoint)
    }

    /// The faintest magnitudes that could be detected: diffmaglim for magpsf.
    func limits(in columns: [FITSColumn]) -> FITSColumn? {
        guard isMagnitude, has("psf") else { return nil }
        return columns.first { $0.isList && isAlong($0) && $0.isMagnitude && $0.has("maglim") }
    }

    /// The bands that the values in this column are in.
    func bands(in columns: [FITSColumn]) -> FITSColumn? {
        columns.first { ($0.isTextList || $0.isList && !$0.isReal) && $0.group == group && $0.has("fid", "filter", "band") }
    }

    /// ZTF has numbers for its bands.
    func bandName(_ value: String) -> String {
        ownName.lowercased() == "fid" ? ["1": "g", "2": "r", "3": "i"][value] ?? value : value
    }
}

extension FITSFile {
    private static let longestList = 100_000
    private static let mostCutouts = 6
    /// Of a file in a cell, as it is and decompressed, in bytes.
    private static let largestCutout = 20_000_000, largestFile = 50_000_000

    private struct AlertPoint {
        let x, y: Double
        var mark = Plot.Mark.detection
        let band: String
    }

    private func readList(_ column: FITSColumn, of hdu: FITSHDU, row: Int) throws -> [Double] {
        try readColumn(column, of: hdu, row: row, count: min(cellLength(column, of: hdu, row: row), Self.longestList))
    }

    private func readPoints(_ x: FITSColumn, _ y: FITSColumn, of hdu: FITSHDU, row: Int, columns: [FITSColumn], mark: Plot.Mark) throws -> [AlertPoint] {
        let xs = try readList(x, of: hdu, row: row), ys = try readList(y, of: hdu, row: row)
        guard xs.count == ys.count else { throw FITSError("The lists are of \(xs.count) and \(ys.count) values") }
        var bands: [String] = []
        if let column = y.bands(in: columns) {
            bands = column.isNumeric ? try readList(column, of: hdu, row: row).map { $0.isFinite ? String(format: "%.0f", $0) : "" }
                : cellText(column, of: hdu, row: row, separator: "\n").components(separatedBy: "\n")
            bands = bands.map(column.bandName)
        }
        return ys.indices.map { AlertPoint(x: xs[$0], y: ys[$0], mark: mark, band: bands.count == ys.count ? bands[$0] : "") }
    }

    /// The counts are of difference images, each with a zero point of its own. As the guide of the ZTF forced photometry advises,
    /// what is below three sigma is a limit of five.
    private func readForced(_ forced: FITSColumn.ForcedCounts, of hdu: FITSHDU, row: Int, columns: [FITSColumn]) throws -> [AlertPoint] {
        let points = try readPoints(forced.x, forced.counts, of: hdu, row: row, columns: columns, mark: .forced)
        let errors = try readList(forced.error, of: hdu, row: row), zeroPoints = try readList(forced.zeroPoint, of: hdu, row: row)
        guard errors.count == points.count, zeroPoints.count == points.count else { return [] }
        return zip(points, zip(errors, zeroPoints)).compactMap { point, other in
            let (error, zeroPoint) = other
            // Those that could not be measured are -99999
            guard point.y.isFinite, point.y > -99998, error.isFinite, error > 0, zeroPoint.isFinite, zeroPoint > 0 else { return nil }
            let isDetected = point.y >= 3 * error
            return AlertPoint(x: point.x, y: zeroPoint - 2.5 * log10(isDetected ? point.y : 5 * error), mark: isDetected ? .forced : .limit, band: point.band)
        }
    }

    /// The light curve in the cells of a row: the detections with that of the alert itself, the forced photometry and the limits. Nil if there is none.
    func alertPlot(_ hdu: FITSHDU, row: Int, columns: [FITSColumn]) throws -> Plot? {
        guard let (x, y) = FITSColumn.lightCurve(in: columns) else { return nil }
        var points = try readPoints(x, y, of: hdu, row: row, columns: columns, mark: .detection)
        if let column = y.limits(in: columns) {
            let limits = try readList(column, of: hdu, row: row)
            for (i, point) in points.enumerated() where limits.count == points.count && !point.y.isFinite && limits[i].isFinite {
                points[i] = AlertPoint(x: point.x, y: limits[i], mark: .limit, band: point.band)
            }
        }
        if let ownX = x.current(in: columns), let ownY = y.current(in: columns), ownX.isNumber, ownY.isNumber {
            let newX = try readColumn(ownX, of: hdu, row: row, count: 1)[0], newY = try readColumn(ownY, of: hdu, row: row, count: 1)[0]
            if newX.isFinite, newY.isFinite {
                let band = y.bands(in: columns)?.current(in: columns).map { $0.bandName(cellText($0, of: hdu, row: row)) } ?? ""
                // Some have it in the list as well
                if !points.contains(where: { $0.x == newX && $0.y.isFinite && $0.mark == .detection }) { points.append(AlertPoint(x: newX, y: newY, band: band)) }
                points.append(AlertPoint(x: newX, y: newY, mark: .current, band: band))
            }
        }
        if let forcedX = x.forced(in: columns), let forcedY = y.forced(in: columns) {
            points += try readPoints(forcedX, forcedY, of: hdu, row: row, columns: columns, mark: .forced)
        } else if let forced = FITSColumn.forcedCounts(x: x, y: y, in: columns) {
            let known = Set(points.filter { $0.mark == .limit }.map(\.x))
            points += try readForced(forced, of: hdu, row: row, columns: columns).filter { $0.mark == .forced || !known.contains($0.x) }
        }
        points = points.filter { $0.x.isFinite && $0.y.isFinite }
        guard !points.isEmpty else { return nil }

        var plot = Plot(kind: "Light curve", series: [], style: .points, xLabel: Self.label(x.ownName, unit: x.unit),
                        yLabel: Self.label(y.ownName, unit: y.unit), invertedY: y.isMagnitude)
        plot.dates = DateAxis(x, hdu.header, times: points.map(\.x))
        let bands = RowBands(points.map(\.band)), colours = BandColour.of(bands?.names ?? [])
        let isByBand = bands.map { $0.names != [""] } ?? false
        // What matters more is drawn over the rest
        for mark in Plot.Mark.allCases {
            for i in isByBand ? Array(colours.indices) : [0] {
                let own = points.indices.filter { points[$0].mark == mark && (!isByBand || bands?.places[$0] == i) }
                guard !own.isEmpty else { continue }
                var series = Plot.Series(x: own.map { points[$0].x }, y: own.map { points[$0].y })
                series.mark = mark
                if isByBand, let bands = bands { (series.band, series.colour) = (bands.names[i], colours[i]) }
                plot.series.append(series)
            }
        }
        return plot
    }

    // MARK: Cutouts

    struct Cutout {
        let name: String
        let plane: FITSPlane
    }

    /// The images in the cells of a row, each being a FITS file, which may be compressed. Those that cannot be read are left out.
    func cutouts(_ hdu: FITSHDU, row: Int) -> [Cutout] {
        guard isConverted, case .table(let rows, let columns) = hdu.content, row < rows else { return [] }
        return Array(columns.lazy.filter(\.isBinary).compactMap { column -> Cutout? in
            guard let plane = try? self.readCutout(column, of: hdu, row: row) else { return nil }
            return Cutout(name: column.name.hasSuffix(".stampData") ? String(column.name.dropLast(10)) : column.name, plane: plane)
        }.prefix(Self.mostCutouts))
    }

    private func readCutout(_ column: FITSColumn, of hdu: FITSHDU, row: Int) throws -> FITSPlane? {
        let count = try cellLength(column, of: hdu, row: row)
        guard count > 0, count <= Self.largestCutout else { return nil }
        // Most of the binary columns may well be of something else
        let start = try readBytes(column, of: hdu, row: row, count: min(count, 9))
        let isCompressed = start.starts(with: [0x1f, 0x8b])
        guard isCompressed || start.elementsEqual("SIMPLE  =".utf8) else { return nil }
        var data = Data(try readBytes(column, of: hdu, row: row, count: count))
        if isCompressed { data = try decompressed(data, atMost: Self.largestFile) }
        guard data.starts(with: Data("SIMPLE  =".utf8)) else { return nil }
        let file = try FITSFile(data: data, name: column.name)
        guard let image = file.hdus.first(where: { if case .image(let axes, _) = $0.content { return axes.count > 1 && $0.hasData } else { return false } }) else { return nil }
        return try file.readPlane(image, maxSize: 512)
    }
}
