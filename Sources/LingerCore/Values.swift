import Foundation

/// A piece of a value as it is shown. What helps to tell values apart is plain, the rest steps back.
public struct CellPart: Equatable, Sendable {
    public enum Tone: Sendable { case plain, faint, key, text, number }
    public var text: String
    public var tone: Tone
    public init(_ text: String, _ tone: Tone) { self.text = text; self.tone = tone }
}

private extension [CellPart] {
    mutating func add(_ text: String, _ tone: CellPart.Tone) { if text.isEmpty { return }; if last?.tone == tone { self[count - 1].text += text } else { append(CellPart(text, tone)) } }
    /// Not more letters than this.
    func cut(_ limit: Int) -> [CellPart] {
        var left = limit, out: [CellPart] = []
        for p in self { if left == 0 { out.add("…", .faint); break }; let n = p.text.count; if n > left { out.add(String(p.text.prefix(left)), p.tone); out.add("…", .faint); break }; out.append(p); left -= n }
        return out
    }
}

/// A value in one line. Nil is the server's null.
public func cellParts(_ value: String?, _ kind: ValueKind, limit: Int = 300) -> [CellPart] {
    guard let value else { return [CellPart("null", .faint)] }
    switch kind {
    case .number, .day, .time: return [CellPart(value, .plain)]
    case .flag: return value == "t" || value == "true" ? [CellPart("true", .plain)] : value == "f" || value == "false" ? [CellPart("false", .faint)] : [CellPart(value, .plain)]
    case .moment:
        let u = Array(value.utf8)
        guard u.count > 19, u[4] == 45, u[10] == 32, u[13] == 58 else { return [CellPart(value, .plain)] }
        return [CellPart(String(value.prefix(19)), .plain), CellPart(String(value.dropFirst(19)), .faint)]
    case .uuid: return value.utf8.count == 36 ? [CellPart(String(value.prefix(8)), .plain), CellPart(String(value.dropFirst(8)), .faint)] : [CellPart(value, .plain)]
    case .bytes: return value.hasPrefix("\\x") ? ([CellPart("\\x", .faint)] + (value.utf8.count > 2 ? [CellPart(String(value.dropFirst(2).prefix(limit + 1)), .plain)] : [])).cut(limit) : [CellPart(value, .plain)]
    case .json: return jsonLine(value, limit)
    case .text, .list, .choice, .other: return oneLine(value, limit)
    }
}

/// Text without line breaks, and without signs that would confuse the rest of the line.
private func oneLine(_ text: String, _ limit: Int) -> [CellPart] {
    var out: [CellPart] = [], run = "", count = 0
    for c in text {
        if count == limit { out.add(run, .plain); out.add("…", .faint); return out }
        count += 1
        if c == "\n" || c == "\r\n" || c == "\r" { out.add(run, .plain); run = ""; out.add(" ↵ ", .faint) }
        else if c == "\t" { run.append(" ") }
        else if c.unicodeScalars.count == 1, c.unicodeScalars.first!.isUnsafe { run.append("�") }
        else { run.append(c) }
    }
    out.add(run, .plain)
    return out
}

extension Unicode.Scalar {
    /// Does something to the text around it instead of being a letter.
    var isUnsafe: Bool { value < 32 || (127..<160).contains(value) || (0x202a...0x202e).contains(value) || (0x2066...0x2069).contains(value) || value == 0x200e || value == 0x200f }
}

// MARK: JSON

private struct JSONWords {
    enum Kind { case open, close, colon, comma, text, word }
    let bytes: [UInt8]
    var i = 0
    init(_ s: some StringProtocol) { bytes = Array(s.utf8) }

    mutating func next() -> (kind: Kind, range: Range<Int>)? {
        while i < bytes.count, [32, 9, 10, 13].contains(bytes[i]) { i += 1 }
        guard i < bytes.count else { return nil }
        let start = i, c = bytes[i]
        switch c {
        case 123, 91: i += 1; return (.open, start..<i)
        case 125, 93: i += 1; return (.close, start..<i)
        case 58: i += 1; return (.colon, start..<i)
        case 44: i += 1; return (.comma, start..<i)
        case 34:
            i += 1
            while i < bytes.count, bytes[i] != 34 { i += bytes[i] == 92 ? 2 : 1 }
            i = min(i + 1, bytes.count); return (.text, start..<i)
        default:
            while i < bytes.count, ![32, 9, 10, 13, 123, 91, 125, 93, 58, 44, 34].contains(bytes[i]) { i += 1 }
            return (.word, start..<i)
        }
    }
    func text(_ r: Range<Int>) -> String { String(decoding: bytes[r], as: UTF8.self) }
    var isAtColon: Bool { var copy = self; return copy.next()?.kind == .colon }
}

private func jsonLine(_ value: String, _ limit: Int) -> [CellPart] {
    guard let first = value.first(where: { !$0.isWhitespace }), "{[\"-0123456789tfn".contains(first) else { return oneLine(value, limit) }
    var w = JSONWords(value.prefix(limit * 2)), out: [CellPart] = [], length = 0
    while length <= limit, let t = w.next() {
        let text = w.text(t.range); length += text.count + 1
        switch t.kind {
        case .open, .close: out.add(text, .faint)
        case .colon, .comma: out.add(text + " ", .faint)
        case .text: out.add(text, w.isAtColon ? .key : .plain)
        case .word: guard text.utf8.allSatisfy({ $0 != 32 }), !out.isEmpty || JSONNode.isWord(text) else { return oneLine(value, limit) }; out.add(text, .plain)
        }
    }
    return out.cut(limit)
}

private indirect enum JSONNode {
    case leaf(String, CellPart.Tone), object([(key: String, value: JSONNode)]), array([JSONNode])

    static func isWord(_ s: String) -> Bool { ["true", "false", "null"].contains(s) || isNumber(s) }

    init?(_ w: inout JSONWords, depth: Int = 0) {
        guard depth < 200, let t = w.next() else { return nil }
        self.init(t, &w, depth)
    }
    private init?(_ t: (kind: JSONWords.Kind, range: Range<Int>), _ w: inout JSONWords, _ depth: Int) {
        let text = w.text(t.range)
        switch t.kind {
        case .text: guard text.count > 1, text.hasSuffix("\"") else { return nil }; self = .leaf(text, .text)
        case .word: guard Self.isWord(text) else { return nil }; self = .leaf(text, .number)
        case .open where text == "{":
            var all: [(String, JSONNode)] = []
            guard var t = w.next() else { return nil }
            if t.kind == .close { self = .object([]); return }
            while true {
                guard t.kind == .text, w.next()?.kind == .colon, let value = JSONNode(&w, depth: depth + 1), let after = w.next() else { return nil }
                all.append((w.text(t.range), value))
                if after.kind == .close, w.text(after.range) == "}" { self = .object(all); return }
                guard after.kind == .comma, let next = w.next() else { return nil }; t = next
            }
        case .open:
            var all: [JSONNode] = []
            guard var t = w.next() else { return nil }
            if t.kind == .close { self = .array([]); return }
            while true {
                guard let value = JSONNode(t, &w, depth + 1), let after = w.next() else { return nil }
                all.append(value)
                if after.kind == .close, w.text(after.range) == "]" { self = .array(all); return }
                guard after.kind == .comma, let next = w.next() else { return nil }; t = next
            }
        default: return nil
        }
    }

    func write(_ out: inout [CellPart], indent: String = "") {
        let inner = indent + "  "
        switch self {
        case .leaf(let text, let tone): out.add(text, tone)
        case .object(let all):
            if all.isEmpty { out.add("{}", .faint); return }
            out.add("{", .faint)
            for (i, (key, value)) in all.enumerated() { out.add((i == 0 ? "\n" : ",\n") + inner, .faint); out.add(key, .key); out.add(": ", .faint); value.write(&out, indent: inner) }
            out.add("\n\(indent)}", .faint)
        case .array(let all):
            let leaves = all.compactMap { if case .leaf(let text, _) = $0 { text } else { nil } }, isShort = leaves.count == all.count && leaves.reduce(0) { $0 + $1.count + 2 } <= 72
            if all.isEmpty { out.add("[]", .faint); return }
            out.add("[", .faint)
            for (i, value) in all.enumerated() { out.add(isShort ? (i == 0 ? "" : ", ") : (i == 0 ? "\n" : ",\n") + inner, .faint); value.write(&out, indent: inner) }
            out.add(isShort ? "]" : "\n\(indent)]", .faint)
        }
    }
}

/// JSON laid out to be read. Nil when it isn't JSON, or far too much of it.
public func jsonLines(_ value: String) -> [CellPart]? {
    guard value.utf8.count < 2_000_000 else { return nil }
    var w = JSONWords(value)
    guard let node = JSONNode(&w), w.next() == nil else { return nil }
    var out: [CellPart] = []; node.write(&out)
    return out
}

// MARK: Lists

/// What is in one of the server's lists, such as `{a,"b, c",NULL}`.
public func listItems(_ value: String) -> [String?]? { items(value)?.map(\.text) }

private func items(_ value: String) -> [(text: String?, isList: Bool)]? {
    var s = value[...]
    if s.first == "[", let end = s.range(of: "]={") { s = s[s.index(before: end.upperBound)...] }
    guard s.first == "{", s.last == "}" else { return nil }
    s = s.dropFirst().dropLast()
    var all: [(String?, Bool)] = []
    guard !s.isEmpty else { return all }
    while true {
        if s.first == "\"" {
            s.removeFirst(); var text = ""
            while let c = s.popFirst(), c != "\"" { if c == "\\" { if let next = s.popFirst() { text.append(next) } } else { text.append(c) } }
            all.append((text, false))
        } else if s.first == "{" {
            var depth = 0, isQuoted = false, end = s.startIndex
            while end < s.endIndex { let c = s[end]; if isQuoted, c == "\\" { end = s.index(end, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex; continue }; if c == "\"" { isQuoted.toggle() } else if !isQuoted { if c == "{" { depth += 1 } else if c == "}" { depth -= 1 } }; end = s.index(after: end); if depth == 0 { break } }
            all.append((String(s[..<end]), true)); s = s[end...]
        } else { let text = s.prefix { $0 != "," }; all.append((text == "NULL" ? nil : String(text), false)); s = s.dropFirst(text.count) }
        guard s.first == "," else { return all }
        s.removeFirst()
    }
}

// MARK: Taking rows along

private func quotedForTables(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\"" }

/// The same as the server's own CSV: null is nothing, an empty text is two quotes.
public func asCSV(_ names: [String]?, _ rows: [[String?]]) -> String {
    func field(_ s: String?) -> String { guard let s else { return "" }; return s.isEmpty || s.utf8.contains { [34, 44, 10, 13].contains($0) } || s.first == " " || s.last == " " ? quotedForTables(s) : s }
    return ((names.map { [$0.map { field($0) }.joined(separator: ",")] } ?? []) + rows.map { $0.map(field).joined(separator: ",") }).map { $0 + "\n" }.joined()
}

/// What Numbers, Excel and Google Sheets take from the clipboard.
public func asTable(_ names: [String]?, _ rows: [[String?]]) -> String {
    func field(_ s: String?) -> String { guard let s else { return "" }; return s.utf8.contains { [9, 34, 10, 13].contains($0) } ? quotedForTables(s) : s }
    return ((names.map { [$0.map { field($0) }.joined(separator: "\t")] } ?? []) + rows.map { $0.map(field).joined(separator: "\t") }).joined(separator: "\n")
}

/// One row as an object, several as a list of them.
public func asJSON(_ columns: [Column], _ rows: [[String?]]) -> String {
    func pairs(_ row: [String?]) -> [String] { zip(columns, row).map { "\(jsonText($0.name)): \(jsonValue($1, $0.type, $0.kind))" } }
    if rows.count == 1 { return "{\n  " + pairs(rows[0]).joined(separator: ",\n  ") + "\n}" }
    return "[\n" + rows.map { "  {" + pairs($0).joined(separator: ", ") + "}" }.joined(separator: ",\n") + "\n]"
}

private func jsonValue(_ value: String?, _ type: String, _ kind: ValueKind) -> String {
    guard let value else { return "null" }
    switch kind {
    case .number: return isNumber(value) ? value : jsonText(value)
    case .flag: return value == "t" || value == "true" ? "true" : "false"
    case .json: return value
    case .list:
        guard let all = items(value) else { return jsonText(value) }
        let inner = String(type.dropLast(2)), innerKind = ValueKind(type: inner)
        return "[" + all.map { $0.isList ? jsonValue($0.text, type, .list) : jsonValue($0.text, inner, innerKind) }.joined(separator: ", ") + "]"
    default: return jsonText(value)
    }
}

private func jsonText(_ s: String) -> String {
    var out = "\""
    for u in s.unicodeScalars {
        switch u { case "\"": out += "\\\""; case "\\": out += "\\\\"; case "\n": out += "\\n"; case "\r": out += "\\r"; case "\t": out += "\\t"; case _ where u.value < 32: out += String(format: "\\u%04x", u.value); default: out.unicodeScalars.append(u) }
    }
    return out + "\""
}

// MARK: Amounts

private func short(_ n: Double, _ step: Double, _ units: [String]) -> String {
    var n = n, i = 0
    while i < units.count - 1, n >= step - (i == 0 ? 0.5 : step / 2000) { n /= step; i += 1 }
    let text = i > 0 && n < 9.95 ? String(format: "%.1f", n).replacingOccurrences(of: ".0", with: "") : String(format: "%.0f", n)
    return text + units[i]
}
/// "1.2k", "88k", "3.1b"
public func shortCount(_ n: Double) -> String { short(n, 1000, ["", "k", "m", "b"]) }
/// "8 KB", "1.5 GB"
public func shortSize(_ bytes: Double) -> String { short(bytes / 1024, 1024, [" KB", " MB", " GB", " TB"]) }
/// "1,204,311"
public func longCount(_ n: Int) -> String { var s = String(n), i = s.count - 3; while i > (n < 0 ? 1 : 0) { s.insert(",", at: s.index(s.startIndex, offsetBy: i)); i -= 3 }; return s }

// MARK: Time

/// A moment with its zone. Without one, nobody can tell when it was.
public func moment(_ s: String) -> Date? {
    let u = Array(s.utf8)
    guard u.count >= 22, u[4] == 45, u[10] == 32, let sign = u[19...].firstIndex(where: { $0 == 43 || $0 == 45 }) else { return nil }
    func number(_ r: Range<Int>) -> Int? { r.upperBound <= u.count ? Int(String(decoding: u[r], as: UTF8.self)) : nil }
    guard let y = number(0..<4), let mo = number(5..<7), let d = number(8..<10), let h = number(11..<13), let mi = number(14..<16), let se = number(17..<19), let zh = number(sign + 1..<sign + 3) else { return nil }
    let zm = u.count >= sign + 6 ? number(sign + 4..<sign + 6) ?? 0 : 0, fraction = sign > 20 ? Double("0" + String(decoding: u[19..<sign], as: UTF8.self)) ?? 0 : 0
    var c = DateComponents(); c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = se
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar.date(from: c)?.addingTimeInterval(fraction - Double(zh * 3600 + zm * 60) * (u[sign] == 45 ? -1 : 1))
}

/// "2h ago, 09:41 here": how long ago, and what the clock on the wall showed.
public func momentWords(_ s: String, now: Date, zone: TimeZone = .current) -> String? {
    guard let d = moment(s) else { return nil }
    let seconds = now.timeIntervalSince(d), far = abs(seconds), days = Int(far / 86400)
    let amount = far < 60 ? "\(Int(far))s" : far < 3600 ? "\(Int(far / 60))m" : far < 86400 ? "\(Int(far / 3600))h" : days < 14 ? "\(days)d" : days < 120 ? "\(days / 7)w" : days < 365 ? "\(days / 30) months" : "\(days / 365)y"
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
    let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.timeZone = zone
    f.dateFormat = calendar.isDate(d, inSameDayAs: now) ? "HH:mm" : calendar.component(.year, from: d) == calendar.component(.year, from: now) ? "d MMM HH:mm" : "d MMM yyyy HH:mm"
    return (seconds < 0 ? "in \(amount)" : "\(amount) ago") + ", \(f.string(from: d)) here"
}
