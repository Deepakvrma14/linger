import Foundation

/// The colours of the whole window: sidebar, top line and terminals.
public struct Theme: Identifiable, Sendable, CustomStringConvertible {
    public var description: String { name }
    public let id, name: String
    public let isDark: Bool
    public let terminal, sidebar, raised, hairline: RGB
    public let text, muted: RGB
    /// Only ever means "someone is waiting for you".
    public let attention, attentionFill, onAttention: RGB
    public let working, done, error: RGB
    public let selection, cursor: RGB
    /// The sixteen colours programs ask for by number.
    public let ansi: [RGB]

    public static func named(_ id: String) -> Theme { all.first { $0.id == id } ?? all[0] }

    public static let all: [Theme] = [
        Theme("dusk", "Dusk", terminal: 0x20242C, sidebar: 0x191C23, raised: 0x2A2F39, text: 0xD9DCE3, strength: 0.095, selection: 0x3A4A63, cursor: 0xC9D6EC),
        Theme("moss", "Moss", terminal: 0x1F2723, sidebar: 0x18201C, raised: 0x29322D, text: 0xD6DDD6, strength: 0.085, selection: 0x35503F, cursor: 0xC8DDCB),
        Theme("ink", "Ink", terminal: 0x1B1B1D, sidebar: 0x151517, raised: 0x262629, text: 0xCFCFD2, strength: 0.08, selection: 0x3D4250, cursor: 0xD5D5DC),
        Theme("day", "Day", terminal: 0xF6F7F9, sidebar: 0xE9ECF1, raised: 0xFFFFFF, text: 0x2B303A, strength: 0.125, selection: 0xC5D8F2, cursor: 0x3C5A86),
        Theme("sand", "Sand", terminal: 0xF1EFE9, sidebar: 0xE5E2DA, raised: 0xFAF9F5, text: 0x33322E, strength: 0.11, selection: 0xCFD9E0, cursor: 0x4B5F74),
    ]

    private init(_ id: String, _ name: String, terminal: UInt32, sidebar: UInt32, raised: UInt32, text: UInt32, strength: Double, selection: UInt32, cursor: UInt32) {
        self.id = id; self.name = name
        self.terminal = RGB(terminal); self.sidebar = RGB(sidebar); self.raised = RGB(raised); self.text = RGB(text)
        self.selection = RGB(selection); self.cursor = RGB(cursor)
        let back = RGB(terminal), front = RGB(text), dark = back.luminance < 0.2
        isDark = dark
        // Of the three backgrounds, the one that is hardest to read on.
        let hardest = [RGB(terminal), RGB(sidebar), RGB(raised)].min { front.contrast(with: $0) < front.contrast(with: $1) }!
        let grey = front.lab, greyHue = atan2(grey.b, grey.a) * 180 / .pi, greyStrength = min(0.02, hypot(grey.a, grey.b) + 0.004)
        func tone(_ contrast: Double, on ground: RGB) -> RGB { .readable(hue: greyHue, strength: greyStrength, contrast: contrast, on: ground) }
        func tint(_ hue: Double, _ contrast: Double, _ strength: Double, on ground: RGB) -> RGB { .readable(hue: hue, strength: strength, contrast: contrast, on: ground) }

        muted = tone(4.7, on: hardest)
        hairline = back.mixed(with: front, dark ? 0.10 : 0.12)
        attention = dark ? tint(78, 8, 0.145, on: back) : tint(66, 4.2, 0.13, on: hardest)
        attentionFill = dark ? RGB(lightness: 0.80, strength: 0.14, hue: 78) : RGB(lightness: 0.86, strength: 0.135, hue: 83)
        onAttention = RGB(0x231A06)
        working = tint(250, dark ? 6.5 : 4.4, 0.10, on: hardest)
        done = tint(160, dark ? 6.5 : 4.4, 0.09, on: hardest)
        error = tint(28, dark ? 5.4 : 4.6, 0.14, on: hardest)

        let hues: [Double] = [25, 150, 98, 255, 320, 205], normal = dark ? 6.4 : 5.6, bright = dark ? 9.0 : 4.9
        let soft = hues.map { tint($0, normal, $0 == 98 ? strength * 0.9 : strength, on: back) }
        let strong = hues.map { tint($0, bright, strength * (dark ? 0.85 : 1.25), on: back) }
        ansi = [dark ? back.mixed(with: RGB(0), 0.4) : front] + soft + [tone(dark ? 8.6 : 6.4, on: back)]
            + [tone(3.5, on: back)] + strong + [tone(dark ? 12.4 : 9.5, on: back)]
    }
}
