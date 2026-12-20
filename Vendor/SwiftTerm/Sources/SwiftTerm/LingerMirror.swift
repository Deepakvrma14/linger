// Added for Linger. See CHANGES.md.
import Foundation

extension Terminal {
    /// Bytes that draw this terminal again in another one of the same size that starts empty: the last `scrollback` lines above the screen, the screen, a full-screen program over it, the cursor, and how keys and the mouse are read. Hold the terminal lock.
    ///
    /// Left out, because programs hardly rely on them while someone watches: tab stops, character sets, left and right margins, pictures and link targets.
    public func replay(scrollback: Int) -> [UInt8] {
        var out = Replay()
        out.text("\u{1b}c")
        out.lines(of: normalBuffer, from: max(0, normalBuffer.lines.count - rows - max(0, scrollback)), cols: cols)
        if isCurrentBufferAlternate {
            // The cursor of the shell below comes back when the program ends, and with it the look it had.
            // Each screen has its own scroll region here.
            let n = normalBuffer, wasOrigin = n.savedOriginMode
            out.text("\u{1b}[\(n.scrollTop + 1);\(n.scrollBottom + 1)r")
            if wasOrigin { out.text("\u{1b}[?6h") }
            out.cursor(n, row: n.savedY, column: n.savedX, isWrapPending: n.savedPendingWrap, top: wasOrigin ? n.scrollTop : 0)
            out.look(n.savedAttr)
            out.text("\u{1b}[?1049h" + (wasOrigin ? "\u{1b}[?6l" : "") + "\u{1b}[r\u{1b}[H")
            out.lines(of: altBuffer, from: max(0, altBuffer.lines.count - rows), cols: cols)
        }
        let b = buffer
        out.text("\u{1b}[\(b.scrollTop + 1);\(b.scrollBottom + 1)r")
        // What ESC 7 saved, for ESC 8.
        if b.savedOriginMode { out.text("\u{1b}[?6h") }
        out.cursor(b, row: b.savedY, column: b.savedX, isWrapPending: b.savedPendingWrap, top: b.savedOriginMode ? b.scrollTop : 0)
        out.look(b.savedAttr); out.text("\u{1b}7")
        if b.savedOriginMode { out.text("\u{1b}[?6l") }
        out.text(applicationCursor ? "\u{1b}[?1h" : "\u{1b}[?1l")
        out.text(applicationKeypad ? "\u{1b}=" : "\u{1b}>")
        if bracketedPasteMode { out.text("\u{1b}[?2004h") }
        switch mouseMode {
        case .off: break
        case .x10: out.text("\u{1b}[?9h")
        case .vt200: out.text("\u{1b}[?1000h")
        case .buttonEventTracking: out.text("\u{1b}[?1002h")
        case .anyEvent: out.text("\u{1b}[?1003h")
        }
        switch mouseEncoding {
        case .x10: break
        case .utf8: out.text("\u{1b}[?1005h")
        case .sgr: out.text("\u{1b}[?1006h")
        case .urxvt: out.text("\u{1b}[?1015h")
        case .sgrPixel: out.text("\u{1b}[?1016h")
        }
        if sendFocus { out.text("\u{1b}[?1004h") }
        if cursorHidden { out.text("\u{1b}[?25l") }
        if originMode { out.text("\u{1b}[?6h") }
        out.cursor(b, row: b.y, column: b.x, isWrapPending: b.pendingWrap, top: originMode ? b.scrollTop : 0)
        out.look(currentAttribute)
        if insertMode { out.text("\u{1b}[4h") }
        if !wraparound { out.text("\u{1b}[?7l") }
        return out.bytes
    }
}

/// What a copy of a terminal is written into.
private struct Replay {
    var bytes: [UInt8] = []
    private var current: Attribute?

    mutating func text(_ s: String) { bytes.append(contentsOf: s.utf8) }
    mutating func place(row: Int, column: Int) { text("\u{1b}[\(max(0, row) + 1);\(max(0, column) + 1)H") }
    mutating func look(_ a: Attribute) { text(a.sgrSequence); current = a }

    /// `top`: the row that positions count from. A wrap that is pending there, after a letter in the last column, comes back by writing that letter once more.
    mutating func cursor(_ b: Buffer, row: Int, column: Int, isWrapPending: Bool, top: Int) {
        guard isWrapPending, b.yBase + row < b.lines.count, column < b.lines[b.yBase + row].count else { place(row: row - top, column: column); return }
        let line = b.lines[b.yBase + row]
        let at = column > 0 && line.packedView(at: column).width == 0 ? column - 1 : column
        place(row: row - top, column: at)
        cell(line.packedView(at: at))
    }

    mutating func cell(_ c: PackedCellView) {
        if current != c.attribute { look(c.attribute) }
        let character = c.getCharacter()
        if character == "\u{0}" { bytes.append(0x20) } else { text(String(character)) }
    }

    /// Lines one after the other. A line that goes on in the next one is written to its end, so that it wraps as it did.
    mutating func lines(of b: Buffer, from first: Int, cols: Int) {
        let count = b.lines.count
        guard first < count else { return }
        for row in first..<count {
            let line = b.lines[row], goesOn = row + 1 < count && b.lines[row + 1].isWrapped
            let width = min(cols, line.count), isContinued = row > first && line.isWrapped
            var end = width
            // A line that a wrap makes at the bottom gets the colour of the letter that wrapped. So a continued line is written to its end, blanks too. An empty one is begun all the same that way, or the wrap would never happen and every line after it would move up.
            if !goesOn, !isContinued {
                while end > 0 {
                    let c = line.packedView(at: end - 1), character = c.getCharacter()
                    guard (character == " " || character == "\u{0}") && c.width == 1 && c.attribute == CharData.defaultAttr else { break }
                    end -= 1
                }
            }
            for column in 0..<end {
                let c = line.packedView(at: column)
                if c.width == 0, column > 0 { continue }
                cell(c)
            }
            if !goesOn, row + 1 < count { if current != CharData.defaultAttr { look(CharData.defaultAttr) }; text("\r\n") }
        }
    }
}

#if os(macOS)
extension TerminalView {
    /// What the terminal shows, as bytes that draw it again (see `Terminal.replay`), and from then on every byte that changes it, in order and without a gap. Nil stops it.
    /// `tap` runs where the program's output is read, under the terminal's lock: it must only hand the bytes on, and never touch the terminal.
    /// The view's own changes that aren't output, a new size or emptied history, aren't in it: ask again after them.
    public func mirror(scrollback: Int, tap: (@Sendable ([UInt8]) -> Void)?) -> [UInt8] { renderOwner.mirror(scrollback: scrollback, tap: tap) }

    /// Another copy, for one more watcher while the tap goes on. `then` runs under the lock as well, so no batch of output falls between the copy and what the tap hands on next.
    public func copy(scrollback: Int, then: ([UInt8]) -> Void) { withTerminal { then($0.replay(scrollback: scrollback)) } }
}
#endif
