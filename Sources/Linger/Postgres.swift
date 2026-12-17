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
        canceller = f("PQgetCancel"); cancel = f("PQcancel"); freeCanceller = f("PQfreeCancel"); onNotice = f("PQsetNoticeReceiver"); copyData = f("PQgetCopyData"); free = f("PQfreemem")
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
        var isTooSlow: Bool { code == "57014" && !wasStopped }
    }
    enum Transaction: Sendable { case none, open, failed }

    private struct State { var link: OpaquePointer?, canceller: OpaquePointer?, transaction = Transaction.none, running = 0, stopped = 0, isClosing = false }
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
    var isBusy: Bool { state.withLockUnchecked { $0.running != 0 } }

    private func work<T: Sendable>(_ body: @escaping @Sendable () -> Result<T, Problem>) async throws(Problem) -> T {
        let r: Result<T, Problem> = await withCheckedContinuation { done in queue.async { done.resume(returning: body()) } }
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
        let link = state.withLockUnchecked { s -> OpaquePointer? in s.isClosing = true; return s.link }
        if let link, state.withLockUnchecked({ $0.running != 0 }) { let s = library.socket(link); if s >= 0 { shutdown(s, SHUT_RDWR) } }
        queue.async { [self] in drop() }
    }
    private func drop() {
        cancelling.lock(); defer { cancelling.unlock() }
        let (link, canceller) = state.withLockUnchecked { s in let old = (s.link, s.canceller); s.link = nil; s.canceller = nil; s.transaction = .none; return old }
        if let canceller { library.freeCanceller(canceller) }
        if let link { library.finish(link) }
    }

    /// Stops what is running. Does nothing when nothing is.
    func stop() {
        let number = state.withLockUnchecked { s in s.stopped = s.running; return s.running }
        guard number != 0 else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in cancel(number) }
        // The server doesn't answer any more, so nothing can be stopped politely.
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [self] in
            let link = state.withLockUnchecked { $0.running == number ? $0.link : nil }
            if let link { let s = library.socket(link); if s >= 0 { shutdown(s, SHUT_RDWR) } }
        }
    }
    private func cancel(_ number: Int) {
        cancelling.lock(); defer { cancelling.unlock() }
        guard let canceller = state.withLockUnchecked({ $0.running == number ? $0.canceller : nil }) else { return }
        var message = [CChar](repeating: 0, count: 256); _ = library.cancel(canceller, &message, 256)
    }

    // MARK: Asking

    /// Runs one statement as someone wrote it. With more than `limit` rows, the rest isn't fetched.
    func run(_ sql: String, limit: Int = .max) async throws(Problem) -> Answer { try await work { [self] in begin { $0.sendOne($1, sql, 0, nil, nil, nil, nil, 0) } rest: { link in read(link, limit: limit) } } }

    /// The same, but it can't change anything, whatever it turns out to be. The server takes one statement at a time here, so nothing can hide behind it.
    func runReading(_ sql: String, limit: Int = .max) async throws(Problem) -> Answer {
        try await work { [self] in
            let start = begin { $0.send($1, "begin read only") } rest: { read($0, limit: .max) }
            guard case .success = start else { return start }
            let r = begin { $0.sendOne($1, sql, 0, nil, nil, nil, nil, 0) } rest: { read($0, limit: limit, mayStop: true) }
            if isOpen { _ = begin { $0.send($1, "rollback") } rest: { read($0, limit: .max) } }
            return r
        }
    }

    /// Runs something that only looks. The server itself makes sure of that, and of the time it may take. All of it goes there and back in one step.
    func look(_ sql: String, seconds: Double) async throws(Problem) -> Answer {
        try await work { [self] in
            // Someone's own open transaction: look at things as they are in there, without leaving a trace in it.
            let isInside = transaction == .open, start = isInside ? "savepoint linger_look; set local statement_timeout = \(Int(seconds * 1000)); " : "begin read only; set local statement_timeout = \(Int(seconds * 1000)); "
            let r = begin { $0.send($1, start + sql + (isInside ? "\n; rollback to linger_look; release linger_look" : "\n; commit")) } rest: { read($0, limit: .max) }
            guard case .failure(var problem) = r else { return r }
            if let p = problem.position { problem.position = p - start.count }
            if !problem.isLost { _ = begin { $0.send($1, isInside ? "rollback to linger_look; release linger_look" : "rollback") } rest: { read($0, limit: .max) } }
            return .failure(problem)
        }
    }

    private static let numbers = OSAllocatedUnfairLock(initialState: 0)

    private func begin(_ send: (PostgresLibrary, OpaquePointer) -> Int32, rest: (OpaquePointer) -> Result<Answer, Problem>) -> Result<Answer, Problem> {
        let number = Self.numbers.withLock { $0 += 1; return $0 }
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

    /// Takes in everything that comes back, up to the limit. With several results, the last one with columns counts.
    private func read(_ link: OpaquePointer, limit: Int, mayStop: Bool = false) -> Result<Answer, Problem> {
        let l = library, wasOpen = transaction == .open && !mayStop
        if limit < .max { if let chunks = l.chunks { _ = chunks(link, 200) } else { _ = l.singleRows(link) } }
        var a = Answer(), problem: Problem?, isEnough = false, isNew = true
        while let r = l.next(link) {
            defer { l.clear(r) }
            switch l.replyStatus(r) {
            case 2, 9, 12:   // Rows: all of them, one, or some.
                let columns = l.columnCount(r), isPart = l.replyStatus(r) != 2
                if isNew { a.columns = (0..<columns).map { c in Field(name: l.columnName(r, c).map { String(cString: $0) } ?? "", type: l.columnType(r, c), table: l.columnTable(r, c), number: Int(l.columnNumber(r, c))) }; a.rows = []; isNew = false }
                for i in 0..<l.rowCount(r) where !isEnough {
                    if a.rows.count == limit { a.hasMore = true; isEnough = true; if !wasOpen { state.withLockUnchecked { $0.running }.let(cancel) }; break }
                    a.rows.append((0..<columns).map { c in l.isNull(r, i, c) == 1 ? nil : l.value(r, i, c).map { v in String(decoding: UnsafeRawBufferPointer(start: v, count: Int(l.length(r, i, c))), as: UTF8.self) } })
                }
                if !isPart { a.command = l.command(r).map { String(cString: $0) } ?? ""; isNew = true }
            case 1: let said = l.command(r).map { String(cString: $0) } ?? ""; if a.columns.isEmpty { a.command = said }; isNew = true
            case 3:   // It sends a file. Nobody asked for one here, so it is let through unread.
                var line: UnsafeMutablePointer<CChar>?; while l.copyData(link, &line, 0) > 0 { l.free(line) }
            case 4: state.withLockUnchecked { $0.isClosing = true }; return .failure(Problem(text: "This waits for a file, which only psql can give it. Use the terminal for it.", isLost: true))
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

    /// Writes all rows to a file, as they come. Says how many there were.
    func save(_ sql: String, to file: URL) async throws(Problem) -> Int {
        try await work { [self] in
            let new = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).\(getpid()).new"), start = "begin read only; copy (", l = library
            let r = begin { $0.send($1, start + sql + "\n) to stdout (format csv, header)") } rest: { link in
                var count = 0, problem: Problem?
                while let r = l.next(link) {
                    defer { l.clear(r) }
                    switch l.replyStatus(r) {
                    case 3:
                        guard FileManager.default.createFile(atPath: new.path, contents: nil), let out = try? FileHandle(forWritingTo: new) else { problem = Problem(text: "The file can’t be written."); cancel(state.withLockUnchecked { $0.running }); break }
                        var line: UnsafeMutablePointer<CChar>?, data = Data(), n = l.copyData(link, &line, 0)
                        while n > 0 { data.append(UnsafeRawPointer(line!).assumingMemoryBound(to: UInt8.self), count: Int(n)); l.free(line); count += 1; if data.count > 1_000_000 { try? out.write(contentsOf: data); data.removeAll(keepingCapacity: true) }; n = l.copyData(link, &line, 0) }
                        try? out.write(contentsOf: data); try? out.close()
                    case 0, 1, 2: break
                    default:
                        func field(_ c: Character) -> String? { l.problem(r, Int32(c.asciiValue!)).map { String(cString: $0) } }
                        problem = problem ?? Problem(text: field("M") ?? "It didn’t work.", detail: field("D"), hint: field("H"), position: field("P").flatMap { Int($0) }.map { $0 - start.count }, code: field("C") ?? "")
                    }
                }
                var a = Answer(); a.command = "\(max(0, count - 1))"
                return problem.map { .failure($0) } ?? .success(a)
            }
            if isOpen { _ = begin { $0.send($1, "rollback") } rest: { read($0, limit: .max) } }
            switch r {
            case .failure(let p): try? FileManager.default.removeItem(at: new); return .failure(p)
            case .success(let a): return rename(new.path, file.path) == 0 ? .success(Int(a.command) ?? 0) : .failure(Problem(text: "The file can’t be written."))
            }
        }
    }
}

private extension Int { func `let`(_ body: (Int) -> Void) { body(self) } }
