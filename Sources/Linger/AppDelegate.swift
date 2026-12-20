import AppKit
import Carbon.HIToolbox
import LingerCore
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var model: Model!
    private(set) var main: MainWindowController!
    private(set) var quick: QuickTerminal!
    private var quickKey: GlobalKey!
    private var settingsWindow: NSWindow?
    #if DEBUG
    private var control: Control?
    #endif
    private var watchers: [Any] = []
    /// Quitting has been asked about, or isn't up to anyone.
    private var isEnding = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let folders = Folders()
        // Two copies would overwrite each other's list of terminals.
        guard isOnlyCopy(folders) else {
            NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").first { $0.processIdentifier != getpid() }?.activate()
            exit(0)
        }
        model = Model(folders: folders)
        NSApp.mainMenu = Menus.make(self)
        main = MainWindowController(model: model)
        do { try model.start() } catch {
            let alert = NSAlert(); alert.messageText = "Linger can't set up its folder."; alert.informativeText = "It needs to write to \(model.folders.dot.path). \(error.localizedDescription)"
            alert.runModal(); NSApp.terminate(nil); return
        }
        quick = QuickTerminal(model: model)
        quickKey = GlobalKey(code: kVK_Space, flags: controlKey | optionKey) { [weak self] in self?.quick.toggle() }
        quickKey.isOn = model.settings.quickShortcut
        model.onQuickShortcut = { [weak self] in guard let self else { return }; quickKey.isOn = model.settings.quickShortcut }
        main.show()
        if !model.settings.isWelcomed { model.panel = .welcome }
        NSApp.activate()
        #if DEBUG
        if let socket = ProcessInfo.processInfo.environment["LINGER_CONTROL"] { control = Control(socket, app: self) }
        #endif
        watchers.append(DistributedNotificationCenter.default().addObserver(forName: .init("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.model.refreshTheme() } })
        watchNumbers(); watchForEnd()
    }

    /// Whether a signal ends it without a question. What isn't saved in a database is worth one, but whoever says it twice means it.
    func endsAtOnce() -> Bool {
        defer { signalledAt = Date() }
        if Date().timeIntervalSince(signalledAt) < 5 { return true }
        model?.databases.finishWriting(); return model?.databases.unfinished.isEmpty != false
    }
    private var signalledAt = Date.distantPast
    /// An installer, or the Mac itself, ends programs with a signal. It counts as Quit, so everything is saved.
    private func watchForEnd() {
        for number in [SIGTERM, SIGHUP, SIGINT] {
            signal(number) { _ in }   // Not SIG_IGN, which the shells would inherit.
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in if let self { isEnding = isEnding || endsAtOnce() }; NSApp.terminate(nil) }
            source.resume(); watchers.append(source)
        }
    }

    /// The lock goes away with the app, however that ends.
    private func isOnlyCopy(_ folders: Folders) -> Bool {
        try? FileManager.default.createDirectory(at: folders.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(folders.support.appendingPathComponent("lock").path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        return lock >= 0 || errno != EWOULDBLOCK
    }

    /// Holding ⌘ for a moment shows the number that goes to each terminal.
    private func watchNumbers() {
        var wait: DispatchWorkItem?
        watchers.append(NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self else { return event }
            wait?.cancel(); wait = nil
            if event.type == .flagsChanged, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                let work = DispatchWorkItem { if NSApp.isActive { self.model.showsNumbers = true } }
                wait = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            } else if model.showsNumbers { model.showsNumbers = false }
            return event
        } as Any)
    }

    func applicationDidBecomeActive(_ notification: Notification) { model?.look(); model?.refreshLine(); model?.machines?.refresh(); model?.databases.refresh() }
    /// ⌘Tab: the key is let go somewhere else.
    func applicationDidResignActive(_ notification: Notification) { if model?.showsNumbers == true { model.showsNumbers = false } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { main.show(); return true }
    /// What quitting would end, in words. Nil when everything goes on without the app.
    func lostByQuitting() -> String? {
        model.databases.finishWriting()
        let lost = model.lostByQuitting, open = model.databases.lost(with: model.databases.unfinished)
        let names = lost.first.map { first in lost.count == 1 ? "“\(model.name(first))” is an ordinary login on \(first.place.title), so what runs in it will be stopped." : "\(lost.map { "“\(model.name($0))”" }.formatted(.list(type: .and))) are ordinary logins, so what runs in them will be stopped." }
        let all = [open, names].compactMap(\.self); return all.isEmpty ? nil : all.joined(separator: " ")
    }
    /// Terminals go on without the app. Only an ordinary login on a machine ends with it, so that is the one thing to ask about. The Mac itself is never kept waiting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isEnding, model != nil, NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) == nil, let why = lostByQuitting() else { return .terminateNow }
        main.show()
        model.ask("Quit Linger?", why + " Everything else goes on.", "Quit", true) { [weak self] in if $0 { self?.isEnding = true; NSApp.terminate(nil) } }
        return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { model?.quit() }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("New Terminal", #selector(newAtHome)), ("Quick Terminal", #selector(quickTerminal))] { let i = NSMenuItem(title: title, action: action, keyEquivalent: ""); i.target = self; menu.addItem(i) }
        return menu
    }

    // MARK: Menu commands

    @objc func quickTerminal() { quick.toggle() }
    @objc func palette() { main.show(); model.showPalette() }
    @objc func overview() { main.show(); model.showOverview() }
    /// The same key in a database: to the line with the statement.
    @objc func compose() { if model.frontBrowser != nil { if model.panel != nil { model.putAway() }; main.browserView.focusField(); return }; main.show(); if model.panel == .composer { model.putAway() } else { model.compose() } }
    @objc func showWelcome() { main.show(); model.panel = .welcome }
    @objc func showPhone() { main.show(); model.panel = .phone }

    @objc func showSettings() {
        let window = settingsWindow ?? {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            w.title = "Settings"; w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false; w.center()
            settingsWindow = w
            return w
        }()
        window.appearance = NSAppearance(named: model.theme.isDark ? .darkAqua : .aqua)
        window.makeKeyAndOrderFront(nil); NSApp.activate()
    }

    @objc func newTerminal() { main.show(); model.newHere() }
    @objc func newAtHome() { main.show(); model.open(.mac) }
    @objc func newBeside() { main.show(); model.newBeside() }
    @objc func closeTerminal() { if model.isQuickInFront() { quick.close() } else if NSApp.keyWindow === main.window { model.closeFront() } else { NSApp.keyWindow?.performClose(nil) } }
    @objc func reopenTerminal() { main.show(); model.reopenClosed() }
    @objc func renameTerminal() { main.show(); if let id = model.workspace.selected { model.startRenaming(id) } }
    @objc func clearTerminal() { model.frontController?.clear() }
    @objc func find() { if model.frontBrowser != nil { if model.panel != nil { model.putAway() }; main.browserView.focusSearch() } else { model.frontController?.find() } }
    @objc func findEverywhere() { main.show(); model.showSeen() }
    @objc func findNext() { model.frontController?.findNext() }
    @objc func findPrevious() { model.frontController?.findNext(back: true) }
    @objc func jump() { let start = model.front; main.show(); model.jump(from: start) }
    @objc func showQuestion() { main.show(); model.toggleQuestion() }
    @objc func answerNumber(_ item: NSMenuItem) { if NSApp.currentEvent.map({ $0.type == .keyDown && $0.isARepeat }) != true { model.answer(number: item.tag) } }
    @objc func nextTerminal() { main.show(); if model.showsDatabase { model.databases.browse(step: 1) } else { model.select(step: 1) } }
    @objc func goRight() { main.show(); model.go(beside: 1) }
    @objc func goLeft() { main.show(); model.go(beside: -1) }
    @objc func previousTerminal() { main.show(); if model.showsDatabase { model.databases.browse(step: -1) } else { model.select(step: -1) } }
    @objc func selectNumber(_ item: NSMenuItem) { main.show(); model.select(number: item.tag) }
    @objc func toggleSidebar() { model.settings.hidesSidebar.toggle() }
    @objc func bigger() { model.settings.fontSize = model.settings.usableFontSize + 1 }
    @objc func smaller() { model.settings.fontSize = model.settings.usableFontSize - 1 }
    @objc func usualSize() { model.settings.fontSize = Preferences().fontSize }
    @objc func chooseTheme(_ item: NSMenuItem) { if let id = item.representedObject as? String { model.settings.theme = id } }
    @objc func showMain() { main.show() }
    @objc func showDatabases() { main.show(); if model.panel != nil { model.putAway() }; if model.tab == .databases { model.tab = .terminals } else { model.settings.hidesSidebar = model.settings.hidesSidebar && model.databases.shown != nil; model.tab = .databases } }
    @objc func goBack() { model.frontBrowser?.goBack() }
    @objc func goForward() { model.frontBrowser?.goForward() }
    @objc func reloadRows() { model.frontBrowser?.reload() }
    @objc func databaseOverview() { model.frontBrowser?.showOverview() }
    @objc func toggleDetails() { model.frontBrowser?.showsDetails.toggle() }
    @objc func toggleStructure() { model.frontBrowser?.page.showsStructure.toggle() }
    @objc func saveRows() { model.frontBrowser?.askWhereToSave() }
    @objc func saveChanges() { if model.panel == nil, NSApp.currentEvent.map({ $0.type == .keyDown && $0.isARepeat }) != true { main.browserView.saveChanges() } }
    @objc func databaseInTerminal() { if let d = model.frontBrowser?.database { model.databases.open(d) } }
    /// For the tests, in which nothing is launched.
    func use(_ model: Model, _ main: MainWindowController) { self.model = model; self.main = main }
    func leaveFullScreen() { if main.window.styleMask.contains(.fullScreen) { main.window.toggleFullScreen(nil) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let b = model.frontBrowser
        switch item.action {
        // One key does one thing in terminals and another in a database. Two items with the same key would get in each other's way.
        case #selector(compose): item.title = b == nil ? "Line Up a Message…" : "Write SQL"; return true
        case #selector(find): item.title = b == nil ? "Find…" : "Search Rows"; return b.map { $0.page.look != nil } ?? true
        case #selector(clearTerminal), #selector(findNext), #selector(findPrevious): return b == nil
        case #selector(closeTerminal): item.title = b == nil ? "Close Terminal" : "Back to the Terminals"; return true
        case #selector(nextTerminal): item.title = b == nil ? "Next Terminal" : "Next Database"; return true
        case #selector(previousTerminal): item.title = b == nil ? "Previous Terminal" : "Previous Database"; return true
        case #selector(showDatabases): item.title = model.tab == .databases ? "Back to the Terminals" : "Databases"; return true
        case #selector(goBack): return b?.canGoBack == true
        case #selector(goForward): return b?.canGoForward == true
        case #selector(reloadRows): return b.map { !$0.page.sql.isEmpty && !$0.page.isOnce } ?? false
        case #selector(databaseOverview): return b?.phase == .open
        case #selector(databaseInTerminal): return b?.database != nil
        case #selector(toggleDetails): item.title = b?.showsDetails == true ? "Hide Details" : "Show Details"; return b.map { !$0.page.sql.isEmpty && !$0.page.showsStructure } ?? false
        case #selector(toggleStructure): item.title = b?.page.showsStructure == true ? "Show Rows" : "Show Structure"; return b?.page.look != nil
        case #selector(saveRows): return b.map { !$0.page.sql.isEmpty && !$0.page.isOnce && $0.saving == nil } ?? false
        // What lies over the rows, such as a form, has something else to save.
        case #selector(saveChanges): return b != nil && model.panel == nil && main.browserView.hasChanges
        case #selector(reopenTerminal): return !model.workspace.closed.isEmpty
        case #selector(showQuestion): if case .needsYou = model.line { return true } else { return false }
        case #selector(answerNumber):
            guard case .needsYou(let t, let q, _, _) = model.line, q.quick.indices.contains(item.tag - 1) else { item.title = "Answer \(item.tag)"; return false }
            item.title = "Answer “\(q.quick[item.tag - 1].label.prefix(30))” to \(model.name(t).prefix(30))"; return true
        case #selector(selectNumber): return item.tag == 9 || item.tag <= model.workspace.terminals.count
        case #selector(goRight), #selector(goLeft): return model.panes.count > 1
        case #selector(toggleSidebar): item.title = model.settings.hidesSidebar ? "Show Sidebar" : "Hide Sidebar"; return true
        case #selector(chooseTheme): item.state = item.representedObject as? String == model.settings.theme ? .on : .off; return true
        default: return true
        }
    }
}

extension Model {
    /// The terminal with the keyboard, which can be the quick one.
    var frontController: TerminalController? { isQuickInFront() ? workspace.quick.flatMap { controllers[$0.id] } : showsDatabase ? nil : selectedController }
    /// The database in front, when there is one and nothing lies over it.
    var frontBrowser: Browser? { isQuickInFront() || !showsDatabase ? nil : databases.shown }

    /// ⌘W in the main window: the marked one in the overview, anything else that lies over the terminals, or the terminal itself.
    func closeFront() {
        switch panel {
        case nil: if showsDatabase { tab = .terminals } else if let id = workspace.selected { askToClose(id) }
        case .overview?: if let id = card { askToClose(id) }
        case .welcome?: settings.isWelcomed = true; putAway()
        default: putAway()
        }
    }

    /// Closes at once when nothing is going on, and asks otherwise.
    func askToClose(_ id: String) {
        guard let t = workspace[id] else { return }
        guard let why = lostByClosing(t) else { close(id); return }
        let quick = isQuick(id)
        ask(quick ? "Throw the quick terminal away?" : "Close “\(name(t))”?", why, quick ? "Throw Away" : "Close", false) { [weak self] in if $0 { self?.close(id) } else if !quick { self?.focusTerminal() } }
    }

    /// What would be stopped or lost by closing it. Nil when nothing would.
    func lostByClosing(_ t: TerminalRecord) -> String? {
        if t.database != nil, !away.contains(t.id), let c = controllers[t.id], !psqlWaits(c.view.lineBeforeCursor) { return "Something is still running there, or half-written." }
        return t.closingEnds ?? (controllers[t.id]?.isBusyLogin == true ? "This is an ordinary login, so whatever runs in it will be stopped." : nil)
    }

    /// Terminals in which something would be stopped by quitting.
    var lostByQuitting: [TerminalRecord] { workspace.terminals.filter { controllers[$0.id]?.isBusyLogin == true } }

    func showBeside(_ id: String) {
        guard let here = workspace.selected, here != id else { return }
        if panes.contains(id) { select(id); return }
        workspaceBeside(panes.count > 1 ? Array(panes.prefix(2)) + [id] : [here, id])
    }
}

extension TerminalController {
    /// An empty screen with the prompt on top, and nothing to scroll back to.
    func clear() { view.clearScrollback(); view.send(txt: "\u{c}") }

    func find() { view.window?.makeFirstResponder(view); findAction(.showFindInterface) }
    /// The next one is an older one, because it begins with the newest. The keyboard stays where it is, which is in the bar with the searched words.
    func findNext(back: Bool = false) { findAction(back ? .nextMatch : .previousMatch) }
    private func findAction(_ action: NSTextFinder.Action) { let item = NSMenuItem(); item.tag = action.rawValue; view.performFindPanelAction(item) }
    /// Goes to the newest place with these words, without the bar.
    @discardableResult func mark(_ words: String) -> Bool { let isThere = view.findPrevious(words); view.clearSearchHighlights(); return isThere }
}
