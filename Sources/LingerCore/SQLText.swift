import Foundation

/// A piece of SQL and where it stands, counted the way the Mac counts letters.
public struct SQLToken: Equatable, Sendable {
    public enum Kind: Sendable { case space, comment, text, name, word, keyword, number, parameter, symbol }
    public let kind: Kind
    public let range: Range<Int>
    /// Words in small letters, names as Postgres will look for them. Empty for spaces and comments.
    public let value: String
}

/// SQL, read the way Postgres reads it: its words, and where one statement ends.
public struct SQLText: Sendable {
    public let text: String
    public let tokens: [SQLToken]
    private let units: [UInt16]

    public init(_ text: String) { self.text = text; units = Array(text.utf16); tokens = Self.read(units) }

    public subscript(_ t: SQLToken) -> String { self[t.range] }
    public subscript(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF16.self) }

    // MARK: Words

    private static func isLetter(_ c: UInt16) -> Bool { (97...122).contains(c) || (65...90).contains(c) || c == 95 || c >= 128 && c != 160 }
    private static func isDigit(_ c: UInt16) -> Bool { (48...57).contains(c) }
    private static func isSpace(_ c: UInt16) -> Bool { c == 32 || (9...13).contains(c) || c == 160 }
    private static let operators = Set("+-*/<>=~!@#%^&|`?".utf16)

    private static func read(_ s: [UInt16]) -> [SQLToken] {
        var all: [SQLToken] = [], i = 0
        let n = s.count
        func at(_ j: Int) -> UInt16 { j < n ? s[j] : 0 }
        func string(_ r: Range<Int>) -> String { String(decoding: s[r], as: UTF16.self) }
        func add(_ kind: SQLToken.Kind, _ end: Int) {
            let range = i..<min(end, n)
            let value: String = switch kind { case .space, .comment: ""; case .word, .keyword: string(range).lowercased(); case .name: unquoted(string(range)) ?? string(range); default: string(range) }
            all.append(SQLToken(kind: kind == .word && keywords.contains(value) ? .keyword : kind, range: range, value: value)); i = range.upperBound
        }
        /// Behind the closing sign. Two of them in a row are one that belongs to the text.
        func end(from start: Int, _ quote: UInt16, escapes: Bool = false) -> Int {
            var j = start
            while j < n { if escapes, s[j] == 92 { j += 2 } else if s[j] == quote { if at(j + 1) == quote { j += 2 } else { return j + 1 } } else { j += 1 } }
            return n
        }
        while i < n {
            let c = s[i], next = at(i + 1)
            if isSpace(c) { var j = i; while j < n, isSpace(s[j]) { j += 1 }; add(.space, j) }
            else if c == 45, next == 45 { var j = i; while j < n, s[j] != 10, s[j] != 13 { j += 1 }; add(.comment, j) }
            else if c == 47, next == 42 {
                var j = i + 2, depth = 1
                while j < n, depth > 0 { if s[j] == 47, at(j + 1) == 42 { depth += 1; j += 2 } else if s[j] == 42, at(j + 1) == 47 { depth -= 1; j += 2 } else { j += 1 } }
                add(.comment, j)
            }
            else if c == 39 { add(.text, end(from: i + 1, 39)) }
            else if c == 34 { add(.name, end(from: i + 1, 34)) }
            else if next == 39, "eE".utf16.contains(c) { add(.text, end(from: i + 2, 39, escapes: true)) }
            else if next == 39, "bBxXnN".utf16.contains(c) { add(.text, end(from: i + 2, 39)) }
            else if c == 85 || c == 117, next == 38, at(i + 2) == 39 || at(i + 2) == 34 { let quote = at(i + 2); add(quote == 39 ? .text : .name, end(from: i + 3, quote)) }
            else if c == 36 {
                var j = i + 1
                if isDigit(next) { while isDigit(at(j)) { j += 1 }; add(.parameter, j); continue }
                while isLetter(at(j)) || j > i + 1 && isDigit(at(j)) { j += 1 }
                guard at(j) == 36 else { add(.symbol, i + 1); continue }
                let tag = Array(s[i...j]); var k = j + 1
                while k < n, !(s[k] == 36 && s[k...].starts(with: tag)) { k += 1 }
                add(.text, k + tag.count)
            }
            else if isDigit(c) || c == 46 && isDigit(next) {
                var j = i + 1
                while j < n, isDigit(s[j]) || isLetter(s[j]) || s[j] == 46 && at(j + 1) != 46 || (s[j] == 43 || s[j] == 45) && (s[j - 1] | 32) == 101 && isDigit(at(j + 1)) && at(i + 1) | 32 != 120 { j += 1 }
                add(.number, j)
            }
            else if isLetter(c) { var j = i; while j < n, isLetter(s[j]) || isDigit(s[j]) || s[j] == 36 { j += 1 }; add(.word, j) }
            else if c == 58 { add(.symbol, i + (next == 58 || next == 61 ? 2 : 1)) }
            else if operators.contains(c) {
                var j = i
                while j < n, operators.contains(s[j]), !(s[j] == 45 && at(j + 1) == 45), !(s[j] == 47 && at(j + 1) == 42) { j += 1 }
                // "=-1" is "=" and "-1", as Postgres has it.
                while j > i + 1, s[j - 1] == 43 || s[j - 1] == 45, !s[i..<j].contains(where: { "~!@#%^&|`?".utf16.contains($0) }) { j -= 1 }
                add(.symbol, j)
            }
            else { add(.symbol, i + 1) }
        }
        return all
    }

    /// Words that only ever belong to the language, so that a column called "name" doesn't look like one.
    static let keywords: Set<String> = reserved.union(["insert", "update", "delete", "set", "values", "by", "explain", "begin", "commit", "rollback", "truncate", "drop", "alter", "exists", "between", "cascade", "nulls", "over", "partition", "recursive", "returns", "merge", "materialized", "view", "index", "if", "replace", "start", "transaction", "savepoint", "release", "coalesce", "filter", "within", "rows", "conflict", "nothing"])
    static let reserved: Set<String> = Set("all analyse analyze and any array as asc asymmetric authorization binary both case cast check collate collation column concurrently constraint create cross current_catalog current_date current_role current_schema current_time current_timestamp current_user default deferrable desc distinct do else end except false fetch for foreign freeze from full grant group having ilike in initially inner intersect into is isnull join lateral leading left like limit localtime localtimestamp natural not notnull null offset on only or order outer overlaps placing primary references returning right select session_user similar some symmetric system_user table tablesample then to trailing true union unique user using variadic verbose when where window with".split(separator: " ").map(String.init))

    // MARK: Statements

    public var statements: [SQLStatement] {
        var all: [SQLStatement] = [], first: Int?, last = 0, words: [SQLToken] = [], depth = 0, blocks = 0
        func close() {
            if let first, !words.isEmpty { let range = tokens[first].range.lowerBound..<tokens[last].range.upperBound; all.append(SQLStatement(text: self[range], start: range.lowerBound, words: words)) }
            first = nil; words = []; depth = 0; blocks = 0
        }
        for (i, t) in tokens.enumerated() {
            if t.kind == .space { continue }
            if t.kind == .symbol {
                if t.value == "(" { depth += 1 } else if t.value == ")" { depth = max(0, depth - 1) }
                else if t.value == ";", depth == 0, blocks == 0 { close(); continue }
            }
            // The body of a function can hold whole statements.
            if t.value == "atomic", words.last?.value == "begin" { blocks = 1 } else if blocks > 0, t.kind == .keyword { if t.value == "case" { blocks += 1 } else if t.value == "end" { blocks -= 1 } }
            if first == nil { first = i }
            // A note at the end isn't part of it. One at the start can mean something to the server.
            if t.kind != .comment { last = i; words.append(t) } else if words.isEmpty { last = i }
        }
        close()
        return all
    }
}

/// One statement, without the semicolon.
public struct SQLStatement: Sendable {
    public enum Purpose: Sendable { case reads, changes, begins, ends, session }
    public let text: String
    /// Where it begins in the whole text.
    public let start: Int
    let words: [SQLToken]

    private func value(_ i: Int) -> String { words.indices.contains(i) && words[i].kind != .text && words[i].kind != .name ? words[i].value : "" }

    /// The verbs in it that do something, with how deep they stand in brackets: the last one outside of all is what the statement is.
    private var verbs: [(at: Int, verb: String)] {
        var depth = 0, all: [(Int, String)] = [], isFirst = true
        for (i, w) in words.enumerated() {
            if w.kind == .symbol { if w.value == "(" { depth += 1; isFirst = true; continue } else if w.value == ")" { depth -= 1; isFirst = depth == 0; continue } }
            if isFirst, ["insert", "update", "delete", "merge"].contains(value(i)) { all.append((i, w.value)) }
            isFirst = false
        }
        return all
    }

    public var purpose: Purpose {
        let start = words.firstIndex { $0.value != "(" } ?? 0
        switch value(start) {
        case "select", "values", "table", "with": return !verbs.isEmpty || hasInto ? .changes : .reads
        case "show": return .reads
        case "explain": return runsWhatItExplains && (explained?.purpose ?? .changes) != .reads ? .changes : .reads
        case "copy": return sendsHere ? .reads : .changes
        case "begin": return .begins
        case "start": return .begins
        case "commit", "end", "abort": return .ends
        case "rollback": return words.contains { $0.kind != .name && $0.value == "to" } ? .session : .ends
        case "savepoint", "release", "set", "reset", "discard", "listen", "unlisten", "deallocate": return .session
        default: return .changes
        }
    }

    /// `copy … to stdout`. It can also go to a file on the server, or to a program there.
    private var sendsHere: Bool { var depth = 0; for i in words.indices { if value(i) == "(" { depth += 1 } else if value(i) == ")" { depth -= 1 } else if depth == 0, value(i) == "to" { return value(i + 1) == "stdout" } }; return false }

    /// It begins one, ends one or marks a place in it, so nothing can be put around it.
    public var isAboutTransaction: Bool { ["begin", "start", "commit", "end", "abort", "rollback", "savepoint", "release"].contains(value(0)) || value(0) == "prepare" && value(1) == "transaction" || setsTransaction }
    /// `set transaction read only`, however it is written. At the end of a savepoint, the server forgets it again.
    private var setsTransaction: Bool { guard value(0) == "set" else { return false }; let i = ["local", "session"].contains(value(1)) ? 2 : 1; return value(i) == "transaction" || value(i).hasPrefix("transaction_") }

    /// What is in the tables is the same afterwards. Whoever sets something for a transaction has to do that before anything is read in it.
    public var leavesDataAlone: Bool { purpose == .begins || ["savepoint", "release"].contains(value(0)) || setsTransaction }

    /// There is a text in it that can be a date or a time, and what that means depends on what is set for the connection.
    public var canHaveDates: Bool { words.contains { w in w.kind == .text && unquoted(w.value).map { $0.range(of: "[0-9][-/.: ][0-9]", options: .regularExpression) != nil && UUID(uuidString: $0) == nil } ?? true } }

    /// Everything before it is kept for good with this one.
    public var isCommit: Bool { ["commit", "end"].contains(value(0)) || value(0) == "prepare" && value(1) == "transaction" }

    /// It is done as a whole, or not at all. The others can have kept something already when they are stopped.
    public var isAllOrNothing: Bool { !["call", "do", "vacuum", "reindex", "cluster"].contains(value(0)) && !words.contains { [.word, .keyword].contains($0.kind) && $0.value == "concurrently" } }

    /// There may be other tables afterwards, or they may look different. A function can do that too, and the end of a transaction in which it was done.
    public var canChangeTables: Bool {
        switch value(0) {
        case "insert", "update", "delete", "merge", "copy", "truncate", "begin", "start", "savepoint", "release", "explain", "show", "vacuum", "analyze", "analyse", "listen", "notify", "lock": return false
        case "select", "values", "table", "with": return verbs.isEmpty
        default: return !setsTransaction
        }
    }

    /// What it does is there as long as the connection is, and only in this one: a setting, or a table for a while.
    public var lastsWithConnection: Bool {
        switch value(0) {
        case "set": return !["local", "transaction", "constraints"].contains(value(1))
        case "reset", "discard", "listen", "unlisten", "deallocate", "load": return true
        case "prepare": return value(1) != "transaction"
        case "create": return words.prefix(3).contains { $0.kind == .word && ["temp", "temporary"].contains($0.value) }
        default: return words.indices.contains { i in ["set_config", "pg_advisory_lock", "pg_try_advisory_lock"].contains(value(i)) && value(i + 1) == "(" || value(i) == "into" && ["temp", "temporary"].contains(value(i + 1)) }
        }
    }

    /// `select … into x` makes a table.
    private var hasInto: Bool { var depth = 0; return words.contains { w in if w.value == "(" { depth += 1 } else if w.value == ")" { depth -= 1 }; return depth == 0 && w.kind == .keyword && w.value == "into" } }

    private var explained: SQLStatement? {
        var i = 1
        if value(i) == "(" { while i < words.count, value(i) != ")" { i += 1 }; i += 1 } else { while ["analyze", "analyse", "verbose"].contains(value(i)) { i += 1 } }
        return i < words.count ? SQLStatement(text: "", start: 0, words: Array(words[i...])) : nil
    }
    private var runsWhatItExplains: Bool {
        guard value(1) == "(" else { return words.dropFirst().prefix { ["analyze", "analyse", "verbose"].contains($0.value) }.contains { $0.value.hasPrefix("analy") } }
        let options = words.dropFirst(2).prefix { $0.value != ")" }
        guard let i = options.firstIndex(where: { $0.value.hasPrefix("analy") }) else { return false }
        return !["false", "off", "0"].contains(value(i + 1))
    }

    /// This table is in it at only one place, so whatever a row of the result has of it comes from one and the same row there.
    public func hasOnce(_ table: String) -> Bool {
        purpose == .reads && !words.contains { $0.kind == .keyword && $0.value == "with" } && words.indices.count { [.word, .name, .keyword].contains(words[$0].kind) && words[$0].value == table && value($0 + 1) != "." } == 1
    }

    /// What would be lost, for a statement that takes a lot at once. Nil when there is nothing to ask about.
    public var risk: String? {
        func name(_ i: Int) -> String {
            var i = i
            while ["only", "table", "if", "exists", "concurrently"].contains(value(i)) { i += 1 }
            while value(i + 1) == "." { i += 2 }
            return words.indices.contains(i) ? words[i].value : "it"
        }
        switch value(0) {
        case "truncate": return "This empties \(name(1))."
        case "drop":
            var i = 1, what: [String] = []
            while i < words.count, ["materialized", "foreign", "table", "view", "index", "schema", "database", "type", "function", "sequence", "role", "user", "extension", "trigger", "policy", "owned"].contains(value(i)) { what.append(value(i)); i += 1 }
            return "This deletes the \(what.isEmpty ? "thing" : what.joined(separator: " ")) \(name(i)) for good."
        case "alter" where value(1) == "table":
            var depth = 0
            for i in words.indices.dropFirst(2) {
                if value(i) == "(" { depth += 1 } else if value(i) == ")" { depth -= 1 }
                guard depth == 0, value(i) == "drop", value(i - 1) == "," || i > 2, !["constraint", "not", "default", "identity", "expression"].contains(value(i + 1)), !isPartOfAlter(i) else { continue }
                return "This deletes the column \(name(value(i + 1) == "column" ? i + 2 : i + 1)) of \(name(2)) for good."
            }
            return nil
        case "explain": return runsWhatItExplains ? explained?.risk : nil
        default:
            for (i, verb) in verbs where verb == "delete" || verb == "update" {
                var depth = 0, j = i, isLimited = false
                while j < words.count, depth >= 0 { if value(j) == "(" { depth += 1 } else if value(j) == ")" { depth -= 1 } else if depth == 0, value(j) == "where" { isLimited = true }; j += 1 }
                if !isLimited { return verb == "delete" ? "This deletes every row in \(name(value(i + 1) == "from" ? i + 2 : i + 1))." : "This changes every row in \(name(i + 1))." }
            }
            return nil
        }
    }
    /// `alter column x drop not null` drops nothing that anyone would miss.
    private func isPartOfAlter(_ i: Int) -> Bool { var j = i - 1; while j > 2, value(j) != "," { if value(j) == "alter" { return true }; j -= 1 }; return false }
}

// MARK: Writing SQL

/// A name as it has to be written. Only in quotes when it needs them.
public func sqlName(_ name: String) -> String {
    let isPlain = !name.isEmpty && name.utf8.allSatisfy { (97...122).contains($0) || $0 == 95 || (48...57).contains($0) || $0 == 36 } && !(48...57).contains(name.utf8.first!) && name.utf8.first != 36
    return isPlain && !SQLText.reserved.contains(name) ? name : "\"" + name.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
}

/// A text in quotes. It means the same whatever the server's setting for backslashes is.
public func sqlText(_ text: String) -> String {
    let body = text.replacingOccurrences(of: "'", with: "''", options: .literal)
    return text.utf8.contains(92) ? "E'" + body.replacingOccurrences(of: "\\", with: "\\\\", options: .literal) + "'" : "'" + body + "'"
}

/// What a quoted text or a name stands for. Nil for the forms nobody types, such as bits.
public func unquoted(_ written: String) -> String? {
    // Sign by sign, the way the server reads it. A letter of Swift can have the quote in it, and an accent.
    let all = written.unicodeScalars; func text(_ s: String.UnicodeScalarView.SubSequence) -> String { String(String.UnicodeScalarView(s)) }
    guard let first = all.first else { return nil }
    switch first {
    case "'", "\"": return all.count > 1 && all.last == first ? text(all.dropFirst().dropLast()).replacingOccurrences(of: "\(first)\(first)", with: "\(first)", options: .literal) : nil
    case "$":
        guard let end = all.dropFirst().firstIndex(of: "$") else { return nil }
        let tag = all[...end]; return all.count >= 2 * tag.count && all.suffix(tag.count).elementsEqual(tag) ? text(all.dropFirst(tag.count).dropLast(tag.count)) : nil
    case "e", "E":
        guard all.dropFirst().first == "'", all.count > 2, all.last == "'" else { return all.contains("'") ? nil : written.lowercased() }
        var out = String.UnicodeScalarView(), rest = all.dropFirst(2).dropLast()
        while let c = rest.popFirst() {
            if c == "'" { if rest.first == "'" { rest.removeFirst() }; out.append("'") }
            else if c == "\\", let next = rest.popFirst() { switch next { case "n": out.append("\n"); case "t": out.append("\t"); case "r": out.append("\r"); case "b", "f", "u", "U", "x", "0"..."7": return nil; default: out.append(next) } }
            else { out.append(c) }
        }
        return String(out)
    default: return all.contains("'") || all.contains("\"") ? nil : written.lowercased()
    }
}

// MARK: Secrets

/// Whether a statement has a password or a key in it, so that it isn't written down anywhere.
public func holdsSecret(_ text: String) -> Bool {
    if text.range(of: #"(?i)passw|crypt\s*\(|postgres(ql)?://"#, options: .regularExpression) != nil { return true }
    let t = SQLText(text).tokens.filter { $0.kind != .space && $0.kind != .comment }
    func isLong(_ i: Int) -> Bool { t.indices.contains(i) && t[i].kind == .text && (unquoted(t[i].value) ?? t[i].value).count >= 8 }
    func isSecret(_ i: Int) -> Bool { t[i].value.range(of: #"(?i)secret|token|jwt|(api|access|private)_?key"#, options: .regularExpression) != nil }
    if t.first?.value == "insert", let end = t.firstIndex(where: { $0.value == "values" || $0.value == "select" }), t.indices.contains(where: isLong) { return t.indices.prefix(end).dropFirst(3).contains(where: isSecret) }
    return t.indices.contains { i in isSecret(i) && t.indices.contains(i + 1) && ["=", "to", ",", ":=", "=>"].contains(t[i + 1].value) && isLong(i + 2) }
}
