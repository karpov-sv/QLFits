import Foundation

/// The most of a text that is read, in bytes, and of the other tables, in values, for the preview to be fast.
private let largestPart = 64 << 20, mostValues = 3_000_000

/// The tables of a file that is not a FITS one. Nil if it is to be opened as FITS.
///
/// - Parameter limit: How much of the file to read: bytes of a VOTable, or values of the others.
func readOtherFormat(_ url: URL, limit: Int? = nil) throws -> [NewTable]? {
    let type = url.pathExtension.lowercased(), name = url.deletingPathExtension().lastPathComponent
    let isAvro = type == "avro", isParquet = ["parquet", "parq", "pq"].contains(type)
    guard isAvro || isParquet || ["vot", "votable", "xml"].contains(type) else { return nil }
    let data = try Data(contentsOf: url, options: .alwaysMapped)
    if data.starts(with: Data("SIMPLE  =".utf8)) { return nil }

    var tables: [NewTable]
    if data.starts(with: Data("PAR1".utf8)) {
        tables = [try data.withUnsafeBytes { try Parquet.read($0.bindMemory(to: UInt8.self), name: name, limit: limit ?? mostValues) }]
    } else if data.starts(with: Data("Obj\u{1}".utf8)) {
        tables = [try data.withUnsafeBytes { try Avro.read($0.bindMemory(to: UInt8.self), name: name, limit: limit ?? mostValues) }]
    } else {
        if isAvro { throw FITSError("This is not an Avro file with its schema") }
        if isParquet { throw FITSError("This is not a Parquet file") }
        tables = try readVOTable(data, limit: limit ?? largestPart)
    }
    for i in tables.indices where tables[i].columns.count > NewTable.mostColumns {
        tables[i].hiddenColumns += tables[i].columns.count - NewTable.mostColumns
        tables[i].columns.removeSubrange(NewTable.mostColumns...)
    }
    return tables
}

private func readVOTable(_ whole: Data, limit: Int) throws -> [NewTable] {
    var data = whole.prefix(limit)
    let isCut = whole.count > limit
    // Of UTF-16, and then of UTF-8
    if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]), let text = String(data: data, encoding: .utf16) { data = Data(text.utf8) }
    if data.starts(with: [0xef, 0xbb, 0xbf]) { data = data.dropFirst(3) }
    guard data.prefix(4000).range(of: Data("VOTABLE".utf8)) != nil, data.first(where: { !isSpace($0) }) == UInt8(ascii: "<") else {
        throw FITSError("This is not a VOTable")
    }

    // Numbers are read up to what follows them, which is to be there at the end of the file too
    var bytes = [UInt8](data)
    bytes.append(0)
    return try bytes.withUnsafeBufferPointer { try VOTable.read(Bytes(rebasing: $0.dropLast()), isCut: isCut) }
}

/// What is told of a column apart from its values.
struct ColumnNote {
    let name: String
    var unit: String?
    var comment: String?

    /// Of the lines that astropy puts into its files, of which the long ones may go on in the next line.
    static func listed(_ lines: [String]) -> [ColumnNote] {
        var whole: [String] = []
        for line in lines {
            let text = line.trimmingCharacters(in: .whitespaces)
            if let last = whole.last, !last.hasSuffix("}") { whole[whole.count - 1] = last + " " + text } else if text.hasPrefix("- {") { whole.append(text) }
        }
        func value(_ key: String, _ line: String) -> String? {
            guard let expression = try? NSRegularExpression(pattern: "[{,]\\s*\(key):\\s*(?:'([^']*)'|\"([^\"]*)\"|([^,}]*))"),
                  let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
            return (1...3).lazy.compactMap { Range(match.range(at: $0), in: line) }.first.map { line[$0].trimmingCharacters(in: .whitespaces) }
        }
        return whole.compactMap { line in value("name", line).map { ColumnNote(name: $0, unit: value("unit", line), comment: value("description", line)) } }
    }
}

/// The results of what is done many times over, by all the processors.
func concurrently<T>(_ count: Int, _ body: (Int) throws -> T) throws -> [T] {
    var results = [Result<T, Error>?](repeating: nil, count: count)
    results.withUnsafeMutableBufferPointer { results in
        // Each is written by one thread only
        DispatchQueue.concurrentPerform(iterations: count) { i in results[i] = Result { try body(i) } }
    }
    return try results.map { try $0!.get() }
}
