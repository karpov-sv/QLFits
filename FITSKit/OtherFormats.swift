import Foundation

/// The most of a file that is read, for the preview to be fast.
private let largestPart = 64 << 20

/// The tables of a file that is not a FITS one, and whether only the start of it was read. Nil if it is to be opened as FITS.
///
/// - Parameter limit: How much of the file to read, in bytes.
func readOtherFormat(_ url: URL, limit: Int? = nil) throws -> (tables: [NewTable], isCut: Bool)? {
    guard ["vot", "votable", "xml"].contains(url.pathExtension.lowercased()) else { return nil }
    var data = try Data(contentsOf: url, options: .alwaysMapped)
    if data.starts(with: Data("SIMPLE  =".utf8)) { return nil }
    let limit = limit ?? largestPart, isCut = data.count > limit
    if isCut { data = data.prefix(limit) }
    // Of UTF-16, and then of UTF-8
    if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]), let text = String(data: data, encoding: .utf16) { data = Data(text.utf8) }
    if data.starts(with: [0xef, 0xbb, 0xbf]) { data = data.dropFirst(3) }
    guard data.prefix(4000).range(of: Data("VOTABLE".utf8)) != nil, data.first(where: { !isSpace($0) }) == UInt8(ascii: "<") else {
        throw FITSError("This is not a VOTable")
    }

    // Numbers are read up to what follows them, which is to be there at the end of the file too
    var bytes = [UInt8](data)
    bytes.append(0)
    return (try bytes.withUnsafeBufferPointer { try VOTable.read(Bytes(rebasing: $0.dropLast()), isCut: isCut) }, isCut)
}
