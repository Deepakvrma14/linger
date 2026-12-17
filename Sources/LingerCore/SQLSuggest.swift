import Foundation

public struct SQLSuggestion: Equatable, Sendable {
    public enum Kind: Sendable { case table, view, column, value, word }
    public var text: String, detail: String, kind: Kind
}

/// What could stand at the cursor, and the part of the text it would replace.
public struct SQLSuggestions: Equatable, Sendable {
    public var range = 0..<0
    public var list: [SQLSuggestion] = []
    public init() {}
}

/// Knows the tables and columns of a database, and where in a statement each belongs.
public struct SQLSuggester: Sendable {
    private let catalog: Catalog, columns: [UInt32: [String]], facts: [UInt32: TableFacts], recent: [TableName]
    public init(catalog: Catalog, columns: [UInt32: [String]], facts: [UInt32: TableFacts], recent: [TableName]) { self.catalog = catalog; self.columns = columns; self.facts = facts; self.recent = recent }

    private static let most = 8
    private static let language = ["select", "from", "where", "and", "or", "order by", "group by", "limit", "join", "left join", "on", "not", "in", "is null", "is not null", "like", "ilike", "between", "exists", "having", "distinct", "desc", "asc", "nulls last", "offset", "as", "with", "union all", "insert into", "values", "update", "set", "delete from", "returning", "case when", "then", "else", "end", "true", "false", "null", "not null", "explain analyze", "begin", "commit", "rollback",
                                   "count(*)", "sum(", "avg(", "min(", "max(", "coalesce(", "now()", "interval '", "lower(", "date_trunc('", "jsonb_pretty("]

    public func suggest(_ sql: SQLText, at cursor: Int) -> SQLSuggestions {
        var out = SQLSuggestions(); out.range = cursor..<cursor
        // Only the statement the cursor is in.
        let all = sql.tokens, before = all.filter { $0.range.upperBound <= cursor }, start = before.last { $0.kind == .symbol && $0.value == ";" }?.range.upperBound ?? 0, end = all.first { $0.range.lowerBound >= cursor && $0.kind == .symbol && $0.value == ";" }?.range.lowerBound ?? .max
        let words = all.filter { $0.range.lowerBound >= start && $0.range.upperBound <= end && $0.kind != .space }
        let here = words.last { $0.range.lowerBound < cursor && $0.range.upperBound >= cursor && ($0.kind != .symbol && $0.kind != .number) }
        if here?.kind == .comment || words.contains(where: { $0.kind == .comment && $0.range.contains(cursor) }) { return out }
        let earlier = words.filter { $0.range.upperBound <= (here?.range.lowerBound ?? cursor) && $0.kind != .comment }, last = earlier.last
        let tables = scope(words.filter { $0.kind != .comment && $0.range != here?.range })

        if let here, here.kind == .text {
            guard let column = compared(earlier), let found = tables.lazy.compactMap({ facts[$0.table.id]?[column] }).first, !found.values.isEmpty else { return out }
            let typed = sql[here.range.lowerBound..<cursor].drop { $0 == "'" }.lowercased()
            out.range = here.range; out.list = found.values.filter { $0.lowercased().hasPrefix(typed) && !(typed == $0.lowercased() && here.range.upperBound > cursor) }.prefix(Self.most).map { SQLSuggestion(text: sqlText($0), detail: "", kind: .value) }
            return out
        }
        let typed = here.map { sql[$0.range.lowerBound..<cursor] } ?? "", letters = typed.drop { $0 == "\"" }.lowercased()
        if let here { out.range = here.range }

        // Behind a dot: the columns of that table, or the tables of that schema.
        if last?.kind == .symbol, last?.value == "." {
            let owner = earlier.dropLast().last?.value ?? ""
            if let t = tables.first(where: { $0.alias == owner }) { out.list = ranked((columns[t.table.id] ?? []).map { SQLSuggestion(text: sqlName($0), detail: type($0, of: t.table), kind: .column) }, by: letters, isInOrder: true) }
            else { out.list = ranked(catalog.relations.filter { $0.schema == owner }.map { SQLSuggestion(text: sqlName($0.name), detail: detail($0), kind: $0.isView ? .view : .table) }, by: letters) }
            return whole(out, typed)
        }

        let isAtTable = wantsTable(earlier)
        guard !letters.isEmpty || isAtTable else { return out }
        if isAtTable {
            let order = catalog.relations.sorted { a, b in
                let x = recent.firstIndex(of: a.tableName) ?? .max, y = recent.firstIndex(of: b.tableName) ?? .max
                return x != y ? x < y : a.isVisible != b.isVisible ? a.isVisible : a.rows ?? -1 != b.rows ?? -1 ? a.rows ?? -1 > b.rows ?? -1 : a.name < b.name
            }
            let all = order.map { SQLSuggestion(text: $0.sql, detail: detail($0), kind: $0.isView ? .view : .table) }, quoted = all.filter { $0.text.contains("\"") }
            // Someone who begins with a quote means a name that needs one.
            out.list = ranked(typed.hasPrefix("\"") && !quoted.isEmpty ? quoted : all, by: letters)
            return whole(out, typed)
        }
        var list: [SQLSuggestion] = []
        let isBehindValue = last.map { $0.kind == .number || $0.kind == .text || $0.kind == .name || $0.kind == .word || $0.value == ")" || ["null", "true", "false", "is"].contains($0.value) } ?? true
        if !isBehindValue {
            let names = tables.flatMap { t in (columns[t.table.id] ?? []).map { (t, $0) } }, count = Dictionary(names.map { ($0.1, 1) }, uniquingKeysWith: +)
            list = ranked(names.map { t, n in SQLSuggestion(text: count[n]! > 1 ? sqlName(t.alias) + "." + sqlName(n) : sqlName(n), detail: tables.count > 1 ? t.table.name : type(n, of: t.table), kind: .column) }, by: letters)
        }
        // Right behind a table there is nothing yet to join with "and" or "or".
        let isAmongTables = earlier.last { $0.kind == .keyword && ["from", "join", "on", "where", "having", "select", "set", "update"].contains($0.value) }.map { ["from", "join", "update"].contains($0.value) } ?? false
        let isShouting = typed.contains { $0.isLetter } && typed == typed.uppercased()
        func fits(_ w: String) -> Bool {
            guard w.hasPrefix(letters) else { return false }
            if w == "distinct", last?.value != "select", last?.value != "(" { return false }
            if isAmongTables, ["and", "or", "in", "is null", "is not null", "like", "ilike", "between", "desc", "asc", "nulls last", "then", "else", "end", "not"].contains(w), !earlier.contains(where: { $0.kind == .keyword && $0.value == "order" }) { return false }
            if isBehindValue { return !earlier.isEmpty ? !["select", "insert into", "update", "delete from", "with", "explain analyze", "begin", "commit", "rollback", "not null", "true", "false", "null", "case when"].contains(w) && !w.contains("(") : ["select", "insert into", "update", "delete from", "with", "explain analyze", "begin", "commit", "rollback"].contains(w) }
            return ["select", "not", "exists", "distinct", "case when", "true", "false", "null", "now()", "interval '", "from"].contains(w) || w.contains("(")
        }
        list += (last?.value == "is" ? ["null", "not null", "true", "false", "distinct from", "not distinct from"].filter { $0.hasPrefix(letters) } : Self.language.filter(fits)).map { SQLSuggestion(text: isShouting ? $0.uppercased() : $0, detail: "", kind: .word) }
        out.list = Array(list.prefix(Self.most))
        return whole(out, typed)
    }

    /// Nothing to say when it is there in full already.
    private func whole(_ s: SQLSuggestions, _ typed: String) -> SQLSuggestions { var s = s; if s.list.contains(where: { $0.text.lowercased() == typed.lowercased() }) { s.list = [] }; return s }

    private func type(_ column: String, of t: Relation) -> String { facts[t.id]?[column].map { shortType($0.type) } ?? "" }
    private func detail(_ r: Relation) -> String { r.kind == .view ? "view" : r.rows.map { shortCount($0) + ($0 == 1 ? " row" : " rows") } ?? "" }

    /// First what begins like this, then what has a part that does.
    private func ranked(_ all: [SQLSuggestion], by letters: String, isInOrder: Bool = false) -> [SQLSuggestion] {
        guard !letters.isEmpty else { return Array(all.prefix(isInOrder ? 40 : Self.most)) }
        func name(_ s: SQLSuggestion) -> String { s.text.replacingOccurrences(of: "\"", with: "").lowercased() }
        let first = all.filter { name($0).hasPrefix(letters) || name($0).split(separator: ".").last!.hasPrefix(letters) }
        let second = all.filter { s in !first.contains(s) && name(s).split(whereSeparator: { "_. -".contains($0) }).dropFirst().contains { $0.hasPrefix(letters) } }
        return Array((first + second).prefix(Self.most))
    }

    private func wantsTable(_ earlier: [SQLToken]) -> Bool {
        guard let last = earlier.last else { return false }
        if last.kind == .keyword, ["from", "join", "into", "update", "table", "only", "truncate"].contains(last.value) { return !(last.value == "update" && earlier.dropLast().last?.value == "for") }
        guard last.kind == .symbol, last.value == "," else { return false }
        // In a list of tables: back over names and commas to "from".
        for t in earlier.dropLast().reversed() { if t.kind == .keyword, t.value == "from" { return true }; if t.kind != .word, t.kind != .name, t.value != ",", t.value != ".", t.value != "as" { return false } }
        return false
    }

    private struct InScope { var table: Relation, alias: String }
    /// All tables of the statement and what they are called in it.
    private func scope(_ words: [SQLToken]) -> [InScope] {
        var all: [InScope] = [], i = 0, isInList = false
        func isName(_ j: Int) -> Bool { words.indices.contains(j) && (words[j].kind == .word || words[j].kind == .name) }
        while i < words.count {
            let w = words[i]
            if w.kind == .keyword { isInList = ["from", "join", "into", "update"].contains(w.value) }
            let isStart = w.kind == .keyword && isInList || isInList && w.value == ","
            i += 1
            guard isStart else { continue }
            if i < words.count, words[i].value == "only" { i += 1 }
            guard isName(i) else { continue }
            var schema: String?, name = words[i].value; i += 1
            if i < words.count, words[i].value == ".", isName(i + 1) { schema = name; name = words[i + 1].value; i += 2 }
            guard let t = catalog.find(schema: schema, name: name) else { continue }
            var alias = name
            if i < words.count, words[i].value == "as", isName(i + 1) { alias = words[i + 1].value; i += 2 } else if isName(i) { alias = words[i].value; i += 1 }
            all.append(InScope(table: t, alias: alias))
        }
        return all
    }

    /// The column a text is compared with, in `status = '…` or `status in ('a', '…`.
    private func compared(_ earlier: [SQLToken]) -> String? {
        var rest = earlier[...]
        while let t = rest.last, t.kind == .text || t.value == "," || t.value == "(" { rest.removeLast() }
        guard let o = rest.popLast(), ["=", "<>", "!=", "in", "from"].contains(o.value) else { return nil }
        if o.value == "from" { guard rest.suffix(2).map(\.value) == ["is", "distinct"] else { return nil }; rest = rest.dropLast(2) } else if o.value == "in", rest.last?.value == "not" { rest.removeLast() }
        return rest.last.flatMap { $0.kind == .word || $0.kind == .name || $0.kind == .keyword ? $0.value : nil }
    }
}
