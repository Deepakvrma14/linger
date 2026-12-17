import Foundation

/// Whether two values are the same for the server. Two texts can look the same and be made of different signs, and for Swift those are equal.
public func same(_ a: String?, _ b: String?) -> Bool {
    guard var a, var b else { return a == nil && b == nil }
    return a.withUTF8 { x in b.withUTF8 { y in x.count == y.count && (x.isEmpty || memcmp(x.baseAddress!, y.baseAddress!, x.count) == 0) } }
}
/// A value that is only the same as another one when it is for the server, too.
public struct Exact: Hashable, Sendable {
    public let text: String?
    public init(_ text: String?) { self.text = text }
    public static func == (a: Exact, b: Exact) -> Bool { same(a.text, b.text) }
    public func hash(into h: inout Hasher) { guard var t = text else { h.combine(0); return }; t.withUTF8 { h.combine(bytes: UnsafeRawBufferPointer($0)) } }
}

/// How the server writes dates, times and intervals, and how it reads them. Someone can set that for a connection, and then the same text can be another day.
public struct Spelling: Hashable, Sendable {
    public var dates, intervals, zone: String
    public init(dates: String = "", intervals: String = "", zone: String = "") { self.dates = dates; self.intervals = intervals; self.zone = zone }
    /// Sets it for one transaction. What isn't known stays as it is.
    public var sql: String { "select " + [("DateStyle", dates), ("IntervalStyle", intervals), ("TimeZone", zone)].filter { !$0.1.isEmpty }.map { "pg_catalog.set_config('\($0)', \(sqlText($1)), true)" }.joined(separator: ", ") }
}

/// What someone has changed in one row of a table, and how that is written, checked and taken back.
/// It knows the row by its key, so it still finds it when the rows are in another order.
public struct RowChange: Equatable, Sendable {
    /// Some of its values, the whole row goes, or there is one more of it.
    public enum Kind: Equatable, Sendable { case values, gone, new }
    public struct Value: Equatable, Sendable { public var column: String, value: String?; public init(_ column: String, _ value: String?) { self.column = column; self.value = value } }
    public let table: Relation
    public let facts: TableFacts
    /// As it was on screen. This is what has to be there still when the change is written.
    public var row: [String: String?]
    public private(set) var kind: Kind
    public private(set) var values: [Value] = []
    /// Columns others have changed since someone has wanted this, as they have heard, and they want it all the same. `ignored`: whatever is in them by then, because that goes on changing.
    private var heard: Set<String> = [], ignored: Set<String> = []
    /// Two new rows can be the same in everything, and are still two.
    private let mark: UUID?

    /// The row it is about, however far it has been changed.
    public enum ID: Hashable, Sendable { case row(UInt32, [Exact]), new(UUID) }
    public var id: ID { mark.map(ID.new) ?? .row(table.id, facts.identity.map { Exact(row[$0] ?? nil) }) }

    /// Nil when there is no way to tell this row from others.
    public init?(_ table: Relation, _ facts: TableFacts, row: [String: String?], kind: Kind = .values) {
        guard kind == .new || facts.key(of: row) != nil else { return nil }
        self.table = table; self.facts = facts; self.row = row; self.kind = kind; mark = kind == .new ? UUID() : nil
    }

    /// What the column will have in it. Nothing when it stays as it is.
    public subscript(column: String) -> String?? { values.first { $0.column == column }.map(\.value) }
    public mutating func set(_ column: String, to value: String?) {
        // Another value is another decision.
        if kind != .values { kind = .values; unhear() } else if !(self[column].map { same($0, value) } ?? false) { heard.remove(column); ignored.remove(column) }
        if let old = row[column], same(old, value) { values.removeAll { $0.column == column } } else if let i = values.firstIndex(where: { $0.column == column }) { values[i].value = value } else { values.append(Value(column, value)) }
    }
    /// It stays as it is, whatever that is.
    public mutating func leave(_ column: String) { values.removeAll { $0.column == column } }
    mutating func hear(of columns: Set<String>, whatever: Bool) { let mine = kind == .values ? columns.filter { self[$0] != nil } : columns; heard.formUnion(mine); if whatever { ignored.formUnion(mine) } }
    mutating func unhear() { heard = []; ignored = [] }
    var hasHeard: Bool { !heard.isEmpty }
    /// It isn't the first time that others have changed these since someone has wanted this.
    public func hasHeard(of columns: some Sequence<String>) -> Bool { columns.allSatisfy(heard.contains) }

    /// What someone has written in it. The rest is only compared.
    private var entered: [(column: String, value: String?)] { switch kind { case .values: values.map { ($0.column, $0.value) }; case .gone: []; case .new: row.map { ($0, $1) } } }
    /// There is something in it that depends on how dates are written.
    var isDated: Bool { facts.hasDatedKey && kind != .new || (kind == .gone ? checked : entered.map(\.column)).contains { facts[$0]?.isDated == true } }
    /// Every date that someone has written in it is in this one, too.
    func hasOnlyDates(of other: RowChange?) -> Bool { entered.allSatisfy { e in facts[e.column]?.isDated != true || other?.entered.contains { $0.column == e.column && same($0.value, e.value) } == true } }
    /// The same without anything that would be another day when dates are written differently. Nil when nothing is left. `before`: what there was instead, when it can't be without.
    func undated(or before: RowChange?) -> RowChange? {
        guard !isDated || kind == .values && !facts.hasDatedKey else { return before }
        return onUnknownDates().only { facts[$0]?.isDated != true }
    }
    /// The same, when nobody can say any more which dates were in the row before.
    func onUnknownDates() -> RowChange { var new = self; if kind == .values { new.row = row.filter { facts[$0.key]?.isDated != true } }; return new }
    /// It is all as it was.
    public var isEmpty: Bool { kind == .values && values.isEmpty }
    /// How many things are different.
    public var count: Int { kind == .values ? values.count : 1 }
    /// Whether a row on screen is the one this is about.
    public func fits(_ other: [String: String?]) -> Bool { kind != .new && facts.identity.allSatisfy { n in if case let v?? = other[n] { same(v, row[n] ?? nil) } else { false } } }
    /// It gives the row another value for something by which other tables name it.
    public var isNamedElse: Bool { kind == .values && facts.references.contains { $0.columns.contains { self[$0] != nil } } }

    // MARK: Together with others

    /// Both would do the same.
    func isLike(_ other: RowChange) -> Bool {
        kind == other.kind && values.count == other.values.count && values.allSatisfy { v in other[v.column].map { same($0, v.value) } ?? false }
            && (kind != .new || row.count == other.row.count && row.allSatisfy { n, v in other.row[n].map { same($0, v) } ?? false })
    }
    /// What is left of it once another change to the same row has been saved. `stored`: the row as it is by now.
    func after(_ saved: RowChange, _ stored: [String: String?]) -> RowChange? {
        if saved.kind == .new, kind == .new { return since(saved, stored) }
        guard saved.kind == .values else { return nil }
        var new = self
        // What has just been written is known, and what isn't changed here doesn't matter. Anything else can be the work of someone else, and that has to be noticed when its turn comes.
        for (n, v) in stored where saved[n] != nil || kind == .values && self[n] == nil { new.row[n] = v }
        for v in values { if let s = saved[v.column] { if same(s, v.value) { new.leave(v.column) } else { new.set(v.column, to: v.value) } } }
        return new.isEmpty ? nil : new
    }
    /// The new row is there by now, and this has been written differently since. Something left out since stays when the table would have filled it in by itself, because nobody here knows with what.
    private func since(_ saved: RowChange, _ stored: [String: String?]) -> RowChange? {
        guard var new = RowChange(table, facts, row: stored) else { return nil }
        for c in facts.columns where !c.isGenerated {
            let sent = saved.row[c.name]
            if let mine = row[c.name] { if !(sent.map { same($0, mine) } ?? false) { new.set(c.name, to: mine) } } else if sent != nil, c.standard == nil, !c.isRequired { new.set(c.name, to: nil) }
        }
        return new.isEmpty ? nil : new
    }
    /// What of it wasn't in there.
    func without(_ saved: RowChange, _ stored: [String: String?]) -> RowChange? {
        guard saved.kind == .values, kind == .values else { return nil }
        var new = self; for v in saved.values { new.leave(v.column) }
        for (n, v) in stored where new[n] == nil { new.row[n] = v }
        return new.isEmpty ? nil : new
    }
    /// The same, about the row as someone else has made it.
    public func on(_ theirs: [String: String?]) -> RowChange? {
        var new = self; for (n, v) in theirs { new.row[n] = v; if let mine = self[n], same(mine, v) { new.leave(n) } }
        return new.isEmpty ? nil : new
    }
    /// The same, leaving what someone else has made of it.
    func leaving(_ theirs: [String: String?]) -> RowChange? {
        guard kind == .values else { return self }
        var new = self; for (n, v) in theirs { new.leave(n); new.row[n] = v }
        return new.isEmpty ? nil : new
    }
    /// Only these of its values.
    func only(_ columns: (String) -> Bool) -> RowChange? { guard kind == .values else { return self }; var new = self; new.values.removeAll { !columns($0.column) }; return new.isEmpty ? nil : new }

    // MARK: In SQL

    private var key: String { facts.key(of: row) ?? "false" }
    /// As it stands in the line.
    public var sql: String { written(table) }
    /// Whether a statement begins like this one. Then it has probably been made of it.
    public func isBegun(in text: String) -> Bool {
        let start = switch kind { case .values: "update \(table.sql) set "; case .gone: "delete from \(table.sql) "; case .new: "insert into \(table.sql) " }
        return text.hasPrefix(start)
    }
    /// As it is sent. By then, the name alone can mean a table in another schema.
    public var exact: String { written(table.exact) }
    private func written(_ table: Relation) -> String {
        switch kind {
        case .values: "update \(table.sql) set \(values.map { "\(sqlName($0.column)) = \(facts.stored($0.value, for: $0.column))" }.joined(separator: ", ")) where \(key)"
        case .gone: facts.delete(row, in: table) ?? ""
        case .new: facts.insert(row, in: table)
        }
    }
    /// The columns that have to be as they were. Whoever deletes a row has seen all of it.
    public var checked: [String] { switch kind { case .values: values.map(\.column).filter { !ignored.contains($0) }; case .gone: facts.columns.map(\.name).filter { row.keys.contains($0) && !ignored.contains($0) }; case .new: [] } }
    /// Asks for what is there now.
    public var check: String? { kind == .new ? nil : "select \(checked.map(sqlName).joined(separator: ", ")) from \(table.exact.sql) where \(key)" }
    /// At the end of that, it keeps everyone else from changing the row until this is done.
    public var hold: String { switch kind { case .values: "for no key update"; case .gone: "for update"; case .new: "" } }
    public var expected: [String?] { checked.map { row[$0] ?? nil } }
    /// Only asks whether it is there. Not every row that can be seen can be changed, too.
    public var look: String? { kind == .new ? nil : "select from \(table.exact.sql) where \(key)" }
    /// The columns to hear about afterwards: the server can make something else of a value, or fill in more. And what a row was like when it went.
    public var told: [String] { kind == .gone ? checked : facts.columns.map(\.name).filter { kind == .new || row.keys.contains($0) } }
    /// Asks for the same columns once everything is done. `stored`: what has been heard about them so far. A trigger can have gone on changing the row since.
    public func final(_ stored: [String: String?]) -> String? {
        guard kind != .gone, let key = facts.key(of: row.merging(stored) { $1 }) else { return nil }
        return "select \(told.map(sqlName).joined(separator: ", ")) from \(table.exact.sql) where \(key)"
    }

    /// What of it the server has left as it was, because of a trigger or because it comes to the same. `stored` is the row as it is now.
    public func left(_ stored: [String: String?]) -> [String] { kind == .values ? values.map(\.column).filter { same(stored[$0] ?? nil, row[$0] ?? nil) } : [] }
    /// The way back. `stored` is the row as it is now. Nil when there is none, or nothing to take back.
    public func reverse(stored: [String: String?]) -> RowChange? {
        switch kind {
        case .gone: return nil
        case .new: return RowChange(table, facts, row: stored, kind: .gone)
        // It was written over whatever was there, so nobody knows what that was.
        case .values: guard ignored.isEmpty else { return nil }; var c = RowChange(table, facts, row: row.merging(stored) { $1 }); for v in values { c?.set(v.column, to: row[v.column] ?? nil) }; return c?.isEmpty == false ? c : nil
        }
    }

    // MARK: Read from SQL

    /// The same row, with what someone has written about it instead. Nil when there is something in it that can't be known, or not be checked, or only be refused.
    func rewritten(_ w: WrittenChange) -> RowChange? {
        guard w.isPlain else { return nil }
        var new = self; new.values = []
        switch w.verb {
        case .delete: if kind != .gone { new.kind = .gone; new.unhear() }
        case .update:
            new.kind = .values
            for (n, v) in w.values {
                guard row.keys.contains(n), facts[n]?.isGenerated == false, new[n] == nil, let value = facts.read(v, for: n) else { return nil }
                new.values.append(Value(n, value)); if !(self[n].map { same($0, value) } ?? false) { new.heard.remove(n); new.ignored.remove(n) }
            }
        case .insert:
            new.row = [:]
            for (n, v) in w.values { guard facts[n] != nil, new.row[n] == nil else { return nil }; if v == .standard { continue }; guard facts[n]?.isGenerated == false, let value = facts.read(v, for: n) else { return nil }; new.row.updateValue(value, forKey: n) }
        }
        return new
    }
    /// How many of its values stand there, too.
    func likeness(to w: WrittenChange) -> Int { w.values.count { n, v in if case let mine?? = row[n], case let theirs?? = facts.read(v, for: n) { same(mine, theirs) } else { false } } }
    /// What of this a statement takes the place of.
    func replaced(by w: WrittenChange) -> RowChange? { kind == .values && w.verb == .update ? only { n in w.values.contains { $0.column == n } } : self }
}

extension TableFacts {
    /// What is written stands for this in the column. Nil when that depends on more than what is written.
    func read(_ value: WrittenChange.Value, for name: String) -> String?? {
        guard let c = self[name] else { return nil }
        switch value {
        case .null: return .some(nil)
        // For anything but a text, an empty one is a mistake that only the server can explain. In a cell, it means null.
        case .text(let t): return t.isEmpty && written(t, for: name) == "null" ? nil : .some(t)
        case .number(let n): return c.kind == .number ? .some(n) : nil
        case .flag(let b): return c.kind == .flag ? .some(b ? "t" : "f") : nil
        case .standard, .other: return nil
        }
    }
}

/// A change to one row, as far as it can be read from a statement.
struct WrittenChange {
    enum Verb { case update, delete, insert }
    /// `standard`: what the table has for it by itself. `other`: something that has to be worked out.
    enum Value: Equatable { case null, text(String), number(String), flag(Bool), standard, other }
    let verb: Verb
    private(set) var schema: String?, table: String
    private(set) var values: [(column: String, value: Value)] = []
    /// What the row has to have in it. Nil when it isn't as simple as that.
    private(set) var key: [(column: String, value: Value)]?
    /// There is nothing else in it.
    private(set) var isPlain = true

    init?(_ s: SQLStatement) {
        let w = s.words; var i = 0
        func word(_ t: String) -> Bool { guard w.indices.contains(i), w[i].kind == .word || w[i].kind == .keyword, w[i].value == t else { return false }; i += 1; return true }
        func sign(_ t: String) -> Bool { guard w.indices.contains(i), w[i].kind == .symbol, w[i].value == t else { return false }; i += 1; return true }
        func name() -> String? { guard w.indices.contains(i), [.word, .name, .keyword].contains(w[i].kind) else { return nil }; i += 1; return w[i - 1].value }
        /// Everything up to the next of these outside of all brackets.
        func value(upTo ends: Set<String>) -> Value {
            let first = i; var depth = 0
            while i < w.count { let t = w[i]; if t.kind == .symbol || t.kind == .word || t.kind == .keyword { if depth == 0, ends.contains(t.value) { break }; if t.value == "(" || t.value == "[" { depth += 1 } else if t.value == ")" || t.value == "]" { depth -= 1 } }; i += 1 }
            let all = w[first..<i]; guard let one = all.first else { return .other }
            if all.count == 2, one.kind == .symbol, one.value == "-", let n = all.last, n.kind == .number, isNumber(n.value) { return .number("-" + n.value) }
            guard all.count == 1 else { return .other }
            switch one.kind {
            case .text: return unquoted(one.value).map(Value.text) ?? .other
            case .number: return isNumber(one.value) ? .number(one.value) : .other
            case .word, .keyword: return switch one.value { case "null": .null; case "true": .flag(true); case "false": .flag(false); case "default": .standard; default: .other }
            default: return .other
            }
        }
        if word("update") { verb = .update } else if word("delete"), word("from") { verb = .delete } else if word("insert"), word("into") { verb = .insert } else { return nil }
        guard !word("only"), let first = name() else { return nil }
        table = first; if sign(".") { guard let second = name() else { return nil }; schema = first; table = second }
        if verb == .insert {
            // It adds something to this table, however it is written.
            isPlain = false; guard sign("(") else { return }
            var names: [String] = []; repeat { guard let n = name() else { return }; names.append(n) } while sign(",")
            guard sign(")"), word("values"), sign("(") else { return }
            repeat { let v = value(upTo: [",", ")"]); guard values.count < names.count else { return }; values.append((names[values.count], v)) } while sign(",")
            guard sign(")"), values.count == names.count else { return }
        } else {
            if verb == .update { guard word("set") else { return nil }; repeat { guard let n = name(), sign("=") else { return nil }; values.append((n, value(upTo: [",", "where", "from", "returning"]))) } while sign(",") }
            guard word("where") else { return nil }
            var all: [(String, Value)] = []
            repeat { guard let n = name(), sign("=") else { return nil }; all.append((n, value(upTo: ["and", "or", "returning"]))) } while word("and")
            if i == w.count || w[i].value == "returning" { key = all } else { return nil }
        }
        // Whatever comes after that is something else again.
        isPlain = i == w.count && !values.contains { $0.value == .other }
    }

    func isAbout(_ t: Relation) -> Bool { table == t.name && (schema.map { $0 == t.schema } ?? t.isVisible) }
    /// The row it is about. Nil when it isn't said plainly which one that is.
    func row(of t: Relation, _ f: TableFacts) -> RowChange.ID? {
        guard verb != .insert, isAbout(t), let key, key.count == f.identity.count else { return nil }
        var values: [Exact] = []
        for n in f.identity { guard let k = key.first(where: { $0.column == n }), case let v?? = f.read(k.value, for: n) else { return nil }; values.append(Exact(v)) }
        return .row(t.id, values)
    }
}
