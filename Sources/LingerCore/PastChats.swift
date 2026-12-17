import Foundation

/// A conversation with Claude that can be picked up again.
public struct PastChat: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var place: Place
    public var folder: String
    public var branch: String?
    public var title: String
    /// What was typed first. It often says more than the title.
    public var first: String
    /// When something last happened in it.
    public var at: Date

    public init(id: String, place: Place, folder: String, branch: String? = nil, title: String, first: String, at: Date) { self.id = id; self.place = place; self.folder = folder; self.branch = branch; self.title = title; self.first = first; self.at = at }

    /// From lines of the file Claude keeps it in: some from its start, some from its end. Nil when nothing was ever said.
    public init?(id: String, place: Place, at: Date, project: String? = nil, lines: some Collection<Data>) {
        guard OpenChat.isID(id) else { return nil }
        var folder: String?, branch: String?, given: String?, title: String?, first: String?
        for line in lines {
            // Most lines are long and say nothing about the chat itself.
            guard line.count < 400_000, Self.worthReading.contains(where: { line.range(of: $0) != nil }), let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            switch d["type"] as? String {
            case "custom-title": given = d["customTitle"] as? String ?? given
            case "agent-name": given = d["agentName"] as? String ?? given
            case "ai-title": title = d["aiTitle"] as? String ?? title
            case "summary": if title == nil { title = d["summary"] as? String }
            case "user":
                if (d["entrypoint"] as? String)?.hasPrefix("sdk") == true { return nil }
                if folder == nil { folder = d["cwd"] as? String }
                if let b = d["gitBranch"] as? String, !b.isEmpty, b != "HEAD" { branch = b }
                if first == nil, d["isMeta"] as? Bool != true, d["isSidechain"] as? Bool != true { first = Self.words(d) }
            default: continue
            }
        }
        // A long one goes on from a summary, and then nothing you typed may be in sight. It has a title by then.
        guard let folder = folder ?? lines.lazy.compactMap({ Self.folder(in: $0) }).first,
              let name = [given, title, first].lazy.compactMap({ $0.map { plain($0, limit: 100) } }).first(where: { !$0.isEmpty }) else { return nil }
        self.init(id: id, place: place, folder: Self.start(folder, project), branch: branch.map { plain($0, limit: 80) }, title: name, first: plain(first ?? "", limit: 300), at: at)
    }

    /// Nearly every line says where Claude was working at that time.
    private static func folder(in line: Data) -> String? {
        guard let key = line.range(of: Data(#""cwd":""#.utf8)) else { return nil }
        var end = key.upperBound
        while end < line.endIndex, line[end] != 34 { end += line[end] == 92 ? 2 : 1 }
        return end < line.endIndex ? try? JSONDecoder().decode(String.self, from: line[(key.upperBound - 1)...end]) : nil
    }

    /// A chat can only be picked up again from the folder it was started in, and it may be working further down by now. Claude keeps it in a folder named after the first one.
    private static func start(_ folder: String, _ project: String?) -> String {
        var f = folder
        while let project, f.count > 1 {
            if String(f.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }) == project { return f }
            f = (f as NSString).deletingLastPathComponent
        }
        return folder
    }

    private static let worthReading = ["user", "ai-title", "custom-title", "agent-name", "summary"].map { Data("\"type\":\"\($0)\"".utf8) }

    /// The words of a message, or nil when it is one of Claude's own notes.
    static func words(_ d: [String: Any]) -> String? {
        let content = (d["message"] as? [String: Any])?["content"]
        let text = content as? String ?? (content as? [[String: Any]])?.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: " ")
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return ["<", "Caveat:", "[Request interrupted", "This session is being continued"].contains(where: text.hasPrefix) ? nil : text
    }

    /// "shop on warehouse-dev, 2h ago"
    public func detail(home: String, now: Date) -> String {
        let ago = shortTime(now.timeIntervalSince(at)), name = folder == home ? "Home" : plain(folder.split(separator: "/").last.map(String.init) ?? "/", limit: 60)
        return name + (place == .mac ? "" : " on \(place.title)") + ", " + (ago == "now" ? "just now" : ago + " ago")
    }
}

/// Reads the chats on this Mac. Files that didn't change aren't opened again.
public struct ChatReader: Sendable {
    private let folder: URL
    private var known: [String: (at: Date, size: Int, chat: PastChat?)] = [:]
    /// Files read so far, for the tests.
    private(set) var opened = 0
    /// Claude itself looks for a chat's title in this much from the end.
    static let part = 65536
    public init(folder: URL) { self.folder = folder }

    /// Where the file of a chat is.
    public private(set) var files: [String: URL] = [:]

    /// The latest first.
    public mutating func read() -> [PastChat] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let projects = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var found: [PastChat] = []
        files = [:]
        for file in projects.flatMap({ (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: Array(keys))) ?? [] }) where file.pathExtension == "jsonl" {
            let id = file.deletingPathExtension().lastPathComponent
            guard OpenChat.isID(id), let v = try? file.resourceValues(forKeys: keys), let at = v.contentModificationDate, let size = v.fileSize else { continue }
            if let k = known[file.path], k.at == at, k.size == size { if let c = k.chat { found.append(c); files[c.id] = file }; continue }
            opened += 1
            let (start, end) = Self.ends(of: file, size: size)
            let chat = PastChat(id: id, place: .mac, at: lastMessage(in: end.isEmpty ? start : end, before: at), project: file.deletingLastPathComponent().lastPathComponent, lines: (start + Data([10]) + end).split(separator: 10).map { Data($0) })
            known[file.path] = (at, size, chat)
            if let chat { found.append(chat); files[id] = file }
        }
        return found.sorted { $0.at > $1.at }
    }
    public func readOnce() -> [PastChat] { var copy = self; return copy.read() }

    /// The first and the last lines. What is cut in half at the edges can't be read and is skipped later.
    private static func ends(of file: URL, size: Int) -> (Data, Data) {
        guard let h = try? FileHandle(forReadingFrom: file) else { return (Data(), Data()) }
        defer { try? h.close() }
        let start = (try? h.read(upToCount: part)) ?? Data()
        guard size > part else { return (start, Data()) }
        try? h.seek(toOffset: UInt64(max(part, size - part)))
        return (start, (try? h.read(upToCount: part)) ?? Data())
    }
}

/// When something was last said, from the end of a chat's file. Claude also writes to the files of chats nobody touches, so the file's own date is only the latest it can be.
func lastMessage(in data: Data, before date: Date) -> Date {
    let mark = Data(#""timestamp":""#.utf8), style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    var latest: Date?, from = data.startIndex
    while let r = data.range(of: mark, in: from..<data.endIndex) {
        from = r.upperBound
        guard let end = data[from...].firstIndex(of: 34), end - from < 40, let t = try? Date(String(decoding: data[from..<end], as: UTF8.self), strategy: style), t <= date + 60 else { continue }
        latest = max(latest ?? t, t)
    }
    return latest ?? date
}

/// What a machine says about its chats.
public struct MachineChats: Sendable {
    public var chats: [PastChat] = []
    /// Open right now.
    public var open: [OpenChat] = []
    /// Every process and the one that started it.
    public var parents: [Int32: Int32] = [:]
    /// The terminals that run there, as Keeper lists them.
    public var terminals = ""

    /// Which of them is open in which terminal of ours.
    public var byTerminal: [String: OpenChat] { OpenChat.byTerminal(open, shells: Dictionary(Running.list(terminals).map { ($0.pid, $0.id) }, uniquingKeysWith: { a, _ in a })) { parents[$0] } }

    /// Reads what `MachineScript.chats` printed.
    public init(_ output: String, machine: String) {
        for (name, lines) in parts(output) {
            switch name {
            case "chat":
                guard lines.count > 2, let written = Double(lines[1]) else { continue }
                let file = URL(fileURLWithPath: lines[0]), id = file.deletingPathExtension().lastPathComponent
                if let c = PastChat(id: id, place: .machine(machine), at: lastMessage(in: Data(lines[2].utf8), before: Date(timeIntervalSince1970: written)), project: file.deletingLastPathComponent().lastPathComponent, lines: lines.dropFirst(2).lazy.map { Data($0.utf8) }) { chats.append(c) }
            case "open": open = lines.compactMap { OpenChat(note: Data($0.utf8)) }
            case "processes": for l in lines { let n = l.split(separator: " ").compactMap { Int32($0) }; if n.count == 2 { parents[n[0]] = n[1] } }
            case "terminals": terminals = lines.joined(separator: "\n")
            default: break
            }
        }
        chats.sort { $0.at > $1.at }
    }
}

extension MachineScript {
    /// Only reads: the latest chats there, which of them are open, and in which terminal. A handful of programs for all chats together, because starting some for each takes long.
    public static let chats = wrap(start + part + """
    if cd "$HOME/.claude/projects" 2>/dev/null; then F=$(ls -1t ./*/*.jsonl 2>/dev/null | head -n 150); [ -n "$F" ] && { \
    each() { printf "%s\\n" "$F" | tr "\\n" "\\0" | LC_ALL=C xargs -0 "$@" 2>/dev/null; }; \
    { echo @times; each stat -c "%Y %n" || each stat -f "%m %N"; echo @starts; each head -c \(ChatReader.part) /dev/null; echo; echo @ends; each tail -c \(ChatReader.part) /dev/null; echo; } | LC_ALL=C awk '\
    /^@(times|starts|ends)$/ { where = $0; next } \
    where == "@times" { if ($1 ~ /^[0-9]+$/) { f = substr($0, index($0, " ") + 1); order[++c] = f; time[f] = $1 } next } \
    /^==> .* <==$/ { f = substr($0, 5, length($0) - 8); next } \
    !(f in place) && match($0, /"cwd":"[^"]*"/) { s = substr($0, RSTART, RLENGTH); \
    if (match($0, /"gitBranch":"[^"]*"/)) s = s "," substr($0, RSTART, RLENGTH); if (match($0, /"entrypoint":"[^"]*"/)) s = s "," substr($0, RSTART, RLENGTH); place[f] = s } \
    where == "@ends" { s = $0; while (match(s, /"timestamp":"[^"]*"/)) { if (RLENGTH < 60) said[f, saids[f]++ % 40] = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH) } } \
    length($0) < 20000 && /"type":"(user|ai-title|custom-title|agent-name|summary)"/ && $0 !~ /tool_use_id/ { n = lines[f]++; if (n < 4) first[f, n] = $0; else last[f, n % 8] = $0 } \
    END { for (i = 1; i <= c; i++) { f = order[i]; printf "\\036chat\\n%s\\n%s\\n", f, time[f]; \
    n = saids[f]; for (k = n > 40 ? n - 40 : 0; k < n; k++) printf "%s ", said[f, k % 40]; print ""; \
    if (f in place) print "{\\"type\\":\\"user\\",\\"isMeta\\":true," place[f] "}"; \
    n = lines[f]; for (k = 0; k < n && k < 4; k++) print first[f, k]; for (k = n > 12 ? n - 8 : 4; k < n; k++) print last[f, k % 8] } }'; \
    }; fi; \
    p open; for f in "$HOME"/.claude/sessions/*.json; do n="${f##*/}"; kill -0 "${n%.json}" 2>/dev/null && { tr -d "\\n" < "$f"; echo; }; done; \
    p processes; ps -e -o pid= -o ppid=; p terminals; [ -x "$Z" ] && "$Z" list; true
    """)
}

/// Chats by how long ago they were.
public func chatDays(_ chats: [PastChat], now: Date, calendar: Calendar = .current) -> [(title: String, chats: [PastChat])] {
    let today = calendar.startOfDay(for: now), yesterday = calendar.date(byAdding: .day, value: -1, to: today)!, week = calendar.date(byAdding: .day, value: -6, to: today)!
    let groups = Dictionary(grouping: chats.sorted { $0.at > $1.at }) { $0.at >= today ? 0 : $0.at >= yesterday ? 1 : $0.at >= week ? 2 : 3 }
    return ["Today", "Yesterday", "Last 7 Days", "Earlier"].enumerated().compactMap { i, title in groups[i].map { (title, $0) } }
}

public func findChats(_ chats: [PastChat], _ query: String) -> [PastChat] {
    ranked(chats, by: query) { [$0.title, $0.folder.split(separator: "/").last.map(String.init) ?? "", $0.place == .mac ? "" : $0.place.title, $0.first] }
}

/// Looks through everything that was said in a chat. Gives the first message with all these words, shortened to the part around them.
public func said(_ words: String, in file: URL) -> String? {
    let terms = words.split(whereSeparator: \.isWhitespace).map(String.init)
    guard let longest = terms.max(by: { $0.utf8.count < $1.utf8.count }), let data = try? Data(contentsOf: file, options: .alwaysMapped), data.count >= longest.utf8.count else { return nil }
    func small(_ b: UInt8) -> UInt8 { b >= 65 && b <= 90 ? b + 32 : b }
    let needle = longest.utf8.map(small)
    return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> String? in
        var i = 0
        let last = bytes.count - needle.count, first = needle[0]
        while i <= last {
            guard small(bytes[i]) == first, (1..<needle.count).allSatisfy({ small(bytes[i + $0]) == needle[$0] }) else { i += 1; continue }
            var start = i, end = i
            while start > 0, bytes[start - 1] != 10 { start -= 1 }
            while end < bytes.count, bytes[end] != 10 { end += 1 }
            i = end + 1
            let line = Data(bytes[start..<min(end, start + 2_000_000)])
            guard let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any], ["user", "assistant"].contains(d["type"] as? String), let text = PastChat.words(d), terms.allSatisfy({ beginning($0, in: text) != nil }) else { continue }
            return around(longest, in: plain(text, limit: 100_000))
        }
        return nil
    }
}

/// Where a word starts with these letters. Chats are so full of words that the middle of one is never what you meant.
private func beginning(_ word: String, in text: String) -> Range<String.Index>? {
    var from = text.startIndex
    while let r = text.range(of: word, options: .caseInsensitive, range: from..<text.endIndex) {
        guard r.lowerBound > text.startIndex, let first = word.first, first.isLetter || first.isNumber else { return r }
        let before = text[text.index(before: r.lowerBound)], here = text[r.lowerBound]
        if !(before.isLetter || before.isNumber) || (here.isUppercase && before.isLowercase) || (here.isLetter && before.isNumber) { return r }
        from = text.index(after: r.lowerBound)
    }
    return nil
}

/// The part of a text around a word, about as long as fits in a row.
private func around(_ word: String, in text: String) -> String {
    guard text.count > 120, let r = beginning(word, in: text) else { return text }
    var from = text.index(r.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
    let to = text.index(r.upperBound, offsetBy: 70, limitedBy: text.endIndex) ?? text.endIndex
    if from > text.startIndex, let space = text[from..<r.lowerBound].firstIndex(of: " ") { from = text.index(after: space) }
    return (from > text.startIndex ? "…" : "") + text[from..<to].trimmingCharacters(in: .whitespaces) + (to < text.endIndex ? "…" : "")
}
