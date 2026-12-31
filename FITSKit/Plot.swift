import CFITSIO
import Foundation

/// Data to be drawn as a graph.
public struct Plot {
    public enum Style { case line, steps, points }

    /// What a point of an alert is, those over the others going last.
    enum Mark: String, CaseIterable { case limit, forced, detection, current }

    public struct Series {
        public var x: [Double]
        /// Not a number where undefined, to break the line there.
        public var y: [Double]
        public var error: [Double]?
        /// Points the file marks as bad: shown dimmed, and not taken into account for the range.
        public var isFlagged = false
        /// Of light curves in several of them. It may be empty.
        var band: String?
        var colour: BandColour?
        /// Of alerts only.
        var mark: Mark?

        init(x: [Double], y: [Double], error: [Double]? = nil) {
            self.x = x
            self.y = y
            self.error = error?.count == y.count ? error : nil
        }
    }

    public var kind: String
    public var series: [Series]
    public var style: Style = .line
    public var xLabel: String
    public var yLabel: String
    public var invertedY = false
    /// Set when the horizontal axis is one of wavelengths.
    var wavelengthUnit: String?
    /// Whether the wavelengths are known to be the vacuum ones, and not those in the air.
    var isVacuum = false
    /// The times as dates, if it is known what they are counted from.
    var dates: DateAxis?
    /// Whether it is in the cells of the first row, and there are others.
    var isOfFirstRow = false
    /// Remarks on how the data were understood, shown under the graph.
    public var notes: [String] = []

    public var pointCount: Int { series.reduce(0) { $0 + $1.x.count } }
}

// MARK: - Units

enum Units {
    private static let names: [String: String] = [
        "angstrom": "Å", "angstroms": "Å", "a": "Å", "aa": "Å", "ang": "Å", "0.1nm": "Å", "0.1 nm": "Å",
        "nm": "nm", "nanometer": "nm", "nanometers": "nm",
        "um": "µm", "micron": "µm", "microns": "µm", "micrometer": "µm", "mum": "µm",
        "m": "m", "cm": "cm", "mm": "mm", "kev": "keV", "ev": "eV", "hz": "Hz", "ghz": "GHz", "mhz": "MHz",
    ]

    static func wavelength(_ unit: String) -> String {
        names[unit.trimmingCharacters(in: .whitespaces).lowercased()] ?? unit
    }

    static func isSpectral(_ unit: String) -> Bool {
        names[unit.trimmingCharacters(in: .whitespaces).lowercased()] != nil
    }

    /// The unit a column says it is in by the end of its name: wave_nm, lambda(um)
    static func fromName(_ name: String) -> String? {
        guard let suffix = normalizeName(name).split(separator: "_").dropFirst().last else { return nil }
        return names[String(suffix)]
    }

    /// The likely unit of wavelengths with none declared.
    static func guess(_ values: [Double]) -> String? {
        let finite = values.filter { $0.isFinite && $0 > 0 }
        guard !finite.isEmpty else { return nil }
        let middle = finite.sorted()[finite.count / 2]
        if middle < 1e-3 { return "m" }
        if middle < 50 { return "µm" }
        return "Å"
    }

    static func pretty(_ unit: String) -> String {
        unit.replacingOccurrences(of: "Angstrom", with: "Å", options: .caseInsensitive)
            .replacingOccurrences(of: "**", with: "^")
    }
}

// MARK: - Extraction

extension FITSFile {
    private static let waveNames = [
        "wavelength", "wave", "lambda", "lam", "wl", "wavelength_air", "wavelength_vac", "wave_air", "wave_vac",
        "awav", "angstrom", "ang",
    ]
    private static let logWaveNames = ["loglam", "log_lambda", "log_wave"]
    private static let fluxNames = [
        "flux", "flx", "f_lambda", "flambda", "flux_density", "fluxcal", "flux_cal", "flux_reduced", "flux_norm",
        "norm_flux", "normalized_flux", "normalised_flux", "norm", "normalized", "normalised", "spec", "spectrum",
        "intensity", "net", "counts", "f",
    ]
    private static let errorNames = [
        "flux_error", "flux_err", "fluxerror", "fluxerr", "err_flux", "eflux", "e_flux", "err_reduced", "error",
        "err", "stat_err", "sigma", "uncertainty", "noise", "err_norm",
    ]
    private static let timeNames = ["time", "bjd", "hjd", "jd", "mjd", "btjd", "barytime", "tmid"]
    private static let brightnessNames = [
        // Magnitudes go first where there are both
        "pdcsap_flux", "kspsap_flux", "det_flux", "sap_flux", "mag", "magnitude", "flux", "rate", "counts",
        // As measured, before it was converted to other bands: APPLAUSE and DASCH
        "natmag", "magcal_magdep",
    ]

    /// In some band, if there is nothing else.
    private static func isBandMagnitude(_ column: FITSColumn) -> Bool {
        let name = column.normalizedName
        return name.hasPrefix("mag_") && [TFLOAT, TDOUBLE].contains(column.typeCode)
            && !["err", "lim", "sig", "unc", "rms", "corr", "zp", "flag"].contains(where: name.contains)
    }

    /// Enough for any real spectrum or light curve, and fast enough to read.
    private static let maxPoints = 2_000_000
    private static let maxSeries = 200

    /// The graph to show for an HDU, or nil when it is not a spectrum or a light curve.
    public func plot(for hdu: FITSHDU) -> Plot? {
        guard hdu.hasData else { return nil }
        let plot: Plot?
        switch hdu.content {
        case .image(let axes, _): plot = try? imagePlot(hdu, axes: axes)
        case .table(let rows, let columns): plot = pixelCurve(hdu)?.plot ?? (try? tablePlot(hdu, rows: rows, columns: columns)) ?? alert(hdu, rows: rows, columns: columns)
        }
        return plot.flatMap(Self.cleaned)
    }

    /// Nil if there is nothing left to show.
    static func cleaned(_ plot: Plot) -> Plot? {
        var plot = plot
        plot.series = plot.series.map { cleaned($0, keepsGaps: plot.style != .points) }.filter { series in
            let count = series.y.lazy.filter(\.isFinite).prefix(2).count
            return count > 1 || (series.isFlagged || series.band != nil || series.mark != nil) && count > 0
        }
        return plot.series.isEmpty ? nil : plot
    }

    private func alert(_ hdu: FITSHDU, rows: Int, columns: [FITSColumn]) -> Plot? {
        guard isConverted, var plot = try? alertPlot(hdu, row: 0, columns: columns) else { return nil }
        plot.isOfFirstRow = rows > 1
        return plot
    }

    /// Drops points with no place on the axis, and the zeros padding the ends of a spectrum. Undefined values only stay if they are to break a line.
    private static func cleaned(_ series: Plot.Series, keepsGaps: Bool) -> Plot.Series {
        var range = series.y.startIndex..<min(series.x.count, series.y.count)
        // Dimmed points of a spectrum may well be zeros
        let isDots = keepsGaps && series.isFlagged
        if !isDots, let first = series.y.firstIndex(where: { $0 != 0 && $0.isFinite }),
           let last = series.y.lastIndex(where: { $0 != 0 && $0.isFinite }), first < last {
            range = first..<min(last + 1, range.upperBound)
        }
        let good = range.filter { series.x[$0].isFinite && (keepsGaps && !isDots || series.y[$0].isFinite) }
        var result = Plot.Series(x: good.map { series.x[$0] }, y: good.map { series.y[$0] },
                                 error: series.error.map { error in good.map { error[$0] } })
        (result.isFlagged, result.band, result.colour, result.mark) = (series.isFlagged, series.band, series.colour, series.mark)
        return result
    }

    // MARK: Images

    private func imagePlot(_ hdu: FITSHDU, axes: [Int]) throws -> Plot? {
        // Axes of one pixel carry no data
        let long = axes.indices.filter { axes[$0] > 1 }
        guard let main = long.first else { return nil }
        let start = [Int](repeating: 1, count: axes.count)

        func row(_ index: Int) throws -> [Double] {
            var start = start
            if long.count > 1 { start[long[1]] = index + 1 }
            return try readPixels(hdu, start: start, count: min(axes[main], Self.maxPoints))
        }

        let fluxLabel = Self.label("Flux", unit: hdu.header.string("BUNIT"))

        if long.count == 1 {
            let flux = try row(0)
            return axisPlot(hdu, axis: main + 1, rows: [flux], label: fluxLabel)
        }

        guard main == 0 else { return nil }
        let nx = axes[0], ny = axes[long[1]]
        let header = hdu.header
        let wat0 = header.irafAttributes(0).lowercased()
        let isMultispec = (header.string("CTYPE1") ?? "").uppercased().hasPrefix("MULTISPE")
            || wat0.contains("multispec") || wat0.contains("equispec") || header.string("APNUM2") != nil

        if isMultispec {
            let rows = try (0..<min(ny, Self.maxSeries)).map(row)
            let solutions = IRAFMultispec.parse(header.irafAttributes(2))
            guard !solutions.isEmpty else {
                return axisPlot(hdu, axis: 1, rows: rows, label: fluxLabel)
            }
            var approximate = false
            let series = rows.enumerated().map { i, flux -> Plot.Series in
                guard let solution = solutions[i + 1] else { return Plot.Series(x: [], y: []) }
                approximate = approximate || !solution.isExact
                return Plot.Series(x: (0..<flux.count).map { solution.wavelength(pixel: Double($0 + 1)) }, y: flux)
            }
            let attributes = header.irafAttributes(1).lowercased()
            let unit = header.string("CUNIT1").map(Units.wavelength)
                ?? (attributes.contains("angstrom") ? "Å" : nil)
            var plot = wavelengthPlot(series, unit: unit, label: fluxLabel)
            if ny > 1 { plot.notes.insert("\(ny) spectra", at: 0) }
            if approximate { plot.notes.append("wavelength function not supported, linear approximation used") }
            return plot
        }

        // A few versions of one spectrum above another: the spectrum proper comes first,
        // followed by its error, continuum, mask... in an order that depends on the survey
        if ny <= 12 || (long.count == 2 && nx >= 100 * ny && ny <= 50), nx >= 20 * ny, hasSpectralAxis(hdu) {
            var plot = axisPlot(hdu, axis: 1, rows: [try row(0)], label: fluxLabel)
            plot?.notes.insert("row 1 of \(ny)", at: 0)
            return plot
        }

        // No axis in the header, but rows (or columns) of wavelength, flux and its error
        guard long.count == 2, header.string("CRVAL1") == nil else { return nil }
        var vectors: [[Double]] = []
        if (2...3).contains(ny), nx >= 20 {
            vectors = try (0..<ny).map(row)
        } else if (2...3).contains(nx), ny >= 20, ny * nx <= Self.maxPoints {
            let all = try readPixels(hdu, start: start, count: nx * ny)
            vectors = (0..<nx).map { column in (0..<ny).map { all[$0 * nx + column] } }
        }
        guard vectors.count >= 2, Self.isIncreasing(vectors[0]) else { return nil }
        return wavelengthPlot([Plot.Series(x: vectors[0], y: vectors[1], error: vectors.count > 2 ? vectors[2] : nil)],
                              unit: nil, label: fluxLabel)
    }

    private static func isIncreasing(_ values: [Double]) -> Bool {
        values.allSatisfy { $0.isFinite && $0 > 0 } && zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
    }

    private func hasSpectralAxis(_ hdu: FITSHDU) -> Bool {
        if companionWavelengths(hdu) != nil { return true }
        return SpectralAxis(hdu.header, axis: 1)?.isSpectral == true
            || inheritedAxis(hdu)?.isSpectral == true
    }

    /// The axis given in a primary header with no data of its own, for extensions that lack one.
    private func inheritedAxis(_ hdu: FITSHDU) -> SpectralAxis? {
        guard hdu.index > 0, let primary = hdus.first, !primary.hasData, hdu.header.string("CRVAL1") == nil else { return nil }
        return SpectralAxis(primary.header, axis: 1)
    }

    /// Wavelengths kept in an extension next to the flux: FLUX and WAVELENGTH, B_FLUX and B_WAVELENGTH...
    private func companionWavelengths(_ hdu: FITSHDU) -> FITSHDU? {
        guard let name = hdu.header.string("EXTNAME")?.uppercased(), name.contains("FLUX"),
              case .image(let axes, _) = hdu.content else { return nil }
        let wanted = ["WAVELENGTH", "WAVE", "LAMBDA"].map { name.replacingOccurrences(of: "FLUX", with: $0) }
        return hdus.first {
            guard let other = $0.header.string("EXTNAME")?.uppercased(), wanted.contains(other),
                  case .image(let otherAxes, _) = $0.content else { return false }
            return otherAxes == [axes[0]]
        }
    }

    private func axisPlot(_ hdu: FITSHDU, axis: Int, rows: [[Double]], label: String) -> Plot? {
        if let companion = companionWavelengths(hdu),
           let wave = try? readPixels(companion, start: [1], count: rows[0].count) {
            return wavelengthPlot(rows.map { Plot.Series(x: wave, y: $0) },
                                  unit: companion.header.string("BUNIT").map(Units.wavelength), label: label,
                                  isVacuum: Self.isVacuum(hdu.header))
        }
        guard let solution = SpectralAxis(hdu.header, axis: axis) ?? inheritedAxis(hdu) else {
            return Plot(kind: "1D data", series: rows.map { Plot.Series(x: (0..<$0.count).map { Double($0 + 1) }, y: $0) },
                        xLabel: "Pixel", yLabel: label)
        }
        let series = rows.map { Plot.Series(x: (0..<$0.count).map { solution.value(pixel: Double($0 + 1)) }, y: $0) }
        guard solution.isSpectral else {
            return Plot(kind: "1D data", series: series,
                        xLabel: Self.label(solution.name ?? "Axis \(axis)", unit: solution.unit), yLabel: label)
        }
        return wavelengthPlot(series, unit: solution.unit, label: label, name: solution.quantity,
                              isVacuum: solution.isVacuum || Self.isVacuum(hdu.header))
    }

    private func wavelengthPlot(_ series: [Plot.Series], unit: String?, label: String,
                                name: String = "Wavelength", isVacuum: Bool = false) -> Plot {
        var plot = Plot(kind: "Spectrum", series: series, xLabel: name, yLabel: label)
        plot.isVacuum = isVacuum
        let ordered = series.map(Self.ordered)
        if ordered.contains(where: { $0 != nil }) {
            plot.series = zip(series, ordered).map { $1 ?? $0 }
            plot.notes.append("points are sorted by \(name.lowercased())")
        }
        if name == "Wavelength" { plot.wavelengthUnit = unit ?? Units.guess(series.first?.x ?? []) }
        if let unit = unit {
            plot.xLabel = Self.label(name, unit: unit)
        } else if name == "Wavelength", let guess = Units.guess(series.first?.x ?? []) {
            plot.xLabel = Self.label(name, unit: guess)
            plot.notes.append("no wavelength unit given, assumed \(guess)")
        }
        return plot
    }

    /// Separate measurements in the order of their wavelengths, for the line not to go back and forth. Nil if they are in order already.
    /// Orders of a spectrum one after another go back once for each, and are left as they are: those that overlap would be mixed.
    private static func ordered(_ series: Plot.Series) -> Plot.Series? {
        // Drawn as dots
        guard !series.isFlagged else { return nil }
        let known = series.x.indices.filter { series.x[$0].isFinite && series.y[$0].isFinite }
        var up = 0, down = 0
        for (a, b) in zip(known, known.dropFirst()) {
            if series.x[b] > series.x[a] { up += 1 } else if series.x[b] < series.x[a] { down += 1 }
        }
        guard min(up, down) * 50 > up + down else { return nil }
        let order = known.sorted { (series.x[$0], $0) < (series.x[$1], $1) }
        return Plot.Series(x: order.map { series.x[$0] }, y: order.map { series.y[$0] }, error: series.error.map { error in order.map { error[$0] } })
    }

    static func isVacuum(_ header: FITSHeader) -> Bool {
        header.double("VACUUM") == 1 || header.string("VACUUM") == "T"
            || (header.string("AIRORVAC") ?? "").lowercased().hasPrefix("vac")
    }

    static func label(_ name: String, unit: String?) -> String {
        // Magnitudes are often in magnitudes
        if unit?.lowercased() == name.lowercased() { return name }
        guard let unit = unit, !unit.isEmpty else { return name }
        return "\(name), \(Units.pretty(unit))"
    }

    // MARK: Tables

    private func tablePlot(_ hdu: FITSHDU, rows: Int, columns: [FITSColumn]) throws -> Plot? {
        let numeric = columns.filter { $0.isNumeric && ($0.repeatCount > 0 || $0.isVariableLength) }

        func find(_ names: [String], in columns: [FITSColumn]) -> FITSColumn? {
            for name in names {
                if let column = columns.first(where: { $0.normalizedName == name }) { return column }
            }
            return nil
        }

        let isPHA = (hdu.header.string("HDUCLAS1") ?? hdu.name ?? "").uppercased().hasPrefix("SPECTRUM")
        if isPHA, let channel = find(["channel", "pi", "pha"], in: numeric),
           let counts = find(["rate", "counts", "flux"], in: numeric) {
            let errors = find(["stat_err", "error"], in: numeric)
            let series = try tableSeries(hdu, rows: rows, x: channel, y: counts, error: errors)
            return Plot(kind: "X-ray spectrum", series: series, style: .steps, xLabel: "Channel",
                        yLabel: Self.label(counts.name, unit: counts.unit))
        }

        if let low = find(["energ_lo"], in: numeric), let area = find(["specresp"], in: numeric) {
            let series = try tableSeries(hdu, rows: rows, x: low, y: area, error: nil)
            return Plot(kind: "Effective area", series: series, style: .steps,
                        xLabel: Self.label("Energy", unit: low.unit), yLabel: Self.label(area.name, unit: area.unit))
        }

        let logWave = find(Self.logWaveNames, in: numeric)
        let wave = find(Self.waveNames, in: numeric) ?? (logWave != nil ? nil : numeric.first {
            $0.normalizedName.hasPrefix("wave") || $0.normalizedName.hasPrefix("lambda")
        })
        if let x = wave ?? logWave {
            let flux = find(Self.fluxNames, in: numeric) ?? numeric.first {
                let name = $0.normalizedName
                return name.contains("flux") && !["err", "ivar", "var", "mask", "qual", "sig"].contains(where: name.contains)
            }
            guard let flux = flux, flux.index != x.index else { return nil }
            let error = find(Self.errorNames, in: numeric)
            let ivar = error == nil ? find(["ivar", "inverse_variance"], in: numeric) : nil

            var series = try tableSeries(hdu, rows: rows, x: x, y: flux, error: error ?? ivar)
            var unit = x.unit.map(Units.wavelength) ?? Units.fromName(x.name)
            if wave == nil {
                series = series.map { Plot.Series(x: $0.x.map { pow(10, $0) }, y: $0.y, error: $0.error) }
                // The unit, if any, is that of a logarithm: "log10(Angstrom)"
                unit = "Å"
            }
            if ivar != nil {
                series = series.map {
                    Plot.Series(x: $0.x, y: $0.y, error: $0.error?.map { $0 > 0 ? 1 / $0.squareRoot() : .nan })
                }
            }
            let count = series.count
            var remark: String?
            if count == 1, let complete = find(["complete"], in: numeric), complete.repeatCount == 1 {
                (series, remark) = Self.separateIncomplete(series[0], complete: try readColumn(complete, of: hdu, count: series[0].y.count))
            }
            var plot = wavelengthPlot(series, unit: unit, label: Self.label(flux.name, unit: flux.unit),
                                      // Logarithms are the SDSS way, and its wavelengths are vacuum ones
                                      isVacuum: wave == nil || x.normalizedName.contains("vac") || Self.isVacuum(hdu.header))
            if count > 1 { plot.notes.insert("\(rows) spectra", at: 0) }
            if let remark = remark { plot.notes.insert(remark, at: 0) }
            return plot
        }

        let scalars = numeric.filter { $0.repeatCount == 1 }
        if let time = find(Self.timeNames, in: scalars), let flux = find(Self.brightnessNames, in: scalars) ?? scalars.first(where: Self.isBandMagnitude) {
            let error = find(["\(flux.normalizedName)_err", "\(flux.normalizedName)err", "error", "err", "\(flux.normalizedName)_error"]
                             + (flux.isMagnitude ? ["magerr", "mag_err"] : []), in: scalars)
            let series = try tableSeries(hdu, rows: rows, x: time, y: flux, error: error)
            var plot = Plot(kind: "Light curve", series: series, style: .points,
                            xLabel: Self.label(time.name, unit: time.unit), yLabel: Self.label(flux.name, unit: flux.unit),
                            invertedY: flux.isMagnitude)
            plot.dates = DateAxis(time, hdu.header, times: series.flatMap(\.x))
            if let all = series.first {
                let flags = try find(["quality", "sap_quality"], in: scalars).map { try readColumn($0, of: hdu, count: all.y.count) }
                separate(&plot, all, flags: flags, bands: try FITSColumn.bandColumn(in: columns).flatMap { RowBands(try readTexts($0, of: hdu, count: all.y.count).map($0.bandName)) })
            }
            return plot
        }
        return nil
    }

    /// Splits a light curve into good and bad points, by the flags of Kepler and TESS: zero is good; and the good ones by their bands.
    func separate(_ plot: inout Plot, _ series: Plot.Series, flags: [Double]?, bands: RowBands?) {
        let measured = series.y.indices.filter { series.x[$0].isFinite && series.y[$0].isFinite }
        var bad = flags.map { flags in measured.filter { flags[$0] != 0 } } ?? []
        // With most of the points flagged the column must mean something else
        if bad.count * 2 >= measured.count { bad = [] }
        let good = bad.isEmpty ? measured : measured.filter { flags?[$0] == 0 }

        func part(_ indices: [Int]) -> Plot.Series {
            Plot.Series(x: indices.map { series.x[$0] }, y: indices.map { series.y[$0] },
                        error: series.error.map { error in indices.map { error[$0] } })
        }
        var split: [Plot.Series] = []
        if let bands = bands {
            var rows = [[Int]](repeating: [], count: bands.names.count)
            for i in good { rows[bands.places[i]].append(i) }
            let used = rows.indices.filter { !rows[$0].isEmpty }
            for (i, colour) in zip(used, BandColour.of(used.map { bands.names[$0] })) {
                var series = part(rows[i])
                (series.band, series.colour) = (bands.names[i], colour)
                split.append(series)
            }
        }
        guard !bad.isEmpty || split.count > 1 else { return }
        plot.series = split.count > 1 ? split : [part(good)]
        guard !bad.isEmpty else { return }
        var flagged = part(bad)
        flagged.isFlagged = true
        plot.series.insert(flagged, at: 0)
        plot.notes.append("\(bad.count) points with quality flags are dimmed")
    }

    /// Takes the measurements that lost some pixels out of a spectrum, as those of SPHEREx made by lcserver have them: their fluxes are too low.
    /// The good ones go first. With fewer than a tenth of these there would be nothing to see, and all stay together.
    private static func separateIncomplete(_ series: Plot.Series, complete: [Double]) -> ([Plot.Series], String?) {
        let measured = series.y.indices.filter { series.x[$0].isFinite && series.y[$0].isFinite }
        // Another meaning of the name
        guard complete.allSatisfy({ $0 == 0 || $0 == 1 }) else { return ([series], nil) }
        let good = measured.filter { complete[$0] == 1 }, bad = measured.filter { complete[$0] == 0 }
        guard !bad.isEmpty else { return ([series], nil) }
        let share = "\(bad.count) of \(measured.count) points are incomplete"
        guard good.count > 1, good.count * 10 >= measured.count else { return ([series], share + ", and may be too low") }
        func part(_ indices: [Int]) -> Plot.Series {
            Plot.Series(x: indices.map { series.x[$0] }, y: indices.map { series.y[$0] }, error: series.error.map { error in indices.map { error[$0] } })
        }
        var incomplete = part(bad)
        incomplete.isFlagged = true
        return ([part(good), incomplete], share + " and dimmed")
    }

    /// Either one series from scalar cells, or one per row from cells holding whole arrays.
    private func tableSeries(_ hdu: FITSHDU, rows: Int, x: FITSColumn, y: FITSColumn,
                             error: FITSColumn?) throws -> [Plot.Series] {
        if y.repeatCount == 1 {
            guard x.repeatCount == 1 else { return [] }
            let count = min(rows, Self.maxPoints)
            return [Plot.Series(x: try readColumn(x, of: hdu, count: count),
                                y: try readColumn(y, of: hdu, count: count),
                                error: try error.flatMap { $0.repeatCount == 1 ? try readColumn($0, of: hdu, count: count) : nil })]
        }

        // IUE and alike: the first wavelength and its step instead of an array
        let step = x.repeatCount != 1 ? nil : tableColumn(hdu, ["deltaw", "delta_w", "step"])
        var points = 0
        var result: [Plot.Series] = []
        for row in 0..<min(rows, Self.maxSeries) {
            let count = try cellLength(y, of: hdu, row: row)
            points += count
            guard points <= Self.maxPoints else { break }
            let wave: [Double]
            if x.repeatCount == 1 {
                guard let step = step else { return [] }
                let first = try readColumn(x, of: hdu, row: row, count: 1)[0]
                let delta = try readColumn(step, of: hdu, row: row, count: 1)[0]
                wave = (0..<count).map { first + Double($0) * delta }
            } else {
                guard try cellLength(x, of: hdu, row: row) == count else { continue }
                wave = try readColumn(x, of: hdu, row: row, count: count)
            }
            var errors: [Double]?
            if let error = error, try cellLength(error, of: hdu, row: row) == count {
                errors = try readColumn(error, of: hdu, row: row, count: count)
            }
            result.append(Plot.Series(x: wave, y: try readColumn(y, of: hdu, row: row, count: count), error: errors))
        }
        return result
    }

    private func tableColumn(_ hdu: FITSHDU, _ names: [String]) -> FITSColumn? {
        guard case .table(_, let columns) = hdu.content else { return nil }
        return columns.first { names.contains($0.normalizedName) && $0.isNumeric && $0.repeatCount == 1 }
    }
}
