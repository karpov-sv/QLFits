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
        var images = 0
        let hasPictures = file.hdus.contains(where: \.hasData)
        for hdu in file.hdus { out += section(file, hdu, images: &images, limitHeader: hasPictures) }
        if file.hduCount > file.hdus.count, file.problem == nil {
            out += "<p class=\"note\">Only the first \(file.hdus.count) of \(file.hduCount) HDUs are shown.</p>"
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
                if let value = keys.lazy.compactMap(header.string).first {
                    return "<span><b>\(title)</b> \(escapeHTML(value))\(title == "Exposure" ? " s" : "")</span>"
                }
            }
            return nil
        }
        return found.isEmpty ? "" : "<p class=\"facts\">\(found.joined(separator: " "))</p>"
    }

    private func section(_ file: FITSFile, _ hdu: FITSHDU, images: inout Int, limitHeader: Bool) -> String {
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
                    (content, notes) = image(file, hdu)
                }
            }
        case .table(let rows, let columns):
            kind = "Table \(rows) rows × \(columns.count) columns"
            if let plot = file.plot(for: hdu) {
                kind = "\(plot.kind), table of \(rows) rows × \(columns.count) columns"
                (content, notes) = graph(plot)
            }
            content += notes.isEmpty ? "" : note(notes)
            notes = []
            content += table(file, hdu, rows: rows, columns: columns)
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
        let html = "<div class=\"graph\">\(graph.svg())<script type=\"application/json\">\(GraphData(graph).json)</script></div>"
        return (html, plot.notes + (graph.isClipped ? ["outlying points are cut off"] : []))
    }

    private func image(_ file: FITSFile, _ hdu: FITSHDU) -> (String, [String]) {
        do {
            let plane = try file.readPlane(hdu, maxSize: options.imageSize)
            guard let image = plane.cgImage(interval: options.interval, stretch: options.stretch, inverted: options.inverted),
                  let png = pngData(image) else { return ("", ["Cannot draw the image"]) }
            let source = attach(png, "hdu\(hdu.index).png")
            let small = max(plane.width, plane.height) < 400
            var tag = "<img src=\"\(source)\"\(small ? " class=\"small\"" : "") width=\"\(plane.width)\" height=\"\(plane.height)\">"
            var notes: [String] = []
            if case .image(let axes, _) = hdu.content {
                if let axis = SpectralAxis(hdu.header, axis: 1), axis.isExplicit, axes[0] >= 100 {
                    tag = "<div class=\"spectral\">\(tag)\(Graph.axisSVG(axis, columns: axes[0]))</div>"
                    if axis.label.isGuess { notes.append("no wavelength unit given, assumed from the values") }
                } else if let axis = SpectralAxis(hdu.header, axis: 2), axis.isExplicit, axes[1] >= 100 {
                    let ends = [1, Double(axes[1])].map { String(format: "%.6g", axis.value(pixel: $0)) }
                    notes.append("\(axis.label.text) along the vertical axis: \(ends[0]) to \(ends[1])")
                }
            }
            if plane.planeCount > 1 { notes.append("plane \(plane.planeIndex + 1) of \(plane.planeCount)") }
            if plane.isIncomplete { notes.append("the file ends before the image does") }
            return (tag, notes)
        } catch {
            return ("", ["Cannot read the image: \(error.localizedDescription)"])
        }
    }

    private func table(_ file: FITSFile, _ hdu: FITSHDU, rows: Int, columns: [FITSColumn]) -> String {
        let shownRows = min(rows, 5), shownColumns = columns.prefix(200)
        var out = "<details><summary>Columns\(shownRows > 0 ? " and first rows" : "")</summary><div class=\"scroll\"><table class=\"data\">"
        out += "<tr><th>Name<th>Format<th>Unit" + (0..<shownRows).map { "<th>\($0 + 1)" }.joined() + "</tr>"
        for column in shownColumns {
            let cells = (0..<shownRows).map { row -> String in
                let text = file.cellText(column, of: hdu, row: row)
                return "<td>\(escapeHTML(text.count > 40 ? text.prefix(40) + "…" : text))"
            }
            out += "<tr><td class=\"key\">\(escapeHTML(column.name))<td>\(escapeHTML(column.format))"
                + "<td>\(escapeHTML(column.unit ?? ""))\(cells.joined())</tr>"
        }
        out += "</table></div>"
        if columns.count > shownColumns.count { out += note(["\(columns.count - shownColumns.count) more columns"]) }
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
    @media (prefers-color-scheme: dark) {
      :root { --bg: #1e1e20; --fg: #f0f0f2; --dim: #a0a0a6; --line: #3c3c41; --card: #28282b; --key: #7ab8ff;
              --plot0: #74b3ff; --plot1: #ffab70; --band: rgba(116,179,255,.22); } }
    * { box-sizing: border-box; }
    body { margin: 0; padding: 14px; background: var(--bg); color: var(--fg); font: 13px/1.4 -apple-system, sans-serif; }
    h1 { font-size: 16px; margin: 0 0 4px; overflow-wrap: anywhere; }
    .facts { margin: 0 0 12px; } .facts span { margin-right: 14px; } .facts b { color: var(--dim); font-weight: normal; }
    section { border: 1px solid var(--line); border-radius: 8px; margin: 0 0 12px; overflow: hidden; }
    h2 { font-size: 13px; font-weight: normal; margin: 0; padding: 7px 10px; background: var(--card); border-bottom: 1px solid var(--line); }
    .number, .kind, .note { color: var(--dim); } .kind { margin-left: 6px; }
    .note { margin: 6px 10px; font-size: 12px; }
    .problem { color: #d1242f; }
    img { display: block; margin: 0 auto; max-width: 100%; height: auto; }
    img.small { width: auto; min-width: min(50%, 400px); max-height: 500px; image-rendering: pixelated; }
    .spectral img { width: 100%; max-height: none; min-width: 0; } svg.axis { display: block; width: 100%; } .tick { stroke: var(--fg); }
    svg.plot { display: block; width: 100%; height: auto; margin-top: 6px; }
    svg text { fill: var(--fg); } .grid { stroke: var(--line); stroke-width: .7; } .frame { fill: none; stroke: var(--dim); }
    polyline { fill: none; stroke-width: 1; stroke-linejoin: round; } .line0 { stroke: var(--plot0); } .line1 { stroke: var(--plot1); }
    .dots { fill: none; stroke: var(--plot0); stroke-width: 2.4; stroke-linecap: round; } .dots.flagged { stroke: var(--dim); opacity: .35; } .band { fill: var(--band); }
    .nogrid .grid { display: none; }
    .cursor { stroke: var(--dim); stroke-dasharray: 3 3; display: none; } .dot { fill: var(--plot1); display: none; }
    .selection { fill: var(--band); stroke: var(--plot0); display: none; } .overlay { pointer-events: none; }
    line.marker { stroke: var(--plot1); stroke-width: .8; stroke-dasharray: 4 2; } text.marker { fill: var(--plot1); font-size: 10px; }
    line.marker.sky { stroke: var(--dim); } text.marker.sky { fill: var(--dim); }
    .graph svg { cursor: crosshair; -webkit-user-select: none; user-select: none; }
    .bar { display: flex; flex-wrap: wrap; gap: 4px; align-items: center; padding: 6px 10px 0; font-size: 11px; color: var(--dim); }
    .bar button { font: inherit; color: var(--fg); background: var(--card); border: 1px solid var(--line); border-radius: 5px; padding: 1px 7px; }
    .bar button.on { background: var(--plot0); border-color: var(--plot0); color: var(--bg); }
    .bar button[hidden] { display: none; } .bar span { margin-left: 6px; }
    .bar .readout { margin-left: auto; font: 11px ui-monospace, Menlo, monospace; white-space: pre; }
    details { border-top: 1px solid var(--line); } h2 + details { border-top: 0; }
    summary { padding: 6px 10px; cursor: default; color: var(--dim); }
    table { border-collapse: collapse; font: 11px/1.45 ui-monospace, Menlo, monospace; margin: 0 10px 10px; }
    td, th { padding: 0 12px 0 0; text-align: left; vertical-align: top; } th { color: var(--dim); font-weight: normal; }
    .limited { max-height: 300px; overflow-y: auto; }
    .scroll { overflow-x: auto; } table.data td { white-space: nowrap; }
    .key { color: var(--key); white-space: nowrap; } .value { overflow-wrap: anywhere; min-width: 8em; }
    .comment { color: var(--dim); } .text { white-space: pre-wrap; }
    """
}
