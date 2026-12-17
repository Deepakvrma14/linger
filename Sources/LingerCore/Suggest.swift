import Foundation

/// What is around the line being typed.
public struct Surroundings {
    public struct Item: Equatable, Sendable { public var name: String, isFolder: Bool; public init(name: String, isFolder: Bool) { self.name = name; self.isFolder = isFolder } }
    public var place: String, folder: String?, home: String
    /// What is in a folder. Nil while that isn't known yet.
    public var list: (String) -> [Item]? = { _ in nil }
    /// The latest first. Nil when it isn't known.
    public var branches: [String]?
    public var scripts: [(name: String, text: String)]?
    /// The most used first.
    public var machines: [String] = []
    public var services: [String] = []
    public struct Chat: Equatable, Sendable { public var id: String, title: String, detail: String; public init(id: String, title: String, detail: String) { self.id = id; self.title = title; self.detail = detail } }
    /// Earlier conversations with Claude in this folder, the latest first.
    public var chats: [Chat] = []
    /// Every command there is, or empty when that isn't known.
    public var commands: Set<String> = []
    public init(place: String, folder: String?, home: String) { self.place = place; self.folder = folder; self.home = home }
}

public struct Suggestion: Equatable, Sendable {
    public enum Kind: Sendable { case before, command, option, folder, file, branch, machine, script, service, chat, fix }
    public var kind: Kind, title: String, detail: String
    /// The whole line once this is taken.
    public var line: String
    public init(kind: Kind, title: String, detail: String = "", line: String) { self.kind = kind; self.title = title; self.detail = detail; self.line = line }
}

public struct Suggestions: Equatable, Sendable {
    /// Shown in grey right after the cursor.
    public var ghost = ""
    public var list: [Suggestion] = []
    public init(ghost: String = "", list: [Suggestion] = []) { self.ghost = ghost; self.list = list }
}

/// Works out what could come next on a command line.
public struct Suggester {
    public static let most = 6
    let log: CommandLog, around: Surroundings, now: Date
    private let guide = CommandGuide.everyday
    public init(log: CommandLog, around: Surroundings, now: Date) { self.log = log; self.around = around; self.now = now }

    public func suggest(_ typed: String) -> Suggestions {
        guard !typed.allSatisfy(\.isWhitespace) else { return Suggestions() }
        let t = Typed(typed), isFirst = t.words.count == 1 && !t.isFile
        let before = Array(log.begins(with: typed, place: around.place, folder: around.folder, now: now).lazy.filter { !$0.contains("  ") && fits($0) }.prefix(4))
        let next = candidates(t, typed)
        var ghost = ""
        if let line = before.first { ghost = String(line.dropFirst(typed.count)) }
        else if !t.word.isEmpty, let line = next.first(where: { $0.kind != .chat && $0.line.hasPrefix(typed) && $0.line != typed })?.line { ghost = String(line.dropFirst(typed.count)) }
        // While the first word is being written, a list would only be in the way.
        guard !isFirst else {
            if ghost.isEmpty, let line = corrected(typed) { return Suggestions(list: [fix(line)]) }
            return Suggestions(ghost: ghost)
        }
        // What the grey text already says isn't said twice.
        let shown = typed + ghost
        var list = next.filter { !shown.hasPrefix($0.line) }
        if list.count < 3 { for line in before.dropFirst() where !list.contains(where: { $0.line == line }) { list.append(Suggestion(kind: .before, title: line, line: line)) } }
        if list.isEmpty, ghost.isEmpty, let line = corrected(typed) { list = [fix(line)] }
        return Suggestions(ghost: ghost, list: Array(list.prefix(Self.most)))
    }

    private func fix(_ line: String) -> Suggestion { Suggestion(kind: .fix, title: line, detail: "Did you mean this?", line: line) }

    // MARK: What can come here

    private func candidates(_ t: Typed, _ typed: String) -> [Suggestion] {
        let stem = String(typed.dropLast(t.raw.count)), word = t.word, command = t.words[0]
        func take(_ kind: Suggestion.Kind, _ name: String, _ text: String = "") -> Suggestion { Suggestion(kind: kind, title: name, detail: text, line: stem + name) }
        /// For names that others have given, written so that the shell takes them for nothing else.
        func quoted(_ kind: Suggestion.Kind, _ name: String, _ text: String = "", end: String = "") -> Suggestion? {
            spelled(name, in: t.quote).map { Suggestion(kind: kind, title: name + end, detail: text, line: stem + (t.quote.map(String.init) ?? "") + $0 + end) }
        }
        if t.isFile { return paths(t, stem, onlyFolders: false, command: command) }
        if t.words.count == 1 {
            if word.contains("/") { return paths(t, stem, onlyFolders: false, command: "") }
            guard word.count >= 2, t.quote == nil, !isCommand(word) else { return [] }
            return (guide.names + around.commands.sorted { ($0.count, $0) < ($1.count, $1) }).filter { $0.hasPrefix(word) }.prefix(Self.most).map { take(.command, $0) }
        }
        let place = walk(t.words.dropLast())
        func used(_ names: [Suggestion]) -> [Suggestion] {
            names.enumerated().map { ($0.offset, log.uses(of: $0.element.title, after: command, place: around.place), $0.element) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }.map(\.2)
        }
        if place.wants == nil, word.hasPrefix("-"), t.quote == nil {
            return used((place.entry?.rows ?? []).filter { $0.isOption && $0.name.hasPrefix(word) && !t.words.dropLast().contains($0.name) }.map { take(.option, $0.name, $0.text) })
        }
        var found: [Suggestion] = []
        if place.isFirstArgument, place.wants == nil, t.quote == nil { found = used((place.entry?.rows ?? []).filter { !$0.isOption && $0.name.hasPrefix(word) }.map { take(.command, $0.name, $0.text) }) }
        switch place.wants ?? place.takes {
        case .folder?: found += paths(t, stem, onlyFolders: true, command: command)
        case .file?: if !word.isEmpty { found += paths(t, stem, onlyFolders: false, command: command) }
        case .copy?:
            if !word.contains("/") { found += around.machines.filter { $0.hasPrefix(word) && !word.isEmpty }.compactMap { quoted(.machine, $0, end: ":") } }
            if !word.isEmpty { found += paths(t, stem, onlyFolders: false, command: command) }
        case .branch?: found += ranked(around.branches ?? [], by: word) { [$0] }.compactMap { quoted(.branch, $0) }
        case .machine?: found += ranked(around.machines, by: word) { [$0] }.compactMap { quoted(.machine, $0) }
        case .script?: found += used(ranked(around.scripts ?? [], by: word) { [$0.name] }.compactMap { quoted(.script, $0.name, $0.text) })
        case .service?: found += ranked(around.services, by: word) { [$0] }.compactMap { quoted(.service, $0) }
        case .one(let names)?: found += names.filter { $0.hasPrefix(word) }.map { take(.option, $0) }
        case .chat?: found += ranked(around.chats, by: word) { [$0.title, $0.id] }.compactMap { c in spelled(c.id, in: nil).map { Suggestion(kind: .chat, title: c.title, detail: c.detail, line: stem + $0) } }
        case .any?, .new?: break
        case nil: if place.entry == nil ? !word.isEmpty : word.contains("/") || word.hasPrefix("~") || word.hasPrefix(".") { found += paths(t, stem, onlyFolders: false, command: command) }
        }
        return found
    }

    private func paths(_ t: Typed, _ stem: String, onlyFolders: Bool, command: String) -> [Suggestion] {
        let slash = t.word.lastIndex(of: "/"), parent = slash.map { String(t.word[...$0]) } ?? "", leaf = String(t.word.dropFirst(parent.count))
        let written = t.raw.lastIndex(of: "/").map { String(t.raw[...$0]) } ?? String(t.raw.prefix(t.quote == nil ? 0 : 1))
        guard let folder = absolute(parent), let items = around.list(folder) else { return [] }
        let fitting = items.filter { $0.isFolder || !onlyFolders }.filter { $0.name.hasPrefix(".") == leaf.hasPrefix(".") && $0.name.lowercased().hasPrefix(leaf.lowercased()) }
        return fitting.compactMap { item -> (Suggestion, Int)? in
            guard let name = spelled(item.name, in: t.quote) else { return nil }
            let end = item.isFolder ? "/" : "", uses = log.uses(of: parent + item.name, after: command, place: around.place) + log.uses(of: parent + item.name + "/", after: command, place: around.place)
            return (Suggestion(kind: item.isFolder ? .folder : .file, title: item.name + end, line: stem + written + name + end), uses)
        }
        .sorted { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.title.localizedStandardCompare(b.0.title) == .orderedAscending }.map(\.0)
    }

    /// A name as the shell wants it written. Nil for one with a key in it, such as the one that empties the line, because taking it would press that key.
    private func spelled(_ name: String, in quote: Character?) -> String? {
        guard !holdsKeys(name) else { return nil }
        let all = signs(of: name)
        return switch quote {
        case "'": all.contains("'") ? nil : name
        case "\""?: all.contains { "\"$`\\!".contains($0) } ? nil : name
        default: all.reduce(into: "") { if " \t!\"#$&'()*,;<>?[]\\^`{|}~".contains($1) { $0.append("\\") }; $0.append($1) }
        }
    }

    private func absolute(_ path: String) -> String? {
        let whole: String
        if path.hasPrefix("/") { whole = path } else if path == "~" || path.hasPrefix("~/") { whole = around.home + path.dropFirst() } else if let folder = around.folder { whole = folder + "/" + path } else { return nil }
        var parts: [Substring] = []
        for p in whole.split(separator: "/") { if p == ".." { _ = parts.popLast() } else if p != "." { parts.append(p) } }
        return "/" + parts.joined(separator: "/")
    }

    // MARK: Where in a command we are

    private struct Place {
        var entry: CommandGuide.Entry?, path: String
        /// What an option just before wants.
        var wants: CommandGuide.Kind?
        var isFirstArgument = true
        var arguments = 0
        /// What belongs here by itself.
        var takes: CommandGuide.Kind? {
            guard let entry, !entry.takes.isEmpty else { return nil }
            return arguments < entry.takes.count ? entry.takes[arguments] : entry.repeats ? entry.takes.last : .any
        }
    }

    private func walk(_ words: ArraySlice<String>, _ visit: (String, CommandGuide.Kind?, Place) -> Void = { _, _, _ in }) -> Place {
        guard let command = words.first else { return Place(entry: nil, path: "") }
        var place = Place(entry: guide[command], path: command)
        for word in words.dropFirst() {
            if let wanted = place.wants { visit(word, wanted, place); place.wants = nil; continue }
            if word.hasPrefix("-"), word.count > 1 { visit(word, nil, place); place.wants = place.entry?.rows.first { $0.name == word }?.takes.first; continue }
            if place.isFirstArgument, let deeper = guide[place.path + " " + word] { visit(word, nil, place); place = Place(entry: deeper, path: place.path + " " + word); continue }
            visit(word, place.takes, place)
            place.isFirstArgument = false; place.arguments += 1
        }
        return place
    }

    private func isCommand(_ word: String) -> Bool { around.commands.contains(word) || guide[word] != nil }

    // MARK: Slips

    /// The line with one slip put right, or nil when there is none.
    public func corrected(_ line: String) -> String? {
        guard !line.contains(where: { "|&;`$()<>\"'\\".contains($0) }) else { return nil }
        var tokens = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        func put(_ right: String, for wrong: String) -> String? {
            guard let i = tokens.firstIndex(of: wrong) else { return nil }
            tokens[i] = right; return tokens.joined(separator: " ")
        }
        let words = Typed(line).words.filter { !$0.isEmpty }
        guard let command = words.first else { return nil }
        if command == "cd.." { return put("cd ..", for: command) }
        if !isCommand(command) {
            guard !around.commands.isEmpty, !command.contains("/") else { return nil }
            return (command == "sl" ? "ls" : nearest(command, guide.names)).flatMap { put($0, for: command) }
        }
        var result: String?
        _ = walk(words[...]) { word, kind, place in
            guard result == nil else { return }
            let right: String?
            switch kind {
            case .branch? where around.branches?.contains(word) == false: right = nearest(word, around.branches!)
            case .machine? where !around.machines.contains(word) && !word.contains("@"): right = nearest(word, around.machines)
            case .script? where around.scripts?.contains { $0.name == word } == false: right = nearest(word, around.scripts!.map(\.name))
            case .service? where !around.services.contains(word): right = nearest(word, around.services)
            case nil where word.hasPrefix("-"): right = place.entry.flatMap { e in e.rows.contains { $0.name == word } ? nil : nearest(word, e.rows.filter { $0.isOption && $0.name.count > 3 }.map(\.name)) }
            case nil where place.isFirstArgument: right = place.entry.flatMap { e in e.rows.contains { $0.name == word } ? nil : nearest(word, e.rows.filter { !$0.isOption }.map(\.name)) }
            default: right = nil
            }
            if let right { result = put(right, for: word) }
        }
        return result
    }

    private func nearest(_ word: String, _ names: [String]) -> String? {
        guard word.count >= 3 else { return nil }
        return names.first { abs($0.count - word.count) <= 1 && $0.count >= 3 && $0 != word && slips($0, word) == 1 }
    }

    // MARK: Does an earlier line make sense here

    private func fits(_ line: String) -> Bool {
        guard corrected(line) == nil else { return false }
        let words = Typed(line).words, wasHere = log.wasRun(line, place: around.place, folder: around.folder)
        var isFine = true
        _ = walk(words[...]) { word, kind, _ in
            switch kind {
            case .folder?, .file?:
                let path = word.hasSuffix("/") ? String(word.dropLast()) : word
                guard !path.isEmpty, path != ".", path != "..", path != "-", path != "~", !path.contains(where: { "*?[$".contains($0) }), let whole = absolute(path) else { return }
                let parent = (whole as NSString).deletingLastPathComponent, name = (whole as NSString).lastPathComponent
                if let items = around.list(parent) { isFine = isFine && (whole == "/" || items.contains { $0.name == name }) } else { isFine = isFine && wasHere }
            case .branch?: isFine = isFine && (around.branches?.contains(word) ?? wasHere || word == "-" || word == "." || word.hasPrefix("HEAD") || word.hasPrefix("origin/"))
            case .machine?: isFine = isFine && (around.machines.contains(word) || word.contains("@") || word.contains(".") || around.machines.isEmpty && wasHere)
            // A chat's number says nothing. They are listed by name.
            case .chat?: isFine = false
            case .new?: isFine = isFine && !wasHere && around.branches?.contains(word) != true
            case .script?: isFine = isFine && (around.scripts.map { $0.contains { $0.name == word } } ?? wasHere)
            default: break
            }
        }
        return isFine
    }
}

/// Signs that a terminal takes for keys instead of text.
func holdsKeys(_ text: String) -> Bool { text.unicodeScalars.contains { $0.properties.generalCategory == .control || $0 == "\u{2028}" || $0 == "\u{2029}" } }

/// What to type so that the first line becomes the second.
public func keystrokes(from typed: String, to line: String) -> String {
    let same = zip(typed, line).prefix { $0 == $1 }.count
    return String(repeating: "\u{7f}", count: typed.count - same) + line.dropFirst(same)
}

/// The next word of the grey text, or the next folder of a path.
public func firstWord(of ghost: String) -> String {
    var word = "", hasLetters = false
    for c in ghost {
        if c == " " { if hasLetters { break } } else { hasLetters = true }
        word.append(c)
        if c == "/" { break }
    }
    return word
}
