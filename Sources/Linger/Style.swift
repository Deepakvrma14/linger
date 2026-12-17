import AppKit
import LingerCore
import SwiftTerm
import SwiftUI

extension RGB {
    var ns: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var color: SwiftUI.Color { SwiftUI.Color(.sRGB, red: red, green: green, blue: blue) }
    var engine: SwiftTerm.Color { let b = bytes; return SwiftTerm.Color(red8: UInt16(b.0), green8: UInt16(b.1), blue8: UInt16(b.2)) }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme.all[0] }
extension EnvironmentValues { var theme: Theme { get { self[ThemeKey.self] } set { self[ThemeKey.self] = newValue } } }

/// The sizes everything lines up to.
enum Size {
    static let topLine = 40.0
    static let row = 46.0
    static let terminalInset = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 4)
}

/// What a terminal is doing, as a small sign. Shape and colour both differ, so either is enough.
struct Mark: View {
    enum Kind { case resting, ready, running, working, waiting, done, failed, away, ended }
    let kind: Kind
    @Environment(\.theme) private var theme

    init(_ kind: Kind) { self.kind = kind }
    init(_ record: TerminalRecord, isAway: Bool = false) { kind = isAway ? .away : Self.kind(of: record.activity) }

    private static func kind(of activity: Activity) -> Kind {
        switch activity {
        case .atPrompt: .resting
        case .chatReady: .ready
        case .running: .running
        case .working: .working
        case .needsYou: .waiting
        case .done: .done
        case .failed: .failed
        case .ended: .ended
        }
    }

    var body: some View {
        Canvas { context, size in draw(in: &context, CGPoint(x: size.width / 2, y: size.height / 2)) }
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, _ middle: CGPoint) {
        func circle(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: middle.x - r, y: middle.y - r, width: 2 * r, height: 2 * r)) }
        func line(_ points: [(CGFloat, CGFloat)], closed: Bool = false) -> Path {
            var p = Path(); p.addLines(points.map { CGPoint(x: middle.x + $0.0, y: middle.y + $0.1) }); if closed { p.closeSubpath() }; return p
        }
        func round(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        let muted = theme.muted.color, busy = theme.working.color
        switch kind {
        case .resting: context.fill(circle(1.75), with: .color(muted.opacity(0.7)))
        case .ready: context.stroke(circle(3.75), with: .color(muted), lineWidth: 1.5)
        case .running: context.fill(line([(-2.75, -4), (4, 0), (-2.75, 4)], closed: true), with: .color(busy))
        case .working:
            context.stroke(circle(3.75), with: .color(busy), lineWidth: 1.5)
            var half = Path(); half.addArc(center: middle, radius: 3.75, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
            context.fill(half, with: .color(busy))
        case .waiting: context.fill(circle(5), with: .color(theme.attention.color))
        case .done: context.stroke(line([(-4, 0.25), (-1.25, 3), (4, -3)]), with: .color(theme.done.color), style: round(1.9))
        case .failed:
            context.stroke(line([(-3, -3), (3, 3)]), with: .color(theme.error.color), style: round(1.6))
            context.stroke(line([(-3, 3), (3, -3)]), with: .color(theme.error.color), style: round(1.6))
        case .away: context.stroke(circle(3.75), with: .color(muted), style: StrokeStyle(lineWidth: 1.5, dash: [2.2, 2.2]))
        case .ended: context.stroke(line([(-3, 0), (3, 0)]), with: .color(muted.opacity(0.7)), style: round(1.5))
        }
    }
}

/// A small icon button that only shows its shape until the pointer is on it.
/// What an empty field says. The system's own prompt looks just like real text here.
struct Prompt: View {
    let words: String
    init(_ words: String) { self.words = words }
    @Environment(\.theme) private var theme
    var body: some View { Text(words).foregroundStyle(theme.muted.color).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
}

struct QuietButton: ButtonStyle {
    var isOn = false
    @Environment(\.theme) private var theme
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(isOn || isHovered ? theme.text.color : theme.muted.color)
            .frame(minWidth: 26, minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(theme.text.color.opacity(configuration.isPressed ? 0.14 : isHovered ? 0.08 : isOn ? 0.1 : 0)))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

/// A button with words. The strong one is for the thing most people will want.
struct WordButton: ButtonStyle {
    enum Weight { case strong, plain, attention }
    var weight = Weight.plain
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    private var fill: SwiftUI.Color {
        switch weight {
        case .strong: theme.working.color.opacity(theme.isDark ? 0.85 : 1)
        case .attention: theme.attentionFill.color
        case .plain: theme.text.color.opacity(0.1)
        }
    }
    private var ink: SwiftUI.Color {
        switch weight {
        case .strong: theme.isDark ? theme.sidebar.color : .white
        case .attention: theme.onAttention.color
        case .plain: theme.text.color
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let lift = configuration.isPressed ? -0.08 : isHovered ? (theme.isDark ? 0.05 : -0.03) : 0
        configuration.label
            .font(.system(size: 12, weight: weight == .plain ? .regular : .medium))
            .lineLimit(1)
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(fill).brightness(lift))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

/// Lets the window be moved by the empty parts of its top, and zoomed by a double click there.
struct WindowHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") { case "Minimize": window?.performMiniaturize(nil); case "None": break; default: window?.performZoom(nil) }
            } else { window?.performDrag(with: event) }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

/// Stands where the window buttons are otherwise.
struct LeaveFullScreen: View {
    var body: some View {
        Button { (NSApp.delegate as? AppDelegate)?.leaveFullScreen() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 12)) }
            .buttonStyle(QuietButton()).help("Leave full screen (⌃⌘F)")
    }
}
