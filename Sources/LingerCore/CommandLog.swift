import Foundation

/// What was run where, to offer it again.
public struct CommandLog: Codable, Equatable, Sendable {
    struct Use: Codable, Equatable, Sendable {
        var count = 0
        var last = Date.distantPast
        /// How often in which folder.
        var folders: [String: Int] = [:]
        /// The shell didn't find the command, so it was a slip.
        var isMissing: Bool?
    }
    /// More than this many per place are never kept.
    public static let most = 4000

    private var places: [String: [String: Use]] = [:]
    private var learned: Set<String> = []
    /// How often a word was used with a command. Worked out from the rest, so it isn't saved.
    private var follows: [String: [String: Int]] = [:]

    public init() {}
    private enum CodingKeys: CodingKey { case places, learned }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        places = try c.decode([String: [String: Use]].self, forKey: .places)
        learned = (try? c.decode(Set<String>.self, forKey: .learned)) ?? []
        for (place, uses) in places { for (line, use) in uses { count(line, use.count, place) } }
    }
    public static func == (a: Self, b: Self) -> Bool { a.places == b.places && a.learned == b.learned }

    /// Remembers a command, unless it looks like it holds a secret or starts with a space.
    public mutating func add(_ command: String, place: String, folder: String?, at time: Date) {
        guard let line = Self.worthKeeping(command) else { return }
        var use = places[place]?[line] ?? Use()
        use.count += 1; use.last = max(use.last, time); use.isMissing = nil
        if let folder { use.folders[folder, default: 0] += 1 }
        places[place, default: [:]][line] = use
        count(line, 1, place)
        if places[place]!.count > Self.most, let oldest = places[place]!.min(by: { $0.value.last < $1.value.last }) {
            places[place]![oldest.key] = nil
            count(oldest.key, -oldest.value.count, place)
        }
    }

    public mutating func ended(_ command: String, place: String, code: Int) {
        if let line = Self.worthKeeping(command), places[place]?[line] != nil { places[place]![line]!.isMissing = code == 127 ? true : nil }
    }

    /// Takes over what the shell itself remembers, once per place. Lines without a time count as a little older than the next one.
    public mutating func learn(_ lines: [(command: String, at: Date?)], place: String, now: Date) {
        guard learned.insert(place).inserted else { return }
        var time = now - 86_400
        var all: [(String, Date)] = []
        for line in lines.reversed() { time = line.at.map { min($0, time) } ?? time - 600; all.append((line.command, time)) }
        for (line, time) in all.reversed() { add(line, place: place, folder: nil, at: time) }
    }
    /// Forgets every command, and doesn't go and learn the old ones again.
    public mutating func forget() { places = [:]; follows = [:] }
    public func hasLearned(_ place: String) -> Bool { learned.contains(place) }

    /// Commands that go on from what was typed, the likeliest first.
    public func begins(with typed: String, place: String, folder: String?, now: Date) -> [String] {
        guard !typed.isEmpty, let uses = places[place] else { return [] }
        return uses.filter { $0.value.isMissing != true && $0.key.utf8.count > typed.utf8.count && $0.key.hasPrefix(typed) }
            .map { line, use -> (String, Double) in
                let days = max(0, now.timeIntervalSince(use.last)) / 86_400
                return (line, log2(1 + Double(use.count)) / (1 + days / 10) * (folder.map { use.folders[$0] != nil } == true ? 4 : 1))
            }
            .sorted { ($0.1, $1.0) > ($1.1, $0.0) }.map(\.0)
    }

    /// Folders in which something was run, the latest first.
    public func folders(place: String) -> [String] {
        var last: [String: Date] = [:]
        for use in (places[place] ?? [:]).values { for folder in use.folders.keys { last[folder] = max(last[folder] ?? .distantPast, use.last) } }
        return last.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    public func wasRun(_ line: String, place: String, folder: String?) -> Bool { folder.flatMap { places[place]?[line]?.folders[$0] } != nil }

    public func uses(of word: String, after command: String, place: String) -> Int { follows[place]?[command + "\n" + word] ?? 0 }

    private mutating func count(_ line: String, _ n: Int, _ place: String) {
        let words = Typed(line).words
        for word in Set(words.dropFirst()) where !word.isEmpty { follows[place, default: [:]][words[0] + "\n" + word, default: 0] += n }
    }

    private static func worthKeeping(_ command: String) -> String? {
        let line = onOneLine(command).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, command.first?.isWhitespace == false, line.utf8.count <= 500, !holdsKeys(line), !looksSecret(line) else { return nil }
        // With an odd one at its end, the shell would wait for more.
        guard line.reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2) else { return nil }
        return line
    }

    /// Long commands are often pasted in pieces, with a backslash at the end of each line.
    private static func onOneLine(_ command: String) -> String {
        var line = command
        while let joint = line.range(of: "[ \\t]*\\\\\\n[ \\t]*", options: .regularExpression) { line.replaceSubrange(joint, with: line[joint].count > 2 ? " " : "") }
        return line
    }
}

/// The lines of a shell's own history file, oldest first.
public func shellHistory(_ data: Data) -> [(command: String, at: Date?)] {
    var result: [(String, Date?)] = [], open: String?, time: Date?
    for bytes in data.split(separator: 10) {
        // zsh writes some bytes in its own way. Such a line is not valid text as it stands.
        var line = String(data: bytes, encoding: .utf8) ?? String(decoding: plainBytes(bytes), as: UTF8.self)
        if open == nil {
            if line.hasPrefix("#") { time = Double(line.dropFirst()).map { Date(timeIntervalSince1970: $0) }; continue }
            if line.hasPrefix(": "), let semicolon = line.firstIndex(of: ";"), let t = Double(line.dropFirst(2).prefix { $0 != ":" }) { time = Date(timeIntervalSince1970: t); line = String(line[line.index(after: semicolon)...]) }
        }
        let whole = open.map { $0 + "\n" + line } ?? line
        if whole.hasSuffix("\\") { open = String(whole.dropLast()); continue }
        open = nil
        if !whole.isEmpty { result.append((whole, time)) }
        time = nil
    }
    return result
}

private func plainBytes(_ bytes: Data) -> [UInt8] {
    var plain: [UInt8] = [], isNext = false
    for b in bytes { if isNext { plain.append(b ^ 0x20); isNext = false } else if b == 0x83 { isNext = true } else { plain.append(b) } }
    return plain
}
