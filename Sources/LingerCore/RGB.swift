import Foundation

/// A screen colour, with the arithmetic needed to keep a theme readable.
public struct RGB: Hashable, Sendable {
    public let red, green, blue: Double

    public init(_ hex: UInt32) { self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    public init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }

    public var bytes: (UInt8, UInt8, UInt8) { (UInt8((red * 255).rounded()), UInt8((green * 255).rounded()), UInt8((blue * 255).rounded())) }
    public var hex: String { String(format: "#%02X%02X%02X", bytes.0, bytes.1, bytes.2) }

    private static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    private static func curved(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }

    public var luminance: Double { 0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue) }

    /// From 1 (the same) to 21 (black on white).
    public func contrast(with other: RGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public func mixed(with other: RGB, _ amount: Double) -> RGB {
        RGB(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount, blue: blue + (other.blue - blue) * amount)
    }

    // MARK: OKLab, where equal steps look equal

    var lab: (l: Double, a: Double, b: Double) {
        let r = Self.linear(red), g = Self.linear(green), b = Self.linear(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s, 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// How different two colours look. About 0.02 is just visible.
    public func distance(to other: RGB) -> Double {
        let x = lab, y = other.lab
        return sqrt(pow(x.l - y.l, 2) + pow(x.a - y.a, 2) + pow(x.b - y.b, 2))
    }

    /// A colour by lightness (0…1), strength and hue in degrees. Strength is reduced when the screen can't show it.
    public init(lightness l: Double, strength: Double, hue: Double) {
        var c = strength
        while true {
            let a = c * cos(hue * .pi / 180), b = c * sin(hue * .pi / 180)
            let x = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3), y = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3), z = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
            let rgb = [4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z, -1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z, -0.0041960863 * x - 0.7034186147 * y + 1.7076147010 * z]
            if c <= 0.001 || rgb.allSatisfy({ (-0.0005...1.0005).contains($0) }) {
                let v = rgb.map { Self.curved(min(1, max(0, $0))) }
                self.init(red: v[0], green: v[1], blue: v[2])
                return
            }
            c -= 0.002
        }
    }

    /// The colour of a hue that stands out from `background` by exactly this contrast, whatever the hue.
    public static func readable(hue: Double, strength: Double, contrast: Double, on background: RGB) -> RGB {
        var low = background.luminance < 0.2 ? background.lab.l : 0, high = background.luminance < 0.2 ? 1 : background.lab.l
        for _ in 0..<40 {
            let middle = (low + high) / 2, enough = RGB(lightness: middle, strength: strength, hue: hue).contrast(with: background) >= contrast
            if background.luminance < 0.2 { if enough { high = middle } else { low = middle } } else { if enough { low = middle } else { high = middle } }
        }
        return RGB(lightness: background.luminance < 0.2 ? high : low, strength: strength, hue: hue)
    }
}
