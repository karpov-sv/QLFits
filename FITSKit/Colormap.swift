/// Colours for the values between the cuts, given by a few stops to interpolate between. Most are those of matplotlib.
/// The script of the page has them from here.
public enum Colormap: String, CaseIterable {
    case grey = "Grey", heat = "Heat", viridis = "Viridis", inferno = "Inferno", magma = "Magma", plasma = "Plasma"
    case cividis = "Cividis", cool = "Cool", blues = "Blues", coolwarm = "Coolwarm"

    /// Red, green and blue in hexadecimal, from the lowest values to the highest.
    var stops: String {
        switch self {
        case .grey: return "000000 ffffff"
        case .heat: return "000000 ff0000 ffff00 ffffff"
        case .viridis: return "440154 472d7b 3b528b 2c728e 21918c 28ae80 5ec962 addc30 fde725"
        case .inferno: return "000004 210c4a 57106e 8a226a bc3754 e45a31 f98e09 f9cb35 fcffa4"
        case .magma: return "000004 100b2d 2c115f 51127c 721f81 932b80 b73779 d8456c f1605d fc8961 feb078 fed799 fcfdbf"
        case .plasma: return "0d0887 4c02a1 7e03a8 aa2395 cc4778 e66c5c f89540 fdc527 f0f921"
        case .cividis: return "00224e 002e6a 1a386f 32436d 434e6c 535a6d 61656f 6f7073 7d7c78 8c8878 9b9476 aba072 bcae6c cdbb63 dec958 f0d846 fee838"
        case .cool: return "00ffff ff00ff"
        case .blues: return "f7fbff deebf7 c6dbef 9dcae1 6aaed6 4191c6 2070b4 08509b 08306b"
        case .coolwarm: return "3b4cc0 4e68d8 6282ea 779af7 8db0fe a3c2fe b9d0f9 ccd9ed dddcdc ecd3c5 f5c4ac f7b093 f4987a eb7d62 dd5f4b ca3b37 b40426"
        }
    }

    /// The colour for each of 256 levels, with red in the lowest byte and the highest one full.
    var palette: [UInt32] {
        let stops = self.stops.split(separator: " ").map { UInt32($0, radix: 16)! }
        return (0..<256).map { i in
            let position = Double(i) / 255 * Double(stops.count - 1), k = min(Int(position), stops.count - 2), t = position - Double(k)
            return [16, 8, 0].enumerated().reduce(0xff00_0000) { color, channel in
                let a = Double(stops[k] >> UInt32(channel.element) & 255), b = Double(stops[k + 1] >> UInt32(channel.element) & 255)
                return color | UInt32((a + (b - a) * t).rounded()) << UInt32(8 * channel.offset)
            }
        }
    }

    /// All of them, for the script.
    static var script: String { "{" + allCases.map { "\($0.rawValue): '\($0.stops)'" }.joined(separator: ", ") + "}" }
}
