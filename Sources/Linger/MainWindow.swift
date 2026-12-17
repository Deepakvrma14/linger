import AppKit
import LingerCore
import SwiftUI

final class LingerWindow: NSWindow {
    /// Looks at a key before the terminal gets it. True when it was used up.
    var onKey: (NSEvent) -> Bool = { _ in false }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey(event) { return }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Sidebar, top line and terminals, laid out by hand so that terminals never jump.
@MainActor final class MainWindowController: NSObject, NSWindowDelegate {
    let window: LingerWindow
    private let model: Model
    private let root: RootView
    /// For the tests.
    var topLineView: NSView { root.topLine }
    var sidebarView: NSView { root.sidebar }
    var browserView: BrowserView { root.browser }

    init(model: Model) {
        self.model = model
        root = RootView(model: model)
        window = LingerWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 740), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = "Linger"; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false; window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 560, height: 320)
        window.contentView = root
        window.delegate = self
        window.center(); window.setFrameAutosaveName("Main")
        window.onKey = { [weak self] in self?.handle($0) ?? false }
        model.onArrange = { [weak self] in self?.root.arrange() }
        model.onTheme = { [weak self] in self?.applyTheme() }
        model.onPanel = { [weak self] in
            guard let self else { return }
            root.showPanel()
            // What covers the terminals takes the keyboard away from them as well.
            if [.overview, .welcome].contains(self.model.panel) || self.model.panel == .question && self.model.showsDatabase { window.makeFirstResponder(nil) }
        }
        model.showWindow = { [weak self] in self?.show() }
        model.focusTerminal = { [weak self] in self?.focusTerminal() }
        model.terminalSize = { [weak self] in self?.root.size(for: $0) ?? NSSize(width: 900, height: 600) }
        model.isWindowInFront = { [weak self] in NSApp.isActive && self?.window.isVisible == true && self?.window.isMiniaturized == false }
        applyTheme()
        root.layoutSubtreeIfNeeded()
        // The Mac puts the window buttons back where it likes them, for example when the colours change.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = window.standardWindowButton(kind) else { continue }
            b.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: b, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.placeLights() } }
        }
        if let bar = buttonBar {
            bar.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: bar, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.placeLights() } }
        }
    }

    func show() { window.makeKeyAndOrderFront(nil); root.arrange(); placeLights(); focusTerminal() }

    /// Whoever writes an answer keeps the keyboard.
    func focusTerminal() {
        guard model.panel == nil || model.panel == .question && model.writing == nil && !model.showsDatabase else { return }
        if model.showsDatabase { root.browser.focus() } else if let v = model.selectedController?.view, v.window === window { window.makeFirstResponder(v) }
    }

    private func applyTheme() {
        window.appearance = NSAppearance(named: model.theme.isDark ? .darkAqua : .aqua)
        window.backgroundColor = model.theme.terminal.ns
        root.applyTheme()
    }

    /// Puts the three window buttons in the middle of the top line's height.
    func placeLights() {
        guard !window.styleMask.contains(.fullScreen), let bar = buttonBar else { return }
        let frame = NSRect(x: 0, y: window.frame.height - Size.topLine, width: window.frame.width, height: Size.topLine)
        if bar.frame != frame { bar.frame = frame }
        for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = window.standardWindowButton(kind) else { continue }
            let place = NSPoint(x: 15 + Double(i) * 20, y: ((Size.topLine - b.frame.height) / 2).rounded())
            if b.frame.origin != place { b.setFrameOrigin(place) }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let editor = window.firstResponder as? NSTextView
        // While an input method is composing a letter, every key is for it.
        if editor?.hasMarkedText() == true { return false }
        if model.panel != nil, model.panelKey(event, isWriting: editor != nil, isInside: window.firstResponder !== window && !(window.firstResponder is EngineView)) { return true }
        guard let view = window.firstResponder as? EngineView else { return false }
        guard let c = view.controller else { return false }
        if !c.takesKeys { return !event.modifierFlags.contains(.command) }
        c.wasUsed = true
        return c.waits(event) || model.suggestionKey(event, in: c) || c.editingKey(event)
    }

    func windowDidResize(_ notification: Notification) { placeLights() }
    func windowDidEndLiveResize(_ notification: Notification) { root.resizeHidden() }
    /// The Mac would slide its bar with the window buttons over the top line whenever the pointer gets there. Linger shows a button of its own instead.
    func windowDidEnterFullScreen(_ notification: Notification) { buttonBar?.isHidden = true; model.isFullScreen = true; root.needsLayout = true }
    func windowWillExitFullScreen(_ notification: Notification) { buttonBar?.isHidden = false; model.isFullScreen = false }
    func windowDidExitFullScreen(_ notification: Notification) { placeLights(); root.needsLayout = true }
    private var buttonBar: NSView? { window.standardWindowButton(.closeButton)?.superview?.superview }
    func windowDidBecomeKey(_ notification: Notification) { placeLights(); model.look(); model.refreshLine(); model.seesDatabase() }
    func windowDidChangeOcclusionState(_ notification: Notification) { root.arrange() }
}

/// The content of the window.
@MainActor final class RootView: NSView {
    private let model: Model
    private let overlay: NSHostingView<AnyView>
    fileprivate let topLine: NSHostingView<AnyView>, sidebar: NSHostingView<AnyView>, browser: BrowserView
    private let terminals = NSView(), edge = NSView(), grip = Grip()
    private var paneViews: [String: PaneView] = [:]
    private var shown: [String] = []

    init(model: Model) {
        self.model = model
        sidebar = NSHostingView(rootView: AnyView(Sidebar(model: model)))
        topLine = NSHostingView(rootView: AnyView(TopLine(model: model)))
        overlay = NSHostingView(rootView: AnyView(Overlay(model: model))); browser = BrowserView(model: model)
        super.init(frame: NSRect(x: 0, y: 0, width: 1180, height: 740))
        wantsLayer = true
        for v in [sidebar, topLine, overlay] { v.sizingOptions = []; v.safeAreaRegions = [] }
        overlay.isHidden = true; browser.isHidden = true
        terminals.wantsLayer = true; edge.wantsLayer = true
        for v in [terminals, browser, overlay, topLine, sidebar, edge, grip] as [NSView] { addSubview(v) }
        grip.onDrag = { [weak self] x in guard let self else { return }; self.model.settings.sidebarWidth = min(420, max(200, x)); needsLayout = true }
        grip.onEnd = { [weak self] in self?.resizeHidden() }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    private var sidebarWidth: Double { model.settings.hidesSidebar ? 0 : min(model.settings.sidebarWidth, bounds.width - 300) }
    private var area: NSRect { NSRect(x: sidebarWidth, y: Size.topLine, width: max(0, bounds.width - sidebarWidth), height: max(0, bounds.height - Size.topLine)) }
    /// What a terminal that fills the window gets.
    var terminalSize: NSSize { PaneView.terminalFrame(in: area.size, hasHeader: false).size }
    /// What this one gets, next to others or not.
    func size(for id: String) -> NSSize {
        let panes = model.panes
        guard panes.count > 1, let i = panes.firstIndex(of: id) else { return terminalSize }
        return PaneView.terminalFrame(in: pane(i, of: panes.count).size, hasHeader: true).size
    }
    private func pane(_ i: Int, of count: Int) -> NSRect {
        let width = ((area.width - Double(count - 1)) / Double(count)).rounded(.down), x = Double(i) * (width + 1)
        return NSRect(x: x, y: 0, width: i == count - 1 ? area.width - x : width, height: area.height)
    }

    override func layout() {
        super.layout()
        let w = sidebarWidth
        sidebar.frame = NSRect(x: 0, y: 0, width: w, height: bounds.height); sidebar.isHidden = w == 0
        edge.frame = NSRect(x: w - 1, y: 0, width: 1, height: bounds.height); edge.isHidden = w == 0
        grip.frame = NSRect(x: w - 4, y: Size.topLine, width: 8, height: bounds.height - Size.topLine); grip.isHidden = w == 0
        topLine.frame = NSRect(x: w, y: 0, width: bounds.width - w, height: Size.topLine)
        terminals.frame = area; browser.frame = area
        overlay.frame = area
        placePanes()
    }

    func showPanel() { overlay.isHidden = model.panel == nil; needsLayout = true }

    /// Brings the right terminals on screen.
    func arrange() {
        // A database takes the place of the terminals. They go on behind it.
        let wanted = model.showsDatabase ? [] : model.panes
        browser.show(model.databases.shown); browser.isHidden = !model.showsDatabase; terminals.isHidden = model.showsDatabase
        for id in shown where !wanted.contains(id) { paneViews[id]?.removeFromSuperview(); paneViews[id] = nil }
        for id in wanted {
            guard let c = model.controllers[id] else { continue }
            let pane = paneViews[id] ?? PaneView(controller: c, model: model)
            paneViews[id] = pane
            if pane.superview !== terminals { terminals.addSubview(pane) }
            pane.hasHeader = wanted.count > 1
        }
        shown = wanted
        let isVisible = window?.occlusionState.contains(.visible) ?? false
        needsLayout = true; layoutSubtreeIfNeeded()
        for (id, c) in model.controllers { c.view.isShown = isVisible && wanted.contains(id) }
        applyTheme()
    }

    private func placePanes() {
        let panes = shown.compactMap { paneViews[$0] }
        for (i, view) in panes.enumerated() { view.frame = pane(i, of: panes.count); view.needsLayout = true }
    }

    /// Terminals out of sight get the new size once, when the dragging is over.
    func resizeHidden() { let size = terminalSize; for (id, c) in model.controllers where !shown.contains(id) { c.view.setFrameSize(size) } }

    func applyTheme() {
        let theme = model.theme
        layer?.backgroundColor = theme.hairline.ns.cgColor
        terminals.layer?.backgroundColor = theme.hairline.ns.cgColor
        edge.layer?.backgroundColor = theme.hairline.ns.cgColor
        paneViews.values.forEach { $0.layer?.backgroundColor = theme.terminal.ns.cgColor }
    }

    /// The thin strip that changes the sidebar's width.
    final class Grip: NSView {
        var onDrag: (Double) -> Void = { _ in }, onEnd: () -> Void = {}
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDragged(with event: NSEvent) { if let s = superview { onDrag(s.convert(event.locationInWindow, from: nil).x) } }
        override func mouseUp(with event: NSEvent) { onEnd() }
        override func mouseDown(with event: NSEvent) {}
    }
}

/// A terminal with some air around it and, next to others, its name on top.
@MainActor final class PaneView: NSView {
    private let controller: TerminalController, header: NSHostingView<AnyView>
    static let headerHeight = 28.0
    var hasHeader = false { didSet { header.isHidden = !hasHeader; needsLayout = true } }

    init(controller: TerminalController, model: Model) {
        self.controller = controller
        header = NSHostingView(rootView: AnyView(PaneHeader(model: model, id: controller.id)))
        super.init(frame: .zero)
        wantsLayer = true; layer?.backgroundColor = model.theme.terminal.ns.cgColor
        header.sizingOptions = []; header.safeAreaRegions = []; header.isHidden = true
        addSubview(controller.view); addSubview(header)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    static func terminalFrame(in size: NSSize, hasHeader: Bool) -> NSRect {
        let i = Size.terminalInset, top = hasHeader ? headerHeight : i.top
        return NSRect(x: i.left, y: top, width: max(40, size.width - i.left - i.right), height: max(40, size.height - top - i.bottom))
    }
    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        controller.view.frame = Self.terminalFrame(in: bounds.size, hasHeader: hasHeader)
    }
    /// A click on the air around the text means the terminal too.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(controller.view) }
}

struct PaneHeader: View {
    let model: Model, id: String
    var body: some View {
        let theme = model.theme, isFocused = model.workspace.selected == id
        HStack(spacing: 7) {
            if let t = model.workspace[id] {
                Mark(t)
                let isCareful = model.databases.isCareful(t) || (t.place.isCareful && model.name(t) == t.place.title)
                Text(model.name(t)).font(.system(size: 12, weight: isFocused ? .medium : .regular)).foregroundStyle(isCareful ? theme.error.color : isFocused ? theme.text.color : theme.muted.color).lineLimit(1).layoutPriority(1)
                if case .machine(let name) = t.place, model.name(t) != name { Text(name).font(.system(size: 12)).foregroundStyle(t.place.isCareful ? theme.error.color : theme.muted.color).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Button { model.separate(id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }.buttonStyle(QuietButton()).help("Show on its own. It keeps running.")
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.theme, theme)
    }
}
