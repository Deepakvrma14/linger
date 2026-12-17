import Foundation

/// Everything that has been changed in a database and isn't saved yet, in whatever table.
/// It is one list, so nothing has to be carried along when someone looks at another table. Each step knows what it found, so it can be taken back by itself.
public struct Waiting: Equatable, Sendable {
    /// One row of a table, as it is on screen.
    public struct Row: Sendable {
        public let table: Relation, facts: TableFacts, row: [String: String?], spelling: Spelling?
        public init(table: Relation, facts: TableFacts, row: [String: String?], spelling: Spelling? = nil) { self.table = table; self.facts = facts; self.row = row; self.spelling = spelling }
        var id: RowChange.ID? { RowChange(table, facts, row: row)?.id }
        /// The same row once these have been saved. `stored`: those rows as they are now. Only what was written there is certainly nobody else's work.
        public func after(_ done: [RowChange], _ stored: [[String: String?]]) -> Row {
            guard let id, let i = done.firstIndex(where: { $0.id == id }), done[i].kind == .values else { return self }
            return Row(table: table, facts: facts, row: row.merging(stored[i].filter { n, _ in done[i][n] != nil }) { $1 }, spelling: spelling)
        }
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
    /// How dates are written in all of it.
    public private(set) var spelling: Spelling?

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

    /// Only so far changed that all of it can be done one after another. Whoever names a row has to be done before that goes or gets another key, and comes after it when it only has that key then. What can be there only once has to be free before someone else gets it.
    public static func inOrder(_ made: [RowChange]) -> [RowChange] {
        guard made.count > 1 else { return made }
        struct Place: Hashable { var table: UInt32, columns: [String], values: [Exact] }
        func place(_ table: UInt32, _ columns: [String], _ value: [String: String?], at names: [String]) -> Place? {
            let values = names.compactMap { value[$0] ?? nil }; return values.count == names.count ? Place(table: table, columns: columns, values: values.map { Exact($0) }) : nil
        }
        func unique(_ c: RowChange) -> [[String]] { let all = c.facts.indexes.filter { $0.isUnique && !$0.columns.isEmpty }.map(\.columns), key = c.facts.primaryKey; return key.isEmpty || all.contains(key) ? all : all + [key] }
        func isSet(_ columns: [String], in c: RowChange) -> Bool { c.kind == .new || c.kind == .values && columns.contains { c[$0] != nil } }
        func new(_ c: RowChange) -> [String: String?] { c.kind == .values ? c.row.merging(c.values.map { ($0.column, $0.value) }) { $1 } : c.row }
        // Which rows are named by others here, and by which of their columns. And which values are taken by those that let go of them.
        var naming: [Place: [Int]] = [:], having: [Place: [Int]] = [:], named: [UInt32: Set<[String]>] = [:]
        for (i, c) in made.enumerated() {
            for l in c.facts.links { named[l.table, default: []].insert(l.target); if c.kind != .new, let p = place(l.table, l.target, c.row, at: l.columns) { naming[p, default: []].append(i) } }
            if c.kind != .new { for u in unique(c) where c.kind == .gone || isSet(u, in: c) { if let p = place(c.table.id, u, c.row, at: u) { having[p, default: []].append(i) } } }
        }
        // Keys that are only there because of these.
        var giving: [Place: [Int]] = [:]
        for (i, c) in made.enumerated() { for key in named[c.table.id] ?? [] where isSet(key, in: c) { if let p = place(c.table.id, key, new(c), at: key) { giving[p, default: []].append(i) } } }
        guard !naming.isEmpty || !having.isEmpty || !giving.isEmpty else { return made }
        func first(_ c: RowChange) -> [Int] {
            var all: [Int] = []; let keys = (named[c.table.id] ?? []).filter { c.kind == .gone || c.kind == .values && isSet($0, in: c) }
            for key in keys {
                guard let p = place(c.table.id, key, c.row, at: key), let some = naming[p] else { continue }
                let then = c.kind == .gone ? nil : place(c.table.id, key, new(c), at: key)
                all += then == nil ? some : some.filter { i in let o = made[i]; return !o.facts.links.contains { $0.table == c.table.id && $0.target == key && isSet($0.columns, in: o) && place(c.table.id, key, new(o), at: $0.columns) == then } }
            }
            guard c.kind != .gone else { return all }
            let now = new(c)
            for u in unique(c) where isSet(u, in: c) { if let p = place(c.table.id, u, now, at: u) { all += having[p] ?? [] } }
            for l in c.facts.links where isSet(l.columns, in: c) { if let p = place(l.table, l.target, now, at: l.columns) { all += giving[p] ?? [] } }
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

    /// Whether something can come to it in which dates are written like that. Two ways in one list could never be told apart again.
    public func takes(_ other: Spelling?) -> Bool { other == spelling || !made.contains(where: \.isDated) }
    /// Whether these can come to it, when someone has written them while dates looked like that. Where they have written another date than the one that waits, nobody could tell which day that is.
    public func takes(_ changes: [RowChange], as other: Spelling?) -> Bool {
        guard !takes(other) else { return true }
        let places = places; return changes.allSatisfy { c in c.hasOnlyDates(of: places[c.id].map { made[$0] }) }
    }
    /// From now on they are written like that. False when it can't be. A step back to a date that was written differently would mean another day, so those are forgotten. Everything that waits can still be taken back.
    @discardableResult public mutating func spell(as other: Spelling?) -> Bool {
        guard other != spelling else { return true }; guard takes(other) else { return false }
        var before: [RowChange.ID: RowChange?] = [:]
        for i in steps.indices {
            steps[i].parts = steps[i].parts.compactMap { p in
                let old = before[p.id] ?? p.old?.undated(or: nil), new = p.new?.undated(or: old); before.updateValue(new, forKey: p.id); return Part(old, new, at: p.at)
            }
        }
        steps.removeAll(where: \.parts.isEmpty); made = made.compactMap { $0.undated(or: $0) }; spelling = other; return true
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
    /// Only the last step, and of that only what is about these tables, or these rows. False when there is none.
    @discardableResult public mutating func takeBackLast(in tables: Set<UInt32>? = nil, of rows: Set<RowChange.ID>? = nil) -> Bool {
        func isMeant(_ p: Part) -> Bool { (tables?.contains(p.table) ?? true) && (rows?.contains(p.id) ?? true) }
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
            var c = made[i]; for v in c.values where !(w[v.column].map { same($0, v.value) } ?? false) { c.leave(v.column) }
            return c.isEmpty ? nil : c
        }
    }

    /// What of these is about the same rows and columns as something that has been asked. What is wanted there can be something else by now.
    public static func about(_ asked: [RowChange], in now: [RowChange]) -> [RowChange] {
        let asked = Dictionary(asked.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return now.compactMap { c in asked[c.id].flatMap { a in a.kind == c.kind ? c.only { a[$0] != nil } : nil } }
    }

    /// Those of these for which nothing waits any more, or not everything. A row that goes takes all of it with it, so that doesn't count.
    public func missing(_ wish: [RowChange]) -> Set<RowChange.ID> {
        let places = places
        return Set(wish.map(\.id).enumerated().filter { n, id in places[id].map { i in made[i].kind != .gone && (made[i].kind != wish[n].kind || wish[n].values.contains { made[i][$0.column] == nil }) } ?? true }.map(\.element))
    }

    /// These have been saved. `stored`: the rows as they are now. `until`: the last step that was in it, 0 when it was something else. What was done since goes on waiting. `later`: what someone has written about them meanwhile, as one more step, and `other` is how dates looked like then. False when that can't come to it.
    @discardableResult public mutating func saved(_ done: [RowChange], _ stored: [[String: String?]], until: Int, later: [RowChange] = [], as other: Spelling? = nil) -> Bool {
        let isClear = later.isEmpty || takes(later, as: other)
        let saved = Dictionary(zip(done, stored).map { ($0.id, (change: $0, row: $1)) }, uniquingKeysWith: { $1 }); var seen: Set<RowChange.ID> = []
        made = Self.left(of: made, after: done, stored)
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
        if isClear, !later.isEmpty {
            let rest = Self.left(of: later, after: done, stored), isSame = other == spelling
            spell(as: other); take(isSame ? rest : rest.map { $0.onUnknownDates() }, adds: true)
        }
        return isClear
    }
    /// What is left of a wish once these have been saved. It is about the rows as they are then.
    public static func left(of wish: [RowChange], after done: [RowChange], _ stored: [[String: String?]]) -> [RowChange] {
        let saved = Dictionary(zip(done, stored).map { ($0.id, (change: $0, row: $1)) }, uniquingKeysWith: { $1 })
        return wish.compactMap { w in if let s = saved[w.id] { w.after(s.change, s.row) } else { w } }
    }

    // MARK: What someone else has done

    /// What someone else has made of a row that waits here.
    public struct News: Equatable, Sendable { public let change: RowChange, now: [String: String?]; public init(_ change: RowChange, now: [String: String?]) { self.change = change; self.now = now } }

    /// Someone has heard of it, and wants all of it the same. From now on, the changes are about the rows as they are.
    /// `wish`: what they have said yes to. What others change in some of those rows, they know for all of those in that table, where it is about the same: rows that go, or other values. `whatever`: the question was about these columns and not about what is in them. A program can change that all the time.
    public mutating func insist(_ news: [News], on wish: [RowChange] = [], whatever: Bool = false) {
        struct Place: Hashable { let table: UInt32, isGone: Bool; init(_ c: RowChange) { table = c.table.id; isGone = c.kind == .gone } }
        let now = Dictionary(news.map { ($0.change.id, $0.now) }, uniquingKeysWith: { $1 }); var known: [Place: Set<String>] = [:]
        for n in news { known[Place(n.change), default: []].formUnion(n.now.keys) }
        let told = Set(wish.filter { known[Place($0)] != nil }.map(\.id))
        follow(told.union(now.keys)) { c in
            let id = c.id; guard var new = now[id].map({ c.on($0) }) ?? c else { return nil }
            if told.contains(id), let some = known[Place(c)] { new.hear(of: some, whatever: whatever) }
            return new
        }
    }
    /// That only counts for as long as someone goes on answering. Whoever begins anew some time later is asked again.
    public mutating func unhear() {
        let ids = Set((made + steps.flatMap { $0.parts.flatMap { [$0.old, $0.new].compactMap(\.self) } }).filter(\.hasHeard).map(\.id))
        follow(ids) { var c = $0; c.unhear(); return c }
    }
    /// Someone has heard of it, and leaves it like that. A row that was going to be deleted stays. That is an answer and no step of its own, so going back doesn't bring it up again.
    public mutating func yield(_ news: [News]) {
        spare(news.map(\.change)); let now = Dictionary(news.filter { $0.change.kind == .values }.map { ($0.change.id, $0.now) }, uniquingKeysWith: { $1 })
        follow(Set(now.keys)) { c in now[c.id].map { c.leaving($0) } ?? c }
    }
    /// These rows aren't deleted after all, and what had been changed in them waits again.
    public mutating func spare(_ rows: [RowChange]) {
        // Such a row can have been chosen and kept before. Only the last time counts, and only while it is still to go.
        let ids = Set(rows.map(\.id)).intersection(made.filter { $0.kind == .gone }.map(\.id)); var before: [RowChange.ID: RowChange?] = [:]
        guard !ids.isEmpty else { return }
        for i in steps.indices.reversed() { steps[i].parts.removeAll { p in guard p.new?.kind == .gone, ids.contains(p.id), before[p.id] == nil else { return false }; before.updateValue(p.old, forKey: p.id); return true } }
        steps.removeAll(where: \.parts.isEmpty); made = made.compactMap { c in c.kind == .gone && ids.contains(c.id) ? before[c.id] ?? nil : c }
    }
    /// The same in what waits and in every step that led there.
    private mutating func follow(_ ids: Set<RowChange.ID>, _ body: (RowChange) -> RowChange?) {
        guard !ids.isEmpty else { return }
        for s in steps.indices { steps[s].parts = steps[s].parts.compactMap { p in ids.contains(p.id) ? Part(p.old.flatMap(body), p.new.flatMap(body), at: p.at) : p } }
        steps.removeAll(where: \.parts.isEmpty); made = made.compactMap { ids.contains($0.id) ? body($0) : $0 }
    }
    /// There is nothing left to do about these.
    public mutating func drop(_ rows: [RowChange]) {
        let ids = Set(rows.map(\.id)); guard !ids.isEmpty else { return }
        made.removeAll { ids.contains($0.id) }; for i in steps.indices { steps[i].parts.removeAll { ids.contains($0.id) } }; steps.removeAll(where: \.parts.isEmpty)
    }

    // MARK: Written differently

    /// What a text says about what waits here.
    public struct Reading: Sendable {
        /// Something that has to be run as it is. `instead`: what waits here in its place.
        public struct Typed: Sendable { public let statement: SQLStatement, instead: RowChange?; public init(_ statement: SQLStatement, instead: RowChange? = nil) { self.statement = statement; self.instead = instead } }
        public var changes: [RowChange] = [], typed: [Typed] = []
        public var isEmpty: Bool { changes.isEmpty && typed.isEmpty }
    }
    /// Finds what waits here in a text that someone has changed. What can't be found, or not be read as a simple change, is something of their own.
    public func read(_ statements: [SQLStatement]) -> Reading {
        var r = Reading(), isLeft = [Bool](repeating: true, count: all.count), written: [Exact: [Int]] = [:], rows: [RowChange.ID: Int] = [:], tables: [UInt32: (Relation, TableFacts)] = [:]
        for (i, c) in all.enumerated().reversed() { written[Exact(c.sql), default: []].append(i); rows[c.id] = i; tables[c.table.id] = (c.table, c.facts) }
        // What is exactly as it was comes first, so that none of it is taken for something else.
        let same = statements.map { s -> Int? in guard let i = written[Exact(s.text)]?.popLast() else { return nil }; isLeft[i] = false; return i }
        for (s, i) in zip(statements, same) {
            if let i { r.changes.append(all[i]); continue }
            // Of several new rows, it is the one that has most of it.
            guard let w = WrittenChange(s), let i = w.verb == .insert ? all.indices.filter({ isLeft[$0] && all[$0].kind == .new && w.isAbout(all[$0].table) }).map({ (at: $0, alike: all[$0].likeness(to: w)) }).max(by: { $0.alike < $1.alike })?.at : tables.values.lazy.compactMap({ t in w.row(of: t.0, t.1).flatMap { rows[$0] } }).first(where: { isLeft[$0] }) else { r.typed.append(.init(s)); continue }
            isLeft[i] = false; if let new = all[i].rewritten(w) { r.changes.append(new) } else { r.typed.append(.init(s, instead: all[i].replaced(by: w))) }
        }
        return r
    }
    /// What has been read like that, as one step. Whatever isn't in it goes on waiting as it was. `adds`: also what doesn't wait here any more.
    public mutating func take(_ changes: [RowChange], adds: Bool = false) {
        let places = places
        make { all in
            for c in changes {
                // What is written there can be what it is already.
                guard let i = places[c.id] else { if adds { var new = c; for v in c.values { new.set(v.column, to: v.value) }; all.append(new) }; continue }
                guard c.kind == .values else { if !all[i].isLike(c) { all[i] = c }; continue }
                for v in c.values { all[i].set(v.column, to: v.value) }
            }
        }
    }
    /// These have been done in another way, so they don't wait any more.
    public mutating func forget(_ parts: [RowChange]) {
        for p in parts { if p.kind == .values { follow([p.id]) { $0.kind == .values ? $0.only { p[$0] == nil } : $0 } } else { drop([p]) } }
    }
}
