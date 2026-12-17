import AppKit
import LingerCore
import SwiftUI

/// Knows the key it is handling, for whoever decides what that does.
class KeyTextView: NSTextView {
    private var key: NSEvent?
    override func keyDown(with event: NSEvent) { key = event; super.keyDown(with: event); key = nil }
    /// The key is being held down, so this isn't the first time it arrives.
    var isHeld: Bool { key?.isARepeat == true }
    /// Return with Shift or Option.
    var wantsNewLine: Bool { key.map { !$0.modifierFlags.isDisjoint(with: [.shift, .option]) } == true }
}

final class SQLTextView: KeyTextView {
    var onFocus: (Bool) -> Void = { _ in }, onRun: () -> Void = {}
    override func becomeFirstResponder() -> Bool { let r = super.becomeFirstResponder(); if r { onFocus(true) }; return r }
    override func resignFirstResponder() -> Bool { let r = super.resignFirstResponder(); if r { onFocus(false) }; return r }
    override func keyDown(with event: NSEvent) { if [36, 76].contains(event.keyCode), event.modifierFlags.contains(.command) { if !event.isARepeat { onRun() } } else { super.keyDown(with: event) } }
}

/// The statement behind what is shown. It can be changed and run, like the address of a website.
@MainActor final class SQLField: NSView, NSTextViewDelegate {
    @MainActor @Observable final class Showing { var chosen: Int? }
    let text: SQLTextView
    private let model: Model, scroll = NSScrollView(), button: NSHostingView<AnyView>, showing = Showing()
    private var list = NSHostingView(rootView: AnyView(EmptyView()))
    private(set) var suggestions = SQLSuggestions()
    private var browser: Browser?, watch: Watch?, delay: DispatchWorkItem?, isSetting = false, hasFocus = false, shownTheme = ""
    /// ⌘Z here is only about what has been written here.
    private let undoing = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { undoing }
    var onHeight: () -> Void = {}, onLeave: () -> Void = {}, onFocus: () -> Void = {}, onRun: () -> Void = {}
    /// Since when the keyboard is here.
    private(set) var focusedAt: Date?
    /// How tall it would like to be.
    private(set) var height = 34.0
    private static let inset = NSSize(width: 10, height: 8), buttonWidth = 78.0

    init(model: Model) {
        self.model = model
        let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout); layout.addTextContainer(container)
        text = SQLTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 34), textContainer: container); button = NSHostingView(rootView: AnyView(EmptyView()))
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 34))
        wantsLayer = true; layer?.cornerRadius = 8; layer?.borderWidth = 1
        text.delegate = self; text.isRichText = false; text.allowsUndo = true; text.drawsBackground = false; text.usesFindPanel = false
        text.isAutomaticQuoteSubstitutionEnabled = false; text.isAutomaticDashSubstitutionEnabled = false; text.isAutomaticTextReplacementEnabled = false; text.isAutomaticSpellingCorrectionEnabled = false; text.isContinuousSpellCheckingEnabled = false; text.isGrammarCheckingEnabled = false; text.isAutomaticTextCompletionEnabled = false
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false; text.autoresizingMask = [.width]; text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude); text.textContainerInset = NSSize(width: Self.inset.width, height: 0)
        container.widthTracksTextView = true; container.lineFragmentPadding = 0
        scroll.documentView = text; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.automaticallyAdjustsContentInsets = false; addSubview(scroll)
        button.sizingOptions = []; button.safeAreaRegions = []; addSubview(button)
        text.onFocus = { [weak self] in guard let self else { return }; hasFocus = $0; focusedAt = $0 ? Date() : nil; browser?.isBeingWritten = $0; if $0 { onFocus() } else { hideList() }; paint(); measure() }
        text.onRun = { [weak self] in self?.run() }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    func show(_ b: Browser?) {
        browser = b; hideList(); button.rootView = AnyView(FieldButton(model: model, browser: b) { [weak self] in self?.run() } recall: { [weak self] in self?.showHistory() })
        watch?.end(); watch = Watch { [weak self] in self?.look() }
    }

    private func look() {
        let sql = browser?.sql ?? ""
        _ = (browser?.problemRange, browser?.page.sql, browser?.waiting, model.theme.id, model.settings.fontSize)
        let font = NSFont.monospacedSystemFont(ofSize: model.settings.usableFontSize - 0.5, weight: .regular)
        if text.font != font { text.font = font; height = 0 }
        if text.string != sql {
            let at = browser?.keepsCursor == true ? Self.place(text.selectedRange().location, text.string as NSString, sql as NSString) : (sql as NSString).length
            isSetting = true; text.string = sql; isSetting = false; undoing.removeAllActions()
            text.setSelectedRange(NSRange(location: at, length: 0)); hideList()
        }
        browser?.keepsCursor = false
        paint(); measure()
    }

    /// The same place in another text: behind the same signs, as many of them as there are.
    private static func place(_ at: Int, _ old: NSString, _ new: NSString) -> Int {
        for n in stride(from: min(at, 60), to: 0, by: -1) { let r = new.range(of: old.substring(with: NSRange(location: at - n, length: n)), options: .literal); if r.location != NSNotFound { return r.upperBound } }
        return new.length
    }

    // MARK: Colours

    private func paint() {
        let t = model.theme, sql = SQLText(text.string), layout = text.layoutManager!, all = NSRange(location: 0, length: (text.string as NSString).length)
        layer?.backgroundColor = t.raised.ns.cgColor; layer?.borderColor = hasFocus ? t.working.ns.withAlphaComponent(0.75).cgColor : t.hairline.ns.cgColor
        text.textColor = t.text.ns; text.insertionPointColor = t.cursor.ns; text.selectedTextAttributes = [.backgroundColor: t.selection.ns]
        for key in [NSAttributedString.Key.foregroundColor, .underlineStyle, .underlineColor, .backgroundColor] { layout.removeTemporaryAttribute(key, forCharacterRange: all) }
        for token in sql.tokens {
            let colour: RGB? = switch token.kind { case .keyword: t.ansi[4]; case .text: t.ansi[2]; case .number: t.ansi[5]; case .comment, .symbol: t.muted; default: nil }
            if let colour { layout.addTemporaryAttribute(.foregroundColor, value: colour.ns, forCharacterRange: NSRange(location: token.range.lowerBound, length: token.range.count)) }
        }
        if let range = browser?.problemRange, range.location + range.length <= all.length { layout.addTemporaryAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: t.error.ns, .backgroundColor: t.error.ns.withAlphaComponent(0.16)], forCharacterRange: range) }
        needsDisplay = true
    }

    private func measure() {
        let layout = text.layoutManager!; layout.ensureLayout(for: text.textContainer!)
        // While rows are being changed in the grid, they stay where they are. So this stays as tall as it is, and shows the latest change.
        let line = layout.defaultLineHeight(for: text.font!), latest = hasFocus || browser?.showsChanges != true ? nil : browser?.latest, new = min(line * (latest == nil ? 10 : 1), max(line, layout.usedRect(for: text.textContainer!).height)) + 2 * Self.inset.height
        if abs(new - height) > 0.5 { height = new.rounded(.up); onHeight() }
        guard let latest, layout.numberOfGlyphs > 0, latest.location < (text.string as NSString).length else { return }
        let r = layout.lineFragmentRect(forGlyphAt: min(layout.glyphIndexForCharacter(at: latest.location), layout.numberOfGlyphs - 1), effectiveRange: nil)
        DispatchQueue.main.async { [weak self] in guard let self, !hasFocus else { return }; scroll(to: r.minY + (r.height - scroll.contentSize.height) / 2) }
    }

    override func layout() {
        super.layout()
        let before = text.frame.width, isLow = text.frame.minY != 0
        // Exactly as tall as its lines, so that nothing can be seen of those above and below.
        scroll.frame = NSRect(x: 0, y: Self.inset.height, width: max(60, bounds.width - Self.buttonWidth), height: max(1, bounds.height - 2 * Self.inset.height))
        text.minSize = NSSize(width: 0, height: scroll.contentSize.height); text.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(scroll.contentSize.height, text.frame.height))
        if isLow { scroll(to: 0) }
        button.frame = NSRect(x: bounds.width - Self.buttonWidth, y: 0, width: Self.buttonWidth, height: min(bounds.height, 34))
        if before != text.frame.width { DispatchQueue.main.async { [weak self] in self?.measure() } }
    }
    private func scroll(to y: Double) { scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(y, text.frame.height - scroll.contentSize.height)))); scroll.reflectScrolledClipView(scroll.contentView) }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(text) }
    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        guard text.string.isEmpty, let font = text.font else { return }
        ("Pick a table, or write SQL here" as NSString).draw(at: NSPoint(x: Self.inset.width, y: Self.inset.height), withAttributes: [.font: NSFont.systemFont(ofSize: font.pointSize), .foregroundColor: model.theme.muted.ns])
    }

    // MARK: Writing

    func textDidChange(_ notification: Notification) {
        guard !isSetting else { return }
        browser?.sql = text.string; paint(); measure()
        // A list that flashes up at every letter is no help. It comes when you pause, and then stays up to date.
        if list.superview != nil { suggest() } else {
            delay?.cancel(); let work = DispatchWorkItem { [weak self] in self?.suggest() }
            delay = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
    }
    func textViewDidChangeSelection(_ notification: Notification) { if list.superview != nil, !isSetting, text.selectedRange().length > 0 || !suggestions.range.contains(max(0, text.selectedRange().location - 1)) && suggestions.range.lowerBound != text.selectedRange().location { hideList() } }

    private func run() { hideList(); onRun(); browser?.run() }
    /// The cursor is in the first line there is to see, or in the last. A long statement has several without a line break in it.
    private func isAtEdge(_ up: Bool) -> Bool {
        let layout = text.layoutManager!, n = layout.numberOfGlyphs, at = text.selectedRange().location
        guard n > 0 else { return true }
        layout.ensureLayout(for: text.textContainer!); var first = NSRange(), last = NSRange()
        _ = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: &first); _ = layout.lineFragmentRect(forGlyphAt: n - 1, effectiveRange: &last)
        let isAfterBreak = layout.extraLineFragmentRect.height > 0
        return up ? at <= layout.characterRange(forGlyphRange: first, actualGlyphRange: nil).upperBound - (first.upperBound < n ? 1 : 0) && !(isAfterBreak && first.upperBound >= n && at == (text.string as NSString).length)
            : isAfterBreak ? at == (text.string as NSString).length : at >= layout.characterRange(forGlyphRange: last, actualGlyphRange: nil).location
    }

    func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let b = browser else { return false }
        let isOpen = list.superview != nil, cursor = text.selectedRange(), all = text.string as NSString
        switch selector {
        case #selector(insertNewline(_:)):
            if isOpen, let i = showing.chosen { take(i) } else if text.wantsNewLine { text.insertText("\n", replacementRange: cursor) } else if !text.isHeld { run() }
            return true
        case #selector(insertLineBreak(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)): text.insertText("\n", replacementRange: cursor); return true
        case #selector(insertTab(_:)):
            delay?.perform(); delay = nil
            if list.superview != nil { take(showing.chosen ?? 0); return true }
            let line = all.substring(with: all.lineRange(for: NSRange(location: cursor.location, length: 0))), isIndent = text.string.contains("\n") && all.substring(with: NSRange(location: all.lineRange(for: NSRange(location: cursor.location, length: 0)).location, length: cursor.location - all.lineRange(for: NSRange(location: cursor.location, length: 0)).location)).allSatisfy(\.isWhitespace) && !line.isEmpty
            if isIndent { text.insertText("  ", replacementRange: cursor) } else { onLeave() }
            return true
        case #selector(cancelOperation(_:)):
            if text.isHeld {} else if isOpen { hideList() } else if b.isBusy { b.stop() } else if b.isAsking || b.isDraft || b.showsChanges {
                // As long as there is more to take back, the keyboard stays.
                let isWritten = b.isDraft; b.takeBackLast()
                if isWritten || !b.showsChanges, !b.isDraft, b.page.look != nil || !b.page.rows.isEmpty { onLeave() }
            } else { onLeave() }
            return true
        case #selector(moveDown(_:)):
            if isOpen { showing.chosen = min((showing.chosen ?? -1) + 1, suggestions.list.count - 1); return true }
            guard isAtEdge(false) else { return false }
            if text.isHeld {} else if b.isRecalled { b.later() } else { onLeave() }
            return true
        case #selector(moveUp(_:)):
            if isOpen, let i = showing.chosen { showing.chosen = i == 0 ? nil : i - 1; return true }
            guard isAtEdge(true) else { return false }
            if !text.isHeld { b.earlier() }
            return true
        default: return false
        }
    }

    // MARK: Suggestions

    /// For the tests.
    var listed: [String] { list.superview == nil ? [] : suggestions.list.map(\.text) }

    private func suggest() {
        delay = nil
        guard model.settings.suggests, hasFocus, !text.hasMarkedText(), text.selectedRange().length == 0, let s = browser?.suggester else { hideList(); return }
        suggestions = s.suggest(SQLText(text.string), at: text.selectedRange().location)
        guard !suggestions.list.isEmpty, let content = window?.contentView else { hideList(); return }
        showing.chosen = nil
        list.removeFromSuperview()
        // A new view instead of a changed one, because only then is its size known right away.
        list = NSHostingView(rootView: AnyView(SQLSuggestionList(theme: model.theme, items: suggestions.list, showing: showing) { [weak self] in self?.take($0) }))
        list.sizingOptions = [.intrinsicContentSize]; list.safeAreaRegions = []; content.addSubview(list, positioned: .above, relativeTo: nil)
        let layout = text.layoutManager!, glyphs = layout.glyphRange(forCharacterRange: NSRange(location: suggestions.range.lowerBound, length: 0), actualCharacterRange: nil), r = suggestions.range.lowerBound < (text.string as NSString).length ? layout.boundingRect(forGlyphRange: NSRange(location: glyphs.location, length: 1), in: text.textContainer!) : layout.extraLineFragmentRect == .zero ? layout.boundingRect(forGlyphRange: NSRange(location: max(0, glyphs.location - 1), length: 1), in: text.textContainer!) : layout.extraLineFragmentRect
        let start = content.convert(NSPoint(x: r.minX + Self.inset.width, y: r.maxY + Self.inset.height), from: text), size = list.fittingSize
        list.frame = NSRect(x: max(6, min(start.x - SQLSuggestionList.textInset, content.bounds.maxX - size.width - 6)).rounded(), y: (start.y + 6).rounded(), width: size.width, height: size.height)
    }
    private func hideList() { delay?.cancel(); delay = nil; showing.chosen = nil; if list.superview != nil { list.removeFromSuperview() } }
    private func take(_ i: Int) {
        guard suggestions.list.indices.contains(i) else { return }
        let s = suggestions.list[i], range = NSRange(location: suggestions.range.lowerBound, length: suggestions.range.count); hideList()
        guard range.location + range.length <= (text.string as NSString).length else { return }
        isSetting = true; text.insertText(s.text, replacementRange: range); isSetting = false; browser?.sql = text.string; paint(); measure()
    }

    /// What was typed before, the latest first.
    private func showHistory() {
        guard let b = browser else { return }
        let menu = NSMenu(), all = b.history
        menu.items = all.isEmpty ? [NSMenuItem(title: "Nothing typed yet", action: nil, keyEquivalent: "")] : all.prefix(30).enumerated().map { i, h in
            let line = h.text.split(whereSeparator: \.isNewline).joined(separator: " ")
            return MenuAction(line.count > 90 ? line.prefix(89) + "…" : line) { [weak self] in b.recall(i); if let self { window?.makeFirstResponder(text) } }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - 30, y: bounds.height + 4), in: self)
    }
}

/// What can be done with the line right now: run it, stop it, or look for an earlier one.
private struct FieldButton: View {
    let model: Model, browser: Browser?, run: () -> Void, recall: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            if let b = browser {
                if b.isSlow { Button("Stop") { b.stop() }.buttonStyle(WordButton()).help("Stop it (Esc)") }
                else if b.isDraft, !b.sql.allSatisfy(\.isWhitespace) { Button { run() } label: { HStack(spacing: 5) { Text("Run"); Image(systemName: "return").font(.system(size: 9.5, weight: .bold)) } }.buttonStyle(WordButton(weight: .strong)).help("Run it (Return)") }
                else { Button { recall() } label: { Image(systemName: "clock").font(.system(size: 12)) }.buttonStyle(QuietButton()).help("What you ran before (↑)") }
            }
        }
        .padding(.trailing, 5).frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.theme, model.theme)
    }
}

private struct SQLSuggestionList: View {
    let theme: Theme, items: [SQLSuggestion], showing: SQLField.Showing, take: (Int) -> Void
    static let textInset = 31.0
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                HStack(spacing: 8) {
                    Image(systemName: symbol(s.kind)).font(.system(size: 10)).foregroundStyle(theme.muted.color).frame(width: 14)
                    Text(s.text).font(.system(size: 12, design: .monospaced)).foregroundStyle(theme.text.color).lineLimit(1).frame(maxWidth: 380, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 12)
                    if !s.detail.isEmpty { Text(s.detail).font(.system(size: 11)).foregroundStyle(theme.muted.color).lineLimit(1) }
                }
                .padding(.horizontal, 5).frame(height: 23)
                .background(RoundedRectangle(cornerRadius: 5).fill(theme.text.color.opacity(showing.chosen == i ? 0.14 : 0)))
                .contentShape(Rectangle()).onTapGesture { take(i) }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
            }
        }
        .padding(4).frame(minWidth: 180)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.raised.color))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.hairline.color))
        .fixedSize()
    }
    private func symbol(_ k: SQLSuggestion.Kind) -> String { switch k { case .table: "tablecells"; case .view: "eye"; case .column: "character.textbox"; case .value: "quote.opening"; case .word: "chevron.right" } }
}
