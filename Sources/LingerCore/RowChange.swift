import Foundation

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
    /// Someone has heard that the row has changed meanwhile, and wants it gone all the same.
    public var isSure = false
    /// Two new rows can be the same in everything, and are still two.
    private let mark: UUID?

    /// The row it is about, however far it has been changed.
    public enum ID: Hashable, Sendable { case row(UInt32, [String?]), new(UUID) }
    public var id: ID { mark.map(ID.new) ?? .row(table.id, facts.identity.map { row[$0] ?? nil }) }

    /// Nil when there is no way to tell this row from others.
    public init?(_ table: Relation, _ facts: TableFacts, row: [String: String?], kind: Kind = .values) {
        guard kind == .new || facts.key(of: row) != nil else { return nil }
        self.table = table; self.facts = facts; self.row = row; self.kind = kind; mark = kind == .new ? UUID() : nil
    }

    /// What the column will have in it. Nothing when it stays as it is.
    public subscript(column: String) -> String?? { values.first { $0.column == column }.map(\.value) }
    public mutating func set(_ column: String, to value: String?) {
        kind = .values
        if row[column] ?? nil == value { values.removeAll { $0.column == column } } else if let i = values.firstIndex(where: { $0.column == column }) { values[i].value = value } else { values.append(Value(column, value)) }
    }
    /// It stays as it is, whatever that is.
    public mutating func leave(_ column: String) { values.removeAll { $0.column == column } }
    /// It is all as it was.
    public var isEmpty: Bool { kind == .values && values.isEmpty }
    /// How many things are different.
    public var count: Int { kind == .values ? values.count : 1 }
    /// Whether a row on screen is the one this is about.
    public func fits(_ other: [String: String?]) -> Bool { kind != .new && facts.identity.allSatisfy { n in if case let v?? = other[n] { v == row[n] ?? nil } else { false } } }

    // MARK: Together with others

    /// Both would do the same.
    func isLike(_ other: RowChange) -> Bool { kind == other.kind && values.count == other.values.count && values.allSatisfy { other[$0.column] == .some($0.value) } }
    /// What is left of it once another change to the same row has been saved. `stored`: the row as it is by now.
    func after(_ saved: RowChange, _ stored: [String: String?]) -> RowChange? {
        guard saved.kind == .values else { return nil }
        var new = self
        // Someone else can have changed a value that still waits here. That has to be noticed when its turn comes.
        for (n, v) in stored where self[n] == nil || saved[n] != nil { new.row[n] = v }
        for v in values where saved[v.column] != nil { if saved[v.column] == .some(v.value) { new.leave(v.column) } else { new.set(v.column, to: v.value) } }
        return new.isEmpty ? nil : new
    }
    /// What of it wasn't in there.
    func without(_ saved: RowChange, _ stored: [String: String?]) -> RowChange? {
        guard saved.kind == .values, kind == .values else { return nil }
        var new = self; for v in saved.values { new.leave(v.column) }
        for (n, v) in stored where new[n] == nil { new.row[n] = v }
        return new.isEmpty ? nil : new
    }
    /// The same, leaving what someone else has made of it.
    func leaving(_ theirs: [String: String?]) -> RowChange? {
        var new = self; for (n, v) in theirs { new.leave(n); new.row[n] = v }
        return new.isEmpty ? nil : new
    }
    /// Whether someone's own statement is about the same row, or adds one to the same table.
    func isReplaced(by text: String) -> Bool {
        guard kind != .new else { return text.hasPrefix("insert into \(table.sql) ") }
        let end = " where " + key
        return (text.hasPrefix("update \(table.sql) ") || text.hasPrefix("delete from \(table.sql) ")) && (text.hasSuffix(end) || text.contains(end + " returning "))
    }

    // MARK: In SQL

    private var key: String { facts.key(of: row) ?? "false" }
    /// As it stands in the line.
    public var sql: String { written(table) }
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
    public var checked: [String] { switch kind { case .values: values.map(\.column); case .gone: isSure ? [] : facts.columns.map(\.name).filter(row.keys.contains); case .new: [] } }
    /// Asks for what is there now.
    public var check: String? { kind == .new ? nil : "select \(checked.isEmpty ? "" : checked.map(sqlName).joined(separator: ", ") + " ")from \(table.exact.sql) where \(key)" }
    /// At the end of that, it keeps everyone else from changing the row until this is done.
    public var hold: String { switch kind { case .values: "for no key update"; case .gone: "for update"; case .new: "" } }
    public var expected: [String?] { checked.map { row[$0] ?? nil } }
    /// Only asks whether it is there. Not every row that can be seen can be changed, too.
    public var look: String? { kind == .new ? nil : "select from \(table.exact.sql) where \(key)" }
    /// The columns to hear about afterwards: the server can make something else of a value, or fill in more. And what a row was like when it went.
    public var told: [String] { kind == .gone ? checked : facts.columns.map(\.name).filter { kind == .new || row.keys.contains($0) } }

    /// The way back. `stored` is the row as it is now. Nil when there is none, or nothing to take back.
    public func reverse(stored: [String: String?]) -> RowChange? {
        switch kind {
        case .gone: return nil
        case .new: return RowChange(table, facts, row: stored, kind: .gone)
        case .values: var c = RowChange(table, facts, row: row.merging(stored) { $1 }); for v in values { c?.set(v.column, to: row[v.column] ?? nil) }; return c?.isEmpty == false ? c : nil
        }
    }
}
