import AppKit
import LingerCore
import SwiftTerm

/// One terminal's picture and its connection to the program inside.
final class EngineView: LocalProcessTerminalView {
    weak var controller: TerminalController?

    init(theme: Theme, fontSize: Double, size: NSSize) {
        super.init(frame: NSRect(origin: .zero, size: size), font: Self.font(fontSize), options: TerminalOptions(cols: 80, rows: 24, termName: "xterm-256color", cursorStyle: .steadyBar, scrollback: 10_000, ansi256PaletteStrategy: .base16LabHarmonious))
        lineSpacing = 1.08
        optionAsMetaKey = false; optionAsMetaKeyForFunctionalKeys = true
        useBrightColors = false; collapseBrightColorsToBase = false
        linkHighlightMode = .hoverWithModifier
        bellStyle = .none
        highlightsAllSearchMatches = true; findPasteboard = Self.findPasteboard; selectionPasteboard = Self.clipboard
        findBarProvider = { [weak self] in let bar = FindBar(theme: self?.theme ?? theme); bar.onShow = { self?.isFinding = $0 }; self?.findBar = bar; return bar }
        apply(theme)
        registerForDraggedTypes(Incoming.types)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    static func font(_ size: Double) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    private(set) weak var findBar: FindBar?
    private var theme: Theme?
    private var isFinding = false { didSet { paintMatches() } }
    /// The Mac's own, which all apps share. The tests have another.
    static var findPasteboard = NSPasteboard(name: .find)

    /// Where copied things go and pasted things come from. The Mac's own clipboard, but never in a test.
    static var clipboard = NSPasteboard.general
    override func clipboardCopy(source: TerminalView, content: Data) {
        let text = String(decoding: content, as: UTF8.self)
        guard !text.isEmpty else { return }
        Self.clipboard.clearContents(); Self.clipboard.setString(text, forType: .string)
        if let controller { controller.model.copied(in: controller.id) }
    }

    /// Every match gets a tint. The one it is at is as strong as can be, or it would be hard to find on a full screen.
    private func paintMatches() {
        guard let theme else { return }
        selectedTextBackgroundColor = (isFinding ? theme.working : theme.selection).ns
        selectedTextForegroundColor = (!isFinding ? theme.text : theme.isDark ? theme.sidebar : RGB(0xFFFFFF)).ns
        searchMatchBackgroundColor = theme.terminal.mixed(with: theme.working, 0.32).ns; searchMatchForegroundColor = nil
    }

    func apply(_ theme: Theme) {
        self.theme = theme; findBar?.apply(theme)
        nativeForegroundColor = theme.text.ns; nativeBackgroundColor = theme.terminal.ns
        caretColor = theme.cursor.ns; caretTextColor = theme.terminal.ns
        paintMatches()
        minimumContrastRatio = theme.isDark ? 3 : 4.5
        installColors(theme.ansi.map(\.engine))
        layer?.backgroundColor = theme.terminal.ns.cgColor
        updateColorScheme(theme.isDark ? .dark : .light)
    }

    /// Only what can be seen is drawn by the graphics card. Hidden terminals then need a quarter of the memory.
    var isShown = false { didSet { if isShown != oldValue { try? setUseMetal(isShown && window != nil) } } }

    /// What the program shows right now, top to bottom, wherever someone has scrolled to.
    var rows: [String] { liveRows() }

    /// Asks the program inside to draw itself again, by making the window a row smaller for a moment.
    func nudge() {
        var size = getWindowSize()
        guard process.running, size.ws_row > 2 else { return }
        size.ws_row -= 1; _ = process.updateWindowSize(&size)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self, process.running else { return }
            var full = getWindowSize(); _ = process.updateWindowSize(&full)
        }
    }

    /// Tells about every change on the screen, but only for the terminal with the keyboard.
    override func rangeChanged(source: TerminalView, startY: Int, endY: Int) { controller?.screenChanged() }
    override func scrolled(source: TerminalView, position: Double) { super.scrolled(source: source, position: position); controller?.screenChanged() }

    /// Typing or clicking here gives the terminal back its size on the Mac, if a phone had it.
    override func keyDown(with event: NSEvent) { macUsed(); super.keyDown(with: event) }
    override func mouseDown(with event: NSEvent) { macUsed(); super.mouseDown(with: event) }
    private func macUsed() {
        guard let c = controller else { return }
        c.usedOnMac = Date()
        if pinnedSize != nil { c.model.phone?.macUsed(c.id) }
    }

    override func paste(_ sender: Any) { macUsed(); guard controller?.takesKeys != false else { return }; controller?.wasUsed = true; if controller?.paste(from: Self.clipboard) != true { super.paste(sender) } }
    override func menu(for event: NSEvent) -> NSMenu? { controller?.menu() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { let ok = super.becomeFirstResponder(); if ok { notifyUpdateChanges = true; controller?.gotFocus() }; return ok }
    override func resignFirstResponder() -> Bool { let ok = super.resignFirstResponder(); if ok { notifyUpdateChanges = false; controller?.lostFocus() }; return ok }
    /// A path on a machine means nothing on this Mac.
    override func resolveLocalLink(_ link: String, shellDirectory: URL?) -> TerminalLocalLinkResolution { controller?.connection == nil ? .useDefault : .blocked }

    // MARK: Dropping things

    private var hint: DropHint?
    private func hideHint() { hint?.removeFromSuperview(); hint = nil }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let controller, let around = superview, let sentence = controller.welcomes(sender.draggingPasteboard) else { return [] }
        hideHint()
        let h = DropHint(sentence, theme: controller.model.theme); h.frame = frame.insetBy(dx: -8, dy: -5).intersection(around.bounds.insetBy(dx: 5, dy: 4)); h.autoresizingMask = [.width, .height]; around.addSubview(h); hint = h
        return .copy
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { hint == nil ? [] : .copy }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { hideHint() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { hideHint() }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        hideHint()
        guard let controller, let incoming = Incoming(sender.draggingPasteboard) else { return false }
        window?.makeFirstResponder(self); controller.take(incoming)
        return true
    }

    override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) { if controller?.open(request) != true { super.requestOpenLink(source: source, request: request) } }
}
