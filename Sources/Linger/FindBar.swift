import AppKit
import LingerCore
import SwiftTerm

/// The bar of ⌘F. It begins with what was said last, because that is nearly always what someone is after, and goes back from there.
final class FindBar: NSView, TerminalFindBar, NSTextFieldDelegate {
    weak var findBarDelegate: TerminalFindBarDelegate?
    let options = SearchOptions(), showsMatchCount = true
    var onShow: (Bool) -> Void = { _ in }
    private let field = NSTextField(), count = NSTextField(labelWithString: "")
    private let older = IconButton("chevron.up", "Older (↩)"), newer = IconButton("chevron.down", "Newer (⇧↩)"), leave = IconButton("xmark", "Close (Esc)")
    private var theme: Theme, hasNothing = false

    init(theme: Theme) {
        self.theme = theme
        super.init(frame: .zero)
        wantsLayer = true; layer?.cornerRadius = 8; layer?.borderWidth = 1
        shadow = NSShadow(); layer?.shadowOpacity = 0.25; layer?.shadowRadius = 8; layer?.shadowOffset = CGSize(width: 0, height: -2)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none; field.font = .systemFont(ofSize: 13)
        field.usesSingleLineMode = true; field.cell?.isScrollable = true; field.delegate = self; field.setAccessibilityLabel("Find")
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.setContentHuggingPriority(.init(1), for: .horizontal); field.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        count.setContentHuggingPriority(.required, for: .horizontal); count.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [field, count, older, newer, leave])
        row.spacing = 2; row.setCustomSpacing(8, after: field); row.setCustomSpacing(6, after: count); row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 5)
        row.translatesAutoresizingMaskIntoConstraints = false; addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor), row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor)])
        older.onPress = { [weak self] in self?.go(newer: false) }; newer.onPress = { [weak self] in self?.go(newer: true) }
        leave.onPress = { [weak self] in guard let self else { return }; findBarDelegate?.findBarClose(self) }
        apply(theme)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var intrinsicContentSize: NSSize { NSSize(width: 330, height: 34) }

    func apply(_ theme: Theme) {
        self.theme = theme
        layer?.backgroundColor = theme.raised.ns.cgColor; layer?.borderColor = theme.hairline.ns.cgColor
        field.textColor = theme.text.ns; count.textColor = (hasNothing ? theme.error : theme.muted).ns
        field.placeholderAttributedString = NSAttributedString(string: "Find in this terminal", attributes: [.foregroundColor: theme.muted.ns, .font: NSFont.systemFont(ofSize: 13)])
        for b in [older, newer, leave] { b.apply(theme) }
    }

    override func viewDidUnhide() { super.viewDidUnhide(); onShow(true) }
    override func viewDidHide() { super.viewDidHide(); onShow(false) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    // MARK: What the terminal asks of it

    var searchText: String { get { field.stringValue } set { if newValue != field.stringValue { field.stringValue = newValue; say("") } } }
    func focusSearchField() { window?.makeFirstResponder(field); field.selectText(nil) }

    func setFindStatus(_ status: TerminalFindStatus) {
        switch status {
        case .none: say("")
        case .found: if hasNothing { say("") }
        case .matches(_, let total, true): say("more than \(total)")
        case .matches(0, let total, _): say("\(total) found")
        // Counted from the newest one, the way it goes through them.
        case .matches(let current, let total, _): say("\(total - current + 1) of \(total)")
        case .notFound, .message: say("Nothing found", hasNothing: true)
        }
    }
    /// What it says about the search.
    var status: String { count.stringValue }
    private func say(_ text: String, hasNothing: Bool = false) { self.hasNothing = hasNothing; count.stringValue = text; count.textColor = (hasNothing ? theme.error : theme.muted).ns }

    // MARK: What someone does with it

    private func go(newer: Bool) { findBarDelegate?.findBar(self, findNext: newer) }
    func controlTextDidChange(_ notification: Notification) { findBarDelegate?.findBarSearchTextChanged(self) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline), #selector(NSResponder.insertLineBreak): go(newer: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
        case #selector(NSResponder.moveUp): go(newer: false)
        case #selector(NSResponder.moveDown): go(newer: true)
        case #selector(NSResponder.cancelOperation): findBarDelegate?.findBarClose(self)
        default: return false
        }
        return true
    }

    /// Like `QuietButton`, for places without SwiftUI.
    private final class IconButton: NSButton {
        var onPress: () -> Void = {}
        private var theme: Theme?
        private var isHovered = false { didSet { paint() } }

        init(_ symbol: String, _ help: String) {
            super.init(frame: .zero)
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            isBordered = false; imagePosition = .imageOnly; toolTip = help; refusesFirstResponder = true; target = self; action = #selector(press)
            wantsLayer = true; layer?.cornerRadius = 5
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }
        @objc private func press() { onPress() }
        override func mouseEntered(with event: NSEvent) { isHovered = true }
        override func mouseExited(with event: NSEvent) { isHovered = false }
        func apply(_ theme: Theme) { self.theme = theme; paint() }
        private func paint() {
            guard let theme else { return }
            contentTintColor = (isHovered ? theme.text : theme.muted).ns
            layer?.backgroundColor = theme.text.ns.withAlphaComponent(isHovered ? 0.08 : 0).cgColor
        }
    }
}
