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
        connect = f("PQconnectdbParams"); finish = f("PQfinish"); status = f("PQstatus"); transactionStatus = f("PQtransactionStatus"); socket = f("PQsocket"); singleRows = f("PQsetSingleRowMode"); errorMessage = f("PQerrorMessage")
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
        /// What went along with the deletions up to here.
        var along: [Along] = []
    }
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
        /// What stands there by now, when that is the problem.
        var found: [String?]? = nil
        /// What goes along, when that is.
        var along: [Along] = []
        /// How many seconds it had, when that was up to us.
        var limit: Double? = nil
        /// The server can have a limit of its own. Someone there can also end it, and that is something else.
        var isTooSlow: Bool { limit != nil || code == "57014" && !wasStopped && text.contains("timeout") }
        /// Codes of our own, about changes that have to hit one certain row.
        static let gone = "row gone", changed = "row changed", several = "several rows", refused = "row refused", more = "more rows"
        /// Stopped before it was even sent.
        static let stopped = Problem(text: "Stopped.", code: "not sent", wasStopped: true)
        var wasSent: Bool { code != Problem.stopped.code }
        static let isBroken = Problem(text: "Something in the open transaction failed. Roll it back first.", code: "25P02")
    }
    enum Transaction: Sendable { case none, open, failed }

    private struct State { var link: OpaquePointer?, canceller: OpaquePointer?, transaction = Transaction.none, running = 0, stopped = 0, isClosing = false
        /// Most things take several steps. These are about all of them together. `stoppedWork`: that one, and everything that had been asked for before it.
        var work = 0, stoppedWork = 0
        /// They happen inside a transaction that someone has opened.
        var isInside = false
        var isStopped: Bool { work != 0 && work <= stoppedWork }
    }
    private let library: PostgresLibrary
    private let queue = DispatchQueue(label: "linger.postgres", qos: .userInitiated)
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    /// Only used on the queue.
    private var notes: [String] = []
    private let cancelling = NSLock()

    init(_ library: PostgresLibrary) { self.library = library }
    deinit { if let c = state.withLockUnchecked({ $0.canceller }) { library.freeCanceller(c) }; if let l = state.withLockUnchecked({ $0.link }) { library.finish(l) } }

    var transaction: Transaction { state.withLockUnchecked { $0.transaction } }
    var isOpen: Bool { state.withLockUnchecked { $0.link != nil && !$0.isClosing } }
    var isBusy: Bool { state.withLockUnchecked { $0.work != 0 } }

    private func work<T: Sendable>(_ body: @escaping @Sendable () -> Result<T, Problem>) async throws(Problem) -> T {
        // It has its number from the moment it is asked for. So it can be stopped before it begins.
        let number = Self.numbers.withLock { $0 += 1; return $0 }
        let r: Result<T, Problem> = await withCheckedContinuation { done in
            queue.async { [self] in
                state.withLockUnchecked { $0.work = number; $0.isInside = $0.transaction != .none }; let r = body(); state.withLockUnchecked { $0.work = 0 }
                done.resume(returning: r)
            }
        }
        return try r.get()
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
            let canceller = library.canceller(link)
            let isWanted = state.withLockUnchecked { s in if s.isClosing { return false }; s.link = link; s.canceller = canceller; return true }
            guard isWanted else { if let canceller { library.freeCanceller(canceller) }; library.finish(link); return .failure(Problem(text: "Closed.", isLost: true)) }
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
        cancelling.lock(); defer { cancelling.unlock() }
        let (link, canceller) = state.withLockUnchecked { s in let old = (s.link, s.canceller); s.link = nil; s.canceller = nil; s.transaction = .none; return old }
        if let canceller { library.freeCanceller(canceller) }
        if let link { library.finish(link) }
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
        guard let canceller = state.withLockUnchecked({ $0.running == number ? $0.canceller : nil }) else { return }
        var message = [CChar](repeating: 0, count: 256); _ = library.cancel(canceller, &message, 256)
    }

    // MARK: Asking

    /// Runs one statement, and nothing around it. It always goes to its end, also when only the first `limit` rows are kept: stopping it would undo what it does.
    func run(_ sql: String, limit: Int = .max) async throws(Problem) -> Answer { try await work { [self] in one(sql, limit) } }
    /// The server takes exactly one statement this way, so nothing can hide behind it.
    private func one(_ sql: String, _ limit: Int, mayStop: Bool = false) -> Result<Answer, Problem> { begin(false) { $0.sendOne($1, sql, 0, nil, nil, nil, nil, 0) } rest: { read($0, limit: limit, mayStop: mayStop) } }
    /// Some of our own, in one step. `isLast`: it ends what was begun, so it happens also when someone has stopped the rest.
    private func tell(_ sql: String, isLast: Bool = false) -> Result<Answer, Problem> { begin(isLast) { $0.send($1, sql) } rest: { read($0, limit: .max) } }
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
    /// `again`: at the end of a deletion, it tells what the row was like when it went. `look` only asks whether the row is there.
    struct Edit: Equatable, Sendable { var sql: String, check: String? = nil, hold = "", expected: [String?] = [], again = "", look: String? = nil, table: UInt32 = 0, isDeletion = false }
    /// Rows that nobody has chosen, and that are deleted or changed because others are: by a link between the tables, or by a trigger.
    struct Along: Equatable, Sendable { var table: String, gone = 0, changed = 0 }
    /// Makes all of them, or none. `patience`: how long it waits for a row that someone else is changing.
    /// `along`: what someone knows will go along with their deletions. When it is more than that, nothing is done. Nil when it doesn't matter.
    func edit(_ all: [Edit], along known: [Along]? = [], patience: Double = 10) async throws(Problem) -> [Answer] {
        try await work { [self] in
            guard transaction != .failed else { return .failure(.isBroken) }
            var mayHold = true
            let r = edit(all, known, patience, &mayHold)
            return mayHold ? r : edit(all, known, patience, &mayHold)
        }
    }
    /// `mayHold`: someone can be allowed to delete a row and not to change it, and then it can't be held either. That only turns out on the way. Such a row is looked at once more when it goes.
    private func edit(_ all: [Edit], _ known: [Along]?, _ patience: Double, _ mayHold: inout Bool) -> Result<[Answer], Problem> {
        let isInside = transaction == .open, isWatched = known != nil && all.contains(where: \.isDeletion), holds = mayHold; var done: [Answer] = [], hasBegun = false, before: [String: Tally] = [:], start = isInside ? "savepoint linger_run" : "begin; set local lock_timeout = \(Int(patience * 1000))"
        let refused = Problem(text: "The database didn’t take this change.", hint: "A trigger or a rule there prevents it.", code: Problem.refused)
        func wrong(_ n: Int, _ e: Edit) -> Problem {
            guard n == 0 else { return Problem(text: "This is about \(n) rows, not one.", code: Problem.several) }
            // Not every row that is there can be changed.
            switch e.look.map({ tell($0) }) { case .success(let a)? where !a.rows.isEmpty: return refused; case .failure(let p)?: return p; default: return Problem(text: "This row isn’t there any more.", code: Problem.gone) }
        }
        func undo(_ p: Problem, _ i: Int?) -> Result<[Answer], Problem> {
            var p = p; if isOpen, hasBegun { _ = tell(isInside ? Self.undo : "rollback", isLast: true) }
            if p.code == "55P03" { p = Problem(text: "Someone else is changing this row right now. Try again in a moment.", code: p.code) }
            p.index = i; return .failure(p)
        }
        func compare(_ a: Answer, _ e: Edit) -> Problem? { a.rows.first == e.expected ? nil : Problem(text: "Someone has changed this meanwhile.", code: Problem.changed, found: a.rows.first) }
        /// Nil when all is well.
        func check(_ e: Edit) -> Problem? {
            let isHeld = !e.isDeletion || holds, first = [start, e.check.map { isHeld ? $0 + " " + e.hold : $0 } ?? ""].filter { !$0.isEmpty }.joined(separator: "; "); start = ""
            guard !first.isEmpty else { return nil }
            switch tell(first) {
            case .failure(var p): p.position = nil; hasBegun = hasBegun || p.wasSent; if e.isDeletion, holds, !e.hold.isEmpty, p.code == "42501" { mayHold = false }; return p
            case .success(let a):
                hasBegun = true; guard e.check != nil else { return nil }
                guard a.rows.count == 1 else { let p = wrong(a.rows.count, e); if e.isDeletion, holds, !e.hold.isEmpty, p.code == Problem.refused { mayHold = false }; return p }
                return compare(a, e)
            }
        }
        func make(_ e: Edit) -> Result<Answer, Problem> {
            let isCompared = e.isDeletion && !holds && !e.again.isEmpty
            return one(isCompared ? e.sql + e.again : e.sql, .max).flatMap { a in
                let words = a.command.split(separator: " "), n = words.last.flatMap { Int($0) } ?? 0
                guard n == 1 else { return .failure(n == 0 && words.first == "INSERT" ? refused : wrong(n, e)) }
                return isCompared ? compare(a, e).map { .failure($0) } ?? .success(a) : .success(a)
            }
        }
        // All rows that are to go have to be there at the beginning. One of them can take another one along.
        for (i, e) in all.enumerated() where e.isDeletion { if let p = check(e) { return undo(p, i) } }
        if isWatched { switch tally() { case .success(let t): before = t; case .failure(let p): return undo(p, nil) } }
        for (i, e) in all.enumerated() {
            if !e.isDeletion, let p = check(e) { return undo(p, i) }
            switch make(e) {
            case .success(let a): done.append(a)
            case .failure(let p) where p.code == Problem.gone && e.isDeletion && all[..<i].contains(where: \.isDeletion): done.append(Answer())
            case .failure(let p): return undo(p, i)
            }
        }
        guard !all.isEmpty else { return .success([]) }
        if isWatched, let known {
            switch tally() {
            case .failure(let p): return undo(p, nil)
            case .success(let now):
                let along = Self.along(before, now, all); done[done.count - 1].along = along
                if !along.allSatisfy({ a in known.contains { $0.table == a.table && $0.gone >= a.gone && $0.changed >= a.changed } }) {
                    let mine = all.indices.filter { all[$0].isDeletion }; return undo(Problem(text: "Other rows go along with this.", code: Problem.more, along: along), mine.count == 1 ? mine[0] : nil)
                }
            }
        }
        // From here on there is no way back, so this is the last moment to stop.
        if state.withLockUnchecked({ $0.isStopped }) { _ = tell(isInside ? Self.undo : "rollback", isLast: true); return .failure(.stopped) }
        // Some rules are only checked here, and then nothing is kept.
        if case .failure(var p) = tell(isInside ? Self.keep : "commit", isLast: true) { p.isUnknown = p.isLost && !isInside; return .failure(p) }
        return .success(done)
    }

    /// `line`: the table and those it is a part of.
    private struct Tally { var name: String, line: Set<UInt32>, gone: Int, changed: Int }
    /// How many rows of each table have been deleted on this connection so far, whatever did it, and how many were changed where a link is emptied when its row goes.
    private func tally() -> Result<[String: Tally], Problem> {
        tell("""
        with recursive up(id, top, step) as (
          select c.oid, c.oid, 0 from pg_class c where c.relkind = 'r' and c.oid >= 16384 and c.relpersistence <> 't' and pg_stat_get_xact_tuples_deleted(c.oid) + pg_stat_get_xact_tuples_updated(c.oid) > 0
          union all select u.id, i.inhparent, u.step + 1 from up u join pg_inherits i on i.inhrelid = u.top)
        select id::bigint, (array_agg(top::regclass::text order by step desc))[1], array_to_string(array_agg(top::bigint), ' '), pg_stat_get_xact_tuples_deleted(id),
          case when exists(select from pg_constraint k where k.conrelid = id and k.contype = 'f' and k.confdeltype in ('n', 'd')) then pg_stat_get_xact_tuples_updated(id) else 0 end
        from up group by id
        """).map { a in Dictionary(a.rows.map { r in (r[0] ?? "", Tally(name: r[1] ?? "", line: Set((r[2] ?? "").split(separator: " ").compactMap { UInt32($0) }), gone: Int(r[3] ?? "") ?? 0, changed: Int(r[4] ?? "") ?? 0)) }, uniquingKeysWith: { $1 }) }
    }
    /// What has happened in between, without what was asked for. The most comes first.
    private static func along(_ before: [String: Tally], _ now: [String: Tally], _ asked: [Edit]) -> [Along] {
        var all: [String: Along] = [:]
        for (id, n) in now { all[n.name, default: Along(table: n.name)].gone += n.gone - (before[id]?.gone ?? 0); all[n.name]!.changed += n.changed - (before[id]?.changed ?? 0) }
        for e in asked { if let name = now.values.first(where: { $0.line.contains(e.table) })?.name { if e.isDeletion { all[name]!.gone -= 1 } else if e.check != nil { all[name]!.changed -= 1 } } }
        return all.values.map { Along(table: $0.table, gone: max(0, $0.gone), changed: max(0, $0.changed)) }.filter { $0.gone + $0.changed > 0 }.sorted { ($0.gone, $0.changed, $1.table) > ($1.gone, $1.changed, $0.table) }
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

    private func begin(_ isLast: Bool, _ send: (PostgresLibrary, OpaquePointer) -> Int32, rest: (OpaquePointer) -> Result<Answer, Problem>) -> Result<Answer, Problem> {
        let number = Self.numbers.withLock { $0 += 1; return $0 }
        if !isLast, state.withLockUnchecked({ $0.isStopped }) { return .failure(.stopped) }
        guard let link = state.withLockUnchecked({ s -> OpaquePointer? in if s.isClosing { return nil }; if s.link != nil { s.running = number }; return s.link }) else { return .failure(Problem(text: "There is no connection.", isLost: true)) }
        notes = []; let start = Date()
        var r: Result<Answer, Problem> = send(library, link) == 1 ? rest(link) : .failure(Problem(text: Self.reason(library.errorMessage(link).map { String(cString: $0) } ?? "")))
        let isBad = library.status(link) != 0, now: Transaction = switch library.transactionStatus(link) { case 2: .open; case 3: .failed; default: .none }
        let wasStopped = state.withLockUnchecked { s in let was = s.stopped == number; s.running = 0; s.transaction = isBad ? .none : now; return was }
        // A cancel that is still on its way would hit the next statement.
        cancelling.lock(); cancelling.unlock()
        switch r {
        case .success(var a): a.seconds = Date().timeIntervalSince(start); a.notes = notes; r = .success(a)
        case .failure(var p): p.wasStopped = wasStopped && (p.code == "57014" || isBad); p.isLost = isBad; r = .failure(p)
        }
        if isBad { drop() }
        return r
    }

    /// Takes in everything that comes back, and keeps as much as the limit allows. With several results, the last one with columns counts.
    private func read(_ link: OpaquePointer, limit: Int, mayStop: Bool = false) -> Result<Answer, Problem> {
        let l = library
        if limit < .max { if let chunks = l.chunks { _ = chunks(link, 200) } else { _ = l.singleRows(link) } }
        var a = Answer(), problem: Problem?, isEnough = false, isNew = true
        while let r = l.next(link) {
            defer { l.clear(r) }
            switch l.replyStatus(r) {
            case 2, 9, 12:   // Rows: all of them, one, or some.
                let columns = l.columnCount(r), isPart = l.replyStatus(r) != 2
                if isNew { a.columns = (0..<columns).map { c in Field(name: l.columnName(r, c).map { String(cString: $0) } ?? "", type: l.columnType(r, c), table: l.columnTable(r, c), number: Int(l.columnNumber(r, c))) }; a.rows = []; isNew = false }
                for i in 0..<l.rowCount(r) where !isEnough {
                    if a.rows.count == limit { a.hasMore = true; isEnough = true; if mayStop { cancel(state.withLockUnchecked { $0.running }) }; break }
                    a.rows.append((0..<columns).map { c in l.isNull(r, i, c) == 1 ? nil : l.value(r, i, c).map { v in String(decoding: UnsafeRawBufferPointer(start: v, count: Int(l.length(r, i, c))), as: UTF8.self) } })
                }
                if !isPart { a.command = l.command(r).map { String(cString: $0) } ?? ""; isNew = true }
            case 1: let said = l.command(r).map { String(cString: $0) } ?? ""; if a.columns.isEmpty { a.command = said }; isNew = true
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
            let r = begin(false) { $0.send($1, start + sql + "\n) to stdout (format csv, header)") } rest: { link in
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
