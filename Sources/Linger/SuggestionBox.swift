import AppKit
import LingerCore
import SwiftTerm
import SwiftUI

/// Grey text after the cursor, and a small list when there is a choice.
@MainActor final class SuggestionBox {
    @MainActor @Observable final class Showing { var chosen: Int? }

    private unowned let model: Model
    private weak var controller: TerminalController?
    private let showing = Showing(), ghost = GhostView()
    private let list = NSHostingView(rootView: AnyView(EmptyView()))
    private var listed: [Suggestion] = [], listedTheme: String?
    /// The line the suggestions are for.
    private var typed: String?
    private var current = Suggestions()
    private var isDismissed = false, isPlanned = false
    /// The line came out of the history, with ↑. It is finished, and ↓ has to lead back, so there is nothing to suggest until it is changed by hand.
    private var isRecalled = false
    /// What the line will be once everything typed has arrived. Over a slow connection that takes a moment.
    private var expected: String?
    private var waiting: DispatchWorkItem?, listDelay: DispatchWorkItem?

    init(model: Model) { self.model = model }

    /// The screen of the terminal with the keyboard has changed.
    func screenChanged(_ c: TerminalController) {
        guard !isPlanned else { return }
        isPlanned = true
        DispatchQueue.main.async { [weak self, weak c] in self?.isPlanned = false; if let c { self?.update(c) } }
    }

    /// More is known now, so the same line may have better suggestions.
    func lookAgain() { if let c = controller, typed != nil { typed = nil; update(c) } }

    func hide() {
        typed = nil; current = Suggestions(); expected = nil; waiting?.cancel(); waiting = nil
        clear()
    }
    private func clear() {
        listDelay?.cancel(); listDelay = nil
        ghost.isHidden = true; showing.chosen = nil
        if list.superview != nil { list.removeFromSuperview() }
    }

    private func update(_ c: TerminalController) {
        guard model.settings.suggests, c.isAtPrompt, let window = c.view.window, window.firstResponder === c.view, hasKeyboard(window), !c.view.hasMarkedText(), c.view.isAtBottom,
              let t = model.record(c.id), let input = c.view.promptInput(), !input.text.contains("\n") else { hide(); return }
        if controller !== c { hide(); controller = c; isRecalled = false }
        if isRecalled { if typed != nil { hide() }; return }
        if expected == input.text { expected = nil }
        if input.text.isEmpty { isDismissed = false }
        guard input.isCursorAtEnd else { typed = nil; clear(); return }
        if input.text != typed {
            typed = input.text; showing.chosen = nil
            current = input.text.isEmpty ? Suggestions(ghost: model.knowledge.corrections[c.id] ?? "") : Suggester(log: model.knowledge.log, around: model.knowledge.around(t), now: Date()).suggest(input.text)
        }
        if expected == nil, let waiting { self.waiting = nil; waiting.perform() }
        place(c)
    }

    // MARK: Drawing

    private func place(_ c: TerminalController) {
        let view = c.view, caret = view.caretFrame
        guard !isDismissed, caret.width > 0 else { clear(); return }
        if current.ghost.isEmpty { ghost.isHidden = true } else {
            if ghost.superview !== view { view.addSubview(ghost) }
            ghost.frame = NSRect(x: caret.minX, y: caret.minY, width: max(0, view.bounds.width - caret.minX), height: caret.height)
            ghost.show(current.ghost, font: view.font, cell: caret.width, baseline: view.cellBaseline, color: model.theme.muted.ns.withAlphaComponent(0.85))
            ghost.isHidden = false
        }
        guard !current.list.isEmpty else { listDelay?.cancel(); listDelay = nil; if list.superview != nil { list.removeFromSuperview() }; return }
        // A list that flashes up at every letter is no help. It comes when you pause, and then stays up to date.
        if list.superview != nil { placeList(c) } else if listDelay == nil {
            let work = DispatchWorkItem { [weak self, weak c] in guard let self, let c else { return }; listDelay = nil; if !current.list.isEmpty, !isDismissed, controller === c, typed != nil { placeList(c) } }
            listDelay = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
    }

    private func placeList(_ c: TerminalController) {
        guard let content = c.view.window?.contentView else { return }
        if listed != current.list || listedTheme != model.theme.id {
            listed = current.list; listedTheme = model.theme.id
            list.sizingOptions = [.intrinsicContentSize]; list.safeAreaRegions = []
            // A new view instead of a changed one, because only then is its size known right away.
            list.rootView = AnyView(SuggestionList(theme: model.theme, items: listed, showing: showing) { [weak self] in self?.take($0) })
        }
        if list.superview !== content { content.addSubview(list, positioned: .above, relativeTo: nil) }
        let size = list.fittingSize, caret = c.view.convert(c.view.caretFrame, to: content), start = caret.minX - Double(lettersBefore) * caret.width - SuggestionList.textInset
        let isFlipped = content.isFlipped, gap = 5.0
        let below = isFlipped ? caret.maxY + gap : caret.minY - gap - size.height, above = isFlipped ? caret.minY - gap - size.height : caret.maxY + gap
        let fitsBelow = isFlipped ? below + size.height <= content.bounds.maxY - 6 : below >= 6
        list.frame = NSRect(x: max(6, min(start, content.bounds.maxX - size.width - 6)).rounded(), y: (fitsBelow ? below : above).rounded(), width: size.width, height: size.height)
    }

    /// How far before the cursor the thing begins that the list is about: the line, the word, or the last part of a path.
    private var lettersBefore: Int {
        let typed = typed ?? "", raw = Typed(typed).raw
        switch current.list.first?.kind {
        case .fix, .before: return typed.count
        case .folder, .file: return raw.split(separator: "/", omittingEmptySubsequences: false).last?.count ?? 0
        default: return raw.count
        }
    }

    // MARK: Keys

    /// For the tests.
    var hasKeyboard: (NSWindow) -> Bool = { $0.isKeyWindow }
    var description: [String: Any] { ["typed": typed ?? "", "ghost": ghost.isHidden ? "" : current.ghost, "list": list.superview == nil ? [] : listed.map { $0.title + ($0.detail.isEmpty ? "" : " | " + $0.detail) }, "chosen": showing.chosen ?? -1] }

    private var isShowing: Bool { !isDismissed && typed != nil && (!current.ghost.isEmpty || list.superview != nil) }

    func key(_ event: NSEvent, in c: TerminalController) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if isRecalled, event.keyCode == 51 || flags.isSubset(of: .shift) && Self.isLetter(event) { isRecalled = false }
        guard controller === c, typed != nil, !c.view.hasMarkedText() else {
            if [125, 126].contains(event.keyCode), flags.isEmpty { isRecalled = true }
            return false
        }
        switch (event.keyCode, flags) {
        case (48, []):
            if let expected, expected != typed {
                // Typed faster than the machine answers. Wait for it, so that the right text is taken.
                let work = DispatchWorkItem { [weak self] in self?.expected = nil; self?.waiting = nil; self?.tab() }
                waiting = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if !work.isCancelled, self.waiting === work { work.perform() } }
                return true
            }
            guard isShowing else { hide(); return false }
            tab(); return true
        case (124, []) where isShowing && !current.ghost.isEmpty: type(current.ghost); return true
        case (124, .option) where isShowing && !current.ghost.isEmpty: type(firstWord(of: current.ghost)); return true
        case (125, []) where isShowing && !current.list.isEmpty:
            if list.superview == nil { placeList(c) }
            showing.chosen = min((showing.chosen ?? -1) + 1, current.list.count - 1); return true
        case (126, []) where showing.chosen != nil:
            showing.chosen = showing.chosen! == 0 ? nil : showing.chosen! - 1; return true
        // ↑, or ↓ when there is no list to go into. ⌃P, ⌃N and ⌃R do the same.
        case (126, []), (125, []), (35, .control), (45, .control), (15, .control): isRecalled = true; hide(); return false
        case (36, []), (76, []):
            if let i = showing.chosen { take(current.list[i]); return true }
            hide(); return false
        case (53, []) where isShowing: isDismissed = true; clear(); return true
        case (51, []): expected = (expected ?? typed).map { String($0.dropLast()) }
        case (_, let f) where f.isSubset(of: .shift):
            if Self.isLetter(event) { expected = (expected ?? typed ?? "") + event.characters! } else { expected = nil }
        default: expected = nil
        }
        return false
    }

    private static func isLetter(_ event: NSEvent) -> Bool {
        guard let s = event.characters, s.count == 1, let u = s.unicodeScalars.first else { return false }
        return u.value >= 32 && u.value != 127 && !(0xF700...0xF8FF).contains(u.value)
    }

    private func tab() {
        if let i = showing.chosen, current.list.indices.contains(i) { take(current.list[i]) }
        else if !current.ghost.isEmpty { type(current.ghost) }
        else if current.list.count == 1 { take(current.list[0]) }
        else if !current.list.isEmpty { showing.chosen = 0 }
        else { controller?.view.send(txt: "\t") }
    }

    private func take(_ s: Suggestion) { send(to: s.line) }
    private func type(_ rest: String) { send(to: (typed ?? "") + rest) }
    private func send(to line: String) {
        guard let typed, let c = controller else { return }
        c.view.send(txt: keystrokes(from: typed, to: line))
        expected = line; clear()
    }
}

/// The grey text, drawn exactly on the terminal's own grid.
private final class GhostView: NSView {
    private var text = NSAttributedString(), baseline = 0.0
    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ ghost: String, font: NSFont, cell: Double, baseline: Double, color: NSColor) {
        let room = Int(frame.width / cell), shown = ghost.count > room ? ghost.prefix(max(0, room - 1)) + "…" : ghost[...]
        let advance = ("W" as NSString).size(withAttributes: [.font: font]).width
        let new = NSAttributedString(string: String(shown), attributes: [.font: font, .foregroundColor: color, .kern: cell - advance])
        guard new != text || baseline != self.baseline else { return }
        text = new; self.baseline = baseline; needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.textPosition = CGPoint(x: 0, y: baseline)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }
}

private struct SuggestionList: View {
    let theme: Theme, items: [Suggestion], showing: SuggestionBox.Showing, take: (Suggestion) -> Void
    /// From the edge of the list to its text, so that the text can stand right under the word being typed.
    static let textInset = 31.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                HStack(spacing: 8) {
                    Image(systemName: symbol(s.kind)).font(.system(size: 10)).foregroundStyle(s.kind == .fix ? theme.working.color : theme.muted.color).frame(width: 14)
                    Text(s.title).font(.system(size: 12, design: .monospaced)).foregroundStyle(theme.text.color).lineLimit(1).truncationMode(.middle).frame(maxWidth: 380, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                    if !s.detail.isEmpty { Text(s.detail).font(.system(size: 11)).foregroundStyle(theme.muted.color).lineLimit(1).frame(maxWidth: 280, alignment: .leading).fixedSize(horizontal: true, vertical: false) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 5).frame(height: 23)
                .background(RoundedRectangle(cornerRadius: 5).fill(theme.text.color.opacity(showing.chosen == i ? 0.14 : 0)))
                .contentShape(Rectangle()).onTapGesture { take(s) }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.raised.color))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.hairline.color))
        .fixedSize()
        .environment(\.theme, theme)
    }

    private func symbol(_ kind: Suggestion.Kind) -> String {
        switch kind {
        case .before: "clock"
        case .command: "chevron.right"
        case .option: "minus"
        case .folder: "folder"
        case .file: "doc"
        case .branch: "arrow.triangle.branch"
        case .machine: "network"
        case .script: "play"
        case .service: "gearshape"
        case .chat: "bubble.left"
        case .fix: "wand.and.sparkles"
        }
    }
}
