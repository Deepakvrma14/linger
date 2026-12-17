import Foundation

// Adding and changing databases without writing the file by hand.

extension Database {
    /// What someone has pasted, if there is a database in it: an address, a psql command, or lines from a settings file. The name is empty unless the text says it.
    public static func pasted(_ text: String) -> Database? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count < 200_000 else { return nil }
        if text.contains("["), let d = DatabaseFile(text).databases.first { return d }
        guard let v = command(text) ?? address(text) ?? words(text) ?? lines(text) ?? place(text) else { return nil }
        return DatabaseFile.database("", v)
    }

    /// `PGPASSWORD=… psql -h … shop`, also behind `ssh box`.
    private static func command(_ text: String) -> [String: String]? {
        var words = shellWords(text), via: String?
        while let first = words.first, ["$", "%", "#", ">"].contains(first) { words.removeFirst() }
        if words.first.map({ ($0 as NSString).lastPathComponent }) == "ssh" {
            var i = 1
            while i < words.count, words[i].hasPrefix("-") { i += words[i].count == 2 && "BbcDEeFIiJLlmOopQRSWw".contains(words[i].last!) ? 2 : 1 }
            guard i + 1 < words.count else { return nil }
            via = words[i]; words = i + 2 == words.count ? shellWords(words[i + 1]) : Array(words[(i + 1)...])
        }
        guard let start = words.firstIndex(where: { ($0 as NSString).lastPathComponent == "psql" }) else { return nil }
        var v: [String: String] = [:], others: [String] = [], i = start + 1
        for w in words[..<start] { if let cut = w.firstIndex(of: "="), let key = variable(String(w[..<cut])) { v[key] = String(w[w.index(after: cut)...]) } }
        let short: [Character: String] = ["h": "host", "p": "port", "U": "user", "d": "database"], long = ["host": "host", "port": "port", "username": "user", "dbname": "database"]
        let shortWithValue = "cdfFhLopPRTUv", longWithValue: Set = ["command", "dbname", "file", "field-separator", "host", "log-file", "output", "port", "pset", "record-separator", "table-attr", "username", "set", "variable"]
        func next() -> String? { i += 1; return i < words.count ? words[i] : nil }
        while i < words.count, ![";", "|", "||", "&&", "&", ">", ">>", "<"].contains(words[i]) {
            let w = words[i]
            if w.hasPrefix("--"), w.count > 2 {
                let cut = w.firstIndex(of: "="), name = String(w[w.index(w.startIndex, offsetBy: 2)..<(cut ?? w.endIndex)])
                let value = cut.map { String(w[w.index(after: $0)...]) } ?? (longWithValue.contains(name) ? next() : nil)
                if let key = long[name] { v[key] = value }
            } else if w.hasPrefix("-"), w.count > 1 {
                for at in w.indices.dropFirst() where shortWithValue.contains(w[at]) {
                    let rest = String(w[w.index(after: at)...]), value = rest.isEmpty ? next() : rest
                    if let key = short[w[at]] { v[key] = value }
                    break
                }
            } else { others.append(w) }
            i += 1
        }
        if v["database"] == nil || others.isEmpty == false && v["database"]?.isEmpty == true { if !others.isEmpty { v["database"] = others.removeFirst() } }
        if v["user"] == nil, let user = others.first { v["user"] = user }
        // A whole address can stand where the name of the database would.
        if let d = v["database"], d.contains("=") || d.contains("://") { v["database"] = nil; v.merge(DatabaseFile.parts(of: d)) { $1 } }
        if v["host"] == nil { v["host"] = "localhost" }
        v["via"] = via
        return v
    }

    /// `postgres://…`, wherever it stands.
    private static func address(_ text: String) -> [String: String]? {
        guard let start = text.range(of: "postgres(ql)?://", options: [.regularExpression, .caseInsensitive]) else { return nil }
        var before = text[..<start.lowerBound]
        if before.lowercased().hasSuffix("jdbc:") { before = before.dropLast(5) }
        let rest = text[start.lowerBound...], quote = before.last.flatMap { "\"'`".contains($0) ? $0 : nil }
        let end = quote.flatMap { rest.firstIndex(of: $0) } ?? rest.firstIndex { $0.isWhitespace } ?? rest.endIndex, v = DatabaseFile.parts(of: String(rest[..<end]))
        return v["host"] == nil ? nil : v
    }

    /// `host=… dbname=…`, also inside of quotes.
    private static func words(_ text: String) -> [String: String]? {
        let key = "(?:host|hostaddr|port|user|password|dbname|sslmode|sslrootcert|connect_timeout|TimeZone)"
        guard let r = text.range(of: "\(key)=(?:'[^']*'|[^\\s\"'`]*)(?:[ \\t]+\(key)=(?:'[^']*'|[^\\s\"'`]*))+", options: .regularExpression) else { return nil }
        let v = DatabaseFile.parts(of: String(text[r]))
        return v["host"] == nil ? nil : v
    }

    /// Lines like `DB_HOST=…`, `host: …` or `"host": "…",`. With several servers in there, the one that sounds most like Postgres.
    private static func lines(_ text: String) -> [String: String]? {
        let known = ["host": "host", "hostname": "host", "server": "host", "port": "port", "user": "user", "username": "user", "password": "password", "passwd": "password", "pass": "password", "pwd": "password", "name": "database", "db": "database", "database": "database", "dbname": "database", "sslmode": "sslmode", "schema": "schema"]
        let pairs = ["ssl_mode": "sslmode", "user_name": "user", "host_name": "host", "search_path": "schema", "ssl_root_cert": "sslrootcert"]
        var groups: [String: [String: String]] = [:], section = ""
        for raw in text.components(separatedBy: "\n") {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            for start in ["export ", "set ", "- "] where line.hasPrefix(start) { line = String(line.dropFirst(start.count)).trimmingCharacters(in: .whitespaces) }
            guard !line.hasPrefix("#"), !line.hasPrefix("//"), let cut = line.firstIndex(where: { $0 == "=" || $0 == ":" }) else { continue }
            var typed = line[..<cut].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            guard typed.count < 60, typed.allSatisfy({ $0.isLetter || $0.isNumber || "_-.".contains($0) }) else { continue }
            for (shape, by) in [("([a-z0-9])([A-Z])", "$1_$2"), ("([A-Z]+)([A-Z][a-z])", "$1_$2")] { typed = typed.replacingOccurrences(of: shape, with: by, options: .regularExpression) }
            let name = typed.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: ".", with: "_")
            var written = line[line.index(after: cut)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t="))
            if written.isEmpty || written == "{" { section = name; continue }
            if written.hasSuffix(",") { written.removeLast() }
            var key = variable(name.uppercased()), prefix = key == nil ? "" : "pg"
            if key == nil {
                if let p = pairs.first(where: { name == $0.key || name.hasSuffix("_" + $0.key) }) { key = p.value; prefix = String(name.dropLast(p.key.count)) } else {
                    let last = name.split(separator: "_").last.map(String.init) ?? ""
                    key = known[last]; prefix = String(name.dropLast(last.count))
                    if last == "name" { for end in ["_db_", "_database_"] where prefix.hasSuffix(end) { prefix = String(prefix.dropLast(end.count - 1)) } }
                }
                if prefix.isEmpty { prefix = section }
            }
            let value = DatabaseFile.value(written, of: key ?? "")
            if let key, !value.isEmpty, !value.hasPrefix("$") { groups[prefix.trimmingCharacters(in: CharacterSet(charactersIn: "_")), default: [:]][key] = value }
        }
        func rank(_ g: (key: String, value: [String: String])) -> Int {
            let words = Set(g.key.split(separator: "_").map(String.init)), others: Set = ["redis", "mysql", "mariadb", "mongo", "mongodb", "smtp", "mail", "email", "kafka", "rabbitmq", "amqp", "nats", "elastic", "elasticsearch", "opensearch", "clickhouse", "memcached", "minio", "s3", "ftp", "sftp", "proxy", "ldap"]
            if !words.isDisjoint(with: others) || g.value["host"] == nil || g.value.count < 2 { return -1 }
            return (!words.isDisjoint(with: ["pg", "postgres", "postgresql", "psql"]) ? 6 : !words.isDisjoint(with: ["db", "database"]) ? 4 : 0) + (g.value["database"] == nil ? 0 : 2) + (g.value["user"] == nil ? 0 : 1)
        }
        return groups.filter { rank($0) >= 0 }.max { rank($0) != rank($1) ? rank($0) < rank($1) : $0.key > $1.key }?.value
    }

    /// Only a name or a number: `db.example.com:5432/shop`.
    private static func place(_ text: String) -> [String: String]? {
        guard !text.contains("://"), text.range(of: #"^(?:[^@\s/:]+@)?(?:[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+|localhost|[A-Za-z0-9_-]+(?=:\d))(?::\d{2,5})?(?:/[^\s/?]+)?$"#, options: .regularExpression) != nil else { return nil }
        return DatabaseFile.parts(of: "postgres://" + text)
    }

    private static func variable(_ name: String) -> String? {
        ["PGHOST": "host", "PGHOSTADDR": "host", "PGPORT": "port", "PGUSER": "user", "PGPASSWORD": "password", "PGDATABASE": "database"][name] ?? variables.first { $0.value == name }?.key
    }

    /// Words as a shell sees them.
    private static func shellWords(_ text: String) -> [String] {
        var words: [String] = [], word: String?, quote: Character?, isEscaped = false
        for c in text {
            if isEscaped { isEscaped = false; if c != "\n" { word = (word ?? "") + String(c) }; continue }
            if let q = quote { if c == q { quote = nil } else if c == "\\", q == "\"" { isEscaped = true } else { word = (word ?? "") + String(c) }; continue }
            switch c {
            case "\\": isEscaped = true
            case "'", "\"": quote = c; word = word ?? ""
            case "#" where word == nil && !words.isEmpty: return words
            case ";", "\n": if let w = word { words.append(w); word = nil }; words.append(";")
            case _ where c.isWhitespace: if let w = word { words.append(w); word = nil }
            default: word = (word ?? "") + String(c)
            }
        }
        if let word { words.append(word) }
        return words
    }
}

extension DatabaseFile {
    /// The file with this database in it: in place of the block called `old`, or behind everything else. What doesn't change stays as someone has written it.
    public static func saving(_ d: Database, in text: String, over old: String? = nil) -> String {
        var wanted = [("host", d.host), ("port", d.port == 5432 ? nil : String(d.port)), ("user", d.user), ("password", d.password), ("database", d.database), ("via", d.via)].compactMap { k, v in v.map { (key: k, value: $0) } }
        wanted += d.settings.sorted { $0.key < $1.key }.map { ($0.key == "search_path" ? "schema" : $0.key, $0.value) }
        if d.isCareful != Database.soundsLikeProduction(d.name) { wanted.append(("careful", d.isCareful ? "yes" : "no")) }
        func line(_ key: String, _ value: String) -> String {
            let needsQuotes = value.isEmpty || value.first!.isWhitespace || value.last!.isWhitespace || "\"'“‘".contains(value.first!) || key != "password" && (value.contains(" #") || value.contains(" ;"))
            return "\(key) = " + (needsQuotes ? "\"\(value)\"" : value)
        }
        var lines = text.components(separatedBy: "\n")
        guard let old, let block = block(old, in: lines) else {
            let before = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return (before.isEmpty ? "" : before + "\n\n") + (["[\(d.name)]"] + wanted.map { line($0.key, $0.value) }).joined(separator: "\n") + "\n"
        }
        // An address on one line can stay if it still says the same.
        var same = DatabaseFile(lines[block].joined(separator: "\n")).databases.first
        same?.name = d.name; same?.via = d.via; same?.isCareful = d.isCareful
        var new = ["[\(d.name)]"], place: Int?, keepsAddress = false
        for raw in lines[block].dropFirst() {
            guard let (typed, key, value) = setting(raw) else { new.append(raw); continue }
            if key == "url" { if same == d { new.append(raw); keepsAddress = true } else { place = place ?? new.count }; continue }
            guard let i = wanted.firstIndex(where: { $0.key == key }) else { if key == "careful", isYes(value) == d.isCareful { new.append(raw) } else if key == "port", value == String(d.port) { new.append(raw) }; continue }
            new.append(value == wanted[i].value || key == "careful" && isYes(value) == d.isCareful ? raw : line(typed, wanted[i].value)); wanted.remove(at: i)
        }
        if keepsAddress { wanted.removeAll { $0.key != "via" && $0.key != "careful" } }
        let end = (new.lastIndex { setting($0) != nil } ?? 0) + 1
        new.insert(contentsOf: wanted.map { line($0.key, $0.value) }, at: place ?? end)
        lines.replaceSubrange(block, with: new)
        return lines.joined(separator: "\n")
    }

    /// The file without this database.
    public static func removing(_ name: String, from text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let block = block(name, in: lines) else { return text }
        var end = (lines[block].lastIndex { setting($0) != nil } ?? block.lowerBound) + 1
        while end < block.upperBound, lines[end].allSatisfy(\.isWhitespace), end + 1 < lines.count { end += 1 }
        lines.removeSubrange(block.lowerBound..<end)
        return lines.joined(separator: "\n")
    }

    private static func block(_ name: String, in lines: [String]) -> Range<Int>? {
        func isStart(_ i: Int) -> Bool { lines[i].trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[") }
        guard let start = lines.indices.first(where: { isStart($0) && title(lines[$0].trimmingCharacters(in: .whitespacesAndNewlines)) == name }) else { return nil }
        return start..<(lines.indices.first { $0 > start && isStart($0) } ?? lines.count)
    }
}
