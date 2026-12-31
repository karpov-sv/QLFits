import CoreGraphics
import Foundation

func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

/// The HTML shown as the preview of a file.
public struct PreviewPage {
    private let options: RenderOptions
    /// Stores an image under a name, and returns the address for the page to refer to it.
    private let attach: (_ png: Data, _ name: String) -> String

    public init(options: RenderOptions, attach: @escaping (_ png: Data, _ name: String) -> String) {
        self.options = options
        self.attach = attach
    }

    public func html(for url: URL) -> String {
        let name = escapeHTML(url.lastPathComponent)
        let body: String
        do {
            let file = try FITSFile(url: url, maxHDUs: options.maxHDUs)
            body = render(file, name: name)
        } catch {
            body = "<h1>\(name)</h1><p class=\"problem\">Cannot open the file: \(escapeHTML(error.localizedDescription))</p>"
        }
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <title>\(name)</title><style>\(Self.style)</style></head><body>\(body)<script>\(Self.script)</script></body></html>
        """
    }

    private func render(_ file: FITSFile, name: String) -> String {
        var out = "<h1>\(name)</h1>" + facts(file)
        if let problem = file.problem {
            out += "<p class=\"problem\">The file is damaged or incomplete: \(escapeHTML(problem))</p>"
        }
        var images = 0, pixelBudget = options.interactivePixels, cellBudget = options.tableCells
        let hasPictures = file.hdus.contains(where: \.hasData)
        // What was made up is not shown
        for hdu in file.hdus where !file.isConverted || hdu.index > 0 { out += section(file, hdu, images: &images, pixelBudget: &pixelBudget, cellBudget: &cellBudget, limitHeader: hasPictures) }
        let made = file.isConverted ? 1 : 0
        if file.hduCount > file.hdus.count, file.problem == nil {
            out += "<p class=\"note\">Only the first \(file.hdus.count - made) of \(file.hduCount - made) \(file.isConverted ? "tables" : "HDUs") are shown.</p>"
        }
        return out
    }

    /// What one usually looks for first in the headers.
    private func facts(_ file: FITSFile) -> String {
        let wanted: [(String, [String])] = [
            ("Object", ["OBJECT"]), ("Date", ["DATE-OBS", "DATE_OBS"]), ("Telescope", ["TELESCOP"]),
            ("Instrument", ["INSTRUME"]), ("Exposure", ["EXPTIME", "EXPOSURE"]), ("Filter", ["FILTER", "FILTER1"]),
        ]
        let headers = file.hdus.prefix(2).map(\.header)
        let found = wanted.compactMap { title, keys -> String? in
            for header in headers {
                if let (key, value) = keys.lazy.compactMap({ key in header.string(key).map { (key, $0) } }).first {
                    let unit = title == "Exposure" ? " " + Self.timeUnit(header.cards.first { $0.key == key }?.comment ?? "") : ""
                    return "<span><b>\(title)</b> \(escapeHTML(value))\(unit)</span>"
                }
            }
            return nil
        }
        return found.isEmpty ? "" : "<p class=\"facts\">\(found.joined(separator: " "))</p>"
    }

    /// Of an exposure, by the comment of its record: in brackets, as the standard has it, or in words. Seconds if it does not tell.
    static func timeUnit(_ comment: String) -> String {
        let units = ["s": ["s", "sec", "second", "seconds"], "ms": ["ms", "millisecond", "milliseconds"], "min": ["min", "minute", "minutes"],
                     "h": ["h", "hr", "hour", "hours"], "d": ["d", "day", "days"]]
        let text = comment.lowercased()
        if let start = text.firstIndex(of: "["), let end = text[start...].firstIndex(of: "]") {
            let name = text[text.index(after: start)..<end].trimmingCharacters(in: .whitespaces)
            if let unit = units.first(where: { $0.value.contains(name) }) { return unit.key }
        }
        // Short ones may mean anything there
        let words = text.split { !$0.isLetter }.map(String.init).filter { $0.count > 2 && $0 != "min" }
        return words.lazy.compactMap { word in units.first { $0.value.contains(word) }?.key }.first ?? "s"
    }

    private func section(_ file: FITSFile, _ hdu: FITSHDU, images: inout Int, pixelBudget: inout Int, cellBudget: inout Int, limitHeader: Bool) -> String {
        var kind = "", content = "", notes: [String] = []

        switch hdu.content {
        case .image(let axes, let bitpix):
            let shape = axes.map(String.init).joined(separator: " × ")
            kind = hdu.hasData ? "Image \(shape), \(Self.typeName(bitpix))" : "No data"
            if let plot = file.plot(for: hdu) {
                kind = "\(plot.kind) \(shape), \(Self.typeName(bitpix))"
                (content, notes) = graph(plot)
            } else if hdu.hasData, axes.count >= 2 {
                images += 1
                if images > options.maxImages {
                    notes.append("Image not shown: only the first \(options.maxImages) are.")
                } else {
                    (content, notes) = image(file, hdu, pixelBudget: &pixelBudget)
                }
            }
        case .table(let rows, let columns):
            let original = file.original(hdu), isCut = original?.isCut == true, hidden = original?.hiddenColumns ?? 0
            let count = original?.totalRows.map(String.init) ?? (isCut ? "more than \(rows)" : "\(rows)")
            let size = count == "1" ? "1 row" : "\(count) rows"
            var isOfFirst = false
            kind = "Table \(size) × \(columns.count + hidden) columns"
            if let pixels = file.pixelCurve(hdu), let plot = FITSFile.cleaned(pixels.plot) {
                kind = "Target pixels \(pixels.file.width) × \(pixels.file.height), table of \(size) × \(columns.count + hidden) columns"
                (content, notes) = graph(plot)
                content += note(notes) + pixelImage(file, pixels, pixelBudget: &pixelBudget)
                notes = []
            } else if let plot = file.plot(for: hdu) {
                kind = "\(plot.kind), table of \(size) × \(columns.count + hidden) columns"
                (content, notes) = graph(plot)
                isOfFirst = plot.isOfFirstRow
            }
            let images = cutouts(file.cutouts(hdu, row: 0), of: hdu)
            content += images
            if rows > 1, isOfFirst || !images.isEmpty {
                notes.append((isOfFirst ? images.isEmpty ? "the light curve is" : "the light curve and the cutouts are" : "the cutouts are") + " of the first row")
            }
            if isCut { notes.append("only the first \(rows) rows are read, as the table is large") }
            content += notes.isEmpty ? "" : note(notes)
            notes = []
            content += table(file, hdu, rows: rows, columns: columns, hidden: hidden, cellBudget: &cellBudget)
        }

        if file.isConverted {
            return "<section><h2><b>\(escapeHTML(file.original(hdu)?.name ?? ""))</b> <span class=\"kind\">\(kind)</span></h2>\n\(content)</section>"
        }

        let isOpen = options.expandHeaders || content.isEmpty
        let title = hdu.name.map { " <b>\(escapeHTML($0))</b>" } ?? ""
        // A long header of an empty primary HDU should not hide the data that follow
        let limited = limitHeader && !hdu.hasData && !options.expandHeaders
        return """
        <section><h2><span class="number">HDU \(hdu.index)</span>\(title) <span class="kind">\(kind)</span></h2>
        \(content)\(notes.isEmpty ? "" : note(notes))
        <details\(isOpen ? " open" : "")><summary>Header, \(hdu.header.recordCount) records</summary><div\(limited ? " class=\"limited\"" : "")>\(header(hdu.header))</div></details>
        </section>
        """
    }

    private func note(_ notes: [String]) -> String {
        "<p class=\"note\">\(notes.map(escapeHTML).joined(separator: "; "))</p>"
    }

    private func graph(_ plot: Plot) -> (String, [String]) {
        let graph = Graph(plot, size: CGSize(width: 860, height: 380))
        let html = "<div class=\"graph\">\(graph.svg())<script type=\"application/json\">\(GraphData(graph, drag: options.drag, showsDates: options.dates).json)</script>\(legend(plot))</div>"
        return (html, plot.notes + (graph.isClipped ? ["outlying points are cut off"] : []))
    }

    /// The small images of an alert, side by side.
    private func cutouts(_ cutouts: [FITSFile.Cutout], of hdu: FITSHDU) -> String {
        let images = cutouts.enumerated().compactMap { i, cutout -> String? in
            let plane = cutout.plane
            guard let image = plane.cgImage(interval: options.interval, stretch: options.stretch, inverted: options.inverted, colours: options.colours),
                  let png = pngData(image) else { return nil }
            let source = attach(png, "hdu\(hdu.index)cutout\(i).png")
            return "<figure><img src=\"\(source)\" width=\"\(plane.width)\" height=\"\(plane.height)\"><figcaption>\(escapeHTML(cutout.name))</figcaption></figure>"
        }
        return images.isEmpty ? "" : "<div class=\"cutouts\">\(images.joined())</div>"
    }

    /// The bands of a light curve, with how many points there are in each, and what the marks of an alert mean.
    private func legend(_ plot: Plot) -> String {
        // Some of the bands of an alert may have no detections
        var bands: [(name: String, colour: BandColour, count: Int)] = []
        for series in plot.series {
            guard let band = series.band, let colour = series.colour else { continue }
            let count = series.mark == nil || series.mark == .detection ? series.x.count : 0
            if let i = bands.firstIndex(where: { $0.name == band }) { bands[i].count += count } else { bands.append((band, colour, count)) }
        }
        let order = RowBands(bands.map(\.name))?.names ?? []
        bands.sort { order.firstIndex(of: $0.name) ?? 0 < order.firstIndex(of: $1.name) ?? 0 }
        var names = bands.map { "<span><i class=\"b\($0.colour.rawValue)\"></i>\(escapeHTML(GraphData.bandName($0.name))) <small>\($0.count)</small></span>" }
        for (mark, sign, title) in [(Plot.Mark.current, "◯", "this alert"), (.forced, "○", "forced photometry"), (.limit, "▽", "limits")] {
            let count = plot.series.filter { $0.mark == mark }.reduce(0) { $0 + $1.x.count }
            if count > 0 { names.append("<span>\(sign) \(title)\(mark == .current ? "" : " <small>\(count)</small>")</span>") }
        }
        return names.isEmpty ? "" : "<p class=\"legend\">\(names.joined())</p>"
    }

    private func image(_ file: FITSFile, _ hdu: FITSHDU, pixelBudget: inout Int) -> (String, [String]) {
        do {
            let isInteractive = pixelBudget > 0
            var planeCount = 1
            if case .image(let axes, _) = hdu.content { planeCount = axes.dropFirst(2).reduce(1, *) }
            var size = isInteractive ? options.interactiveImageSize : options.imageSize
            if isInteractive, planeCount > 1 {
                // Smaller planes, for a good number of them to fit
                size = min(size, Int(Double(pixelBudget / min(planeCount, 16)).squareRoot()))
            }
            let plane = try file.readPlane(hdu, maxSize: max(size, 16))
            guard let image = plane.cgImage(interval: options.interval, stretch: options.stretch, inverted: options.inverted, colours: options.colours),
                  let png = pngData(image) else { return ("", ["Cannot draw the image"]) }
            let source = attach(png, "hdu\(hdu.index).png")
            var notes: [String] = []
            var horizontal: SpectralAxis?, axis: SpectralAxis.Parameters?
            var isInteger = false
            if case .image(let axes, let bitpix) = hdu.content {
                isInteger = bitpix > 0 && (hdu.header.double("BSCALE") ?? 1) == 1
                let spectral = SpectralAxis.ofImage(hdu, primary: file.hdus.first)
                axis = spectral.map { $0.axis.parameters(isVertical: !$0.isHorizontal) }
                if let (axis, isHorizontal) = spectral, isHorizontal {
                    horizontal = axis
                    if axis.label.isGuess { notes.append("no wavelength unit given, assumed from the values") }
                } else if let (axis, _) = spectral {
                    let ends = [1, Double(axes[1])].map { String(format: "%.6g", axis.value(pixel: $0)) }
                    notes.append("\(axis.label.text) along the vertical axis: \(ends[0]) to \(ends[1])")
                }
            }

            // Small images are enlarged, and tall ones kept within the window
            let w = Double(plane.width), h = Double(plane.height)
            let isSmall = max(w, h) < 400
            let shown = horizontal != nil ? "100%" : "\(Int(min(isSmall ? w * 450 / max(w, h) : w, 800 * w / h).rounded(.up)))px"
            var tag = "<div class=\"frame\(isSmall ? " small" : "")\" style=\"width:\(shown)\">"
                + "<img src=\"\(source)\" width=\"\(plane.width)\" height=\"\(plane.height)\"></div>"
            if let axis = horizontal, case .image(let axes, _) = hdu.content { tag += Graph.axisSVG(axis, columns: axes[0]) }
            if isInteractive, plane.width >= 8, plane.height >= 8,
               let (planes, titles) = Optional(planeCount > 1 ? selectPlanes(file, hdu, around: plane, size: max(size, 16), budget: pixelBudget) : ([plane], [""])),
               let data = ImageData(planes, titles: titles, current: planes.firstIndex { $0.planeIndex == plane.planeIndex } ?? 0, isInteger: isInteger, header: hdu.header, axis: axis, options: options) {
                tag += data.html
                pixelBudget -= plane.pixels.count * planes.count
            }
            tag = "<div class=\"image\">\(tag)</div>"
            // With the controls there is a slider instead
            if plane.planeCount > 1, !tag.contains("<script") { notes.append("plane \(plane.planeIndex + 1) of \(plane.planeCount)") }
            if plane.isIncomplete { notes.append("the file ends before the image does") }
            return (tag, notes)
        } catch {
            return ("", ["Cannot read the image: \(error.localizedDescription)"])
        }
    }

    /// The typical image of a target pixel file, with the pixels that are summed and the place of the star, and some of the others to go through.
    private func pixelImage(_ file: FITSFile, _ curve: PixelCurve, pixelBudget: inout Int) -> String {
        let (width, height) = (curve.file.width, curve.file.height), count = min(200, pixelBudget / (width * height) - 1)
        guard let (planes, titles) = try? file.pixelPlanes(curve, atMost: count),
              let image = planes[0].cgImage(interval: options.interval, stretch: options.stretch, inverted: options.inverted, colours: options.colours), let png = pngData(image) else { return "" }
        let source = attach(png, "hdu\(curve.file.table.index)pixels.png"), shown = Int((Double(width) * 450 / Double(max(width, height))).rounded(.up))
        let outline = PixelFile.outline(curve.aperture, width: width, height: height)
        let cross = curve.file.target.map { String(format: "<path class=\"star\" d=\"M%.3f %.3fh.4m-.2-.2v.4\"/>", $0.x - 0.2, Double(height) - $0.y) } ?? ""
        var html = "<div class=\"frame small\" style=\"width:\(shown)px\"><img src=\"\(source)\" width=\"\(width)\" height=\"\(height)\">"
            + "<svg class=\"aperture\" viewBox=\"0 0 \(width) \(height)\" preserveAspectRatio=\"none\"><path class=\"halo\" d=\"\(outline)\"/><path d=\"\(outline)\"/>\(cross)</svg></div>"
        if pixelBudget > 0, let data = ImageData(planes, titles: titles, isInteger: false, header: curve.file.header, axis: nil, options: options, aperture: true) {
            html += data.html
            pixelBudget -= width * height * planes.count
        }
        return "<div class=\"image\">\(html)</div>"
    }

    /// As many planes of a cube as fit, evenly spread and with the given one among them, and their titles.
    private func selectPlanes(_ file: FITSFile, _ hdu: FITSHDU, around middle: FITSPlane, size: Int, budget: Int) -> ([FITSPlane], [String]) {
        let total = middle.planeCount
        let count = max(1, min(total, budget / middle.pixels.count, 200))
        var indices = Set([middle.planeIndex])
        if count > 1 {
            var even = (0..<count).map { $0 * (total - 1) / (count - 1) }
            let nearest = even.indices.min { abs(even[$0] - middle.planeIndex) < abs(even[$1] - middle.planeIndex) }!
            even[nearest] = middle.planeIndex
            indices = Set(even)
        }
        var axis: SpectralAxis?
        if case .image(let axes, _) = hdu.content, axes.count > 2, axes[2] == total {
            axis = SpectralAxis(hdu.header, axis: 3).flatMap { $0.isExplicit ? $0 : nil }
        }

        var planes: [FITSPlane] = [], titles: [String] = []
        for index in indices.sorted() {
            guard let plane = index == middle.planeIndex ? middle
                    : try? file.readPlane(hdu, maxSize: size, plane: index, pixelBudget: 60_000_000 / count) else { continue }
            planes.append(plane)
            var title = "plane \(index + 1) of \(total)"
            if let axis = axis {
                let parts = axis.label.text.components(separatedBy: ", ")
                title += ", " + ([parts[0], String(format: "%.6g", axis.value(pixel: Double(index + 1)))] + parts.dropFirst()).joined(separator: " ")
            }
            titles.append(title)
        }
        return (planes, titles)
    }

    /// The first rows, with the columns of the table either down the page, with all that is known of them, or across it.
    /// Both are there, for the script to switch between them.
    private func table(_ file: FITSFile, _ hdu: FITSHDU, rows: Int, columns: [FITSColumn], hidden: Int, cellBudget: inout Int) -> String {
        let fewRows = min(rows, file.isConverted ? 20 : 5), shown = columns.prefix(200)
        // Rows take less place one under another
        let manyRows = min(rows, max(fewRows, min(100, cellBudget / max(shown.count, 1))))
        cellBudget -= manyRows * shown.count
        let cells = shown.map { column in
            (0..<manyRows).map { row -> String in
                let text = file.cellText(column, of: hdu, row: row)
                return escapeHTML(text.count > 40 ? text.prefix(40) + "…" : text)
            }
        }
        let hasComments = shown.contains { $0.comment?.isEmpty == false }

        var byColumn = "<table class=\"data\"><tr><th>Name<th>Format<th>Unit" + (hasComments ? "<th>Description" : "") + (0..<fewRows).map { "<th>\($0 + 1)" }.joined() + "</tr>"
        for (column, cells) in zip(shown, cells) {
            let comment = escapeHTML(column.comment ?? "")
            byColumn += "<tr><td class=\"key\">\(escapeHTML(column.name))<td>\(escapeHTML(column.format))<td>\(escapeHTML(column.unit ?? ""))"
                + (hasComments ? "<td class=\"comment\"><div title=\"\(comment)\">\(comment)</div>" : "") + cells.prefix(fewRows).map { "<td>" + $0 }.joined() + "</tr>"
        }
        byColumn += "</table>"

        // There is no header to look at instead
        var out = "<details\(file.isConverted ? " open" : "")><summary>Columns\(rows > 0 ? " and first rows" : "")</summary>"
        if rows > 0 {
            let kinds = shown.map { $0.isNumeric && $0.repeatCount == 1 ? " class=\"number\"" : "" }
            var byRow = "<table class=\"data\"><thead><tr><th>"
            for (column, kind) in zip(shown, kinds) {
                byRow += "<th\(kind) title=\"\(escapeHTML(column.comment ?? ""))\"><span class=\"key\">\(escapeHTML(column.name))</span><br>"
                    + [column.format, column.unit ?? ""].filter { !$0.isEmpty }.map(escapeHTML).joined(separator: "<br>")
            }
            byRow += "</tr></thead>"
            for row in 0..<manyRows { byRow += "<tr><th>\(row + 1)" + zip(cells, kinds).map { "<td\($1)>\($0[row])" }.joined() + "</tr>" }
            let isByRow = options.tables == .rows
            out += "<div class=\"tables\"><div class=\"scroll columns\"\(isByRow ? " hidden" : "")>\(byColumn)</div><div class=\"scroll rows\"\(isByRow ? "" : " hidden")>\(byRow)</table></div></div>"
        } else { out += "<div class=\"scroll\">\(byColumn)</div>" }
        let more = columns.count + hidden - shown.count
        if more > 0 { out += note(["\(more) more columns"]) }
        return out + "</details>"
    }

    private func header(_ header: FITSHeader) -> String {
        var out = "<table class=\"header\">"
        for card in header.cards {
            let key = escapeHTML(card.key)
            if let value = card.value {
                out += "<tr><td class=\"key\">\(key)<td class=\"value\">\(escapeHTML(value))<td class=\"comment\">\(escapeHTML(card.comment))</tr>"
            } else {
                out += "<tr><td class=\"key\">\(key)<td class=\"text\" colspan=\"2\">\(escapeHTML(card.comment))</tr>"
            }
        }
        return out + "</table>"
    }

    private static func typeName(_ bitpix: Int) -> String {
        bitpix < 0 ? "\(-bitpix)-bit float" : "\(bitpix)-bit integer"
    }

    private static let style = """
    :root { --bg: #fff; --fg: #1d1d1f; --dim: #6e6e73; --line: #d9d9de; --card: #f6f6f8; --key: #0a5bb5;
            --plot0: #1a5fb4; --plot1: #c4570f; --band: rgba(26,95,180,.18); }
    \(BandColour.style(isDark: false))
    @media (prefers-color-scheme: dark) {
      :root { --bg: #1e1e20; --fg: #f0f0f2; --dim: #a0a0a6; --line: #3c3c41; --card: #28282b; --key: #7ab8ff;
              --plot0: #74b3ff; --plot1: #ffab70; --band: rgba(116,179,255,.22); }
      \(BandColour.style(isDark: true)) }
    * { box-sizing: border-box; }
    body { margin: 0; padding: 14px; background: var(--bg); color: var(--fg); font: 13px/1.4 -apple-system, sans-serif; }
    h1 { font-size: 16px; margin: 0 0 4px; overflow-wrap: anywhere; }
    .facts { margin: 0 0 12px; } .facts span { margin-right: 14px; } .facts b { color: var(--dim); font-weight: normal; }
    section { border: 1px solid var(--line); border-radius: 8px; margin: 0 0 12px; overflow: hidden; }
    h2 { font-size: 13px; font-weight: normal; margin: 0; padding: 7px 10px; background: var(--card); border-bottom: 1px solid var(--line); }
    .number, .kind, .note { color: var(--dim); } .kind { margin-left: 6px; }
    .note { margin: 6px 10px; font-size: 12px; }
    .problem { color: #d1242f; }
    .frame { position: relative; margin: 0 auto; max-width: 100%; overflow: hidden; }
    .frame img { display: block; width: 100%; height: auto; } .frame.small img { image-rendering: pixelated; }
    .frame canvas, svg.over { position: absolute; left: 0; top: 0; width: 100%; height: 100%; }
    .image .bar + .bar { padding-bottom: 6px; } .image .bar + .frame, .image .frame { cursor: crosshair; -webkit-user-select: none; user-select: none; }
    svg.aperture { position: absolute; left: 0; top: 0; width: 100%; height: 100%; } .aperture path { fill: none; stroke: #7dff8a; stroke-width: 1.8; stroke-linecap: round; vector-effect: non-scaling-stroke; }
    .aperture .halo { stroke: #000; stroke-width: 4; opacity: .5; } .aperture .star { stroke: #ff5a5a; }
    svg.over line, svg.over path { stroke: #ffb000; stroke-width: .8; opacity: .75; fill: none; } svg.over .sky path { stroke: #2fd6e8; }
    svg.over text { fill: #ffd060; font-size: 11px; paint-order: stroke; stroke: rgba(0,0,0,.75); stroke-width: 2.5px; } svg.over .sky text { fill: #8ff0fa; }
    svg.over .compass path { stroke-width: 1.5; opacity: 1; stroke-linecap: round; } svg.over .compass path.halo { stroke: #000; stroke-width: 3; opacity: .4; }
    svg.over .lines path { stroke: #ff7366; stroke-width: 1; stroke-dasharray: 4 3; opacity: 1; } svg.over .lines path.dim { stroke: #aaa; }
    svg.over .lines path.halo { stroke: #000; stroke-width: 2.5; stroke-dasharray: none; opacity: .3; }
    svg.over .lines text { fill: #ff7366; font-size: 10px; } svg.over .lines text.dim { fill: #ccc; }
    svg.over .compass text { fill: #8ff0fa; font-size: 12px; text-anchor: middle; }
    svg.over rect { fill: rgba(255,255,255,.15); stroke: #ffb000; }
    svg.histogram { width: 240px; height: 36px; flex: none; background: var(--card); border: 1px solid var(--line); border-radius: 3px; cursor: ew-resize; -webkit-user-select: none; user-select: none; }
    .histogram g { fill: var(--dim); } .histogram line { stroke: var(--plot1); stroke-width: 2; } .histogram .range { fill: var(--band); }
    svg.axis { display: block; width: 100%; } .tick { stroke: var(--fg); }
    svg.plot { display: block; width: 100%; height: auto; margin-top: 6px; }
    svg text { fill: var(--fg); } .grid { stroke: var(--line); stroke-width: .7; } .frame { fill: none; stroke: var(--dim); }
    polyline { fill: none; stroke-width: 1; stroke-linejoin: round; stroke-linecap: round; } .line0 { stroke: var(--plot0); } .line1 { stroke: var(--plot1); }
    .dots { fill: none; stroke: var(--band-colour, var(--plot0)); stroke-width: 2.4; stroke-linecap: round; } .dots.flagged { stroke: var(--dim); opacity: .35; } .band { fill: var(--band); }
    .legend { margin: 2px 10px 6px 68px; font-size: 12px; } .legend span { margin-right: 14px; } .legend small { color: var(--dim); }
    .legend i { display: inline-block; width: 8px; height: 8px; border-radius: 4px; margin-right: 5px; background: var(--band-colour); }
    .dots.detection { stroke-width: 5; }
    .marks { fill: none; stroke: var(--band-colour, var(--plot0)); stroke-width: 1.1; } .marks.limit { opacity: .6; stroke-width: .8; }
    .cutouts { display: flex; flex-wrap: wrap; gap: 10px; margin: 8px 10px; } .cutouts figure { margin: 0; flex: 0 1 260px; }
    .cutouts img { display: block; width: 100%; height: auto; image-rendering: pixelated; } .cutouts figcaption { font-size: 12px; text-align: center; margin-top: 3px; }
    .nogrid .grid { display: none; }
    .cursor { stroke: var(--dim); stroke-dasharray: 3 3; display: none; } .dot { fill: var(--plot1); display: none; }
    .selection { fill: var(--band); stroke: var(--plot0); display: none; } .overlay { pointer-events: none; }
    line.marker { stroke: var(--plot1); stroke-width: .8; stroke-dasharray: 4 2; } text.marker { fill: var(--plot1); font-size: 10px; }
    line.marker.sky { stroke: var(--dim); } text.marker.sky { fill: var(--dim); }
    .graph svg { cursor: crosshair; -webkit-user-select: none; user-select: none; }
    .bar { display: flex; flex-wrap: wrap; gap: 4px; align-items: center; padding: 6px 10px 0; font-size: 11px; color: var(--dim); }
    .bar button { font: inherit; color: var(--fg); background: var(--card); border: 1px solid var(--line); border-radius: 5px; padding: 1px 7px; }
    .bar button.on { background: var(--plot0); border-color: var(--plot0); color: var(--bg); }
    .swatch { display: inline-block; width: 28px; height: 7px; margin-right: 4px; border-radius: 2px; } .bar button .swatch { margin-left: 0; }
    .bar[hidden] { display: none; } .bar input[type=range] { width: 260px; margin: 0; } .bar .amount { min-width: 8em; }
    .bar button[hidden] { display: none; } .bar span { margin-left: 6px; }
    .bar .readout { margin-left: auto; font: 11px ui-monospace, Menlo, monospace; white-space: pre; }
    details { border-top: 1px solid var(--line); } h2 + details { border-top: 0; }
    summary { padding: 6px 10px; cursor: default; color: var(--dim); }
    table { border-collapse: collapse; font: 11px/1.45 ui-monospace, Menlo, monospace; margin: 0 10px 10px; }
    td, th { padding: 0 12px 0 0; text-align: left; vertical-align: top; } th { color: var(--dim); font-weight: normal; }
    .limited { max-height: 300px; overflow-y: auto; }
    .scroll { overflow-x: auto; } table.data td { white-space: nowrap; } table.data .comment div { max-width: 260px; overflow: hidden; text-overflow: ellipsis; }
    .rows { max-height: 480px; overflow-y: auto; } .rows .number { color: inherit; text-align: right; } .rows th.number { color: var(--dim); }
    .rows table { margin-top: 0; } .rows thead th { position: sticky; top: 0; background: var(--bg); padding-bottom: 3px; white-space: nowrap; }
    .tables .bar { padding: 0 10px 6px; }
    .key { color: var(--key); white-space: nowrap; } .value { overflow-wrap: anywhere; min-width: 8em; }
    .comment { color: var(--dim); } .text { white-space: pre-wrap; }
    """
}
