import Foundation

/// One thing the rows have to fulfil.
public enum Condition: Codable, Hashable, Sendable {
    public enum Test: String, Codable, Sendable, CaseIterable { case `is`, isNot, contains, lacks, begins, more, less, atLeast, atMost, isNull, isNotNull }
    case test(String, Test, String = "")
    /// In SQL, as someone wrote it.
    case sql(String)

    /// For people: "created_at", "after", "2026-01-01".
    public func words(_ facts: TableFacts?) -> (column: String, test: String, value: String) {
        guard case .test(let column, let test, let value) = self else { if case .sql(let text) = self { return ("", "", text) }; return ("", "", "") }
        let kind = facts?[column]?.kind, isDate = kind == .moment || kind == .day || kind == .time
        return (column, Self.words(test, isDate: isDate), test == .isNull || test == .isNotNull ? "" : value.isEmpty ? "empty text" : value)
    }
    public static func words(_ test: Test, isDate: Bool) -> String {
        switch test {
        case .is: "is"
        case .isNot: "is not"
        case .contains: "contains"
        case .lacks: "doesn’t contain"
        case .begins: "begins with"
        case .more: isDate ? "after" : "over"
        case .less: isDate ? "before" : "under"
        case .atLeast: isDate ? "from" : "at least"
        case .atMost: isDate ? "until" : "at most"
        case .isNull: "is null"
        case .isNotNull: "is not null"
        }
    }

    /// What someone means by a day: all of it. For a column that also holds the time, "until the 17th" ends with the 17th.
    public static func meant(_ column: String, _ test: Test, _ value: String, _ facts: TableFacts?) -> [Condition] {
        guard facts?[column]?.kind == .moment, value.count == 10, let next = dayAfter(value) else { return [.test(column, test, value)] }
        switch test {
        case .is: return [.test(column, .atLeast, value), .test(column, .less, next)]
        case .more: return [.test(column, .atLeast, next)]
        case .atMost: return [.test(column, .less, next)]
        default: return [.test(column, test, value)]
        }
    }

    func sql(_ facts: TableFacts?) -> String {
        switch self {
        case .sql(let text): return SQLText(text).hasTopLevelOr ? "(\(text))" : text
        case .test(let name, let test, let value):
            let column = facts?[name], n = sqlName(name), isText = column?.kind == .text, isRequired = column?.isRequired ?? false
            // json, unlike jsonb, can't be compared.
            let plain = column?.type == "json" ? n + "::text" : n, searched = isText ? n : n + "::text"
            let written = column?.type == "json" ? sqlText(value) : value.isEmpty ? "''" : facts?.written(value, for: name) ?? sqlText(value)
            switch test {
            case .is: return "\(plain) = \(written)"
            case .isNot: return isRequired ? "\(plain) <> \(written)" : "\(plain) is distinct from \(written)"
            case .contains: return "\(searched) ilike \(sqlText("%" + Self.escaped(value) + "%"))"
            case .lacks: let like = sqlText("%" + Self.escaped(value) + "%"); return isRequired ? "\(searched) not ilike \(like)" : "(\(searched) ilike \(like)) is not true"
            case .begins: return "\(searched) ilike \(sqlText(Self.escaped(value) + "%"))"
            case .more: return "\(n) > \(written)"
            case .less: return "\(n) < \(written)"
            case .atLeast: return "\(n) >= \(written)"
            case .atMost: return "\(n) <= \(written)"
            case .isNull: return "\(n) is null"
            case .isNotNull: return "\(n) is not null"
            }
        }
    }

    static func escaped(_ s: String) -> String { signs(of: s).reduce(into: "") { if "\\%_".contains($1) { $0.append("\\") }; $0.append($1) } }
    /// The words inside a pattern, when it only has signs for "anything" at its ends.
    fileprivate static func unescaped(_ pattern: String) -> (text: String, isOpenAtStart: Bool, isOpenAtEnd: Bool)? {
        var out = "", rest = signs(of: pattern)[...], start = false, end = false
        if rest.first == "%" { start = true; rest.removeFirst() }
        while let c = rest.popFirst() {
            if c == "\\" { guard let next = rest.popFirst() else { return nil }; out.append(next) } else if c == "_" { return nil } else if c == "%" { guard rest.isEmpty else { return nil }; end = true } else { out.append(c) }
        }
        return (out, start, end)
    }
}

/// The day after the one a moment is in, as the server writes it.
public func dayAfter(_ moment: String) -> String? {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
    return f.date(from: String(moment.prefix(10))).map { f.string(from: $0.addingTimeInterval(86400)) }
}

/// What someone sees of a table: which rows, and in which order. The grid shows it, and the line above it is the same thing as SQL.
public struct Look: Codable, Hashable, Sendable {
    public struct Order: Codable, Hashable, Sendable {
        public var column: String, isDown: Bool, nullsLast: Bool
        public init(_ column: String, isDown: Bool = false, nullsLast: Bool = false) { self.column = column; self.isDown = isDown; self.nullsLast = nullsLast }
        var sql: String { sqlName(column) + (isDown ? " desc" : "") + (nullsLast ? " nulls last" : "") }
    }
    public var table: TableName
    public var conditions: [Condition]
    /// Words that can be in any column.
    public var search: String
    public var order: [Order]
    public var limit: Int?

    public init(table: TableName, conditions: [Condition] = [], search: String = "", order: [Order] = [], limit: Int? = nil) { self.table = table; self.conditions = conditions; self.search = search; self.order = order; self.limit = limit }

    // MARK: To SQL

    /// Inside a whole row, the server writes these two signs twice.
    private static func searched(_ words: String, in t: Relation) -> String {
        let written = words.replacingOccurrences(of: "\\", with: "\\\\", options: .literal).replacingOccurrences(of: "\"", with: "\"\"", options: .literal)
        return "(\(sqlName(t.name)).*)::text ilike \(sqlText("%" + Condition.escaped(written) + "%"))"
    }
    private func rows(_ t: Relation, _ facts: TableFacts?) -> String {
        let all = conditions.map { $0.sql(facts) } + (search.isEmpty ? [] : [Self.searched(search, in: t)])
        return "from \(t.sql)" + (all.isEmpty ? "" : " where " + all.joined(separator: " and "))
    }
    private static func sorted(_ order: [Order]) -> String { order.isEmpty ? "" : " order by " + order.map(\.sql).joined(separator: ", ") }

    /// The statement as people would write it. Nil when there is no such table here.
    public func sql(in catalog: Catalog, _ facts: TableFacts?) -> String? { catalog[table].map { "select * \(rows($0, facts))\(Self.sorted(order))" + (limit.map { " limit \($0)" } ?? "") } }

    /// The same for some of the rows. Rows that are equal in the chosen order get a lasting one, so that none is missed or comes twice.
    public func page(in catalog: Catalog, _ facts: TableFacts?, from start: Int, count: Int) -> String? {
        guard let t = catalog[table] else { return nil }
        var order = order
        if order.isEmpty || catalog.version >= 130000, let facts { let isDown = order.last?.isDown ?? false; for c in facts.identity where !order.contains(where: { $0.column == c }) { order.append(Order(c, isDown: isDown)) } }
        let count = limit.map { min(count, max(0, $0 - start)) } ?? count
        return "select * \(rows(t, facts))\(Self.sorted(order)) limit \(count)" + (start > 0 ? " offset \(start)" : "")
    }
    public func count(in catalog: Catalog, _ facts: TableFacts?) -> String? { catalog[table].map { "select count(*) \(rows($0, facts))" } }

    // MARK: How a table opens

    private static let dates: Set<String> = ["createdat", "created", "createdon", "createddate", "createdtime", "creationdate", "creationtime", "datecreated", "insertedat", "inserted", "insertedon", "timestamp", "loggedat", "occurredat", "eventtime", "ts"]
    /// Below this, any order is quick.
    static let small = 50_000.0

    /// The newest first, as far as that is quick to find out.
    public static func opening(_ t: Relation, _ facts: TableFacts) -> Look {
        var look = Look(table: t.tableName)
        guard t.kind != .view, t.kind != .foreign else { return look }
        let isSmall = (t.rows ?? 0) <= small
        if let c = facts.columns.first(where: { ($0.kind == .moment || $0.kind == .day) && dates.contains($0.name.lowercased().replacingOccurrences(of: "_", with: "")) && (isSmall || facts.isIndexed($0.name)) }) {
            look.order = [down(c.name, t, facts)]
        } else if facts.primaryKey.count == 1 { look.order = [Order(facts.primaryKey[0], isDown: true)] }
        return look
    }

    private static func down(_ c: String, _ t: Relation, _ facts: TableFacts) -> Order { Order(c, isDown: true, nullsLast: (t.rows ?? 0) <= small && facts[c]?.isRequired == false && !facts.isIndexed(c)) }

    /// A click on the name of a column: up, down, and then as the table opened.
    public mutating func sort(by column: String, _ t: Relation, _ facts: TableFacts) {
        let first = order.first
        if first?.column != column { order = [Order(column)]; return }
        if first?.isDown == false { order = [Self.down(column, t, facts)]; return }
        let opening = Self.opening(t, facts).order
        order = opening == order ? [Order(column)] : opening
    }

    // MARK: From SQL

    /// Understands `select * from …` with conditions and an order. Anything else is a statement of its own, and that is fine.
    /// With `facts`, it only says yes when showing it runs what was typed: no column is left out because it isn't known, and nothing means a little more or less than before.
    public init?(reading s: SQLStatement, in catalog: Catalog, _ facts: TableFacts? = nil) {
        let w = s.words; var i = 0
        guard !w.contains(where: { $0.kind == .symbol && $0.value == ";" }) else { return nil }
        func isWord(_ text: String, at j: Int? = nil) -> Bool { let j = j ?? i; return w.indices.contains(j) && w[j].kind != .name && w[j].kind != .text && w[j].value == text }
        func take(_ text: String) -> Bool { if isWord(text) { i += 1; return true }; return false }
        func name() -> String? { guard w.indices.contains(i), w[i].isName else { return nil }; i += 1; return w[i - 1].value }

        if !take("table") { guard take("select"), take("*"), take("from") else { return nil } }
        guard var n = name() else { return nil }
        var schema: String?
        if take(".") { guard let second = name() else { return nil }; schema = n; n = second }
        guard let t = catalog.find(schema: schema, name: n) else { return nil }
        self.init(table: t.tableName)
        guard !isWord("table", at: 0) || i == w.count else { return nil }

        if take("where") {
            let first = i; var depth = 0
            while i < w.count { if isWord("(") { depth += 1 } else if isWord(")") { depth -= 1 } else if depth == 0, ["order", "limit", "group", "having", "union", "intersect", "except", "offset", "fetch", "for", "window"].contains(where: { isWord($0) }) { break }; i += 1 }
            guard i > first else { return nil }
            for part in Self.parts(Array(w[first..<i])) {
                if search.isEmpty, let words = Self.search(part, t.name), Self.isSame(Self.searched(words, in: t), part) { search = words; continue }
                let c = Self.test(part, t.name); if let facts, case .test(let name, _, _)? = c, facts[name] == nil { return nil }
                conditions.append(c.flatMap { Self.isSame($0.sql(facts), part, t.name) ? $0 : nil } ?? .sql(s.text(of: part)))
            }
        }
        if take("order") {
            guard take("by") else { return nil }
            repeat {
                guard let column = name(), facts == nil || facts?[column] != nil else { return nil }
                var o = Order(column); if take("desc") { o.isDown = true } else { _ = take("asc") }
                if take("nulls") { guard take("last") else { return nil }; o.nullsLast = o.isDown }
                order.append(o)
            } while take(",")
        }
        if take("limit") { guard w.indices.contains(i), w[i].kind == .number, let n = Int(w[i].value) else { return nil }; limit = n; i += 1 }
        guard i == w.count else { return nil }
    }

    /// Whether something written here says exactly what was typed, apart from spaces and the name of the table in front.
    private static func isSame(_ written: String, _ typed: [SQLToken], _ table: String? = nil) -> Bool {
        func plain(_ t: [SQLToken]) -> [[String]] { t.map { t in t.kind == .text ? ["text", unquoted(t.value) ?? t.value] : ["", t.value == "!=" ? "<>" : t.value] } }
        var typed = typed; if let table, typed.count > 2, typed[0].isName, typed[0].value == table, typed[1].value == "." { typed.removeFirst(2) }
        while let inside = typed.withoutBrackets { typed = inside }
        return plain(SQLText(written).tokens.filter { $0.kind != .space && $0.kind != .comment }) == plain(typed)
    }

    /// Cuts at each "and" that joins whole conditions. With an "or" among them, they belong together.
    private static func parts(_ w: [SQLToken]) -> [[SQLToken]] {
        var w = w
        while let inside = w.withoutBrackets { w = inside }
        var all: [[SQLToken]] = [[]], depth = 0, isBetween = false
        for t in w {
            if t.kind == .symbol { if t.value == "(" || t.value == "[" { depth += 1 } else if t.value == ")" || t.value == "]" { depth -= 1 } }
            else if t.kind == .keyword {
                if t.value == "case" { depth += 1 } else if t.value == "end" { depth -= 1 }
                else if depth == 0 {
                    if t.value == "or" { return [w] }
                    if t.value == "between" { isBetween = true } else if t.value == "and" { if isBetween { isBetween = false } else { all.append([]); continue } }
                }
            }
            all[all.count - 1].append(t)
        }
        return all.count == 1 ? all : all.flatMap { p in var p = p; while let inside = p.withoutBrackets { p = inside }; return p.count < w.count ? (p.hasOr ? [p] : parts(p)) : [p] }
    }

    private static func literal(_ t: [SQLToken]) -> String? {
        if t.count == 2, t[0].value == "-", t[1].kind == .number { return "-" + t[1].value }
        guard t.count == 1 else { return nil }
        switch t[0].kind { case .number: return t[0].value; case .text: return unquoted(t[0].value); case .keyword where ["true", "false"].contains(t[0].value): return t[0].value; default: return nil }
    }

    private static func test(_ part: [SQLToken], _ table: String) -> Condition? {
        var p = part[...]
        if p.first?.value == "(", p.suffix(4).map(\.value) == [")", "is", "not", "true"], case .test(let c, .contains, let v)? = test(Array(p.dropFirst().dropLast(4)), table) { return .test(c, .lacks, v) }
        if p.count > 2, p.first!.isName, p.first!.value == table, p[p.startIndex + 1].value == "." { p = p.dropFirst(2) }
        guard let column = p.popFirst(), column.isName else { return nil }
        if p.count > 2, p.first!.value == "::", p[p.startIndex + 1].value == "text" { p = p.dropFirst(2) }
        let words = p.map { $0.kind == .keyword || $0.kind == .symbol || $0.kind == .word ? $0.value : "" }
        func result(_ test: Condition.Test, after n: Int) -> Condition? { literal(Array(p.dropFirst(n))).map { .test(column.value, test, $0) } }
        switch words.first {
        case "=": return result(.is, after: 1)
        case "<>", "!=": return result(.isNot, after: 1)
        case ">": return result(.more, after: 1)
        case "<": return result(.less, after: 1)
        case ">=": return result(.atLeast, after: 1)
        case "<=": return result(.atMost, after: 1)
        case "is":
            if words == ["is", "null"] { return .test(column.value, .isNull) }
            if words == ["is", "not", "null"] { return .test(column.value, .isNotNull) }
            return words.starts(with: ["is", "distinct", "from"]) ? result(.isNot, after: 3) : nil
        case "ilike", "not":
            let isNot = words.first == "not"
            guard !isNot || words.dropFirst().first == "ilike", case .test(_, _, let pattern)? = result(.is, after: isNot ? 2 : 1), p.last?.kind == .text, let x = Condition.unescaped(pattern), x.isOpenAtEnd, !x.text.isEmpty else { return nil }
            return x.isOpenAtStart ? .test(column.value, isNot ? .lacks : .contains, x.text) : isNot ? nil : .test(column.value, .begins, x.text)
        default: return nil
        }
    }

    private static func search(_ p: [SQLToken], _ table: String) -> String? {
        guard p.count == 9, p[1].isName, p[1].value == table, [0, 2, 3, 4, 5, 6, 7].map({ p[$0].value }) == ["(", ".", "*", ")", "::", "text", "ilike"], let x = unquoted(p[8].value).flatMap(Condition.unescaped), x.isOpenAtStart, x.isOpenAtEnd, !x.text.isEmpty else { return nil }
        return x.text.replacingOccurrences(of: "\"\"", with: "\"", options: .literal).replacingOccurrences(of: "\\\\", with: "\\", options: .literal)
    }
}

private extension SQLToken { var isName: Bool { kind == .name || kind == .word || kind == .keyword && !SQLText.reserved.contains(value) } }

private extension [SQLToken] {
    /// What is inside, when one pair of brackets is around everything.
    var withoutBrackets: [SQLToken]? {
        guard count > 2, first!.value == "(", first!.kind == .symbol, last!.value == ")", last!.kind == .symbol else { return nil }
        var depth = 0
        for (i, t) in enumerated() where t.kind == .symbol { if t.value == "(" { depth += 1 } else if t.value == ")" { depth -= 1; if depth == 0, i < count - 1 { return nil } } }
        return Array(dropFirst().dropLast())
    }
    var hasOr: Bool { var depth = 0; return contains { t in if t.kind == .symbol { if t.value == "(" { depth += 1 } else if t.value == ")" { depth -= 1 } } else if t.kind == .keyword { if t.value == "case" { depth += 1 } else if t.value == "end" { depth -= 1 } else if t.value == "or", depth == 0 { return true } }; return false } }
}

extension SQLText { var hasTopLevelOr: Bool { tokens.filter { $0.kind != .space && $0.kind != .comment }.hasOr } }
extension SQLStatement {
    func text(of words: [SQLToken]) -> String { guard let first = words.first, let last = words.last else { return "" }; return String(decoding: Array(text.utf16)[(first.range.lowerBound - start)..<(last.range.upperBound - start)], as: UTF16.self) }
}
