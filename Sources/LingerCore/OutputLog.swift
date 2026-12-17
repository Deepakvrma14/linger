import Foundation

/// What a command printed, and where and when that was.
public struct Shown: Codable, Equatable, Sendable {
    public var at: Date
    /// The terminal, and what it was called then.
    public var terminal: String, name: String
    public var place: Place, folder: String?
    public var command: String, code: Int, text: String

    public var lines: [String] { text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }

    /// Stands for a line that looked like it held a secret.
    public static let hidden = "(left out, looked like a secret)"

    /// Nil for what nobody wants to be remembered: commands with a secret in them, and those that start with a space.
    public init?(command: String, text: String, code: Int, terminal: String, name: String, place: Place, folder: String?, at: Date) {
        guard let first = command.first, !first.isWhitespace, !looksSecret(command) else { return nil }
        self.at = at; self.terminal = terminal; self.name = name; self.place = place; self.folder = folder; self.code = code
        self.command = String(command.prefix(2000)); self.text = Self.isPrivate(command) ? "" : Self.withoutSecrets(Self.shortened(text))
    }

    private static let databases: Set<String> = ["psql", "pgcli", "pg_dump", "pg_dumpall", "mysql", "mysqldump", "mycli", "mariadb", "mariadb-dump", "mongosh", "mongo", "mongodump", "mongoexport", "redis-cli", "valkey-cli", "sqlite3", "litecli", "clickhouse-client",
                                                 "clickhouse", "cqlsh", "sqlplus", "sqlcmd", "snowsql", "duckdb", "usql", "dbshell", "dbconsole"]
    private static let others: Set<String> = ["claude", "ssh", "autossh", "mosh", "telnet", "pass", "gopass", "op", "bw", "vault", "security", "gpg", "su", "tmux", "screen", "zellij"]
    private static let shells: Set<String> = ["bash", "sh", "zsh", "fish", "dash", "ash"]

    /// Chats are kept by Claude, what comes out of a database is never kept, and a shell inside a shell or on another machine can show anything.
    static func isPrivate(_ command: String) -> Bool {
        // A database can be asked from anywhere in the line: behind a pipe, inside a container, in a loop.
        if command.split(whereSeparator: { !($0.isLetter || $0.isNumber || "_-.".contains($0)) }).contains(where: { databases.contains(String($0)) }) { return true }
        return command.split(whereSeparator: { "|;&(){}\n".contains($0) }).contains { part in
            let words = part.split(separator: " ").map(String.init).drop { ["do", "then", "else", "if", "while", "until", "!"].contains($0) }, name = CommandName(words.joined(separator: " ")).name
            if others.contains(name) { return true }
            if words.first == "sudo", let next = words.dropFirst().first, ["-s", "-i", "su"].contains(next) { return true }
            if ["docker", "podman", "nerdctl", "docker-compose", "kubectl", "oc"].contains(name) {
                let flags = words.filter { $0.hasPrefix("-") && !$0.hasPrefix("--") }.joined()
                return words.contains("attach") || (words.contains("exec") || words.contains("run") || words.contains("debug")) && (flags.contains("i") && flags.contains("t") || words.contains("--tty") || words.contains { shells.contains($0.split(separator: "/").last.map(String.init) ?? "") })
            }
            // "bash" alone is a shell to work in, "bash deploy.sh" is a command.
            return shells.contains(name) && !words.drop { !$0.hasSuffix(name) }.dropFirst().contains { !$0.hasPrefix("-") }
        }
    }

    /// The start tells what it was, the end how it went.
    private static func shortened(_ text: String) -> String {
        guard text.utf8.count > OutputLog.most else { return text }
        let all = Array(text.utf8), head = all.prefix(OutputLog.most / 5), tail = all.suffix(OutputLog.most * 3 / 5)
        let start = head.lastIndex(of: 10).map { head[..<$0] } ?? head, end = tail.firstIndex(of: 10).map { tail[($0 + 1)...] } ?? tail
        // A letter cut in half becomes a longer sign, so there is room left for that.
        return String(decoding: start, as: UTF8.self) + "\n…\n" + String(decoding: end, as: UTF8.self)
    }

    private static func withoutSecrets(_ text: String) -> String {
        var isKey = false
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            if isKey { if line.contains("-----END") { isKey = false }; return Substring(hidden) }
            if line.contains("-----BEGIN"), line.contains("PRIVATE KEY") { isKey = !line.contains("-----END"); return Substring(hidden) }
            return line.utf8.count > 5 && looksSecret(String(line.prefix(2000))) ? Substring(hidden) : line
        }.joined(separator: "\n")
    }
}

/// Something that fits what was searched for, and the line of its text that fits best.
public struct Found: Equatable, Sendable {
    public var shown: Shown, line: Int?
    public init(shown: Shown, line: Int?) { self.shown = shown; self.line = line }
}

/// The words of a search. Capitals don't matter.
public struct Words: Sendable {
    private struct Term: Sendable {
        let text: String
        /// Small letters as they are in memory, for words without any special ones. Comparing those is many times quicker.
        let bytes: [UInt8]?
        init(_ text: String) { self.text = text; bytes = text.utf8.allSatisfy { $0 < 128 } ? text.utf8.map(small) : nil }
        func isIn(_ other: String) -> Bool {
            guard let bytes else { return other.range(of: text, options: .caseInsensitive) != nil }
            var other = other
            return other.withUTF8 { holds(bytes, UnsafeRawBufferPointer($0)) }
        }
    }
    private let phrase: Term, terms: [Term]
    public let list: [String]
    public init(_ typed: String) {
        phrase = Term(typed.trimmingCharacters(in: .whitespaces)); list = typed.split(whereSeparator: \.isWhitespace).map(String.init); terms = list.map(Term.init)
    }
    public var isEmpty: Bool { terms.isEmpty }
    /// A word that looks the same in a JSON file.
    var plainest: [UInt8]? { terms.compactMap(\.bytes).filter { $0.allSatisfy { $0 > 32 && $0 < 127 && $0 != 34 && $0 != 92 } }.max { $0.count < $1.count } }

    /// Every word is in one of these texts.
    public func areIn(_ texts: String...) -> Bool { terms.allSatisfy { t in texts.contains { t.isIn($0) } } }
    /// Every word is somewhere in these lines.
    public func areIn(lines: [String]) -> Bool { !isEmpty && terms.allSatisfy { t in lines.contains { t.isIn($0) } } }

    /// The line that fits best: one with all of it as it was typed, else one with the most of its words. The first such line, or the last.
    public func best(in lines: [String], fromEnd: Bool = false) -> Int? {
        guard !isEmpty else { return nil }
        var best: (line: Int, score: Int)?
        for k in lines.indices {
            let i = fromEnd ? lines.count - 1 - k : k, hits = terms.count { $0.isIn(lines[i]) }
            guard hits > 0 else { continue }
            let score = hits == terms.count && phrase.isIn(lines[i]) ? hits + 1 : hits
            if score > best?.score ?? 0 { best = (i, score); if score > terms.count { break } }
        }
        return best?.line
    }
}

/// What commands printed in the last thirty days. One file for each day, which only you can read.
public struct OutputLog: Sendable {
    public let folder: URL
    /// Bytes kept of one command, at most.
    public static let most = 200_000
    public static let days = 30.0

    public init(folder: URL) { self.folder = folder }

    /// The newest day first.
    var files: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "log" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    private func file(for day: Date) -> URL {
        let d = Calendar.current.dateComponents([.year, .month, .day], from: day)
        return folder.appendingPathComponent(String(format: "%04d-%02d-%02d.log", d.year!, d.month!, d.day!))
    }

    public func add(_ shown: Shown) throws {
        let file = file(for: shown.at), files = FileManager.default, encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var line = try encoder.encode(shown); line.append(10)
        if !files.fileExists(atPath: file.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard files.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        }
        let h = try FileHandle(forUpdating: file); defer { try? h.close() }
        let end = try h.seekToEnd()
        // After a crash the last line may be half there.
        if end > 0 { try h.seek(toOffset: end - 1); if try h.read(upToCount: 1) != Data([10]) { line.insert(10, at: 0) }; try h.seekToEnd() }
        try h.write(contentsOf: line)
    }

    /// Commands that fit, the latest first. Every word has to be in the command or in what it printed. Without any words, simply the latest.
    public func find(_ words: String, limit: Int = 60, isCancelled: () -> Bool = { false }) -> [Found] {
        // Looking for the longest word first makes it quick to skip what can't fit.
        let words = Words(words), needle = words.plainest, decoder = JSONDecoder()
        var found: [Found] = []
        for file in files {
            guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { continue }
            let isOver = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
                var end = bytes.count
                while end > 0 {
                    if found.count >= limit || isCancelled() { return true }
                    var start = end
                    while start > 0, bytes[start - 1] != 10 { start -= 1 }
                    defer { end = start - 1 }
                    let line = UnsafeRawBufferPointer(rebasing: bytes[start..<end])
                    guard !line.isEmpty, needle.map({ holds($0, line) }) ?? true, let s = try? decoder.decode(Shown.self, from: Data(line)) else { continue }
                    if words.areIn(s.command, s.text) { found.append(Found(shown: s, line: words.best(in: s.lines))) }
                }
                return false
            }
            if isOver { break }
        }
        return found
    }

    /// Days that are too old go. So do the oldest ones when there is too much, but never today.
    public func tidyUp(now: Date, most: Int = 400_000_000) {
        let oldest = file(for: now - Self.days * 86_400).lastPathComponent
        var sum = 0
        for (i, f) in files.enumerated() {
            sum += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if f.lastPathComponent < oldest || (i > 0 && sum > most) { try? FileManager.default.removeItem(at: f) }
        }
    }
    public func forget() { for f in files { try? FileManager.default.removeItem(at: f) } }
}

private func small(_ b: UInt8) -> UInt8 { b >= 65 && b <= 90 ? b + 32 : b }
private func holds(_ needle: [UInt8], _ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count >= needle.count else { return false }
    let first = needle[0], last = bytes.count - needle.count
    var i = 0
    while i <= last { if small(bytes[i]) == first, (1..<needle.count).allSatisfy({ small(bytes[i + $0]) == needle[$0] }) { return true }; i += 1 }
    return false
}
