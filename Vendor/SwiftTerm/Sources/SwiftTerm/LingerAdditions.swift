// Added for Linger. See CHANGES.md.
import Foundation

/// The command line being typed at a shell prompt that marks itself with OSC 133.
public struct PromptInput: Equatable, Sendable {
    public var text: String
    public var textBeforeCursor: String
    public var isCursorAtEnd: Bool { text == textBeforeCursor }
    public init(text: String, textBeforeCursor: String) { self.text = text; self.textBeforeCursor = textBeforeCursor }
}

extension Terminal {
    /// Nil when no command is being typed. Hold the terminal lock, as for every other reader.
    public func promptInput() -> PromptInput? {
        guard !isCurrentBufferAlternate, buffer.semanticInput == .armed, let origin = buffer.activeSemanticPromptOrigin else { return nil }
        let cursorRow = buffer.yBase + buffer.y, cursorColumn = buffer.x
        guard cursorRow >= origin.row, cursorRow - origin.row < 200 else { return nil }
        var before = "", after = ""
        var row = origin.row
        while row < buffer.lines.count {
            let line = buffer.lines[row]
            if row > origin.row, !line.isWrapped {
                // Choices the shell lists below the line are not part of it. A second line of a long command is.
                if row > cursorRow { break }
                before += "\n"
            }
            for column in 0..<min(cols, line.count) {
                let cell = line.packedView(at: column)
                guard case .input = cell.semanticContent, cell.width > 0 else { continue }
                let character = cell.getCharacter()
                guard character != "\u{0}" else { continue }
                if row < cursorRow || (row == cursorRow && column < cursorColumn) { before.append(character) } else { after.append(character) }
            }
            row += 1
        }
        // Deleting a letter leaves a space behind the cursor. Nobody typed that one.
        while after.last == " " { after.removeLast() }
        return PromptInput(text: before + after, textBeforeCursor: before)
    }
}

extension Terminal {
    /// What a command printed, if it is one of the last few and its prompt was marked. `rows`: about how many are given at most, from its start and its end.
    /// Hold the terminal lock.
    public func lastOutput(of command: String, rows most: Int = 3000) -> String? {
        guard !isCurrentBufferAlternate else { return nil }
        let wanted = command.filter { !$0.isWhitespace }.prefix(60)
        func typed(_ row: Int) -> String? {
            let line = buffer.lines[row]
            var text = "", isPrompt = false
            for column in 0..<min(cols, line.count) {
                let cell = line.packedView(at: column)
                switch cell.semanticContent {
                case .input: isPrompt = true; if cell.width > 0 { let c = cell.getCharacter(); if c != "\u{0}", !c.isWhitespace { text.append(c) } }
                case .prompt: isPrompt = true
                default: break
                }
            }
            return isPrompt ? text : nil
        }
        let cursor = buffer.yBase + buffer.y
        var end = min(cursor + (buffer.x > 0 ? 1 : 0), buffer.lines.count)
        if buffer.semanticInput == .prompt || buffer.semanticInput == .armed, let origin = buffer.activeSemanticPromptOrigin { end = min(end, origin.row) }
        for _ in 0..<8 {
            var start = end, words = ""
            while start > 0, typed(start - 1) == nil { start -= 1 }
            guard start > 0 else { return nil }
            var top = start
            while top > 0, let text = typed(top - 1) { top -= 1; words = text + words; if buffer.lines[top].semanticMarks.contains(where: { $0.kind == .initial }) { break } }
            if !wanted.isEmpty, words.hasPrefix(wanted) { return text(start, end, most) }
            end = top
        }
        return nil
    }

    private func text(_ start: Int, _ end: Int, _ most: Int) -> String {
        let mark = endMark(start, end)
        func lines(_ rows: Range<Int>) -> [String] {
            var all: [String] = []
            for row in rows {
                let line = displayText(buffer: buffer, line: row, columns: row == mark?.row ? mark!.column : cols)
                if buffer.lines[row].isWrapped, !all.isEmpty { all[all.count - 1] += line } else { all.append(line) }
            }
            return all.map { $0.last == " " ? String($0.prefix($0.count - $0.reversed().prefix { $0 == " " }.count)) : $0 }
        }
        var all = end - start > most ? lines(start..<(start + most / 5)) + ["…"] + lines((end - most * 4 / 5)..<end) : lines(start..<end)
        while all.last?.isEmpty == true { all.removeLast() }
        return all.joined(separator: "\n")
    }

    /// Where zsh put its own sign for "this doesn't end with a new line", in reversed colours.
    private func endMark(_ start: Int, _ end: Int) -> (row: Int, column: Int)? {
        for row in stride(from: end - 1, through: max(start, end - 2), by: -1) {
            let line = buffer.lines[row]
            for column in stride(from: min(cols, line.count) - 1, through: 0, by: -1) {
                let cell = line[column], character = cell.getCharacter()
                guard character != " ", character != "\u{0}" else { continue }
                return (character == "%" || character == "#") && cell.attribute.style.contains(.inverse) ? (row, column) : nil
            }
        }
        return nil
    }
}

extension Terminal {
    /// The line that was typed last, once its command has started. Nil when it can't be told any more. Hold the terminal lock.
    public func lastTyped() -> String? {
        // A full-screen program has a buffer of its own. The line is in the other one.
        let buffer = normalBuffer
        /// Nil for a row that belongs to no prompt. What was typed comes with its spaces.
        func typed(_ row: Int) -> String? {
            let line = buffer.lines[row]
            var text = "", isPrompt = false
            for column in 0..<min(cols, line.count) {
                let cell = line.packedView(at: column)
                switch cell.semanticContent {
                case .input: isPrompt = true; let c = cell.getCharacter(); if cell.width > 0, c != "\u{0}" { text.append(c) }
                case .prompt: isPrompt = true
                default: break
                }
            }
            return isPrompt ? text : nil
        }
        var row = min(buffer.yBase + buffer.y, buffer.lines.count - 1)
        // The next prompt may be there already.
        if buffer.semanticInput == .prompt || buffer.semanticInput == .armed { guard let origin = buffer.activeSemanticPromptOrigin else { return nil }; row = origin.row - 1 }
        while row >= 0, typed(row) == nil { row -= 1 }
        var text: String?, isJoined = false
        while row >= 0, let part = typed(row) {
            text = text.map { part + (isJoined || part.isEmpty ? "" : "\n") + $0 } ?? part
            isJoined = buffer.lines[row].isWrapped
            if buffer.lines[row].semanticMarks.contains(where: { $0.kind == .initial }) { break }
            row -= 1
        }
        while text?.last == " " { text?.removeLast() }
        return text
    }
}

extension TerminalView {
    /// The line that was typed last, once its command has started. Not from a terminal delegate callback.
    public func lastTyped() -> String? { withTerminal { $0.lastTyped() } ?? nil }
    /// What a command printed, if it is one of the last few. Not from a terminal delegate callback.
    public func lastOutput(of command: String) -> String? { withTerminal { $0.lastOutput(of: command) } ?? nil }
    /// Everything there is to scroll back to, and the screen. Lines that wrap are joined.
    public func allText() -> [String] {
        withTerminal { t in
            let b = t.buffer
            var all: [String] = []
            for row in 0..<min(b.lines.count, b.yBase + t.rows) {
                let line = t.displayText(buffer: b, line: row, columns: t.cols)
                if b.lines[row].isWrapped, !all.isEmpty { all[all.count - 1] += line } else { all.append(line) }
            }
            return all
        } ?? []
    }
}

extension TerminalView {
    /// The command being typed, or nil. Not from a terminal delegate callback.
    public func promptInput() -> PromptInput? { withTerminal { $0.promptInput() } }
}

extension TerminalView {
    /// The rows a program is drawing on right now, also while someone has scrolled up to read older ones.
    /// Faint text is often a suggestion that nobody typed. `withoutFaint` turns it into spaces.
    public func liveRows(withoutFaint: Bool = false) -> [String] {
        withTerminal { terminal in
            let buffer = terminal.buffer
            return (0..<terminal.rows).map { row in
                let index = buffer.yBase + row
                guard index < buffer.lines.count else { return "" }
                guard withoutFaint else { return terminal.displayText(buffer: buffer, line: index, columns: terminal.cols) }
                let line = buffer.lines[index]
                var text = ""
                for column in 0..<min(terminal.cols, line.count) {
                    let cell = line[column]
                    guard cell.width > 0 else { continue }
                    let character = cell.getCharacter()
                    text.append(character == "\u{0}" || cell.attribute.style.contains(.dim) ? " " : character)
                }
                while text.last == " " { text.removeLast() }
                return text
            }
        } ?? []
    }
}

extension TerminalView {
    /// The row the cursor is in, up to the cursor.
    public var lineBeforeCursor: String {
        withTerminal { terminal in
            let buffer = terminal.buffer, index = buffer.yBase + buffer.y
            guard index < buffer.lines.count else { return "" }
            return terminal.displayText(buffer: buffer, line: index, columns: min(buffer.x, terminal.cols))
        } ?? ""
    }
    /// False while someone has scrolled up.
    public var isAtBottom: Bool { withTerminal { $0.buffer.yDisp >= $0.buffer.yBase } ?? true }
    /// From the bottom of a cell to the line its letters stand on, for text drawn over the grid.
    public var cellBaseline: CGFloat { baselineOffset }
}
