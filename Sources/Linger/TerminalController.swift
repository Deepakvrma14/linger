import AppKit
import LingerCore
import SwiftTerm

/// One terminal: its picture, the program behind it, and everything that program reports.
@MainActor final class TerminalController: NSObject, LocalProcessTerminalViewDelegate {
    let id: String
    let view: EngineView
    unowned let model: Model
    private var watch: TerminalOscObservation?
    private let rest = Rest()
    private var lastRead = Date.distantPast
    private var startedAt = Date(), restarts = 0, hasPrompt = false, wasNudged = false
    /// The shell shows a prompt and nothing is running in front of it.
    private(set) var isAtPrompt = false
    /// The shell hasn't shown its first prompt yet.
    var isFresh: Bool { !hasPrompt && Date().timeIntervalSince(startedAt) < 10 }
    /// For a database: Return was pressed after the connection was lost.
    private var connectsAgain = false
    /// What Claude said about itself last.
    private var status: ChatStatus?
    /// For terminals on a machine.
    private(set) var connection: Connection?
    /// Someone has typed here since the connection was made.
    var wasUsed = false
    /// The last key press or click in this terminal on the Mac.
    var usedOnMac = Date.distantPast
    /// What this terminal was opened for. Typed as soon as the shell is ready for it.
    var whenReady: [String] = []
    /// There while a picture or a file is on its way to the machine.
    var meanwhile: Meanwhile?
    /// The line that runs, exactly as it was typed. Kept nowhere else, because it can hold a secret.
    private var typedLine: String?
    /// The shell says when it waits for a command. An ordinary login on a machine doesn't, and neither does a shell that Linger has no hooks for.
    private var tells: Bool { connection.map(\.tells) ?? (Shell(path: model.shellPath) != nil) }

    init(id: String, model: Model, size: NSSize) {
        self.id = id; self.model = model
        view = EngineView(theme: model.theme, fontSize: model.settings.usableFontSize, size: size)
        super.init()
        view.controller = self; view.processDelegate = self
        let token = model.secret.token(for: id)
        watch = view.observeOscEvents(codes: ShellEvent.codes) { [weak self] event in
            guard let signal = ShellEvent(code: event.code, payload: String(decoding: event.payload, as: UTF8.self), token: token) else { return }
            DispatchQueue.main.async { self?.heard(signal) }
        }
        rest.onRest = { [weak self] in self?.cameToRest() }
        view.setProcessOutputHandler { [rest] in rest.touch() }
    }

    private var record: TerminalRecord? { model.record(id) }
    private func take(_ signal: Signal) { model.take(id, signal) }

    // MARK: Starting

    /// Opens the terminal, or goes back to it when it is already running.
    func start(isRunning: Bool) {
        guard let record else { return }
        startedAt = Date(); hasPrompt = false; isAtPrompt = false; wasNudged = false; connectsAgain = false
        if isRunning, connection == nil { view.feed(text: "\u{1b}c\u{1b}[3J"); take(.reattached) }
        switch record.place {
        case .databases: model.databases.start(self, isRunning: isRunning)
        case .mac:
            let shell = model.shellPath, kind = Shell(path: shell), hooks = model.folders.dot.appendingPathComponent("shell")
            var environment = model.environment.merging(model.keeper.environment) { $1 }
            if let kind { environment.merge(kind.environment(hooks: hooks, token: model.secret.token(for: id), zdotdir: nil)) { $1 } }
            let folder = record.folder.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil } ?? model.home
            let command = [shell] + (kind?.arguments(hooks: hooks.path) ?? ["-l"])
            view.resolvesLinksAgainstShellDirectory = true
            run(model.keeper.program, model.keeper.attach(id, command), environment, folder)
        case .machine: connect(record)
        }
    }

    private func connect(_ record: TerminalRecord) {
        let c = connection ?? {
            let c = Connection(worked: record.wasConnected)
            c.onStart = { [weak self] in self?.start(isRunning: false) }
            c.onChange = { [weak self] in guard let self else { return }; model.connectionChanged(id) }
            connection = c
            return c
        }()
        c.begin(); wasUsed = false; lineAtStart = view.lineBeforeCursor; hasAsked = false
        view.resolvesLinksAgainstShellDirectory = false
        run(model.ssh, model.machines.openArguments(record), model.environment, model.home)
    }

    func run(_ program: String, _ arguments: [String], _ environment: [String: String], _ folder: String) {
        view.startProcess(executable: program, args: arguments, environment: environment.map { "\($0)=\($1)" }, currentDirectory: folder)
    }

    /// Leaves what is there and opens the terminal anew.
    func startOver() {
        view.processDelegate = nil; view.terminate()
        let keeper = model.keeper!, id = id, isHere = connection == nil
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.2) {
            if isHere { keeper.end(id) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                view.feed(text: "\u{1b}c\u{1b}[3J"); view.processDelegate = self
                start(isRunning: false)
            }
        }
    }

    /// What was in the line of the cursor when the connection was begun, to tell it from what ssh asks.
    private var lineAtStart = "", hasAsked = false
    /// The screen of a terminal that is back is still being drawn, until this time at most.
    private var settles: Date?

    /// Keys pressed while the connection is gone would all arrive when it is back, in whatever is open there by then. So they go nowhere.
    var takesKeys: Bool {
        guard let connection, connection.hasWorked else { return true }
        if connection.isUp { return settles.map { Date() > $0 } ?? true }
        // ssh itself can ask for something: a password, or whether to trust the machine.
        guard connection.state == .connecting else { return false }
        let line = view.lineBeforeCursor, text = line.trimmingCharacters(in: .whitespaces)
        if line != lineAtStart, text.hasSuffix(":") || text.hasSuffix("?") { hasAsked = true }
        return hasAsked
    }

    /// Stops watching. The shell itself goes on.
    func leave() { connection?.stop(); view.processDelegate = nil; view.setProcessOutputHandler(nil); view.terminate() }

    // MARK: Listening

    private func heard(_ event: ShellEvent) {
        guard let record, event.isAllowed(from: record.place) else { return }
        if record.database != nil {
            switch event {
            case .ended(Databases.again): connectsAgain = true
            case .readOnly(let isReadOnly): model.databases.began(id, isReadOnly: isReadOnly)
            default: break
            }
            return
        }
        var event = event
        // The shell isn't sure what it runs, but the line is still on the screen.
        if case .startedMaybe = event { event = view.lastTyped().flatMap { $0.isEmpty || $0.contains("\n") ? nil : .started($0) } ?? .startedMaybe("") }
        switch event {
        case .at:
            isAtPrompt = true; hasPrompt = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in self?.runWaiting() }
        case .started(let line), .startedMaybe(let line): isAtPrompt = false; typedLine = line; model.withdrawOffer(id)
        case .ssh(let arguments): model.openMachine(typed: arguments, from: id)
        case .connected(let link):
            if connection?.hasWorked == true { settles = Date().addingTimeInterval(1) }
            connection?.connected(shell: link.shell)
            if !link.isNew { take(.reattached) }
            model.connected(id, link)
            tellWhatIsLost()
        case .noHelper(let system, _):
            let trouble = connection?.trouble
            connection?.connected(system: system); model.connectedWithoutHelper(id, system: system, trouble: trouble); tellWhatIsLost()
        case .helperFails(let why): connection?.trouble = plain(why, limit: 120)
        case .readOnly: break
        case .ended(let code):
            if let line = typedLine ?? (record.isCommandWhole ? record.command : nil), !line.isEmpty { model.memory.add(line, view.lastOutput(of: line) ?? "", code: code, in: record) }
            typedLine = nil
        }
        take(.shell(event))
    }

    /// `since`: when it began to wait for a quiet moment.
    private func runWaiting(since start: Date = Date()) {
        guard isAtPrompt, !whenReady.isEmpty else { return }
        func later(_ seconds: Double) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.runWaiting(since: start) } }
        guard let input = view.promptInput() else { view.nudge(); later(0.2); return }
        // What was typed too early shows up a moment after the prompt.
        if rest.quiet < 0.04, Date().timeIntervalSince(start) < 1 { later(0.02); return }
        guard input.text.isEmpty else { lineUpTheRest(); return }
        isAtPrompt = false
        view.send(txt: whenReady.removeFirst() + "\r")
    }
    /// Someone was quicker and has typed something. The rest then waits where it can be seen.
    private func lineUpTheRest() { let all = whenReady; whenReady = []; all.forEach { model.lineUp($0, in: id, isForClaude: false) } }

    /// The program has been quiet for a moment, so the screen is complete.
    private func cameToRest() {
        settles = nil
        guard let record else { return }
        if record.place == .databases { model.databases.look(self); model.cameToRest(id); return }
        if !hasPrompt { lookForPrompt(record) }
        if record.isChat, !record.hasStatus || record.activity.isWaiting {
            let wait = 0.3 - Date().timeIntervalSince(lastRead)
            guard wait <= 0 else { rest.again(after: wait); return }
            lastRead = Date()
            take(.screen(ClaudeScreen.read(view.rows)))
        }
        model.cameToRest(id)
    }

    /// After coming back, to see whether the shell waits for a command. A prompt that was printed before this view was connected has lost its marks, so the shell is asked to draw it again.
    private func lookForPrompt(_ record: TerminalRecord) {
        if view.promptInput() != nil { hasPrompt = true; isAtPrompt = true; take(.prompt); runWaiting(); return }
        // A plain login without our hooks never tells when it is ready. Being quiet has to do.
        if !tells { if !whenReady.isEmpty { if wasUsed { lineUpTheRest() } else { view.send(txt: whenReady.removeFirst() + "\r") } }; return }
        if record.isChat { guard case .unknown = ClaudeScreen.read(view.rows) else { return } }
        if !wasNudged { wasNudged = true; view.nudge() }
    }

    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        guard let said = records.first(where: { $0.id.isEmpty }) ?? records.first else { status = nil; take(.chat(nil)); return }
        let new: ChatStatus
        switch said.state {
        case .idle: new = .idle
        case .working: new = .working(said.message)
        case .done: new = .done
        case .blocked: new = .blocked(message: said.message, isPermission: said.kind == .permission)
        default: return
        }
        // Its helpers in the background report too. A question doesn't become a new one by that.
        if new == status, record?.hasStatus == true { return }
        status = new; take(.chat(new))
        if case .blocked = new { rest.again(after: 0.15) }
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) { take(.title(title)) }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) { model.phone?.sizeChanged(id) }
    func gotFocus() { model.gotFocus(id); screenChanged() }
    func lostFocus() { model.suggestions.hide() }
    func screenChanged() { if view.notifyUpdateChanges { model.suggestions.screenChanged(self) } }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        isAtPrompt = false; take(.silent)
        if let connection {
            // A connection can be dead for some seconds before ssh notices. Not a sound has come back since then.
            if let said, rest.quiet > Date().timeIntervalSince(said.at) { lost = said.message }
            said = nil
            let log = (try? String(contentsOfFile: model.machines.logFile(id), encoding: .utf8)) ?? ""
            if connection.ended(code: exitCode, log: String(log.suffix(4000))) { model.ended(id, code: 0, lived: 10) }
            return
        }
        let lived = Date().timeIntervalSince(startedAt), keeper = model.keeper!, id = id
        // The view can lose its connection while the shell is fine. Then just go back.
        DispatchQueue.global(qos: .userInitiated).async {
            let isRunning = keeper.running().contains { $0.id == id }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if isRunning, restarts < 5 || lived > 10 { restarts = lived > 10 ? 1 : restarts + 1; start(isRunning: true) } else if connectsAgain { start(isRunning: false) } else { model.ended(id, code: record?.database == nil ? exitCode : 0, lived: lived) }
            }
        }
    }
    func processFailedToStart(source: TerminalView, error: LocalProcessError) { model.ended(id, code: 127, lived: 0) }

    // MARK: Answering and typing

    enum AnswerResult { case sent, changed }

    /// Gives an answer by pressing its keys, but only if the very same question is still on the screen.
    func answer(_ answer: Answer, with words: String? = nil, to question: Question) -> AnswerResult {
        guard connection?.isUp != false, case .asks(let current) = ClaudeScreen.read(view.rows), current.isSame(as: question) else {
            take(.screen(ClaudeScreen.read(view.rows)))
            return .changed
        }
        // The keys can depend on where the pointer is right now.
        view.send(txt: question.options.firstIndex(of: answer).map { current.options[$0].keys } ?? answer.keys)
        if let words {
            whenSettled { [weak self] in
                self?.view.send(txt: words.split(whereSeparator: \.isNewline).joined(separator: " "))
                self?.whenSettled { self?.view.send(txt: "\r") }
            }
        }
        rest.again(after: 0.2)
        return .sent
    }

    /// Once the program has taken in what was typed, or after a moment if it never comes to rest.
    private func whenSettled(since start: Date = Date(), _ work: @escaping @MainActor () -> Void) {
        let waited = Date().timeIntervalSince(start)
        if (waited > 0.15 && rest.quiet > 0.1) || waited > 1.5 { work(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.whenSettled(since: start, work) }
    }

    /// Free for a whole new message: nothing runs or asks, and nothing half-written is in the way.
    var takesMessage: Bool {
        guard let record, connection?.isUp != false else { return false }
        if record.database != nil { return psqlWaits(view.lineBeforeCursor) }
        if record.isChat {
            switch record.activity { case .chatReady, .done: break; default: return false }
            return ClaudeScreen.typed(view.rows, bright: view.liveRows(withoutFaint: true)) == ""
        }
        guard tells else { return !record.activity.isBusy && looksLikePrompt(view.lineBeforeCursor) }
        return isAtPrompt && view.promptInput()?.text.isEmpty == true
    }

    /// An ordinary login on a machine, which ends with its connection, and it doesn't look as if it waits for a command.
    var isBusyLogin: Bool { connection?.system != nil && connection?.isUp == true && wasUsed && !looksLikePrompt(view.lineBeforeCursor) }

    /// The Mac's own ways to move in a line, in the words shells and Claude understand, and ⌃V in a chat on a machine.
    func editingKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .control, event.characters == "\u{16}" || event.charactersIgnoringModifiers == "v" { return pasteForClaude(event) }
        guard flags == .command else { return false }
        switch event.specialKey {
        case .leftArrow?: view.send(txt: "\u{1}")
        case .rightArrow?: view.send(txt: "\u{5}")
        case .delete?: view.send(txt: "\u{15}")
        default: return false
        }
        return true
    }

    /// The last message that went to a machine, and when. And one that most likely never got there.
    private var said: (message: LinedUp, at: Date)?, lost: LinedUp?

    private func tellWhatIsLost() { if let message = lost { lost = nil; model.mayBeLost(message, in: id) } }

    /// Types a message and sends it, as if pasted. Should anything else come up before it is sent, it stays in the line.
    func say(_ message: LinedUp) {
        let isForClaude = record?.isChat == true
        if connection != nil { said = (message, Date()) }
        view.pasteText(message.text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, let record, record.isChat == isForClaude, !record.activity.isBusy else { return }
            if isForClaude, case .asks = ClaudeScreen.read(view.rows) { return }
            view.send(txt: "\r")
        }
    }

    func menu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Clear", action: #selector(AppDelegate.clearTerminal), keyEquivalent: "")
        menu.addItem(withTitle: "Find…", action: #selector(AppDelegate.find), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Rename…", action: #selector(AppDelegate.renameTerminal), keyEquivalent: "")
        menu.addItem(withTitle: "New Terminal Beside", action: #selector(AppDelegate.newBeside), keyEquivalent: "")
        menu.addItem(withTitle: "Close Terminal", action: #selector(AppDelegate.closeTerminal), keyEquivalent: "")
        return menu
    }
}
