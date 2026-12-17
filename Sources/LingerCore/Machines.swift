import Foundation

/// A machine named in the SSH settings file.
public struct Machine: Equatable, Sendable { public let name: String; public var address: String? }

/// Reads the names in `~/.ssh/config`. It is never written to.
public enum SSHConfig {
    /// One line as keyword and values. Both `Key value` and `Key=value` are allowed, and values may be quoted.
    private static func words(_ line: Substring) -> [String] {
        var out: [String] = [], word = "", isQuoted = false, hasWord = false
        for c in line {
            if c == "\"" { isQuoted.toggle(); hasWord = true; continue }
            if !isQuoted, c == " " || c == "\t" || (c == "=" && out.isEmpty) || (c == "=" && out.count == 1 && !hasWord) { if hasWord { out.append(word); word = ""; hasWord = false }; continue }
            if !isQuoted, c == "#", !hasWord { break }
            word.append(c); hasWord = true
        }
        if hasWord { out.append(word) }
        return out
    }

    public static func machines(in text: String) -> [Machine] { machines(text, include: { _ in [] }) }

    private static func machines(_ text: String, include: (String) -> [Machine]) -> [Machine] {
        var all: [Machine] = [], current: Range<Int> = 0..<0
        for line in text.split(whereSeparator: \.isNewline) {
            let w = words(line)
            guard let key = w.first?.lowercased(), w.count > 1 else { continue }
            switch key {
            case "host":
                let names = w.dropFirst().filter { n in !n.contains(where: { "*?!".contains($0) }) && !all.contains { $0.name == n } }
                current = all.count..<(all.count + names.count)
                all += names.map { Machine(name: $0) }
            case "match": current = all.count..<all.count
            case "hostname": for i in current where all[i].address == nil { all[i].address = w[1] }
            case "include":
                for pattern in w.dropFirst() { for m in include(pattern) where !all.contains(where: { $0.name == m.name }) { all.append(m) } }
                current = all.count..<all.count
            default: break
            }
        }
        return all
    }

    public static func machines(at path: String, home: String, read: (String) -> String? = text, list: (String) -> [String] = files) -> [Machine] { self.read(path, home: home, read: read, list: list).machines }

    /// `places`: where something has to change before there can be others. These are the files, and the folders where one can take the place of another or come along.
    public static func read(_ path: String, home: String, read: (String) -> String? = text, list: (String) -> [String] = files) -> (machines: [Machine], places: [String]) {
        var visited: Set<String> = [], places: Set<String> = []
        func note(_ path: String) { places.insert(path); places.insert(NSString(string: path).deletingLastPathComponent) }
        func load(_ path: String) -> [Machine] {
            guard visited.insert(path).inserted else { return [] }
            note(path); guard let text = read(path) else { return [] }
            return machines(text) { pattern in
                let full = pattern.hasPrefix("~/") ? home + pattern.dropFirst() : pattern.hasPrefix("/") ? pattern : home + "/.ssh/" + pattern
                let parts = full.split(separator: "/"), fixed = parts.prefix { !$0.contains { "*?[".contains($0) } }
                if fixed.count == parts.count { note(full) } else { places.insert("/" + fixed.joined(separator: "/")) }
                return list(full).flatMap(load)
            }
        }
        return (load(path), places.sorted())
    }
    public static func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    /// Files that match a pattern such as `config.d/*`.
    public static func files(_ pattern: String) -> [String] {
        var g = glob_t(); defer { globfree(&g) }
        guard glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }
}

/// Which machines have been there before, and which ones get used here.
public struct MachineMemory: Codable, Equatable, Sendable {
    /// Nil when there haven't been any yet.
    private var seen: [String]?
    /// Since when. Only those that nobody has opened yet, and only for two weeks.
    public private(set) var new: [String: Date] = [:]
    /// The latest is the last one.
    public private(set) var opened: [String] = []
    /// The whole list stays open.
    public var showsAll = false

    public init() {}

    /// These are in the settings now. While they are being written there can be fewer for a moment, so one that has been there once never becomes new again.
    public mutating func look(at names: [String], _ now: Date = Date()) {
        new = new.filter { now.timeIntervalSince($0.value) < 14 * 86400 }
        guard !names.isEmpty else { return }
        guard let seen else { seen = names; return }
        let old = Set(seen), more = names.filter { !old.contains($0) }
        for n in more { new[n] = now }; if !more.isEmpty { self.seen = seen + more }
    }
    public mutating func open(_ name: String) { new[name] = nil; opened.append(name); if opened.count > 200 { opened.removeFirst(opened.count - 200) } }
    /// Someone who has just added a machine is looking for that one. After that, the most used.
    public func order(_ names: [String], history: [String]) -> [String] {
        names.filter { new[$0] != nil } + rankMachines(names.filter { new[$0] == nil }, history: history + opened.map { "ssh " + $0 })
    }

    enum CodingKeys: String, CodingKey { case seen, new, opened, showsAll }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seen = try? c.decode([String].self, forKey: .seen); new = (try? c.decode([String: Date].self, forKey: .new)) ?? [:]; opened = (try? c.decode([String].self, forKey: .opened)) ?? []; showsAll = (try? c.decode(Bool.self, forKey: .showsAll)) ?? false
    }
}

/// The machines used most come first. A use counts half as much after another 400 commands.
public func rankMachines(_ names: [String], history: [String]) -> [String] {
    var score: [String: Double] = [:]
    for (i, line) in history.enumerated() where line.hasPrefix("ssh ") {
        let words = line.split(separator: " ").dropFirst().map(String.init)
        if let name = words.first(where: names.contains) { score[name, default: 0] += pow(0.5, Double(history.count - i) / 400) }
    }
    return names.enumerated().sorted { (score[$0.element] ?? 0, -$0.offset) > (score[$1.element] ?? 0, -$1.offset) }.map(\.element)
}

/// Safe inside any shell's command line.
public func shellQuoted(_ text: String) -> String {
    if !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_./:=@,+%".contains($0)) }) { return text }
    return "'" + text.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'"
}
/// Its letters, and every sign of the keyboard by itself. For Swift, an apostrophe with an accent on it is one letter, and so is a semicolon behind some letters of other scripts. Whoever reads this after us sees the sign all the same.
func signs(of text: String) -> [Character] {
    text.flatMap { c -> [Character] in
        let all = c.unicodeScalars; guard all.count > 1, all.contains(where: { $0.isASCII && !Character($0).isLetter && !Character($0).isNumber }) else { return [c] }
        return all.map(Character.init)
    }
}

/// How to reach a machine: what was typed after `ssh`, and what Linger adds to keep the connection healthy.
public struct SSHCommand: Equatable, Sendable {
    public var machine: String
    public var options: [String]
    public init(machine: String, options: [String] = []) { self.machine = machine; self.options = options }

    public init?(typed: [String], in folder: String? = nil, isFile: (String) -> Bool = { _ in false }) {
        guard let last = typed.last, !last.hasPrefix("-"), typed.count == 1 || typed[typed.count - 2].count != 2 || !"piloJFbcmB".contains(typed[typed.count - 2].last!) else { return nil }
        var options = Array(typed.dropLast())
        // ssh runs in another folder than the one this was typed in.
        func placed(_ path: Substring) -> String? { guard let folder, !path.isEmpty, path.first != "/", path.first != "~" else { return nil }; let whole = NSString(string: folder + "/" + path).standardizingPath; return isFile(whole) ? whole : nil }
        for i in options.indices {
            let o = options[i], before = i > 0 ? options[i - 1] : ""
            if ["-i", "-F"].contains(before) { options[i] = placed(o[...]) ?? o }
            else if o.hasPrefix("-i") || o.hasPrefix("-F"), o.count > 2 { options[i] = placed(o.dropFirst(2)).map { o.prefix(2) + $0 } ?? o }
            else if before == "-o" || o.hasPrefix("-o"), let equals = o.firstIndex(of: "="), ["identityfile", "certificatefile", "userknownhostsfile"].contains(where: { o[..<equals].lowercased().hasSuffix($0) }) { options[i] = placed(o[o.index(after: equals)...]).map { o[...equals] + $0 } ?? o }
        }
        self.init(machine: last, options: options)
    }

    /// Short, because the path of a connection must be. The same machine with the same options shares one.
    private var connectionName: String {
        let hash = (options + [machine]).joined(separator: "\0").utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        return String(format: "%08x", hash)
    }

    /// `slot`: a connection carries ten terminals at most, so the next ones share another.
    public func arguments(socketFolder: String, slot: Int, log: String?, isPatient: Bool = false, remote: String, terminal: Bool) -> [String] {
        // Work that would be lost with the connection deserves more patience than work that waits for us.
        var a = ["-o", "ServerAliveInterval=\(isPatient ? 15 : 5)", "-o", "ServerAliveCountMax=\(isPatient ? 12 : 3)", "-o", "ConnectTimeout=10",
                 "-o", "RemoteCommand=none", "-o", "ControlMaster=auto", "-o", "ControlPath=\(socketFolder)/\(connectionName)\(slot == 0 ? "a" : "b")", "-o", "ControlPersist=120"]
        if let log { a += ["-E", log] }
        a += terminal ? ["-t"] : ["-T", "-o", "BatchMode=yes"]
        return a + options + [machine, remote]
    }
}

extension SSHCommand {
    /// Only a connection, for `lead`. It goes on by itself once it works. `socket` is how to ask for it later.
    /// Ports that your SSH settings name for this machine are left out, because a terminal that is open there has them already.
    public func tunnel(socket: String, log: String) -> [String] {
        ["-f", "-N", "-T", "-M", "-S", socket, "-E", log, "-o", "ControlPersist=no", "-o", "BatchMode=yes", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3", "-o", "ConnectTimeout=10", "-o", "RemoteCommand=none", "-o", "ClearAllForwardings=yes"] + options + [machine]
    }
    /// What connects to the port `local` on this Mac comes out at `host` and `port`, as seen from the machine behind `socket`.
    public static func lead(from local: Int, to host: String, _ port: Int, socket: String) -> [String] {
        ["-F", "/dev/null", "-S", socket, "-O", "forward", "-L", "127.0.0.1:\(local):\(host.contains(":") ? "[\(host)]" : host):\(port)", "x"]
    }
}

/// Where a way through a machine leads.
public struct Way: Hashable, Sendable {
    public var machine: String, host: String, port: Int
    public init(machine: String, host: String, port: Int) { self.machine = machine; self.host = host; self.port = port }

    private var start: String {
        let hash = "\(machine)\0\(host)\0\(port)".utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return "way-" + String(String(repeating: "0", count: 8) + String(hash, radix: 36)).suffix(8) + "-"
    }
    /// What its connection is called: where it leads, and the port on this Mac.
    public func name(local: Int) -> String { start + String(local) }
    /// The port it already has, if one of these is for it.
    public func local(in names: [String]) -> Int? { names.filter { $0.hasPrefix(start) }.compactMap(Self.local).min() }
    public static func local(of name: String) -> Int? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "way" && parts[1].count == 8 ? Int(parts[2]) : nil
    }
}

/// Decides what to do when a connection ends.
public struct Reconnect: Sendable {
    public enum Step: Equatable, Sendable {
        case again(after: Double)
        /// The person on the machine is done.
        case over
        case failed(String)
    }
    /// How far a connection came before it ended.
    public enum Reached: Sendable {
        case nothing
        /// An ordinary login.
        case login
        /// A terminal that the helper keeps.
        case kept
    }
    private var worked: Bool, tries = 0
    /// `worked`: this terminal has been connected before.
    public init(worked: Bool = false) { self.worked = worked }

    public mutating func connected() { worked = true; tries = 0 }
    /// Something changed for the better, such as a new network.
    public mutating func hurry() { tries = 0 }

    /// `code` is nil when ssh didn't end by itself. 255 is ssh's own "the connection failed"; anything else comes from the machine.
    public mutating func ended(code: Int32?, log: String, reached: Reached) -> Step {
        if let code, code != 255 {
            switch reached {
            case .login: return .over
            // The helper ends with 0 when the shell inside has ended, and with something else only when it can't do its own work.
            case .kept: return code == 0 ? .over : .failed("This terminal can't be opened right now. What runs in it most likely goes on.")
            case .nothing: return .failed("The machine closed the connection right away.")
            }
        }
        let says = { (text: String) in log.range(of: text, options: .caseInsensitive) != nil }
        if says("REMOTE HOST IDENTIFICATION HAS CHANGED") { return .failed("The machine's identity has changed since last time. SSH blocks this until you check it.") }
        if says("Host key verification failed") { return .failed("The machine's identity could not be confirmed.") }
        if says("Permission denied") || says("Too many authentication failures") { return .failed("The machine didn't accept your key or password.") }
        if worked {
            defer { tries += 1 }
            return .again(after: [0, 1, 2, 4, 8][safe: tries] ?? 15)
        }
        if says("Could not resolve hostname") { return .failed("No machine with this name was found.") }
        if says("Connection refused") { return .failed("The machine refuses SSH connections.") }
        if says("unreachable") || says("Network is down") { return .failed("This Mac is offline.") }
        if says("timed out") || says("Timeout") { return .failed("The machine doesn't answer.") }
        let last = log.split(whereSeparator: \.isNewline).last.map { plain(String($0), limit: 160) } ?? ""
        return .failed(last.isEmpty ? "The connection failed." : last)
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
