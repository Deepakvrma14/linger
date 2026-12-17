import Foundation

/// What a visible Claude screen says: whether it is busy, free or asking something, and which answers there are.
public enum ClaudeScreen: Equatable, Sendable {
    case ready, working, asks(Question), unknown

    public static func read(_ rows: [String]) -> ClaudeScreen {
        let rows = rows.map { row in String(row.reversed().drop { $0.isWhitespace }.reversed()) }
        if let question = dialog(rows) { return .asks(question) }
        let bottom = rows.filter { !$0.isEmpty }.suffix(12)
        if bottom.contains(where: { $0.contains("esc to interrupt") || isSpinner($0) }) { return .working }
        return inputLine(rows) == nil ? .unknown : .ready
    }

    /// The input line sits between two rules, with hints below.
    private static func inputLine(_ rows: [String]) -> Range<Int>? {
        guard let first = rows.lastIndex(where: { $0.hasPrefix("❯") || $0.hasPrefix(">") }), first > 0, isRule(rows[first - 1]), let end = rows[(first + 1)...].firstIndex(where: isRule) else { return nil }
        return first..<end
    }

    /// What someone has started to write to Claude, or nil when there is nowhere to write. `bright` is the same screen without faint text.
    public static func typed(_ rows: [String], bright: [String]) -> String? {
        guard let line = inputLine(rows), bright.count == rows.count else { return nil }
        let words = line.flatMap { i in bright[i].split(whereSeparator: \.isWhitespace) }
        return (words.first == "❯" || words.first == ">" ? words.dropFirst() : words[...]).joined(separator: " ")
    }

    // MARK: Parts of a dialog

    private struct Option { var number: Int?, isPointed: Bool, isOn: Bool?, label: String }

    private static func option(_ row: String) -> Option? {
        var rest = row.drop { $0 == " " }
        let isPointed = rest.hasPrefix("❯")
        if isPointed { rest = rest.dropFirst().drop { $0 == " " } }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard (1...2).contains(digits.count), rest.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        rest = rest.dropFirst(digits.count + 2)
        var isOn: Bool?
        if rest.hasPrefix("["), let close = rest.firstIndex(of: "]"), rest.distance(from: rest.startIndex, to: close) == 2 {
            isOn = !rest.dropFirst().hasPrefix(" ")
            rest = rest[rest.index(after: close)...]
        }
        return Option(number: Int(digits), isPointed: isPointed, isOn: isOn, label: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func isMade(of characters: Set<Character>, _ row: String) -> Bool {
        let inside = row.filter { $0 != " " }
        return inside.count >= 20 && inside.allSatisfy(characters.contains)
    }
    private static func isRule(_ row: String) -> Bool { isMade(of: ["─", "▔", "━", "▁"], row) }
    private static func isDashed(_ row: String) -> Bool { isMade(of: ["╌", "┄", "╍"], row) }
    /// A line of the conversation, not of a dialog.
    private static func isTalk(_ row: String) -> Bool { row.hasPrefix("❯") || row.contains("⏺") || row.contains("⎿") || row.contains("╰") || row.contains("│") }
    private static func isSpinner(_ row: String) -> Bool {
        guard let first = row.first, "✻✽✶✳✢·*".contains(first), let end = row.range(of: "… (") ?? (row.hasSuffix("…") ? row.range(of: "…", options: .backwards) : nil) else { return false }
        return !row[row.index(after: row.startIndex)..<end.lowerBound].contains(". ")
    }

    private static func dialog(_ rows: [String]) -> Question? {
        // The hints of a dialog are the last thing on the screen.
        guard let footer = rows.lastIndex(where: { !$0.isEmpty }) else { return nil }
        let hints = rows[footer].lowercased()
        guard hints.contains("esc to cancel") || hints.contains("esc to exit") else { return nil }
        guard let firstRow = rows[..<footer].lastIndex(where: { option($0)?.number == 1 }) else { return trust(rows, footer) }
        let picks = hints.contains("to navigate") || hints.contains("to select") || hints.contains("to toggle")
        let isWriting = hints.contains("to edit in")

        var options: [Answer] = [], next: String?, isPointed = false
        for row in rows[firstRow..<footer] {
            let text = row.trimmingCharacters(in: .whitespaces)
            if let o = option(row), o.number == options.count + 1 {
                isPointed = isPointed || o.isPointed
                let needsText = (isWriting && o.isPointed) || ["Type something", "Other"].contains { o.label.hasPrefix($0) } || o.label.range(of: "tell Claude what", options: .caseInsensitive) != nil
                options.append(Answer(label: o.label, keys: "\(options.count + 1)", isOn: needsText ? nil : o.isOn, needsText: needsText))
                if o.isOn != nil { next = "\t" }
            } else if ["Next", "Submit", "❯ Next", "❯ Submit"].contains(text) {
                isPointed = isPointed || text.hasPrefix("❯")
            } else if text.isEmpty || text.contains("shift+tab") || isRule(row) {
                continue
            } else if picks {
                options[options.count - 1].detail = [options[options.count - 1].detail, text].compactMap(\.self).joined(separator: " ")
            } else {
                options[options.count - 1].label += " " + text
            }
        }
        guard isPointed, options.count >= 2 else { return nil }
        for i in options.indices {
            if !picks, let dot = options[i].label.range(of: " · ") { options[i].detail = plain(String(options[i].label[dot.upperBound...])); options[i].label = String(options[i].label[..<dot.lowerBound]) }
            options[i].label = plain(options[i].label, limit: 300)
        }

        // The question is the paragraph right above the first answer.
        var top = firstRow - 1
        while top >= 0, rows[top].isEmpty { top -= 1 }
        let last = top
        while top >= 0, !rows[top].isEmpty, !isRule(rows[top]), !isDashed(rows[top]) { top -= 1 }
        guard last > top else { return nil }
        var paragraph = rows[(top + 1)...last].map { $0.trimmingCharacters(in: .whitespaces) }
        if paragraph.count > 1, paragraph[0].hasSuffix("Submit"), paragraph[0].contains("  ") { paragraph.removeFirst() }
        // "Parts:     Login" lines are a list, anything else is one wrapped sentence.
        let isList = paragraph.allSatisfy { $0.range(of: #"^[^:]+:\s{2,}"#, options: .regularExpression) != nil }
        let text = plain(paragraph.joined(separator: isList ? ", " : " "), limit: 600)

        // Above it: what it is about, up to the line that opens the dialog.
        var ruleFound = top >= 0 && isRule(rows[top]), body: [String] = [], heading: [String] = [], dashes = 0
        var row = top
        while row >= 0 {
            if isRule(rows[row]) { ruleFound = true; if !body.isEmpty || !heading.isEmpty { break } }
            else if isDashed(rows[row]) { dashes += 1 }
            else if isTalk(rows[row]), !(dashes == 1 && rows[row].contains("│")) { if dashes == 1 { break }; if !ruleFound { return nil }; break }
            else if !rows[row].isEmpty { if dashes == 1 { body.insert(rows[row].replacingOccurrences(of: "│ ", with: ""), at: 0) } else { heading.insert(rows[row].trimmingCharacters(in: .whitespaces), at: 0) } }
            else if dashes == 1, !body.isEmpty { body.insert("", at: 0) }
            row -= 1
        }
        guard ruleFound || dashes > 0 else { return nil }
        body = Array(body.drop(while: \.isEmpty))
        let detail = body.isEmpty ? nil : lines(body)
        let isPlan = hints.contains("/.claude/plans/") || heading.contains { $0.hasPrefix("Ready to code") }
        if isPlan { return Question(kind: .plan, text: text, detail: detail, options: options, phrase: "has a plan ready") }
        if picks, isList { return Question(kind: .question, text: "Submit these answers?", detail: paragraph.map { plain($0.replacingOccurrences(of: #":\s+"#, with: ": ", options: .regularExpression)) }.joined(separator: "\n"), options: options) }
        if picks { return Question(kind: .question, text: text, options: options, next: next) }
        return Question(kind: .permission, text: text, detail: detail, options: options, phrase: wish(heading: heading, detail: detail))
    }

    /// The question before Claude starts in a new folder. Its answers have no numbers, so they are reached with the arrow keys.
    private static func trust(_ rows: [String], _ footer: Int) -> Question? {
        guard rows[footer].lowercased().contains("enter to confirm"), let start = rows.firstIndex(where: { $0.contains("Accessing workspace") }), let pointed = rows[..<footer].lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("❯ ") }) else { return nil }
        func label(_ i: Int) -> String? {
            guard rows.indices.contains(i), i > start, i < footer else { return nil }
            let text = rows[i].replacingOccurrences(of: "❯", with: " ").trimmingCharacters(in: .whitespaces)
            return text.isEmpty || text.count > 60 ? nil : text
        }
        var first = pointed, end = pointed
        while label(first - 1) != nil { first -= 1 }
        while label(end + 1) != nil { end += 1 }
        let options = (first...end).map { i in Answer(label: plain(label(i) ?? ""), keys: String(repeating: i < pointed ? "\u{1b}[A" : "\u{1b}[B", count: abs(i - pointed)) + "\r") }
        guard options.count >= 2 else { return nil }
        let folder = rows[(start + 1)...].first { !$0.isEmpty }.map { plain($0) }
        return Question(kind: .trust, text: "Do you trust the files in this folder?", detail: folder, options: options, phrase: "asks: trust this folder?")
    }

    private static func lines(_ rows: [String]) -> String {
        let indent = rows.filter { !$0.isEmpty }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return rows.prefix(40).map { String($0.dropFirst(indent)) }.joined(separator: "\n")
    }

    private static func wish(heading: [String], detail: String?) -> String? {
        let about = plain(heading.count > 1 ? heading[1] : detail ?? "", limit: 300)
        switch heading.first {
        case let title? where title.hasPrefix("Bash"): return detail.map { "wants to run: \(plain($0, limit: 300))" }
        case let title? where title.hasPrefix("Edit"): return "wants to edit \(about)"
        case let title? where title.hasPrefix("Create") || title.hasPrefix("Write") || title.hasPrefix("Overwrite"): return "wants to write \(about)"
        case let title? where title.hasPrefix("Fetch"): return "wants to open \(about.components(separatedBy: " fetch content from ").last ?? about)"
        default: return nil
        }
    }
}
