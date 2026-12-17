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
    /// It did something, so it isn't run again just to show it.
    fileprivate(set) var isOnce = false
    /// Each row is one row of one table.
    fileprivate(set) var isDirect = false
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
    struct Remark: Equatable { var text: String; var button: String?; fileprivate var sql: String?; fileprivate var file: URL? }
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
    var sql = "" { didSet { if sql != oldValue { if problem != nil { problem = nil; problemRange = nil }; if !isRecalling { recalled = nil }; if pending != nil, sql != asked?.sql { pending = nil } } } }
    /// A change that stands in the line and waits for Return. Without a column, the whole row goes.
    struct Pending: Equatable { var row: Int; var column: Int?; var value: String? }
    private(set) var pending: Pending?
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
    @ObservationIgnored private var asked: (sql: String, reverse: String?)?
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
    static let onlyLooks = "Changing things here comes with the next update. Until then, the terminal can do it."
    private var isFixed: Bool { isCareful || model.databases.onlyLooks }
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
        begin { [self] () async throws(Problem) in
            do throws(Problem) { try await learn() } catch { if !error.wasStopped, name != entry, error.text.contains("does not exist"), error.text.contains("database ") { model.databases.isGone(self); return }; throw error }
            phase = .open
            if isServer { model.databases.arrived(at: self); measure(); return }
            Task { await learnColumns() }
            if let wanted { self.wanted = nil; try await show(wanted, isFirst: true) }
        }
    }

    /// The tables can have changed from outside.
    func learnAgain() { begin { [self] () async throws(Problem) in try await learn(); Task { await learnColumns() }; if let t = page.table.flatMap({ catalog?[$0.tableName] }) { page.table = t; page.facts = try await facts(of: t) } } }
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
    func note(_ text: String) { remark = Remark(text: text) }
    private func learnColumns() async {
        guard let a = await beside({ (p) async throws(Problem) in try await p.look(Catalog.columnsQuery, seconds: 20) }), let json = a.rows.first?.first ?? nil, let all = try? JSONDecoder().decode([String: [String]].self, from: Data(json.utf8)) else { return }
        columnNames = Dictionary(uniqueKeysWithValues: all.compactMap { k, v in UInt32(k).map { ($0, v) } })
    }

    private var user: String { "browser " + name }

    private func connect() async -> Result<Postgres, Problem> {
        guard let d = database else { return .failure(Problem(text: "“\(name)” isn’t in your databases file any more.", isLost: true)) }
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
                if parameters["options"] != nil, error.text.contains("connection pool") { parameters["options"] = nil }
                else if let next = others.first, ["does not exist", "permission denied for database", "pg_hba.conf"].contains(where: error.text.contains) { others.removeFirst(); parameters["dbname"] = next; first = first ?? error }
                else { return .failure(first ?? error) }
            }
        }
    }

    private func connection() async throws(Problem) -> Postgres {
        if let main, main.isOpen { return main }
        let open = opening ?? Task { await connect() }
        opening = open; let r = await open.value; opening = nil
        let p = try r.get(); main = p; return p
    }

    /// Asks the connection, and opens a new one when it is gone. Only for what does no harm when it is done twice.
    private func ask<T: Sendable>(_ what: (Postgres) async throws(Problem) -> T) async throws(Problem) -> T {
        rest(); defer { rest() }
        let p = try await connection(), wasInside = p.transaction != .none
        do { return try await what(p) } catch {
            guard error.isLost, !error.wasStopped, !isClosed else { throw error }
            main = nil
            if wasInside { isInTransaction = false; throw Problem(text: Self.lostTransaction, isLost: true) }
            let again = try await connection(); return try await what(again)
        }
    }
    private static let lostTransaction = "The connection broke off, and the open transaction with it. Nothing of it was kept."

    /// For what is found out besides. It has a connection of its own, so that it never holds up a click.
    private func beside<T: Sendable>(_ what: (Postgres) async throws(Problem) -> T) async -> T? {
        guard !isClosed, !isInTransaction else { return nil }
        if aside?.isOpen != true { guard case .success(let p) = await connect() else { return nil }; if aside?.isOpen == true { p.close() } else { aside = p } }
        guard let p = aside else { return nil }
        return try? await what(p)
    }

    /// A connection nobody uses is let go after a while. The next click opens it again.
    private func rest() {
        lastUsed = Date(); resting?.cancel()
        let work = DispatchWorkItem { [weak self] in guard let self else { return }; if isBusy || isInTransaction { rest() } else { letGo() } }
        resting = work; DispatchQueue.main.asyncAfter(deadline: .now() + (model.databases.shown === self ? 600 : model.databases.restsAfter), execute: work)
    }
    /// Another one is in the window now.
    func isLeft() { if main != nil || aside != nil || isBusy { rest() } }
    private func letGo() { main?.close(); aside?.close(); main = nil; aside = nil; model.tunnels.release(user) }
    /// The Mac has slept or changed networks.
    func renew() { guard !isInTransaction, !isBusy else { return }; main?.close(); aside?.close(); main = nil; aside = nil }
    func close() { isClosed = true; turn += 1; resting?.cancel(); letGo() }

    // MARK: One thing at a time

    /// A new wish takes the place of one that is still being looked up. What changes something is always finished first.
    private func begin(mustFinish: Bool = false, isQuiet: Bool = false, _ body: @escaping @MainActor () async throws(Problem) -> Void) {
        turn += 1; let mine = turn, old = task
        if isBusy, !self.mustFinish { main?.stop() }
        isBusy = true; changing = nil; if !isQuiet { problem = nil; problemRange = nil; remark = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in if let self, turn == mine, isBusy { isSlow = true } }
        task = Task { [weak self] in
            await old?.value
            guard let self, turn == mine, !isClosed else { return }
            self.mustFinish = mustFinish
            do throws(Problem) { try await body() } catch { if turn == mine { failed(error) } }
            self.mustFinish = false
            isInTransaction = main.map { $0.transaction != .none } ?? false; isTransactionBroken = main?.transaction == .failed
            if turn == mine { isBusy = false; isSlow = false; changing = nil }
        }
    }
    func stop() { if isBusy { main?.stop() } }

    private func failed(_ p: Problem, at range: NSRange? = nil) {
        if catalog == nil { phase = .failed(p.text); return }
        problemRange = range
        problem = p.wasStopped ? Problem(text: "Stopped.") : p.isTooSlow ? Problem(text: "This took more than 30 seconds. Narrow it down, or write the statement yourself: then it may take as long as it needs.") : p
    }
    /// Whether what was begun is still what is wanted.
    private func isCurrent(_ mine: Int) -> Bool { turn == mine }

    // MARK: Going somewhere

    func go(to t: Relation, structure: Bool = false) { begin { [self] () async throws(Problem) in let f = try await facts(of: t); try await show(Look.opening(t, f), structure: structure) } }
    func go(to look: Look) { begin { [self] () async throws(Problem) in try await show(look) } }

    private func show(_ look: Look, structure: Bool = false, isFirst: Bool = false, isTyped: Bool = false, after: (Page) -> Void = { _ in }) async throws(Problem) {
        let mine = turn
        guard let catalog else { return }
        guard let t = catalog[look.table] else {
            if isFirst, !isComing { return }
            remark = Remark(text: "\(name) has no table called \(look.table.name)."); return
        }
        let f = try await facts(of: t)
        var look = look
        // What isn't here can't be asked for.
        look.conditions.removeAll { if case .test(let c, _, _) = $0 { f[c] == nil } else { false } }; look.order.removeAll { f[$0.column] == nil }
        let p = Page(look.sql(in: catalog, f) ?? "", look: look); p.table = t; p.facts = f; p.showsStructure = structure
        try await load(p)
        guard isCurrent(mine) else { return }
        after(p); enter(p, isTyped: isTyped)
    }

    /// Fetches the first rows of a page, or all it had.
    private func load(_ p: Page, atLeast: Int = 0) async throws(Problem) {
        guard let look = p.look, let catalog else { return }
        let size = max(Self.heap, atLeast)
        guard let sql = look.page(in: catalog, p.facts, from: 0, count: size + 1) else { return }
        let a = try await ask { (c) async throws(Problem) in try await c.look(sql, seconds: 30) }
        p.columns = columns(a.columns); p.rows = Array(a.rows.prefix(size)); p.hasMore = a.rows.count > size; p.isStuck = false; p.seconds = a.seconds; p.isDirect = true; p.version += 1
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
        begin(isQuiet: true) { [self] () async throws(Problem) in
            p.isStuck = true
            let a = try await ask { (c) async throws(Problem) in try await c.look(sql, seconds: 30) }
            p.isStuck = false; p.rows += a.rows.prefix(Self.heap); p.hasMore = a.rows.count > Self.heap; p.version += 1; if !p.hasMore { p.total = .exact(p.rows.count) }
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

    private func enter(_ p: Page, isTyped: Bool = false) {
        keepDraft(); if !isTyped { onShow() }
        // The same thing again is no step of its own.
        if page.sql != p.sql, !page.sql.isEmpty || !back.isEmpty { back.append(page); forward = []; if back.count > 30 { back.removeFirst() } } else { p.scroll = page.scroll; p.widths = page.widths }
        if page.look?.table == p.look?.table, p.look != nil { p.widths = page.widths; p.scroll.x = page.scroll.x; p.showsStructure = p.showsStructure || page.showsStructure && page.sql == p.sql }
        shown(p)
        if let look = p.look { model.databases.remember(name) { m in m.last = look; m.recent.removeAll { $0 == look.table }; m.recent.insert(look.table, at: 0); m.recent = Array(m.recent.prefix(12)) } }
    }
    private func shown(_ p: Page) {
        page.onCursor = {}; page = p; p.onCursor = { [weak self] in self?.findReferences() }
        sql = p.sql; asked = nil; pending = nil; problem = nil; problemRange = nil; findReferences()
    }
    /// What is in the database at a glance.
    func showOverview() { if !page.sql.isEmpty { step(to: Page("")) { back.append($0); forward = [] } } }
    func goBack() { guard let p = back.popLast() else { return }; step(to: p) { forward.append($0) } }
    func goForward() { guard let p = forward.popLast() else { return }; step(to: p) { back.append($0) } }
    private func step(to p: Page, _ leave: (Page) -> Void) {
        if isBusy, !mustFinish { turn += 1; main?.stop(); isBusy = false; isSlow = false; changing = nil }
        keepDraft(); leave(page); remark = nil; shown(p); onShow()
    }

    /// Rows can have changed since.
    func reload() {
        guard !page.isOnce else { return }
        let p = page
        guard p.look != nil else { if !p.sql.isEmpty { keepDraft(); sql = p.sql; perform(SQLText(p.sql).statements, isAgain: true) }; return }
        begin { [self] () async throws(Problem) in if let t = p.table { known[t.id] = nil; p.facts = try await facts(of: t) }; try await load(p, atLeast: p.rows.count); keepCursor(p); findReferences() }
    }
    private func keepCursor(_ p: Page) { if let c = p.cursor, c.row >= p.rows.count || c.column >= p.columns.count { p.cursor = nil; p.anchor = nil } }

    func askWhereToSave() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = (page.table?.name ?? "result") + ".csv"; panel.canCreateDirectories = true
        panel.begin { [weak self] answer in if answer == .OK, let url = panel.url { self?.save(to: url) } }
    }
    /// All rows there are, not only those that have been loaded.
    func save(to file: URL) {
        guard !page.sql.isEmpty, !page.isOnce else { return }
        let sql = page.sql
        begin { [self] () async throws(Problem) in
            let n = try await ask { (c) async throws(Problem) in try await c.save(sql, to: file) }
            remark = Remark(text: "\(n == 1 ? "1 row" : "\(longCount(n)) rows") saved to \(file.lastPathComponent)", button: "Show It", file: file)
        }
    }

    // MARK: Which rows

    /// Asked for and not there yet. The next click goes on from here.
    @ObservationIgnored private var changing: Look?
    private func change(_ body: (inout Look, Relation, TableFacts) -> Void) {
        guard let now = changing ?? page.look, let t = page.table, let f = page.facts else { return }
        var look = now; body(&look, t, f); if look != now { go(to: look); changing = look }
    }
    func add(_ c: Condition) { add([c]) }
    func add(_ all: [Condition]) { change { l, _, _ in for c in all where !l.conditions.contains(c) { l.conditions.append(c) } } }
    func replace(_ i: Int, with c: Condition) { change { l, _, _ in if l.conditions.indices.contains(i) { l.conditions[i] = c } } }
    func remove(_ i: Int) { change { l, _, _ in if l.conditions.indices.contains(i) { l.conditions.remove(at: i) } } }
    func clearConditions() { change { l, _, _ in l.conditions = []; l.search = "" } }
    func search(_ words: String) { change { l, _, _ in l.search = words } }

    /// Up, down and back to how it was, or the way that is asked for.
    func sort(by column: String, isDown: Bool? = nil) {
        guard page.look == nil else { change { l, t, f in if let isDown { l.order = [Look.Order(column, isDown: isDown, nullsLast: isDown && f[column]?.isRequired != true)] } else { l.sort(by: column, t, f) } }; return }
        guard let i = page.columns.firstIndex(where: { $0.name == column }) else { return }
        let order = Look.Order(column, isDown: isDown ?? (page.sorted?.column == column && page.sorted?.isDown == false)), kind = page.columns[i].kind
        page.rows = page.rows.enumerated().sorted { a, b in Self.isBefore(a.element[i], b.element[i], kind, order.isDown) ?? (a.offset < b.offset) }.map(\.element)
        page.sorted = order; page.cursor = nil; page.anchor = nil; page.version += 1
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
        begin { [self] () async throws(Problem) in try await show(Look(table: t.tableName, conditions: [.test(link.target[0], .is, value)])) { $0.cursor = GridPlace(row: 0, column: 0); showsDetails = true } }
    }
    func follow(_ r: Reference) { begin { [self] () async throws(Problem) in let f = try await facts(of: r.table); var look = Look.opening(r.table, f); look.conditions = [.test(r.link.target[0], .is, r.value)]; try await show(look) } }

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
    func record(_ row: Int, of table: UInt32) -> [String: String?] {
        guard page.rows.indices.contains(row) else { return [:] }
        return Dictionary(zip(page.columns, page.rows[row]).compactMap { c, v in c.table == table ? c.column.map { ($0.name, v) } : nil }, uniquingKeysWith: { a, _ in a })
    }
    private func target(_ row: Int, _ column: Int? = nil) -> (Relation, TableFacts, [String: String?])? {
        guard !isFixed, page.isDirect, let id = column.map({ page.columns.indices.contains($0) ? page.columns[$0].table : 0 }) ?? page.table?.id, let t = catalog?[id], t.kind == .table || t.kind == .partitioned, let f = known[id] else { return nil }
        let r = record(row, of: id); return f.key(of: r) == nil ? nil : (t, f, r)
    }
    func canChange(row: Int, column: Int) -> Bool { target(row, column) != nil && page.columns[column].column?.isGenerated == false }
    func canChange(row: Int) -> Bool { target(row) != nil }

    /// Writes the statement. It is run with Return, like everything else that changes something.
    func change(row: Int, column: Int, to value: String?) {
        guard canChange(row: row, column: column), let (t, f, r) = target(row, column), let c = page.columns[column].column, var change = RowChange(t, f, row: r) else { return }
        change.set(c.name, to: value); guard !change.isEmpty else { return }
        var after = r; after[c.name] = value
        write(change.sql, reverse: change.reverse(stored: after)?.sql, Pending(row: row, column: column, value: value))
    }
    func deleteRow(_ row: Int) { if let (t, f, r) = target(row), let sql = f.delete(r, in: t) { write(sql, reverse: nil, Pending(row: row)) } }
    func duplicateRow(_ row: Int) {
        guard let (t, f, r) = target(row) else { return }
        write(f.insert(r, in: t, without: Set(f.identity.filter { f[$0]?.standard != nil || f[$0]?.isGenerated == true || f[$0]?.kind == .number && f.identity.count == 1 })), reverse: nil)
    }
    private func write(_ text: String, reverse: String?, _ change: Pending? = nil) { asked = (text, reverse); sql = text; pending = change; remark = nil; onWrite() }
    /// The line has a statement that waits for Return.
    @ObservationIgnored var onWrite: () -> Void = {}
    /// Something else is shown, because of a click.
    @ObservationIgnored var onShow: () -> Void = {}
    /// Up from the first row is the line.
    @ObservationIgnored var onLeaveUp: () -> Void = {}
    /// Someone wants to say which rows, by this column.
    @ObservationIgnored var onFilter: (String) -> Void = { _ in }
    func copied() { model.copied(in: "browser") }
    /// Back to what is shown.
    func takeBack() { if pending == nil { keepDraft() }; sql = page.sql; asked = nil; pending = nil; problem = nil; problemRange = nil }
    /// The button next to the remark.
    func act() { if let file = remark?.file { NSWorkspace.shared.activateFileViewerSelecting([file]) } else if let sql = remark?.sql { perform(SQLText(sql).statements, isAgain: true) } }

    // MARK: Running what was typed

    func run() {
        let text = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { takeBack(); return }
        if text.hasPrefix("\\") { runShort(text); return }
        let all = SQLText(sql).statements
        guard !all.isEmpty else { return }
        if let risk = all.lazy.compactMap(\.risk).first { confirm(risk, all) }
        else if page.isOnce, !isDraft { confirm("It has been run already, and it changes something each time.", all) }
        else { perform(all) }
    }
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
        let text = isAgain ? all.map(\.text).joined(separator: ";\n") : sql.trimmingCharacters(in: .whitespacesAndNewlines), asked = asked
        if !isAgain, asked?.sql != text { remember(text) }
        if isCareful, let s = all.first(where: { $0.purpose != .reads }) {
            problem = Problem(text: s.purpose == .changes ? "\(name) is read-only here." : "On \(name), each statement stands on its own and can only read."); return
        }
        if isFixed, all.contains(where: { $0.purpose != .reads }) { problem = Problem(text: Self.onlyLooks); return }
        let changes = all.contains { $0.purpose != .reads }
        begin(mustFinish: changes) { [self] () async throws(Problem) in
            let mine = turn
            if all.count == 1, let catalog, let look = Look(reading: all[0], in: catalog) { try await show(look, isTyped: true); return }
            var said: [String] = [], result: Page?, counted: String?
            for s in all {
                let a: Postgres.Answer
                do throws(Problem) { a = try await send(s) } catch {
                    if changes { try? await refresh(after: all) }
                    if isCurrent(mine) { failed(isFixed && error.code == "25006" ? Problem(text: isCareful ? "\(name) is read-only here." : Self.onlyLooks) : error, at: isAgain ? nil : place(error, in: s)) }
                    return
                }
                said += a.notes; if let words = Self.words(a.command) { counted = words }
                guard !a.columns.isEmpty else { continue }
                let p = Page(s.text); p.columns = columns(a.columns); p.rows = a.rows; p.hasMore = a.hasMore; p.seconds = a.seconds; p.isOnce = s.purpose != .reads; p.isDirect = s.readsOneTable; p.total = a.hasMore ? nil : .exact(a.rows.count); p.version = 1; result = p
            }
            if changes { try await refresh(after: all) }
            guard isCurrent(mine) else { return }
            if let result { enter(result, isTyped: true); Task { await decorate(result) } } else { if self.asked != nil { onShow() }; self.asked = nil; pending = nil; sql = page.sql }
            let isOne = counted == "1 row changed", reverse = asked?.sql == text && isOne ? asked?.reverse : nil
            let words = ([counted].compactMap(\.self) + said).joined(separator: "  ")
            if changes || !said.isEmpty, !words.isEmpty { remark = Remark(text: words, button: reverse == nil ? nil : "Put Back", sql: reverse) }
        }
    }

    private func send(_ s: SQLStatement) async throws(Problem) -> Postgres.Answer {
        let isReading = s.purpose == .reads, text = s.text, most = isReading ? Self.most : 10_000
        if isFixed { return try await ask { (c) async throws(Problem) in try await c.read(text, limit: most) } }
        if isReading, main?.transaction != .open { return try await ask { (c) async throws(Problem) in try await c.read(text, limit: most) } }
        // A connection that has been quiet for a while may be dead. Better to find out with something harmless.
        if main?.transaction == Postgres.Transaction.none, Date().timeIntervalSince(lastUsed) > 20 { _ = try await ask { (c) async throws(Problem) in try await c.run("select 1") } }
        let p = try await connection(), wasInside = p.transaction != .none
        rest(); defer { rest() }
        do { return try await p.run(text, limit: most) } catch {
            guard error.isLost, !error.wasStopped else { throw error }
            main = nil; throw Problem(text: wasInside ? Self.lostTransaction : "The connection broke off. Look whether this was done before you run it again.", isLost: true)
        }
    }

    /// What is on screen may be different now, and so may the tables.
    private func refresh(after all: [SQLStatement]) async throws(Problem) {
        let words = all.filter { $0.purpose == .changes }.map { $0.text.lowercased() }
        if words.contains(where: { w in ["create", "alter", "drop", "comment", "do", "call"].contains { w.hasPrefix($0) } }) { try await learn(); Task { await learnColumns() } }
        guard main?.transaction != .failed, page.look != nil else { return }
        if let t = page.table.flatMap({ catalog?[$0.tableName] }) { page.table = t; page.facts = try await facts(of: t); try await load(page, atLeast: page.rows.count); keepCursor(page); findReferences() }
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

    /// "UPDATE 3" in words.
    private static func words(_ command: String) -> String? {
        let w = command.split(separator: " "), n = w.last.flatMap { Int($0) } ?? 0, rows = n == 1 ? "1 row" : "\(longCount(n)) rows"
        switch w.first { case "UPDATE"?, "MERGE"?: return rows + " changed"; case "INSERT"?: return rows + " added"; case "DELETE"?: return rows + " deleted"; case "BEGIN"?, "START"?: return "Transaction open"; case "COMMIT"?: return "Committed"; case "ROLLBACK"?: return "Rolled back"; case "SELECT"?, "SHOW"?, "EXPLAIN"?, nil: return nil; default: return command.prefix(1) + command.dropFirst().lowercased() + " done" }
    }

    func endTransaction(keep: Bool) { perform(SQLText(keep ? "commit" : "rollback").statements, isAgain: true) }

    // MARK: What was typed before

    private func keepDraft() { let text = sql.trimmingCharacters(in: .whitespacesAndNewlines); if isDraft, !text.isEmpty, asked?.sql != text { remember(text) } }
    private func remember(_ text: String) {
        guard text.range(of: #"(?i)password\w*"?\s*(=|to)?\s*'|postgres(ql)?://"#, options: .regularExpression) == nil else { return }
        model.databases.remember(entry) { m in m.history.removeAll { $0.text == text }; m.history.insert(.init(text: text, at: Date()), at: 0); m.history = Array(m.history.prefix(400)) }
    }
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
