import AppKit
import LingerCore
import UniformTypeIdentifiers

/// Your Postgres databases, as one file describes them, and the terminals that talk to them.
@MainActor @Observable final class Databases {
    @ObservationIgnored unowned let model: Model
    private(set) var file = DatabaseFile("")
    private(set) var exists = false
    @ObservationIgnored private var readAt: Date?

    init(model: Model) { self.model = model; refresh() }

    private var url: URL { model.folders.config.appendingPathComponent("databases.conf") }
    var all: [Database] { file.databases }
    /// "dev/billing" is the database "billing" on the server that "dev" is about.
    subscript(name: String?) -> Database? {
        guard let name else { return nil }
        if let d = all.first(where: { $0.name == name }) { return d }
        let entry = entry(of: name), other = name.dropFirst(entry.count + 1)
        return other.isEmpty ? nil : all.first { $0.name == entry }?.on(String(other))
    }
    /// The name in the file that it belongs to.
    func entry(of name: String) -> String {
        if all.contains(where: { $0.name == name }) { return name }
        return all.map(\.name).filter { name.hasPrefix($0 + "/") }.max { $0.count < $1.count } ?? name.split(separator: "/", maxSplits: 1).first.map(String.init) ?? name
    }
    /// What a database on a server is called here. The one that the file names has the short name.
    func name(of database: String, on entry: String) -> String { all.first { $0.name == entry }?.database == database ? entry : entry + "/" + database }
    /// Being careful doesn't end because a name has gone from the file.
    func isCareful(_ name: String?) -> Bool { name.map { self[$0]?.isCareful ?? Database.soundsLikeProduction($0) } ?? false }
    func isCareful(_ t: TerminalRecord) -> Bool { t.startedCareful || isCareful(t.database) }
    /// What counts is the connection that is open, not what the file says by now.
    func allowsChanges(_ t: TerminalRecord) -> Bool { t.allowsChanges ?? !t.startedCareful }
    var path: String { shortPath(url.path, home: model.home) }

    /// Reads the file again if it has changed. It can be a link to one that is kept elsewhere, and then that is the one that changes.
    func refresh() {
        defer { renewOutdated() }
        let now = (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)), at = now?[.modificationDate] as? Date
        guard at != readAt else { return }
        readAt = at; exists = at != nil
        // It can hold passwords, so nobody else gets to read it.
        if let mode = now?[.posixPermissions] as? Int, mode & 0o077 != 0 { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        let new = DatabaseFile((try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? "")
        if new != file { file = new }
    }

    // MARK: Filling them in

    var form: DatabaseForm?
    static let usualNames = ["dev", "staging", "preprod", "prod"]

    /// What has been filled in stays until it is saved or cancelled.
    func add() {
        refresh()
        if form == nil || form?.original != nil { form = DatabaseForm(); form?.name = Self.usualNames.first { self[$0] == nil } ?? "" }
        model.panel = .database
    }
    func change(_ d: Database, at place: DatabaseForm.Place = .host) { var f = DatabaseForm(); f.take(d); f.original = d.name; f.wasCareful = d.isCareful; f.place = place; form = f; model.panel = .database }
    func cancel() { form = nil; model.putAway() }
    /// False when there is no database in the text.
    @discardableResult func fill(from text: String) -> Bool {
        guard form != nil, var d = Database.pasted(text) else { return false }
        if d.name.isEmpty { d.name = form!.name; d.isCareful = d.isCareful || form!.isCareful } else if form!.original == nil, self[d.name] != nil { d.name = form!.name }
        if d.via == nil { d.via = form!.via }
        form!.take(d); form!.place = .name; return true
    }

    /// `isSure`: what is open there may be lost.
    @discardableResult func save(isSure: Bool = false) -> Bool {
        guard let f = form else { return false }
        func problem(_ text: String, _ place: DatabaseForm.Place) -> Bool { form?.problem = text; form?.place = place; return false }
        let name = plain(f.name.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")), limit: 60), host = f.host.trimmingCharacters(in: .whitespacesAndNewlines), port = f.port.trimmingCharacters(in: .whitespaces)
        func some(_ s: String) -> String? { let s = s.trimmingCharacters(in: .whitespacesAndNewlines); return s.isEmpty ? nil : s }
        if name.isEmpty { return problem("It needs a name.", .name) }
        finishWriting(); refresh(); if name != f.original, self[name] != nil { return problem("There is already one called “\(name)”.", .name) }
        if host.isEmpty { return problem("Where is it? The host is missing.", .host) }
        guard let number = port.isEmpty ? 5432 : Int(port), (1...65535).contains(number) else { return problem("The port has to be a number.", .port) }
        let d = Database(name: name, host: host, port: number, user: some(f.user), password: f.password.isEmpty ? nil : f.password, database: some(f.database), via: some(f.via ?? ""), isCareful: f.isDecided || f.isCareful != Database.soundsLikeProduction(name, some(f.database)) ? f.isCareful : nil, settings: f.settings)
        // What waits goes on waiting when only how to get in is different.
        let open = f.original.map(browsers(of:)) ?? [], same = open.filter { b in name == f.original && b.isUnfinished && b.stays(with: b.name == name ? d : d.on(String(b.name.dropFirst(name.count + 1)))) }, others = open.filter { b in !same.contains { $0 === b } }
        if !isSure, let why = lost(with: others) { model.ask("Connect to “\(f.original!)” anew?", why, "Connect Anew", true) { [weak self] in if $0 { self?.save(isSure: true) } }; return false }
        let before = f.original.flatMap { self[$0] }, new = DatabaseFile.saving(d, in: text, over: before?.name)
        isFilling = true; defer { isFilling = false }
        guard DatabaseFile(new).databases.contains(d), write(new) else { return problem("This couldn’t be written to \(path).", .host) }
        form = nil
        if let old = f.original {
            let isElsewhere = before.map { ($0.host, $0.port, $0.database) != (d.host, d.port, d.database) } ?? false
            for b in others { b.close(); browsers[b.name] = nil; if shown === b { shown = nil } }
            if old != name {
                for key in remembered.keys where key == old || key.hasPrefix(old + "/") { let m = memory(key); remember(name + key.dropFirst(old.count)) { $0 = m } }
                for t in model.workspace.terminals { if let n = t.database, n == old || n.hasPrefix(old + "/") { model.change(t.id) { $0.database = name + n.dropFirst(old.count) } } }
            }
            if isElsewhere { remember(name) { $0.databases = nil; $0.recentDatabases = nil } }
        }
        isFilling = false; browse(name); for b in same { if b === shown { b.signInAnew() } else { b.renew() } }; return true
    }
    /// What is open is closed right after this anyway.
    @ObservationIgnored private var isFilling = false

    /// Takes it out of the list. Nothing happens to the database itself.
    func remove(_ d: Database) {
        finishWriting()
        model.ask("Remove “\(d.name)” from the list?", "Its address\(d.password == nil ? "" : " and password") will be deleted from \(path). Nothing happens to the database itself.\(lost(with: browsers(of: d.name)).map { " " + $0 } ?? "")", "Remove", true) { [weak self] isSure in
            guard let self, isSure else { return }
            let all = self.browsers(of: d.name); if self.write(DatabaseFile.removing(d.name, from: self.text)) { all.forEach(self.letGo) }
        }
    }

    private var text: String { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    private func write(_ new: String) -> Bool {
        try? FileManager.default.createDirectory(at: model.folders.config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // It can be a link to a file that someone keeps elsewhere.
        let place = url.resolvingSymlinksInPath(), mode: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        if !FileManager.default.fileExists(atPath: place.path) { guard FileManager.default.createFile(atPath: place.path, contents: Data(), attributes: mode) else { return false } }
        guard (try? Data(new.utf8).write(to: place, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes(mode, ofItemAtPath: place.path); readAt = nil; refresh(); return true
    }

    /// Opens the file in a text editor. The first time, it comes with examples.
    func edit() {
        let files = FileManager.default
        if !files.fileExists(atPath: url.path) {
            try? files.createDirectory(at: model.folders.config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            files.createFile(atPath: url.path, contents: Data(DatabaseFile.template(machine: model.machineNames.first).utf8), attributes: [.posixPermissions: 0o600])
            refresh()
        }
        let editor = NSWorkspace.shared.urlForApplication(toOpen: UTType.plainText) ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Goes to the terminal that is connected to it, or connects.
    func open(_ d: Database, beside: Bool = false, another: Bool = false) {
        let there = model.workspace.terminals.filter { $0.database == d.name }
        if !another, let t = there.min(by: { (model.recent.firstIndex(of: $0.id) ?? .max) < (model.recent.firstIndex(of: $1.id) ?? .max) }) { if beside { model.showBeside(t.id) } else { model.select(t.id) } } else { model.open(.databases, database: d.name, beside: beside) }
    }

    // MARK: Looking at them

    private var browsers: [String: Browser] = [:]
    /// The one in the window, when the Databases tab is open.
    private(set) var shown: Browser?
    var isEmpty: Bool { browsers.isEmpty }
    func browser(_ name: String) -> Browser? { browsers[name] }

    func browse(_ name: String, table: Relation) { shown = browsers[name] ?? shown; browse(name).go(to: table) }
    /// Shows what is in a database. Coming from another one, it stays with the same table.
    @discardableResult func browse(_ wish: String) -> Browser { refresh(); return show(place(for: wish), isChosen: entry(of: wish) != wish) }
    /// All databases of a server, when there is no certain one to begin with.
    func showAll(_ entry: String) { show(entry, isChosen: true) }
    @discardableResult private func show(_ name: String, isChosen: Bool) -> Browser {
        let b = browsers[name] ?? Browser(name, model: model), from = shown
        browsers[name] = b; shown = b; choosesDatabase = false
        if from !== b {
            b.come(from: from, isChosen: isChosen); b.isSeenAgain(); from?.isLeft()
            // It has done its work once a database is chosen.
            if let from, from.isServer, from.entry == b.entry, !from.isUnfinished { from.close(); browsers[from.name] = nil }
        }
        if let newer = shown, newer !== b { return newer }
        if model.panel != nil { model.putAway() }
        model.tab = .databases; model.onArrange(); model.look(); model.refreshLine(); model.focusTerminal(); return b
    }
    func browse(step: Int) { if !all.isEmpty { browse(all[((all.firstIndex { $0.name == shown?.entry } ?? 0) + step + all.count) % all.count].name) } }

    // MARK: Servers with many databases

    /// The list at the side shows the other databases on this server, in place of the tables.
    var choosesDatabase = false { didSet { if choosesDatabase, !oldValue { shown?.measure() } } }
    /// How long a connection is kept that nobody looks at any more.
    @ObservationIgnored var restsAfter = 60.0

    /// Where a click on a server leads: to the database of the same name as the one on screen, or to the one used last.
    private func place(for wish: String) -> String { place(for: wish, from: shown) }
    private func place(for wish: String, from shown: Browser?) -> String {
        guard let d = all.first(where: { $0.name == wish }) else { let e = entry(of: wish); return e == wish ? wish : name(of: String(wish.dropFirst(e.count + 1)), on: e) }
        if let shown, shown.entry == wish { return shown.name }
        let m = memory(wish), known = m.databases ?? []
        if let shown, let same = shown.meant, known.contains(same), d.database == nil || d.database == same || shown.name != shown.entry { return name(of: same, on: wish) }
        // What the file names comes first, until someone goes on from there.
        if d.database != nil { return (m.recentDatabases ?? []).lazy.map { self.name(of: $0, on: wish) }.first { browsers[$0] != nil } ?? wish }
        return m.recentDatabases?.first { known.contains($0) }.map { name(of: $0, on: wish) } ?? wish
    }
    /// The database a click on this one in the list would open.
    func current(_ d: Database) -> Database { self[shown?.entry == d.name ? shown?.name : place(for: d.name, from: nil)] ?? d }
    func browsers(of entry: String) -> [Browser] { browsers.values.filter { self.entry(of: $0.name) == entry || $0.name.hasPrefix(entry + "/") } }

    /// Every connection says which databases its server has.
    func learned(_ b: Browser) {
        guard let all = b.catalog?.databases else { return }
        remember(b.entry) { m in m.databases = all; if let n = b.databaseName { m.recentDatabases = Array(([n] + (m.recentDatabases ?? []).filter { $0 != n && all.contains($0) }).prefix(6)) } }
    }
    /// A server is open. When it's clear which database it is about, that comes next.
    func arrived(at b: Browser) {
        guard shown === b, let all = b.catalog?.databases, let next = b.meant.flatMap({ all.contains($0) ? $0 : nil }) ?? Self.only(all) else { return }
        browse(b.entry + "/" + next)
    }
    /// The one that someone has made, when there is just one.
    static func only(_ all: [String]) -> String? { let own = all.filter { $0 != Database.always }; return own.count == 1 ? own[0] : own.isEmpty ? all.first : nil }
    /// It was there last time.
    func isGone(_ b: Browser) {
        guard let gone = b.databaseName, shown === b else { return }
        remember(b.entry) { $0.databases?.removeAll { $0 == gone }; $0.recentDatabases?.removeAll { $0 == gone } }
        let entry = b.entry; b.close(); browsers[b.name] = nil; shown = nil; browse(entry).note("\(gone) isn’t there any more.")
    }
    /// Lets go of them, and of their connections. Asks when something would be lost with that.
    func disconnect(_ entry: String) { leave(browsers(of: entry), entry) }
    func leave(_ b: Browser) { leave([b], b.name) }
    private func leave(_ all: [Browser], _ name: String) {
        finishWriting()
        guard let why = lost(with: all) else { all.forEach(letGo); return }
        model.ask("Disconnect “\(name)”?", why, "Disconnect", true) { [weak self] in if $0, let self { all.forEach(letGo) } }
    }
    private func letGo(_ b: Browser) { guard browsers[b.name] === b else { return }; b.close(); browsers[b.name] = nil; if shown === b { shown = nil; model.onArrange(); model.look(); model.refreshLine(); model.focusTerminal() } }
    /// What someone is writing in a cell right now counts, too.
    func finishWriting() { shown?.onLeave() }
    /// Those with something that would be lost.
    var unfinished: [Browser] { browsers.values.filter(\.isUnfinished).sorted { $0.name < $1.name } }
    /// What would be lost with these, in words.
    func lost(with all: [Browser]) -> String? {
        func names(_ some: [Browser]) -> String { some.map { "“\($0.name)”" }.formatted(.list(type: .and)) }
        let open = all.filter(\.isInTransaction), busy = all.filter { $0.isChanging && !$0.isInTransaction && $0.saving == nil }; var words: [String] = []
        if !open.isEmpty { words.append("A transaction is still open on \(names(open)), so what it has changed will be undone.") }
        if !busy.isEmpty { words.append("Something is still being changed on \(names(busy)).") }
        for b in all where b.unsaved > 0 { words.append(b.unsaved == 1 ? "1 change on “\(b.name)” isn’t saved and will be lost." : "\(b.unsaved) changes on “\(b.name)” aren’t saved and will be lost.") }
        for b in all { if let file = b.saving { words.append("\(file) isn’t complete yet.") } }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
    /// Those that lead somewhere else than the file says by now are opened anew, as soon as nothing would be lost with that.
    private func renewOutdated() {
        // What someone is writing in a cell right now would be gone with it.
        if let s = shown, !isFilling, s.isOutdated, !s.isUnfinished { s.onLeave() }
        for b in browsers.values where !isFilling && b.isOutdated && !b.isUnfinished && browsers[b.name] === b {
            b.close(); browsers[b.name] = nil
            guard shown === b else { continue }
            let new = Browser(b.name, model: model); browsers[b.name] = new; shown = new; new.come(from: b, isChosen: true)
            new.note("Connected anew, because the file says something else about it now."); model.onArrange(); model.refreshLine()
        }
    }
    var open: [Browser] { (shown.map { [$0] } ?? []) + browsers.values.filter { $0 !== shown } }
    func leaveAll() { for b in browsers.values { b.close() }; saveMemories() }
    /// After waking up or on a new network, connections only look alive.
    func hurry() { for b in browsers.values { b.renew() } }

    @ObservationIgnored private lazy var memories = JSONFile(model.folders.support.appendingPathComponent("databases.json"), empty: [String: BrowserMemory]())
    @ObservationIgnored private lazy var remembered = memories.load()
    @ObservationIgnored private var saving: DispatchWorkItem?
    func memory(_ name: String) -> BrowserMemory { remembered[name] ?? BrowserMemory() }
    func remember(_ name: String, _ change: (inout BrowserMemory) -> Void) {
        change(&remembered[name, default: BrowserMemory()])
        guard saving == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.saveMemories() }
        saving = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
    /// A statement with a password in it is only there for as long as the app is. It never gets into a file.
    private func saveMemories() {
        saving?.cancel(); saving = nil
        try? memories.save(remembered.mapValues { m in var m = m; m.history.removeAll { holdsSecret($0.text) }; if let l = m.last, l.conditions.contains(where: Self.isSecret) { m.last = nil }; return m })
    }
    private static func isSecret(_ c: Condition) -> Bool { switch c { case .sql(let text): holdsSecret(text); case .test(let column, _, let value): !value.isEmpty && holdsSecret("\(column) = '\(value)'") } }

    @ObservationIgnored private var library: PostgresLibrary?
    func theLibrary() async -> PostgresLibrary? {
        if library == nil { let psql = psql; library = await Task.detached(priority: .userInitiated) { PostgresLibrary.find(beside: psql) }.value }
        return library
    }

    // MARK: Connecting

    var psql: String? {
        let folders = (model.environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/homebrew/opt/libpq/bin", "/usr/local/opt/libpq/bin", "/Applications/Postgres.app/Contents/Versions/latest/bin"]
        return folders.lazy.map { $0 + "/psql" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Starts psql in a terminal, or goes back to it.
    func start(_ c: TerminalController, isRunning: Bool) {
        refresh()
        let id = c.id
        guard let t = model.record(id) else { return }
        let d = self[t.database]
        if isRunning {
            // psql is still there and knows everything it needs. Only the way to it may be gone.
            run(c, d, local: t.port, psql ?? "/usr/bin/false")
            if let d, let way = d.way { Task { _ = await model.tunnels.open(way, for: id, wish: t.port ?? d.wish) } }
            return
        }
        guard let d else { model.notices[id] = Notice("“\(t.database ?? "")” isn’t in your databases file any more.", .editDatabases); return }
        guard let psql else { model.notices[id] = Notice("psql isn’t installed on this Mac. “brew install libpq” gets it.", .tryNow("Try Again")); return }
        model.change(id) { $0.allowsChanges = nil; $0.startedCareful = d.isCareful }
        Task {
            guard let local = await wayTo(d, for: id, wish: t.port), model.record(id) != nil else { return }
            model.change(id) { $0.port = d.way == nil ? nil : local }
            model.notices[id] = nil; model.isAway(id, false)
            run(c, d, local: d.way == nil ? nil : local, psql)
        }
    }

    /// The port that leads there, once it does. Says so when that takes long or doesn't work.
    private func wayTo(_ d: Database, for id: String, wish: Int?) async -> Int? {
        guard let way = d.way else { return d.port }
        let slow = Task { try await Task.sleep(for: .seconds(0.7)); model.notices[id] = Notice("Connecting through \(way.machine)…") }
        defer { slow.cancel() }
        switch await model.tunnels.open(way, for: id, wish: wish ?? d.wish) {
        case .open(let port): return port
        case .failed(let why): slow.cancel(); lost(id, "\(d.name): \(way.machine): \(why)"); return nil
        }
    }

    private func run(_ c: TerminalController, _ d: Database?, local: Int?, _ psql: String) {
        let history = model.folders.support.appendingPathComponent("psql"); try? FileManager.default.createDirectory(at: history, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var environment = model.environment.filter { !$0.key.hasPrefix("PG") }.merging(model.keeper.environment) { $1 }.merging(d?.environment(local: local) ?? [:]) { $1 }
        // Long results stop at each page, and stay on the screen afterwards.
        environment["PSQL_PAGER"] = "less -RFX"
        environment["LINGER_TOKEN"] = model.secret.token(for: c.id)
        environment["PSQLRC"] = model.folders.dot.appendingPathComponent("shell/psqlrc").path
        let file = d.map { history.appendingPathComponent($0.name.replacingOccurrences(of: "/", with: "-")).path } ?? ""
        let command = ["/bin/sh", "-c", Self.script, "linger", psql] + (d?.arguments(history: file, ownStart: ownStart(psql)) ?? [])
        c.run(model.keeper.program, model.keeper.attach(c.id, command), environment, model.home)
    }

    /// The start file psql would read by itself. It prefers one for its own version.
    private func ownStart(_ psql: String) -> String? {
        let files = FileManager.default, wish = model.environment["PSQLRC"] ?? ""
        let base: String = wish.isEmpty ? model.home + "/.psqlrc" : (wish as NSString).expandingTildeInPath
        var names = [base], found = glob_t()
        defer { globfree(&found) }
        if glob(base + "-*", 0, nil, &found) == 0, found.gl_pathc > 0 {
            let words = Command.run(psql, ["--version"], seconds: 2).output.split(separator: " ")
            if let version = words.first(where: { $0.first?.isNumber == true }) { names = [base + "-\(version)", base + "-\(version.prefix { $0.isNumber })", base] }
        }
        return names.first { files.isReadableFile(atPath: $0) }
    }

    /// The database itself says whether this connection can only read.
    func began(_ id: String, isReadOnly: Bool) {
        guard let t = model.record(id), t.startedCareful, !isReadOnly else { return }
        model.change(id) { $0.startedCareful = false }
        model.notices[id] = Notice("“\(t.database ?? "")” can’t be opened read-only, most likely because this is the address of a connection pool. Changes are possible here.")
    }

    /// When psql gives up, the reason stays on the screen until someone presses Return.
    private static let script = """
    "$@" && exit 0
    printf '\\n\\033[2m\(waits)\\033[0m '; trap 'exit 0' INT
    read -r _ && printf '\\033]6973;%s;end;%s\\007' "$LINGER_TOKEN" \(again)
    """
    private static let waits = "Press Return to connect again."
    /// Stands for "Return was pressed".
    static let again = 999

    /// Reads off the screen how the connection is doing, whenever psql has been quiet for a moment.
    func look(_ c: TerminalController) {
        guard let t = model.record(c.id) else { return }
        let rows = c.view.rows, line = c.view.lineBeforeCursor, isAway = model.away.contains(c.id)
        if line.hasPrefix(Self.waits) { if !isAway { lost(c.id, psqlProblem(rows, width: c.view.terminalDimensions.cols).map { "\(t.database ?? ""): \($0)" }) } }
        else if psqlIsLost(line) { if model.notices[c.id] == nil { lost(c.id) } }
        else if isAway, psqlWaits(line) { model.isAway(c.id, false); model.notices[c.id] = nil }
        if let isAllowed = psqlAllowsChanges(rows, asStarted: !t.startedCareful), isAllowed != t.allowsChanges { model.change(c.id) { $0.allowsChanges = isAllowed } }
    }

    private func lost(_ id: String, _ why: String? = nil) {
        guard let t = model.record(id) else { return }
        model.isAway(id, true); model.change(id) { $0.allowsChanges = nil }
        model.notices[id] = Notice(why ?? "\(t.database ?? "") lost its connection.", .tryNow("Connect Again"))
    }

    /// Once psql has given up, it only connects again when it is told what to. It still has the rest from when it started.
    private static func again(_ port: Int) -> String { "\\c \"port=\(port) \(Database.staysAlive)\"\r" }

    func connectAgain(_ id: String) {
        guard let c = model.controllers[id], let t = model.record(id) else { return }
        guard psqlIsLost(c.view.lineBeforeCursor), let d = self[t.database] else { c.startOver(); return }
        Task {
            guard let port = await wayTo(d, for: id, wish: t.port), psqlIsLost(c.view.lineBeforeCursor) else { return }
            if d.way != nil { model.change(id) { $0.port = port } }
            model.notices[id] = nil; c.view.send(txt: Self.again(port)); model.focusTerminal()
        }
    }

    // MARK: Changes

    /// Lets someone change data in a database that is read-only, or stops that again.
    func allowChanges(_ id: String, _ isAllowed: Bool) {
        guard let t = model.record(id), let c = model.controllers[id] else { return }
        if psqlIsLost(c.view.lineBeforeCursor) { lost(id); return }
        guard psqlWaits(c.view.lineBeforeCursor) else { model.notices[id] = Notice("Finish or cancel (⌃C) what is in the line first, then try again."); return }
        func go() {
            guard psqlWaits(c.view.lineBeforeCursor) else { return }
            c.view.send(txt: "SET default_transaction_read_only = \(isAllowed ? "off" : "on");\r"); model.focusTerminal()
        }
        guard isAllowed else { go(); return }
        model.ask("Allow changes on “\(model.name(t))”?", "Everything you run there can change real data, until you make it read-only again or connect anew.", "Allow Changes", true) { if $0 { go() } }
    }
}

extension Database {
    var way: Way? { via.map { Way(machine: $0, host: host, port: port) } }
    /// The same port on this Mac every time.
    var wish: Int { 15000 + Int(name.utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) } % 4000) }
}

extension Place {
    /// A machine whose name says that it's production.
    var isCareful: Bool { if case .machine(let name) = self { Database.soundsLikeProduction(name) } else { false } }
}
