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
    /// Changes to its rows that waited when someone went elsewhere, and how they were before each step.
    fileprivate(set) var left: [RowChange] = []
    @ObservationIgnored fileprivate var leftSteps: [[RowChange]] = []
    /// It did something, so it isn't run again just to show it.
    fileprivate(set) var isOnce = false
    /// Tables of which each row here has only one row in it, so it is clear which one to change.
    fileprivate(set) var single: Set<UInt32> = []
    var showsStructure = false
    var cursor: GridPlace? { didSet { if cursor != oldValue { onCursor() } } }
    /// The other corner when several cells are chosen.
    var anchor: GridPlace?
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
    fileprivate enum Action { case file(URL), putBack([RowChange]), page(Page) }
    /// Rows of another table that name the chosen one.
    struct Reference: Identifiable, Equatable { var id: String { link.name + link.target.joined() }; var table: Relation, link: Link, value: String, count: Int? }
    typealias Problem = Postgres.Problem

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
            if problem != nil { problem = nil; problemRange = nil }
            if !isRecalling { recalled = nil }
            // Changed by hand, it is a statement like any other. Until that is taken back.
            if !waiting.isEmpty, sql != asked { overwritten = (asked, waiting); waiting = []; mark() } else if let o = overwritten, sql == o.text { overwritten = nil; asked = o.text; waiting = o.changes; mark() }
        }
    }
    /// Changes to rows that stand in the line and wait to be saved, in the order in which they were made.
    private(set) var waiting: [RowChange] = []
    /// Where they are on screen, and the rows that will be gone.
    private(set) var changed: [GridPlace: String?] = [:]
    private(set) var going: Set<Int> = []
    /// The file that all rows are being written to.
    private(set) var saving: String?
    private(set) var problem: Problem?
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
    /// What waits, as it was before each change.
    @ObservationIgnored private var steps: [[RowChange]] = []
    @ObservationIgnored private var asked = ""
    private var overwritten: (text: String, changes: [RowChange])?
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
    private func forgetSettings() { if hasSettings { hasSettings = false; mustLearn = true } }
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
    @ObservationIgnored private var beforeRecall = ""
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
    var isCareful: Bool { model.databases.isCareful(name) }
    /// It leads somewhere else than the file says by now.
    var isOutdated: Bool { opened.map { o in database.map { $0 != o } ?? false } ?? false }
    var isChanging: Bool { !underway.isEmpty }
    /// How many changes aren't saved, also on pages further back.
    var unsaved: Int { allWaiting.reduce(0) { $0 + $1.count } }
    private var allWaiting: [RowChange] { waiting + (overwritten?.changes ?? []) + (back + forward).flatMap(\.left) }
    /// Something would be lost with it.
    var isUnfinished: Bool { isInTransaction || isChanging || unsaved > 0 || saving != nil }
    /// The line says something else than what is shown.
    var isDraft: Bool { sql.trimmingCharacters(in: .whitespacesAndNewlines) != page.sql }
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
    }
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
        // What isn't saved belongs to the database it was made in, whatever the file says by now.
        guard let d = (isUnfinished ? opened : nil) ?? database else { return .failure(Problem(text: "“\(name)” isn’t in your databases file any more.", isLost: true)) }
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
    /// `line`: what stood above the rows at the time.
    private final class Job { let number: Int, line: String, start = Date(); var changing: String?, isStopped = false; init(_ number: Int, _ changing: String?, _ line: String) { self.number = number; self.changing = changing; self.line = line } }
    /// Whether what was begun is still what is wanted.
    private func isCurrent(_ job: Job) -> Bool { turn == job.number }
    /// What is being done, and what comes after it.
    @ObservationIgnored private var jobs: [Job] = []

    /// A new wish takes the place of one that is still being looked up. What changes something is always done, and always heard of, whatever is clicked meanwhile.
    private func begin(changing text: String? = nil, isQuiet: Bool = false, _ body: @escaping @MainActor (Job) async throws(Problem) -> Void) {
        turn += 1; let job = Job(turn, text, sql), old = task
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
            if var u = unheard { unheard = nil; if let problem { u.hint = problem.text }; problem = u; problemRange = nil }
            isBusy = false; isSlow = false; changing = nil
        }
    }
    /// Ends all of it. Between two statements of a script, the server has nothing to stop.
    func stop() { guard isBusy else { return }; for j in jobs { j.isStopped = true }; main?.stop() }

    private func failed(_ p: Problem, at range: NSRange? = nil, _ job: Job) {
        if job.changing != nil { failures += 1 }
        guard isCurrent(job) else { if job.changing != nil { unheard = p }; return }
        if catalog == nil { phase = .failed(p.text); return }
        problem = p.wasStopped ? Problem(text: "Stopped.") : p.isTooSlow ? Problem(text: "This took more than 30 seconds. Narrow it down, or write the statement yourself: then it may take as long as it needs.") : p
        problemRange = range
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
        p.columns = columns(a.columns); p.rows = Array(a.rows.prefix(size)); p.hasMore = a.rows.count > size; p.isStuck = false; p.seconds = a.seconds; p.single = p.table.map { [$0.id] } ?? []; p.readAt = changes; p.version += 1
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
            guard a.columns.map(\.name) == p.columns.map(\.name) else { if let t = p.table { known[t.id] = nil }; try await readAgain(p); return }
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
        let written = waiting.isEmpty && sql != job.line ? sql : nil
        if written == nil { keepDraft(); if !isTyped { onShow(job.start) } }
        defer { if let written { sql = written } }
        // The same thing again is no step of its own.
        if page.sql != p.sql, !page.sql.isEmpty || !back.isEmpty { back.append(page); clearForward(); if back.count > 30, let i = back.firstIndex(where: \.left.isEmpty) { back.remove(at: i) } } else { p.scroll = page.scroll; p.widths = page.widths }
        if page.look?.table == p.look?.table, p.look != nil { p.widths = page.widths; p.scroll.x = page.scroll.x; p.showsStructure = p.showsStructure || page.showsStructure && page.sql == p.sql }
        shown(p)
        if let look = p.look { model.databases.remember(name) { m in m.last = look; m.recent.removeAll { $0 == look.table }; m.recent.insert(look.table, at: 0); m.recent = Array(m.recent.prefix(12)) } }
    }
    private func shown(_ p: Page) {
        let from = page; page.onCursor = {}; page = p; p.onCursor = { [weak self] in self?.findReferences() }
        if let o = overwritten { overwritten = nil; waiting = o.changes }
        // What waits stays in the line as long as its table is on screen. Otherwise it waits with the page it was made on.
        if from !== p, !waiting.isEmpty, p.look == nil || !waiting.allSatisfy({ $0.table.id == p.table?.id }) {
            let n = waiting.reduce(0) { $0 + $1.count }, tables = waiting.reduce(into: [String]()) { if !$0.contains($1.table.name) { $0.append($1.table.name) } }.formatted(.list(type: .and))
            from.left = waiting; from.leftSteps = steps; waiting = []; steps = []; remark = Remark(text: n == 1 ? "1 change to \(tables) isn’t saved." : "\(n) changes to \(tables) aren’t saved.", button: n == 1 ? "Show It" : "Show Them", isDone: false, action: .page(from))
        }
        var all = waiting
        for l in p.left { if let i = all.firstIndex(where: { isSame($0, l) }) { for v in l.values where all[i].kind == .values && all[i][v.column] == nil { all[i].row[v.column] = l.row[v.column] ?? nil; all[i].set(v.column, to: v.value) } } else { all.append(l) } }
        if !p.left.isEmpty { steps = waiting.isEmpty ? p.leftSteps : [] }
        p.left = []; p.leftSteps = []; wait(for: all); problem = nil; problemRange = nil; findReferences()
    }
    /// What is in the database at a glance.
    func showOverview() { if !page.sql.isEmpty { step(to: Page("")) { back.append($0); clearForward() } } }
    /// Where someone had been before going back is forgotten, but not what still waits there.
    private func clearForward() { back.insert(contentsOf: forward.filter { !$0.left.isEmpty }, at: max(0, back.count - 1)); forward = [] }
    func goBack() { guard let p = back.popLast() else { return }; step(to: p) { forward.append($0) } }
    func goForward() { guard let p = forward.popLast() else { return }; step(to: p) { back.append($0) } }
    private func step(to p: Page, _ leave: (Page) -> Void) {
        if isBusy, !isChanging { turn += 1; main?.stop(isAsked: false); isBusy = false; isSlow = false; changing = nil }
        onLeave(); keepDraft(); leave(page); remark = nil; shown(p); onShow(Date())
        if let u = unheard { unheard = nil; problem = u }
        if p.look != nil, p.readAt != changes { begin(isQuiet: true) { [self] (job: Job) async throws(Problem) in try await readAgain(p) } }
    }
    /// The page itself, wherever it is by now.
    private func goBack(to p: Page) {
        if let i = back.firstIndex(where: { $0 === p }) { let between = back[(i + 1)...].reversed(); back.removeSubrange(i...); step(to: p) { forward.append($0); forward += between } }
        else if let i = forward.firstIndex(where: { $0 === p }) { let between = forward[(i + 1)...].reversed(); forward.removeSubrange(i...); step(to: p) { back.append($0); back += between } }
    }

    /// Rows can have changed since.
    func reload() {
        guard !page.isOnce else { return }
        let p = page
        guard p.look != nil else {
            if !waiting.isEmpty { problem = Problem(text: waiting.count == 1 ? "Save your change first, or take it back with Esc." : "Save your changes first, or take them back with Esc."); return }
            if !p.sql.isEmpty { keepDraft(); sql = p.sql; perform(SQLText(p.sql).statements, isAgain: true) }; return
        }
        begin { [self] (job: Job) async throws(Problem) in if let t = p.table { known[t.id] = nil }; try await readAgain(p) }
    }
    /// The same rows, as they are now. A statement of someone's own is only run again when it was quick.
    private func readAgain(_ p: Page) async throws(Problem) {
        let at = p.cursor, other = p.anchor, rows = at.map { c in min(c.row, other?.row ?? c.row)...max(c.row, other?.row ?? c.row) }, chosen = rows.map { $0.map { sign(of: $0, in: p) } } ?? []
        defer { if let at, let rows, p.cursor == at, p.anchor == other { follow(chosen, from: rows.lowerBound, at, other, in: p) }; keepCursor(p); if p === page { mark(); findReferences() } }
        if p.look != nil {
            if let t = p.table.flatMap({ catalog?[$0.tableName] }) { p.table = t; p.facts = try await facts(of: t) }
            // It can need the name of its schema by now, or not any more.
            if let catalog, let new = p.look?.sql(in: catalog, p.facts), new != p.sql { let isShown = p === page && sql == p.sql; p.sql = new; if isShown { sql = new } }
            try await load(p, atLeast: p.rows.count)
        } else if !p.sql.isEmpty, !p.isOnce, p.seconds < 2 {
            let sql = p.sql, a = try await ask { (c) async throws(Problem) in try await c.read(sql, limit: Self.most) }
            guard a.columns.count == p.columns.count else { return }
            p.rows = a.rows; p.hasMore = a.hasMore; p.total = a.hasMore ? nil : .exact(a.rows.count); p.readAt = changes; arrange(p); p.version += 1
        }
    }
    /// What tells a row from the others on screen: its key, or else all of it.
    private func sign(of row: Int, in p: Page) -> [String?] {
        guard p.rows.indices.contains(row) else { return [] }
        return p.table.flatMap { t in p.facts?.key(of: record(row, of: t.id, in: p)) }.map { [$0] } ?? p.rows[row]
    }
    /// The rows can be in other places now. What was chosen are still the same ones, or nothing is chosen any more.
    private func follow(_ chosen: [[String?]], from start: Int, _ at: GridPlace, _ other: GridPlace?, in p: Page) {
        func fits(_ r: Int) -> Bool { r + chosen.count <= p.rows.count && chosen.indices.allSatisfy { sign(of: r + $0, in: p) == chosen[$0] } }
        guard let first = chosen.first, !fits(start) else { return }
        if let r = p.rows.indices.first(where: { sign(of: $0, in: p) == first && fits($0) }) { p.cursor = GridPlace(row: at.row + r - start, column: at.column); if let other { p.anchor = GridPlace(row: other.row + r - start, column: other.column) } }
        else if other != nil { p.anchor = nil; if let r = p.rows.indices.first(where: { sign(of: $0, in: p) == chosen[at.row - start] }) { p.cursor = GridPlace(row: r, column: at.column) } }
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
        guard !isCareful, let id = column.map({ page.columns.indices.contains($0) ? page.columns[$0].table : 0 }) ?? page.table?.id, page.single.contains(id), let t = catalog?[id], t.kind == .table || t.kind == .partitioned, let f = known[id] ?? (page.table?.id == id ? page.facts : nil) else { return nil }
        let r = record(row, of: id); return f.key(of: r) == nil ? nil : (t, f, r)
    }
    func canChange(row: Int, column: Int) -> Bool { target(row, column) != nil && page.columns[column].column?.isGenerated == false }
    func canChange(row: Int) -> Bool { target(row) != nil }
    /// Says why this can't be changed here, where that isn't obvious.
    func sayWhyFixed(_ at: GridPlace) {
        guard !canChange(row: at.row, column: at.column), page.columns.indices.contains(at.column) else { return }
        let c = page.columns[at.column]
        guard !isCareful else { note(readOnly); return }
        guard let t = catalog?[c.table] ?? page.table else { note("\(c.name) is worked out, so there is nothing to change."); return }
        guard !t.isView else { note("\(t.name) is a view. Its rows can only be changed where they come from."); return }
        guard page.single.contains(t.id) else { note("It isn’t certain which row of \(t.name) this is. Open the table to change it."); return }
        note(c.column == nil ? "\(c.name) is worked out, so there is nothing to change." : c.column?.isGenerated == true ? "The database works \(c.name) out by itself." : (known[t.id] ?? page.facts)?.identity.isEmpty == true ? "Nothing tells the rows of \(t.name) apart, so they can only be changed with SQL." : "The key of \(t.name) has to be among the columns to change a row.")
    }

    /// One value of one row. It stays the same one when the rows are read again and that row has moved.
    struct Cell { fileprivate let table: Relation, facts: TableFacts, row: [String: String?]; let name: String; var isRequired: Bool { facts[name]?.isRequired == true } }
    func cell(_ at: GridPlace) -> Cell? {
        guard canChange(row: at.row, column: at.column), let (t, f, r) = target(at.row, at.column), let name = page.columns[at.column].column?.name else { return nil }
        return Cell(table: t, facts: f, row: r, name: name)
    }
    /// Where it is on screen by now.
    func place(of c: Cell) -> GridPlace? {
        guard let column = page.columns.firstIndex(where: { $0.table == c.table.id && $0.column?.name == c.name }), let key = c.facts.key(of: c.row) else { return nil }
        return page.rows.indices.first { c.facts.key(of: record($0, of: c.table.id)) == key }.map { GridPlace(row: $0, column: column) }
    }

    /// Writes it into the line. Nothing happens to the database until it is saved.
    func change(row: Int, column: Int, to value: String?) { change([GridPlace(row: row, column: column)].compactMap(cell), to: value) }
    func change(_ cells: [Cell], to value: String?) {
        bringBack(); var new = waiting
        for c in cells {
            if let i = new.firstIndex(where: { $0.table.id == c.table.id && $0.fits(c.row) }) {
                // The rest of the row can have been read again since.
                for (column, v) in c.row where new[i][column] == nil { new[i].row[column] = v }
                new[i].set(c.name, to: value)
            } else if var n = RowChange(c.table, c.facts, row: c.row) { n.set(c.name, to: value); new.append(n) }
        }
        write(new)
    }
    /// One row of a table. It stays the same one when the rows are read again, also while a menu is open for it.
    struct Line { fileprivate let table: Relation, facts: TableFacts, row: [String: String?] }
    func lines(_ rows: ClosedRange<Int>) -> [Line] { rows.compactMap { target($0).map { Line(table: $0, facts: $1, row: $2) } } }
    func deleteRows(_ rows: ClosedRange<Int>) { deleteRows(lines(rows)) }
    func deleteRows(_ lines: [Line]) {
        bringBack(); var new = waiting
        for l in lines {
            guard var c = RowChange(l.table, l.facts, row: l.row, kind: .gone) else { continue }
            // All of the row has to be as it is on screen, and what has been changed in it already doesn't matter any more.
            if let i = new.firstIndex(where: { isSame($0, c) }) { c.row.merge(new[i].row) { $1 }; new[i] = c } else { new.append(c) }
        }
        write(new)
    }
    /// Rows that were going to be deleted stay.
    func keepRows(_ lines: [Line]) { bringBack(); write(waiting.filter { c in c.kind != .gone || !lines.contains { c.table.id == $0.table.id && c.fits($0.row) } }) }
    /// Another row like it, which can still be made different in the line.
    func duplicateRow(_ row: Int) { if let l = lines(row...row).first { duplicateRow(l) } }
    func duplicateRow(_ line: Line) {
        let (t, f, r) = (line.table, line.facts, line.row); bringBack()
        guard let c = RowChange(t, f, row: r.filter { n, _ in !(f.identity.contains(n) && (f[n]?.standard != nil || f[n]?.isGenerated == true || f[n]?.kind == .number && f.identity.count == 1)) }, kind: .new) else { return }
        write(waiting + [c]); onWrite()
    }
    private func write(_ new: [RowChange]) {
        let new = new.filter { !$0.isEmpty }
        guard new != waiting else { return }
        if waiting.isEmpty { keepDraft() }
        steps.append(waiting); remark = nil; wait(for: new)
    }
    /// What was written over them in the line goes into the history, and they are there again.
    private func bringBack() { guard let o = overwritten else { return }; keepDraft(); overwritten = nil; wait(for: o.changes) }
    /// Both are about the same row.
    private func isSame(_ a: RowChange, _ b: RowChange) -> Bool { a == b || a.kind != .new && b.kind != .new && a.table.id == b.table.id && a.fits(b.row) }
    /// Puts them in the line, and on screen in their places.
    private func wait(for new: [RowChange]) { if new != waiting { told = nil }; waiting = new; asked = new.map(\.sql).joined(separator: ";\n"); sql = new.isEmpty ? page.sql : asked; mark() }

    /// Finds the rows on screen that something waits for.
    private func mark() {
        var cells: [GridPlace: String?] = [:], rows: Set<Int> = []
        for c in waiting where c.kind != .new {
            let columns = page.columns.enumerated().compactMap { i, k in k.table == c.table.id ? k.column.map { (at: i, name: $0.name) } : nil }
            let key = c.facts.identity.map { n in (at: columns.first { $0.name == n }?.at, value: c.row[n] ?? nil) }
            guard !key.isEmpty, key.allSatisfy({ $0.at != nil }) else { continue }
            for (r, row) in page.rows.enumerated() where key.allSatisfy({ row[$0.at!] == $0.value }) {
                if c.kind == .gone { rows.insert(r) } else { for k in columns { if let v = c[k.name] { cells[GridPlace(row: r, column: k.at)] = .some(v) } } }
            }
        }
        if cells != changed { changed = cells }
        if rows != going { going = rows }
    }

    /// Back to what is shown.
    func takeBack() {
        if waiting.isEmpty { keepDraft() }; if let text = overwritten?.text ?? (waiting.count > 1 ? asked : nil) { remember(text) }
        steps = []; overwritten = nil; wait(for: []); problem = nil; problemRange = nil
    }
    /// Only the last step: what was written over the changes, or the last one of them.
    func takeBackLast() {
        if overwritten != nil { bringBack() } else if waiting.isEmpty { takeBack() } else { wait(for: steps.popLast() ?? waiting.dropLast()) }
        problem = nil; problemRange = nil
    }

    /// Saves what waits: all of it, or nothing.
    func save() { if Date().timeIntervalSince(askedAt) >= Self.readingTime { keep(waiting) } }
    /// When someone was asked to save again. Pressing twice, or for long, can't be the answer to something nobody has read yet.
    @ObservationIgnored private var askedAt = Date.distantPast
    static var readingTime = 0.7
    /// What goes along with these, as someone has been told.
    @ObservationIgnored private var told: (changes: [RowChange], along: [Postgres.Along])?
    /// The same change as it is by now. Nil when it doesn't wait any more: it has been saved or taken back since.
    private func stillWaiting(_ wish: RowChange) -> RowChange? {
        guard var c = allWaiting.first(where: { $0.kind == wish.kind && isSame($0, wish) }) else { return nil }
        for v in c.values where wish[v.column] != .some(v.value) { c.set(v.column, to: c.row[v.column] ?? nil) }
        return c.isEmpty ? nil : c
    }
    private func keep(_ wish: [RowChange], isBack: Bool = false) {
        let text = wish.map(\.sql).joined(separator: ";\n")
        guard !wish.isEmpty, !isCareful, !underway.contains(text) else { return }
        let before = failures
        begin(changing: text) { [self] (job: Job) async throws(Problem) in
            // Something else may have been done first. When that went wrong, nobody had heard of it yet.
            guard isBack || failures == before else { return }
            var all = isBack ? wish : wish.compactMap(stillWaiting), answers: [Postgres.Answer] = []
            guard !all.isEmpty else { _ = await refresh([], job); return }
            while !all.isEmpty {
                let edits = all.map { c in Postgres.Edit(sql: c.exact + (c.told.isEmpty ? "" : " returning " + c.told.map(sqlName).joined(separator: ", ")), check: c.check, expected: c.expected, look: c.look, table: c.table.id, isDeletion: c.kind == .gone) }
                // Whoever takes back a new row doesn't want to keep what came with it.
                let known = isBack ? nil : told?.changes == all ? told!.along : []
                do throws(Problem) { if job.isStopped { throw .stopped }; answers = try await ask { (c) async throws(Problem) in try await c.edit(edits, along: known) }; break } catch {
                    // Someone else has had the same idea, or it did work the last time.
                    if let i = error.index, error.code == Problem.changed && all[i].kind == .values && all[i].values.map(\.value) == error.found || error.code == Problem.gone && all[i].kind == .gone { forget([all[i]], [[:]]); all.remove(at: i); continue }
                    await notKept(error, all, isBack, job); return
                }
            }
            changes += 1
            let stored = zip(all, answers).map { c, a in c.row.merging(Dictionary(zip(a.columns.map(\.name), a.rows.first ?? []), uniquingKeysWith: { $1 })) { $1 } }
            let ways = isBack ? [] : zip(all, stored).compactMap { $0.reverse(stored: $1) }
            forget(all, stored); put(all, stored)
            remark = all.isEmpty ? Remark(text: "It is like that already.") : Remark(text: Self.words(all) + Self.words(answers.last?.along ?? [], isOne: all.count { $0.kind == .gone } == 1), button: ways.count == all.count && !isBack ? "Put Back" : nil, action: .putBack(ways.reversed()))
            if isCurrent(job), !isDraft { onShow(job.start) }
            if let why = await refresh([], job) { remark?.text += ". The rows here couldn’t be loaded again: \(why)" }
        }
    }

    /// What has been saved doesn't wait any more. Someone can have gone on changing things in the meantime.
    private func forget(_ saved: [RowChange], _ stored: [[String: String?]]) {
        func rest(_ all: [RowChange]) -> [RowChange] {
            all.compactMap { w in
                guard let i = saved.firstIndex(where: { isSame($0, w) }) else { return w }
                if saved[i] == w || saved[i].kind == .gone { return nil }
                var new = w; new.row.merge(stored[i]) { $1 }; for v in w.values { new.set(v.column, to: v.value) }; return new.isEmpty ? nil : new
            }
        }
        // Also where someone has gone on from, and under what they have written since.
        for p in back + forward where !p.left.isEmpty { p.left = rest(p.left); p.leftSteps = [] }
        if let o = overwritten { let left = rest(o.changes); overwritten = left.isEmpty ? nil : (left.map(\.sql).joined(separator: ";\n"), left); steps = [] }
        if !waiting.isEmpty { steps = []; wait(for: rest(waiting)) }
    }
    /// A result that isn't simply a table may not be read again, so it gets the new values put in.
    private func put(_ all: [RowChange], _ stored: [[String: String?]]) {
        guard page.look == nil, !page.rows.isEmpty else { return }
        for (c, s) in zip(all, stored) where c.kind != .new {
            let fitting = page.rows.indices.filter { c.fits(record($0, of: c.table.id)) }
            if c.kind == .gone { for r in fitting.reversed() { page.rows.remove(at: r) } } else { for r in fitting { for (i, k) in page.columns.enumerated() where k.table == c.table.id { if let n = k.column?.name, let v = s[n] { page.rows[r][i] = v } } } }
        }
        page.version += 1; keepCursor(page); mark()
    }

    /// Says what was in the way. Nothing of it was kept, so all of it goes on waiting.
    private func notKept(_ e: Problem, _ all: [RowChange], _ isBack: Bool, _ job: Job) async {
        let end = isBack ? "Nothing has been put back." : "Nothing has been saved.", c = e.index.map { all[$0] }, isOne = all.count == 1
        var p = e, left = waiting, range: NSRange?, step: [RowChange]?, spot = c?.values.first?.column
        switch e.code {
        case Problem.changed:
            guard let c, let found = e.found else { break }
            let theirs = zip(c.checked, zip(found, c.expected)).filter { $1.0 != $1.1 }.map { (column: $0, now: $1.0) }; spot = theirs.first?.column
            p = Problem(text: Self.words(theirs), hint: end + (isBack ? "" : c.kind == .gone ? " Save again to delete the row all the same, or press Esc to keep it." : theirs.count == 1 ? " Save again to write yours over it, or press Esc to leave it." : " Save again to write yours over them, or press Esc to leave them."))
            if let k = left.firstIndex(where: { $0.kind == c.kind && isSame($0, c) }) {
                // From now on, this is what it was before. One step back is what they have made of it.
                for (n, f) in zip(c.checked, found) { left[k].row[n] = f; if let v = left[k][n] { left[k].set(n, to: v) } }
                var mine = left
                if c.kind == .gone { left[k].isSure = true; mine.remove(at: k) } else { for t in theirs { mine[k].set(t.column, to: t.now) } }
                step = mine
            }
        case Problem.gone: p = Problem(text: isOne ? "This row isn’t there any more." : "One of these rows isn’t there any more.", hint: end); if let c { left.removeAll { isSame($0, c) } }
        case Problem.more:
            let n = all.count { $0.kind == .gone }
            p = Problem(text: "Deleting \(n == 1 ? "this row" : "these \(longCount(n)) rows") also \([Self.rows(e.along, \.gone).map { "deletes " + $0 }, Self.rows(e.along, \.changed).map { "changes " + $0 }].compactMap(\.self).joined(separator: " and ")).", hint: "Nothing has been saved yet\(isInTransaction ? "" : ", and there is no way back from this"). Save again to go ahead, or press Esc to take it back.")
        case Problem.several: p = Problem(text: "There is more than one row like this, so it isn’t clear which one is meant.", hint: end)
        default:
            if e.isUnknown { p = Problem(text: "The connection broke off just when this was being saved. Look whether it was before you save it again.", isLost: true) }
            else if e.wasStopped { p = Problem(text: "Stopped.", hint: end) } else if !e.isLost || e.text != Self.lostTransaction { p.hint = [e.hint, end].compactMap(\.self).joined(separator: " ") }
            let parts = SQLText(asked).statements
            if !isBack, sql == asked, let c, let i = e.index, parts.count == all.count, let at = e.position {
                // In the line, the table stands without its schema.
                let short = Array(c.sql.unicodeScalars), long = Array(c.exact.unicodeScalars), same = zip(short, long).prefix { $0 == $1 }.count
                var e = e; e.position = at > same + 1 ? at - (long.count - short.count) : at; range = place(e, in: parts[i])
            }
        }
        if !isBack, !waiting.isEmpty { let before = waiting; wait(for: left.filter { !$0.isEmpty }); if waiting != before { steps = step.map { [$0.filter { !$0.isEmpty }] } ?? [] } }
        failed(p, at: range, job)
        told = e.code == Problem.more ? (all, e.along) : nil; if [Problem.changed, Problem.more].contains(e.code) { askedAt = Date() }
        if e.isLost { changes += 1 }
        if e.isLost || [Problem.changed, Problem.gone].contains(e.code) { page.readAt = -1; _ = await refresh([], job) }
        guard isCurrent(job), let c, let r = page.rows.indices.first(where: { c.fits(record($0, of: c.table.id)) }) else { return }
        page.anchor = nil; page.cursor = GridPlace(row: r, column: spot.flatMap { n in page.columns.firstIndex { $0.table == c.table.id && $0.column?.name == n } } ?? page.cursor?.column ?? 0)
    }
    /// "12 rows in orders, 3 in payments and 40 in 2 other tables"
    private static func rows(_ along: [Postgres.Along], _ how: KeyPath<Postgres.Along, Int>) -> String? {
        let all = along.filter { $0[keyPath: how] > 0 }, named = all.count > 3 ? Array(all.prefix(2)) : all, rest = all.dropFirst(named.count)
        guard !all.isEmpty else { return nil }
        let parts = named.map { (n: $0[keyPath: how], place: $0.table) } + (rest.isEmpty ? [] : [(n: rest.reduce(0) { $0 + $1[keyPath: how] }, place: "\(rest.count) other tables")])
        return parts.enumerated().map { i, p in "\(longCount(p.n))\(i > 0 ? "" : p.n == 1 ? " row" : " rows") in \(p.place)" }.formatted(.list(type: .and))
    }
    /// The same, after it is done.
    private static func words(_ along: [Postgres.Along], isOne: Bool) -> String {
        let gone = rows(along, \.gone), changed = rows(along, \.changed)
        return (gone.map { ", and \($0) with \(isOne ? "it" : "them")" } ?? "") + (changed.map { (gone == nil ? ", and " : ", ") + $0 + " changed" } ?? "")
    }
    /// What someone else has made of a row.
    private static func words(_ theirs: [(column: String, now: String?)]) -> String {
        func short(_ s: String?) -> String { let most = theirs.count == 1 ? 60 : 30; return s.map { "“\($0.count > most ? $0.prefix(most - 1) + "…" : $0[...])”" } ?? "null" }
        let names = theirs.map(\.column)
        if names.count > 3 { return "Someone has changed \(names.prefix(2).joined(separator: ", ")) and \(names.count - 2) other values of this row meanwhile." }
        return "Someone has changed \(names.formatted(.list(type: .and))) meanwhile. \(names.count == 1 ? "It is" : "They are") \(theirs.map { short($0.now) }.formatted(.list(type: .and))) now."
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
        case .putBack(let all)?: keep(all, isBack: true)
        case .page(let p)?: goBack(to: p)
        case nil: break
        }
    }

    // MARK: Running what was typed

    private var line: String { sql.trimmingCharacters(in: .whitespacesAndNewlines) }
    func run() {
        let text = line
        if text.isEmpty { takeBack(); return }
        if !waiting.isEmpty { save(); return }
        if text.hasPrefix("\\") { runShort(text); return }
        let all = SQLText(sql).statements, risks = all.compactMap(\.risk)
        // A second Return, or a double click. Once is enough.
        guard !all.isEmpty, !underway.contains(text) else { return }
        if let why = refused(all) { remember(text); problem = Problem(text: why); problemRange = nil }
        else if !risks.isEmpty { confirm(risks.joined(separator: " "), all) }
        else if page.isOnce, !isDraft { confirm("It has been run already, and it changes something each time.", all) }
        else { perform(all) }
    }
    /// Why this can't be run here at all.
    private func refused(_ all: [SQLStatement]) -> String? {
        guard isCareful, let s = all.first(where: { $0.purpose != .reads }) else { return nil }
        return s.purpose == .changes ? readOnly : "On \(name), each statement stands on its own and can only read."
    }
    private var readOnly: String { "\(name) is read-only here." }
    private func confirm(_ why: String, _ all: [SQLStatement]) { model.ask("Run this on “\(name)”?", why, "Run", true) { [weak self] in if $0 { self?.perform(all) } } }

    /// psql's short commands, as far as there is something to see for them here.
    private func runShort(_ text: String) {
        let words = text.split(separator: " ").map(String.init), name = words.dropFirst().first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ";")) }
        if ["\\d", "\\dt", "\\dt+", "\\d+", "\\l"].contains(words[0]), name == nil { takeBack(); showOverview() }
        else if words[0].hasPrefix("\\d"), let name, let catalog {
            let parts = name.split(separator: ".").map { unquoted(String($0)) ?? String($0) }
            if let t = catalog.find(schema: parts.count > 1 ? parts[0] : nil, name: parts.last ?? "") { keepDraft(); sql = page.sql; go(to: t, structure: true) } else { problem = Problem(text: "There is no table called \(name).") }
        } else { problem = Problem(text: "That is a command of psql. It works in the terminal.") }
    }

    /// `isAgain`: it wasn't typed just now, so it isn't remembered either.
    private func perform(_ all: [SQLStatement], isAgain: Bool = false) {
        let text = isAgain ? all.map(\.text).joined(separator: ";\n") : line, from = page
        guard !underway.contains(text) else { return }
        // Whoever has written something else over their changes may only want to look at something. Then the changes go on waiting.
        if !isAgain { if let o = overwritten, all.contains(where: { $0.purpose == .changes }) { overwritten = nil; remember(o.text) }; remember(text) }
        begin(changing: all.contains { $0.purpose != .reads } ? text : nil) { [self] (job: Job) async throws(Problem) in
            // The server can be there again by now.
            if catalog == nil { try await learn(); Task { await learnColumns() } }; if phase != .open { phase = .open }
            if all.count == 1, let look = try await look(all[0]) {
                // With a mistake in it, it is run as it was typed. Then the server says where exactly it is.
                do throws(Problem) { try await show(look, job, isTyped: true); return } catch { guard error.code.hasPrefix("42") else { throw error } }
            }
            var done: [(s: SQLStatement, command: String)] = [], said: [String] = [], result: Page?
            for s in all {
                do throws(Problem) {
                    if job.isStopped { throw .stopped }
                    let (a, isChange) = try await send(s, text, job)
                    said += a.notes; if isChange { done.append((s, a.command)); changes += 1 }
                    guard !a.columns.isEmpty else { continue }
                    let p = Page(s.text); p.columns = columns(a.columns); p.rows = a.rows; p.hasMore = a.hasMore; p.seconds = a.seconds; p.isOnce = isChange; p.single = Set(a.columns.map(\.table).filter { id in catalog?[id].map { s.hasOnce($0.name) } == true }); p.total = a.hasMore ? nil : .exact(a.rows.count); p.version = 1; p.readAt = changes; result = p
                } catch {
                    // With an open transaction, everything since its beginning is lost.
                    var p = error; let kept = p.text == Self.lostTransaction ? Array(done.prefix(done.lastIndex { $0.s.purpose == .begins } ?? 0)) : done, before = Self.words(kept)
                    if p.wasStopped, !p.isLost, job.changing != nil { p = Problem(text: "Stopped." + (done.isEmpty && (s.isAllOrNothing || !p.wasSent) ? " Nothing was changed." : "")) }
                    if !kept.isEmpty { p.hint = [p.hint, "Everything before it was done" + (before.isEmpty ? "." : ": \(before).")].compactMap(\.self).joined(separator: " ") }
                    failed(p, at: isAgain ? nil : place(error, in: s), job)
                    // What an open transaction has changed is on screen, and hasn't been kept.
                    if p.isLost { changes += 1 }
                    if !done.isEmpty || p.isLost { _ = await refresh(done.map(\.s), job) }
                    return
                }
            }
            guard isCurrent(job) || !done.isEmpty else { return }
            // Someone can have gone elsewhere meanwhile, or have written something new.
            if isCurrent(job), page === from { if let result { enter(result, job, isTyped: true); Task { await decorate(result) } } else if !isAgain, line == text { if let o = overwritten { overwritten = nil; wait(for: o.changes) } else { sql = page.sql } } }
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
            do throws(Problem) { let a = try await ask { (c) async throws(Problem) in try await c.read(sql, limit: Self.most, keeps: !isCareful) }; if !isCareful, s.lastsWithConnection { hasSettings = true }; return (a, false) } catch {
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
            if all.contains(where: \.canChangeTables), main?.transaction != .failed { try await learn(); Task { await learnColumns() } }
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
        if new != p.columns { p.columns = new; p.version += 1 }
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

    /// "UPDATE 3" and the like in words, added up where it is the same: "3 rows changed, 2 rows added".
    private static func words(_ all: [(s: SQLStatement, command: String)]) -> String {
        var parts: [(what: String, rows: Int?)] = []
        func add(_ what: String, _ rows: Int? = nil) { if let i = parts.firstIndex(where: { $0.what == what }) { if let rows { parts[i].rows! += rows } } else { parts.append((what, rows)) } }
        for (s, command) in all {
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

    private func keepDraft() { if isDraft, !line.isEmpty, waiting.isEmpty { remember(line) } }
    private func remember(_ text: String) { model.databases.remember(entry) { m in m.history.removeAll { $0.text == text }; m.history.insert(.init(text: text, at: Date()), at: 0); m.history = Array(m.history.prefix(400)) } }
    var isRecalled: Bool { recalled != nil }
    /// The statement before this one, as ↑ does it in a terminal.
    @discardableResult func earlier() -> String? { recall(1) }
    @discardableResult func later() -> String? { recall(-1) }
    private func recall(_ step: Int) -> String? {
        let all = model.databases.memory(entry).history, i = (recalled ?? -1) + step
        guard i < all.count, i >= -1, recalled != nil || step > 0 else { return nil }
        if recalled == nil { beforeRecall = sql }
        isRecalling = true; defer { isRecalling = false }
        recalled = i < 0 ? nil : i; sql = i < 0 ? beforeRecall : all[i].text
        return i < 0 ? nil : sql
    }
}
