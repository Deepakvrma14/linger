import Foundation
import LingerCore
import os

/// The server's own library, the one psql uses as well. So passwords, certificates and everything else work exactly as they do there.
final class PostgresLibrary: @unchecked Sendable {
    typealias Link = OpaquePointer
    typealias Reply = OpaquePointer
    typealias Words = UnsafePointer<CChar>
    typealias Nothing = UnsafeRawPointer

    let connect: @convention(c) (UnsafePointer<Words?>, UnsafePointer<Words?>, Int32) -> Link?
    let finish: @convention(c) (Link) -> Void
    let status, transactionStatus, socket, singleRows: @convention(c) (Link) -> Int32
    let errorMessage: @convention(c) (Link) -> Words?
    /// What the server says by itself whenever it changes.
    let parameter: @convention(c) (Link, Words) -> Words?
    /// Any number of statements, or exactly one.
    let send: @convention(c) (Link, Words) -> Int32
    let sendOne: @convention(c) (Link, Words, Int32, Nothing?, Nothing?, Nothing?, Nothing?, Int32) -> Int32
    let next: @convention(c) (Link) -> Reply?
    let clear: @convention(c) (Reply) -> Void
    let replyStatus, rowCount, columnCount: @convention(c) (Reply) -> Int32
    let command: @convention(c) (Reply) -> Words?
    let problem, columnName: @convention(c) (Reply, Int32) -> Words?
    let columnTable, columnType: @convention(c) (Reply, Int32) -> UInt32
    let columnNumber: @convention(c) (Reply, Int32) -> Int32
    let isNull, length: @convention(c) (Reply, Int32, Int32) -> Int32
    let value: @convention(c) (Reply, Int32, Int32) -> Words?
    let canceller: @convention(c) (Link) -> OpaquePointer?
    let cancel: @convention(c) (OpaquePointer, UnsafeMutablePointer<CChar>, Int32) -> Int32
    let freeCanceller: @convention(c) (OpaquePointer) -> Void
    let onNotice: @convention(c) (Link, @convention(c) (UnsafeMutableRawPointer?, Reply?) -> Void, UnsafeMutableRawPointer?) -> Nothing?
    let copyData: @convention(c) (Link, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>, Int32) -> Int32
    /// Tells the server that the file it waits for won't come, and why.
    let endCopy: @convention(c) (Link, Words?) -> Int32
    let free: @convention(c) (UnsafeMutableRawPointer?) -> Void
    /// Rows in small heaps. Since version 17; older ones hand them over one by one.
    let chunks: (@convention(c) (Link, Int32) -> Int32)?

    init?(_ path: String) {
        guard let file = dlopen(path, RTLD_NOW | RTLD_LOCAL), let stop = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "abort") else { return nil }
        var isWhole = true
        func f<T>(_ name: String) -> T { let p = dlsym(file, name); if p == nil { isWhole = false }; return unsafeBitCast(p ?? stop, to: T.self) }
        connect = f("PQconnectdbParams"); finish = f("PQfinish"); status = f("PQstatus"); transactionStatus = f("PQtransactionStatus"); socket = f("PQsocket"); singleRows = f("PQsetSingleRowMode"); errorMessage = f("PQerrorMessage"); parameter = f("PQparameterStatus")
        send = f("PQsendQuery"); sendOne = f("PQsendQueryParams"); next = f("PQgetResult"); clear = f("PQclear"); replyStatus = f("PQresultStatus"); rowCount = f("PQntuples"); columnCount = f("PQnfields"); command = f("PQcmdStatus"); problem = f("PQresultErrorField")
        columnName = f("PQfname"); columnTable = f("PQftable"); columnType = f("PQftype"); columnNumber = f("PQftablecol"); isNull = f("PQgetisnull"); length = f("PQgetlength"); value = f("PQgetvalue")
        canceller = f("PQgetCancel"); cancel = f("PQcancel"); freeCanceller = f("PQfreeCancel"); onNotice = f("PQsetNoticeReceiver"); copyData = f("PQgetCopyData"); endCopy = f("PQputCopyEnd"); free = f("PQfreemem")
        chunks = dlsym(file, "PQsetChunkedRowsMode").map { unsafeBitCast($0, to: (@convention(c) (Link, Int32) -> Int32).self) }
        guard isWhole else { return nil }
    }

    /// The library that belongs to this psql, or any other one that is installed.
    static func find(beside psql: String?) -> PostgresLibrary? {
        var folders: [String] = []
        if let psql { let top = URL(fileURLWithPath: psql).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().path; folders = [top + "/lib", top + "/lib/postgresql"] }
        folders += ["/opt/homebrew/opt/libpq/lib", "/usr/local/opt/libpq/lib", "/Applications/Postgres.app/Contents/Versions/latest/lib"]
        return folders.lazy.map { $0 + "/libpq.5.dylib" }.filter { FileManager.default.fileExists(atPath: $0) }.compactMap { PostgresLibrary($0) }.first
    }
}

/// One connection. What it is asked to do happens in order, and never on the app's own thread.
final class Postgres: @unchecked Sendable {
    struct Field: Equatable, Sendable { var name: String, type: UInt32, table: UInt32, number: Int }
    struct Answer: Sendable {
        var columns: [Field] = [], rows: [[String?]] = [], hasMore = false
        /// "UPDATE 3"
        var command = ""
        /// What the server said besides.
        var notes: [String] = []
        var seconds = 0.0
        /// What went along with it, at the last one of several changes.
        var along: [Along] = []
        /// How dates are written in it. Nil when it has changed that itself.
        var spelling: Spelling?
        /// The first row, with the names of its columns.
        var first: [String: String?] { Dictionary(zip(columns.map(\.name), rows.first ?? []), uniquingKeysWith: { $1 }) }
    }
    /// One of several changes that can't be made as things are. `found`: what stands there by now. Nil when the row isn't there any more.
    struct Clash: Equatable, Sendable { var index: Int, found: [String?]? }
    struct Problem: Error, Equatable {
        var text: String
        var detail: String? = nil, hint: String? = nil
        /// Which letter of the statement it is about, the first one being 1.
        var position: Int? = nil
        var code = ""
        var isLost = false
        /// Someone stopped it.
        var wasStopped = false
        /// The connection broke off at the very moment when it was being kept, so nobody knows whether it was.
        var isUnknown = false
        /// Which one of several changes it is about.
        var index: Int? = nil
        /// Those that are in the way, when that is the problem.
        var clashes: [Clash] = []
        /// What goes along, when that is.
        var along: [Along] = []
        /// What someone can decide now.
        var question: Browser.Question? = nil
        /// How many seconds it had, when that was up to us.
        var limit: Double? = nil
        /// The server can have a limit of its own. Someone there can also end it, and that is something else.
        var isTooSlow: Bool { limit != nil || code == "57014" && !wasStopped && text.contains("timeout") }
        /// Codes of our own, about changes that have to hit one certain row.
        static let gone = "row gone", changed = "row changed", several = "several rows", refused = "row refused", more = "more rows", taken = "row taken along"
        /// Stopped before it was even sent.
        static let stopped = Problem(text: "Stopped.", code: "not sent", wasStopped: true)
        var wasSent: Bool { code != Problem.stopped.code }
        /// The server takes a text only up to such a sign, and would do something else than what stands there.
        static let hasEnd = Problem(text: "There’s an invisible character in this that would cut it off there, so it wasn’t sent.", code: Problem.stopped.code)
        static let isBroken = Problem(text: "Something in the open transaction failed. Roll it back first.", code: "25P02")
    }
    enum Transaction: Sendable { case none, open, failed }

    /// What a connection is stopped with. Someone can still wait for that when the connection itself is long gone.
    private final class Canceller: @unchecked Sendable {
        private let library: PostgresLibrary, pointer: OpaquePointer
        init?(_ library: PostgresLibrary, _ link: OpaquePointer) { guard let p = library.canceller(link) else { return nil }; self.library = library; pointer = p }
        deinit { library.freeCanceller(pointer) }
        func cancel() { var message = [CChar](repeating: 0, count: 256); _ = library.cancel(pointer, &message, 256) }
    }
    private struct State { var link: OpaquePointer?, canceller: Canceller?, transaction = Transaction.none, running = 0, stopped = 0, isClosing = false
        /// Most things take several steps. These are about all of them together. `stoppedWork`: that one, and everything that had been asked for before it.
        var work = 0, stoppedWork = 0
        /// They happen inside a transaction that someone has opened.
        var isInside = false
        var spelling: Spelling?
        var isStopped: Bool { work != 0 && work <= stoppedWork }
    }
    private let library: PostgresLibrary
    private let queue = DispatchQueue(label: "linger.postgres", qos: .userInitiated)
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    /// Only used on the queue.
    private var notes: [String] = []
    /// What the server calls the letters that come and go.
    private var letters: String?
    private let cancelling = NSLock()

    init(_ library: PostgresLibrary) { self.library = library }
    deinit { if let l = state.withLockUnchecked({ $0.link }) { library.finish(l) } }

    var transaction: Transaction { state.withLockUnchecked { $0.transaction } }
    var isOpen: Bool { state.withLockUnchecked { $0.link != nil && !$0.isClosing } }
    var isBusy: Bool { state.withLockUnchecked { $0.work != 0 } }
    /// How it writes dates at the moment, and reads them.
    var spelling: Spelling? { state.withLockUnchecked { $0.spelling } }
    private func spelling(of link: OpaquePointer) -> Spelling { func get(_ name: String) -> String { library.parameter(link, name).map { String(cString: $0) } ?? "" }; return Spelling(dates: get("DateStyle"), intervals: get("IntervalStyle"), zone: get("TimeZone")) }

    private func work<T: Sendable>(_ body: @escaping @Sendable () -> Result<T, Problem>) async throws(Problem) -> T {
        // It has its number from the moment it is asked for. So it can be stopped before it begins.
        let number = Self.numbers.withLock { $0 += 1; return $0 }
        let r: Result<T, Problem> = await withCheckedContinuation { done in
            queue.async { [self] in
                state.withLockUnchecked { $0.work = number; $0.isInside = $0.transaction != .none }; let r = body(); keepLetters(); state.withLockUnchecked { $0.work = 0 }
                done.resume(returning: r)
            }
        }
        return try r.get()
    }

    /// What comes and goes is always in the same letters here. An old backup can have asked for others, and then every é would be something else.
    private func keepLetters() {
        guard let link = state.withLockUnchecked({ $0.isClosing ? nil : $0.link }), transaction != .failed, let now = library.parameter(link, "client_encoding").map({ String(cString: $0) }) else { return }
        if let letters, now != letters { _ = tell("set client_encoding to 'UTF8'", isLast: true) } else { letters = now }
    }

    // MARK: Opening and closing

    /// `parameters`: under the names the library knows, such as `host` and `sslmode`.
    func open(_ parameters: [String: String]) async throws(Problem) {
        try await work { [self] () -> Result<Void, Problem> in
            let all = ["application_name": "Linger", "connect_timeout": "10", "client_encoding": "UTF8", "keepalives_idle": "30", "keepalives_interval": "10", "keepalives_count": "3", "gssencmode": "disable"].merging(parameters) { $1 }.sorted { $0.key < $1.key }
            var names: [UnsafePointer<CChar>?] = all.map { UnsafePointer(strdup($0.key)) } + [nil], values: [UnsafePointer<CChar>?] = all.map { UnsafePointer(strdup($0.value)) } + [nil]
            defer { for p in names + values { Darwin.free(UnsafeMutablePointer(mutating: p)) }; names = []; values = [] }
            guard let link = library.connect(names, values, 0) else { return .failure(Problem(text: "There isn’t enough memory for a connection.", isLost: true)) }
            guard library.status(link) == 0 else {
                let text = Self.reason(library.errorMessage(link).map { String(cString: $0) } ?? ""); library.finish(link)
                return .failure(Problem(text: text, isLost: true))
            }
            _ = library.onNotice(link, { box, result in
                guard let box, let result else { return }
                let me = Unmanaged<Postgres>.fromOpaque(box).takeUnretainedValue()
                if let text = me.library.problem(result, 77).map({ String(cString: $0) }) { me.notes.append(text) }
            }, Unmanaged.passUnretained(self).toOpaque())
            let canceller = Canceller(library, link), spelling = spelling(of: link)
            let isWanted = state.withLockUnchecked { s in if s.isClosing { return false }; s.link = link; s.canceller = canceller; s.spelling = spelling; return true }
            guard isWanted else { library.finish(link); return .failure(Problem(text: "Closed.", isLost: true)) }
            return .success(())
        }
    }

    /// The library's report in one sentence: without the address, which is known, and without the same reason for each way it has tried.
    static func reason(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let line = lines.first(where: { $0.contains("FATAL:") }) ?? lines.first(where: { $0.contains("failed:") }) ?? lines.first else { return "The connection could not be opened." }
        if line.contains("unsupported startup parameter") { return "This is the address of a connection pool, and those can’t be read-only. Use the port of the database itself, usually 5432." }
        var said = Substring(line)
        if let r = said.range(of: "FATAL:") ?? said.range(of: "failed:") { said = said[r.upperBound...] }
        let more = said.hasPrefix(" ") && said.trimmingCharacters(in: .whitespaces).isEmpty ? lines.drop { $0 != line }.dropFirst().first.map { Substring($0) } ?? said : said
        return plain(String(more), limit: 240)
    }

    /// Ends it at once, whatever is going on.
    func close() {
        state.withLockUnchecked { s in s.isClosing = true; if s.running != 0 { cut(s.link) } }
        queue.async { [self] in drop() }
    }
    /// Only inside the lock: nobody can end the connection meanwhile, and its socket can't belong to something else by then.
    private func cut(_ link: OpaquePointer?) { if let link { let s = library.socket(link); if s >= 0 { shutdown(s, SHUT_RDWR) } } }
    private func drop() {
        if let link = state.withLockUnchecked({ s in let old = s.link; s.link = nil; s.canceller = nil; s.transaction = .none; return old }) { library.finish(link) }
    }

    /// Stops what is going on: the step that is running, and those that would come after it. Also what has been asked for and hasn't begun. Does nothing when nothing is.
    /// `isAsked`: someone wants that. Otherwise they have only gone elsewhere.
    func stop(isAsked: Bool = true) {
        let last = Self.numbers.withLock { $0 }, (number, isInside) = state.withLockUnchecked { s in s.stopped = s.running; s.stoppedWork = last; return (s.running, s.isInside) }
        guard number != 0 else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in cancel(number) }
        // The server doesn't answer any more, so nothing can be stopped politely. An open transaction would end with the connection, so it gets more time, and no click puts it at risk.
        guard isAsked || !isInside else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + (isInside ? 20 : 4)) { [self] in
            state.withLockUnchecked { s in if s.running == number { cut(s.link) } }
        }
    }
    private func cancel(_ number: Int) {
        cancelling.lock(); defer { cancelling.unlock() }
        state.withLockUnchecked { $0.running == number ? $0.canceller : nil }?.cancel()
    }

    // MARK: Asking

    /// Runs one statement, and nothing around it. It always goes to its end, also when only the first `limit` rows are kept: stopping it would undo what it does.
    func run(_ sql: String, limit: Int = .max) async throws(Problem) -> Answer { try await work { [self] in one(sql, limit) } }
    /// The server takes exactly one statement this way, so nothing can hide behind it.
    private func one(_ sql: String, _ limit: Int, mayStop: Bool = false) -> Result<Answer, Problem> { begin(sql) { $0.sendOne($1, $2, 0, nil, nil, nil, nil, 0) } rest: { read($0, limit: limit, mayStop: mayStop) } }
    /// Some of our own, in one step. `isLast`: it ends what was begun, so it happens also when someone has stopped the rest.
    private func tell(_ sql: String, isLast: Bool = false) -> Result<Answer, Problem> { begin(sql, isLast: isLast) { $0.send($1, $2) } rest: { read($0, limit: .max) } }
    /// Several of them, in one step. Says how far it came: the one after those that are done is the one with the problem.
    private func tell(_ all: [String]) -> (done: [Answer], problem: Problem?) {
        var done: [Answer] = [], problem: Problem?
        if case .failure(let p) = begin(all.joined(separator: "; "), send: { $0.send($1, $2) }, rest: { read($0, limit: .max) { done.append($0) } }) { problem = p; problem?.position = nil }
        return (done, problem)
    }
    /// How dates are written right now, as the server has it.
    private static let settings = "select pg_catalog.current_setting('DateStyle'), pg_catalog.current_setting('IntervalStyle'), pg_catalog.current_setting('TimeZone')"
    private static let keep = "release savepoint linger_run", undo = "rollback to savepoint linger_run; release savepoint linger_run"

    /// Someone's own statement that only reads. The server makes sure of that: with anything else, 25006 comes back and nothing has happened.
    /// `keeps`: what it sets for the connection stays.
    func read(_ sql: String, limit: Int = .max, keeps: Bool = false) async throws(Problem) -> Answer {
        try await work { [self] in
            guard transaction != .failed else { return .failure(.isBroken) }
            let isInside = transaction == .open, start = tell(isInside ? "savepoint linger_run; set transaction read only" : "begin read only")
            guard case .success = start else { return start }
            let r = one(sql, limit, mayStop: true)
            // It can have been stopped because there was enough, and then this part of the transaction is over.
            if isOpen { let isWhole = transaction == .open; _ = tell(isInside ? (isWhole ? Self.keep : Self.undo) : isWhole && keeps ? "commit" : "rollback", isLast: true) }
            return r
        }
    }

    /// Someone's own statement that does something. A mistake in it doesn't spoil a transaction that is open.
    /// `isAlone`: it is about the transaction itself, so nothing can be put around it.
    func change(_ sql: String, limit: Int = .max, isAlone: Bool = false) async throws(Problem) -> Answer {
        try await work { [self] in
            guard transaction == .open, !isAlone else { return one(sql, limit) }
            let start = tell("savepoint linger_run"); guard case .success = start else { return start }
            let r = one(sql, limit)
            guard isOpen, transaction != .none else { return r }
            if case .failure(let p) = tell(transaction == .open ? Self.keep : Self.undo, isLast: true), case .success = r { return .failure(p) }
            return r
        }
    }

    /// A change of our own that has to hit exactly one row. `check` gets what stands there now, and that has to be what is expected. With `hold`, it can't change any more from then on.
    /// `again`: at the end of a deletion, it tells what the row was like when it went. `look` only asks whether the row is there. `isNamedElse`: others name the row by a value that is changed.
    struct Edit: Equatable, Sendable { var sql: String, check: String? = nil, hold = "", expected: [String?] = [], again = "", look: String? = nil, table: UInt32 = 0, isDeletion = false, isNamedElse = false }
    /// Rows that nobody has chosen, and that are deleted or changed because others are: by a link between the tables, or by a trigger. `isEmptied`: all of them. `isAtMost`: some can have been changed more than once. Without a table, nobody knows, because the server doesn't count.
    struct Along: Equatable, Sendable { var table: String, gone = 0, changed = 0, isEmptied = false, isAtMost = false; static let unknown = Along(table: "") }

    /// Makes all of them, or none. `patience`: how long it waits for a row that someone else is changing.
    /// `spelling`: how dates are written in them. Someone can have set that differently since. `along`: what someone knows will go along. When it is more than that, nothing is done. `final`: asks for a row once more when everything is done, because a trigger can have gone on changing it.
    func edit(_ all: [Edit], as spelling: Spelling? = nil, along known: [Along] = [], patience: Double = 10, final: @escaping @Sendable (Int, Answer) -> String? = { _, _ in nil }) async throws(Problem) -> [Answer] {
        try await work { [self] in
            guard transaction != .failed else { return .failure(.isBroken) }
            guard !all.isEmpty else { return .success([]) }
            // Each of these only turns out on the way, and once.
            var way = Way(), first: Problem?
            while true {
                let before = way, r = edit(all, spelling, known, patience, final, &way)
                guard case .failure(let p) = r else { return r }
                // When it is the same in another way, it was known before which one it is about.
                guard way != before else { if p.index == nil, let first, (first.code, first.text, first.detail) == (p.code, p.text, p.detail) { return .failure(first) }; return r }
                first = p
            }
        }
    }
    /// `holds`: someone can be allowed to delete a row and not to change it, and then it can't be held either. Such a row is looked at once more when it goes. `isTogether`: rows that name each other can only go at the same moment.
    private struct Way: Equatable { var holds = true, isTogether = false }

    private func edit(_ all: [Edit], _ spelling: Spelling?, _ known: [Along], _ patience: Double, _ final: (Int, Answer) -> String?, _ way: inout Way) -> Result<[Answer], Problem> {
        let isInside = transaction == .open, holds = way.holds; var hasBegun = false
        let refused = Problem(text: "The database didn’t take this change.", hint: "A trigger or a rule there prevents it.", code: Problem.refused)
        func undo(_ p: Problem, _ i: Int? = nil) -> Result<[Answer], Problem> {
            var p = p; if isOpen, hasBegun { _ = tell(isInside ? Self.undo : "rollback", isLast: true) }
            if p.code == "55P03" { p = Problem(text: "Someone else is changing this row right now. Try again in a moment.", code: p.code) }
            p.index = i; return .failure(p)
        }
        func isAsExpected(_ row: [String?]?, _ e: Edit) -> Bool { guard let row, row.count == e.expected.count else { return false }; return zip(row, e.expected).allSatisfy { a, b in same(a, b) } }
        func several(_ n: Int) -> Problem { Problem(text: "This is about \(n) rows, not one.", code: Problem.several) }

        // All rows are looked at first, and held. What is done to one of them can take another one along, or change it, and that isn't someone else's work.
        // What dates look like is said every time: it can have been set differently at the server, and this only hears of that with the next answer. In someone's own transaction, it is set back afterwards to what it was just before.
        let isSetBack = isInside && spelling != nil, start = (isInside ? ["savepoint linger_run"] + (isSetBack ? [Self.settings] : []) : ["begin", "set local lock_timeout = \(Int(patience * 1000))"]) + [spelling?.sql].compactMap(\.self), looked = all.indices.filter { all[$0].check != nil }
        func isHeld(_ e: Edit) -> Bool { !e.hold.isEmpty && (!e.isDeletion || holds) }
        let checks = looked.map { i -> String in let e = all[i]; return e.check! + (isHeld(e) ? " " + e.hold : "") }, first = tell(start + checks + Self.counting + [Self.tally])
        hasBegun = !first.done.isEmpty || first.problem?.wasSent == true
        let before = isSetBack ? first.done.dropFirst().first?.rows.first.map { Spelling(dates: $0[0] ?? "", intervals: $0[1] ?? "", zone: $0[2] ?? "") } ?? self.spelling ?? Spelling() : nil
        if let p = first.problem {
            let n = first.done.count - start.count, i = looked.indices.contains(n) ? looked[n] : nil
            if let i, all[i].isDeletion, isHeld(all[i]), p.code == "42501" { way.holds = false }
            return undo(p, i)
        }
        var clashes: [Clash] = []
        for (n, i) in looked.enumerated() {
            let e = all[i], rows = first.done[start.count + n].rows
            guard rows.count < 2 else { return undo(several(rows.count), i) }
            if rows.count == 1 { if !isAsExpected(rows[0], e) { clashes.append(Clash(index: i, found: rows[0])) }; continue }
            // Not every row that is there can be changed.
            switch e.look.map({ tell($0) }) {
            case .success(let a)? where !a.rows.isEmpty: if e.isDeletion, isHeld(e) { way.holds = false }; return undo(refused, i)
            case .failure(let p)?: return undo(p, i)
            default: clashes.append(Clash(index: i, found: nil))
            }
        }
        if !clashes.isEmpty {
            let isChanged = clashes.contains { $0.found != nil }, i = clashes.count == 1 ? clashes[0].index : nil
            return undo(Problem(text: isChanged ? "Someone has changed this meanwhile." : "This row isn’t there any more.", code: isChanged ? Problem.changed : Problem.gone, clashes: clashes), i)
        }

        // One after another.
        func make(_ i: Int) -> Result<Answer, Problem> {
            let e = all[i], isCompared = e.isDeletion && !holds && !e.again.isEmpty
            return one(isCompared ? e.sql + e.again : e.sql, .max).flatMap { a in
                let words = a.command.split(separator: " "), n = words.last.flatMap { Int($0) } ?? 0
                guard n < 2 else { return .failure(several(n)) }
                if n == 1 { return isCompared && !isAsExpected(a.rows.first, e) ? .failure(Problem(text: "Someone has changed this meanwhile.", code: Problem.changed, clashes: [Clash(index: i, found: a.rows.first)])) : .success(a) }
                guard words.first != "INSERT" else { return .failure(refused) }
                switch e.look.map({ tell($0) }) {
                case .success(let there)? where !there.rows.isEmpty: return .failure(refused)
                case .failure(let p)?: return .failure(p)
                // It was there at the beginning, so it has gone along with another one of these.
                default: return e.check == nil ? .failure(Problem(text: "This row isn’t there any more.", code: Problem.gone, clashes: [Clash(index: i, found: nil)])) : e.isDeletion ? .success(Answer())
                    : .failure(Problem(text: all[..<i].contains(where: \.isDeletion) ? "This row is deleted along with another one, so it can’t be changed." : "Another one of these changes gives this row another key, so they can’t be saved together.", code: Problem.taken))
                }
            }
        }
        let going = all.indices.filter { all[$0].isDeletion }; var done = [Answer](repeating: Answer(), count: all.count)
        for i in all.indices {
            if way.isTogether, all[i].isDeletion {
                guard i == going.last else { continue }
                let parts = going.enumerated().map { n, k in "gone_\(n) as (\(all[k].sql) returning 1)" }, counts = going.indices.map { "(select count(*) from gone_\($0))" }
                switch one("with \(parts.joined(separator: ", ")) select \(counts.joined(separator: ", "))", .max) {
                case .success(let a): if let n = a.rows.first?.firstIndex(where: { $0 != "1" }) { return undo(refused, going[n]) }
                case .failure(var p): p.position = nil; return undo(p)
                }
                continue
            }
            switch make(i) {
            case .success(let a): done[i] = a
            case .failure(let p):
                if p.code == "23503", all[i].isDeletion, going.count > 1, holds { way.isTogether = true }
                return undo(p, i)
            }
        }

        // Some triggers and rules only have their turn at the end. In someone's own transaction, that is up to them.
        var finals: [(at: Int, sql: String)] = []; for i in all.indices where !all[i].isDeletion { if let s = final(i, done[i]) { finals.append((i, s)) } }
        let end = isInside ? [] : ["set constraints all immediate"], last = tell(end + finals.map(\.sql) + [Self.tally])
        if let p = last.problem { return undo(p) }
        for (f, a) in zip(finals, last.done.dropFirst(end.count)) where a.rows.count == 1 && a.columns.count == done[f.at].columns.count { done[f.at].rows = a.rows }
        let counts = first.done.dropLast().last?.rows.first ?? [], newest = counts.last.flatMap { $0 }.flatMap { UInt32($0) } ?? .max, isCounted = counts.first.flatMap { $0 } == "on"
        let along = Self.along(first.done.last, last.done.last, all, newest: newest, isCounted: isCounted)
        done[all.count - 1].along = along
        if !along.allSatisfy({ a in known.contains { $0.table == a.table && $0.gone >= a.gone && $0.changed >= a.changed && (!a.isEmptied || $0.isEmptied) } }) { return undo(Problem(text: "Other rows go along with this.", code: Problem.more, along: along)) }
        // From here on there is no way back, so this is the last moment to stop.
        if state.withLockUnchecked({ $0.isStopped }) { _ = tell(isInside ? Self.undo : "rollback", isLast: true); return .failure(.stopped) }
        // Some rules are only checked here, and then nothing is kept. Someone's own transaction goes on as they have set it.
        if case .failure(var p) = tell(isInside ? (before.map { $0.sql + "; " } ?? "") + Self.keep : "commit", isLast: true) { p.isUnknown = p.isLost && !isInside; return .failure(p) }
        return .success(done)
    }

    /// Whether the server counts at all. Whoever may switch that on does so for as long as this takes. And the newest of all tables, so that those can be told that a trigger makes.
    private static let counting = ["select case when current_setting('track_counts') = 'off' and exists(select from pg_roles where rolname = current_user and rolsuper) then set_config('track_counts', 'on', true) else current_setting('track_counts') end, (select max(oid)::bigint from pg_class)"]
    /// How many rows of each table have been deleted and changed in this transaction so far, whatever did it. With it: the table it is a part of, all those in between, how many links in it are emptied with the row they lead to, and how many follow it. Emptying a table as a whole isn't counted, but then it is empty, or it has another file than before, because that is how the server does it.
    private static let tally = """
    with recursive locked(id) as (select relation from pg_locks where locktype = 'relation' and pid = pg_backend_pid() and mode = 'AccessExclusiveLock' and granted),
    touched(id, gone, changed, is_empty, file, is_new) as (
      select c.oid, pg_stat_get_xact_tuples_deleted(c.oid), pg_stat_get_xact_tuples_updated(c.oid), c.oid in (select id from locked) and pg_relation_size(c.oid) = 0, pg_relation_filenode(c.oid), c.oid in (select id from locked) and age(c.xmin) <= 0 from pg_class c
      where c.relkind = 'r' and c.oid >= 16384 and c.relpersistence <> 't' and (pg_stat_get_xact_tuples_deleted(c.oid) + pg_stat_get_xact_tuples_updated(c.oid) > 0 or c.oid in (select id from locked))),
    up(id, top, step) as (select id, id, 0 from touched union all select u.id, i.inhparent, u.step + 1 from up u join pg_inherits i on i.inhrelid = u.top)
    select t.id::bigint, (array_agg(u.top::regclass::text order by u.step desc))[1], array_to_string(array_agg(u.top::bigint), ' '), t.gone, t.changed,
      (select count(*) from pg_constraint k where k.conrelid = t.id and k.contype = 'f' and k.confdeltype in ('n', 'd')), (select count(*) from pg_constraint k where k.conrelid = t.id and k.contype = 'f' and k.confupdtype in ('c', 'n', 'd')), t.is_empty, t.file::bigint, t.is_new
    from touched t join up u on u.id = t.id group by t.id, t.gone, t.changed, t.is_empty, t.file, t.is_new
    """
    private struct Tally { var id: UInt32, name: String, line: Set<UInt32>, gone: Int, changed: Int, empties: Int, follows: Int, isEmpty: Bool, file: String?, isNew: Bool }
    private static func tallies(_ a: Answer?) -> [Tally] {
        (a?.rows ?? []).map { r in Tally(id: UInt32(r[0] ?? "") ?? 0, name: r[1] ?? "", line: Set((r[2] ?? "").split(separator: " ").compactMap { UInt32($0) }), gone: Int(r[3] ?? "") ?? 0, changed: Int(r[4] ?? "") ?? 0, empties: Int(r[5] ?? "") ?? 0, follows: Int(r[6] ?? "") ?? 0, isEmpty: r[7] == "t", file: r[8], isNew: r[9] == "t") }
    }
    /// What has happened in between, without what was asked for. The most comes first.
    private static func along(_ before: Answer?, _ now: Answer?, _ asked: [Edit], newest: UInt32, isCounted: Bool) -> [Along] {
        struct Sum { var gone = 0, changed = 0, links = 0, isEmptied = false, deletions = 0, changes = 0 }
        let old = Dictionary(tallies(before).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), new = tallies(now), isNamedElse = asked.contains(where: \.isNamedElse), goes = new.contains { $0.gone > old[$0.id]?.gone ?? 0 }
        var all: [String: Sum] = [:]
        for n in new {
            let o = old[n.id]; var s = all[n.name] ?? Sum(); s.gone += n.gone - (o?.gone ?? 0); s.changed += n.changed - (o?.changed ?? 0)
            // Triggers change this and that, such as the time of the last change. It is worth asking about where a link is lost, or follows.
            s.links = max(s.links, (goes ? n.empties : 0) + (isNamedElse ? n.follows : 0)); s.isEmptied = s.isEmptied || n.id <= newest && (n.isEmpty && o?.isEmpty != true || o.map { $0.file != n.file } ?? n.isNew); all[n.name] = s
        }
        for e in asked where e.isDeletion || e.check != nil { if let name = new.first(where: { $0.line.contains(e.table) })?.name { if e.isDeletion { all[name]!.deletions += 1 } else { all[name]!.changes += 1 } } }
        var sums: [Along] = []
        for (name, s) in all {
            // A row that moves to another part of its table is counted as deleted there.
            let moved = max(0, s.changes - s.changed), gone = max(0, s.gone - s.deletions - moved), changed = s.links > 0 ? max(0, s.changed - s.changes + moved) : 0
            if gone > 0 || changed > 0 || s.isEmptied { sums.append(Along(table: name, gone: gone, changed: changed, isEmptied: s.isEmptied, isAtMost: changed > 1 && s.links > 1)) }
        }
        func weight(_ a: Along) -> (Int, Int, Int) { (a.isEmptied ? 1 : 0, a.gone, a.changed) }
        sums.sort { a, b in let x = weight(a), y = weight(b); return x == y ? a.table < b.table : x > y }
        if !isCounted, asked.contains(where: { $0.isDeletion || $0.isNamedElse }) { sums.append(.unknown) }
        return sums
    }

    /// Runs something that only looks. The server itself makes sure of that, and of the time it may take. All of it goes there and back in one step.
    func look(_ sql: String, seconds: Double) async throws(Problem) -> Answer {
        try await work { [self] in
            guard transaction != .failed else { return .failure(.isBroken) }
            // Someone's own open transaction: look at things as they are in there, without leaving a trace in it.
            let begun = Date(), isInside = transaction == .open, start = isInside ? "savepoint linger_look; set local statement_timeout = \(Int(seconds * 1000)); " : "begin read only; set local statement_timeout = \(Int(seconds * 1000)); "
            let r = tell(start + sql + (isInside ? "\n; rollback to linger_look; release linger_look" : "\n; commit"))
            guard case .failure(var problem) = r else { return r }
            if let p = problem.position { problem.position = p - start.count }
            // Someone at the server can end it, too.
            if problem.code == "57014", !problem.wasStopped, Date().timeIntervalSince(begun) >= seconds { problem.limit = seconds }
            if !problem.isLost, problem.wasSent { _ = tell(isInside ? "rollback to linger_look; release linger_look" : "rollback", isLast: true) }
            return .failure(problem)
        }
    }

    private static let numbers = OSAllocatedUnfairLock(initialState: 0)

    private func begin(_ sql: String, isLast: Bool = false, send: (PostgresLibrary, OpaquePointer, String) -> Int32, rest: (OpaquePointer) -> Result<Answer, Problem>) -> Result<Answer, Problem> {
        guard !sql.utf8.contains(0) else { return .failure(.hasEnd) }
        let number = Self.numbers.withLock { $0 += 1; return $0 }
        if !isLast, state.withLockUnchecked({ $0.isStopped }) { return .failure(.stopped) }
        let (found, before) = state.withLockUnchecked { s -> (OpaquePointer?, Spelling?) in if s.isClosing { return (nil, nil) }; if s.link != nil { s.running = number }; return (s.link, s.spelling) }
        guard let link = found else { return .failure(Problem(text: "There is no connection.", isLost: true)) }
        notes = []; let start = Date()
        var r: Result<Answer, Problem> = send(library, link, sql) == 1 ? rest(link) : .failure(Problem(text: Self.reason(library.errorMessage(link).map { String(cString: $0) } ?? "")))
        let isBad = library.status(link) != 0, now: Transaction = switch library.transactionStatus(link) { case 2: .open; case 3: .failed; default: .none }
        let after = isBad ? before : spelling(of: link)
        let wasStopped = state.withLockUnchecked { s in let was = s.stopped == number; s.running = 0; s.transaction = isBad ? .none : now; s.spelling = after; return was }
        // A cancel that is still on its way would hit the next statement. It can take very long without a network, and then it's better to go on with another connection.
        var isLate = false
        if !isBad { if cancelling.lock(before: Date(timeIntervalSinceNow: 3)) { cancelling.unlock() } else if now == .none { isLate = true } else { cancelling.lock(); cancelling.unlock() } }
        switch r {
        case .success(var a): a.seconds = Date().timeIntervalSince(start); a.notes = notes; a.spelling = before == after ? after : nil; r = .success(a)
        case .failure(var p): p.wasStopped = wasStopped && (p.code == "57014" || isBad); p.isLost = isBad; r = .failure(p)
        }
        if isBad || isLate { drop() }
        return r
    }

    /// Takes in everything that comes back, and keeps as much as the limit allows. With several results, the last one with columns counts.
    private func read(_ link: OpaquePointer, limit: Int, mayStop: Bool = false, each: (Answer) -> Void = { _ in }) -> Result<Answer, Problem> {
        let l = library
        if limit < .max { if let chunks = l.chunks { _ = chunks(link, 200) } else { _ = l.singleRows(link) } }
        var a = Answer(), problem: Problem?, isEnough = false, isNew = true
        while let r = l.next(link) {
            defer { l.clear(r) }
            switch l.replyStatus(r) {
            case 2, 9, 12:   // Rows: all of them, one, or some.
                let columns = l.columnCount(r), isPart = l.replyStatus(r) != 2
                if isNew { a.command = ""; a.columns = (0..<columns).map { c in Field(name: l.columnName(r, c).map { String(cString: $0) } ?? "", type: l.columnType(r, c), table: l.columnTable(r, c), number: Int(l.columnNumber(r, c))) }; a.rows = []; isNew = false }
                for i in 0..<l.rowCount(r) where !isEnough {
                    if a.rows.count == limit { a.hasMore = true; isEnough = true; if mayStop { cancel(state.withLockUnchecked { $0.running }) }; break }
                    a.rows.append((0..<columns).map { c in l.isNull(r, i, c) == 1 ? nil : l.value(r, i, c).map { v in String(decoding: UnsafeRawBufferPointer(start: v, count: Int(l.length(r, i, c))), as: UTF8.self) } })
                }
                // What has been done is said with the last rows, and those can come before the end.
                if let said = l.command(r), said.pointee != 0 { a.command = String(cString: said) }
                if !isPart { isNew = true; each(a) }
            case 1: let said = l.command(r).map { String(cString: $0) } ?? ""; if a.columns.isEmpty { a.command = said }; isNew = true; each(Answer(command: said))
            case 3:   // It sends a file. Nobody asked for one here, so it is let through unread.
                var line: UnsafeMutablePointer<CChar>?; while l.copyData(link, &line, 0) > 0 { l.free(line) }
            case 4: _ = l.endCopy(link, "Linger has no file for it"); problem = problem ?? Problem(text: "This waits for a file, which only psql can give it. Use the terminal for it.")
            case 0: break
            default:
                func field(_ c: Character) -> String? { l.problem(r, Int32(c.asciiValue!)).map { String(cString: $0) } }
                let p = Problem(text: field("M") ?? Self.reason(l.errorMessage(link).map { String(cString: $0) } ?? ""), detail: field("D"), hint: field("H"), position: field("P").flatMap { Int($0) }, code: field("C") ?? "")
                if isEnough, p.code == "57014" { continue }   // That was us.
                problem = problem ?? p
            }
        }
        return problem.map { .failure($0) } ?? .success(a)
    }

    /// Writes all rows to a file, as they come. Says how many there were. What was there before stays until everything is written.
    func save(_ sql: String, to file: URL) async throws(Problem) -> Int {
        let new = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).\(getpid()).new")
        guard FileManager.default.createFile(atPath: new.path, contents: nil), let out = try? FileHandle(forWritingTo: new) else { throw Problem(text: "\(file.lastPathComponent) can’t be written there.") }
        do throws(Problem) {
            let n = try await copy(sql) { try out.write(contentsOf: $0) }
            do { try out.close() } catch { throw Problem(text: "\(file.lastPathComponent) can’t be written. \(error.localizedDescription)") }
            guard rename(new.path, file.path) == 0 else { throw Problem(text: "\(file.lastPathComponent) can’t be written there.") }
            return n
        } catch { try? out.close(); try? FileManager.default.removeItem(at: new); throw error }
    }

    /// All rows as lines with commas. At the first one that can't be put away, it stops.
    func copy(_ sql: String, _ put: @escaping @Sendable (Data) throws -> Void) async throws(Problem) -> Int {
        try await work { [self] in
            guard transaction != .failed else { return .failure(.isBroken) }
            let isInside = transaction == .open, start = (isInside ? "savepoint linger_look" : "begin read only") + "; copy (", l = library
            let r = begin(start + sql + "\n) to stdout (format csv, header)") { $0.send($1, $2) } rest: { link in
                var count = 0, problem: Problem?
                while let r = l.next(link) {
                    defer { l.clear(r) }
                    switch l.replyStatus(r) {
                    case 3:
                        var data = Data(), line: UnsafeMutablePointer<CChar>?
                        func write() {
                            guard problem == nil, !data.isEmpty else { return }
                            do { try put(data) } catch { problem = Problem(text: "The file can’t be written. \(error.localizedDescription)"); cancel(state.withLockUnchecked { $0.running }) }
                            data.removeAll(keepingCapacity: true)
                        }
                        // Everything has to be taken in, also when nobody wants it any more. Otherwise the connection can't go on.
                        while case let n = l.copyData(link, &line, 0), n > 0 {
                            if problem == nil { data.append(UnsafeRawPointer(line!).assumingMemoryBound(to: UInt8.self), count: Int(n)); count += 1 }
                            l.free(line); if data.count > 1_000_000 { write() }
                        }
                        write()
                    case 0, 1, 2: break
                    default:
                        func field(_ c: Character) -> String? { l.problem(r, Int32(c.asciiValue!)).map { String(cString: $0) } }
                        problem = problem ?? Problem(text: field("M") ?? "It didn’t work.", detail: field("D"), hint: field("H"), position: field("P").flatMap { Int($0) }.map { $0 - start.count }, code: field("C") ?? "")
                    }
                }
                var a = Answer(); a.command = "\(max(0, count - 1))"
                return problem.map { .failure($0) } ?? .success(a)
            }
            if case .failure(let p) = r, !p.wasSent { return .failure(p) }
            if isOpen { _ = tell(isInside ? "rollback to linger_look; release linger_look" : "rollback", isLast: true) }
            return r.map { Int($0.command) ?? 0 }
        }
    }
}
