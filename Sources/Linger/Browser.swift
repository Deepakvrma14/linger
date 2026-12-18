import AppKit
import LingerCore

struct GridPlace: Hashable { var row, column: Int }

struct GridColumn: Equatable {
    var name: String, type: String, kind: ValueKind
    /// Where it comes from. Nothing when it is worked out.
    var table: UInt32 = 0
    var number = 0
    var column: Column?
    /// The row it names in another table.
    var link: Link?
    var isKey = false
    var values: [String] { column?.values ?? [] }
}

/// What is remembered about a database between two days: never its contents, only where you were and what you typed.
struct BrowserMemory: Codable, Equatable, Sendable {
    struct Typed: Codable, Equatable, Sendable { var text: String, at: Date }
    var last: Look?
    var recent: [TableName] = []
    var history: [Typed] = []
    /// About a server: what is on it, and which ones were used last.
    var databases: [String]?
    var recentDatabases: [String]?
}

/// One result. Going back brings it up as it was.
@MainActor @Observable final class Page {
    enum Total: Equatable { case exact(Int), about(Double), over(Int) }
    /// Which rows of which table. Nil for a statement of someone's own.
    fileprivate(set) var look: Look?
    fileprivate(set) var sql: String
    fileprivate(set) var table: Relation?
    fileprivate(set) var facts: TableFacts?
    fileprivate(set) var columns: [GridColumn] = []
    fileprivate(set) var rows: [[String?]] = []
    fileprivate(set) var hasMore = false
    fileprivate(set) var total: Total?
    fileprivate(set) var seconds = 0.0
    /// Goes up whenever the rows are different ones, so that the grid knows.
    fileprivate(set) var version = 0
    /// The order someone has put a finished result in.
    fileprivate(set) var sorted: Look.Order?
    /// More rows could not be had, so scrolling doesn't ask for them over and over.
    @ObservationIgnored fileprivate var isStuck = false
    /// How much had been changed here when its rows were read.
    @ObservationIgnored fileprivate var readAt = 0
    /// It did something, so it isn't run again just to show it.
    fileprivate(set) var isOnce = false
    /// Tables of which each row here has only one row in it, so it is clear which one to change.
    fileprivate(set) var single: Set<UInt32> = []
    /// How dates are written in it.
    @ObservationIgnored fileprivate(set) var spelling: Spelling?
    var showsStructure = false
    var cursor: GridPlace? { didSet { if cursor != nil { lost = nil }; if cursor != oldValue { onCursor() } } }
    /// The other corner when several cells are chosen.
    var anchor: GridPlace?
    /// Where the chosen row was that is gone now. The next key goes on from there.
    @ObservationIgnored var lost: GridPlace?
    @ObservationIgnored var onCursor: () -> Void = {}
    @ObservationIgnored var scroll = NSPoint.zero
    /// Set by hand.
    var widths: [String: Double] = [:]
    /// "200 of about 1.2m rows"
    var countWords: String {
        let n = longCount(rows.count), s = rows.count == 1 && !hasMore ? "row" : "rows"
        switch total {
        case _ where !hasMore: return "\(n) \(s)"
        case .exact(let all): return "\(n) of \(longCount(all)) rows"
        case .about(let all): return "\(n) of about \(shortCount(all)) rows"
        case .over, nil: return look == nil ? "The first \(n) rows" : "\(n) rows, and more"
        }
    }
    init(_ sql: String, look: Look? = nil) { self.sql = sql; self.look = look }
}

/// One database, looked at like a website: a table is a page, ids are links, and the statement on top is its address.
@MainActor @Observable final class Browser {
    enum Phase: Equatable { case opening(String), open, failed(String) }
    /// `isDone`: something has been done. Otherwise it only says how things are.
    struct Remark { var text: String; var button: String?; var isDone = true; fileprivate var action: Action? }
    fileprivate enum Action { case file(URL), putBack([RowChange], Spelling?) }
    /// Rows of another table that name the chosen one.
    struct Reference: Identifiable, Equatable { var id: String { link.name + link.target.joined() }; var table: Relation, link: Link, value: String, count: Int? }
    typealias Problem = Postgres.Problem
    /// What someone is asked before it goes on. It is a part of the message that says it: whatever takes that away takes the question along, and then nobody has agreed to anything.
    struct Question: Equatable, Sendable {
        /// What was going to be done.
        var about: [RowChange]
        /// What someone else has made of these rows, as far as it has been said.
        var news: [Waiting.News] = []
        /// Only which columns these are has been said. So it is about whatever is in them, in all rows of that kind.
        var isWhatever = false
        /// What goes along with it.
        var along: [Postgres.Along] = []
        /// It is about the way back from something that has been saved.
        var isBack = false
    }

    /// As the file calls it. For one of many on a server, with its own name behind: "dev/billing".
    let name: String
    private(set) var phase = Phase.opening("Connecting…")
    private(set) var catalog: Catalog?
    private(set) var page = Page("")
    private(set) var isBusy = false
    /// It takes long enough to say so.
    private(set) var isSlow = false
    private(set) var isInTransaction = false
    private(set) var isTransactionBroken = false
    /// What stands in the line above the rows.
    var sql = "" {
        didSet {
            guard sql != oldValue else { return }
            if !isRecalling { writtenAt = list.last }
            if problem != nil { problem = nil; problemRange = nil }
            // Someone goes on from there. What they had begun before can be found with ↑, too.
            if !isRecalling, isRecalled { recalled = nil; if let b = beforeRecall { remember(b) } }
        }
    }
    /// The latest change in the rows when someone wrote in the line.
    @ObservationIgnored private var writtenAt = 0
    /// Everything that has been changed and isn't saved, in whatever table. The rows on screen only show it, and the line can say it.
    private var list = Waiting()
    /// In the order in which it has to happen.
    var waiting: [RowChange] { list.all }
    /// Where the latest change stands in the line, when that shows them.
    var latest: NSRange? { list.latest }
    /// The line is about what waits, and not about the page.
    private var isAboutChanges = false
    /// What waits, as the line says it.
    private var asked = ""
    /// Where they are on screen, and the rows that will be gone.
    private(set) var changed: [GridPlace: String?] = [:]
    private(set) var going: Set<Int> = []
    /// What of it can be seen in the rows.
    private var seen: Set<RowChange.ID> = []
    /// The file that all rows are being written to.
    private(set) var saving: String?
    private(set) var problem: Problem? { didSet { if problem?.question != nil { askedAt = Date() } } }
    private(set) var problemRange: NSRange?
    private(set) var remark: Remark?
    var showsDetails = false { didSet { if showsDetails != oldValue { findReferences() } } }
    private(set) var references: [Reference] = []
    /// The columns of every table, for suggestions.
    private(set) var columnNames: [UInt32: [String]] = [:]
    /// How large the databases on this server are.
    private(set) var sizes: [String: Double] = [:]

    @ObservationIgnored private unowned let model: Model
    @ObservationIgnored private var main: Postgres?
    @ObservationIgnored private var aside: Postgres?
    private var back: [Page] = []
    private var forward: [Page] = []
    private var known: [UInt32: TableFacts] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var mustFinish = false
    @ObservationIgnored private var opening: Task<Result<Postgres, Problem>, Never>?
    @ObservationIgnored private var lastUsed = Date()
    @ObservationIgnored private var resting: DispatchWorkItem?
    @ObservationIgnored private var isClosed = false
    /// What is being changed right now, or will be next.
    private var underway: [String] = []
    /// Went wrong after someone had gone elsewhere.
    @ObservationIgnored private var unheard: Problem?
    /// Goes up with everything that changes something, so that what was read before is read again.
    @ObservationIgnored private var changes = 0
    /// Something was set for this very connection, or lives in it.
    @ObservationIgnored private var hasSettings = false
    /// That is gone with its connection, so the same name can mean another table now.
    @ObservationIgnored private var mustLearn = false
    private func forgetSettings() { if hasSettings { hasSettings = false; mustLearn = true; changes += 1 } }
    /// Goes up when something could not be changed.
    @ObservationIgnored private var failures = 0
    /// As the file had it when this was opened.
    @ObservationIgnored private var opened: Database?
    /// What is between here and the server takes no settings.
    @ObservationIgnored private var isDeaf = false
    @ObservationIgnored private var exporter: Postgres?
    @ObservationIgnored private var stopsSaving = false
    @ObservationIgnored private var recalled: Int?
    @ObservationIgnored private var isRecalling = false
    /// What someone had begun to write before that, if anything.
    @ObservationIgnored private var beforeRecall: String?
    @ObservationIgnored private var referenceTurn = 0
    /// What to show once it is open.
    @ObservationIgnored private var wanted: Look?
    /// The one someone was in before, on another server that may have it too.
    @ObservationIgnored private var wantedDatabase: String?

    init(_ name: String, model: Model) { self.name = name; self.model = model; page.onCursor = { [weak self] in self?.findReferences() } }

    var database: Database? { model.databases[name] }
    /// Which one in the file it belongs to.
    var entry: String { model.databases.entry(of: name) }
    /// Nil when it is about a whole server.
    var databaseName: String? { let e = entry; return database?.database ?? (name == e ? nil : String(name.dropFirst(e.count + 1))) }
    /// There is nothing to look at yet, only databases to choose from.
    var isServer: Bool { database.map { $0.database == nil } ?? false }
    /// Its place in the file names a server, and someone has chosen this one there.
    var isOnServer: Bool { model.databases[entry].map { $0.database == nil } ?? false }
    var hasSeveral: Bool { isServer || (catalog.map { $0.databases.count { $0 != Database.always } > 1 } ?? (name != entry)) }
    var isConnected: Bool { main?.isOpen == true }
    /// The database someone has in mind. It stays the same when a server in between doesn't have it.
    var meant: String? { wantedDatabase ?? databaseName }
    /// What is looked at, or will be.
    var carried: Look? { page.look ?? wanted }
    /// What was opened like that stays like that, also when the file calls it something else by now.
    var isCareful: Bool { model.databases.isCareful(name) || opened?.isCareful == true }
    /// It leads somewhere else than the file says by now.
    var isOutdated: Bool { opened.map { o in database.map { $0 != o } ?? false } ?? false }
    var isChanging: Bool { !underway.isEmpty }
    var isSaving: Bool { jobs.contains(where: \.isSave) }
    /// How many changes aren't saved.
    var unsaved: Int { list.count }
    /// Those that can't be seen right now. A new row isn't anywhere but in the line.
    var hidden: [RowChange] { waiting.filter { $0.kind == .new ? !isAboutChanges : !seen.contains($0.id) } }
    /// Where they are, with how many there are in each table. Nothing when all of them are in what is shown.
    var places: [(table: String, count: Int)] {
        let here = tables
        guard !waiting.allSatisfy({ here.contains($0.table.id) }) else { return [] }
        return waiting.reduce(into: [(table: String, count: Int)]()) { all, c in if let i = all.firstIndex(where: { $0.table == c.table.label }) { all[i].count += c.count } else { all.append((c.table.label, c.count)) } }
    }
    /// The tables that are on screen.
    private var tables: Set<UInt32> { Set(page.columns.map(\.table) + [page.table?.id].compactMap(\.self)) }
    /// Something would be lost with it.
    var isUnfinished: Bool { isInTransaction || isChanging || unsaved > 0 || saving != nil }
    /// What stands in the line when nobody has written in it.
    private var own: String { isAboutChanges ? asked : page.sql }
    /// Someone has written something in the line.
    var isDraft: Bool { line != own }
    /// The line has been put in order while someone was writing in it, so the cursor belongs to the word it was at.
    @ObservationIgnored var keepsCursor = false
    /// The line says what waits, and nobody has written in it.
    var showsChanges: Bool { isAboutChanges && line == asked }
    /// What waits, as someone has written it differently here. Nil when there is something else in it, too, or nothing.
    private func changes(in text: String?) -> [RowChange]? {
        guard isAboutChanges, let text, text.trimmingCharacters(in: .whitespacesAndNewlines) != asked else { return nil }
        let r = list.read(SQLText(text).statements); return r.typed.isEmpty && !r.changes.isEmpty ? r.changes : nil
    }
    private var edited: [RowChange]? { changes(in: sql) }
    /// Return in the line saves what stands there.
    var savesFromLine: Bool { showsChanges || edited != nil }
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var history: [BrowserMemory.Typed] { _ = page; return model.databases.memory(entry).history }
    var recent: [Relation] { _ = page; return model.databases.memory(name).recent.compactMap { catalog?[$0] } }
    var suggester: SQLSuggester? { catalog.map { SQLSuggester(catalog: $0, columns: columnNames, facts: known, recent: model.databases.memory(name).recent) } }
    private static let heap = 200, most = 1000

    // MARK: Connecting

    /// Another database was on screen before: the same table here, if there is one. `isChosen`: someone has asked for this very database.
    func come(from other: Browser?, isChosen: Bool) {
        let look = other?.carried
        wantedDatabase = isChosen ? nil : other.flatMap { $0.entry == entry ? nil : $0.meant }; if main != nil { rest() }
        if phase == .open { if isServer { wanted = look ?? wanted; model.databases.arrived(at: self) } else if let look, look != page.look { go(to: look) }; return }
        wanted = look ?? model.databases.memory(name).last; isComing = look != nil
        if case .opening = phase, task != nil { return }
        tryAgain()
    }
    @ObservationIgnored private var isComing = false

    func tryAgain() {
        phase = .opening("Connecting…"); problem = nil; model.databases.refresh()
        guard !isClosed else { return }
        begin { [self] (job: Job) async throws(Problem) in
            do throws(Problem) { try await learn() } catch { if !error.wasStopped, name != entry, error.text.contains("does not exist"), error.text.contains("database ") { model.databases.isGone(self); return }; throw error }
            phase = .open
            if isServer { model.databases.arrived(at: self); measure(); return }
            Task { await learnColumns() }
            if isDeaf, let path = database?.settings["search_path"] { note("This is a connection pool, and it doesn’t take “schema = \(path)”. A name alone can mean a table in another schema here.") }
            if let wanted { self.wanted = nil; try await show(wanted, job, isFirst: true) }
        }
    }

    /// The tables can have changed from outside.
    func learnAgain() { begin { [self] (job: Job) async throws(Problem) in try await learn(); Task { await learnColumns() }; if let t = page.table.flatMap({ catalog?[$0.tableName] }) { page.table = t; page.facts = try await facts(of: t) }; mark() } }
    func leave() { model.databases.leave(self) }

    /// What is in it.
    private func learn() async throws(Problem) {
        let a = try await ask { (p) async throws(Problem) in try await p.look(Catalog.query, seconds: 20) }
        guard let json = a.rows.first?.first ?? nil, let c = try? Catalog(json: json) else { throw Problem(text: "The list of tables can’t be read.") }
        catalog = c; known = [:]; model.databases.learned(self)
        // What is on screen can be changed as before.
        for id in tables { if let t = c[id] { _ = try await facts(of: t) } }
    }
    /// How to get in is different now, and that is tried at once. What waits stays, and whatever only lives in the connection it was done in keeps that one.
    func signInAnew() {
        guard !isChanging else { return }
        begin { [self] (job: Job) async throws(Problem) in
            let isInside = main.map { $0.transaction != .none } ?? false
            if !isInside, !hasSettings { main?.close(); aside?.close(); main = nil; aside = nil }
            if main?.transaction != .failed { try await learn() }; mark()
        }
    }
    /// Whether it is still the same database with that.
    func stays(with d: Database) -> Bool { opened.map(d.leadsTo) ?? false }
    /// Finds out how large the databases on this server are.
    func measure() {
        Task { if let a = await beside({ (p) async throws(Problem) in try await p.look(Catalog.sizesQuery, seconds: 10) }), let json = a.rows.first?.first ?? nil, let all = try? JSONDecoder().decode([String: Double].self, from: Data(json.utf8)) { sizes = all } }
    }
    func note(_ text: String) { remark = Remark(text: text, isDone: false) }
    private func learnColumns() async {
        guard let a = await beside({ (p) async throws(Problem) in try await p.look(Catalog.columnsQuery, seconds: 20) }), let json = a.rows.first?.first ?? nil, let all = try? JSONDecoder().decode([String: [String]].self, from: Data(json.utf8)) else { return }
        columnNames = Dictionary(uniqueKeysWithValues: all.compactMap { k, v in UInt32(k).map { ($0, v) } })
    }

    private var user: String { "browser " + name }

    private func connect() async -> Result<Postgres, Problem> {
        // What is on screen belongs to the database it came from, and so does everything that is done with it. The file can say something else by now, and only a new password is taken from it.
        let now = database
        guard let d = now.flatMap({ n in opened.map(n.leadsTo) ?? true ? n : nil }) ?? (now == nil && !isUnfinished ? nil : opened) else { return .failure(Problem(text: "“\(name)” isn’t in your databases file any more.", isLost: true)) }
        opened = d
        guard let library = await model.databases.theLibrary() else { return .failure(Problem(text: "This needs Postgres’ own library, which comes with psql. “brew install libpq” gets it.", isLost: true)) }
        var local: Int?
        if let way = d.way {
            if case .opening = phase { phase = .opening("Connecting through \(way.machine)…") }
            switch await model.tunnels.open(way, for: user, wish: d.wish) { case .open(let port): local = port; case .failed(let why): return .failure(Problem(text: "\(way.machine): \(why)", isLost: true)) }
        }
        var parameters = d.parameters(local: local), first: Problem?
        // To see which databases there are, any of them will do.
        var others = d.database == nil ? [d.user, "template1"].compactMap(\.self) : []
        while true {
            let p = Postgres(library)
            do { try await p.open(parameters); if isClosed { p.close() }; return .success(p) } catch {
                // A connection pool takes no settings. Nothing can be changed here anyway, so it works without them.
                if parameters["options"] != nil, error.text.contains("connection pool") { parameters["options"] = nil; isDeaf = true }
                else if let next = others.first, ["does not exist", "permission denied for database", "pg_hba.conf"].contains(where: error.text.contains) { others.removeFirst(); parameters["dbname"] = next; first = first ?? error }
                else { return .failure(first ?? error) }
            }
        }
    }

    private func connection() async throws(Problem) -> Postgres {
        if let main, main.isOpen { return main }
        if hasSettings { forgetSettings(); main = nil; throw Problem(text: "The connection broke off, and with it what was set for it. So this wasn’t run. Set it again first, or run this without it.", isLost: true) }
        let open = opening ?? Task { await connect() }
        opening = open; let r = await open.value; opening = nil
        let p = try r.get(); main = p; return p
    }

    /// Asks the connection, and opens a new one when it is gone. Only for what does no harm when it is done twice.
    private func ask<T: Sendable>(_ what: (Postgres) async throws(Problem) -> T) async throws(Problem) -> T {
        rest(); defer { rest() }
        let p = try await connection(), wasInside = p.transaction != .none
        do { return try await what(p) } catch {
            guard error.isLost, !isClosed else { throw error }
            main = nil
            if wasInside { forgetSettings(); throw Problem(text: Self.lostTransaction, isLost: true) }
            guard !error.wasStopped, !error.isUnknown else { throw error }
            let again = try await connection(); return try await what(again)
        }
    }
    private static let lostTransaction = "The connection broke off, and the open transaction with it. Nothing of it was kept.", lost = "The connection broke off. Look whether this was done before you run it again."

    /// For what is found out besides. It has a connection of its own, so that it never holds up a click. What was set in the other one doesn't count there.
    private func beside<T: Sendable>(_ what: (Postgres) async throws(Problem) -> T) async -> T? {
        guard !isClosed, !isInTransaction, !hasSettings else { return nil }
        if aside?.isOpen != true { guard case .success(let p) = await connect() else { return nil }; if aside?.isOpen == true { p.close() } else { aside = p } }
        guard let p = aside else { return nil }
        return try? await what(p)
    }

    /// A connection nobody uses is let go after a while. The next click opens it again.
    private func rest() {
        lastUsed = Date(); resting?.cancel()
        let work = DispatchWorkItem { [weak self] in guard let self else { return }; if isBusy || isInTransaction || hasSettings || saving != nil { rest() } else { letGo() } }
        resting = work; DispatchQueue.main.asyncAfter(deadline: .now() + (model.databases.shown === self ? 600 : model.databases.restsAfter), execute: work)
    }
    /// Another one is in the window now.
    func isLeft() { if main != nil || aside != nil || isBusy { rest() } }
    private func letGo() { main?.close(); aside?.close(); main = nil; aside = nil; model.tunnels.release(user) }
    /// The Mac has slept or changed networks.
    func renew() { guard !isInTransaction, !hasSettings, !isBusy else { return }; main?.close(); aside?.close(); main = nil; aside = nil }
    func close() { if !isClosed { keepDraft() }; isClosed = true; turn += 1; resting?.cancel(); exporter?.close(); letGo() }

    // MARK: One thing at a time

    /// What is being done. `changing`: the statements, once it is clear that they change something.
    /// `line`: what stood above the rows at the time. `wish`: what it is going to save. `isUnwanted`: all of that has been taken back.
    private final class Job { let number: Int, line: String, isSave: Bool, start = Date(); var wish: [RowChange], changing: String?, isStopped = false, isUnwanted = false; init(_ number: Int, _ changing: String?, _ line: String, _ wish: [RowChange]) { self.number = number; self.changing = changing; self.line = line; self.wish = wish; isSave = !wish.isEmpty } }
    /// Whether what was begun is still what is wanted.
    private func isCurrent(_ job: Job) -> Bool { turn == job.number }
    /// What is being done, and what comes after it.
    private var jobs: [Job] = []

    /// A new wish takes the place of one that is still being looked up. What changes something is always done, and always heard of, whatever is clicked meanwhile.
    private func begin(changing text: String? = nil, saving wish: [RowChange] = [], isQuiet: Bool = false, _ body: @escaping @MainActor (Job) async throws(Problem) -> Void) {
        turn += 1; let job = Job(turn, text, sql, wish), old = task
        if isBusy, !mustFinish { main?.stop(isAsked: false) }
        if let text { underway.append(text) }
        jobs.append(job)
        isBusy = true; changing = nil; if !isQuiet { problem = nil; problemRange = nil; remark = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in if let self, isCurrent(job), isBusy { isSlow = true } }
        task = Task { [weak self] in
            await old?.value
            guard let self else { return }
            defer { jobs.removeAll { $0 === job } }
            guard isCurrent(job) || job.changing != nil, !isClosed else { return }
            mustFinish = job.changing != nil
            do throws(Problem) { if mustLearn { try await learn(); mustLearn = false }; try await body(job) } catch { failed(error, job) }
            mustFinish = false; if let text = job.changing, let i = underway.firstIndex(of: text) { underway.remove(at: i) }
            isInTransaction = main.map { $0.transaction != .none } ?? false; isTransactionBroken = main?.transaction == .failed
            guard isCurrent(job) else { return }
            hear()
            isBusy = false; isSlow = false; changing = nil
        }
    }
    /// Says what went wrong while someone was elsewhere. A question about something that doesn't wait any more isn't one.
    private func hear() {
        guard var u = unheard else { return }
        unheard = nil
        if let q = u.question, isMoot(q) { return }
        if let problem { u.hint = [u.hint, problem.text].compactMap(\.self).joined(separator: " ") }
        problem = u; problemRange = nil
    }
    /// Nothing waits any more for the rows and columns it is about.
    private func isMoot(_ q: Question) -> Bool { !q.isBack && Waiting.about(q.about, in: list.all).isEmpty }
    /// Ends all of it. Between two statements of a script, the server has nothing to stop.
    func stop() { guard isBusy else { return }; for j in jobs { j.isStopped = true }; main?.stop() }
    /// Ends a save, or keeps it from beginning. What is being done before it goes on.
    private func stopSave(isUnwanted: Bool = false) {
        for j in jobs where j.isSave { j.isStopped = true; j.isUnwanted = j.isUnwanted || isUnwanted }
        if jobs.first?.isSave == true { main?.stop() }
    }

    /// `isNews`: false when someone has stopped it themselves.
    private func failed(_ p: Problem, at range: NSRange? = nil, _ job: Job, isNews: Bool = true) {
        let isNews = isNews && job.changing != nil
        if isNews { failures += 1 }
        guard isCurrent(job) else { if isNews { unheard = p }; return }
        if catalog == nil { phase = .failed(p.text); return }
        problem = p.wasStopped ? Problem(text: "Stopped.") : p.isTooSlow ? Self.slow(p) : p
        problemRange = range
    }

    private static func slow(_ p: Problem) -> Problem {
        p.limit.map { Problem(text: "This took more than \($0 == 1 ? "a second" : "\(Int($0)) seconds"). Narrow it down, or write the statement yourself: then it may take as long as it needs.", hint: p.hint) } ?? Problem(text: "This took longer than the database allows.", detail: p.text, hint: p.hint)
    }

    // MARK: Going somewhere

    func go(to t: Relation, structure: Bool = false) { begin { [self] (job: Job) async throws(Problem) in let f = try await facts(of: t); try await show(Look.opening(t, f), job, structure: structure) } }
    func go(to look: Look) { begin { [self] (job: Job) async throws(Problem) in try await show(look, job) } }

    private func show(_ look: Look, _ job: Job, structure: Bool = false, isFirst: Bool = false, isTyped: Bool = false, after: (Page) -> Void = { _ in }) async throws(Problem) {
        guard let catalog else { return }
        guard let t = catalog[look.table] else {
            if isFirst, !isComing { return }
            note("\(name) has no table called \(look.table.name)."); return
        }
        let f = try await facts(of: t)
        var look = look, missing: [String] = []
        // What isn't here can't be asked for. That happens when the table of one database is looked at in another.
        look.conditions.removeAll { if case .test(let c, _, _) = $0, f[c] == nil { missing.append(c); return true }; return false }; look.order.removeAll { f[$0.column] == nil }
        let p = Page(look.sql(in: catalog, f) ?? "", look: look); p.table = t; p.facts = f; p.showsStructure = structure
        try await load(p)
        guard isCurrent(job) else { return }
        after(p); enter(p, job, isTyped: isTyped)
        if !missing.isEmpty { note("There is no \(missing.formatted(.list(type: .and))) in \(t.name) here, so it doesn’t narrow anything down.") }
    }

    /// Fetches the first rows of a page, or all it had.
    private func load(_ p: Page, atLeast: Int = 0) async throws(Problem) {
        guard let look = p.look, let catalog else { return }
        let size = max(Self.heap, atLeast)
        guard let sql = look.page(in: catalog, p.facts, from: 0, count: size + 1) else { return }
        let a = try await ask { (c) async throws(Problem) in try await c.look(sql, seconds: 30) }
        replaceRows(of: p) { p.columns = columns(a.columns); p.rows = Array(a.rows.prefix(size)); p.hasMore = a.rows.count > size; p.isStuck = false; p.seconds = a.seconds; p.single = p.table.map { [$0.id] } ?? []; p.spelling = a.spelling; p.readAt = changes; p.version += 1 }
        let n = p.rows.count
        p.total = !p.hasMore ? .exact(n) : look.conditions.isEmpty && look.search.isEmpty && look.limit == nil ? p.table?.rows.map { .about(max($0, Double(n + 1))) } : .over(n)
        if p.hasMore { count(p) }
    }

    /// Counts all of them, as long as that is quick.
    private func count(_ p: Page) {
        guard let look = p.look, let catalog, look.limit == nil, (p.table?.rows ?? 0) < 2_000_000 || !look.conditions.isEmpty, let sql = look.count(in: catalog, p.facts) else { return }
        Task { if let a = await beside({ (c) async throws(Problem) in try await c.look(sql, seconds: 3) }), let n = (a.rows.first?.first ?? nil).flatMap({ Int($0) }) { p.total = .exact(n) } }
    }

    /// The next rows, when someone gets near the end.
    func more() {
        guard let look = page.look, page.hasMore, !page.isStuck, !isBusy, let catalog, let sql = look.page(in: catalog, page.facts, from: page.rows.count, count: Self.heap + 1) else { return }
        let p = page
        begin(isQuiet: true) { [self] (job: Job) async throws(Problem) in
            p.isStuck = true
            let a = try await ask { (c) async throws(Problem) in try await c.look(sql, seconds: 30) }
            p.isStuck = false
            // Someone has changed the table meanwhile, so these rows don't go with the others.
            guard a.columns.map(\.name) == p.columns.map(\.name), a.spelling == p.spelling else { if let t = p.table { known[t.id] = nil }; try await readAgain(p); return }
            p.rows += a.rows.prefix(Self.heap); p.hasMore = a.rows.count > Self.heap; p.version += 1; if !p.hasMore { p.total = .exact(p.rows.count) }; if p === page { mark() }
        }
    }

    private func columns(_ fields: [Postgres.Field]) -> [GridColumn] {
        fields.map { f in
            let facts = known[f.table], c = facts?.columns.first { $0.number == f.number }, choice = catalog?.enums.first { $0.id == f.type }, type = c?.type ?? typeName(f.type) ?? choice?.name ?? ""
            return GridColumn(name: f.name, type: shortType(type), kind: choice != nil ? .choice : c?.kind ?? ValueKind(type: type), table: f.table, number: f.number, column: c, link: c.flatMap { facts?.link(of: $0.name) }, isKey: c.map { facts!.primaryKey.contains($0.name) } ?? false)
        }
    }

    private func facts(of t: Relation, isBeside: Bool = false) async throws(Problem) -> TableFacts {
        if let f = known[t.id] { return f }
        let sql = TableFacts.query(t.id)
        let a = isBeside ? await beside { (c) async throws(Problem) in try await c.look(sql, seconds: 15) } : try await ask { (c) async throws(Problem) in try await c.look(sql, seconds: 15) }
        guard let json = a?.rows.first?.first ?? nil, let f = try? TableFacts(json: json, enums: catalog?.enums ?? []) else { throw Problem(text: "The columns of \(t.name) can’t be read.") }
        known[t.id] = f; return f
    }

    private func enter(_ p: Page, _ job: Job, isTyped: Bool = false) {
        onLeave()
        // Someone has gone on writing while this was on its way.
        let isWriting = isDraft && sql != job.line, isTaken = isWriting || leaveLine()
        if !isWriting, !isTyped { onShow(job.start) }
        // The same thing again is no step of its own.
        if page.sql != p.sql, !page.sql.isEmpty || !back.isEmpty { back.append(page); forward = []; if back.count > 30 { back.removeFirst() } } else { p.scroll = page.scroll; p.widths = page.widths }
        if page.look?.table == p.look?.table, p.look != nil { p.widths = page.widths; p.scroll.x = page.scroll.x; p.showsStructure = p.showsStructure || page.showsStructure && page.sql == p.sql }
        shown(p, keepsLine: isWriting); if !isTaken { sayUntaken() }
        if let look = p.look { model.databases.remember(name) { m in m.last = look; m.recent.removeAll { $0 == look.table }; m.recent.insert(look.table, at: 0); m.recent = Array(m.recent.prefix(12)) } }
    }
    private func shown(_ p: Page, keepsLine: Bool = false) {
        page.onCursor = {}; page = p; p.onCursor = { [weak self] in self?.findReferences() }
        showLine(aboutChanges: false, isForced: !keepsLine); problem = nil; problemRange = nil; findReferences()
    }
    /// What is in the database at a glance.
    func showOverview() { if !page.sql.isEmpty { step(to: Page("")) { back.append($0); forward = [] } } }
    func goBack() { guard let p = back.popLast() else { return }; step(to: p) { forward.append($0) } }
    func goForward() { guard let p = forward.popLast() else { return }; step(to: p) { back.append($0) } }
    private func step(to p: Page, _ leave: (Page) -> Void) {
        if isBusy, !isChanging { turn += 1; main?.stop(isAsked: false); isBusy = false; isSlow = false; changing = nil }
        onLeave(); let isTaken = leaveLine(); leave(page); remark = nil; shown(p); if !isTaken { sayUntaken() }; onShow(Date()); hear()
        if p.look != nil, p.readAt != changes { begin(isQuiet: true) { [self] (job: Job) async throws(Problem) in try await readAgain(p) } }
    }
    /// Rows can have changed since.
    func reload() {
        guard !page.isOnce else { return }
        let p = page
        guard p.look != nil else { if !p.sql.isEmpty { let isTaken = leaveLine(); showLine(aboutChanges: false, isForced: true); perform(SQLText(p.sql).statements, isAgain: true); if !isTaken { sayUntaken() } }; return }
        begin { [self] (job: Job) async throws(Problem) in if let t = p.table { known[t.id] = nil }; try await readAgain(p) }
    }
    /// The same rows, as they are now. A statement of someone's own is only run again when it was quick.
    private func readAgain(_ p: Page) async throws(Problem) {
        defer { keepCursor(p); if p === page { mark(); findReferences() } }
        if p.look != nil {
            if let t = p.table.flatMap({ catalog?[$0.tableName] }) { p.table = t; p.facts = try await facts(of: t) }
            // It can need the name of its schema by now, or not any more.
            if let catalog, let new = p.look?.sql(in: catalog, p.facts), new != p.sql { let isShown = p === page && sql == p.sql; p.sql = new; if isShown { sql = new } }
            try await load(p, atLeast: p.rows.count)
        } else if !p.sql.isEmpty, !p.isOnce, p.seconds < 2 {
            let sql = p.sql, a = try await ask { (c) async throws(Problem) in try await c.read(sql, limit: Self.most) }
            guard a.columns.count == p.columns.count else { return }
            replaceRows(of: p) { p.rows = a.rows; p.hasMore = a.hasMore; p.total = a.hasMore ? nil : .exact(a.rows.count); p.spelling = a.spelling; p.readAt = changes; arrange(p); p.version += 1 }
        }
    }
    /// What tells a row from the others on screen: the keys in it, or else all of it.
    private func sign(of row: Int, in p: Page) -> (words: [Exact], isKey: Bool) {
        guard p.rows.indices.contains(row) else { return ([], false) }
        let keys = p.single.sorted().compactMap { id in (known[id] ?? (p.table?.id == id ? p.facts : nil))?.key(of: record(row, of: id, in: p)) }
        return keys.isEmpty ? (p.rows[row].map { Exact($0) }, false) : (keys.map { Exact($0) }, true)
    }
    /// The rows can be in other places afterwards. What was chosen are still the same ones, or nothing is chosen any more. It counts what is chosen at this moment, not when someone began to read them again.
    private func replaceRows(of p: Page, _ body: () -> Void) {
        let at = p.cursor, other = p.anchor, rows = at.map { c in min(c.row, other?.row ?? c.row)...max(c.row, other?.row ?? c.row) }, chosen = rows?.map { sign(of: $0, in: p) } ?? []
        body()
        guard let at, let rows, let first = chosen.first else { return }
        func fits(_ r: Int) -> Bool { r + chosen.count <= p.rows.count && chosen.indices.allSatisfy { sign(of: r + $0, in: p).words == chosen[$0].words } }
        guard !fits(rows.lowerBound) else { return }
        if let r = p.rows.indices.first(where: { sign(of: $0, in: p).words == first.words && fits($0) }) { let d = r - rows.lowerBound; p.cursor = GridPlace(row: at.row + d, column: at.column); p.anchor = other.map { GridPlace(row: $0.row + d, column: $0.column) }; return }
        let mine = chosen[at.row - rows.lowerBound]; p.anchor = nil
        if let r = p.rows.indices.first(where: { sign(of: $0, in: p).words == mine.words }) { p.cursor = GridPlace(row: r, column: at.column) } else if mine.isKey { p.lost = at; p.cursor = nil }
    }
    private func keepCursor(_ p: Page) { if let c = p.cursor, c.row >= p.rows.count || c.column >= p.columns.count { p.cursor = nil; p.anchor = nil } }

    func askWhereToSave() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = (page.table?.name ?? "result") + ".csv"; panel.canCreateDirectories = true
        panel.begin { [weak self] answer in if answer == .OK, let url = panel.url { self?.save(to: url) } }
    }
    /// All rows there are, not only those that have been loaded. It has a connection of its own, so that everything else goes on meanwhile.
    func save(to file: URL) {
        guard !page.sql.isEmpty, !page.isOnce, saving == nil else { return }
        let sql = page.sql; saving = file.lastPathComponent; stopsSaving = false; problem = nil; remark = nil
        func say(_ n: Int) { remark = Remark(text: "\(n == 1 ? "1 row" : "\(longCount(n)) rows") saved to \(file.lastPathComponent)", button: "Show It", action: .file(file)) }
        // An open transaction, or what was set for a connection, isn't known to any other.
        if isInTransaction || hasSettings {
            begin(changing: "save " + file.path) { [self] (job: Job) async throws(Problem) in
                defer { saving = nil }
                say(try await ask { (c) async throws(Problem) in try await c.save(sql, to: file) })
            }
            return
        }
        Task {
            defer { saving = nil; exporter?.close(); exporter = nil }
            do throws(Problem) {
                let c = try await connect().get(); exporter = c; if stopsSaving || isClosed { return }
                say(try await c.save(sql, to: file))
            } catch { if !error.wasStopped, !isClosed { problem = error; problemRange = nil } }
        }
    }
    func stopSaving() { stopsSaving = true; if let exporter { exporter.stop() } else { stop() } }

    // MARK: Which rows

    /// Asked for and not there yet. The next click goes on from here.
    @ObservationIgnored private var changing: Look?
    private func change(_ body: (inout Look, Relation, TableFacts) -> Void) {
        guard let now = changing ?? page.look, let t = page.table, let f = page.facts else { return }
        var look = now; body(&look, t, f); if look != now { go(to: look); changing = look }
    }
    func add(_ c: Condition) { add([c]) }
    func add(_ all: [Condition]) { change { l, _, _ in for c in all where !l.conditions.contains(c) { l.conditions.append(c) } } }
    func replace(_ old: Condition, with new: [Condition]) { change { l, _, _ in if let i = l.conditions.firstIndex(of: old) { l.conditions.replaceSubrange(i...i, with: new.filter { $0 == old || !l.conditions.contains($0) }) } } }
    func remove(_ c: Condition) { change { l, _, _ in l.conditions.removeAll { $0 == c } } }
    func clearConditions() { change { l, _, _ in l.conditions = []; l.search = "" } }
    func search(_ words: String) { change { l, _, _ in l.search = words } }

    /// Up, down and back to how it was, or the way that is asked for.
    func sort(by column: String, isDown: Bool? = nil) {
        guard page.look == nil else { change { l, t, f in if let isDown { l.order = [Look.Order(column, isDown: isDown, nullsLast: isDown && f[column]?.isRequired != true)] } else { l.sort(by: column, t, f) } }; return }
        guard page.columns.contains(where: { $0.name == column }) else { return }
        page.sorted = Look.Order(column, isDown: isDown ?? (page.sorted?.column == column && page.sorted?.isDown == false)); arrange(page); page.cursor = nil; page.anchor = nil; page.version += 1; mark()
    }
    /// Puts a finished result in the order someone has chosen for it.
    private func arrange(_ p: Page) {
        guard let order = p.sorted, let i = p.columns.firstIndex(where: { $0.name == order.column }) else { return }
        let kind = p.columns[i].kind
        p.rows = p.rows.enumerated().sorted { a, b in Self.isBefore(a.element[i], b.element[i], kind, order.isDown) ?? (a.offset < b.offset) }.map(\.element)
    }
    /// Nil when they are equal. What is null comes last either way.
    private static func isBefore(_ a: String?, _ b: String?, _ kind: ValueKind, _ isDown: Bool) -> Bool? {
        guard let a, let b else { return a == nil && b == nil ? nil : b == nil }
        if a == b { return nil }
        if kind == .number, let x = Double(a), let y = Double(b) { return x == y ? nil : (x < y) != isDown }
        let order = a.localizedStandardCompare(b); return order == .orderedSame ? nil : (order == .orderedAscending) != isDown
    }

    // MARK: Links

    func leads(row: Int, column: Int) -> Bool { page.columns.indices.contains(column) && page.rows.indices.contains(row) && page.columns[column].link.map { catalog?[$0.table] != nil } == true && page.rows[row][column] != nil }
    func follow(row: Int, column: Int) {
        guard leads(row: row, column: column), let link = page.columns[column].link, let t = catalog?[link.table], let value = page.rows[row][column] else { return }
        begin { [self] (job: Job) async throws(Problem) in try await show(Look(table: t.tableName, conditions: [.test(link.target[0], .is, value)]), job) { $0.cursor = GridPlace(row: 0, column: 0); showsDetails = true } }
    }
    func follow(_ r: Reference) { begin { [self] (job: Job) async throws(Problem) in let f = try await facts(of: r.table); var look = Look.opening(r.table, f); look.conditions = [.test(r.link.target[0], .is, r.value)]; try await show(look, job) } }

    /// How many rows elsewhere name the chosen one.
    private func findReferences() {
        referenceTurn += 1; let mine = referenceTurn
        guard showsDetails, let row = page.cursor?.row, page.rows.indices.contains(row), let f = page.facts, let catalog else { if !references.isEmpty { references = [] }; return }
        let here = record(row, of: page.table?.id ?? 0)
        references = f.references.compactMap { l in
            guard l.columns.count == 1, let t = catalog[l.table], case let value?? = here[l.columns[0]] else { return nil }
            return Reference(table: t, link: l, value: value, count: nil)
        }
        guard !references.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .seconds(0.2))
            for r in references {
                guard mine == referenceTurn, let sql = Look(table: r.table.tableName, conditions: [.test(r.link.target[0], .is, r.value)]).count(in: catalog, known[r.table.id]) else { return }
                let n = await beside { (c) async throws(Problem) in try await c.look(sql, seconds: 2) }.flatMap { ($0.rows.first?.first ?? nil).flatMap { Int($0) } }
                guard mine == referenceTurn else { return }
                if let n, let i = references.firstIndex(where: { $0.id == r.id && $0.table == r.table }) { references[i].count = n }
            }
        }
    }

    // MARK: Changing something

    /// The values of one row under the names its table has for them.
    func record(_ row: Int, of table: UInt32) -> [String: String?] { record(row, of: table, in: page) }
    private func record(_ row: Int, of table: UInt32, in p: Page) -> [String: String?] {
        guard p.rows.indices.contains(row) else { return [:] }
        return Dictionary(zip(p.columns, p.rows[row]).compactMap { c, v in c.table == table ? c.column.map { ($0.name, v) } : nil }, uniquingKeysWith: { a, _ in a })
    }
    private func target(_ row: Int, _ column: Int? = nil) -> (Relation, TableFacts, [String: String?])? {
        guard !isCareful, list.takes(page.spelling), let id = column.map({ page.columns.indices.contains($0) ? page.columns[$0].table : 0 }) ?? page.table?.id, page.single.contains(id), let t = catalog?[id], t.kind == .table || t.kind == .partitioned, let f = known[id] ?? (page.table?.id == id ? page.facts : nil) else { return nil }
        let r = record(row, of: id); return f.key(of: r) == nil ? nil : (t, f, r)
    }
    func canChange(row: Int, column: Int) -> Bool { target(row, column) != nil && page.columns[column].column?.isGenerated == false }
    func canChange(row: Int) -> Bool { target(row) != nil }
    /// Says why this can't be changed here, where that isn't obvious.
    func sayWhyFixed(_ at: GridPlace) {
        guard !canChange(row: at.row, column: at.column), page.columns.indices.contains(at.column) else { return }
        let c = page.columns[at.column]
        guard !isCareful else { note(readOnly); return }
        guard list.takes(page.spelling) else { note(Self.otherDates); return }
        guard let t = catalog?[c.table] ?? page.table else { note("\(c.name) is worked out, so there is nothing to change."); return }
        guard !t.isView else { note("\(t.name) is a view. Its rows can only be changed where they come from."); return }
        guard page.single.contains(t.id) else { note("It isn’t certain which row of \(t.name) this is. Open the table to change it."); return }
        note(c.column == nil ? "\(c.name) is worked out, so there is nothing to change." : c.column?.isGenerated == true ? "The database works \(c.name) out by itself." : (known[t.id] ?? page.facts)?.identity.isEmpty == true ? "Nothing tells the rows of \(t.name) apart, so they can only be changed with SQL." : "The key of \(t.name) has to be among the columns to change a row.")
    }

    /// One row of a table. It stays the same one when the rows are read again, also while a menu is open for it.
    typealias Line = Waiting.Row
    /// One value of one row.
    struct Cell { let line: Line, name: String; var isRequired: Bool { line.facts[name]?.isRequired == true } }
    func cell(_ at: GridPlace) -> Cell? {
        guard canChange(row: at.row, column: at.column), let (t, f, r) = target(at.row, at.column), let name = page.columns[at.column].column?.name else { return nil }
        return Cell(line: Line(table: t, facts: f, row: r, spelling: page.spelling), name: name)
    }
    func lines(_ rows: ClosedRange<Int>) -> [Line] { rows.compactMap { target($0).map { Line(table: $0, facts: $1, row: $2, spelling: page.spelling) } } }
    /// Whether a row can be told by its key. The same day can be written in another way on screen, and then the same text is another row.
    private func knows(_ f: TableFacts, in spelling: Spelling?) -> Bool { spelling == page.spelling || !f.hasDatedKey }
    private static let otherDates = "Dates are written differently here than in what waits. Save that first, or take it back."
    private static let unclear = "Dates are written differently here than in what waits.", unclearWay = "Press Esc to go back to what waits, and save that first."
    /// How dates are written in what someone types about what waits: like those on screen.
    private var spelling: Spelling? { page.spelling ?? main?.spelling }
    /// Where it is on screen by now.
    func place(of c: Cell) -> GridPlace? {
        let l = c.line
        guard page.single.contains(l.table.id), knows(l.facts, in: l.spelling), let column = page.columns.firstIndex(where: { $0.table == l.table.id && $0.column?.name == c.name }), let key = l.facts.key(of: l.row) else { return nil }
        return page.rows.indices.first { same(l.facts.key(of: record($0, of: l.table.id)), key) }.map { GridPlace(row: $0, column: column) }
    }
    /// The one someone is writing in. When its row is saved meanwhile, it is about the row as it is then.
    @ObservationIgnored var writing: Cell?

    /// Nothing happens to the database until it is saved. The line says what will.
    func change(row: Int, column: Int, to value: String?) { change([GridPlace(row: row, column: column)].compactMap(cell), to: value) }
    func change(_ cells: [Cell], to value: String?) { change(cells.first?.line) { $0.set(cells.map { ($0.line, $0.name) }, to: value) } }
    /// These stay as they are.
    func leave(_ cells: [Cell]) { change { $0.leave(cells.map { ($0.line, $0.name) }) } }
    func deleteRows(_ rows: ClosedRange<Int>) { deleteRows(lines(rows)) }
    func deleteRows(_ lines: [Line]) { change(lines.first) { $0.remove(lines) } }
    /// Rows that were going to be deleted stay.
    func keepRows(_ lines: [Line]) { change { $0.keep(lines) } }
    /// Another row like it, as it is on screen. It can still be made different in the line.
    func duplicateRow(_ row: Int) { if let l = lines(row...row).first { duplicateRow(l) } }
    func duplicateRow(_ line: Line) {
        let f = line.facts; var row = line.row
        if let c = waiting.first(where: { $0.kind == .values && $0.table.id == line.table.id && $0.fits(line.row) }) { for v in c.values { row.updateValue(v.value, forKey: v.column) } }
        guard let c = RowChange(line.table, f, row: row.filter { n, _ in !(f.identity.contains(n) && (f[n]?.standard != nil || f[n]?.isGenerated == true || f[n]?.kind == .number && f.identity.count == 1)) }, kind: .new) else { return }
        change(line, isWritten: true) { $0.add(c) }; onWrite()
    }
    /// `line`: one of the rows something comes from. `isWritten`: someone wants to go on with it in the line. What else stands there has to make room.
    private func change(_ line: Line? = nil, isWritten: Bool = false, _ body: (inout Waiting) -> Void) {
        leaveHistory(); let before = list; var isForced = isWritten
        // What someone has written differently in the line counts, too. Anything else they have begun there stays.
        if let all = edited, take(all) { isForced = true } else if isWritten { keepDraft() }
        if let line, !list.spell(as: line.spelling) { note(Self.otherDates) } else { body(&list) }
        guard list.last != before.last else { return }
        // Something of what is just being saved has been taken back.
        if jobs.contains(where: { $0.isSave && !list.missing($0.wish).isSubset(of: before.missing($0.wish)) }) { stopSave() }
        remark = nil; problem = nil; problemRange = nil; showLine(aboutChanges: true, isForced: isForced)
    }

    /// The line says what waits, or what is shown. What someone has written there stays as it is, and about the same thing, unless it has been dealt with.
    private func showLine(aboutChanges: Bool, isForced: Bool = false) {
        let isWritten = isDraft && !isForced
        asked = list.sql
        if isWritten { if list.isEmpty { isAboutChanges = false } } else { isAboutChanges = aboutChanges && !list.isEmpty; sql = own }
        mark()
    }
    /// Something else is going to stand in the line. What has been written differently about what waits goes on waiting like that, and everything else can be found with ↑.
    /// False when there is another date in it than in what waits, written differently by now. Then what waits is as it was, and that has to be said.
    @discardableResult private func leaveLine() -> Bool { leaveHistory(); let all = edited; if let all, take(all) { return true }; keepDraft(); return all == nil }
    private func sayUntaken() { problem = Problem(text: "What was written above the rows hasn’t been taken: dates are written differently there than in what waits.", hint: "What waits is as it was. Press ↑ to find what was written."); problemRange = nil }
    /// False when there is another date in it than in what waits, and those are written differently on screen by now.
    private func take(_ all: [RowChange]) -> Bool { guard list.takes(all, as: spelling) else { return false }; list.spell(as: spelling); list.take(all); return true }
    /// Someone has begun to write something else where what waits stood.
    private var isAboutElse: Bool {
        guard isAboutChanges, isDraft else { return false }
        let r = list.read(SQLText(sql).statements)
        return !r.typed.isEmpty && r.changes.isEmpty && r.typed.allSatisfy { t in t.instead == nil && !waiting.contains { $0.isBegun(in: t.statement.text) } }
    }

    /// Goes through the rows on screen that these are about, as far as it is certain which ones those are. `spelling`: how dates are written in them.
    private func each(_ all: [RowChange], as spelling: Spelling?, _ body: (_ row: Int, _ change: RowChange, _ columns: [(at: Int, name: String)]) -> Void) {
        // There can be very many of them, and very many rows. So each row is looked at once for each table.
        for (table, all) in Dictionary(grouping: all.filter { $0.kind != .new }, by: \.table.id) where page.single.contains(table) && knows(all[0].facts, in: spelling) {
            let columns = page.columns.enumerated().compactMap { i, k in k.table == table ? k.column.map { (at: i, name: $0.name) } : nil }, names = all[0].facts.identity, key = names.compactMap { n in columns.first { $0.name == n }?.at }
            guard !key.isEmpty, key.count == names.count else { continue }
            let changes = Dictionary(all.map { c in (names.map { Exact(c.row[$0] ?? nil) }, c) }, uniquingKeysWith: { $1 })
            for (r, row) in page.rows.enumerated() { if let c = changes[key.map { Exact(row[$0]) }] { body(r, c, columns) } }
        }
    }
    /// Finds the rows on screen that something waits for.
    private func mark() {
        var cells: [GridPlace: String?] = [:], rows: Set<Int> = [], found: Set<RowChange.ID> = []
        each(waiting, as: list.spelling) { r, c, columns in
            found.insert(c.id)
            if c.kind == .gone { rows.insert(r) } else { for k in columns { if let v = c[k.name] { cells[GridPlace(row: r, column: k.at)] = .some(v) } } }
        }
        if cells != changed { changed = cells }
        if rows != going { going = rows }
        if found != seen { seen = found }
    }

    /// Leads to what waits and isn't on screen: to those rows, and no others.
    func showHidden() {
        guard let t = hidden.first?.table else { return }
        var all = waiting.filter { $0.table.id == t.id && $0.kind != .new }
        // So many fit on one page. The others are the next ones that can't be seen then.
        if all.count > Self.most { all = Array(all.filter { !seen.contains($0.id) }.prefix(Self.most)) }
        begin { [self] (job: Job) async throws(Problem) in
            let f = try await facts(of: t); var look = Look.opening(t, f)
            // The server would look for other days by now.
            if f.hasDatedKey, let now = main?.spelling, now != list.spelling { all = [] }
            if let one = all.first, all.count == 1, f.identity.count == 1, let key = one.row[f.identity[0]] ?? nil { look.conditions = [.test(f.identity[0], .is, key)] }
            else if let these = f.keys(of: all.map(\.row)) { look.conditions = [.sql(these)] }
            try await show(look, job); if isCurrent(job) { showLine(aboutChanges: true) }
        }
    }

    /// All of it, in whatever table. When that is just being saved, it is stopped.
    func takeBack() {
        if isSaving { stopSave(isUnwanted: true) }
        if isAboutChanges { leaveHistory(); if isAboutElse { isAboutChanges = false } else { keepDraft() } }
        if list.all.count > 1 { remember(list.sql) }
        // What someone has begun to write above a page isn't about these.
        list.takeBackAll(); problem = nil; problemRange = nil; showLine(aboutChanges: false, isForced: isAboutChanges)
    }
    /// Esc does something here.
    var canTakeBack: Bool { isSaving || isAsking || list.canTakeBack(in: tables) }
    /// Someone has been asked something. Doing it again is a yes, and Esc is a no.
    var isAsking: Bool { problem?.question != nil }
    /// When that came into view. Pressing twice, or for long, can't be the answer to something nobody has read yet.
    @ObservationIgnored private var askedAt = Date.distantPast
    static var readingTime = 0.7
    private var hasBeenRead: Bool { Date().timeIntervalSince(askedAt) >= Self.readingTime }
    /// All of this is in view again, after something else has been. What was asked meanwhile hasn't been read before.
    func isSeenAgain() { if isAsking { askedAt = Date() } }
    /// One step: what has been written in the line, or else the last change to what is on screen. While something is being saved, that is stopped, and it goes on waiting.
    func takeBackLast() {
        if isSaving { stopSave(); return }
        let here = tables
        if let q = problem?.question {
            guard hasBeenRead else { return }
            problem = nil; problemRange = nil
            if q.isBack { return }
            // What has been put right in the line since then counts. Something else that has been begun there isn't about this, so it stays.
            if isAboutChanges { leaveHistory(); if isAboutElse { isAboutChanges = false } else if !leaveLine() { sayUntaken() } }
            // The answer is about what was asked, and not about what someone did last.
            let gone = q.about.filter { $0.kind == .gone }
            if !q.news.isEmpty { list.yield(q.news) } else if !gone.isEmpty { list.spare(gone) } else if q.about.count == 1 { list.forget(q.about) } else { list.takeBackLast(of: Set(q.about.map(\.id))) }
            showLine(aboutChanges: waiting.contains { here.contains($0.table.id) }, isForced: isAboutChanges); return
        }
        problem = nil; problemRange = nil
        if isRecalled, beforeRecall != nil { leaveHistory(); return }
        if isDraft { keepDraft(); showLine(aboutChanges: isAboutChanges || waiting.contains { here.contains($0.table.id) }, isForced: true); return }
        guard list.takeBackLast(in: here) else { return }
        showLine(aboutChanges: waiting.contains { here.contains($0.table.id) }, isForced: isAboutChanges)
    }

    /// Saves everything that waits, or of that what the line says: all of it, or nothing. When something has been asked, this is the yes. It is about the rows and columns that were asked about, with what is wanted there by now.
    /// `isRun`: someone has pressed Return on what stands there.
    func save(isRun: Bool = false) {
        guard !list.isEmpty else { if isDraft, !line.isEmpty { problem = Problem(text: "Nothing is waiting to be saved.", hint: "Press Return to run what stands here."); problemRange = nil }; return }
        let question = problem?.question.flatMap { $0.isBack ? nil : $0 }, isGoingOn = question != nil || problem?.code == Problem.gone
        guard question == nil || hasBeenRead, Date().timeIntervalSince(restAt) >= Self.readingTime else { return }
        // They were only looking at an earlier statement when they were asked. What stood there before that counts.
        if question != nil, !isRun { leaveHistory() }
        guard let said = chosen(isRun) else { return }
        // If nothing of what was asked about is wanted any more, this begins anew.
        let answer = question.flatMap { q in let some = Waiting.about(q.about, in: said); return some.isEmpty ? nil : (q: q, wish: some) }, wish = answer?.wish ?? said
        if let (q, wish) = answer { let wanted = Set(wish.map(\.id)); list.insist(q.news.filter { wanted.contains($0.change.id) }, on: wish, whatever: q.isWhatever) } else if !isGoingOn || question != nil { list.unhear() }
        let all = list.still(wish)
        // What has been written there is what it is already.
        guard !all.isEmpty else { keepDraft(); note("It is like that already."); problem = nil; problemRange = nil; showLine(aboutChanges: true, isForced: true); return }
        keep(all, known: answer.flatMap { $0.q.about == wish ? $0.q.along : nil } ?? [])
    }
    /// What the line says about what waits, and everything when it says nothing about that. Nil when something stands there that this could be taken for, or that can't be saved like that. Then it says why.
    private func chosen(_ isRun: Bool) -> [RowChange]? {
        guard isDraft else { return list.all }
        func no(_ text: String, _ hint: String = "Press Return to run it, or Esc to go back to what waits.") -> [RowChange]? { problem = Problem(text: text, hint: hint); problemRange = nil; return nil }
        let text = SQLText(sql), earlier = "An earlier statement stands here, and not what waits."
        guard isAboutChanges else {
            // They have written something above another page. If they have changed a row after that, they mean that one.
            if text.statements.allSatisfy({ $0.purpose == .reads }) || !isRecalled && list.last > writtenAt { return list.all }
            return isRecalled ? no(earlier, "Press Return to run it, or Esc to go back. Then ⌘S saves what waits.") : no("This isn’t one of the changes that wait to be saved.", "Press Return to run it, or Esc to go back. Then ⌘S saves those.")
        }
        let r = list.read(text.statements)
        if r.isEmpty {
            if text.tokens.contains(where: { $0.kind == .comment }) { return no("All of this is commented out, so nothing has been saved.", "Everything goes on waiting. Press Esc to go back to it.") }
            // Someone has emptied it. Before all of it is saved, they see what that is.
            showLine(aboutChanges: true, isForced: true); note("This is what waits. Save again to save it."); restAt = Date(); return nil
        }
        // It isn't about them any more, so it stays there. Unless it changes something else: it can have been made of one of them, and then that one isn't what is meant.
        if r.changes.isEmpty, r.typed.allSatisfy({ $0.instead == nil && $0.statement.purpose == .reads }) { isAboutChanges = false; return list.all }
        // It was typed some time ago, and someone is only looking at it.
        if isRecalled, !isRun { return no(earlier) }
        guard r.typed.isEmpty else { return no("This can’t be saved as it is written here.") }
        guard take(r.changes) else { return no(Self.unclear, Self.unclearWay) }
        let wish = list.still(r.changes)
        guard wish.count == list.all.count, wish.reduce(0, { $0 + $1.count }) == list.count else { return Waiting.inOrder(wish) }
        // It says all of it, so it can stand there in order.
        showLine(aboutChanges: true, isForced: true); return list.all
    }

    /// As the server gets it.
    private static func edit(_ c: RowChange) -> Postgres.Edit {
        let told = c.told.isEmpty ? "" : " returning " + c.told.map(sqlName).joined(separator: ", "), isGone = c.kind == .gone
        return Postgres.Edit(sql: c.exact + (isGone ? "" : told), check: c.check, hold: c.hold, expected: c.expected, again: isGone ? told : "", look: c.look, table: c.table.id, isDeletion: isGone, isNamedElse: c.isNamedElse)
    }
    /// `known`: what goes along with these, as someone has been told. `isBack`: they are the way back from something that has been saved, and don't wait here. Then `written` is how dates are written in them.
    private func keep(_ wish: [RowChange], known: [Postgres.Along] = [], isBack: Bool = false, as written: Spelling? = nil) {
        let text = wish.map(\.sql).joined(separator: ";\n")
        guard !wish.isEmpty, !underway.contains(text) else { return }
        // The file can say so since it was changed.
        if isCareful { problem = Problem(text: readOnly, hint: isBack ? "Nothing has been put back." : "Nothing has been saved."); problemRange = nil; return }
        let before = failures, until = isBack ? 0 : list.last, offer = isBack ? remark : nil
        // What was in the way the last time is said again if it still is.
        if unheard?.question != nil { unheard = nil }
        begin(changing: text, saving: isBack ? [] : wish) { [self] (job: Job) async throws(Problem) in
            // Something else may have been done first. When that went wrong, nobody had heard of it yet. A question about something that isn't wanted any more is in nobody's way.
            if !isBack, failures != before { guard let q = unheard?.question, isMoot(q) else { return }; unheard = nil }
            var all = isBack ? wish : job.isUnwanted ? [] : list.still(job.wish), answers: [Postgres.Answer] = [], tries = 0
            guard !all.isEmpty else { _ = await refresh([], job); return }
            // What someone has put right in the line while this was going on comes after it. Then all of that is about what waits, so the line can say what is left of it.
            var isPutRight = false
            @MainActor func saved(_ done: [RowChange], _ stored: [[String: String?]]) {
                let later = isBack || sql == job.line ? nil : changes(in: isRecalled ? beforeRecall : sql), isTaken = list.saved(done, stored, until: until, later: later ?? [], as: spelling)
                // Otherwise it stays there as it is written.
                if later != nil, isTaken { if isRecalled { beforeRecall = nil } else { isPutRight = true } }
            }
            var way = written
            while !all.isEmpty {
                if !isBack { way = list.spelling }
                let now = all, way = way, edits = now.map(Self.edit), isUnfinished = now.contains { $0.facts.hasTriggers }
                do throws(Problem) {
                    answers = try await ask { (c) async throws(Problem) in
                        if job.isStopped { throw .stopped }
                        return try await c.edit(edits, as: way, along: known) { i, a in isUnfinished ? now[i].final(a.first) : nil }
                    }
                    break
                } catch {
                    tries += 1; var isDone: Set<Int> = [], heard: [(change: RowChange, row: [String: String?])] = [], news: [Waiting.News] = [], alike: [Waiting.News] = [], gone: [RowChange] = []
                    for x in error.clashes {
                        let c = now[x.index]
                        // Someone else has had the same idea, or it did work the last time.
                        guard let found = x.found else { if c.kind == .gone { isDone.insert(x.index); heard.append((c, [:])) } else { gone.append(c) }; continue }
                        var theirs: [String: String?] = [:], mine: [String: String?] = [:]
                        for (n, (now, before)) in zip(c.checked, zip(found, c.expected)) where !same(now, before) { if let v = c[n], same(v, now) { mine.updateValue(now, forKey: n) } else { theirs.updateValue(now, forKey: n) } }
                        if !theirs.isEmpty { news.append(.init(c, now: theirs)) }
                        guard !mine.isEmpty else { continue }
                        heard.append((c, mine)); if let rest = c.on(mine) { all[x.index] = rest; alike.append(.init(c, now: mine)) } else { isDone.insert(x.index) }
                    }
                    if !isBack { list.insist(alike) }
                    if !isDone.isEmpty {
                        let done = isDone.sorted().map { now[$0] }
                        saved(done, done.map { c in Dictionary(c.values.map { ($0.column, $0.value) }, uniquingKeysWith: { $1 }) }); all = all.indices.filter { !isDone.contains($0) }.map { all[$0] }
                    }
                    // Whoever goes on with such a row sees what is in it now.
                    if !heard.isEmpty { follow(heard.map(\.change), heard.map(\.row), as: way) }
                    if !error.clashes.isEmpty, news.isEmpty, gone.isEmpty, tries < 5 { continue }
                    await notKept(error, now, news, gone, isBack, offer, job); return
                }
            }
            changes += 1
            let stored = zip(all, answers).map { c, a in c.row.merging(a.first) { $1 } }, done = zip(all, stored).filter { $0.kind != .values || $0.left($1).count < $0.count }, ways = isBack ? [] : done.compactMap { $0.reverse(stored: $1) }, isSaid = !isBack && isAboutChanges && sql == job.line
            saved(all, stored); follow(all, stored, as: way)
            for j in jobs where j !== job { j.wish = Waiting.left(of: j.wish, after: all, stored) }
            remark = all.isEmpty ? Remark(text: "It is like that already.") : Remark(text: Self.words(all, stored, done.map(\.0), answers.last?.along ?? []), button: !ways.isEmpty && ways.count == done.count ? "Put Back" : nil, action: .putBack(ways.reversed(), way))
            let here = tables; keepsCursor = isPutRight; showLine(aboutChanges: isPutRight || isAboutChanges && waiting.contains { here.contains($0.table.id) }, isForced: isSaid || isPutRight)
            if isCurrent(job), !isDraft { onShow(job.start) }
            if let why = await refresh([], job) { remark?.text += "\(remark?.text.hasSuffix(".") == true ? "" : ".") The rows here couldn’t be loaded again: \(why)" }
        }
    }

    /// What has been saved is on screen at once, and whatever comes next about these rows is about what they are now. They are read again after that, unless someone has gone on to something else, and a result that isn't simply a table may not be.
    private func follow(_ all: [RowChange], _ stored: [[String: String?]], as spelling: Spelling?) {
        if let w = writing { writing = Cell(line: w.line.after(all, stored), name: w.name) }
        let now = Dictionary(zip(all, stored).map { ($0.id, $1) }, uniquingKeysWith: { $1 }); var new: [(at: GridPlace, value: String?)] = [], gone: Set<Int> = []
        each(all, as: spelling) { r, c, columns in if c.kind == .gone { gone.insert(r) } else { for k in columns where spelling == page.spelling || c.facts[k.name]?.isDated != true { if let v = now[c.id]?[k.name] { new.append((GridPlace(row: r, column: k.at), v)) } } } }
        guard !new.isEmpty || !gone.isEmpty else { return }
        replaceRows(of: page) {
            for n in new { page.rows[n.at.row][n.at.column] = n.value }
            for r in gone.sorted(by: >) { page.rows.remove(at: r) }
            if case .exact(let n)? = page.total { page.total = .exact(max(0, n - gone.count)) }
            page.version += 1
        }
        keepCursor(page); mark()
    }

    /// Says what was in the way. Nothing of it was kept, so all of it goes on waiting.
    private func notKept(_ e: Problem, _ all: [RowChange], _ news: [Waiting.News], _ gone: [RowChange], _ isBack: Bool, _ offer: Remark?, _ job: Job) async {
        // It was stopped because all of it has been taken back, so there is nothing to say. Unless nobody knows whether that came in time.
        if job.isUnwanted, e.wasStopped, !e.isUnknown { return }
        let end = isBack ? "Nothing has been put back." : "Nothing has been saved.", here = tables
        // What isn't on screen needs its name.
        func at(_ some: [RowChange]) -> String { guard let t = some.first?.table, some.allSatisfy({ $0.table.id == t.id }), !isCurrent(job) || !here.contains(t.id) else { return "" }; return " in \(t.label)" }
        var p = e, range: NSRange?, c = e.index.map { all[$0] }, spot = c?.values.first?.column, question: Question?
        switch e.code {
        case _ where !gone.isEmpty:
            let n = gone.count, place = at(gone); c = gone[0]; spot = nil
            p = Problem(text: all.count == 1 ? "This row\(place) isn’t there any more." : "\(n == 1 ? "One" : longCount(n)) of \(place.isEmpty ? "these rows" : "the rows\(place)") \(n == 1 ? "isn’t" : "aren’t") there any more.", hint: end, code: Problem.gone)
            // There is nothing left to change in those. Whatever else was in the way is asked about the next time.
            if !isBack { list.drop(gone) }
        case _ where !news.isEmpty:
            let a = asking(news, of: all, at), some = a.some; c = some[0].change; spot = some[0].change.checked.first { some[0].now.keys.contains($0) }
            p = Problem(text: a.text, hint: end, code: Problem.changed)
            guard !isBack else { break }
            func count(_ all: [Waiting.News]) -> Int { all.reduce(0) { $0 + $1.now.count } }
            question = Question(about: all, news: some, isWhatever: a.isWhatever); p.hint = end + " Save again to \(a.yes), or press Esc to \(a.no)." + (count(some) < count(news) ? " The others come after that." : "")
        case Problem.more:
            question = Question(about: all, along: e.along, isBack: isBack); let n = all.count { $0.kind == .gone }
            p = Problem(text: words(asking: e.along, all, isBack, at), hint: "Nothing has been \(isBack ? "put back" : "saved") yet\(isInTransaction ? "" : ", and there is no way back from this"). " + (isBack ? "Press Put Back again to go ahead." : "Save again to go ahead, or press Esc to \(n == 1 ? "keep it" : n > 1 ? "keep them" : all.count == 1 ? "take it back" : "take the last one back")."), code: e.code)
        case Problem.several: p = Problem(text: "There is more than one row like this\(at(c.map { [$0] } ?? [])), so it isn’t clear which one is meant.", hint: end)
        default:
            if e.isUnknown { p = Problem(text: "The connection broke off just when this was being saved. Look whether it was\(job.isUnwanted ? "." : " before you save it again.")", isLost: true) }
            else if e.wasStopped { p = Problem(text: "Stopped.", hint: end) } else if !e.isLost || e.text != Self.lostTransaction {
                // The server would like to have dates set differently. Here they are meant as they were on screen, and the year first is understood in any case.
                let hint = e.hint?.localizedCaseInsensitiveContains("datestyle") == true ? "Write it like 2026-12-31." : e.hint
                p.hint = [hint, end].compactMap(\.self).joined(separator: " ")
            }
        }
        if !isBack {
            // It stays in the line, so that it can be put right there.
            showLine(aboutChanges: true)
            if let c, let at = e.position, let s = SQLText(sql).statements.first(where: { same($0.text, c.sql) }) {
                // In the line, the table stands without its schema.
                let short = Array(c.sql.unicodeScalars), long = Array(c.exact.unicodeScalars), alike = zip(short, long).prefix { $0 == $1 }.count
                var e = e; e.position = at > alike + 1 ? at - (long.count - short.count) : at; range = place(e, in: s)
            }
        } else if question != nil || gone.isEmpty && news.isEmpty { remark = offer }
        p.question = question; failed(p, at: range, job, isNews: !e.wasStopped || e.isUnknown)
        if e.isLost { changes += 1 }
        if e.isLost || !e.clashes.isEmpty { page.readAt = -1; _ = await refresh([], job) }
        guard isCurrent(job), let c, knows(c.facts, in: list.spelling), let r = page.rows.indices.first(where: { c.fits(record($0, of: c.table.id)) }) else { return }
        page.anchor = nil; page.cursor = GridPlace(row: r, column: spot.flatMap { n in page.columns.firstIndex { $0.table == c.table.id && $0.column?.name == n } } ?? page.cursor?.column ?? 0)
    }
    /// "12 rows in orders, 3 in payments and 40 in 2 other tables"
    private static func rows(_ along: [Postgres.Along], _ how: KeyPath<Postgres.Along, Int>) -> String? {
        let all = along.filter { $0[keyPath: how] > 0 }, named = all.count > 3 ? Array(all.prefix(2)) : all, rest = all.dropFirst(named.count)
        guard !all.isEmpty else { return nil }
        let isAtMost = { (a: Postgres.Along) in how == \.changed && a.isAtMost }
        let parts = named.map { (n: $0[keyPath: how], place: $0.table, isAtMost: isAtMost($0)) } + (rest.isEmpty ? [] : [(n: rest.reduce(0) { $0 + $1[keyPath: how] }, place: "\(rest.count) other tables", isAtMost: rest.contains(where: isAtMost))])
        return parts.enumerated().map { i, p in "\(p.isAtMost ? "up to " : "")\(longCount(p.n))\(i > 0 ? "" : p.n == 1 ? " row" : " rows") in \(p.place)" }.formatted(.list(type: .and))
    }
    /// What goes along with these, before anything of it is done.
    private func words(asking along: [Postgres.Along], _ all: [RowChange], _ isBack: Bool, _ at: ([RowChange]) -> String) -> String {
        // Only some of them can be the reason.
        let some = all.filter { $0.kind == .gone || $0.isNamedElse || $0.facts.hasTriggers }, reasons = some.isEmpty ? all : some, kinds = Set(reasons.map { $0.kind == .gone ? "deleting" : $0.kind == .new ? "adding" : "changing" })
        let what = isBack ? "putting this back" : kinds.count > 1 ? "saving this" : "\(kinds.first!) \(reasons.count == 1 ? "this row" : "these \(longCount(reasons.count)) rows")\(at(reasons))"
        let known = along.filter { $0 != .unknown }, empty = known.filter(\.isEmptied).map(\.table)
        guard !known.isEmpty else { return "Nobody can say whether \(what) takes other rows along: the database doesn’t keep count." }
        let parts = [empty.isEmpty ? nil : "empties " + empty.formatted(.list(type: .and)), Self.rows(known, \.gone).map { "deletes " + $0 }, Self.rows(known, \.changed).map { "changes " + $0 }].compactMap(\.self)
        return what.prefix(1).uppercased() + what.dropFirst() + " also \(parts.formatted(.list(type: .and)))." + (known.count < along.count ? " There can be more, because the database doesn’t keep count." : "")
    }
    /// What has come of these. `done`: those that have made a difference. The database can have left something as it was.
    private static func words(_ all: [RowChange], _ stored: [[String: String?]], _ done: [RowChange], _ along: [Postgres.Along]) -> String {
        let left = zip(all, stored).map { $0.left($1) }.filter { !$0.isEmpty }, names = left.joined().reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let first = done.isEmpty && along.isEmpty ? "" : words(done.isEmpty ? all : done) + words(along, with: all); guard !names.isEmpty else { return first }
        return (first.isEmpty ? "" : first + ". ") + "The database left \(names.count > 3 ? "\(names.count) values" : names.formatted(.list(type: .and))) as \(names.count == 1 ? "it was" : "they were")\(done.isEmpty || all.count == 1 ? "" : left.count == 1 ? " in 1 row" : " in \(longCount(left.count)) rows")."
    }
    /// What has gone along, after it is done.
    private static func words(_ along: [Postgres.Along], with all: [RowChange]) -> String {
        let gone = rows(along, \.gone), changed = rows(along, \.changed), n = all.count { $0.kind == .gone }, empty = along.filter(\.isEmptied).map(\.table)
        let parts = [gone.map { $0 + (n == 0 ? " deleted" : n == 1 ? " with it" : " with them") }, changed.map { $0 + " changed" }, empty.isEmpty ? nil : empty.formatted(.list(type: .and)) + " emptied"].compactMap(\.self)
        return parts.enumerated().map { i, s in (i == 0 ? ", and " : ", ") + s }.joined()
    }
    /// What to ask when others have changed some of these, and what the answers do. It says only so much that someone can take it in, and it is about nothing else: whatever isn't said is asked about after that.
    private func asking(_ news: [Waiting.News], of all: [RowChange], _ at: ([RowChange]) -> String) -> (some: [Waiting.News], isWhatever: Bool, text: String, yes: String, no: String) {
        func isGone(_ x: Waiting.News) -> Bool { x.change.kind == .gone }
        func fitting(_ all: [Waiting.News]) -> [Waiting.News] {
            let place = at(all.map(\.change)); var some: [Waiting.News] = [], n = 0
            for x in all { if !some.isEmpty, n + x.now.count > 6 || Self.words(some + [x], of: all.count, place).count > 260 { break }; some.append(x); n += x.now.count }
            return some
        }
        // Of many rows that go, it is enough to know what others change in them. The same for whatever they change over and over. So there can be any number of those in one question, and they come first.
        let again = news.filter { $0.change.hasHeard(of: $0.now.keys) }, isAgain = !again.isEmpty; var some = fitting(news), of = news.count
        if let first = again.first(where: isGone) ?? again.first ?? (some.count < news.count ? news.first(where: isGone) : nil) {
            let alike = (isAgain ? again : news).filter { $0.change.table.id == first.change.table.id && isGone($0) == isGone(first) }, place = at(alike.map(\.change)); some = fitting(alike); of = alike.count
            if isAgain || some.count < of {
                var length = 0; let names = first.change.facts.columns.map(\.name).filter { n in alike.contains { $0.now.keys.contains(n) } }.enumerated().prefix { length += $1.count + 2; return $0 == 0 || length <= 160 }.map(\.element)
                some = alike.compactMap { x in let now = x.now.filter { names.contains($0.key) }; return now.isEmpty ? nil : Waiting.News(x.change, now: now) }
                // The yes is about all rows where the same is going to happen, also those that nobody has changed so far.
                let n = all.count { c in c.table.id == first.change.table.id && (c.kind == .gone) == isGone(first) && (c.kind == .gone || names.contains { c[$0] != nil }) }, isOne = n == 1, isAll = some.count == n
                let what = isGone(first) ? "delete \(isOne ? "the row" : n == 2 ? "both" : "all \(longCount(n))")" : "write yours over \(!isOne ? n == 2 ? "both" : "all \(longCount(n))" : names.count == 1 ? "it" : "them")"
                let those = isAll ? isOne && (isGone(first) || names.count == 1) ? "it" : "them" : !isAgain ? "those \(longCount(some.count))" : some.count == 1 ? "the one that has changed" : "the \(longCount(some.count)) that have changed"
                return (some, true, isOne ? Self.words(some, of: 1, place, again: isAgain) : Self.words(names, in: some.count, place, again: isAgain), "\(what), whatever \(names.count > 1 ? "those are" : isOne && !isGone(first) ? "it is" : "\(names[0]) is") by then", (isGone(first) ? "keep " : "leave ") + those)
            }
        }
        let n = some.reduce(0) { $0 + $1.now.count }, going = some.count(where: isGone), text = Self.words(some, of: of, at((of < news.count ? some : news).map(\.change)))
        if going == 0 { return (some, false, text, "write yours over \(n == 1 ? "it" : "them")", "leave \(n == 1 ? "it" : "them")") }
        return going < some.count ? (some, false, text, "go ahead all the same", "leave these rows as they are") : (some, false, text, "delete \(going == 1 ? "the row" : "them") all the same", "keep \(going == 1 ? "it" : "them")")
    }
    private static func short(_ s: String?, _ most: Int) -> String { s.map { "“\($0.count > most ? $0.prefix(most - 1) + "…" : $0[...])”" } ?? "null" }
    /// What someone else has made of some of these rows. `n`: how many there are in all. `place`: " in users", when that isn't obvious. `again`: it isn't the first time.
    private static func words(_ some: [Waiting.News], of n: Int, _ place: String, again: Bool = false) -> String {
        func theirs(_ x: Waiting.News) -> [(column: String, now: String?)] { x.change.checked.filter(x.now.keys.contains).map { ($0, x.now[$0] ?? nil) } }
        guard n > 1 else { return words(theirs(some[0]), place, again) }
        let isMixed = Set(some.map(\.change.table.id)).count > 1
        let rows = some.map { x in
            let all = theirs(x), few = all.count > 3 ? Array(all.prefix(2)) : all, key = x.change.facts.identity.map { "\($0) \((x.change.row[$0] ?? nil).map { $0.count > 12 ? $0.prefix(8) + "…" : $0[...] } ?? "null")" }.joined(separator: ", ")
            return key + (isMixed ? " in \(x.change.table.label)" : "") + " has " + (few.map { "\($0.column) \(short($0.now, 30))" } + (few.count < all.count ? ["\(all.count - few.count) other values"] : [])).formatted(.list(type: .and))
        }
        return "Someone has changed \(longCount(n)) \(place.isEmpty ? "of these rows" : "rows\(place)") meanwhile. \(some.count < n ? "The first \(some.count == 1 ? "one" : "\(some.count)"):" : "Now") \(rows.count > 1 && rows.contains { $0.contains(", ") || $0.contains(" and ") } ? rows.joined(separator: "; ") : rows.formatted(.list(type: .and)))."
    }
    /// What others change in many rows. The values themselves are on screen by then.
    private static func words(_ names: [String], in n: Int, _ place: String, again: Bool) -> String {
        "Someone \(again ? "keeps changing" : "has changed") \(names.formatted(.list(type: .and))) in \(again ? "" : "\(longCount(n)) of ")\(place.isEmpty ? "these rows" : "the rows\(place)")\(again ? "" : " meanwhile")."
    }
    /// What someone else has made of one row.
    private static func words(_ theirs: [(column: String, now: String?)], _ place: String, _ again: Bool) -> String {
        let names = theirs.map(\.column), start = "Someone \(again ? "keeps changing" : "has changed") ", end = again ? "." : " meanwhile."
        if names.count > 3 { return start + (again ? "\(names.formatted(.list(type: .and))) in " : "\(names.prefix(2).joined(separator: ", ")) and \(names.count - 2) other values of ") + (place.isEmpty ? "this row" : "a row" + place) + end }
        return start + "\(names.formatted(.list(type: .and)))\(place)\(end) \(names.count == 1 ? "It is" : "They are") \(theirs.map { short($0.now, theirs.count == 1 ? 60 : 30) }.formatted(.list(type: .and))) now."
    }

    /// The keyboard is in the line.
    @ObservationIgnored var isBeingWritten = false
    /// The line has a statement that waits for Return.
    @ObservationIgnored var onWrite: () -> Void = {}
    /// Something else is shown, because of a click at this time.
    @ObservationIgnored var onShow: (Date) -> Void = { _ in }
    /// The rows are about to be others, so whoever writes in one of them has to be done.
    @ObservationIgnored var onLeave: () -> Void = {}
    /// Up from the first row is the line.
    @ObservationIgnored var onLeaveUp: () -> Void = {}
    /// Someone wants to say which rows, by this column.
    @ObservationIgnored var onFilter: (String) -> Void = { _ in }
    func copied() { model.copied(in: "browser") }
    /// The button next to the remark.
    func act() {
        switch remark?.action {
        case .file(let url)?: NSWorkspace.shared.activateFileViewerSelecting([url])
        // When it has been asked what else goes with it, this is the yes.
        case .putBack(let all, let way)?: if let q = problem?.question, q.isBack { if hasBeenRead { keep(all, known: q.along, isBack: true, as: way) } } else { keep(all, isBack: true, as: way) }
        case nil: break
        }
    }

    // MARK: Running what was typed

    private var line: String { sql.trimmingCharacters(in: .whitespacesAndNewlines) }
    func run() {
        let text = line
        if text.isEmpty { showLine(aboutChanges: false, isForced: true); return }
        if savesFromLine { save(isRun: true); return }
        if text.hasPrefix("\\") { runShort(text); return }
        // Among what waits, only what can't be saved is run. The rest goes on waiting, as it is written there by now. An earlier text that says more than that is something of its own.
        let read = isAboutChanges && !isRecalled ? list.read(SQLText(sql).statements) : nil, parts = read?.typed ?? SQLText(sql).statements.map { Waiting.Reading.Typed($0) }, rest = read?.changes ?? [], all = parts.map(\.statement), risks = all.compactMap(\.risk)
        // A second Return, or a double click. Once is enough.
        guard !all.isEmpty, !underway.contains(text) else { return }
        if let why = refused(all) { remember(text); problem = Problem(text: why); problemRange = nil }
        else if !risks.isEmpty { confirm(risks.joined(separator: " "), parts, rest) }
        else if page.isOnce, !isDraft { confirm("It has been run already, and it changes something each time.", parts, rest) }
        else { perform(all, instead: parts.map(\.instead), rest: rest) }
    }
    /// Why this can't be run here at all.
    private func refused(_ all: [SQLStatement]) -> String? {
        guard isCareful, let s = all.first(where: { $0.purpose != .reads }) else { return nil }
        return s.purpose == .changes ? readOnly : "On \(name), each statement stands on its own and can only read."
    }
    private var readOnly: String { "\(name) is read-only here." }
    private func confirm(_ why: String, _ all: [Waiting.Reading.Typed], _ rest: [RowChange]) { model.ask("Run this on “\(name)”?", why, "Run", true) { [weak self] in if $0 { self?.perform(all.map(\.statement), instead: all.map(\.instead), rest: rest) } } }
    /// When the line began to show what waits by itself, because something among that had been run, or because it was empty. Pressing the same key again right after that was meant for what stood there before.
    @ObservationIgnored private var restAt = Date.distantPast

    /// psql's short commands, as far as there is something to see for them here.
    private func runShort(_ text: String) {
        let words = text.split(separator: " ").map(String.init), name = words.dropFirst().first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ";")) }
        if ["\\d", "\\dt", "\\dt+", "\\d+", "\\l"].contains(words[0]), name == nil { keepDraft(); showLine(aboutChanges: false, isForced: true); showOverview() }
        else if words[0].hasPrefix("\\d"), let name, let catalog {
            let parts = name.split(separator: ".").map { unquoted(String($0)) ?? String($0) }
            if let t = catalog.find(schema: parts.count > 1 ? parts[0] : nil, name: parts.last ?? "") { keepDraft(); showLine(aboutChanges: false, isForced: true); go(to: t, structure: true) } else { problem = Problem(text: "There is no table called \(name).") }
        } else { problem = Problem(text: "That is a command of psql. It works in the terminal.") }
    }

    /// `isAgain`: it wasn't typed just now, so it isn't remembered either. `instead`: what waits in place of each of them. `rest`: what the line says about everything else that waits.
    private func perform(_ all: [SQLStatement], instead: [RowChange?] = [], rest: [RowChange] = [], isAgain: Bool = false) {
        let isPart = !isAgain && isAboutChanges && !isRecalled, text = isAgain || isPart ? all.map(\.text).joined(separator: ";\n") : line, from = page
        guard !underway.contains(text) else { return }
        guard rest.isEmpty || take(rest) else { problem = Problem(text: Self.unclear, hint: Self.unclearWay); problemRange = nil; return }
        if !isAgain { remember(text) }
        begin(changing: all.contains { $0.purpose != .reads } ? text : nil) { [self] (job: Job) async throws(Problem) in
            // The server can be there again by now.
            if catalog == nil { try await learn(); Task { await learnColumns() } }; if phase != .open { phase = .open }
            if all.count == 1, let look = try await look(all[0]) {
                // With a mistake in it, it is run as it was typed. Then the server says where exactly it is.
                do throws(Problem) { try await show(look, job, isTyped: true) { _ in if isPart { showLine(aboutChanges: true, isForced: sql == job.line) } }; return } catch { guard error.code.hasPrefix("42") else { throw error } }
            }
            var done: [(s: SQLStatement, command: String, instead: RowChange?)] = [], said: [String] = [], result: Page?
            for (i, s) in all.enumerated() {
                do throws(Problem) {
                    if job.isStopped { throw .stopped }
                    // It stands there like what waits, and the server would take it for other days.
                    if isPart, s.purpose == .changes, s.canHaveDates { let now = try await connection().spelling; if !list.takes(now) { throw Problem(text: "Dates are written differently by now, so this could be about other rows.", hint: Self.unclearWay) } }
                    let (a, isChange) = try await send(s, text, job)
                    said += a.notes; if isChange { done.append((s, a.command, instead.indices.contains(i) ? instead[i] : nil)); if !s.leavesDataAlone { changes += 1 } }
                    guard !a.columns.isEmpty else { continue }
                    let p = Page(s.text); p.columns = columns(a.columns); p.rows = a.rows; p.hasMore = a.hasMore; p.seconds = a.seconds; p.isOnce = isChange; p.single = a.spelling == nil ? [] : Set(a.columns.map(\.table).filter { id in catalog?[id].map { s.hasOnce($0.name) } == true }); p.spelling = a.spelling; p.total = a.hasMore ? nil : .exact(a.rows.count); p.version = 1; p.readAt = changes; result = p
                } catch {
                    // What an open transaction has done is lost with it, and so it is when it can't be kept in the end.
                    let isUndone = error.text == Self.lostTransaction || s.isCommit
                    var p = error; let kept = isUndone ? Array(done.prefix(done.lastIndex { $0.s.purpose == .begins } ?? 0)) : done, before = Self.words(kept)
                    if s.isCommit, !p.isLost { p.hint = [p.hint, "Nothing of this transaction was kept."].compactMap(\.self).joined(separator: " ") }
                    if p.wasStopped, !p.isLost, job.changing != nil { p = Problem(text: "Stopped." + (done.isEmpty && (s.isAllOrNothing || !p.wasSent) ? " Nothing was changed." : "")) }
                    if !kept.isEmpty { p.hint = [p.hint, "Everything before it was done" + (before.isEmpty ? "." : ": \(before).")].compactMap(\.self).joined(separator: " ") }
                    var at: SQLStatement? = isAgain ? nil : s
                    if isPart, !kept.isEmpty {
                        // What has been done isn't done again when the mistake is put right.
                        let over = kept.filter { $0.instead == nil || Self.hasHit($0.command) }; list.forget(over.compactMap(\.instead))
                        if sql == job.line { var left = SQLText(sql).statements; for k in over { if let i = left.firstIndex(where: { same($0.text, k.s.text) }) { left.remove(at: i) } }; sql = left.map(\.text).joined(separator: ";\n"); at = SQLText(sql).statements.first { same($0.text, s.text) } }
                        showLine(aboutChanges: true)
                    }
                    failed(p, at: at.flatMap { place(error, in: $0) }, job)
                    // What an open transaction has changed is on screen, and hasn't been kept.
                    if p.isLost || s.isCommit { changes += 1 }
                    if !done.isEmpty || p.isLost || s.isCommit { _ = await refresh(done.map(\.s), job) }
                    return
                }
            }
            if isPart { let isSaid = sql == job.line; list.forget(done.filter { Self.hasHit($0.command) }.compactMap(\.instead)); showLine(aboutChanges: true, isForced: isSaid); if isSaid { restAt = Date() } }
            guard isCurrent(job) || !done.isEmpty else { return }
            // Someone can have gone elsewhere meanwhile, or have written something new.
            if isCurrent(job), page === from { if let result { enter(result, job, isTyped: true); Task { await decorate(result) } } else if !isAgain, line == text { if isRecalled, !leaveLine() { sayUntaken() }; showLine(aboutChanges: isAboutChanges, isForced: true); if isAboutChanges { restAt = Date() } } }
            let words = ([Self.words(done)] + said).filter { !$0.isEmpty }.joined(separator: "  "); if !words.isEmpty { remark = Remark(text: words.prefix(1).uppercased() + words.dropFirst()) }
            if !done.isEmpty, let why = await refresh(done.map(\.s), job) { remark = Remark(text: (remark?.text ?? "Done") + ". The rows here couldn’t be loaded again: \(why)") }
        }
    }

    /// The statement as a page of a table, when it is exactly that.
    private func look(_ s: SQLStatement) async throws(Problem) -> Look? {
        guard let catalog, let t = Look(reading: s, in: catalog).flatMap({ catalog[$0.table] }) else { return nil }
        return Look(reading: s, in: catalog, try await facts(of: t))
    }

    private func send(_ s: SQLStatement, _ text: String, _ job: Job) async throws(Problem) -> (Postgres.Answer, isChange: Bool) {
        if s.purpose == .reads {
            let isCareful = isCareful, sql = s.text
            do throws(Problem) { let a = try await ask { (c) async throws(Problem) in try await c.read(sql, limit: Self.most, keeps: !isCareful) }; if !isCareful, s.lastsWithConnection { hasSettings = true; changes += 1 }; return (a, false) } catch {
                guard error.code == "25006" else { throw error }
                if isCareful { throw Problem(text: readOnly) }
                // Something in it changes data after all, and nobody could have known. Nothing has come of it so far, and nothing will when it isn't wanted any more.
                guard isCurrent(job) || job.changing != nil, !job.isStopped else { throw .stopped }
                if job.changing == nil { job.changing = text; underway.append(text) }
                mustFinish = true
            }
        }
        // A connection that has been quiet for a while may be dead. Better to find out with something harmless.
        if main?.transaction == Postgres.Transaction.none, Date().timeIntervalSince(lastUsed) > 20 { _ = try await ask { (c) async throws(Problem) in try await c.run("select 1") } }
        let p = try await connection(), wasInside = p.transaction != .none
        rest(); defer { rest() }
        do { let a = try await p.change(s.text, limit: 10_000, isAlone: s.isAboutTransaction); if s.lastsWithConnection { hasSettings = true }; return (a, true) } catch {
            guard error.isLost else { throw error }
            main = nil; forgetSettings(); throw Problem(text: wasInside && !s.isCommit ? Self.lostTransaction : Self.lost, isLost: true)
        }
    }

    /// What is on screen may be different now, and so may the tables. Says what was in the way, if anything was.
    private func refresh(_ all: [SQLStatement], _ job: Job) async -> String? {
        do throws(Problem) {
            // What was set for a connection is gone with it, and a name alone can mean another table since then.
            if mustLearn || all.contains(where: \.canChangeTables), main?.transaction != .failed { try await learn(); mustLearn = false; Task { await learnColumns() } }
            // The change itself is done, so the next click doesn't have to wait any longer.
            mustFinish = false
            guard isCurrent(job), main?.transaction != .failed, page.readAt != changes else { return nil }
            try await readAgain(page); return nil
        } catch { return !isCurrent(job) ? nil : error.wasStopped ? "it was stopped" : error.text }
    }

    /// Finds out about the columns of a result what isn't known from the result itself.
    private func decorate(_ p: Page) async {
        for id in Set(p.columns.map(\.table)) { if id != 0, known[id] == nil, let t = catalog?[id] { _ = try? await facts(of: t, isBeside: true) } }
        let new = p.columns.map { c -> GridColumn in
            guard c.column == nil, let f = known[c.table], let column = f.columns.first(where: { $0.number == c.number }) else { return c }
            var c = c; c.column = column; c.type = shortType(column.type); c.kind = column.kind; c.link = f.link(of: column.name); c.isKey = f.primaryKey.contains(column.name); return c
        }
        if new != p.columns { p.columns = new; p.version += 1; if p === page { mark() } }
    }

    /// The word the server complains about.
    private func place(_ e: Problem, in s: SQLStatement) -> NSRange? {
        guard let position = e.position, position > 0 else { return nil }
        let at = s.start + s.text.unicodeScalars.prefix(position - 1).reduce(0) { $0 + ($1.value > 0xffff ? 2 : 1) }, words = SQLText(sql).tokens
        var end = at + 1
        if var i = words.firstIndex(where: { $0.range.contains(at) }) {
            // "u.emial" is one thing.
            while i + 2 < words.count, words[i + 1].value == ".", [.word, .name, .keyword].contains(words[i + 2].kind) { i += 2 }
            end = words[i].range.upperBound
        }
        return end <= (sql as NSString).length ? NSRange(location: at, length: end - at) : nil
    }

    /// It did something to a row. What waits for that row isn't done by a statement that hasn't found it.
    private static func hasHit(_ command: String) -> Bool { command.split(separator: " ").last.flatMap { Int($0) } != 0 }
    /// "UPDATE 3" and the like in words, added up where it is the same: "3 rows changed, 2 rows added".
    private static func words(_ all: [(s: SQLStatement, command: String, instead: RowChange?)]) -> String {
        var parts: [(what: String, rows: Int?)] = []
        func add(_ what: String, _ rows: Int? = nil) { if let i = parts.firstIndex(where: { $0.what == what }) { if let rows { parts[i].rows! += rows } } else { parts.append((what, rows)) } }
        for (s, command, _) in all {
            let w = command.split(separator: " "), n = w.last.flatMap { Int($0) } ?? 0
            switch w.first {
            case "UPDATE"?, "MERGE"?: add("changed", n)
            case "INSERT"?: add("added", n)
            case "DELETE"?: add("deleted", n)
            case "COPY"?: add("copied", n)
            // It goes into a new table.
            case "SELECT"?: if s.purpose == .changes { add("added", n) }
            case "BEGIN"?, "START"?: add("transaction open")
            case "COMMIT"?: add("committed")
            case "ROLLBACK"?: add("rolled back")
            case "SET"?: add(s.lastsWithConnection ? "set, for as long as this connection lasts" : "set")
            case "DO"?, "CALL"?: add("done")
            case "SHOW"?, "EXPLAIN"?, nil: break
            default: add(command.lowercased() + " done")
            }
        }
        return parts.map { p in p.rows.map { "\($0 == 1 ? "1 row" : "\(longCount($0)) rows") \(p.what)" } ?? p.what }.joined(separator: ", ")
    }
    private static func words(_ all: [RowChange]) -> String {
        [(RowChange.Kind.values, "changed"), (.gone, "deleted"), (.new, "added")].compactMap { kind, what in let n = all.count { $0.kind == kind }; return n == 0 ? nil : "\(n == 1 ? "1 row" : "\(n) rows") \(what)" }.joined(separator: ", ")
    }

    func endTransaction(keep: Bool) { perform(SQLText(keep ? "commit" : "rollback").statements, isAgain: true) }

    // MARK: What was typed before

    /// What has been written there, and not only been looked at.
    private func keepDraft() { leaveHistory(); if isDraft, !line.isEmpty { remember(line) } }
    private func remember(_ text: String) { model.databases.remember(entry) { m in m.history.removeAll { $0.text == text }; m.history.insert(.init(text: text, at: Date()), at: 0); m.history = Array(m.history.prefix(400)) } }
    var isRecalled: Bool { recalled != nil }
    /// The statement before this one, as ↑ does it in a terminal.
    @discardableResult func earlier() -> String? { recall((recalled ?? -1) + 1) }
    @discardableResult func later() -> String? { recalled.flatMap { recall($0 - 1) } }
    /// The one at this place in the history, which is only looked at until someone goes on from there. -1: what stood there before.
    @discardableResult func recall(_ i: Int) -> String? {
        let all = model.databases.memory(entry).history
        guard i < all.count, i >= 0 || isRecalled else { return nil }
        if !isRecalled { beforeRecall = isDraft ? sql : nil }
        isRecalling = true; defer { isRecalling = false }
        recalled = i < 0 ? nil : i; sql = i < 0 ? beforeRecall ?? own : all[i].text
        return i < 0 ? nil : sql
    }
    /// Whoever goes on with something else has only looked. What stood there before that counts.
    private func leaveHistory() { recall(-1) }
}
