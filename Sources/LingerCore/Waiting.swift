import Foundation

/// Everything that has been changed in a database and isn't saved yet, in whatever table.
/// It is one list, so nothing has to be carried along when someone looks at another table. Each step knows what it found, so it can be taken back by itself.
public struct Waiting: Equatable, Sendable {
    /// One row of a table, as it is on screen.
    public struct Row: Sendable {
        public let table: Relation, facts: TableFacts, row: [String: String?]
        public init(table: Relation, facts: TableFacts, row: [String: String?]) { self.table = table; self.facts = facts; self.row = row }
        var id: RowChange.ID? { RowChange(table, facts, row: row)?.id }
    }
    public typealias Cell = (row: Row, column: String)

    /// What waited for one row before a step, and what has waited since. The latest part about a row always leads to what waits for it now.
    struct Part: Equatable, Sendable {
        /// `at`: its place in the list.
        var old, new: RowChange?, at: Int
        var id: RowChange.ID { (old ?? new)!.id }
        var table: UInt32 { (old ?? new)!.table.id }
        /// Nil when it makes no difference.
        init?(_ old: RowChange?, _ new: RowChange?, at: Int) {
            if let old, let new { if old.isLike(new) { return nil } } else if old == nil, new == nil { return nil }
            self.old = old; self.new = new; self.at = at
        }
    }
    /// One thing someone did.
    struct Step: Equatable, Sendable { var number: Int, parts: [Part] }

    /// In the order in which someone did it.
    private var made: [RowChange] = [] { didSet { all = Self.inOrder(made) } }
    /// In the order in which it has to happen. That is the same one, except for what would only be in the way.
    public private(set) var all: [RowChange] = []
    private(set) var steps: [Step] = []
    /// The number of the latest step. What is being saved knows by it what came later.
    public private(set) var last = 0

    public init() {}
    public var isEmpty: Bool { all.isEmpty }
    /// How many things are different.
    public var count: Int { all.reduce(0) { $0 + $1.count } }
    /// As it stands in the line.
    public var sql: String { all.map(\.sql).joined(separator: ";\n") }
    /// Where in there the latest change stands.
    public var latest: NSRange? {
        // It is what the last step was about, wherever that has to happen. A step can also have put something back as it was.
        let now = Set(made.map(\.id)), id = steps.reversed().lazy.compactMap { $0.parts.last { now.contains($0.id) }?.id }.first ?? made.last?.id
        guard let i = all.firstIndex(where: { $0.id == id }) else { return nil }
        return NSRange(location: all[..<i].reduce(0) { $0 + ($1.sql as NSString).length + 2 }, length: (all[i].sql as NSString).length)
    }

    private var places: [RowChange.ID: Int] { Dictionary(made.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    private mutating func add(_ parts: [Part]) { if !parts.isEmpty { last += 1; steps.append(Step(number: last, parts: parts)) } }

    /// Whoever names a row has to let go of it before that can go, and what can be there only once has to be free before someone else gets it.
    private static func inOrder(_ made: [RowChange]) -> [RowChange] {
        guard made.count > 1 else { return made }
        struct Place: Hashable { var table: UInt32, columns: [String], values: [String] }
        func place(_ table: UInt32, _ columns: [String], _ value: [String: String?], at names: [String]) -> Place? {
            let values = names.compactMap { value[$0] ?? nil }; return values.count == names.count ? Place(table: table, columns: columns, values: values) : nil
        }
        func unique(_ c: RowChange) -> [[String]] { c.facts.indexes.filter { $0.isUnique && !$0.columns.isEmpty }.map(\.columns) }
        // Which rows are named, and which values are taken, by those that won't do that any more.
        var naming: [Place: [Int]] = [:], having: [Place: [Int]] = [:], named: [UInt32: Set<[String]>] = [:]
        for (i, c) in made.enumerated() where c.kind != .new {
            func leaves(_ columns: [String]) -> Bool { c.kind == .gone || columns.contains { c[$0] != nil } }
            for l in c.facts.links where leaves(l.columns) { if let p = place(l.table, l.target, c.row, at: l.columns) { naming[p, default: []].append(i); named[l.table, default: []].insert(l.target) } }
            for u in unique(c) where leaves(u) { if let p = place(c.table.id, u, c.row, at: u) { having[p, default: []].append(i) } }
        }
        guard !naming.isEmpty || !having.isEmpty else { return made }
        func first(_ c: RowChange) -> [Int] {
            var all: [Int] = []
            if c.kind == .gone { for names in named[c.table.id] ?? [] { if let p = place(c.table.id, names, c.row, at: names) { all += naming[p] ?? [] } } } else {
                let new = c.row.merging(c.values.map { ($0.column, $0.value) }) { $1 }
                for u in unique(c) where c.kind == .new || u.contains(where: { c[$0] != nil }) { if let p = place(c.table.id, u, new, at: u) { all += having[p] ?? [] } }
            }
            return all
        }
        // A chain of them can be long, so this doesn't call itself. In a circle, someone has to begin.
        var order: [RowChange] = [], isSeen = [Bool](repeating: false, count: made.count), isDone = isSeen
        for i in made.indices where !isSeen[i] {
            var stack = [i]
            while let j = stack.last {
                if !isSeen[j] { isSeen[j] = true; let all = first(made[j]).filter { !isSeen[$0] }; if !all.isEmpty { stack += all.reversed(); continue } }
                stack.removeLast(); if !isDone[j] { isDone[j] = true; order.append(made[j]) }
            }
        }
        return order
    }

    // MARK: Changing something

    /// Whatever the body makes of the list is one step.
    private mutating func make(_ body: (inout [RowChange]) -> Void) {
        var new = made; body(&new); new.removeAll(where: \.isEmpty)
        let old = places, now = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let parts = made.enumerated().compactMap { i, c in Part(c, now[c.id], at: i) } + new.enumerated().compactMap { i, c in old[c.id] == nil ? Part(nil, c, at: i) : nil }
        if !parts.isEmpty { made = new; add(parts) }
    }

    public mutating func set(_ cells: [Cell], to value: String?) {
        var places = places
        make { all in
            for (r, column) in cells {
                guard var c = RowChange(r.table, r.facts, row: r.row) else { continue }
                guard let i = places[c.id] else { c.set(column, to: value); places[c.id] = all.count; all.append(c); continue }
                // It will be gone, whatever is in it.
                guard all[i].kind == .values else { continue }
                // The rest of the row can have been read again since.
                for (n, v) in r.row where all[i][n] == nil { all[i].row[n] = v }
                all[i].set(column, to: value)
            }
        }
    }
    /// These stay as they are, whatever that is by now.
    public mutating func leave(_ cells: [Cell]) {
        let places = places
        make { all in for (r, column) in cells { if let i = r.id.flatMap({ places[$0] }), all[i].kind == .values { all[i].leave(column) } } }
    }
    public mutating func remove(_ rows: [Row]) {
        var places = places
        make { all in
            for r in rows {
                guard var c = RowChange(r.table, r.facts, row: r.row, kind: .gone) else { continue }
                guard let i = places[c.id] else { places[c.id] = all.count; all.append(c); continue }
                guard all[i].kind == .values else { continue }
                // All of the row has to be as it is on screen, except for what hides behind a change. That has to be as it was before.
                for v in all[i].values { c.row[v.column] = all[i].row[v.column] ?? nil }
                all[i] = c
            }
        }
    }
    /// Rows that were going to be deleted stay, with what had been changed in them.
    public mutating func keep(_ rows: [Row]) {
        let ids = Set(rows.compactMap(\.id)); var before: [RowChange.ID: RowChange] = [:]
        for s in steps { for p in s.parts where p.new?.kind == .gone && ids.contains(p.id) { before[p.id] = p.old } }
        make { all in all = all.compactMap { $0.kind == .gone && ids.contains($0.id) ? before[$0.id] : $0 } }
    }
    public mutating func add(_ new: RowChange) { make { $0.append(new) } }

    // MARK: Taking it back

    /// `tables`: those on screen. Nil when it doesn't matter.
    public func canTakeBack(in tables: Set<UInt32>? = nil) -> Bool { steps.contains { $0.parts.contains { tables?.contains($0.table) ?? true } } }
    /// Only the last step, and of that only what is about these tables. False when there is none.
    @discardableResult public mutating func takeBackLast(in tables: Set<UInt32>? = nil) -> Bool {
        func isMeant(_ p: Part) -> Bool { tables?.contains(p.table) ?? true }
        guard let i = steps.lastIndex(where: { $0.parts.contains(where: isMeant) }) else { return false }
        let parts = steps[i].parts.filter(isMeant), old = Dictionary(parts.map { ($0.id, $0.old) }, uniquingKeysWith: { a, _ in a })
        steps[i].parts.removeAll(where: isMeant); if steps[i].parts.isEmpty { steps.remove(at: i) }
        var now = made.compactMap { c in if let before = old[c.id] { before } else { c } }
        for p in parts where p.new == nil { if let c = p.old { now.insert(c, at: min(p.at, now.count)) } }
        made = now; return true
    }
    public mutating func takeBackAll() { made = []; steps = [] }

    // MARK: Saving it

    /// What of these still waits just like this. Someone can have changed some of it since, or taken it back.
    public func still(_ wish: [RowChange]) -> [RowChange] {
        let places = places
        return wish.compactMap { w in
            guard let i = places[w.id], made[i].kind == w.kind else { return nil }
            var c = made[i]; for v in c.values where w[v.column] != .some(v.value) { c.leave(v.column) }
            return c.isEmpty ? nil : c
        }
    }

    /// Those of these for which nothing waits any more, or not everything. A row that goes takes all of it with it, so that doesn't count.
    public func missing(_ wish: [RowChange]) -> Set<RowChange.ID> {
        let places = places
        return Set(wish.map(\.id).enumerated().filter { n, id in places[id].map { i in made[i].kind != .gone && (made[i].kind != wish[n].kind || wish[n].values.contains { made[i][$0.column] == nil }) } ?? true }.map(\.element))
    }

    /// These have been saved. `stored`: the rows as they are now. `until`: the last step that was in it, 0 when it was something else. What was done since goes on waiting.
    public mutating func saved(_ done: [RowChange], _ stored: [[String: String?]], until: Int) {
        let saved = Dictionary(zip(done, stored).map { ($0.id, (change: $0, row: $1)) }, uniquingKeysWith: { $1 }); var seen: Set<RowChange.ID> = []
        for i in steps.indices.reversed() {
            let isLater = steps[i].number > until
            steps[i].parts = steps[i].parts.compactMap { p in
                guard let s = saved[p.id] else { return p }
                if isLater { return Part(p.old?.after(s.change, s.row), p.new?.after(s.change, s.row), at: p.at) }
                // What led there is over. If some of it wasn't saved, that is one step now.
                return seen.insert(p.id).inserted ? Part(nil, p.new?.without(s.change, s.row), at: p.at) : nil
            }
        }
        steps.removeAll(where: \.parts.isEmpty)
        made = made.compactMap { c in if let s = saved[c.id] { c.after(s.change, s.row) } else { c } }
    }

    /// Someone else has made this of a row meanwhile. From now on, the changes are about the row as it is, and one step back leaves it like that.
    public mutating func meet(_ c: RowChange, _ theirs: [String: String?]) {
        let id = c.id
        guard let i = made.firstIndex(where: { $0.id == id }), made[i].kind == c.kind else { return }
        guard c.kind == .values else { made[i].row.merge(theirs) { $1 }; made[i].isSure = true; ask(about: [made[i]]); return }
        for s in steps.indices { steps[s].parts = steps[s].parts.compactMap { p in p.id == id ? Part(p.old?.leaving(theirs), p.new?.leaving(theirs), at: p.at) : p } }
        steps.removeAll(where: \.parts.isEmpty)
        var new = made[i]; let rest = new.leaving(theirs)
        for (n, v) in theirs { let mine = new[n]; new.row[n] = v; if let mine { new.set(n, to: mine) } }
        if new.isEmpty { made.remove(at: i) } else { made[i] = new }
        add([Part(rest, new.isEmpty ? nil : new, at: i)].compactMap(\.self))
    }
    /// Someone is asked whether these rows should really go. One step back keeps all of them.
    public mutating func ask(about rows: [RowChange]) {
        let ids = Set(rows.map(\.id)), now = Dictionary(made.filter { $0.kind == .gone && ids.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var parts: [Part] = [], seen: Set<RowChange.ID> = []
        for i in steps.indices.reversed() {
            steps[i].parts.removeAll { p in
                guard p.new?.kind == .gone, let c = now[p.id], seen.insert(p.id).inserted else { return false }
                if let moved = Part(p.old, c, at: p.at) { parts.append(moved) }; return true
            }
        }
        steps.removeAll(where: \.parts.isEmpty); add(parts.sorted { $0.at < $1.at })
    }
    /// There is nothing left to do about these.
    public mutating func drop(_ rows: [RowChange]) {
        let ids = Set(rows.map(\.id)); guard !ids.isEmpty else { return }
        made.removeAll { ids.contains($0.id) }; for i in steps.indices { steps[i].parts.removeAll { ids.contains($0.id) } }; steps.removeAll(where: \.parts.isEmpty)
    }

    /// Those that someone has written differently and run like that: the same row of the same table, or a new one for it.
    public func replaced(by statements: [String]) -> [RowChange] {
        var found = all.filter { c in c.kind != .new && statements.contains(where: c.isReplaced) }, new = all.filter { $0.kind == .new }, left: [String] = []
        for s in statements { if let i = new.firstIndex(where: { $0.sql == s }) { found.append(new.remove(at: i)) } else { left.append(s) } }
        for s in left { if let i = new.firstIndex(where: { $0.isReplaced(by: s) }) { found.append(new.remove(at: i)) } }
        return found
    }
}
