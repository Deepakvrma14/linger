import Foundation

/// One of your Postgres databases, as your file describes it.
public struct Database: Identifiable, Equatable, Sendable {
    public var name: String
    public var host: String, port: Int
    /// Without a database, it is about the whole server, and everything on it can be chosen.
    public var user: String?, password: String?, database: String?
    /// The machine that can reach it, when this Mac can't by itself.
    public var via: String?
    /// Opens read-only and in red.
    public var isCareful: Bool
    /// The file says that itself, one way or the other. Then the names on its server don't matter.
    public var isDecided: Bool
    /// More for the connection, under the names Postgres uses.
    public var settings: [String: String]
    public var id: String { name }

    public init(name: String, host: String, port: Int = 5432, user: String? = nil, password: String? = nil, database: String? = nil, via: String? = nil, isCareful: Bool? = nil, settings: [String: String] = [:]) {
        self.name = name; self.host = host; self.port = port; self.user = user; self.password = password; self.database = database; self.via = via; self.settings = settings
        self.isCareful = isCareful ?? Self.soundsLikeProduction(name, database); isDecided = isCareful != nil
    }
    /// What it is called in the file, and on its server.
    public static func soundsLikeProduction(_ name: String, _ database: String?) -> Bool { soundsLikeProduction(name) || database.map(soundsLikeProduction) ?? false }

    public static func soundsLikeProduction(_ name: String) -> Bool {
        let words = name.lowercased().split { !$0.isLetter }.map(String.init)
        return words.indices.contains { ["prod", "production", "prd", "live"].contains(words[$0]) && ($0 == 0 || !["pre", "non", "not"].contains(words[$0 - 1])) }
    }

    /// The very same database, seen in the same way. Only how to get in can be different, such as the password.
    public func leadsTo(_ other: Database) -> Bool { host == other.host && port == other.port && user == other.user && database == other.database && via == other.via && settings["search_path"] == other.settings["search_path"] }

    private var isLocal: Bool { ["localhost", "127.0.0.1", "::1"].contains(host) }

    /// Another one on the same server. It can be production, even when its server is called something else.
    public func on(_ other: String) -> Database { var d = self; d.name = name + "/" + other; d.database = other; d.isCareful = isCareful || !isDecided && Self.soundsLikeProduction(other); return d }

    /// "10.0.0.5 through warehouse-dev"
    public var place: String {
        let isNumber = host.allSatisfy { $0.isNumber || $0 == "." || $0 == ":" }
        return plain(isLocal ? via ?? "this Mac" : (isNumber ? host : host.split(separator: ".").first.map(String.init) ?? host) + (via.map { " through \($0)" } ?? ""), limit: 120)
    }
    /// "shop on 10.0.0.5 through warehouse-dev"
    public var detail: String { database.map { plain("\($0) on \(place)", limit: 120) } ?? place }

    /// Everything psql needs, without any of it showing up in the list of running programs. `local`: the port on this Mac that leads there.
    public func environment(local: Int?) -> [String: String] {
        var e = ["PGHOST": host, "PGPORT": String(local ?? port), "PGAPPNAME": "Linger", "PGCONNECT_TIMEOUT": "10"]
        if local != nil { e["PGHOSTADDR"] = "127.0.0.1" }
        e["PGUSER"] = user; e["PGPASSWORD"] = password; e["PGDATABASE"] = database ?? Self.always
        for (name, variable) in Self.variables { e[variable] = settings[name] }
        func spelled(_ s: String) -> String { signs(of: s).reduce(into: "") { if $1 == " " || $1 == "\\" { $0.append("\\") }; $0.append($1) } }
        let options = (settings["search_path"].map { ["-c search_path=\(spelled($0))"] } ?? []) + (isCareful ? ["-c default_transaction_read_only=on"] : [])
        if !options.isEmpty { e["PGOPTIONS"] = options.joined(separator: " ") }
        return e
    }
    /// The same for a connection of Linger's own, under the names the server's library uses.
    public func parameters(local: Int?) -> [String: String] {
        let e = environment(local: local)
        var p = ["host": host, "port": String(local ?? port)]
        p["hostaddr"] = e["PGHOSTADDR"]; p["user"] = user; p["password"] = password; p["dbname"] = database ?? Self.always; p["options"] = e["PGOPTIONS"]
        for name in Self.variables.keys { p[name] = settings[name] }
        return p
    }
    /// Every server has one of this name. It says which others there are.
    public static let always = "postgres"
    static let variables = ["sslmode": "PGSSLMODE", "sslrootcert": "PGSSLROOTCERT", "sslcert": "PGSSLCERT", "sslkey": "PGSSLKEY", "channel_binding": "PGCHANNELBINDING", "target_session_attrs": "PGTARGETSESSIONATTRS"]

    /// Clouds cut connections that are quiet for some minutes.
    public static let staysAlive = "keepalives_idle=30 keepalives_interval=10 keepalives_count=3"

    /// `history`: where psql remembers what was typed, for the ↑ key. `ownStart`: your own start file, which Linger's reads too.
    public func arguments(history: String, ownStart: String? = nil) -> [String] {
        let sign = name.replacingOccurrences(of: "%", with: "%%"), colour = isCareful ? "1;31" : "1;34"
        let prompt = "%[%033[\(colour)m%]\(sign)%[%033[0m%] %/%R%x%# "
        return ["-v", "PROMPT1=" + prompt, "-v", "PROMPT2=" + prompt, "-v", "LINGER_PROMPT=" + prompt] + (ownStart.map { ["-v", "LINGER_RC=" + $0] } ?? []) + ["-v", "HISTFILE=" + history, "-v", "HISTCONTROL=ignoredups",
                "-P", "expanded=auto", "-P", "linestyle=unicode", "-P", "null=NULL",
                Self.staysAlive]
    }
}

/// The file with your databases: a [name], then lines like `host = …`.
public struct DatabaseFile: Equatable, Sendable {
    public struct Problem: Equatable, Sendable { public var line: Int, text: String }
    public private(set) var databases: [Database] = []
    public private(set) var problems: [Problem] = []

    private static let names = ["url", "host", "port", "user", "password", "database", "via", "careful", "schema"] + Database.variables.keys.sorted()
    private static let others = ["uri": "url", "dsn": "url", "connection": "url", "address": "url", "database_url": "url", "server": "host", "hostname": "host", "username": "user", "pass": "password", "db": "database", "dbname": "database",
                                 "ssh": "via", "machine": "via", "through": "via", "search_path": "schema", "ssl": "sslmode"]

    public init(_ text: String) {
        var block: (name: String, line: Int, values: [String: String], isBad: Bool)?
        func close() {
            guard let b = block else { return }
            block = nil
            if databases.contains(where: { $0.name == b.name }) { problems.append(Problem(line: b.line, text: "There are two called “\(b.name)”.")); return }
            guard !b.isBad else { return }
            guard let d = Self.database(b.name, b.values) else { problems.append(Problem(line: b.line, text: "“\(b.name)” has no address. Add url = … or host = …")); return }
            databases.append(d)
        }
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
            func problem(_ text: String, isBad: Bool = false) { problems.append(Problem(line: i + 1, text: text)); if isBad { block?.isBad = true } }
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") {
                close()
                let name = Self.title(line)
                block = (name, i + 1, [:], false)
                if !line.hasSuffix("]") { problem("A name needs brackets on both sides: [\(name)]") }
                continue
            }
            guard let cut = line.firstIndex(where: { $0 == "=" || $0 == ":" }) else { problem("This should look like: name = value"); continue }
            guard block != nil else { problem("This line comes before the first [name]."); continue }
            let typed = line[..<cut].trimmingCharacters(in: .whitespaces).lowercased(), written = line[line.index(after: cut)...].trimmingCharacters(in: .whitespaces)
            guard let name = Self.names.contains(typed) ? typed : Self.others[typed] else {
                let near = (Self.names + Self.others.keys.sorted()).first { abs($0.count - typed.count) <= 1 && slips($0, typed) == 1 }
                problem("“\(plain(typed, limit: 40))” isn’t known." + (near.map { " Did you mean “\($0)”?" } ?? "")); continue
            }
            let value = Self.value(written, of: name)
            switch name {
            case "careful" where !value.isEmpty && !Self.isYes(value) && !Self.isNo(value): problem("“careful” is either yes or no. Until that is clear, it’s a yes."); block!.values[name] = "yes"
            case "port" where Int(value).map { (1...65535).contains($0) } != true: problem("The port has to be a number.", isBad: true)
            case "url" where value.contains("://") && !value.lowercased().hasPrefix("postgres://") && !value.lowercased().hasPrefix("postgresql://"): problem("Only Postgres works here (postgres://…).", isBad: true)
            default: block!.values[name] = value
            }
        }
        close()
    }

    static func title(_ line: String) -> String { plain(line.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")), limit: 60) }
    /// A line like `host = …`: the name as someone has written it, the one it stands for, and the value.
    static func setting(_ raw: String) -> (typed: String, key: String, value: String)? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.hasPrefix("#"), !line.hasPrefix(";"), !line.hasPrefix("["), let cut = line.firstIndex(where: { $0 == "=" || $0 == ":" }) else { return nil }
        let typed = line[..<cut].trimmingCharacters(in: .whitespaces), name = typed.lowercased()
        guard let key = names.contains(name) ? name : others[name] else { return nil }
        return (typed, key, value(line[line.index(after: cut)...].trimmingCharacters(in: .whitespaces), of: key))
    }

    /// What was written, without quotes and without a note behind it.
    static func value(_ written: String, of name: String) -> String {
        func isNote(_ rest: Substring) -> Bool { let text = rest.drop { $0 == " " || $0 == "\t" }; return text.isEmpty || text.startIndex > rest.startIndex && (text.hasPrefix("#") || text.hasPrefix(";")) }
        for (a, b) in [("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’")] as [(String, Character)] where written.hasPrefix(a) {
            let inside = written.dropFirst()
            if let end = inside.indices.first(where: { inside[$0] == b && isNote(inside[inside.index(after: $0)...]) }) { return String(inside[..<end]) }
        }
        // A password may hold anything, so all of it counts. An address can have one inside.
        guard name != "password", let start = written.indices.first(where: { (written[$0] == " " || written[$0] == "\t") && isNote(written[$0...]) }), name != "url" || !written[start...].contains("@") else { return name == "careful" ? written.trimmingCharacters(in: CharacterSet(charactersIn: ";,. ")) : written }
        return String(written[..<start])
    }
    static func isYes(_ s: String) -> Bool { ["yes", "true", "on", "1", "y"].contains(s.lowercased()) }
    private static func isNo(_ s: String) -> Bool { ["no", "false", "off", "0", "n"].contains(s.lowercased()) }

    static func database(_ name: String, _ written: [String: String]) -> Database? {
        // What stands on its own line wins over what the address says.
        var v = (written["url"].map(parts(of:)) ?? [:]).merging(written) { $1 }
        guard var host = v["host"], !host.isEmpty else { return nil }
        if v["port"] == nil, let colon = host.lastIndex(of: ":"), host.firstIndex(of: ":") == colon, Int(host[host.index(after: colon)...]) != nil { v["port"] = String(host[host.index(after: colon)...]); host = String(host[..<colon]) }
        var settings = v.filter { Database.variables[$0.key] != nil }
        if let m = settings["sslmode"]?.lowercased(), ["yes", "true", "on", "1", "no", "false", "off", "0"].contains(m) { settings["sslmode"] = isYes(m) ? "require" : "disable" }
        settings["search_path"] = v["schema"]
        func some(_ key: String) -> String? { v[key].flatMap { $0.isEmpty ? nil : $0 } }
        return Database(name: name, host: host, port: v["port"].flatMap { Int($0) } ?? 5432, user: some("user"), password: some("password"), database: some("database").flatMap { isPlaceholder($0) ? nil : $0 }, via: some("via"), isCareful: some("careful").map(isYes), settings: settings)
    }
    /// What a program fills in by itself: `%s`, `{name}`, `$DB_NAME`.
    private static func isPlaceholder(_ s: String) -> Bool { s.range(of: #"^(%[a-zA-Z]|\$?\{.*\}|\$[A-Za-z_]\w*|<.*>)$"#, options: .regularExpression) != nil }

    /// `postgres://user:password@host:port/database?…`, also when the password holds characters that don't belong in an address, or the form `host=… dbname=…`.
    static func parts(of url: String) -> [String: String] {
        var v: [String: String] = [:]
        func put(_ key: String, _ value: String) { let k = names.contains(key) ? key : others[key]; if let k, !value.isEmpty { v[k] = value } }
        guard let start = url.range(of: "://") else {
            guard url.contains("=") else { put("host", url); return v }
            var words = [""], isQuoted = false
            for c in url { if c == "'" { isQuoted.toggle() } else if c == " ", !isQuoted { words.append("") } else { words[words.count - 1].append(c) } }
            for word in words { let p = word.split(separator: "=", maxSplits: 1).map(String.init); if p.count == 2 { put(p[0].lowercased(), p[1]) } }
            return v
        }
        func decoded(_ s: Substring) -> String { String(s).removingPercentEncoding ?? String(s) }
        var rest = url[start.upperBound...]
        if let at = rest.lastIndex(of: "@") {
            let who = rest[..<at], colon = who.firstIndex(of: ":")
            put("user", decoded(who[..<(colon ?? who.endIndex)]))
            if let colon { put("password", decoded(who[who.index(after: colon)...])) }
            rest = rest[rest.index(after: at)...]
        }
        if let q = rest.firstIndex(of: "?") {
            for pair in rest[rest.index(after: q)...].split(separator: "&") { let p = pair.split(separator: "=", maxSplits: 1); if p.count == 2 { put(p[0].lowercased(), decoded(p[1])) } }
            rest = rest[..<q]
        }
        if let slash = rest.firstIndex(of: "/") { put("database", decoded(rest[rest.index(after: slash)...])); rest = rest[..<slash] }
        if rest.hasPrefix("["), let end = rest.firstIndex(of: "]") {
            put("host", String(rest[rest.index(after: rest.startIndex)..<end])); rest = rest[rest.index(after: end)...]
            if rest.hasPrefix(":") { put("port", String(rest.dropFirst())) }
        } else {
            let p = rest.split(separator: ":", maxSplits: 1); if let host = p.first { put("host", String(host)) }; if p.count == 2 { put("port", String(p[1])) }
        }
        return v
    }

    /// What a new file starts with.
    public static func template(machine: String?) -> String {
        let machine = machine ?? "my-server"
        return """
        # Your Postgres databases, one block for each.
        # Take away the # in front of the lines you want, fill them in and save.
        # They show up in Linger's Databases tab right away. Only you can read this file.

        #[dev]
        #url = postgres://user:password@host:5432/database

        # Are there many databases on one server? Leave out which one, and choose it in Linger.

        # Only one of your machines can reach it? Say which one:
        #[staging]
        #url = postgres://user:password@host:5432/database
        #via = \(machine)

        # You can also write the parts on their own lines:
        #[preprod]
        #host = host
        #user = user
        #password = password
        #database = database
        #via = \(machine)

        # A database called prod opens read-only and in red.
        # You can ask for that with any other one too:  careful = yes
        #[prod]
        #url = postgres://user:password@host:5432/database
        #via = \(machine)

        """
    }
}

/// The line up to the cursor is an empty prompt, so psql can take a command.
public func psqlWaits(_ line: String) -> Bool {
    var rest = line.trimmingCharacters(in: .whitespaces)[...]
    guard let end = rest.popLast(), end == ">" || end == "#" else { return false }
    if let last = rest.last, "*!?".contains(last) { rest.removeLast() }
    return rest.last == "=" && rest.count > 1
}

/// psql is still there, but its connection isn't.
public func psqlIsLost(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).hasSuffix(" !?>") }

/// Whether a database can be changed, as far as its lines tell. A new connection is always as the first one was, which is `asStarted`.
/// Only what is certain counts as safe. When in doubt, changes are allowed.
public func psqlAllowsChanges(_ lines: [String], asStarted: Bool = false) -> Bool? {
    for (i, line) in lines.enumerated().reversed() {
        if line.hasPrefix("You are now connected to database ") || line.hasPrefix("The connection to the server was lost. Attempting reset: Succeeded") { return asStarted }
        // What comes out of a table begins with a space.
        guard line.first != " ", i + 1 < lines.count, let isReadOnly = setsReadOnly(line) else { continue }
        if isReadOnly { if lines[i + 1].hasPrefix("SET") { return false } } else if !lines[i + 1].hasPrefix("ERROR") { return true }
    }
    return nil
}

/// What a line makes of the connection, when it does: read-only or not. The last such thing in it counts.
private func setsReadOnly(_ line: String) -> Bool? {
    var last: (at: Int, isReadOnly: Bool)?
    let text = line.lowercased() as NSString
    for (shape, on) in [(#"default_transaction_read_only['"\s]*(?:=|,|\sto\s)\s*'?\s*(on|off|true|false|yes|no|1|0)\b"#, ["on", "true", "yes", "1"]), (#"session\s+characteristics\s+as\s+transaction\b.*\bread\s+(write|only)"#, ["only"])] {
        for m in (try! NSRegularExpression(pattern: shape)).matches(in: text as String, range: NSRange(location: 0, length: text.length)) where m.range.location >= last?.at ?? 0 { last = (m.range.location, on.contains(text.substring(with: m.range(at: 1)))) }
    }
    return last?.isReadOnly
}

/// Why psql gave up, in its own words but without the address you know already. Long lines go on in the next row.
public func psqlProblem(_ rows: [String], width: Int) -> String? {
    guard let start = rows.lastIndex(where: { $0.hasPrefix("psql: error: ") }) else { return nil }
    var text = String(rows[start].dropFirst(13)), last = rows[start]
    for row in rows[(start + 1)...] {
        guard last.count >= width - 1 || text.hasSuffix("failed:") || text.hasSuffix("failed") || row.hasPrefix(":") else { break }
        text += (last.count >= width || row.hasPrefix(":") ? "" : " ") + row; last = row
    }
    if let r = text.range(of: " failed:") { text = String(text[r.upperBound...]) }
    if text.contains("unsupported startup parameter") { return "This is the address of a connection pool, and those can’t be read-only. Use the port of the database itself, usually 5432." }
    text = text.replacingOccurrences(of: "FATAL:", with: "")
    return plain(text, limit: 160)
}
