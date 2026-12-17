import AppKit
import Carbon.HIToolbox
import LingerCore
import SwiftUI

/// One shortcut that works in every app. Uses the one system call for this that needs no permission.
@MainActor final class GlobalKey {
    private var key: EventHotKeyRef?, handler: EventHandlerRef?
    private let code: Int, flags: Int
    private let action: () -> Void

    init(code: Int, flags: Int, action: @escaping () -> Void) {
        self.code = code; self.flags = flags; self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let me = Unmanaged<GlobalKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { me.action() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    var isOn: Bool {
        get { key != nil }
        set {
            if newValue, key == nil { RegisterEventHotKey(UInt32(code), UInt32(flags), EventHotKeyID(signature: 0x4C4E_4752, id: 1), GetApplicationEventTarget(), 0, &key) }   // "LNGR"
            else if !newValue, let old = key { UnregisterEventHotKey(old); key = nil }
        }
    }
}

/// A small window that takes the keyboard without making Linger the active app, so the app below gets it back afterwards.
final class QuickPanel: NSPanel {
    var onKey: (NSEvent) -> Bool = { _ in false }
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) { if event.type == .keyDown, onKey(event) { return }; super.sendEvent(event) }
}

/// The terminal for one command. It is gone when you leave it, unless you keep it.
@MainActor final class QuickTerminal: NSObject, NSWindowDelegate {
    private let model: Model
    let panel: QuickPanel
    private let content = Content(), header: NSHostingView<AnyView>
    private var expiry: Timer?
    private static let headerHeight = 36.0
    /// Out of sight and unused for this long, it is thrown away.
    static var lifetime = 600.0

    private final class Content: NSView { override var isFlipped: Bool { true }; var onLayout: () -> Void = {}; override func layout() { super.layout(); onLayout() } }

    init(model: Model) {
        self.model = model
        header = NSHostingView(rootView: AnyView(QuickHeader(model: model)))
        panel = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 380), styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.title = "Quick Terminal"; panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(kind)?.isHidden = true }
        panel.level = .floating; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false; panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentMinSize = NSSize(width: 420, height: 160)
        panel.delegate = self; panel.contentView = content
        panel.onKey = { [weak self] in self?.handle($0) ?? false }
        content.wantsLayer = true
        header.sizingOptions = []; header.safeAreaRegions = []; content.addSubview(header)
        content.onLayout = { [weak self] in self?.place() }
        model.onQuick = { [weak self] in self?.follow() }
        model.isQuickInFront = { [weak self] in self?.panel.isKeyWindow == true }
        model.showQuick = { [weak self] in self?.show() }
    }

    private var controller: TerminalController? { model.workspace.quick.flatMap { model.controllers[$0.id] } }

    func toggle() { if panel.isVisible, panel.isKeyWindow { hide() } else { show() } }

    func show() {
        expiry?.invalidate(); expiry = nil
        if !panel.isVisible {
            let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
            panel.setFrameOrigin(NSPoint(x: (screen.midX - panel.frame.width / 2).rounded(), y: (screen.maxY - screen.height * 0.16 - panel.frame.height).rounded()))
        }
        let c = fill()
        panel.makeKeyAndOrderFront(nil)
        c.view.isShown = true
        panel.makeFirstResponder(c.view)
    }

    /// Puts the terminal into the window, a new one or the one from a moment ago.
    @discardableResult func fill() -> TerminalController {
        let c = model.openQuick(size: terminalFrame.size)
        if c.view.superview !== content { content.subviews.filter { $0 is EngineView }.forEach { $0.removeFromSuperview() }; content.addSubview(c.view) }
        applyTheme(); content.needsLayout = true; content.layoutSubtreeIfNeeded()
        return c
    }

    func hide() {
        panel.orderOut(nil)
        controller?.view.isShown = false
        guard model.workspace.quick != nil else { return }
        expiry?.invalidate()
        expiry = Timer.scheduledTimer(withTimeInterval: Self.lifetime, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.expire() } }
    }

    /// Something that still runs is never thrown away. It moves into the list instead.
    private func expire() { if model.workspace.quick?.isWorthKeeping == true { model.keepQuick(select: false) } else { model.throwQuickAway() } }

    /// ⌘W and Esc.
    func close() { hide(); expire() }

    /// The quick terminal was kept, thrown away, or ended by itself.
    private func follow() { if model.workspace.quick == nil { expiry?.invalidate(); expiry = nil; if panel.isVisible { panel.orderOut(nil) } } }

    private var terminalFrame: NSRect { let b = content.bounds.isEmpty ? NSRect(x: 0, y: 0, width: 760, height: 380) : content.bounds; return NSRect(x: 14, y: Self.headerHeight + 4, width: max(40, b.width - 18), height: max(40, b.height - Self.headerHeight - 12)) }
    private func place() {
        header.frame = NSRect(x: 0, y: 0, width: content.bounds.width, height: Self.headerHeight)
        controller?.view.frame = terminalFrame
    }
    func applyTheme() {
        panel.appearance = NSAppearance(named: model.theme.isDark ? .darkAqua : .aqua)
        panel.backgroundColor = model.theme.terminal.ns
        content.layer?.backgroundColor = model.theme.terminal.ns.cgColor
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let c = controller else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Keys in the search bar belong to it.
        guard panel.firstResponder === c.view || flags == .command else { return false }
        if model.suggestionKey(event, in: c) { return true }
        // Esc belongs to the program inside, but at an empty prompt there is nothing to escape from.
        if event.keyCode == 53, flags.isEmpty, c.isAtPrompt || c.isFresh, c.view.promptInput()?.text.isEmpty ?? true { close(); return true }
        if event.keyCode == 36, flags == .command { model.keepQuick(select: true); return true }
        if flags == .command, event.charactersIgnoringModifiers == "w" { close(); return true }
        return panel.firstResponder === c.view && c.editingKey(event)
    }

    func windowDidBecomeKey(_ notification: Notification) { model.look(); model.refreshLine() }
    func windowDidResignKey(_ notification: Notification) { if panel.isVisible, panel.attachedSheet == nil { hide() }; model.refreshLine() }
}

private struct QuickHeader: View {
    let model: Model
    var body: some View {
        let theme = model.theme
        HStack(spacing: 8) {
            if let t = model.workspace.quick {
                Mark(t)
                Text("Quick Terminal").font(.system(size: 12, weight: .medium)).foregroundStyle(theme.text.color)
                Text(t.activity == .atPrompt ? shortPath(t.folder ?? model.home, home: model.home) : model.sentence(t)).font(.system(size: 12)).foregroundStyle(theme.muted.color).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Keep") { model.keepQuick(select: true) }.buttonStyle(WordButton()).help("Move it into the list (⌘↩)")
            Button { if let id = model.workspace.quick?.id { model.askToClose(id) } } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }.buttonStyle(QuietButton()).help("Throw it away (Esc)")
        }
        .padding(.leading, 12).padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.theme, theme)
    }
}
