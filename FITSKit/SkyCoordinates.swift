import Foundation

/// Celestial coordinates of an image, as its header gives them: parameters only, for the page does the mathematics.
///
/// Covers the zenithal projections, which is what images of the sky use, with SIP and TPV distortions.
struct SkyCoordinates: Encodable {
    /// Of a polynomial: `c * x^i * y^j * r^k`.
    struct Term: Encodable {
        let i, j: Int
        var k = 0
        let c: Double
    }

    let projection: String
    /// Whether the coordinates are equatorial, to be written in hours.
    let equatorial: Bool
    /// Of the reference point: longitude and latitude, in degrees, and then its pixels.
    let center: [Double]
    let pixel: [Double]
    /// From pixels to degrees on the plane, first the row for the longitude.
    let matrix: [Double]
    /// SIP corrections, to add to the pixels.
    let a, b: [Term]
    /// TPV polynomials, to replace the positions on the plane; empty if there are none.
    let xi, eta: [Term]
    let radial: [Double]

    init?(_ header: FITSHeader) {
        let types = (1...2).map { (header.string("CTYPE\($0)") ?? "").uppercased() }
        func isLongitude(_ type: String) -> Bool { ["RA--", "GLON", "ELON"].contains(where: type.hasPrefix) }
        func isLatitude(_ type: String) -> Bool { ["DEC-", "GLAT", "ELAT"].contains(where: type.hasPrefix) }
        let first: Int, second: Int
        if isLongitude(types[0]), isLatitude(types[1]) {
            (first, second) = (1, 2)
        } else if isLatitude(types[0]), isLongitude(types[1]) {
            (first, second) = (2, 1)
        } else {
            return nil
        }

        let code = String(types[0].dropFirst(5).prefix(3))
        guard ["TAN", "TPV", "SIN", "ARC", "ZPN", "STG", "ZEA"].contains(code),
              let longitude = header.double("CRVAL\(first)"), let latitude = header.double("CRVAL\(second)"),
              let x = header.double("CRPIX1"), let y = header.double("CRPIX2"),
              // A rotated native system is rare, and better not shown than shown wrong
              (header.double("LONPOLE") ?? 180) == 180 || latitude == 90 && header.double("LONPOLE") == nil,
              code != "SIN" || (header.double("PV\(second)_1") ?? 0) == 0 && (header.double("PV\(second)_2") ?? 0) == 0
        else { return nil }
        projection = code == "TPV" ? "TAN" : code
        equatorial = types[first - 1].hasPrefix("RA")
        center = [longitude, latitude]
        pixel = [x, y]

        var rows: [[Double]]
        let cd = (1...2).map { i in (1...2).map { header.double("CD\(i)_\($0)") } }
        let given = (1...2).map { i in (1...2).map { header.double("PC\(i)_\($0)")
            // As it was before the standard, and is in Pan-STARRS
            ?? header.double("PC00\(i)00\($0)") } }
        let hasPC = given.joined().contains { $0 != nil }
        // There should not be both. If there are, CD is what was there before a new solution, and other software goes by PC too
        if !hasPC, cd.joined().contains(where: { $0 != nil }) {
            rows = cd.map { $0.map { $0 ?? 0 } }
        } else {
            guard let d1 = header.double("CDELT1") ?? (hasPC ? 1 : nil), let d2 = header.double("CDELT2") ?? (hasPC ? 1 : nil) else { return nil }
            var pc = (0...1).map { i in (0...1).map { given[i][$0] ?? (i == $0 ? 1 : 0) } }
            if let angle = header.double("CROTA\(second)"), angle != 0 {
                let c = cos(angle * .pi / 180), s = sin(angle * .pi / 180)
                pc = first == 1 ? [[c, -s * d2 / d1], [s * d1 / d2, c]] : [[c, s * d2 / d1], [-s * d1 / d2, c]]
            }
            rows = [pc[0].map { $0 * d1 }, pc[1].map { $0 * d2 }]
        }
        guard rows[0][0] * rows[1][1] - rows[0][1] * rows[1][0] != 0 else { return nil }
        matrix = rows[first - 1] + rows[second - 1]

        func terms(_ name: String) -> [Term] {
            guard code == "TAN" || types[0].hasSuffix("-SIP"), let order = header.double("\(name)_ORDER"), (2...9).contains(order) else { return [] }
            return (0...Int(order)).flatMap { i in
                (0...(Int(order) - i)).compactMap { j in header.double("\(name)_\(i)_\(j)").map { Term(i: i, j: j, c: $0) } }
            }
        }
        a = terms("A")
        b = terms("B")

        // Terms go by the degree, with a power of the radius after those of each odd one
        func polynomial(axis: Int) -> [Term] {
            var powers = [(0, 0, 0)]
            for degree in 1...7 {
                powers += (0...degree).map { (degree - $0, $0, 0) }
                if degree % 2 == 1 { powers.append((0, 0, degree)) }
            }
            return powers.enumerated().compactMap { n, power in
                guard let c = header.double("PV\(axis)_\(n)") ?? (n == 1 ? 1 : nil), c != 0 else { return nil }
                // Each axis has its own coordinate first
                return axis == first ? Term(i: power.0, j: power.1, k: power.2, c: c) : Term(i: power.1, j: power.0, k: power.2, c: c)
            }
        }
        xi = code == "TPV" ? polynomial(axis: first) : []
        eta = code == "TPV" ? polynomial(axis: second) : []
        radial = code == "ZPN" ? (0...9).map { header.double("PV\(second)_\($0)") ?? 0 } : []
        if code == "ZPN", !radial.contains(where: { $0 != 0 }) { return nil }
    }
}
