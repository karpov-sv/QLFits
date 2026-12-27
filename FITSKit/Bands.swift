import CFITSIO
import CoreGraphics
import Foundation

/// The photometric bands that the points of a light curve are in.
struct RowBands {
    /// By wavelength as far as it is known. There may be an empty one.
    let names: [String]
    /// The number of its name for each row.
    let places: [Int]
    /// With more of them they are something else, and there are no more colours.
    static let most = BandColour.allCases.count

    /// The usual letter for it: g of "zg", "g" and "G", i of "Ic".
    static func letter(_ band: String) -> Character? {
        let name = band.lowercased()
        // Of Cousins and of Gaia, and then of ZTF
        for (known, letter) in [("rc", "r"), ("ic", "i"), ("bp", "b"), ("rp", "r"), ("zg", "g"), ("zr", "r"), ("zi", "i"), ("1", "g"), ("2", "r"), ("3", "i")] as [(String, Character)] {
            if name == known { return letter }
        }
        return name.count == 1 || name.dropLast().last.map { !$0.isLetter && !$0.isNumber } == true ? name.last : nil
    }

    /// Nil if there are too many of them.
    init?(_ rows: [String]) {
        var known: [String: Int] = [:], found: [String] = [], places: [Int] = []
        for name in rows {
            if let place = known[name] {
                places.append(place)
                continue
            }
            guard found.count < Self.most else { return nil }
            known[name] = found.count
            places.append(found.count)
            found.append(name)
        }
        func place(_ band: String) -> Int { Self.letter(band).flatMap { Array("ubgvcroizy").firstIndex(of: $0) } ?? 99 }
        let names = found.sorted { (place($0), $0) < (place($1), $1) }
        let order = found.map { names.firstIndex(of: $0)! }
        (self.names, self.places) = (names, places.map { order[$0] })
    }
}

/// Of the points in a band. The page has them by their numbers, for its light and dark look.
enum BandColour: Int, CaseIterable {
    case blue, green, red, orange, purple, brown, teal, pink, indigo, olive, mint, grey

    /// The usual ones for the known bands, and the free ones for others.
    static func of(_ bands: [String]) -> [BandColour] {
        let usual: [Character: BandColour] = ["u": .purple, "b": .blue, "g": .green, "v": .green, "c": .teal, "r": .red, "o": .orange, "i": .orange, "z": .brown, "y": .grey]
        // Those that mean nothing go first for the others
        var free: [BandColour] = [.blue, .pink, .teal, .olive, .indigo, .mint, .brown, .grey, .purple, .orange, .red, .green], result = [BandColour?](repeating: nil, count: bands.count)
        for (i, band) in bands.enumerated() {
            guard let colour = RowBands.letter(band).flatMap({ usual[$0] }), let place = free.firstIndex(of: colour) else { continue }
            result[i] = free.remove(at: place)
        }
        return result.map { $0 ?? (free.isEmpty ? .grey : free.removeFirst()) }
    }

    private var values: (light: UInt32, dark: UInt32) {
        switch self {
        case .blue: return (0x1a5fb4, 0x74b3ff)
        case .green: return (0x1f8a3b, 0x5fd07a)
        case .red: return (0xc9252d, 0xff7b78)
        case .orange: return (0xd07300, 0xffae4d)
        case .purple: return (0x8a3ffc, 0xc49bff)
        case .brown: return (0x7b5230, 0xc9a07a)
        case .teal: return (0x00838f, 0x4fd0dc)
        case .pink: return (0xc2257f, 0xff8ac6)
        case .indigo: return (0x4a48b8, 0xa3a0ff)
        case .olive: return (0x857400, 0xd9c64a)
        case .mint: return (0x1d9c80, 0x6fe0c4)
        case .grey: return (0x555555, 0xbbbbbb)
        }
    }

    /// On white, as in thumbnails.
    var cgColor: CGColor {
        func part(_ shift: UInt32) -> CGFloat { CGFloat(values.light >> shift & 255) / 255 }
        return CGColor(red: part(16), green: part(8), blue: part(0), alpha: 1)
    }

    static func style(isDark: Bool) -> String {
        allCases.map { ".b\($0.rawValue) { --band-colour: #\(String(format: "%06x", isDark ? $0.values.dark : $0.values.light)); }" }.joined(separator: " ")
    }
}

extension FITSColumn {
    /// Whether the values may be names of the bands, one in each cell.
    private var mayBeBand: Bool { typeCode == TSTRING || isNumeric && repeatCount == 1 && ![TFLOAT, TDOUBLE].contains(typeCode) }

    /// That with the bands of the rows, by its name.
    static func bandColumn(in columns: [FITSColumn]) -> FITSColumn? {
        let own = columns.filter(\.mayBeBand)
        func find(_ isIt: (String) -> Bool) -> FITSColumn? { own.first { isIt($0.name.lowercased()) } }
        return find { ["filter", "band", "fid", "filt", "flt", "passband", "filtercode", "phot_filter"].contains($0) }
            ?? find { name in (name.contains("filter") || name.contains("passband") || name.hasSuffix("band")) && !["num", "n_", "count", "width", "flag"].contains { name.contains($0) } }
            // Of the forced photometry of ATLAS
            ?? own.first { $0.typeCode == TSTRING && $0.name == "F" }
    }

    var isMagnitude: Bool {
        let name = name.lowercased()
        return unit?.lowercased().hasPrefix("mag") == true || name.contains("mag") && !name.contains("image") && !name.contains("flux")
    }
}
