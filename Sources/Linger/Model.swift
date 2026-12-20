import AppKit
import LingerCore
import SwiftUI

/// Everything the app knows, and everything it can do.
@MainActor @Observable final class Model {
    enum Tab: String, CaseIterable { case terminals = "Terminals", chats = "Chats", databases = "Databases" }

    private(set) var workspace: Workspace
    var settings: Preferences { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }
    private(set) var theme: Theme
    private(set) var line = Attention.Line.calm
    private var names: [String: String] = [:]
    var tab = Tab.terminals {
        didSet {
            guard tab != oldValue else { return }
            if tab == .terminals { chats.closeUp() }
            // A database lies over the terminals only while its tab is open.
            if databases.shown != nil, tab == .databases || oldValue == .databases { onArrange(); look(); refreshLine() }
            if tab == .terminals || showsDatabase { focusTerminal() }; seesDatabase()
        }
    }
    /// The window shows a database, and the terminals are behind it.
    var showsDatabase: Bool { tab == .databases && databases.shown != nil }
    /// Short words about one terminal, such as why it could not be opened.
    var notices: [String: Notice] = [:]
    /// Why the machine in front is slow, while it is.
    var slow: Slow?
    /// A program in this terminal has just put something on the clipboard. Said for a moment.
    private(set) var hasCopied: String?
    func copied(in id: String) {
        hasCopied = id; copies += 1; let now = copies
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if let self, copies == now { hasCopied = nil } }
    }
    @ObservationIgnored private var copies = 0
    var renaming: String?
    /// What lies over the terminals right now.
    var panel: Panel? { didSet { if panel != oldValue { if panel != .question { writing = nil }; onPanel(); if oldValue == .seen { memory.close() }; if panel == nil { seesDatabase() } } } }
    /// The database in the window has come into view again.
    func seesDatabase() { if showsDatabase { databases.shown?.isSeenAgain() } }
    /// In the question: the answer the keyboard is on, and the one being written.
    var pointed = 0
    var writing: Int? { didSet { if writing == nil, oldValue != nil { isQuestionGone = false; refreshLine() } } }
    /// Own words for a question. They stay until they are sent, also when the question is put away in between.
    var words: [String: String] = [:]
    /// The question someone is writing an answer to isn't asked any more, or nobody can be told now. It stays in view until the writing is done.
    private(set) var isQuestionGone = false
    /// The question has been in view long enough to be read. A click or a key meant for something else must not answer one that has just come up.
    private(set) var isArmed = false
    /// In ⌘K: what has been typed, what fits, and which one Return takes.
    var query = "" { didSet { if query != oldValue { find() } } }
    var found: [Destination] = []
    var chosen = 0
    /// In the overview: the card Return opens, and how many fit next to each other.
    var card: String?
    @ObservationIgnored var columns = 1
    /// Who the message being written is for.
    var composing: String?
    /// Given a moment ago, so that nothing can be clicked twice.
    private(set) var answered: Question?
    /// Moves on every few seconds, so "3m ago" stays true.
    private(set) var now = Date()
    /// All machines in your SSH settings: those that are new, and then the most used first.
    /// Phones that may use the terminals.
    @ObservationIgnored var phone: PhoneHub?
    var machineNames: [String] = []
    /// Added lately, and not opened yet.
    var newMachines: Set<String> = []
    var showsAllMachines = false
    /// Terminals without a connection to their machine right now.
    private(set) var away: Set<String> = [] { didSet { if away != oldValue { attention.away = away; refreshLine() } } }
    var isFullScreen = false
    /// ⌘ has been held for a moment: rows show their numbers.
    var showsNumbers = false

    @ObservationIgnored let folders: Folders
    @ObservationIgnored let home: String
    @ObservationIgnored let ssh: String
    @ObservationIgnored let secret: Secret
    @ObservationIgnored let environment: [String: String]
    @ObservationIgnored let shellPath: String
    @ObservationIgnored private(set) var keeper: Keeper!
    @ObservationIgnored private(set) var machines: Machines!
    @ObservationIgnored private(set) var controllers: [String: TerminalController] = [:]
    @ObservationIgnored var attention = Attention()
    @ObservationIgnored private let workspaceFile: JSONFile<Workspace>
    @ObservationIgnored private let settingsFile: JSONFile<Preferences>
    @ObservationIgnored private var saving: DispatchWorkItem?
    @ObservationIgnored private var lineTimer: Timer?
    @ObservationIgnored private var arming: DispatchWorkItem?

    /// The window shows other terminals, or the same ones differently.
    @ObservationIgnored var onArrange: () -> Void = {}
    @ObservationIgnored var onTheme: () -> Void = {}
    @ObservationIgnored var onPanel: () -> Void = {}
    @ObservationIgnored var showWindow: () -> Void = {}
    /// A question in a window: title, text, the word for yes, whether that is risky, and what to do with the answer.
    @ObservationIgnored var ask: @MainActor (String, String, String?, Bool, @escaping @MainActor (Bool) -> Void) -> Void = { askPerson($0, $1, $2, isRisky: $3, then: $4) }
    /// Opens a link in the browser.
    @ObservationIgnored var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored private(set) var alerts: Alerts!
    @ObservationIgnored private(set) var knowledge: Knowledge!
    @ObservationIgnored private(set) var suggestions: SuggestionBox!
    // The window looks at these before everything has started.
    @ObservationIgnored private(set) lazy var chats = Chats(model: self)
    @ObservationIgnored private(set) lazy var databases = Databases(model: self)
    @ObservationIgnored private(set) lazy var memory = Memory(model: self)
    @ObservationIgnored private(set) lazy var tunnels = Tunnels(model: self)
    @ObservationIgnored private(set) lazy var pulses = Pulses(model: self)
    /// Terminals by when they were last used, the latest first.
    @ObservationIgnored private(set) var recent: [String] = []
    @ObservationIgnored var delivering: Set<String> = []
    @ObservationIgnored var pointerPlace = NSPoint.zero
    /// The quick terminal was kept, thrown away or has ended.
    @ObservationIgnored var onQuick: () -> Void = {}
    @ObservationIgnored var onQuickShortcut: () -> Void = {}
    @ObservationIgnored var isQuickInFront: () -> Bool = { false }
    @ObservationIgnored var showQuick: () -> Void = {}
    func isQuick(_ id: String) -> Bool { workspace.quick?.id == id }
    @ObservationIgnored var focusTerminal: () -> Void = {}
    /// The room a terminal has, for those that start out of sight.
    /// What a terminal will get in the window. It starts with that, because what it showed before comes back in lines of that length.
    @ObservationIgnored var terminalSize: (_ id: String) -> NSSize = { _ in NSSize(width: 900, height: 600) }
    @ObservationIgnored var isWindowInFront: () -> Bool = { false }

    /// The rest is for tests, which have a home of their own.
    init(folders: Folders, home: String = FileManager.default.homeDirectoryForCurrentUser.path, environment app: [String: String] = ProcessInfo.processInfo.environment, ssh: String = "/usr/bin/ssh") {
        self.folders = folders; self.home = home; self.ssh = ssh
        workspaceFile = JSONFile(folders.support.appendingPathComponent("terminals.json"), empty: Workspace())
        settingsFile = JSONFile(folders.support.appendingPathComponent("settings.json"), empty: Preferences())
        workspace = workspaceFile.load()
        let settings = settingsFile.load()
        self.settings = settings
        theme = settings.theme(macIsDark: NSApp.isDark)
        secret = Secret.kept(in: folders.support.appendingPathComponent("secret"))
        let locale = Locale.current
        environment = loginEnvironment(from: app, language: locale.language.languageCode?.identifier, region: locale.region?.identifier)
        shellPath = getpwuid(getuid()).flatMap { String(cString: $0.pointee.pw_shell) }.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.now = Date() } }
    }

    // MARK: Starting and stopping

    func start(with ready: Keeper? = nil) throws {
        keeper = try ready ?? Keeper.install(from: Bundle.main.resourceURL!, into: folders)
        machines = Machines(model: self); machines.start()
        knowledge = Knowledge(model: self); knowledge.start()
        chats.refreshSoon()
        suggestions = SuggestionBox(model: self); knowledge.onNews = { [weak self] in self?.suggestions.lookAgain() }
        alerts = Alerts(model: self)
        var running = keeper.running()
        // The app didn't end properly. Work in the quick terminal isn't lost for that.
        if let quick = workspace.quick {
            if quick.isWorthKeeping, running.contains(where: { $0.id == quick.id }) { workspace.keepQuick() } else { keeper.end(quick.id); running.removeAll { $0.id == quick.id }; workspace.quick = nil }
        }
        let lost = workspace.bringTogether(with: running, now: Date())
        for id in lost { if let t = workspace[id], t.database == nil { wasLost(t) } }
        if workspace.terminals.isEmpty { open(.mac) } else {
            if workspace.selected.flatMap({ workspace[$0] }) == nil { workspace.selected = workspace.inOrder.first?.id }
            // The one you see first, the others right after.
            let order = workspace.inOrder.map(\.id), selected = workspace.selected
            for id in order.filter({ $0 == selected }) + order.filter({ $0 != selected }) { controller(for: id).start(isRunning: running.contains { $0.id == id }) }
        }
        tunnels.tidyUp(keeping: Set(workspace.terminals.compactMap(\.port)))
        _ = memory   // It throws away what is too old.
        let ours = Set(workspace.terminals.map(\.id))
        DispatchQueue.global(qos: .utility).async { [keeper] in keeper?.tidyUp(keeping: ours) }
        machines.tidyUp(keeping: ours); pulses.start()
        phone = PhoneHub(model: self, folders: folders, files: PhoneHub.files ?? Bundle.main.resourceURL?.appendingPathComponent("phone") ?? folders.support)
        phone?.start()
        changed(); onArrange()
    }

    /// The Mac was restarted: the terminal opens again in its folder, and what ran in it is offered again.
    private func wasLost(_ t: TerminalRecord) {
        if t.isChat { notices[t.id] = Notice("This Mac was restarted.\(t.waiting("for Claude"))", t.chat.map { .resume($0) } ?? .none) }
        else if let command = t.command, t.activity == .running { notices[t.id] = Notice("This Mac was restarted while \(plain(command, limit: 60)) was running.", t.isCommandWhole ? .runAgain(command) : .none) }
        workspace.change(t.id) { $0.take(.shell(.at(folder: t.folder ?? home, branch: t.branch)), now: Date(), isSeen: true) }
    }

    func saveNow() {
        saving?.cancel(); saving = nil
        try? workspaceFile.save(workspace); try? settingsFile.save(settings)
    }
    private func saveSoon() {
        guard saving == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saving = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    func quit() {
        phone?.goodbye(.quit); phone?.stop(.quit)
        if let q = workspace.quick { if q.isWorthKeeping { workspace.keepQuick() } else { workspace.quick = nil; keeper.end(q.id, within: 0.5) } }
        saveNow(); knowledge.saveNow(); controllers.values.forEach { $0.leave() }; databases.leaveAll(); tunnels.leave(); pulses.stop()
    }

    /// Changes what is known about a terminal, and everything that shows it.
    func change(_ id: String, _ body: (inout TerminalRecord) -> Void) { workspace.change(id, body); changed() }

    // MARK: Terminals

    func record(_ id: String) -> TerminalRecord? { workspace[id] }

    func controller(for id: String, size: NSSize? = nil) -> TerminalController {
        if let c = controllers[id] { return c }
        let c = TerminalController(id: id, model: self, size: size ?? terminalSize(id))
        controllers[id] = c
        return c
    }

    /// What a terminal is called everywhere in the app.
    func name(_ t: TerminalRecord) -> String { names[t.id] ?? (isQuick(t.id) && t.topic == nil ? "Quick Terminal" : t.name(home: home)) }
    func sentence(_ t: TerminalRecord) -> String { t.database == nil ? t.sentence(now: now, home: home) : databases[t.database]?.detail ?? "not in your file any more" }

    var selected: TerminalRecord? { workspace.selected.flatMap { workspace[$0] } }
    var selectedController: TerminalController? { workspace.selected.flatMap { controllers[$0] } }
    /// The terminals on screen, left to right.
    var panes: [String] {
        guard let s = workspace.selected else { return [] }
        let group = workspace.beside.filter { workspace[$0] != nil }
        return group.count > 1 && group.contains(s) ? group : [s]
    }
    /// Those someone is looking at right now.
    private var seen: Set<String> { (isQuickInFront() ? Set([workspace.quick?.id].compactMap(\.self)) : isWindowInFront() && panel != .overview && panel != .welcome && panel != .phone && !showsDatabase ? Set(panes) : []).union(onPhone) }
    /// Those shown on a phone right now.
    var onPhone: Set<String> = [] { didSet { if onPhone != oldValue { look(); changed() } } }
    /// Looked at on a phone, without being opened there.
    func lookedAt(_ id: String) { if workspace[id]?.isUnseen == true { workspace.change(id) { $0.look() }; changed() } }

    @discardableResult
    func open(_ place: Place, folder: String? = nil, name: String? = nil, database: String? = nil, run commands: [String] = [], sshArguments: [String] = [], beside: Bool = false, select: Bool = true) -> String {
        var t = TerminalRecord(place: place)
        t.ownName = name; t.database = database; t.folder = folder ?? (place == .mac ? home : nil); t.sshArguments = sshArguments
        workspace.add(t); if case .machine(let name) = place { machines.opened(name) }
        if let here = workspace.selected, workspace[here]?.place == place, let i = workspace.inOrder.firstIndex(where: { $0.id == here }) {
            // A new one belongs right below the one it was opened from.
            let order = workspace.inOrder
            if order.indices.contains(i + 1), order[i + 1].place == place, order[i + 1].id != t.id { workspace.move(t.id, before: order[i + 1].id) }
        }
        if beside, let here = workspace.selected { workspace.beside = panes.count > 1 ? Array(panes.prefix(2)) + [t.id] : [here, t.id] }
        let c = controller(for: t.id)
        c.whenReady = commands
        if select { if panel != nil { putAway() }; workspace.selected = t.id; tab = .terminals; use(t.id); onArrange() }
        c.start(isRunning: false)
        if select { focusTerminal() }
        changed()
        return t.id
    }

    func newHere(beside: Bool = false) {
        switch selected?.place {
        case let place?: open(place, folder: selected!.folder, database: selected!.database, sshArguments: selected!.sshArguments, beside: beside)
        case nil: open(.mac, beside: beside)
        }
    }
    func newBeside() { newHere(beside: true) }
    /// Another one on a machine that is already in the list, or the first.
    func openMachine(_ name: String, beside: Bool = false) { open(.machine(name), sshArguments: workspace.terminals.first { $0.place == .machine(name) }?.sshArguments ?? [], beside: beside) }

    private func use(_ id: String) { recent.removeAll { $0 == id }; recent.insert(id, at: 0) }

    /// The quick terminal, new or the one from a moment ago.
    func openQuick(size: NSSize) -> TerminalController {
        if let q = workspace.quick, let c = controllers[q.id] { return c }
        var t = TerminalRecord(place: .mac)
        t.folder = NSApp.isActive && selected?.place == .mac ? selected?.folder ?? home : home
        workspace.quick = t
        let c = controller(for: t.id, size: size)
        c.start(isRunning: false)
        return c
    }

    /// The quick terminal becomes one like any other.
    func keepQuick(select: Bool) {
        guard let id = workspace.quick?.id else { return }
        controllers[id]?.view.removeFromSuperview()
        workspace.keepQuick(); onQuick()
        if select { comeForward(to: id) } else { changed() }
    }

    /// Brings the window to the front, also while another app has the keyboard.
    func comeForward(to id: String? = nil) {
        if let id, isQuick(id) { showQuick(); return }
        NSApp.activate(); showWindow()
        if let id { select(id) }
        // An app can't always step in front by itself. Opening it, as a click in the Dock does, always works.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard !NSApp.isActive else { return }
            let how = NSWorkspace.OpenConfiguration(); how.activates = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: how)
        }
    }
    func throwQuickAway() {
        guard let id = workspace.quick?.id else { return }
        close(id); onQuick()
    }

    func select(_ id: String, byHand: Bool = true) {
        guard workspace[id] != nil else { return }
        if byHand { attention.endRound(); cameFromDatabase = false }
        if isQuick(id) { if panel != nil { putAway() }; showQuick(); return }
        tab = .terminals; if panel != nil { putAway() }
        if workspace.selected != id { workspace.selected = id; onArrange() }
        use(id); look(); focusTerminal(); changed()
    }
    func select(number: Int) { let all = workspace.inOrder; if number == 9, let last = all.last { select(last.id) } else if all.indices.contains(number - 1) { select(all[number - 1].id) } }
    func select(step: Int) {
        let all = workspace.inOrder
        guard let s = workspace.selected, let i = all.firstIndex(where: { $0.id == s }), !all.isEmpty else { return }
        select(all[(i + step + all.count) % all.count].id)
    }

    /// Between terminals that are side by side.
    func go(beside step: Int) {
        let all = panes
        guard all.count > 1, let s = workspace.selected, let i = all.firstIndex(of: s) else { return }
        select(all[(i + step + all.count) % all.count])
    }

    func gotFocus(_ id: String) { if workspace.selected != id, panes.contains(id) { workspace.selected = id; use(id); look(); changed() } }

    /// Whatever is on screen is no longer news.
    func look() { for id in seen where workspace[id]?.isUnseen == true { workspace.change(id) { $0.look() } } }

    func rename(_ id: String, to name: String) {
        let name = plain(name, limit: 80)
        workspace.change(id) { $0.ownName = name.isEmpty ? nil : name }
        renaming = nil; changed(); focusTerminal()
    }

    /// The name is written in the list, so that has to be in view.
    func startRenaming(_ id: String) { settings.hidesSidebar = false; tab = .terminals; renaming = id }

    func move(_ id: String, before other: String?) { workspace.move(id, before: other); changed() }

    func workspaceBeside(_ ids: [String]) { workspace.beside = ids; if showsDatabase { tab = .terminals }; onArrange(); changed() }
    func separate(_ id: String) { workspace.beside.removeAll { $0 == id }; if workspace.beside.count < 2 { workspace.beside = [] }; onArrange(); changed() }

    /// Ends a terminal and what runs in it.
    func close(_ id: String) {
        guard let t = workspace[id] else { return }
        let wasSelected = workspace.selected == id
        if case .machine = t.place { machines.end(t) } else { DispatchQueue.global(qos: .userInitiated).async { [keeper] in keeper?.end(id, within: 3) } }
        forget(id)
        if wasSelected { focusTerminal() }
    }

    private func forget(_ id: String) {
        let wasQuick = workspace.quick?.id == id, t = workspace[id]
        let next = workspace.close(id, at: Date())
        controllers.removeValue(forKey: id).map { $0.leave(); $0.view.removeFromSuperview() }
        notices[id] = nil; away.remove(id); tunnels.release(id)
        try? FileManager.default.removeItem(atPath: machines.logFile(id))
        if case .machine(let name)? = t?.place, !workspace.terminals.contains(where: { $0.place == .machine(name) }) { tunnels.closeLinks(to: name) }
        if workspace.beside.count < 2 { workspace.beside = [] }
        recent.removeAll { $0 == id }
        if workspace.selected == id { workspace.selected = next }
        if card == id { card = next }
        if wasQuick { onQuick() }
        if workspace.terminals.isEmpty { open(.mac) } else { onArrange(); changed() }
    }

    func reopenClosed() {
        if let old = workspace.takeLastClosed() { reopen(old) }
    }
    func reopen(_ id: String) { if let old = workspace.takeClosed(id) { reopen(old) } }
    private func reopen(_ old: TerminalRecord) {
        let id = open(old.place, folder: old.folder, name: old.ownName, database: old.database, run: old.chat.map { ["claude --resume \($0)"] } ?? [], sshArguments: old.sshArguments)
        if !old.linedUp.isEmpty || old.draft != nil { change(id) { $0.linedUp = old.linedUp; $0.draft = old.draft } }
    }

    /// The program inside is gone.
    func ended(_ id: String, code: Int32?, lived: Double) {
        guard workspace[id] != nil else { return }
        if lived < 1.5, code != 0 {
            notices[id] = Notice("The shell stopped right away\(code.map { " (code \($0))" } ?? "").", .startAgain)
            take(id, .gone)
        } else { let wasSelected = workspace.selected == id; forget(id); if wasSelected { focusTerminal() } }
    }

    func isAway(_ id: String, _ isAway: Bool) { if isAway { away.insert(id) } else { away.remove(id) } }

    // MARK: Machines

    /// Someone typed `ssh name`. A terminal that was opened just for that isn't needed any more.
    func openMachine(typed arguments: [String], from id: String) {
        guard let source = workspace[id], let c = SSHCommand(typed: arguments, in: source.folder ?? home, isFile: { FileManager.default.fileExists(atPath: $0) }) else { return }
        let wasFresh = source.lastCommand == nil && source.ownName == nil && Date().timeIntervalSince(source.created) < 300
        open(.machine(c.machine), sshArguments: c.options)
        if wasFresh { close(id) }
    }

    func connectionChanged(_ id: String) {
        guard let c = controllers[id]?.connection, let t = workspace[id] else { return }
        let name = t.place.title
        switch c.state {
        case .up: away.remove(id); if case .tryNow? = notices[id]?.action { notices[id] = nil }
        case .connecting: break
        case .waiting:
            // Most of the time it is back within a second. Only say something when it isn't.
            DispatchQueue.main.asyncAfter(deadline: .now() + (c.tries > 1 ? 0 : 1.2)) { [weak self] in
                guard let self, let c = controllers[id]?.connection, !c.isUp, workspace[id] != nil else { return }
                away.insert(id)
                notices[id] = Notice("The connection to \(name) is gone. Trying again by itself." + (machines.keepsWork(name) == true ? " Your work there goes on." : ""), .tryNow("Try Now"))
            }
        case .failed(let reason): away.insert(id); notices[id] = Notice("\(name): \(reason)", .tryNow("Try Again"))
        }
    }

    func connected(_ id: String, _ link: Arrival) {
        guard let t = workspace[id] else { return }
        if case .machine(let name) = t.place, machines.keepsWork(name) == nil { settings.machines[name] = MachineSettings(keepsWork: true) }
        if link.isNew, t.isKept {
            if t.isChat { notices[id] = Notice("\(t.place.title) was restarted.\(t.waiting("for Claude"))", t.chat.map { .resume($0) } ?? .none) }
            else if let command = t.command, t.activity == .running { notices[id] = Notice("\(t.place.title) was restarted while \(plain(command, limit: 60)) was running.", t.isCommandWhole ? .runAgain(command) : .none) }
        }
        workspace.change(id) { $0.wasConnected = true; if link.isNew { $0.activity = .atPrompt; $0.command = nil } }
        machines.updateIfOld(t, version: link.helper); machines.endLeftovers(t)
        changed()
    }

    /// `trouble`: the helper is there but can't do its work, so this became an ordinary login.
    func connectedWithoutHelper(_ id: String, system: String, trouble: String?) {
        guard let t = workspace[id], case .machine(let name) = t.place else { return }
        workspace.change(id) { $0.wasConnected = true; $0.activity = .atPrompt; $0.command = nil }
        if let trouble { notices[id] = Notice("Linger’s helper on \(name) can’t do its work right now (\(trouble)). What you run here ends with the connection."); changed(); return }
        switch machines.keepsWork(name) {
        case nil: notices[id] = Notice("Keep your work on \(name) running when you disconnect? This puts a small helper there.", .keepWork(system))
        case true?: keepWork(id, system: system)   // You said yes before, and the helper is gone, for example after a fresh install.
        case false?: break
        }
        changed()
    }

    /// Puts the helper there, then moves this terminal over.
    func keepWork(_ id: String, system: String) {
        guard let t = workspace[id], case .machine(let name) = t.place else { return }
        notices[id] = Notice("Setting up \(name). This takes a few seconds.")
        Task {
            if let problem = await machines.install(for: t, system: system) { notices[id] = Notice("\(name) can't keep your work: \(problem)"); return }
            settings.machines[name] = MachineSettings(keepsWork: true)
            if controllers[id]?.wasUsed == false { notices[id] = nil; controllers[id]?.startOver() }
            else { notices[id] = Notice("\(name) is ready. Only this terminal isn't covered yet.", .switchOver) }
        }
    }

    func rememberToEnd(_ id: String, on machine: String) { workspace.leftovers[machine, default: []].append(id); saveSoon() }
    func forgetLeftovers(_ ids: [String], on machine: String) { workspace.leftovers[machine]?.removeAll(where: ids.contains); saveSoon() }

    /// A screen has settled.
    func cameToRest(_ id: String) { if workspace[id]?.linedUp.isEmpty == false { deliver(id) } }

    /// Takes the helper away from a machine, and with it every terminal that is open there.
    func removeHelper(_ name: String) {
        let there = workspace.terminals.filter { $0.place == .machine(name) }
        Task {
            let worked = await machines.remove(from: name)
            if worked { settings.machines[name] = nil; for t in there { forget(t.id) } } else { beep() }
        }
    }

    // MARK: What is going on

    func take(_ id: String, _ signal: Signal) {
        guard let before = workspace[id] else { return }
        if case .shell(let event) = signal { knowledge.heard(event, from: before) }
        let isSeen = seen.contains(id)
        var after = before
        after.take(signal, now: Date(), isSeen: isSeen)
        guard after != before else { return }
        workspace.change(id) { $0 = after }
        now = Date()
        if before.isChat, !after.isChat, after.activity != .ended, after.linedUp.contains(where: \.isForClaude) { notices[id] = Notice("Claude has closed.\(after.waiting("for it"))", before.chat.map { .resume($0) } ?? .seeLinedUp) }
        // Claude begins, ends, gives the chat a name, or has finished something.
        let isNews = before.isChat != after.isChat || after.isChat && (after.topic != before.topic || before.activity.isBusy && !after.activity.isBusy && !after.activity.isWaiting || after.chat == nil && after.activity != before.activity)
        if isNews { chats.refreshSoon(after) }
        changed()
    }

    /// After every change: what the top line says, the Dock number, and saving.
    func changed() {
        let new = workspace.names(home: home)
        if new != names { names = new }
        refreshLine(); saveSoon()
        phone?.changed()
    }

    func refreshLine() {
        let visible = Set((showsDatabase ? [] : panes) + (isQuickInFront() ? [workspace.quick?.id].compactMap(\.self) : [])), now = Date()
        let new = attention.line(workspace, visible: visible, now: now)
        if new != line { change(to: new) }
        let waiting = attention.waiting(workspace), badge = waiting.isEmpty ? nil : "\(waiting.count)"
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
        alerts?.look(workspace, waiting: waiting)
        lineTimer?.invalidate(); lineTimer = nil
        if let next = attention.nextChange(workspace, visible: visible, now: now) {
            lineTimer = Timer.scheduledTimer(withTimeInterval: max(0.05, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.refreshLine() } }
        }
    }

    private func change(to new: Attention.Line) {
        guard case .needsYou(let old, let question, _, _) = line else { line = new; arm(); return }
        if case .needsYou(let t, let q, _, _) = new, t.id == old.id, q.isSame(as: question) { isQuestionGone = false; line = new; return }
        // Never taken from under the hands of someone who writes. The rest of the sentence would land somewhere else.
        if panel == .question, writing != nil, let t = workspace[old.id] { isQuestionGone = away.contains(t.id) || t.activity.question?.isSame(as: question) != true; return }
        answered = nil
        // One chat can ask several things in a row. The open question then goes on to the next.
        if case .needsYou(let t, _, _, _) = new, t.id == old.id { pointed = 0 } else if panel == .question { panel = nil; focusTerminal() }
        line = new; arm()
    }

    private func arm() {
        arming?.cancel(); isArmed = false
        let work = DispatchWorkItem { [weak self] in self?.isArmed = true }
        arming = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Where you are right now.
    var front: String? { isQuickInFront() ? workspace.quick?.id : showsDatabase ? nil : workspace.selected }
    /// `start`: where you were before the window came forward, which puts the quick terminal away.
    func jump(from start: String? = nil) {
        let isInDatabase = showsDatabase && !isQuickInFront()
        if let id = attention.jump(workspace, from: start ?? front ?? (isInDatabase ? "database" : nil)) { if isInDatabase { cameFromDatabase = true }; select(id, byHand: false) }
        else if cameFromDatabase, !isInDatabase, databases.shown != nil { cameFromDatabase = false; tab = .databases } else { beep() }
    }
    /// The round began there, so that is where it ends.
    @ObservationIgnored private var cameFromDatabase = false

    // MARK: Questions

    /// `words`: for an answer that needs some. False when the question has changed in the meantime.
    @discardableResult
    func answer(_ answer: Answer, with words: String? = nil, to question: Question, in id: String) -> Bool {
        guard let c = controllers[id], answered == nil || answer.isOn != nil else { return true }
        guard c.answer(answer, with: words, to: question) == .sent else { if words == nil { beep() }; refreshLine(); return false }
        guard answer.isOn == nil else { return true }
        answered = question
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if self?.answered == question { self?.answered = nil } }
        return true
    }

    /// A button or a key for one of the answers.
    func press(_ answer: Answer, of question: Question, in id: String) { if isArmed { self.answer(answer, to: question, in: id) } }

    /// Own words, as an answer. They still reach the chat as a message when the question is gone.
    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let i = writing, case .needsYou(let t, let q, _, _) = line, q.options.indices.contains(i) else { return }
        if isQuestionGone || !answer(q.options[i], with: text, to: q, in: t.id) { lineUp(text, in: t.id, isForClaude: true) }
        words[wordsKey(t.id, q)] = nil; writing = nil; focusTerminal()
    }
    func wordsKey(_ id: String, _ q: Question) -> String { [id, q.text, q.detail ?? ""].joined(separator: "\n") }

    /// Picks one of the answers of the question that is shown in full.
    func choose(_ i: Int) {
        guard isArmed, case .needsYou(let t, let q, _, _) = line, q.options.indices.contains(i) else { return }
        pointed = i
        let a = q.options[i]
        if !a.needsText { answer(a, to: q, in: t.id) } else if q.isMultiple { select(t.id) } else { writing = i }
    }
    /// After ticking several.
    func goOn() { if isArmed, case .needsYou(let t, let q, _, _) = line, let next = q.next { answer(Answer(label: "Next", keys: next), to: q, in: t.id) } }
    /// One of the buttons in the top line, by its number.
    func answer(number: Int) { if case .needsYou(let t, let q, _, _) = line, q.quick.indices.contains(number - 1) { press(q.quick[number - 1], of: q, in: t.id) } else { beep() } }

    func toggleQuestion() { if panel == .question { putAway() } else if case .needsYou = line { pointed = 0; writing = nil; panel = .question } else { beep() } }
    func later(_ id: String) { if let t = workspace[id] { attention.later(t) }; writing = nil; refreshLine(); focusTerminal() }

    func putAway() { panel = nil; writing = nil; focusTerminal() }

    /// A key while something lies over the terminals. False when it isn't for that. `isInside`: a button or field in it has the keyboard.
    func panelKey(_ event: NSEvent, isWriting: Bool, isInside: Bool) -> Bool {
        let isCommand = event.modifierFlags.contains(.command)
        if panel == .welcome {
            if [36, 76].contains(event.keyCode), !isCommand { settings.isWelcomed = true; putAway(); return true }
            return !isInside && !isCommand && event.keyCode != 48
        }
        if event.keyCode == 53 { if writing != nil { writing = nil; focusTerminal() } else { putAway() }; return true }
        if panel == .palette {
            switch event.keyCode {
            case 125: if !found.isEmpty { chosen = (chosen + 1) % found.count }; return true
            case 126: if !found.isEmpty { chosen = (chosen + found.count - 1) % found.count }; return true
            case 36, 76: if found.indices.contains(chosen) { go(to: found[chosen], beside: isCommand) }; return true
            default: return false
            }
        }
        if panel == .seen {
            let count = memory.rows.count
            switch event.keyCode {
            case 125: if count > 0 { memory.chosen = (memory.chosen + 1) % count }; return true
            case 126: if count > 0 { memory.chosen = (memory.chosen + count - 1) % count }; return true
            case 36, 76: if let r = memory.current { memory.go(r, beside: isCommand) }; return true
            default: return false
            }
        }
        if panel == .overview {
            let all = workspace.inOrder.map(\.id), i = card.flatMap { all.firstIndex(of: $0) } ?? 0
            func go(_ step: Int) { if all.indices.contains(i + step) { card = all[i + step] } }
            switch event.keyCode {
            case 123: go(-1)
            case 124: go(1)
            case 125: go(columns)
            case 126: go(-columns)
            case 36, 76: if !event.isARepeat, all.indices.contains(i) { select(all[i]) }
            // No key gets through to a terminal that can't be seen.
            default: return !isInside && !isCommand && event.keyCode != 48
            }
            return true
        }
        guard !isWriting, !isCommand, !event.modifierFlags.contains(.control), panel == .question, case .needsYou(_, let q, _, _) = line else { return false }
        let count = max(1, q.options.count)
        // A key that is held down answers once.
        if event.isARepeat, ![125, 126].contains(event.keyCode) { return true }
        switch event.keyCode {
        case 125: pointed = (pointed + 1) % count; return true
        case 126: pointed = (pointed + count - 1) % count; return true
        case 36, 76: if q.isMultiple { goOn() } else { choose(pointed) }; return true
        case 48 where q.isMultiple: goOn(); return true
        case 49 where q.isMultiple: choose(pointed); return true
        default:
            if let n = event.charactersIgnoringModifiers.flatMap({ Int($0) }), n > 0 { choose(n - 1); return true }
            putAway(); return false
        }
    }

    /// A notice that isn't worth keeping for long.
    func show(_ notice: Notice, in id: String, seconds: Double) {
        notices[id] = notice
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in if self?.notices[id] == notice { self?.notices[id] = nil } }
    }

    // MARK: Chats

    func dismissFinished(_ t: TerminalRecord) { attention.seen(t); refreshLine() }

    func refuse(_ notice: Notice, in id: String) {
        notices[id] = nil
        if case .keepWork = notice.action, case .machine(let name)? = workspace[id]?.place { settings.machines[name] = MachineSettings(keepsWork: false) }
        focusTerminal()
    }

    /// Something else runs now, so nobody wants back what ran before.
    func withdrawOffer(_ id: String) { switch notices[id]?.action { case .resume?, .runAgain?, .seeLinedUp?, .seeDraft?: notices[id] = nil; default: break } }

    func act(on notice: Notice, in id: String) {
        notices[id] = nil
        switch notice.action {
        // Not just typed: something may be running by now, or half-written.
        case .resume(let chat): lineUp("claude --resume \(chat)", in: id, isForClaude: false, isFirst: true)
        case .runAgain(let command): lineUp(command, in: id, isForClaude: false, isFirst: true)
        case .seeLinedUp, .seeDraft: compose(for: id); return
        case .tryNow: if workspace[id]?.database != nil { databases.connectAgain(id) } else { controllers[id]?.connection?.tryAgain() }
        case .editDatabases: databases.edit()
        case .keepWork(let system): keepWork(id, system: system)
        case .switchOver: controllers[id]?.startOver()
        case .startAgain: workspace.change(id) { $0.activity = .atPrompt; $0.since = Date() }; controllers[id]?.start(isRunning: false); changed()
        case .closeWay(let way): tunnels.close(way)
        case .none: break
        }
        focusTerminal()
    }

    // MARK: Looks

    private func settingsChanged(from old: Preferences) {
        if settings.usableFontSize != old.usableFontSize { for c in controllers.values { c.view.font = EngineView.font(settings.usableFontSize) } }
        if settings.theme != old.theme || settings.followsMac != old.followsMac { refreshTheme() }
        if settings.hidesSidebar != old.hidesSidebar { onArrange() }
        if settings.suggests != old.suggests { suggestions.hide() }
        if settings.quickShortcut != old.quickShortcut { onQuickShortcut() }
        if settings.showsInMenuBar != old.showsInMenuBar { refreshLine() }
        saveSoon()
    }

    func refreshTheme() {
        let new = settings.theme(macIsDark: NSApp.isDark)
        guard new.id != theme.id else { return }
        theme = new
        for c in controllers.values { c.view.apply(new) }
        onTheme()
    }
}

/// Something about one terminal that its own top line says, with at most one thing to do about it.
struct Notice: Equatable {
    enum Action: Equatable { case none, editDatabases, resume(String), runAgain(String), seeLinedUp, seeDraft, startAgain, tryNow(String), keepWork(String), switchOver, closeWay(Way) }
    var text: String
    var action: Action
    init(_ text: String, _ action: Action = .none) { self.text = text; self.action = action }
    var button: String? { switch action { case .none: nil; case .editDatabases: "Edit the File"; case .resume: "Resume the Chat"; case .runAgain: "Run It Again"; case .seeLinedUp: "See Them"; case .seeDraft: "See It"; case .startAgain: "Start Again"; case .tryNow(let word): word; case .keepWork: "Keep It Running"; case .switchOver: "Switch Over"; case .closeWay: "Stop" } }
    /// The button is what most people will want.
    var isOffer: Bool { if case .closeWay = action { false } else { true } }
    /// The other choice, when there is one.
    var refusal: String? { if case .keepWork = action { "Not on This Machine" } else { nil } }
    /// More about it, for those who wait with the pointer on it.
    var detail: String? { if case .keepWork = action { "One small program in the folder ~/.linger there. Nothing else on the machine changes, and Settings can take it away again." } else { nil } }
}

private extension TerminalRecord {
    /// " 2 messages for it are still waiting." when there are some.
    func waiting(_ who: String) -> String { let n = linedUp.count(where: \.isForClaude); return n == 0 ? "" : n == 1 ? " 1 message \(who) is still waiting." : " \(n) messages \(who) are still waiting." }
}

extension NSApplication {
    /// The Mac's own setting, whatever this app's windows use.
    var isDark: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }
}
