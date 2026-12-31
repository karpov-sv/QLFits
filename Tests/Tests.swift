import CFITSIO
import JavaScriptCore
import XCTest
@testable import FITSKit

final class Tests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Writing of test files

    private func write(_ name: String = "test.fits", _ body: (UnsafeMutablePointer<fitsfile>, inout Int32) -> Void) throws -> URL {
        let url = directory.appendingPathComponent(name)
        var fptr: UnsafeMutablePointer<fitsfile>?
        var status: Int32 = 0
        ffdkinit(&fptr, url.path, &status)
        body(try XCTUnwrap(fptr), &status)
        ffclos(fptr, &status)
        XCTAssertEqual(status, 0)
        return url
    }

    private func image(_ fptr: UnsafeMutablePointer<fitsfile>, _ axes: [Int], _ values: [Double], _ cards: [String] = [],
                       _ status: inout Int32) {
        var naxes = axes
        ffcrim(fptr, DOUBLE_IMG, Int32(axes.count), &naxes, &status)
        for card in cards { ffprec(fptr, card, &status) }
        var values = values
        if !values.isEmpty { ffpprd(fptr, 1, 1, Int64(values.count), &values, &status) }
    }

    private func table(_ fptr: UnsafeMutablePointer<fitsfile>, _ columns: [(name: String, format: String, unit: String, values: [Double])],
                       rows: Int, name: String = "DATA", _ status: inout Int32) {
        func pointers(_ strings: [String]) -> [UnsafeMutablePointer<CChar>?] { strings.map { strdup($0) } }
        var names = pointers(columns.map(\.name)), formats = pointers(columns.map(\.format)), units = pointers(columns.map(\.unit))
        ffcrtb(fptr, BINARY_TBL, Int64(rows), Int32(columns.count), &names, &formats, &units, name, &status)
        for (i, column) in columns.enumerated() {
            var values = column.values
            ffpcld(fptr, Int32(i + 1), 1, 1, Int64(values.count), &values, &status)
        }
        for pointer in names + formats + units { free(pointer) }
    }

    private func plot(_ url: URL, hdu: Int = 0) throws -> Plot? {
        let file = try FITSFile(url: url)
        return file.plot(for: file.hdus[hdu])
    }

    private let flux = (0..<100).map { 1 + Double($0 % 7) }

    // MARK: Spectra in images

    func testLinearAxis() throws {
        let url = try write { self.image($0, [100], self.flux, ["CRVAL1  = 5000.0", "CDELT1  = 2.0", "CRPIX1  = 11.0", "CUNIT1  = 'Angstrom'"], &$1) }
        let plot = try XCTUnwrap(self.plot(url))
        XCTAssertEqual(plot.series[0].x[10], 5000)
        XCTAssertEqual(plot.series[0].x[11], 5002)
        XCTAssertEqual(plot.series[0].y, flux)
        XCTAssertEqual(plot.xLabel, "Wavelength, Å")
        XCTAssertTrue(plot.notes.isEmpty)
    }

    func testLogarithmicAxes() throws {
        let iraf = try write("a.fits") { self.image($0, [100], self.flux, ["CRVAL1  = 3.6", "CD1_1   = 0.0001", "DC-FLAG = 1"], &$1) }
        XCTAssertEqual(try XCTUnwrap(self.plot(iraf)).series[0].x[99], pow(10, 3.6099), accuracy: 1e-6)

        let standard = try write("b.fits") { self.image($0, [100], self.flux, ["CTYPE1  = 'WAVE-LOG'", "CRVAL1  = 5000.0", "CDELT1  = 1.0"], &$1) }
        XCTAssertEqual(try XCTUnwrap(self.plot(standard)).series[0].x[50], 5000 * exp(50 / 5000.0), accuracy: 1e-6)

        let sdss = try write("c.fits") { self.image($0, [100, 5], (0..<5).flatMap { _ in self.flux }, ["COEFF0  = 3.58", "COEFF1  = 0.0001"], &$1) }
        let plot = try XCTUnwrap(self.plot(sdss))
        XCTAssertEqual(plot.series.count, 1)
        XCTAssertEqual(plot.series[0].x[0], pow(10, 3.58), accuracy: 1e-6)
    }

    func testNoAxis() throws {
        let url = try write { self.image($0, [100], self.flux, [], &$1) }
        let plot = try XCTUnwrap(self.plot(url))
        XCTAssertEqual(plot.xLabel, "Pixel")
        XCTAssertEqual(plot.series[0].x.first, 1)
    }

    func testRowsOfWavelengthAndFlux() throws {
        let wave = (0..<100).map { 4000 + Double($0) }
        let url = try write { self.image($0, [100, 3], wave + self.flux + self.flux, [], &$1) }
        let plot = try XCTUnwrap(self.plot(url))
        XCTAssertEqual(plot.series[0].x, wave)
        XCTAssertEqual(plot.series[0].error, flux)
    }

    func testUnorderedWavelengths() throws {
        func spectrum(_ wave: [Double], _ flux: [Double]) throws -> Plot {
            let url = try write(UUID().uuidString) { self.table($0, [("WAVELENGTH", "D", "um", wave), ("FLUX", "D", "", flux), ("FLUX_ERR", "D", "", wave)], rows: wave.count, &$1) }
            return try XCTUnwrap(self.plot(url, hdu: 1))
        }
        // Separate measurements, one of them undefined
        let wave = (0..<100).map { 1 + Double($0 * 37 % 100) / 50 }
        let mixed = try spectrum(wave, wave.enumerated().map { $0 == 10 ? .nan : $1 * 2 })
        XCTAssertEqual(mixed.series[0].x, wave.enumerated().filter { $0.offset != 10 }.map(\.element).sorted())
        XCTAssertEqual(mixed.series[0].y, mixed.series[0].x.map { $0 * 2 })
        XCTAssertEqual(mixed.series[0].error, mixed.series[0].x)
        XCTAssertEqual(mixed.notes, ["points are sorted by wavelength"])
        // Backwards, and in overlapping orders
        let backwards: [Double] = (0..<100).map { 5 - Double($0) / 50 }
        let orders: [Double] = (0..<300).map { (i: Int) -> Double in 1 + Double(i % 100 + i / 100 * 80) / 50 }
        for wave in [backwards, orders] {
            let plot = try spectrum(wave, wave)
            XCTAssertEqual(plot.series[0].x, wave)
            XCTAssertTrue(plot.notes.isEmpty)
        }
    }

    func testIncompletePoints() throws {
        let wave: [Double] = (0..<100).map { 1 + Double($0 * 37 % 100) / 50 }
        func spectrum(_ complete: [Double]) throws -> (plot: Plot, html: String) {
            // Those incomplete are zero, also at the ends
            let flux = zip(wave, complete).map { $1 == 0 ? 0 : 5 + $0 }
            let url = try write(UUID().uuidString) { self.table($0, [("WAVELENGTH", "D", "um", wave), ("FLUX", "D", "", flux), ("FLUX_ERR", "D", "", wave), ("COMPLETE", "J", "", complete)], rows: 100, &$1) }
            return (try XCTUnwrap(self.plot(url, hdu: 1)), page(url))
        }
        // Also when most of them are
        let (plot, html) = try spectrum((0..<100).map { $0 % 4 == 1 ? 1 : 0 })
        XCTAssertEqual(plot.series.map(\.isFlagged), [false, true])
        XCTAssertEqual(plot.series.map(\.x.count), [25, 75])
        XCTAssertEqual(plot.series[0].x, plot.series[0].x.sorted())
        XCTAssertEqual(plot.series[0].y, plot.series[0].x.map { 5 + $0 })
        XCTAssertEqual(plot.notes, ["75 of 100 points are incomplete and dimmed", "points are sorted by wavelength"])
        XCTAssertGreaterThan(Graph(plot, size: CGSize(width: 800, height: 400)).yRange.lowerBound, 5)
        XCTAssertTrue(html.contains("class=\"dots flagged\"") && html.contains("class=\"line0\"") && !html.contains("class=\"line1\""))

        XCTAssertEqual(try spectrum([Double](repeating: 1, count: 100)).plot.notes, ["points are sorted by wavelength"])
        // Not a flag, but a fraction or a number
        XCTAssertEqual(try spectrum((0..<100).map { Double($0) }).plot.series.count, 1)
        let none = try spectrum((0..<100).map { $0 % 20 == 7 ? 1 : 0 }).plot
        XCTAssertEqual(none.series.map(\.isFlagged), [false])
        XCTAssertEqual(none.notes.first, "95 of 100 points are incomplete, and may be too low")
    }

    func testMultispec() throws {
        // The second order is a Chebyshev polynomial from 6000 to 6200, its text split between records inside a word
        let text = "wtype=multispec spec1 = \"1 1 0 5000. 2. 100 0. 1. 2.\" spec2 = \"2 2 2 6000. 2. 100 0. 1. 2. 1. 0. 1 2 1. 100. 6100. 100.\""
        let characters = Array(text)
        let cards = stride(from: 0, to: characters.count, by: 68).enumerated().map { i, start -> String in
            let part = String(characters[start..<min(start + 68, characters.count)])
            return String(format: "WAT2_%03d= '", i + 1) + part + "'"
        }
        let url = try write {
            self.image($0, [100, 2], self.flux + self.flux, ["CTYPE1  = 'MULTISPE'", "WAT1_001= 'wtype=multispec label=Wavelength units=angstroms'"] + cards, &$1)
        }
        let plot = try XCTUnwrap(self.plot(url))
        XCTAssertEqual(plot.series.count, 2)
        XCTAssertEqual(plot.series[0].x[1], 5002)
        XCTAssertEqual(plot.series[1].x[0], 6000, accuracy: 1e-6)
        XCTAssertEqual(plot.series[1].x[99], 6200, accuracy: 1e-6)
        XCTAssertEqual(plot.xLabel, "Wavelength, Å")
    }

    func testCompanionWavelengths() throws {
        let wave = (0..<100).map { 4000 + Double($0 * $0) }
        let url = try write {
            self.image($0, [], [], [], &$1)
            self.image($0, [100], wave, ["EXTNAME = 'B_WAVELENGTH'"], &$1)
            self.image($0, [100], self.flux, ["EXTNAME = 'B_FLUX'"], &$1)
        }
        XCTAssertEqual(try XCTUnwrap(self.plot(url, hdu: 2)).series[0].x, wave)
    }

    func testWavelengthsUnderImage() throws {
        let pixels = (0..<20_000).map(Double.init)
        let spectral = try write("a.fits") { self.image($0, [200, 100], pixels, ["CTYPE1  = 'WAVE'", "CRVAL1  = 4000.0", "CDELT1  = 10.0"], &$1) }
        XCTAssertTrue(page(spectral).contains("class=\"axis\""))
        XCTAssertTrue(page(spectral).contains(">5000</text>"))
        let sky = try write("b.fits") { self.image($0, [200, 100], pixels, ["CTYPE1  = 'RA---TAN'", "CRVAL1  = 100.0", "CDELT1  = 0.1"], &$1) }
        XCTAssertFalse(page(sky).contains("class=\"axis\""))
        let bare = try write("c.fits") { self.image($0, [200, 100], pixels, ["CRVAL1  = 1000.0", "CDELT1  = 1.0"], &$1) }
        XCTAssertFalse(page(bare).contains("class=\"axis\""))
    }

    func testTwoDimensionalSpectra() throws {
        let pixels = (0..<12_000).map(Double.init)
        let url = try write {
            self.image($0, [120, 100], pixels, ["CTYPE1  = 'wave'", "CRVAL1  = 3317.0", "CDELT1  = 1.2", "CRPIX1  = 1.0", "AIRORVAC= 'vac'"], &$1)
            self.image($0, [120, 100], pixels, ["EXTNAME = 'ERR'"], &$1)
            self.image($0, [100, 120], pixels, ["EXTNAME = 'OTHER'"], &$1)
            self.image($0, [100, 120], pixels, ["CTYPE2  = 'WAVE'", "CRVAL2  = 1.5", "CDELT2  = -0.001", "CUNIT2  = 'um'"], &$1)
            self.image($0, [120, 100], pixels, ["CRVAL1  = 4000.0", "CDELT1  = 1.0"], &$1)
            self.image($0, [120, 100], pixels, ["COEFF0  = 3.5", "COEFF1  = 0.0001"], &$1)
        }
        let file = try FITSFile(url: url), found = file.hdus.map { SpectralAxis.ofImage($0, primary: file.hdus[0]) }
        XCTAssertEqual(found.map { $0?.isHorizontal }, [true, true, nil, false, nil, true])
        // The errors have the size of the spectrum
        XCTAssertEqual(found[1]?.axis.value(pixel: 11) ?? 0, 3329, accuracy: 1e-9)
        XCTAssertEqual(found[1]?.axis.isVacuum, true)
        XCTAssertEqual(found[3]?.axis.isVacuum, false)
        // An axis of its own comes first
        XCTAssertEqual(found[5]?.axis.value(pixel: 1) ?? 0, pow(10, 3.5), accuracy: 1e-6)
        XCTAssertEqual(page(url).components(separatedBy: "class=\"axis\"").count - 1, 3)
        // For the spectral lines
        let parameters = found.map { $0.map { $0.axis.parameters(isVertical: !$0.isHorizontal) } }
        XCTAssertEqual(parameters.map { $0?.unit }, ["Å", "Å", nil, "µm", nil, "Å"])
        XCTAssertEqual(parameters.map { $0?.vertical }, [false, false, nil, true, nil, false])
        XCTAssertEqual(parameters.map { $0?.vacuum }, [true, true, nil, false, nil, true])
    }

    func testAxisInversion() throws {
        for cards in [["CTYPE1  = 'WAVE'", "CRVAL1  = 4000.0"], ["CTYPE1  = 'WAVE-LOG'", "CRVAL1  = 4000.0"], ["DC-FLAG = 1", "CRVAL1  = 3.6", "CDELT1  = 0.001"]] {
            let url = try write(UUID().uuidString) { self.image($0, [100], self.flux, ["CRPIX1  = 5.0"] + (cards.count < 3 ? ["CDELT1  = 2.0"] : []) + cards, &$1) }
            let axis = try XCTUnwrap(SpectralAxis(FITSFile(url: url).hdus[0].header, axis: 1))
            XCTAssertEqual(axis.pixel(value: axis.value(pixel: 42)), 42, accuracy: 1e-6)
        }
    }

    func testImagesAreNotSpectra() throws {
        let url = try write { self.image($0, [100, 100], (0..<10_000).map(Double.init), ["CTYPE1  = 'RA---TAN'", "CRVAL1  = 10.0", "CDELT1  = 0.1"], &$1) }
        XCTAssertNil(try plot(url))
    }

    // MARK: Tables

    func testTableColumns() throws {
        let logs = (0..<100).map { 3.6 + Double($0) * 1e-4 }
        let url = try write {
            self.table($0, [("flux", "E", "", self.flux), ("loglam", "D", "", logs), ("ivar", "E", "", [0] + [Double](repeating: 4, count: 99))], rows: 100, &$1)
        }
        let series = try XCTUnwrap(self.plot(url, hdu: 1)).series[0]
        XCTAssertEqual(series.x[0], pow(10, 3.6), accuracy: 1e-6)
        XCTAssertEqual(series.error?[1], 0.5)
        XCTAssertEqual(series.error?[0].isNaN, true)
    }

    func testTableOfArrays() throws {
        let wave = (0..<100).map { 300 + Double($0) }
        let url = try write {
            self.table($0, [("WAVE", "100D", "nm", wave + wave), ("FLUX", "100D", "", self.flux + self.flux), ("ERR", "100D", "", self.flux + self.flux)], rows: 2, &$1)
        }
        let plot = try XCTUnwrap(self.plot(url, hdu: 1))
        XCTAssertEqual(plot.series.count, 2)
        XCTAssertEqual(plot.series[1].x, wave)
        XCTAssertEqual(plot.series[1].error, flux)
        XCTAssertEqual(plot.xLabel, "Wavelength, nm")
    }

    func testXRayAndLightCurve() throws {
        let index = (0..<100).map(Double.init)
        let url = try write {
            self.table($0, [("CHANNEL", "J", "", index), ("COUNTS", "J", "count", self.flux)], rows: 100, name: "SPECTRUM", &$1)
            self.table($0, [("TIME", "D", "s", index), ("RATE", "E", "", self.flux)], rows: 100, name: "RATE", &$1)
            self.table($0, [("RA", "D", "deg", index), ("FLUX", "E", "", self.flux)], rows: 100, name: "CATALOG", &$1)
        }
        XCTAssertEqual(try plot(url, hdu: 1)?.kind, "X-ray spectrum")
        XCTAssertEqual(try plot(url, hdu: 2)?.kind, "Light curve")
        XCTAssertNil(try plot(url, hdu: 3))
    }

    func testPixelFile() throws {
        let times = (0..<40).map { 1500 + Double($0) / 48 }, flags = (0..<40).map { $0 == 3 ? 4.0 : 0 }
        func light(_ x: Int, _ y: Int, _ row: Int) -> Double {
            let level = Double(10 + row) + Double((x * 7 + y * 3) % 5) * 0.1
            // The star, and a brighter neighbour with a gap between them
            return level + (row == 20 ? 2 : 1) * ([[2, 2]: 100.0, [2, 3]: 40, [3, 2]: 30, [1, 2]: 20][[x, y]] ?? 0) + ([[5, 4]: 300.0, [5, 3]: 50][[x, y]] ?? 0)
        }
        let flux = (0..<40).flatMap { row in (0..<5).flatMap { y in (0..<6).map { x in row == 7 ? .nan : light(x, y, row) } } }
        func file(_ cards: [String] = [], mask: [Double]? = nil) throws -> URL {
            try write(UUID().uuidString + ".fits") { file, status in
                self.image(file, [], [], [], &status)
                self.table(file, [("TIME", "D", "BJD - 2457000, days", times), ("FLUX", "30E", "e-/s", flux), ("QUALITY", "J", "", flags)], rows: 40, name: "PIXELS", &status)
                for card in ["TDIM2   = '(6,5)'", "1CTYP2  = 'RA---TAN'", "2CTYP2  = 'DEC--TAN'", "1CRPX2  = 3.0", "2CRPX2  = 3.0", "1CRVL2  = 150.0", "2CRVL2  = 20.0", "1CDLT2  = -0.006", "2CDLT2  = 0.006",
                             "1CRV2P  = 99", "BJDREFI = 2457000", "RA_OBJ  = 150.0", "DEC_OBJ = 20.006"] + cards { ffprec(file, card, &status) }
                self.table(file, [("TIME", "D", "d", times), ("FLUX", "30E", "", flux)], rows: 40, name: "LISTS", &status)
                if let mask = mask { self.image(file, [6, 5], mask, ["EXTNAME = 'APERTURE'"], &status) }
            }
        }
        let url = try file(), fits = try FITSFile(url: url)
        XCTAssertNil(PixelFile(fits.hdus[2], primary: nil))
        let curve = try XCTUnwrap(fits.pixelCurve(fits.hdus[1])), target = try XCTUnwrap(curve.file.target)
        XCTAssertEqual(target.x, 2.5, accuracy: 1e-6)
        XCTAssertEqual(target.y, 3.5, accuracy: 1e-4)
        // Without the neighbour. The brightest pixel within reach is not the next one
        XCTAssertEqual(curve.aperture.indices.filter { curve.aperture[$0] }.contains(20), true)
        XCTAssertFalse(curve.aperture[29] || curve.aperture[23])

        let plot = try XCTUnwrap(self.plot(url, hdu: 1))
        XCTAssertEqual(plot.series.map(\.isFlagged), [true, false])
        XCTAssertEqual(plot.series.map(\.x.count), [1, 38])
        XCTAssertEqual([plot.kind, plot.yLabel], ["Light curve", "FLUX, e-/s"])
        XCTAssertNotNil(plot.dates)

        // The pixels of the pipeline, and no background to take off
        let mask = (0..<30).map { [13, 14, 15, 20].contains($0) ? 3.0 : 1 }
        let own = try XCTUnwrap(self.plot(try file(mask: mask), hdu: 1)).series[1]
        for (x, y) in zip(own.x, own.y) { XCTAssertEqual(y, x == times[20] ? 380 : 190, accuracy: 1) }
        let whole = try XCTUnwrap(self.plot(try file(["BACKAPP = T"], mask: mask), hdu: 1)).series[1]
        XCTAssertEqual(try XCTUnwrap(whole.y.last), 190 + 4 * 49, accuracy: 2)

        let planes = try fits.pixelPlanes(curve, atMost: 200)
        XCTAssertEqual(planes.planes.count, 40)
        XCTAssertEqual(planes.titles[1], "image 1 of 40, TIME 1500.0000, 2019-01-16 12:00:00")
        XCTAssertEqual(planes.planes[1].pixels[14], Float(light(2, 2, 0)))
        let html = page(url)
        for part in ["Target pixels 6 × 5, table of 40 rows", "class=\"aperture\"", "pixels outlined below, found around the target, without the background", "median of the images"] { XCTAssertTrue(html.contains(part), part) }

        // Next to a brighter star, it is still of its own one if the position is known
        let pair: [Double] = [0, 0, 0, 0, 0, 0,  0, 9, 9, 30, 9, 0,  0, 40, 20, 100, 30, 0,  0, 9, 5, 30, 9, 0,  0, 0, 1, 0, 0, 0]
        let near = PixelFile.aperture(pair, width: 6, height: 5, around: (1.6, 2.5), reach: 0.75), far = PixelFile.aperture(pair, width: 6, height: 5, around: (2.4, 2.5), reach: 1.6)
        XCTAssertTrue(near[13] && !near[15] && far[15] && !far[13])
        // A plane, with a star and a moving one in it. A line is not enough for one
        let xs = (0..<100).map { Double($0 % 10) - 2 }, ys = (0..<100).map { Double($0 / 10) - 7 }
        var slope = zip(xs, ys).map { 5 + 0.5 * $0 - 0.25 * $1 }
        (slope[42], slope[43], slope[3]) = (900, 200, .nan)
        XCTAssertEqual(PixelFile.level(slope, xs, ys), 5, accuracy: 1e-9)
        XCTAssertEqual(PixelFile.level(Array(slope[20..<30]), Array(xs[20..<30]), Array(ys[20..<30])), 7.5, accuracy: 1e-9)
        XCTAssertEqual(PixelFile.outline([true, true, false, false], width: 2, height: 2), "M0 1h1M0 2h1M0 1v1M1 1h1M1 2h1M2 1v1")
    }

    func testQualityFlags() throws {
        let time = (0..<100).map(Double.init)
        let flags = time.map { $0 < 10 ? 8.0 : 0 }, values = zip(flux, flags).map { $1 > 0 ? 1000 : $0 }
        let url = try write {
            self.table($0, [("TIME", "D", "d", time), ("FLUX", "E", "", values), ("QUALITY", "J", "", flags)], rows: 100, &$1)
            self.table($0, [("TIME", "D", "d", time), ("FLUX", "E", "", values), ("QUALITY", "J", "", flags.map { 8 - $0 })], rows: 100, &$1)
        }
        let plot = try XCTUnwrap(self.plot(url, hdu: 1))
        XCTAssertEqual(plot.series.map(\.isFlagged), [true, false])
        XCTAssertEqual(plot.series.map(\.x.count), [10, 90])
        XCTAssertFalse(Graph(plot, size: CGSize(width: 800, height: 400)).yTicks.contains { $0.label == "1000" })
        // Mostly non-zero: not flags of bad data
        XCTAssertEqual(try self.plot(url, hdu: 2)?.series.count, 1)
    }

    // MARK: Images

    func testBinning() throws {
        let url = try write { self.image($0, [5, 4], (0..<20).map(Double.init), [], &$1) }
        let file = try FITSFile(url: url)
        let plane = try file.readPlane(file.hdus[0], maxSize: 3)
        XCTAssertEqual([plane.width, plane.height, plane.binning], [3, 2, 2])
        XCTAssertEqual(plane.pixels, [3, 5, 6.5, 13, 15, 16.5])
        // With only one row of every two allowed for
        XCTAssertEqual(try file.readPlane(file.hdus[0], maxSize: 3, pixelBudget: 10).pixels, [0.5, 2.5, 4, 10.5, 12.5, 14])
    }

    func testUndefinedPixels() throws {
        let url = try write { self.image($0, [4, 2], [.nan, 1, 2, 3, .nan, 5, 6, 7], [], &$1) }
        let file = try FITSFile(url: url)
        let pixels = try file.readPlane(file.hdus[0], maxSize: 10).pixels
        XCTAssertTrue(pixels[0].isNaN)
        XCTAssertEqual(pixels[5], 5)
    }

    func testColours() throws {
        XCTAssertEqual(Colormap.grey.palette[128], 0xff80_8080)
        XCTAssertEqual([Colormap.viridis.palette[0], Colormap.viridis.palette[255]], [0xff54_0144, 0xff25_e7fd])
        let plane = FITSPlane(width: 2, height: 2, pixels: [0, .nan, 5, 10], binning: 1, planeIndex: 0, planeCount: 1, isIncomplete: false)
        func bytes(_ colours: Colormap, inverted: Bool = false) throws -> [UInt8] {
            try [UInt8](XCTUnwrap(plane.cgImage(interval: .minmax, stretch: .linear, inverted: inverted, colours: colours)?.dataProvider?.data) as Data)
        }
        XCTAssertEqual(try bytes(.grey), [127, 255, 0, 0])
        XCTAssertEqual(try bytes(.cool), [127, 128, 255, 255, 255, 0, 255, 255, 0, 255, 255, 255, 0, 0, 0, 255])
        XCTAssertEqual(try Array(bytes(.cool, inverted: true).suffix(8)), [255, 0, 255, 255, 255, 255, 255, 255])
    }

    func testOptions() throws {
        let name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(RenderOptions(defaults: defaults).colours, .grey)
        defaults.set("Viridis", forKey: RenderOptions.Key.colours)
        defaults.set("pan", forKey: RenderOptions.Key.drag)
        defaults.set(true, forKey: RenderOptions.Key.skyGrid)
        XCTAssertFalse(RenderOptions(defaults: defaults).dates)
        defaults.set(true, forKey: RenderOptions.Key.dates)
        XCTAssertTrue(RenderOptions(defaults: defaults).dates)
        let options = RenderOptions(defaults: defaults)
        XCTAssertEqual(options.colours, .viridis)
        XCTAssertEqual(options.drag, .pan)
        XCTAssertEqual([options.skyGrid, options.compass, options.pixelGrid, options.localCuts], [true, false, false, false])
        defaults.set("Unknown", forKey: RenderOptions.Key.colours)
        XCTAssertEqual(RenderOptions(defaults: defaults).colours, .grey)
    }

    func testDataSection() throws {
        func section(_ text: String, axes: [Int] = [100, 50], binning: Int = 1) throws -> [Range<Int>]? {
            let url = try write(UUID().uuidString) { self.image($0, [2, 2], [1, 2, 3, 4], ["DATASEC = '\(text)'"], &$1) }
            return FITSPlane.Section(try FITSFile(url: url).hdus[0].header, axes: axes, binning: binning).map { [$0.x, $0.y] }
        }
        XCTAssertEqual(try section("[11:90,1:50]"), [10..<90, 0..<50])
        XCTAssertEqual(try section(" [ 90:11, 5 : 40 ]"), [10..<90, 4..<40])
        // Only the averaged pixels that are all inside, and the last ones that are of fewer
        XCTAssertEqual(try section("[11:90,1:50]", binning: 3), [4..<30, 0..<17])
        XCTAssertEqual(try section("[11:90,1:50,1:7]", axes: [100, 50, 7]), [10..<90, 0..<50])
        for wrong in ["[1:100,1:50]", "[11:101,1:50]", "[0:90,1:50]", "[11:90]", "[*,1:40]", "11:90,1:50", "[11:90,1:50", "[a:b,c:d]", "[]", ""] {
            XCTAssertNil(try section(wrong), wrong)
        }
        XCTAssertNil(try section("[50:51,1:50]", binning: 10))

        // Edges much darker than the rest
        let pixels = (0..<5000).map { $0 % 100 < 10 || $0 >= 4500 ? 0 : 1000 + Double($0 % 7) }
        let url = try write { self.image($0, [100, 50], pixels, ["DATASEC = '[11:100,1:45]'"], &$1) }
        let file = try FITSFile(url: url), plane = try file.readPlane(file.hdus[0], maxSize: 100)
        for interval in DisplayInterval.allCases {
            let limits = plane.limits(interval)
            XCTAssertGreaterThanOrEqual(limits.low, 1000)
            XCTAssertEqual(limits.high, 1006)
        }
        // Undefined there, so of all the rest
        let empty = try write("b.fits") { self.image($0, [100, 50], pixels.map { $0 > 0 ? .nan : 5 }, ["DATASEC = '[11:100,1:45]'"], &$1) }
        let other = try FITSFile(url: empty)
        XCTAssertEqual(try other.readPlane(other.hdus[0], maxSize: 100).limits(.minmax).low, 4)
    }

    func testCutsOfScript() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(PreviewPage.cutsScript)
        var random = SystemRandomNumberGenerator()
        func noise() -> Float { (0..<12).reduce(-6) { sum, _ in sum + Float.random(in: 0..<1, using: &random) } }
        let sky = (0..<90_000).map { 100 + noise() + ($0 % 97 == 0 ? Float($0 % 1000) : 0) }
        let images: [String: [Float]] = [
            "stars": sky, "gaps": sky.enumerated().map { $0 % 5 == 0 ? .nan : $1 }, "gradient": (0..<5000).map { Float($0) + noise() },
            "small": [3, 1, 2, 7], "constant": [Float](repeating: 5, count: 100), "mask": (0..<1000).map { $0 == 500 ? 1 : 0 }, "undefined": [.nan, .nan],
        ]
        for (name, pixels) in images {
            let plane = FITSPlane(width: pixels.count, height: 1, pixels: pixels, binning: 1, planeIndex: 0, planeCount: 1, isIncomplete: false)
            context.setObject(pixels.map(Double.init), forKeyedSubscript: "pixels" as NSString)
            for interval in DisplayInterval.allCases {
                let expected = plane.limits(interval)
                let found = try XCTUnwrap(context.evaluateScript("limits(pixels.length, function (i) { return pixels[i]; }, '\(interval.rawValue)')")?.toArray() as? [Double], name)
                XCTAssertEqual(found[0], Double(expected.low), accuracy: 1e-3, "\(name), \(interval)")
                XCTAssertEqual(found[1], Double(expected.high), accuracy: 1e-3, "\(name), \(interval)")
            }
        }
        XCTAssertNil(context.exception)
    }

    func testStretches() throws {
        let plane = FITSPlane(width: 1001, height: 1, pixels: (0...1000).map(Float.init), binning: 1, planeIndex: 0, planeCount: 1, isIncomplete: false)
        func levels(_ stretch: DisplayStretch) throws -> [UInt8] {
            let image = try XCTUnwrap(plane.cgImage(interval: .minmax, stretch: stretch))
            return try [UInt8](XCTUnwrap(image.dataProvider?.data) as Data)
        }
        for stretch in DisplayStretch.allCases {
            let all = try levels(stretch)
            XCTAssertEqual([all[0], all[1000]], [0, 255])
            XCTAssertEqual(all, all.sorted())
        }
        XCTAssertEqual(Double(try levels(.linear)[500]), 127.5, accuracy: 1)
        // As in the script of the page
        for value in [1, 10, 100] {
            XCTAssertEqual(Double(try levels(.log)[value]), 255 * log(1 + Double(value)) / log(1001), accuracy: 1)
        }
    }

    func testSkyCoordinates() throws {
        func sky(_ cards: [String]) throws -> SkyCoordinates? {
            let url = try write(UUID().uuidString) { self.image($0, [4, 4], (0..<16).map(Double.init), ["CRVAL1  = 10.0", "CRVAL2  = 20.0", "CRPIX1  = 1.0", "CRPIX2  = 2.0"] + cards, &$1) }
            return SkyCoordinates(try FITSFile(url: url).hdus[0].header)
        }
        let tan = ["CTYPE1  = 'RA---TAN'", "CTYPE2  = 'DEC--TAN'"], scale = ["CDELT1  = -2.0", "CDELT2  = 2.0"]
        XCTAssertEqual(try sky(tan + scale)?.matrix, [-2, 0, 0, 2])
        XCTAssertEqual(try sky(tan + scale + ["PC001001= 0.0", "PC001002= 1.0", "PC002001= 1.0", "PC002002= 0.0"])?.matrix, [0, -2, 2, 0])
        XCTAssertEqual(try sky(tan + ["CD1_2   = 3.0", "CD2_1   = 4.0"])?.matrix, [0, 3, 4, 0])
        // Both, as after a new solution: as astropy has it
        XCTAssertEqual(try sky(tan + scale + ["CD1_1   = 3.0", "CD2_2   = 4.0", "PC1_1   = 0.0", "PC1_2   = 1.0", "PC2_1   = 1.0", "PC2_2   = 0.0"])?.matrix, [0, -2, 2, 0])
        XCTAssertEqual(try sky(tan + ["CD1_1   = 3.0", "CD2_2   = 4.0", "PC1_1   = -5.0", "PC2_2   = 6.0"])?.matrix, [-5, 0, 0, 6])
        XCTAssertEqual(try sky(tan + scale + ["CD1_1   = 3.0", "CD2_2   = 4.0"])?.matrix, [3, 0, 0, 4])
        // Latitude first
        let swapped = try XCTUnwrap(sky(["CTYPE1  = 'DEC--TAN'", "CTYPE2  = 'RA---TAN'"] + scale))
        XCTAssertEqual(swapped.center, [20, 10])
        XCTAssertEqual(swapped.matrix, [0, 2, -2, 0])

        let tpv = try XCTUnwrap(sky(["CTYPE1  = 'RA---TPV'", "CTYPE2  = 'DEC--TPV'", "PV1_11  = 5.0", "PV2_4   = 6.0"] + scale))
        XCTAssertEqual(tpv.xi.map { [$0.i, $0.j, $0.k] }, [[1, 0, 0], [0, 0, 3]])
        XCTAssertEqual(tpv.eta.map { [$0.i, $0.j, $0.k] }, [[0, 1, 0], [0, 2, 0]])
        XCTAssertNil(try sky(["CTYPE1  = 'RA---HPX'", "CTYPE2  = 'DEC--HPX'"] + scale))
        XCTAssertNil(try sky(["CTYPE1  = 'WAVE'"] + scale))
    }

    func testImageData() throws {
        func data(_ pixels: [Float], isInteger: Bool) -> (coding: [Double], values: [Double]) {
            let plane = FITSPlane(width: 4, height: pixels.count / 4, pixels: pixels, binning: 1, planeIndex: 0, planeCount: 1, isIncomplete: false)
            let data = ImageData([plane], isInteger: isInteger, header: FITSHeader(cards: []), axis: nil, options: RenderOptions())!
            let bytes = [UInt8](Data(base64Encoded: data.pixels)!), c = data.coding
            let values = stride(from: 0, to: bytes.count, by: 2).map { i -> Double in
                let code = Double(bytes[i]) + 256 * Double(bytes[i + 1])
                if code == 65535 { return .nan }
                if c[1] == 0 { return c[0] + code }
                let stretched: Double = c[2] + code / 65534 * (c[3] - c[2])
                return c[0] + c[1] * sinh(stretched)
            }
            return (c, values)
        }
        XCTAssertEqual(data([-5, 0, 7, 60_000], isInteger: true).values, [-5, 0, 7, 60_000])

        var pixels = (0..<400).map { Float(sin(Double($0))) }
        pixels[7] = 1e6
        pixels[8] = .nan
        let values = data(pixels, isInteger: false).values
        XCTAssertTrue(values[8].isNaN)
        XCTAssertEqual(values[7], 1e6, accuracy: 1)
        XCTAssertEqual(values[100], sin(100), accuracy: 1e-3)
    }

    func testCubeShowsMiddlePlane() throws {
        let url = try write { self.image($0, [4, 4, 3], (0..<48).map { Double($0 / 16) }, [], &$1) }
        let file = try FITSFile(url: url)
        let plane = try file.readPlane(file.hdus[0], maxSize: 10)
        XCTAssertEqual(plane.planeIndex, 1)
        XCTAssertEqual(Set(plane.pixels), [1])
        XCTAssertEqual(Set(try file.readPlane(file.hdus[0], maxSize: 10, plane: 2).pixels), [2])
    }

    func testPlanesOfCube() throws {
        let url = try write {
            self.image($0, [10, 10, 500], (0..<50_000).map { Double($0 / 100) + Double($0 % 7) / 10 },
                       ["CTYPE3  = 'WAVE'", "CRVAL3  = 5000.0", "CDELT3  = 2.0", "CUNIT3  = 'Angstrom'"], &$1)
        }
        let html = page(url)
        let json = try XCTUnwrap(html.components(separatedBy: "<script type=\"application/json\">").dropFirst().first?.components(separatedBy: "</script>").first)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let titles = try XCTUnwrap(object["planes"] as? [String]), current = try XCTUnwrap(object["current"] as? Int)
        XCTAssertEqual(titles.count, 200)
        XCTAssertEqual(titles.first, "plane 1 of 500, Wavelength 5000 Å")
        XCTAssertEqual(titles.last, "plane 500 of 500, Wavelength 5998 Å")
        XCTAssertTrue(titles[current].hasPrefix("plane 251 "))
        XCTAssertEqual((object["cuts"] as? [Any])?.count, 200)
    }

    // MARK: Page

    private func page(_ url: URL) -> String {
        PreviewPage(options: RenderOptions()) { _, name in name }.html(for: url)
    }

    func testHeaderIsShownAndEscaped() throws {
        let url = try write("a [1] & b.fits") {
            self.image($0, [4, 4], (0..<16).map(Double.init), ["OBSERVER= 'O''Neil <x>'    / who & when", "HISTORY   some <b>steps</b>", "HIERARCH ESO DET NAME = 'CCD' / detector"], &$1)
        }
        let html = page(url)
        XCTAssertTrue(html.contains("a [1] &amp; b.fits"))
        XCTAssertTrue(html.contains("O'Neil &lt;x&gt;"))
        XCTAssertTrue(html.contains("who &amp; when"))
        XCTAssertTrue(html.contains("some &lt;b&gt;steps"))
        XCTAssertTrue(html.contains("ESO DET NAME"))
        XCTAssertTrue(html.contains("hdu0.png"))
    }

    func testExposureUnits() throws {
        for (comment, unit) in ["Observation: Exposure Minutes": "min", "[d] time on source": "d", "[s] Exposure time": "s", "[ms]": "ms", "exposure time in hours": "h",
                                "Exposure time (sec)": "s", "min of all the exposures": "s", "[1x1] days": "d", "": "s"] {
            XCTAssertEqual(PreviewPage.timeUnit(comment), unit, comment)
        }
        let url = try write { self.image($0, [4, 4], (0..<16).map(Double.init), ["EXPOSURE= 60.0 / Observation: Exposure Minutes"], &$1) }
        XCTAssertTrue(page(url).contains("<b>Exposure</b> 60.0 min<"))
    }

    private func other(_ name: String, _ text: String) throws -> (file: FITSFile, columns: [String], rows: [[String]]) {
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        let file = try FITSFile(url: url)
        guard case .table(let count, let columns)? = file.hdus.last?.content else { throw FITSError("Not a table") }
        return (file, columns.map { [$0.name, $0.format, $0.unit ?? ""].joined(separator: " ").trimmingCharacters(in: .whitespaces) },
                (0..<count).map { row in columns.map { file.cellText($0, of: file.hdus.last!, row: row) } })
    }

    func testVOTables() throws {
        // As astropy writes the same table
        func file(_ data: String) -> String {
            """
            <?xml version="1.0"?><!-- <TABLE> --><VOTABLE xmlns:v="x"><RESOURCE><TABLE name="a &gt; b">
            <FIELD datatype="long" name="SOURCE_ID"><DESCRIPTION>An  identifier &#181;</DESCRIPTION></FIELD><FIELD datatype="double" name="ra" unit="µdeg"/>
            <FIELD datatype="double" name="dec" unit='deg'/><FIELD arraysize="6" datatype="unicodeChar" name="name"/>
            <FIELD datatype="float" name="mag"/><FIELD datatype="bit" name="flag"/><FIELD arraysize="2" datatype="double" name="arr"/>
            <DATA>\(data)</DATA></TABLE></RESOURCE></VOTABLE>
            """
        }
        let binary = "QAAAAAAAAAFAJQAAAAAAAL/4AAAAAAAAAFYAZQBnAGEAIABBP8AAAAgAAAAAAAAAAD/wAAAAAAAAAAAAAAAAAAJAJgAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAf8AAAABAAAAAAAAAAEAIAAAAAAAAAAAAAAAAAANAKIAAAAAAAEAIAAAAAAAAAHgALAAiAHkAIgAAQEAAAAhAEAAAAAAAAEAUAAAAAAAA"
        let binary2 = "AEAAAAAAAAABQCUAAAAAAAC/+AAAAAAAAABWAGUAZwBhACAAQT/AAAAIAAAAAAAAAAA/8AAAAAAAAAgAAAAAAAAAAkAmAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAABAAAAAAEAAAAAAAAAAQAgAAAAAAAAAAAAAAAAAAANAKIAAAAAAAEAIAAAAAAAAAHgALAAiAHkAIgAAQEAAAAhAEAAAAAAAAEAUAAAAAAAA"
        let text = "<TABLEDATA><TR><TD>4611686018427387905</TD><TD> 10.5 </TD><TD>-1.5</TD><TD>Vega A</TD><TD>1.5</TD><TD>1</TD><TD>0 1</TD></TR><v:TR><v:TD>2</v:TD><TD>11</TD><TD>2</TD><TD/><TD></TD><TD>0</TD><TD>2 3</TD></v:TR><TR><TD>3</TD><TD>12.25</TD><TD>3</TD><TD>x,&quot;<![CDATA[y\"]]></TD><TD>3</TD><TD>1</TD><TD>4 5</TD></TR></TABLEDATA>"
        for (kind, data) in [("text", text), ("binary", "<BINARY><STREAM encoding=\"base64\">\(binary)</STREAM></BINARY>"),
                             ("binary2", "<BINARY2><STREAM encoding='base64'>\n\(binary2)\n</STREAM></BINARY2>")] {
            let table = try other("a.vot", file(data))
            XCTAssertEqual(table.columns, ["SOURCE_ID long", "ra double µdeg", "dec double deg", "name unicodeChar[6]", "mag float", "flag bit", "arr double[2]"], kind)
            XCTAssertEqual(table.rows.map { $0[0] }, ["4611686018427387905", "2", "3"], kind)
            XCTAssertEqual(table.rows.map { Double($0[2]) }, [-1.5, 2, 3], kind)
            XCTAssertEqual(table.rows.map { $0[3] }, ["Vega A", "-", "x,\"y\""], kind)
            XCTAssertEqual(table.rows.map { $0[5] }, ["T", "F", "T"], kind)
            let hdu = table.file.hdus[1]
            guard case .table(_, let columns) = hdu.content else { return XCTFail(kind) }
            XCTAssertEqual(try table.file.readColumn(columns[4], of: hdu, count: 3).map(\.isNaN), [false, true, false], kind)
            XCTAssertEqual(try table.file.readColumn(columns[6], of: hdu, count: 6), [0, 1, 2, 3, 4, 5], kind)
            XCTAssertEqual(columns[0].comment, "An identifier µ")
            let html = page(table.file.url)
            XCTAssertTrue(html.contains("<h2><b>a &gt; b</b> <span class=\"kind\">Table 3 rows × 7 columns"))
            XCTAssertFalse(html.contains("PRIMARY") || html.contains("Header,"))
        }
        // Values of any length, and undefined integers with a number for them
        let lists = try other("b.xml", "<VOTABLE><TABLE><FIELD name='n' datatype='int'><VALUES null='-1'/></FIELD><FIELD name='s' datatype='char' arraysize='*'/><FIELD name='v' datatype='short' arraysize='*'/><DATA><BINARY><STREAM encoding='base64'>/////wAAAAJhYgAAAAIAAQAC</STREAM></BINARY></DATA></TABLE></VOTABLE>")
        XCTAssertEqual(lists.columns, ["n int", "s char[*]", "v short[*]"])
        XCTAssertEqual(lists.rows, [["-", "ab", "[2]"]])
    }

    func testVOTableGraphs() throws {
        let rows = (0..<50).map { "<TR><TD>\(4000 + 10 * $0)</TD><TD>\($0 % 7)</TD></TR>" }.joined()
        func file(_ x: String, _ y: String) -> String { "<VOTABLE><TABLE><FIELD name='\(x)' datatype='double'/><FIELD name='\(y)' unit='mag' datatype='double'/><DATA><TABLEDATA>\(rows)</TABLEDATA></DATA></TABLE></VOTABLE>" }
        for (x, y, kind) in [("wavelength", "flux", "Spectrum"), ("mjd", "mag", "Light curve")] {
            let file = try other("a.vot", file(x, y)).file
            XCTAssertEqual(file.plot(for: file.hdus[1])?.kind, kind)
            XCTAssertEqual(file.plot(for: file.hdus[1])?.yLabel, y == "mag" ? "mag" : "flux, mag")
            XCTAssertNotNil(Thumbnail(url: file.url, maximumSize: CGSize(width: 64, height: 64), scale: 1, options: RenderOptions()))
        }
    }

    func testNamesOfLightCurves() throws {
        func plot(_ names: String, _ row: (Int) -> String) throws -> Plot? {
            let fields = names.split(separator: ",").map { "<FIELD name='\($0)' datatype='double'/>" }.joined()
            let rows = (0..<20).map { "<TR>" + row($0).split(separator: ",").map { "<TD>\($0)</TD>" }.joined() + "</TR>" }.joined()
            let file = try other("a.vot", "<VOTABLE><TABLE>\(fields)<DATA><TABLEDATA>\(rows)</TABLEDATA></DATA></TABLE></VOTABLE>").file
            return file.plot(for: file.hdus[1])
        }
        let applause = try XCTUnwrap(plot("mag_RP,natmag,natmag_error,magerr,mag_g,mjd") { "9.5,10.\($0),0.1,0.2,10.5,\(26000 + $0).5" })
        XCTAssertEqual([applause.yLabel, applause.xLabel], ["natmag", "mjd"])
        XCTAssertEqual(applause.series[0].error?.first, 0.1)
        XCTAssertTrue(applause.invertedY)
        let dasch = try XCTUnwrap(plot("magcal_magdep,magcal_local_rms,mjd,magerr,mag_g") { "10.\($0),0.3,\(11000 + $0).5,0.15,9.9" })
        XCTAssertEqual(dasch.yLabel, "magcal_magdep")
        XCTAssertEqual(dasch.series[0].error?.first, 0.15)
        // Any band, but not an error or a limit of it
        XCTAssertEqual(try plot("mjd,mag_lim,mag_err,mag_V") { "\(50000 + $0).5,20.5,0.1,12.\($0)" }?.yLabel, "mag_V")
        XCTAssertNil(try plot("mjd,mag_lim,mag_err") { "\(50000 + $0).5,20.5,0.\($0 + 1)" })
        // Magnitudes, if there are both
        XCTAssertEqual(try plot("jd,flux,flux_err,mag,mag_err") { "\(2458000 + $0).25,5.5,0.5,10.\($0),0.02" }?.yLabel, "mag")
    }

    func testDates() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(PreviewPage.datesScript + "\nvar axis = dateAxis((2400000.5 - 2440587.5) * 86400, 86400)")
        func run(_ script: String) -> String {
            let result = context.evaluateScript(script)?.toString() ?? ""
            XCTAssertNil(context.exception, script)
            return result
        }
        func labels(_ low: Double, _ high: Double, _ count: Int = 6) -> String { run("axis.ticks(\(low), \(high), \(count)).ticks.map(function (t) { return t.label }).join()") }
        XCTAssertEqual(run("axis.text(60000)"), "2023-02-25 00:00:00")
        XCTAssertEqual(run("axis.text(51544.5)"), "2000-01-01 12:00:00")
        XCTAssertEqual(run("axis.text(60000 - 0.4 / 86400)"), "2023-02-25 00:00:00")
        XCTAssertEqual(run("dateAxis(-2440587.5 * 86400, 86400).text(2411508.5)"), "1890-05-21 00:00:00")
        XCTAssertEqual(run("axis.text(1e9)"), "")
        XCTAssertEqual(labels(11508, 61000), "1900,1950,2000")
        XCTAssertEqual(labels(60000, 60300), "2023-03,2023-05,2023-07,2023-09,2023-11")
        XCTAssertEqual(labels(60000, 60040), "2023-03-01,2023-03-11,2023-03-21,2023-04-01")
        XCTAssertEqual(labels(60000, 60001), "2023-02-25,06:00,12:00,18:00,2023-02-26")
        XCTAssertEqual(labels(60000.5, 60000.5 + 60.0 / 86400), "12:00:00,12:00:10,12:00:20,12:00:30,12:00:40,12:00:50,12:01:00")
        XCTAssertTrue(labels(60000.5, 60000.5 + 1.0 / 86400, 5).hasPrefix("12:00:00.0,12:00:00.2,12:00:00.4"))
        XCTAssertEqual(run("axis.ticks(60000, 60000 + 1e-9, 5)"), "null")
        // The day is told once the ticks are of the time
        XCTAssertEqual(run("axis.ticks(60000, 60300, 6).day"), "null")
        XCTAssertEqual(run("axis.ticks(60000.1, 60000.2, 6).day"), "2023-02-25")
        XCTAssertEqual(run("axis.ticks(60000.9, 60001.2, 6).day"), "2023-02-25 – 2023-02-26")
        // Everywhere inside, in order, at the right places, and neither too many nor none
        XCTAssertEqual(run("""
            var wrong = [];
            for (var length = 60000; length > 1e-4; length /= 1.37) [15000.123, 51543.9, 59999.77].forEach(function (low) {
              var t = axis.ticks(low, low + length, 8).ticks;
              if (t.length < 2 || t.length > 13 || t.some(function (one, i) {
                return one.value < low || one.value > low + length || i && one.value <= t[i - 1].value || axis.text(one.value).indexOf(one.label.slice(0, 8)) < 0;
              })) wrong.push(low + ' ' + length + ': ' + t.map(function (one) { return one.label; }));
            });
            wrong.join('; ')
            """), "")
    }

    func testDatesOfFiles() throws {
        func first(_ name: String, unit: String? = nil, _ first: Double, _ cards: [String] = []) -> Double? {
            let column = FITSColumn(index: 1, name: name, format: "D", unit: unit, typeCode: 82, repeatCount: 1)
            return DateAxis(column, FITSHeader(cards: cards.map { FITSCard($0) }), times: [.nan, first]).map { ($0.zero + first * $0.unit).rounded() }
        }
        // All of them are the start of 2023-02-25
        let day = 1_677_283_200.0
        XCTAssertEqual(first("mjd", 60000), day)
        XCTAssertEqual(first("diaSource.midpointMjdTai", 60000), day)
        XCTAssertEqual(first("hjd", 2_460_000.5), day)
        XCTAssertEqual(first("btjd", 3000.5), day)
        // By the header: TESS, Kepler in two parts, and X-rays in seconds
        XCTAssertEqual(first("TIME", unit: "BJD - 2457000, days", 3000.5, ["BJDREFI =              2457000", "BJDREFF =                  0.0", "TIMEUNIT= 'd       '"]), day)
        XCTAssertEqual(first("TIME", unit: "s", 86400, ["MJDREF  =              59999.0"]), day)
        XCTAssertNil(first("jd", 8000))
        XCTAssertNil(first("time", 100))
        XCTAssertNil(first("mjd", -500_000))
    }

    func testBands() throws {
        func file(_ type: String, _ bands: [String], count: Int = 200, flags: Bool = false) throws -> FITSFile {
            let rows = (0..<count).map { "<TR><TD>\($0)</TD><TD>\(10 + $0 % bands.count * 3).\($0 % 7)</TD><TD>\(bands[$0 % bands.count])</TD>\(flags ? "<TD>\($0 < 9 ? 1 : 0)</TD>" : "")</TR>" }.joined()
            return try other("a.vot", "<VOTABLE><TABLE><FIELD name='mjd' datatype='double'/><FIELD name='mag' datatype='double'/><FIELD name='filter' \(type)/>\(flags ? "<FIELD name='quality' datatype='int'/>" : "")<DATA><TABLEDATA>\(rows)</TABLEDATA></DATA></TABLE></VOTABLE>").file
        }
        func plot(_ type: String, _ bands: [String], count: Int = 200, flags: Bool = false) throws -> Plot {
            let file = try file(type, bands, count: count, flags: flags)
            return try XCTUnwrap(file.plot(for: file.hdus[1]))
        }
        let text = "datatype='char' arraysize='*'"
        let three = try plot(text, ["zr", "zi", "", "zg"], count: 2500)
        XCTAssertEqual(three.series.map(\.band), ["zg", "zr", "zi", ""])
        XCTAssertEqual(three.series.map(\.colour), [.green, .red, .orange, .blue])
        XCTAssertEqual(three.series.map(\.x.count), [625, 625, 625, 625])
        XCTAssertEqual(three.series[0].x.prefix(2), [3, 7])
        XCTAssertEqual(try plot("datatype='int'", ["2", "1"]).series.map(\.band), ["1", "2"])
        // One of them, or too many, are not to be told apart
        for bands in [["V"], (0..<30).map { "n\($0)" }] {
            let one = try plot(text, bands)
            XCTAssertEqual(one.series.count, 1)
            XCTAssertNil(one.series[0].band)
        }
        // Dimmed points are apart from the bands
        let flagged = try plot(text, ["B", "V"], flags: true)
        XCTAssertEqual(flagged.series.map(\.isFlagged), [true, false, false])
        XCTAssertEqual(flagged.series.map(\.band), [nil, "B", "V"])

        // No two of the same colour
        for bands in [["g", "V", "R", "r", "W1", "W2", "1", "Ic", "i", "c", "o", "x"], ["BP", "G", "RP"], ["W1", "W2", "W3", "W4"]] {
            XCTAssertEqual(Set(BandColour.of(bands)).count, bands.count)
        }

        XCTAssertEqual(BandColour.of(BandColour.allCases.map { "n\($0)" }).count, RowBands.most)
        XCTAssertEqual(BandColour.of(["B", "V", "Vis"]), [.blue, .green, .pink])

        // Few points far away from the others are in sight if they are a band
        var many = Plot.Series(x: (0..<500).map(Double.init), y: (0..<500).map { 10 + Double($0 % 10) / 100 }), few = Plot.Series(x: [5], y: [16])
        (many.band, few.band) = ("a", "b")
        let graph = Graph(Plot(kind: "", series: [many, few], style: .points, xLabel: "", yLabel: ""), size: CGSize(width: 800, height: 400))
        XCTAssertTrue(graph.yRange.contains(16) && !graph.isClipped)

        let html = page(try file(text, ["&lt;g&gt;", "V"]).url)
        XCTAssertTrue(html.contains("class=\"legend\"") && html.contains("&lt;g&gt; <small>100</small>") && !html.contains("<g> <small>"))
    }

    func testDamagedVOTables() throws {
        func table(_ fields: String, _ data: String) -> String { "<VOTABLE><TABLE>\(fields)<DATA>\(data)</DATA></TABLE></VOTABLE>" }
        let int = "<FIELD name='n' datatype='int'/>", stream = "<BINARY><STREAM encoding='base64'>AAAAAQAAAAI=</STREAM></BINARY>"
        XCTAssertEqual(try other("a.vot", table(int, stream)).rows, [["1"], ["2"]])
        for text in [
            "<html></html>", "<VOTABLE><RESOURCE><INFO name='QUERY_STATUS' value='ERROR'>No</INFO></RESOURCE></VOTABLE>",
            table(int, "<BINARY><STREAM encoding='base64'>AAAA</STREAM></BINARY>"), table("", stream),
            // Of no size, too large, and out of place
            table("<FIELD name='n' datatype='int' arraysize='0'/>", stream), table("<FIELD name='n' datatype='int' arraysize='-5'/>", stream),
            table("<FIELD name='n' datatype='int' arraysize='99999999999x99999999999'/>", stream),
            "<VOTABLE><TABLE>\(int)\(stream)</TABLE></VOTABLE>",
        ] { XCTAssertThrowsError(try other("a.vot", text), text) }

        // Rows with too few or too many cells, not closed, or empty
        let uneven = "<TR><TD>1</TD></TR><TR><TD>2</TD><TD>3</TD><TD>4</TD></TR><TR></TR><TR><TD>5</TD><TR><TD>6</TD><TD>7</TD></TR>"
        XCTAssertEqual(try other("a.vot", table(int + int, "<TABLEDATA>\(uneven)</TABLEDATA>")).rows, [["1", "-"], ["2", "3"], ["-", "-"], ["5", "-"], ["6", "7"]])

        // The rows before the end are there
        let whole = table(int + int, "<TABLEDATA><TR><TD>1</TD><TD>2</TD></TR><TR><TD>3</TD><TD>4</TD></TR></TABLEDATA>")
        for length in [whole.range(of: "<TD>4")!, whole.range(of: "4</TD>")!] {
            let cut = try other("a.vot", String(whole[..<length.lowerBound]))
            XCTAssertEqual(cut.rows, [["1", "2"], ["3", "-"]])
            XCTAssertNotNil(cut.file.problem)
        }
    }

    func testLargeVOTables() throws {
        let url = directory.appendingPathComponent("a.vot"), start = "<VOTABLE><TABLE><FIELD name='n' datatype='int'/><FIELD name='m' datatype='short'/><DATA>"
        let bytes = Data((0..<100).flatMap { [0, 0, 0, UInt8($0), 0, 1] })
        let text = (0..<100).map { "<TR><TD>\($0)</TD><TD>1</TD></TR>" }.joined()
        for data in ["<TABLEDATA>\(text)</TABLEDATA>", "<BINARY><STREAM encoding='base64'>\(bytes.base64EncodedString(options: .lineLength64Characters))</STREAM></BINARY>"] {
            let all = Data((start + data + "</DATA></TABLE></VOTABLE>").utf8)
            try all.write(to: url)
            XCTAssertEqual(try readOtherFormat(url)?.first?.isCut, false)
            // Wherever it is cut
            for limit in (start.utf8.count + 60)..<(start.utf8.count + 260) {
                let part = try XCTUnwrap(try readOtherFormat(url, limit: limit)?.first)
                XCTAssertTrue(part.isCut)
                let columns = part.columns
                XCTAssertEqual(columns[0].rowCount, columns[1].rowCount)
                XCTAssertTrue((1..<60).contains(columns[0].rowCount), "\(limit)")
            }
        }
    }

    private func binary(_ name: String, _ text: String) throws -> (url: URL, data: Data) {
        let url = directory.appendingPathComponent(name), data = try XCTUnwrap(Data(base64Encoded: text))
        try data.write(to: url)
        return (url, data)
    }

    private func cells(_ url: URL, rows: [Int]) throws -> [String] {
        let file = try FITSFile(url: url), hdu = try XCTUnwrap(file.hdus.last)
        guard case .table(_, let columns) = hdu.content else { throw FITSError("Not a table") }
        return columns.map { column in "\(column.name) \(column.format): " + rows.map { file.cellText(column, of: hdu, row: $0) }.joined(separator: " | ") }
    }

    /// They are to be refused, or read as something, but not to crash.
    private func checkDamaged(_ url: URL, _ data: Data) throws {
        for i in stride(from: 4, to: data.count, by: 3) {
            for mask in [0xff, 0x80, 0x01] as [UInt8] {
                var damaged = data
                damaged[i] ^= mask
                try damaged.write(to: url)
                _ = try? readOtherFormat(url)
                _ = try? readOtherFormat(url, limit: 20)
            }
        }
        for length in stride(from: 0, to: data.count, by: 7) {
            try data.prefix(length).write(to: url)
            _ = try? readOtherFormat(url)
        }
    }

    func testParquet() throws {
        // Written by pyarrow: compressed by Snappy, in two groups of rows, with structures and lists
        let some = try binary("some.parquet", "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")
        XCTAssertEqual(try cells(some.url, rows: [0, 1, 11]), [
            "id int64: 4611686018427387905 | 4611686018427387906 | 4611686018427387916", "ra double: 0.00000000000000 | - | 2.75000000000000",
            "name string: é0 | é1 | é3", "flag boolean: T | F | F", "when timestamp: 1955-01-01T00:00:00.250 | 1955-04-11T00:00:00.250 | 1958-01-05T00:00:00.250",
            "day date: 1960-02-29 | 1960-03-01 | 1960-03-11", "big uint64: 18446744073709551615 | 18446744073709551614 | 18446744073709551604",
            "pair double[2]: [2] | [2] | [2]", "some list of int32: [0] | [9] | [0]", "obj.mag double: 0.00000000000000 | 0.100000000000000 | 1.10000000000000",
            "obj.band string: g | r | i", "lc.mjd list of double: [0] | [1] | [2]", "blob binary: [3] | [3] | [3]",
        ])
        XCTAssertTrue(page(some.url).contains("<h2><b>some</b> <span class=\"kind\">Table 12 rows × 13 columns"))

        // Any number of the first rows is the same as in the whole
        let whole = try XCTUnwrap(try readOtherFormat(some.url)?.first)
        XCTAssertFalse(whole.isCut)
        for limit in 1...400 {
            let part = try XCTUnwrap(try readOtherFormat(some.url, limit: limit)?.first)
            XCTAssertEqual(part.totalRows, 12)
            XCTAssertEqual(part.isCut, part.columns[0].rowCount < 12)
            XCTAssertEqual(Set(part.columns.map(\.rowCount)).count, 1)
        }

        // By Zstandard, with the other encodings
        let packed = try binary("packed.parquet", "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")
        let file = try FITSFile(url: packed.url), hdu = try XCTUnwrap(file.hdus.last)
        guard case .table(let rows, let columns) = hdu.content else { return XCTFail("Not a table") }
        XCTAssertEqual(rows, 1500)
        XCTAssertEqual(try file.readColumn(columns[0], of: hdu, count: rows).reduce(0, +), 792750)
        XCTAssertEqual(try file.readColumn(columns[2], of: hdu, count: rows).filter(\.isFinite).reduce(0, +), 127840.75)
        XCTAssertEqual((0..<rows).map { file.cellText(columns[1], of: hdu, row: $0) }, (0..<rows).map { "star \($0 * $0 % 97) of \($0 % 13)" })

        // The unit and the description are from astropy
        let units = try binary("units.parquet", "UEFSMRUEFSAVJEwVBBUAEgAAEDwAAAAAAAAlQAAAAAAAACZAFQAVEhUWLBUEFRAVBhUGHBgIAAAAAAAAJkAYCAAAAAAAACVAFgAoCAAAAAAAACZAGAgAAAAAAAAlQBERAAAACSACAAAABAEBAwIVBBksNQAYBnNjaGVtYRUCABUKJQIYAnJhABYEGRwZHCYAHBUKGTUABhAZGAJyYRUCFgQWzAEW1AEmSCYIHBgIAAAAAAAAJkAYCAAAAAAAACVAFgAoCAAAAAAAACZAGAgAAAAAAAAlQBERABksFQQVABUCABUAFRAVAgA8KQYZJgAEAAAAFswBFgQmCBbUAQAZLBgPdGFibGVfbWV0YV95YW1sGGNkYXRhdHlwZToKLSB7bmFtZTogcmEsIHVuaXQ6IGRlZywgZGF0YXR5cGU6IGZsb2F0NjQsIGRlc2NyaXB0aW9uOiAnUmlnaHQgYXNjZW5zaW9uLCBvZiB0aGUgc291cmNlJ30AGAxBUlJPVzpzY2hlbWEYgAMvLy8vL3hnQkFBQVFBQUFBQUFBS0FBNEFCZ0FGQUFnQUNnQUFBQUFCQkFBUUFBQUFBQUFLQUF3QUFBQUVBQWdBQ2dBQUFLQUFBQUFFQUFBQUFRQUFBQXdBQUFBSUFBd0FCQUFJQUFnQUFBQndBQUFBQkFBQUFHTUFBQUJrWVhSaGRIbHdaVG9LTFNCN2JtRnRaVG9nY21Fc0lIVnVhWFE2SUdSbFp5d2daR0YwWVhSNWNHVTZJR1pzYjJGME5qUXNJR1JsYzJOeWFYQjBhVzl1T2lBblVtbG5hSFFnWVhOalpXNXphVzl1TENCdlppQjBhR1VnYzI5MWNtTmxKMzBBRHdBQUFIUmhZbXhsWDIxbGRHRmZlV0Z0YkFBQkFBQUFGQUFBQUJBQUZBQUlBQVlBQndBTUFBQUFFQUFRQUFBQUFBQUJBeEFBQUFBY0FBQUFCQUFBQUFBQUFBQUNBQUFBY21FQUFBQUFCZ0FJQUFZQUJnQUFBQUFBQWdBQUFBQUEAGCBwYXJxdWV0LWNwcC1hcnJvdyB2ZXJzaW9uIDI0LjAuMBkcHAAAAMMCAABQQVIx")
        guard case .table(_, let described)? = try FITSFile(url: units.url).hdus.last?.content else { return XCTFail("Not a table") }
        XCTAssertEqual(described[0].unit, "deg")
        XCTAssertEqual(described[0].comment, "Right ascension, of the source")

        try checkDamaged(some.url, some.data)
    }

    func testTablesByRow() throws {
        let rows = (0..<150).map { "<TR><TD>\($0).5</TD><TD>&lt;n\($0)&gt;</TD></TR>" }.joined()
        func table(_ rows: String) throws -> URL {
            try other("a.vot", "<VOTABLE><TABLE><FIELD name='x&lt;' datatype='double' unit='mag'><DESCRIPTION>The &quot;x&quot;</DESCRIPTION></FIELD><FIELD name='id' datatype='char' arraysize='*'/><DATA><TABLEDATA>\(rows)</TABLEDATA></DATA></TABLE></VOTABLE>").file.url
        }
        let url = try table(rows), html = page(url)
        XCTAssertTrue(html.contains("<div class=\"scroll columns\"><table") && html.contains("<div class=\"scroll rows\" hidden>"))
        XCTAssertTrue(html.contains("<th class=\"number\" title=\"The &quot;x&quot;\"><span class=\"key\">x&lt;</span><br>double<br>mag"))
        XCTAssertTrue(html.contains("<tr><th>100<td class=\"number\">99.5000000000000<td>&lt;n99&gt;</tr>"))
        XCTAssertFalse(html.contains("<th>101<"))
        // The few rows by column are as they were
        XCTAssertTrue(html.contains("<th>20</tr>"))

        var options = RenderOptions()
        options.tables = .rows
        options.tableCells = 50
        let limited = PreviewPage(options: options) { _, name in name }.html(for: url)
        XCTAssertTrue(limited.contains("<div class=\"scroll columns\" hidden>") && limited.contains("<div class=\"scroll rows\"><table"))
        XCTAssertTrue(limited.contains("<tr><th>25<td") && !limited.contains("<tr><th>26<td"))
        XCTAssertFalse(page(try table("")).contains("<div class=\"tables\">"))
    }

    func testDamagedNumbers() throws {
        // Made by hand: days near the ends of 64-bit integers, lengths of levels that overflow when added, and an old timestamp of the least number
        let days = try binary("days.parquet", "UEFSMRYAFkAWQCwWCBYAFgYWBgAA/////////3+UBfX/////fwAAAAAAAACAAAAAAAAAAAAWAhksSAFzFgIAFgQmABgBYSYMABYIGRwZHCYIHBYEGRYAGRgBYRYAFggWYhZiJggAABZiFggAADgAAABQQVIx")
        XCTAssertTrue(try cells(days.url, rows: [0, 1, 2, 3]).contains { $0.hasSuffix("- | - | - | 1970-01-01") })
        let levels = try binary("levels.parquet", "UEFSMRYGFhAWEFwWAhYAFgIWABb+//////////8BFv7//////////wESAAAFAAAAAAAAABYCGSxIAXMWAgAWBCYAGAFhABYCGRwZHCYIHBYEGRYAGRgBYRYAFgIWYBZgJggAABZgFgIAADYAAABQQVIx")
        XCTAssertThrowsError(try FITSFile(url: levels.url))
        let old = try binary("old.parquet", "UEFSMRYAFhgWGCwWAhYAFgYWBgAAAAAAAAAAAICMPSUAFgIZLEgBcxYCABYGJgAYAWEAFgIZHBkcJggcFgYZFgAZGAFhFgAWAhY6FjomCAAAFjoWAgAANgAAAFBBUjE=")
        XCTAssertNoThrow(try FITSFile(url: old.url))

        let stream = "<STREAM encoding='base64'>AAAAAAAAAAA=</STREAM>"
        for inside in ["datatype='bit' arraysize='-5'/><DATA><BINARY>\(stream)</BINARY></DATA>",
                       "datatype='int'/><DATA><FIELD name='b' datatype='int'/><BINARY>\(stream)</BINARY></DATA>"] {
            XCTAssertThrowsError(try other("f.vot", "<VOTABLE><RESOURCE><TABLE><FIELD name='a' \(inside)</TABLE></RESOURCE></VOTABLE>"), inside)
        }
    }

    func testAvro() throws {
        // Written by fastavro, by deflate
        let alerts = try binary("alerts.avro", "T2JqAQQUYXZyby5jb2RlYw5kZWZsYXRlFmF2cm8uc2NoZW1hgg97InR5cGUiOiAicmVjb3JkIiwgIm5hbWUiOiAiYS5iLmFsZXJ0IiwgImZpZWxkcyI6IFt7ImRvYyI6ICJUaGUgaWRlbnRpZmllciIsICJuYW1lIjogImlkIiwgInR5cGUiOiAibG9uZyJ9LCB7Im5hbWUiOiAiY2FuZGlkYXRlIiwgInR5cGUiOiB7InR5cGUiOiAicmVjb3JkIiwgIm5hbWUiOiAiYS5iLmRldCIsICJmaWVsZHMiOiBbeyJuYW1lIjogImpkIiwgInR5cGUiOiAiZG91YmxlIn0sIHsibmFtZSI6ICJtYWdwc2YiLCAidHlwZSI6IFsibnVsbCIsICJmbG9hdCJdfSwgeyJuYW1lIjogImZpZCIsICJ0eXBlIjogImludCJ9XX19LCB7Im5hbWUiOiAicHJ2X2NhbmRpZGF0ZXMiLCAidHlwZSI6IFsibnVsbCIsIHsidHlwZSI6ICJhcnJheSIsICJpdGVtcyI6ICJhLmIuZGV0In1dfSwgeyJuYW1lIjogIm5hbWUiLCAidHlwZSI6IFsibnVsbCIsICJzdHJpbmciXX0sIHsibmFtZSI6ICJnb29kIiwgInR5cGUiOiAiYm9vbGVhbiJ9LCB7Im5hbWUiOiAiYmFuZCIsICJ0eXBlIjogeyJ0eXBlIjogImVudW0iLCAibmFtZSI6ICJhLmIuZSIsICJzeW1ib2xzIjogWyJnIiwgInIiXX19LCB7Im5hbWUiOiAid2hlbiIsICJ0eXBlIjogeyJsb2dpY2FsVHlwZSI6ICJ0aW1lc3RhbXAtbWlsbGlzIiwgInR5cGUiOiAibG9uZyJ9fSwgeyJuYW1lIjogImNvc3QiLCAidHlwZSI6IHsibG9naWNhbFR5cGUiOiAiZGVjaW1hbCIsICJwcmVjaXNpb24iOiA5LCAic2NhbGUiOiAyLCAidHlwZSI6ICJieXRlcyJ9fSwgeyJuYW1lIjogIm0iLCAidHlwZSI6IHsidHlwZSI6ICJtYXAiLCAidmFsdWVzIjogImZsb2F0In19LCB7Im5hbWUiOiAiYW55IiwgInR5cGUiOiBbIm51bGwiLCAiaW50IiwgInN0cmluZyJdfSwgeyJuYW1lIjogImhhc2giLCAidHlwZSI6IHsidHlwZSI6ICJmaXhlZCIsICJuYW1lIjogImEuYi5mIiwgInNpemUiOiAyfX0sIHsibmFtZSI6ICJjdXQiLCAidHlwZSI6IFsibnVsbCIsICJieXRlcyJdfV19ADAxMjM0NTY3ODlhYmNkZWYErgTt2DFLxDAUB/D0mVH8DA93Ue9maStWCOhx0A7ltmhbuKGttDmwW1FHB0dHV7+As+AmfhdXN02uHrckyIHj+0HaPEr+POgS3k3/y2NL2wEw9hAC8KH+8nX9GMJQ8YBxBvzt2YO7l4/3zwJuOVwz9upDpz8HDHa8b+hnsTifnkWIR2iR4D5e1lVRN2WLqsZTkcTYKlllsslsBxCPRTIVqTVvbzzSebJpZIeZVBJVd5XbU9YmYSpidPRn8qpFeZE3WBer5HmZV+28rlp33qEjb/xXN468kbO/jUVpEk1OnP9j8zwTRgghhBBC/o25a/u9uVDrpR+B2T8xQgghhBBCiMXW8No1w+z7cDnKHubVfHHAOChd/wARhZwwMTIzNDU2Nzg5YWJjZGVm")
        let found = try cells(alerts.url, rows: [0, 1])
        for line in ["id int64: 4611686018427387905 | -2", "prv_candidates.jd list of double: [2] | [0]", "name string: é | -", "good boolean: T | F", "band string: r | g",
                     "when timestamp: 2026-01-02T03:04:05.250 | 2026-01-02T03:04:05.250", "cut binary: [5760] | [0]", "hash fixed: 01ff | 0000", "m.key list of string: x, y | "] {
            XCTAssertTrue(found.contains(line), "\(line) is not in \(found)")
        }
        let part = try XCTUnwrap(try readOtherFormat(alerts.url, limit: 1)?.first)
        XCTAssertTrue(part.isCut)
        XCTAssertEqual(part.totalRows, 2)
        XCTAssertEqual(Set(part.columns.map(\.rowCount)), [1])
        try checkDamaged(alerts.url, alerts.data)
    }

    func testAlerts() throws {
        // Written by fastavro: an alert as those of ZTF, one with nothing before it, and the two in one file
        let one = try binary("one.avro", "T2JqAQQUYXZyby5jb2RlYw5kZWZsYXRlFmF2cm8uc2NoZW1huA97InR5cGUiOiAicmVjb3JkIiwgIm5hbWUiOiAiYWxlcnQiLCAiZmllbGRzIjogW3sibmFtZSI6ICJvYmplY3RJZCIsICJ0eXBlIjogInN0cmluZyJ9LCB7Im5hbWUiOiAiY2FuZGlkYXRlIiwgInR5cGUiOiB7InR5cGUiOiAicmVjb3JkIiwgIm5hbWUiOiAiZGV0IiwgImZpZWxkcyI6IFt7Im5hbWUiOiAiamQiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogImZpZCIsICJ0eXBlIjogImludCJ9LCB7Im5hbWUiOiAiZGlmZm1hZ2xpbSIsICJ0eXBlIjogWyJudWxsIiwgImZsb2F0Il19LCB7Im5hbWUiOiAibWFncHNmIiwgInR5cGUiOiBbIm51bGwiLCAiZmxvYXQiXX1dfX0sIHsibmFtZSI6ICJwcnZfY2FuZGlkYXRlcyIsICJ0eXBlIjogWyJudWxsIiwgeyJ0eXBlIjogImFycmF5IiwgIml0ZW1zIjogImRldCJ9XX0sIHsibmFtZSI6ICJmcF9oaXN0cyIsICJ0eXBlIjogWyJudWxsIiwgeyJ0eXBlIjogImFycmF5IiwgIml0ZW1zIjogeyJ0eXBlIjogInJlY29yZCIsICJuYW1lIjogImZwIiwgImZpZWxkcyI6IFt7Im5hbWUiOiAiamQiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogImZpZCIsICJ0eXBlIjogImludCJ9LCB7Im5hbWUiOiAiZm9yY2VkaWZmaW1mbHV4IiwgInR5cGUiOiAiZG91YmxlIn0sIHsibmFtZSI6ICJmb3JjZWRpZmZpbWZsdXh1bmMiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogIm1hZ3pwc2NpIiwgInR5cGUiOiAiZG91YmxlIn1dfX1dfSwgeyJuYW1lIjogImN1dG91dFNjaWVuY2UiLCAidHlwZSI6IFsibnVsbCIsIHsidHlwZSI6ICJyZWNvcmQiLCAibmFtZSI6ICJjdXQiLCAiZmllbGRzIjogW3sibmFtZSI6ICJmaWxlTmFtZSIsICJ0eXBlIjogInN0cmluZyJ9LCB7Im5hbWUiOiAic3RhbXBEYXRhIiwgInR5cGUiOiAiYnl0ZXMifV19XX0sIHsibmFtZSI6ICJjdXRvdXRUZW1wbGF0ZSIsICJ0eXBlIjogWyJudWxsIiwgImN1dCJdfSwgeyJuYW1lIjogIm90aGVyIiwgInR5cGUiOiAiYnl0ZXMifV19ADAxMjM0NTY3ODlhYmNkZWYC0gUTigpxMzIrSS0uYWBgOLDimJMjCxMDwxJHIDHBkYkNJLgEKMgE5C8ACc5wBAo5LIWrYwCpWIqsbYojAxMHSBgkysQABpEOEFoFSls6wE2BCHywx6ZgGQEFB+AKPmT+OIBMgxUwCSXqpWWWFOulV71jlO8GO4qB6f/bcxs5Gxx4HC72TGLVscn+KLKeYwVH+kOLvkcafc9uzm9NSvwor7Lkl8otC37Hrdd6XOVf58zMPfut65Tte9+3WYH5/6pva+dXXT097/e7/QZfuRgYGv5nmQnqZ176dH3vckuQcxyOcfoZVQs3iAGt40kCu6EhKtjTN8DHVUHBVgELCMEmiB84eYYEeEZgNU/X2Ih08/wcIzyDFXC4j1zzDHGYZ0ymeUbUc5+rnwvpmkbBKBgFo2AUjIJRMApGAd2AA7Bh77AAiBuAGNj6B3UA7BsYRsEoGAWjYBSMglEwCkbBKBgFWIAEdAC6JCMzLx0AMDEyMzQ1Njc4OWFiY2RlZg==")
        let alone = try binary("alone.avro", "T2JqAQQUYXZyby5jb2RlYw5kZWZsYXRlFmF2cm8uc2NoZW1huA97InR5cGUiOiAicmVjb3JkIiwgIm5hbWUiOiAiYWxlcnQiLCAiZmllbGRzIjogW3sibmFtZSI6ICJvYmplY3RJZCIsICJ0eXBlIjogInN0cmluZyJ9LCB7Im5hbWUiOiAiY2FuZGlkYXRlIiwgInR5cGUiOiB7InR5cGUiOiAicmVjb3JkIiwgIm5hbWUiOiAiZGV0IiwgImZpZWxkcyI6IFt7Im5hbWUiOiAiamQiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogImZpZCIsICJ0eXBlIjogImludCJ9LCB7Im5hbWUiOiAiZGlmZm1hZ2xpbSIsICJ0eXBlIjogWyJudWxsIiwgImZsb2F0Il19LCB7Im5hbWUiOiAibWFncHNmIiwgInR5cGUiOiBbIm51bGwiLCAiZmxvYXQiXX1dfX0sIHsibmFtZSI6ICJwcnZfY2FuZGlkYXRlcyIsICJ0eXBlIjogWyJudWxsIiwgeyJ0eXBlIjogImFycmF5IiwgIml0ZW1zIjogImRldCJ9XX0sIHsibmFtZSI6ICJmcF9oaXN0cyIsICJ0eXBlIjogWyJudWxsIiwgeyJ0eXBlIjogImFycmF5IiwgIml0ZW1zIjogeyJ0eXBlIjogInJlY29yZCIsICJuYW1lIjogImZwIiwgImZpZWxkcyI6IFt7Im5hbWUiOiAiamQiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogImZpZCIsICJ0eXBlIjogImludCJ9LCB7Im5hbWUiOiAiZm9yY2VkaWZmaW1mbHV4IiwgInR5cGUiOiAiZG91YmxlIn0sIHsibmFtZSI6ICJmb3JjZWRpZmZpbWZsdXh1bmMiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogIm1hZ3pwc2NpIiwgInR5cGUiOiAiZG91YmxlIn1dfX1dfSwgeyJuYW1lIjogImN1dG91dFNjaWVuY2UiLCAidHlwZSI6IFsibnVsbCIsIHsidHlwZSI6ICJyZWNvcmQiLCAibmFtZSI6ICJjdXQiLCAiZmllbGRzIjogW3sibmFtZSI6ICJmaWxlTmFtZSIsICJ0eXBlIjogInN0cmluZyJ9LCB7Im5hbWUiOiAic3RhbXBEYXRhIiwgInR5cGUiOiAiYnl0ZXMifV19XX0sIHsibmFtZSI6ICJjdXRvdXRUZW1wbGF0ZSIsICJ0eXBlIjogWyJudWxsIiwgImN1dCJdfSwgeyJuYW1lIjogIm90aGVyIiwgInR5cGUiOiAiYnl0ZXMifV19ADAxMjM0NTY3ODlhYmNkZWYCvgRjy0stZ2BgOLDimJMjCxMDwxJHIDHBkYGBSShRLy2zpFgvveodo3w3BwMIMP1/e24jZ4MDj8PFnkmsOjbZH0XWc6zgSH9o0fdIo+/ZzfmtSYkf5VWW/FK5ZcHvuPVaj6v865yZuWe/dZ2yfe/7Nisw/1/1be38qqun5/1+t9/gKxcDQ8P/LDNB/cxLn67vXW7JArTD4Rinn1G1cIMY0DqeJLAbGqKCPX0DfFwVFGwVsIAQbIL4gZNnSIBnBFbzdI2NSDfPzzHCM1gBh/vINc8Qh3nGZJpnRD33ufq5kK5pFIyCUTAKRsEoGAWjYBTQDTgcADasFwBxAxA7ADGwoW3fwDAKRsEoGAWjYBSMglEwCkbBKMACJKAD0CUZmXnpADAxMjM0NTY3ODlhYmNkZWY=")
        let two = try binary("two.avro", "T2JqAQQUYXZyby5jb2RlYw5kZWZsYXRlFmF2cm8uc2NoZW1huA97InR5cGUiOiAicmVjb3JkIiwgIm5hbWUiOiAiYWxlcnQiLCAiZmllbGRzIjogW3sibmFtZSI6ICJvYmplY3RJZCIsICJ0eXBlIjogInN0cmluZyJ9LCB7Im5hbWUiOiAiY2FuZGlkYXRlIiwgInR5cGUiOiB7InR5cGUiOiAicmVjb3JkIiwgIm5hbWUiOiAiZGV0IiwgImZpZWxkcyI6IFt7Im5hbWUiOiAiamQiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogImZpZCIsICJ0eXBlIjogImludCJ9LCB7Im5hbWUiOiAiZGlmZm1hZ2xpbSIsICJ0eXBlIjogWyJudWxsIiwgImZsb2F0Il19LCB7Im5hbWUiOiAibWFncHNmIiwgInR5cGUiOiBbIm51bGwiLCAiZmxvYXQiXX1dfX0sIHsibmFtZSI6ICJwcnZfY2FuZGlkYXRlcyIsICJ0eXBlIjogWyJudWxsIiwgeyJ0eXBlIjogImFycmF5IiwgIml0ZW1zIjogImRldCJ9XX0sIHsibmFtZSI6ICJmcF9oaXN0cyIsICJ0eXBlIjogWyJudWxsIiwgeyJ0eXBlIjogImFycmF5IiwgIml0ZW1zIjogeyJ0eXBlIjogInJlY29yZCIsICJuYW1lIjogImZwIiwgImZpZWxkcyI6IFt7Im5hbWUiOiAiamQiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogImZpZCIsICJ0eXBlIjogImludCJ9LCB7Im5hbWUiOiAiZm9yY2VkaWZmaW1mbHV4IiwgInR5cGUiOiAiZG91YmxlIn0sIHsibmFtZSI6ICJmb3JjZWRpZmZpbWZsdXh1bmMiLCAidHlwZSI6ICJkb3VibGUifSwgeyJuYW1lIjogIm1hZ3pwc2NpIiwgInR5cGUiOiAiZG91YmxlIn1dfX1dfSwgeyJuYW1lIjogImN1dG91dFNjaWVuY2UiLCAidHlwZSI6IFsibnVsbCIsIHsidHlwZSI6ICJyZWNvcmQiLCAibmFtZSI6ICJjdXQiLCAiZmllbGRzIjogW3sibmFtZSI6ICJmaWxlTmFtZSIsICJ0eXBlIjogInN0cmluZyJ9LCB7Im5hbWUiOiAic3RhbXBEYXRhIiwgInR5cGUiOiAiYnl0ZXMifV19XX0sIHsibmFtZSI6ICJjdXRvdXRUZW1wbGF0ZSIsICJ0eXBlIjogWyJudWxsIiwgImN1dCJdfSwgeyJuYW1lIjogIm90aGVyIiwgInR5cGUiOiAiYnl0ZXMifV19ADAxMjM0NTY3ODlhYmNkZWYEygZjy0stZ2BgOLDimJMjCxMDwxJHIDHBkYGBSShRLy2zpFgvveodo3w3BwMIMP1/e24jZ4MDj8PFnkmsOjbZH0XWc6zgSH9o0fdIo+/ZzfmtSYkf5VWW/FK5ZcHvuPVaj6v865yZuWe/dZ2yfe/7Nisw/1/1be38qqun5/1+t9/gKxcDQ8P/LDNB/cxLn67vXW7JArTD4Rinn1G1cIMY0DqeJLAbGqKCPX0DfFwVFGwVsIAQbIL4gZNnSIBnBFbzdI2NSDfPzzHCM1gBh/vINc8Qh3nGZJpnRD33ufq5kK5pFIyCUTAKRsEoGAWjYBTQDTgcADasFwBxAxA7ADGwoW3fwDAKRsEoGAWjYBSMglEwCkbBKMACJKAD0CUZmXnpQlEhbkZmJanFJQyYI+dMbCDBJUBBJiB/AUhwhiNQyGEpXB3IwANLkbVNcWRgAo+wg0SZIFZGOkBoFSht6QA3BSLwwR6bgmUEFByAK/iQ+eMAMg1WMDrsTwoYHfYfBaNgFIyCUTAKRsEoGAWDCYwO+4+CUTAKRsEoGAWjYBSMglFAPEAZ9gcAMDEyMzQ1Njc4OWFiY2RlZg==")
        func plot(_ url: URL) throws -> Plot {
            let file = try FITSFile(url: url)
            return try XCTUnwrap(file.plot(for: file.hdus[1]))
        }
        let all = try plot(one.url)
        XCTAssertEqual([all.kind, all.xLabel, all.yLabel], ["Light curve", "jd", "magpsf"])
        XCTAssertTrue(all.invertedY && all.dates != nil && !all.isOfFirstRow)
        XCTAssertEqual(all.series.map(\.mark), [.limit, .forced, .detection, .detection, .current])
        XCTAssertEqual(all.series.map(\.band), ["r", "g", "g", "r", "r"])
        XCTAssertEqual(all.series.map(\.colour), [.red, .green, .green, .red, .red])
        // The limit of the detections stays, and is not there twice. What could not be measured is left out
        XCTAssertEqual(all.series.map { $0.x.map { $0 - 2461000.5 } }, [[2, 4], [1.5], [1], [3, 9], [9]])
        XCTAssertEqual(all.series[0].y[0], 20.5)
        XCTAssertEqual(all.series[0].y[1], 25 - 2.5 * log10(50), accuracy: 1e-9)
        XCTAssertEqual(all.series[1].y[0], 20, accuracy: 1e-9)
        XCTAssertEqual(all.series[3].y, [18.5, 18])

        let first = try plot(two.url)
        XCTAssertTrue(first.isOfFirstRow)
        XCTAssertEqual(first.series.map(\.mark), [.detection, .current])

        let file = try FITSFile(url: one.url), cutouts = file.cutouts(file.hdus[1], row: 0)
        XCTAssertEqual(cutouts.map(\.name), ["cutoutScience", "cutoutTemplate"])
        XCTAssertEqual(cutouts.map(\.plane.pixels), [[1, 2, 3, 4, 5, 6], [6, 5, 4, 3, 2, 1]])

        let html = page(one.url)
        XCTAssertEqual(html.components(separatedBy: "<figure>").count, 3)
        for part in ["Light curve, table of 1 row ×", "class=\"marks limit b2\"", "class=\"marks current b2\"", "</i>g <small>1</small>", "</i>r <small>2</small>",
                     "◯ this alert<", "○ forced photometry <small>1</small>", "▽ limits <small>2</small>"] {
            XCTAssertTrue(html.contains(part), part)
        }
        XCTAssertFalse(html.contains("of the first row"))
        XCTAssertTrue(page(two.url).contains("the light curve and the cutouts are of the first row"))

        // The light curve, the image if there is a single point, and nothing for a table of many
        func aspect(_ url: URL) -> CGFloat? { Thumbnail(url: url, maximumSize: CGSize(width: 120, height: 120), scale: 1, options: RenderOptions()).map { $0.size.width / $0.size.height } }
        XCTAssertEqual(try XCTUnwrap(aspect(one.url)), 4 / 3, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(aspect(alone.url)), 3 / 2, accuracy: 0.01)
        XCTAssertNil(aspect(two.url))
        try checkDamaged(one.url, one.data)
    }

    func testNamesOfAlerts() throws {
        func columns(_ names: String...) -> [FITSColumn] {
            names.enumerated().map { FITSColumn(index: $0.offset + 1, name: $0.element, format: "1QD", unit: nil, typeCode: -82, repeatCount: 0) }
        }
        let rubin = columns("a.time", "s.timeProcessedMjdTai", "s.midpointMjdTai", "s.apFlux", "s.apFluxErr", "s.psfFlux", "s.psfFluxErr", "f.psfFluxErr")
        XCTAssertEqual(FITSColumn.lightCurve(in: rubin).map { [$0.x.name, $0.y.name] }, ["s.midpointMjdTai", "s.psfFlux"])
        let forced = columns("prvDiaSources.midpointMjdTai", "prvDiaSources.psfFlux", "prvDiaForcedSources.midpointMjdTai", "prvDiaForcedSources.psfFlux")
        XCTAssertEqual(forced[1].forced(in: forced)?.name, "prvDiaForcedSources.psfFlux")
        XCTAssertNil(forced[1].limits(in: forced))
        XCTAssertNil(FITSColumn.lightCurve(in: columns("a.jd", "b.flux", "a.fluxErr")))
    }

    func testLongTextsOfVariableLength() throws {
        let texts = ["short", "", String(repeating: "x", count: 5000), "y"]
        let url = try write {
            var names = [strdup("TEXT")], formats = [strdup("1PA")]
            ffcrtb($0, BINARY_TBL, 4, 1, &names, &formats, nil, "T", &$1)
            for pointer in names + formats { free(pointer) }
            for (i, text) in texts.enumerated() {
                var pointer: UnsafeMutablePointer<CChar>? = strdup(text)
                ffpcls($0, 1, Int64(i + 1), 1, 1, &pointer, &$1)
                free(pointer)
            }
            // Longer than CFITSIO can have, which it does not check
            ffpdes($0, 1, 4, 40_000, 0, &$1)
        }
        let file = try FITSFile(url: url), hdu = try XCTUnwrap(file.hdus.last)
        guard case .table(_, let columns) = hdu.content else { return XCTFail("Not a table") }
        XCTAssertEqual((0..<4).map { file.cellText(columns[0], of: hdu, row: $0) }, [texts[0], "-", texts[2], ""])
    }

    func testLongStrings() throws {
        let url = try write {
            self.image($0, [4, 4], (0..<16).map(Double.init), ["LONGKEY = 'It''s a &' / first", "CONTINUE  'don''t / stop &' / second", "CONTINUE  'end'", "AFTER   = 'R&'", "OTHER   = 1"], &$1)
        }
        let header = try FITSFile(url: url).hdus[0].header
        XCTAssertEqual(header.string("LONGKEY"), "It's a don't / stop end")
        XCTAssertEqual(header.cards.first { $0.key == "LONGKEY" }?.comment, "first second")
        XCTAssertFalse(header.cards.contains { $0.key == "CONTINUE" })
        XCTAssertEqual(header.string("AFTER"), "R&")
        XCTAssertEqual(header.recordCount, header.cards.count + 2)
    }

    func testBrokenFiles() throws {
        let garbage = directory.appendingPathComponent("garbage.fits")
        try Data("not a FITS file".utf8).write(to: garbage)
        XCTAssertTrue(page(garbage).contains("Cannot open the file"))
        XCTAssertNil(Thumbnail(url: garbage, maximumSize: CGSize(width: 64, height: 64), scale: 1, options: .init()))

        let whole = try write { self.image($0, [100, 100], (0..<10_000).map(Double.init), [], &$1) }
        let truncated = directory.appendingPathComponent("truncated.fits")
        try Data(contentsOf: whole).prefix(20_000).write(to: truncated)
        XCTAssertTrue(page(truncated).contains("NAXIS1"))
    }

    // MARK: Graph

    func testRangeKeepsLinesAndDropsSpikesAndNoise() {
        var y = (0..<4000).map { 1 + 0.01 * sin(Double($0) * 1.7) }
        for i in 0..<21 { y[2000 + i] += 20 * exp(-pow(Double(i - 10) / 3, 2)) }
        for i in 0..<200 { y[i] = i % 2 == 0 ? 500 : -500 }
        y[3000] = 1e4
        let graph = Graph(Plot(kind: "", series: [.init(x: (0..<4000).map(Double.init), y: y)], xLabel: "", yLabel: ""), size: CGSize(width: 800, height: 400))
        XCTAssertTrue(graph.isClipped)
        let top = graph.lines[0].joined().filter { $0.x > graph.frame.midX - 5 && $0.x < graph.frame.midX + 5 }.map(\.y).min()!
        XCTAssertGreaterThan(top, graph.frame.minY)
        XCTAssertLessThan(top, graph.frame.minY + graph.frame.height / 3)
    }

    func testGapsAndPadding() throws {
        // Undefined points stay to break the line, zeros at the ends do not
        var values = [0, 0, 0] + flux + [0, 0]
        values[50] = .nan
        values[52] = .nan
        let plot = try XCTUnwrap(self.plot(write { self.image($0, [105], values, [], &$1) }))
        XCTAssertEqual(plot.series[0].x.count, 100)
        XCTAssertEqual(plot.series[0].x.first, 4)
        XCTAssertEqual(plot.series[0].y.indices.filter { plot.series[0].y[$0].isNaN }, [47, 49])
        let graph = Graph(plot, size: CGSize(width: 800, height: 400))
        // The point in between is a dot
        XCTAssertEqual(graph.lines[0].map(\.count), [47, 2, 50])
        XCTAssertFalse(graph.svg().contains("nan"))
        XCTAssertTrue(GraphData(graph).json.contains("null"))

        // Light curves have no line to break
        let time = (0..<100).map(Double.init)
        let curve = try write("b.fits") { self.table($0, [("TIME", "D", "d", time), ("FLUX", "E", "", [.nan] + self.flux.dropFirst())], rows: 100, &$1) }
        XCTAssertEqual(try self.plot(curve, hdu: 1)?.series[0].x.count, 99)
    }

    func testGapsInReducedData() {
        var y = [Double](repeating: 1, count: 40)
        for i in 6..<23 { y[i] = .nan }
        y[2] = 5
        let kept = GraphData.reduced(y, step: 5)
        XCTAssertTrue(kept.contains(2))
        XCTAssertEqual(kept, kept.sorted())
        XCTAssertEqual(kept.filter { y[$0].isNaN }, [6])
        XCTAssertTrue(kept.contains { $0 > 22 })
        // Undefined points inside a pixel are not seen
        y = (0..<10_000).map { $0 % 3 == 0 ? .nan : 1 + Double($0 % 7) }
        let graph = Graph(Plot(kind: "", series: [.init(x: y.indices.map(Double.init), y: y)], xLabel: "", yLabel: ""), size: CGSize(width: 800, height: 400))
        XCTAssertLessThan(graph.lines[0].count, 717)
    }

    func testDataForZoom() throws {
        var y = [Double](repeating: 1, count: 100_000)
        y[54_321] = 100
        let plot = Plot(kind: "", series: [.init(x: y.indices.map(Double.init), y: y)], xLabel: "", yLabel: "</script>")
        let json = GraphData(Graph(plot, size: CGSize(width: 800, height: 400))).json
        XCTAssertFalse(json.contains("</script"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let series = try XCTUnwrap((object["series"] as? [[String: Any]])?.first)
        let x = try XCTUnwrap(series["x"] as? [Double]), kept = try XCTUnwrap(series["y"] as? [Double])
        XCTAssertLessThanOrEqual(x.count, GraphData.maxPoints)
        XCTAssertEqual(x.count, kept.count)
        XCTAssertEqual(kept[try XCTUnwrap(x.firstIndex(of: 54_321))], 100)
        XCTAssertEqual(GraphData.reduced([3, 1, 2], step: 1), [0, 1, 2])
    }

    func testTicks() {
        XCTAssertEqual(Graph.ticks(0, 1, count: 5).map(\.label), ["0.0", "0.2", "0.4", "0.6", "0.8", "1.0"])
        XCTAssertEqual(Graph.ticks(4990, 7010, count: 4).map(\.label), ["5000", "6000", "7000"])
    }
}
