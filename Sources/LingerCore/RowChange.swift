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

    /// Nil when there is no way to tell this row from others.
    public init?(_ table: Relation, _ facts: TableFacts, row: [String: String?], kind: Kind = .values) {
        guard kind == .new || facts.key(of: row) != nil else { return nil }
        self.table = table; self.facts = facts; self.row = row; self.kind = kind
    }

    /// What the column will have in it. Nothing when it stays as it is.
    public subscript(column: String) -> String?? { values.first { $0.column == column }.map(\.value) }
    public mutating func set(_ column: String, to value: String?) {
        kind = .values
        if row[column] ?? nil == value { values.removeAll { $0.column == column } } else if let i = values.firstIndex(where: { $0.column == column }) { values[i].value = value } else { values.append(Value(column, value)) }
    }
    public mutating func remove() { kind = .gone; values = [] }
    /// It is all as it was.
    public var isEmpty: Bool { kind == .values && values.isEmpty }
    /// How many things are different.
    public var count: Int { kind == .values ? values.count : 1 }
    /// Whether a row on screen is the one this is about.
    public func fits(_ other: [String: String?]) -> Bool { kind != .new && facts.identity.allSatisfy { n in if case let v?? = other[n] { v == row[n] ?? nil } else { false } } }

    // MARK: In SQL

    private var key: String { facts.key(of: row) ?? "false" }
    public var sql: String {
        switch kind {
        case .values: "update \(table.sql) set \(values.map { "\(sqlName($0.column)) = \(facts.written($0.value, for: $0.column))" }.joined(separator: ", ")) where \(key)"
        case .gone: facts.delete(row, in: table) ?? ""
        case .new: facts.insert(row, in: table)
        }
    }
    /// Asks for what is there now, and keeps everyone else from changing it until this is done.
    public var check: String? { kind == .values ? "select \(values.map { sqlName($0.column) }.joined(separator: ", ")) from \(table.sql) where \(key) for no key update" : nil }
    public var expected: [String?] { kind == .values ? values.map { row[$0.column] ?? nil } : [] }
    /// The columns to hear about afterwards: the server can make something else of a value, or fill in more.
    public var told: [String] { kind == .gone ? [] : facts.columns.map(\.name).filter { kind == .new || row.keys.contains($0) } }

    /// The way back. `stored` is the row as it is now. Nil when there is none, or nothing to take back.
    public func reverse(stored: [String: String?]) -> RowChange? {
        switch kind {
        case .gone: return nil
        case .new: return RowChange(table, facts, row: stored, kind: .gone)
        case .values: var c = RowChange(table, facts, row: row.merging(stored) { $1 }); for v in values { c?.set(v.column, to: row[v.column] ?? nil) }; return c?.isEmpty == false ? c : nil
        }
    }
}
