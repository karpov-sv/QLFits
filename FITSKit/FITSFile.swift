import CFITSIO
import Foundation

public struct FITSError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }

    init(_ message: String) { self.message = message }

    init(status: Int32) {
        let text = cString(Int(FLEN_STATUS)) { ffgerr(status, $0) }
        self.message = "\(text) (CFITSIO status \(status))"
        ffcmsg()
    }
}

/// Runs a C function filling a character buffer, and returns what it wrote.
func cString(_ capacity: Int, _ body: (UnsafeMutablePointer<CChar>) -> Void) -> String {
    var buffer = [CChar](repeating: 0, count: capacity + 1)
    buffer.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
    // Headers should be ASCII, but not all are
    return String(validatingUTF8: buffer)
        ?? String(String.UnicodeScalarView(buffer.prefix { $0 != 0 }.map { Unicode.Scalar(UInt8(bitPattern: $0)) }))
}

public struct FITSColumn {
    public let index: Int
    public let name: String
    public let format: String
    public let unit: String?
    /// What is in it, if the file tells.
    var comment: String?
    let typeCode: Int32
    /// Number of elements in a cell; 0 for variable-length columns.
    public let repeatCount: Int

    var isVariableLength: Bool { typeCode < 0 }

    var isNumeric: Bool {
        [TBYTE, TSBYTE, TSHORT, TUSHORT, TINT, TUINT, TLONG, TULONG,
         TLONGLONG, TULONGLONG, TFLOAT, TDOUBLE].contains(abs(typeCode))
    }

    var normalizedName: String { normalizeName(name) }
}

public struct FITSHDU {
    public enum Content {
        /// Axis lengths, in FITS order (NAXIS1 first).
        case image(axes: [Int], bitpix: Int)
        case table(rows: Int, columns: [FITSColumn])
    }

    /// Zero based, as in astropy and ds9.
    public let index: Int
    public let header: FITSHeader
    public let content: Content

    public var name: String? { header.string("EXTNAME") ?? (index == 0 ? "PRIMARY" : nil) }

    public var hasData: Bool {
        switch content {
        case .image(let axes, _): return !axes.isEmpty && !axes.contains(0)
        case .table(let rows, let columns): return rows > 0 && !columns.isEmpty
        }
    }
}

/// A part of an image, reduced to a displayable size. The first row is the bottom one.
public struct FITSPlane {
    public let width: Int
    public let height: Int
    public let pixels: [Float]
    public let binning: Int
    public let planeIndex: Int
    public let planeCount: Int
    /// Whether a part of the image could not be read.
    public let isIncomplete: Bool
    /// The part that is of the sky, and not of the edges of the detector, if the header tells it.
    var section: Section?

    struct Section: Equatable {
        let x, y: Range<Int>

        /// From DATASEC, as `[31:4126,12:4107]`, in the pixels of an image averaged by `binning`: only those that are all inside.
        /// Nil if it makes no sense for the image, as when that was trimmed later, or if it is all of it.
        init?(_ header: FITSHeader, axes: [Int], binning: Int) {
            guard let text = header.string("DATASEC")?.filter({ !$0.isWhitespace }), text.hasPrefix("["), text.hasSuffix("]") else { return nil }
            let parts = text.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == axes.count || parts.count == 2, axes.count >= 2 else { return nil }
            let ranges = zip(parts, axes).prefix(2).compactMap { part, length -> Range<Int>? in
                let ends = part.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
                // They go backwards if the image is flipped
                guard ends.count == 2, let a = ends[0], let b = ends[1], min(a, b) >= 1, max(a, b) <= length else { return nil }
                // The last of the averaged pixels may be of fewer
                let low = (min(a, b) - 1 + binning - 1) / binning, high = max(a, b) == length ? (length + binning - 1) / binning : max(a, b) / binning
                return low < high ? low..<high : nil
            }
            guard ranges.count == 2, zip(ranges, axes).contains(where: { $0.count < ($1 + binning - 1) / binning }) else { return nil }
            (x, y) = (ranges[0], ranges[1])
        }
    }
}

/// Read-only access to a FITS file. Not thread safe: use an instance from one thread at a time.
public final class FITSFile {
    /// Not optional for CFITSIO, whatever its manual says: it crashes on undefined values without it.
    private var anyNull: Int32 = 0
    private var fptr: UnsafeMutablePointer<fitsfile>?
    public let url: URL
    /// Of a file of another format. The HDUs and their headers are then made up, the first one being empty.
    private let tables: [NewTable]?
    var isConverted: Bool { tables != nil }
    /// Of a file in the memory: CFITSIO keeps the pointers to where it is and to its size.
    private var memory: (address: UnsafeMutablePointer<UnsafeMutableRawPointer?>, size: UnsafeMutablePointer<Int>)?
    /// The HDUs read, which may be fewer than `hduCount`.
    public private(set) var hdus: [FITSHDU] = []
    public private(set) var hduCount = 0
    /// What stopped the reading of further HDUs, for a truncated or damaged file.
    public private(set) var problem: String?

    public init(url: URL, maxHDUs: Int = .max) throws {
        self.url = url
        var status: Int32 = 0
        tables = try readOtherFormat(url)
        if let tables = tables {
            fptr = try makeFITS(tables)
            for table in tables { table.columns.forEach { $0.removeValues() } }
            problem = tables.lazy.compactMap(\.problem).first
        } else {
            // Unlike ffopen, this takes the path literally, with no [filter] syntax in it
            ffdkopn(&fptr, url.path, READONLY, &status)
        }
        guard status == 0 else { throw FITSError(status: status) }

        var total: Int32 = 0
        ffthdu(fptr, &total, &status)
        if status != 0 {
            problem = FITSError(status: status).message
        }
        hduCount = Int(total)
        try readHDUs(maxHDUs)
    }

    /// A file that is in the memory already.
    init(data: Data, name: String, maxHDUs: Int = 10) throws {
        url = URL(fileURLWithPath: name)
        tables = nil
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: max(data.count, 1), alignment: 16)
        data.copyBytes(to: bytes)
        let address = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 1), size = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        address.initialize(to: bytes.baseAddress)
        size.initialize(to: data.count)
        memory = (address, size)
        var status: Int32 = 0, total: Int32 = 0
        ffomem(&fptr, "memory", READONLY, address, size, 0, nil, &status)
        guard status == 0 else { throw FITSError(status: status) }
        ffthdu(fptr, &total, &status)
        if status != 0 { problem = FITSError(status: status).message }
        hduCount = Int(total)
        try readHDUs(maxHDUs)
    }

    private func readHDUs(_ maxHDUs: Int) throws {
        while hdus.count < min(maxHDUs, max(hduCount, 1)) {
            do {
                hdus.append(try readHDU(hdus.count))
            } catch {
                guard !hdus.isEmpty else {
                    close()
                    throw error
                }
                problem = error.localizedDescription
                break
            }
        }
    }

    deinit {
        close()
        if let memory = memory {
            memory.address.pointee?.deallocate()
            memory.address.deallocate()
            memory.size.deallocate()
        }
    }

    private func close() {
        guard fptr != nil else { return }
        var status: Int32 = 0
        ffclos(fptr, &status)
        fptr = nil
        ffcmsg()
    }

    private func check(_ body: (inout Int32) -> Void) throws {
        var status: Int32 = 0
        body(&status)
        if status != 0 { throw FITSError(status: status) }
    }

    private func select(_ hdu: FITSHDU) throws {
        try check { ffmahd(fptr, Int32(hdu.index + 1), nil, &$0) }
    }

    private func readHDU(_ index: Int) throws -> FITSHDU {
        var type: Int32 = 0
        try check { ffmahd(fptr, Int32(index + 1), &type, &$0) }

        var count: Int32 = 0, more: Int32 = 0
        try check { ffghsp(fptr, &count, &more, &$0) }
        var cards: [FITSCard] = []
        cards.reserveCapacity(Int(count))
        for i in stride(from: Int32(1), through: count, by: 1) {
            var status: Int32 = 0
            let raw = cString(Int(FLEN_CARD)) { ffgrec(fptr, i, $0, &status) }
            if status == 0 { cards.append(FITSCard(raw)) } else { ffcmsg() }
        }
        let header = FITSHeader(cards: cards)

        if type == IMAGE_HDU {
            var bitpix: Int32 = 0, naxis: Int32 = 0
            try check { ffgidt(fptr, &bitpix, &$0) }
            try check { ffgidm(fptr, &naxis, &$0) }
            var axes = [Int64](repeating: 0, count: Int(naxis))
            if naxis > 0 {
                try check { ffgiszll(fptr, naxis, &axes, &$0) }
            }
            return FITSHDU(index: index, header: header,
                           content: .image(axes: axes.map(Int.init), bitpix: Int(bitpix)))
        }

        var rows: Int64 = 0, ncols: Int32 = 0
        try check { ffgnrwll(fptr, &rows, &$0) }
        try check { ffgncl(fptr, &ncols, &$0) }
        var columns: [FITSColumn] = []
        for i in stride(from: Int32(1), through: ncols, by: 1) {
            var code: Int32 = 0, repeats: Int64 = 0, width: Int64 = 0
            try check { ffeqtyll(fptr, i, &code, &repeats, &width, &$0) }
            // As they were, since headers can have neither long texts nor other letters
            let original = tables?[index - 1].columns[Int(i) - 1]
            columns.append(FITSColumn(
                index: Int(i),
                name: original?.name ?? header.string("TTYPE\(i)") ?? "col\(i)",
                format: original?.type ?? header.string("TFORM\(i)") ?? "",
                unit: original.map { $0.unit } ?? header.string("TUNIT\(i)"),
                comment: original?.comment,
                typeCode: code,
                repeatCount: code < 0 ? 0 : Int(repeats)))
        }
        return FITSHDU(index: index, header: header, content: .table(rows: Int(rows), columns: columns))
    }

    /// What it was made of, without the values, for a file of another format.
    func original(_ hdu: FITSHDU) -> NewTable? { hdu.index > 0 ? tables?[hdu.index - 1] : nil }

    // MARK: Data

    /// Consecutive pixels along the first axis, with undefined ones as NaN.
    func readPixels(_ hdu: FITSHDU, start: [Int], count: Int) throws -> [Double] {
        try select(hdu)
        var first = start.map(Int64.init)
        var null = Double.nan
        var values = [Double](repeating: .nan, count: count)
        try check { ffgpxvll(fptr, TDOUBLE, &first, Int64(count), &null, &values, &anyNull, &$0) }
        return values
    }

    /// Elements of a column, in consecutive cells, with undefined ones as NaN.
    func readColumn(_ column: FITSColumn, of hdu: FITSHDU, row: Int = 0, count: Int) throws -> [Double] {
        guard count > 0 else { return [] }
        try select(hdu)
        var values = [Double](repeating: .nan, count: count)
        try check {
            ffgcvd(fptr, Int32(column.index), Int64(row + 1), 1, Int64(count), .nan, &values, &anyNull, &$0)
        }
        return values
    }

    /// The same as smaller numbers, into an array that is there already.
    func readFloats(_ column: FITSColumn, of hdu: FITSHDU, row: Int, into values: inout [Float], count: Int) throws {
        guard count <= values.count else { throw FITSError("There is no room for the values") }
        try select(hdu)
        try check { ffgcve(fptr, Int32(column.index), Int64(row + 1), 1, Int64(count), .nan, &values, &anyNull, &$0) }
    }

    /// The first bytes of a cell.
    func readBytes(_ column: FITSColumn, of hdu: FITSHDU, row: Int, count: Int) throws -> [UInt8] {
        try select(hdu)
        var values = [UInt8](repeating: 0, count: count)
        try check { ffgcvb(fptr, Int32(column.index), Int64(row + 1), 1, Int64(count), 0, &values, &anyNull, &$0) }
        return values
    }

    /// The texts in the first cells of a column of these, or whole numbers as texts.
    func readTexts(_ column: FITSColumn, of hdu: FITSHDU, count: Int) throws -> [String] {
        guard column.typeCode == TSTRING else {
            return try readColumn(column, of: hdu, count: count).map { $0.isFinite ? String(format: "%.0f", $0) : "" }
        }
        try select(hdu)
        let width = column.repeatCount + 1, step = 1000
        guard width < 28_800 else { throw FITSError("The texts are too long") }
        var result: [String] = []
        var buffer = [CChar](repeating: 0, count: width * step), null: [CChar] = [0]
        while result.count < count {
            let some = min(step, count - result.count)
            try buffer.withUnsafeMutableBufferPointer { buffer in
                var pointers = (0..<some).map { Optional(buffer.baseAddress! + $0 * width) }
                try check { ffgcvs(fptr, Int32(column.index), Int64(result.count + 1), 1, Int64(some), &null, &pointers, &anyNull, &$0) }
                result += pointers.map { String(cString: $0!).trimmingCharacters(in: .whitespaces) }
            }
        }
        return result
    }

    /// Number of elements in a given cell, for variable-length columns too.
    func cellLength(_ column: FITSColumn, of hdu: FITSHDU, row: Int) throws -> Int {
        guard column.isVariableLength else { return column.repeatCount }
        try select(hdu)
        var length: Int64 = 0, offset: Int64 = 0
        try check { ffgdesll(fptr, Int32(column.index), Int64(row + 1), &length, &offset, &$0) }
        return Int(length)
    }

    /// The value of a scalar cell as text, or the number of elements in an array one.
    func cellText(_ column: FITSColumn, of hdu: FITSHDU, row: Int, separator: String = ", ") -> String {
        let isText = abs(column.typeCode) == TSTRING
        if !isText && column.repeatCount != 1 {
            let length = (try? cellLength(column, of: hdu, row: row)) ?? 0
            return "[\(length)]"
        }
        guard (try? select(hdu)) != nil else { return "" }
        var status: Int32 = 0
        // CFITSIO writes all of the text, however long it is, and has a place for this much itself
        let length = isText ? (try? cellLength(column, of: hdu, row: row)) ?? .max : 0
        guard length < 28_800 else { return "" }
        let capacity = max(Int(FLEN_VALUE), length) + 1
        let text = cString(capacity) { buffer in
            var pointer: UnsafeMutablePointer<CChar>? = buffer
            var null: [CChar] = [45, 0]  // "-"
            ffgcvs(fptr, Int32(column.index), Int64(row + 1), 1, 1, &null, &pointer, &anyNull, &status)
        }
        if status != 0 {
            ffcmsg()
            return ""
        }
        // Lists of texts are separated by line ends
        return text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\n", with: separator)
    }

    /// The image, or a plane of a cube, the middle one unless told otherwise, averaged down to at most `maxSize` pixels a side.
    ///
    /// Reads strip by strip, so the memory taken does not depend on the image size. Past
    /// `pixelBudget` only some of the rows go into the average, to bound the time as well.
    public func readPlane(_ hdu: FITSHDU, maxSize: Int, plane wanted: Int? = nil, pixelBudget: Int = 60_000_000) throws -> FITSPlane {
        guard case .image(let axes, _) = hdu.content, axes.count >= 2, hdu.hasData else {
            throw FITSError("Not an image")
        }
        let nx = axes[0], ny = axes[1]
        let planes = axes.dropFirst(2).reduce(1, *)
        let plane = min(max(wanted ?? planes / 2, 0), planes - 1)
        var start: [Int64] = [1, 1]
        var rest = plane
        for length in axes.dropFirst(2) {
            start.append(Int64(rest % length + 1))
            rest /= length
        }

        let bin = max(1, (max(nx, ny) + maxSize - 1) / maxSize)
        let width = (nx + bin - 1) / bin, height = (ny + bin - 1) / bin
        let rowsUsed = min(bin, max(1, pixelBudget / (nx * height)))
        let binsPerRead = rowsUsed == bin ? max(1, 500_000 / (nx * bin)) : 1

        try select(hdu)
        var pixels = [Float](repeating: .nan, count: width * height)
        var buffer = [Float](repeating: 0, count: nx * rowsUsed * binsPerRead)
        var null = Float.nan
        var isIncomplete = false

        for firstBin in stride(from: 0, to: height, by: binsPerRead) {
            let firstRow = firstBin * bin
            let rows = min(rowsUsed * binsPerRead, ny - firstRow)
            start[1] = Int64(firstRow + 1)
            do {
                try check { ffgpxvll(fptr, TFLOAT, &start, Int64(nx * rows), &null, &buffer, &anyNull, &$0) }
            } catch {
                // What a truncated file still has is worth showing
                guard firstBin > 0 else { throw error }
                isIncomplete = true
                break
            }

            buffer.withUnsafeBufferPointer { source in
                for out in firstBin..<min(firstBin + binsPerRead, height) {
                    let from = (out - firstBin) * bin
                    let to = min(from + rowsUsed, rows)
                    for x in 0..<width {
                        var sum: Float = 0, count: Float = 0
                        for row in from..<to {
                            for i in (row * nx + x * bin)..<(row * nx + min((x + 1) * bin, nx)) {
                                let value = source[i]
                                if value.isFinite { sum += value; count += 1 }
                            }
                        }
                        if count > 0 { pixels[out * width + x] = sum / count }
                    }
                }
            }
        }
        return FITSPlane(width: width, height: height, pixels: pixels, binning: bin,
                         planeIndex: plane, planeCount: planes, isIncomplete: isIncomplete,
                         section: FITSPlane.Section(hdu.header, axes: axes, binning: bin))
    }
}
