import AppKit
import Foundation
@testable import SwiftTerm
import Testing

private final class Quiet: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

/// A copy of a terminal is what a phone is shown first: it has to draw exactly the same picture in a terminal that starts empty, and what comes after it has to fit on it.
@Suite struct MirrorTests {
    private let quiet = Quiet()
    private func terminal(cols: Int = 20, rows: Int = 6, scrollback: Int = 500) -> Terminal {
        Terminal(delegate: quiet, options: TerminalOptions(cols: cols, rows: rows, scrollback: scrollback))
    }
    private func copy(of t: Terminal, scrollback: Int = 500) -> Terminal {
        let other = terminal(cols: t.cols, rows: t.rows)
        other.feed(byteArray: t.replay(scrollback: scrollback))
        return other
    }

    /// Every cell of the last `rows + scrollback` lines, with its look, plus where the cursor is and how keys and the mouse are read. A full-screen program has nothing above its screen that anyone could scroll to.
    private func picture(_ t: Terminal, scrollback: Int = 500, buffer: Buffer? = nil) -> [String] {
        let b = buffer ?? t.buffer, count = b.lines.count, first = max(0, count - t.rows - (b === t.altBuffer ? 0 : scrollback))
        var all: [String] = []
        for row in first..<count {
            let line = b.lines[row]
            var text = row > first && line.isWrapped ? "↩ " : "  "
            for column in 0..<t.cols {
                let cell = line[column]
                var c = cell.getCharacter()
                if c == "\u{0}" { c = " " }
                text += c == " " && cell.attribute == CharData.defaultAttr ? "·" : "\(c)[\(cell.width)\(cell.attribute == CharData.defaultAttr ? "" : " " + cell.attribute.sgrParameters())]"
            }
            all.append(text)
        }
        return all
    }
    private func state(_ t: Terminal) -> String {
        let b = t.buffer
        return "cursor \(b.x),\(b.y) region \(b.scrollTop)-\(b.scrollBottom) alternate \(t.isCurrentBufferAlternate) look \(t.currentAttribute.sgrParameters()) cursorKeys \(t.applicationCursor) keypad \(t.applicationKeypad) paste \(t.bracketedPasteMode) mouse \(t.mouseMode) \(t.mouseEncoding) hidden \(t.cursorHidden) origin \(t.originMode) wrap \(t.wraparound) insert \(t.insertMode) focus \(t.sendFocus)"
    }
    private func same(_ a: Terminal, _ b: Terminal, scrollback: Int = 500, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(picture(a, scrollback: scrollback) == picture(b, scrollback: scrollback), comment, sourceLocation: sourceLocation)
        #expect(state(a) == state(b), comment, sourceLocation: sourceLocation)
        if a.isCurrentBufferAlternate {
            #expect(picture(a, scrollback: scrollback, buffer: a.normalBuffer) == picture(b, scrollback: scrollback, buffer: b.normalBuffer), "what is below the full-screen program", sourceLocation: sourceLocation)
        }
    }

    @Test func aCopyDrawsTheSameScreen() {
        let t = terminal()
        t.feed(text: "plain \u{1b}[1;31mbold red\u{1b}[0m \u{1b}[3;4:3;58;5;200mcurly\u{1b}[0m\r\n")
        t.feed(text: "\u{1b}[38;2;10;200;30;48;5;236mtrue colour on grey\u{1b}[0m\r\n")
        t.feed(text: "wide 中文 and 👍🏽 and e\u{301}\r\n")
        t.feed(text: "\u{1b}[44m\u{1b}[K\u{1b}[0mblue to the end\r\n")
        t.feed(text: "a line that is far too long for twenty columns")
        t.feed(text: "\u{1b}[2;7H\u{1b}[7minverse\u{1b}[27m here\u{1b}[1;2m")
        same(t, copy(of: t))
    }

    @Test func aCopyKeepsWhatScrolledAway() {
        let t = terminal()
        for n in 1...80 { t.feed(text: "line \(n)\r\n") }
        same(t, copy(of: t))
        same(t, copy(of: t, scrollback: 20), scrollback: 20, "only as much as was asked for")
        let short = copy(of: t, scrollback: 20)
        #expect(short.buffer.lines.count == 26, "\(short.buffer.lines.count)")
    }

    @Test func aFullScreenProgramStaysFullScreen() {
        let t = terminal()
        t.feed(text: "$ vim notes\r\nbelow it")
        t.feed(text: "\u{1b}[?1049h\u{1b}[H\u{1b}[2J~ one\r\n~ two\u{1b}[6;1H\u{1b}[7m-- INSERT --\u{1b}[0m\u{1b}[1;3H")
        let c = copy(of: t)
        same(t, c)
        t.feed(text: "\u{1b}[?1049l"); c.feed(text: "\u{1b}[?1049l")
        same(t, c, "back from the program, the shell is where it was")
    }

    @Test func howKeysAndTheMouseAreReadComesAlong() {
        let t = terminal()
        t.feed(text: "\u{1b}[?1h\u{1b}=\u{1b}[?2004h\u{1b}[?1002h\u{1b}[?1006h\u{1b}[?25l\u{1b}[?1004h\u{1b}[4h\u{1b}[2;5r")
        t.feed(text: "\u{1b}[?6h\u{1b}[2;3H")
        same(t, copy(of: t))
        let u = terminal()
        u.feed(text: "abc\u{1b}[?7l")
        same(u, copy(of: u), "a line that doesn't wrap")
    }

    @Test func whatComesAfterTheCopyFitsOnIt() {
        let t = terminal()
        t.feed(text: "\u{1b}[32mgreen start, ")
        let c = copy(of: t)
        for piece in ["still green ", "\u{1b}[0mplain\r\n", "\u{1b}[3A\u{1b}[Koverwritten", "\u{1b}[?1049hfull\u{1b}[?1049lback"] { t.feed(text: piece); c.feed(text: piece) }
        same(t, c)
    }

    @Test func aCopyIsAlwaysTheSame() {
        let seeds = Int(ProcessInfo.processInfo.environment["LINGER_SEEDS"] ?? "") ?? 40
        var skipped = 0
        defer { #expect(skipped * 10 <= seeds, "\(skipped) of \(seeds) were left out") }
        for seed in 0..<seeds {
            var random = Seeded(seed: UInt64(seed) &+ 7)
            let t = terminal(cols: Int.random(in: 8...30, using: &random), rows: Int.random(in: 3...9, using: &random), scrollback: 50)
            for _ in 0..<Int.random(in: 20...120, using: &random) { t.feed(text: Self.anything(&random)) }
            if Self.isOutsideItsRegion(t) { skipped += 1; continue }
            let c = copy(of: t, scrollback: 50)
            same(t, c, scrollback: 30, "seed \(seed)")
            // And what comes next lands in the same places.
            let next = (0..<10).map { _ in Self.anything(&random) }.joined()
            t.feed(text: next); c.feed(text: next)
            same(t, c, scrollback: 30, "seed \(seed), afterwards")
        }
    }

    /// This engine switches origin mode on without moving the cursor. Others, and the phone's, move it into the scroll region. So only this one can have a cursor above or below the region that positions count from, and the copy is made for the others.
    private static func isOutsideItsRegion(_ t: Terminal) -> Bool {
        func outside(_ b: Buffer, _ row: Int) -> Bool { row < b.scrollTop || row > b.scrollBottom }
        let b = t.buffer
        return (t.originMode && outside(b, b.y)) || [t.normalBuffer, t.altBuffer].contains { $0.savedOriginMode && outside($0, $0.savedY) }
    }

    /// Something a program could print. An emoji with a skin tone is left out here: when only its first half is overwritten, the engine keeps a cell that nothing could print.
    private static func anything(_ r: inout Seeded) -> String {
        let words = ["ok", "error:", "a b c", "中文", "👍", "e\u{301}", "    ", "x", "─┼─", "tab\there"]
        switch Int.random(in: 0..<20, using: &r) {
        case 0...5: return words.randomElement(using: &r)!
        case 6: return "\r\n"
        case 7: return "\r"
        case 8: return "\u{1b}[\(Int.random(in: 0...12, using: &r));\(Int.random(in: 0...35, using: &r))H"
        case 9: return "\u{1b}[\(["A", "B", "C", "D"].randomElement(using: &r)!)"
        case 10: return "\u{1b}[\(["0", "1", "2"].randomElement(using: &r)!)\(["K", "J"].randomElement(using: &r)!)"
        case 11: return "\u{1b}[" + ["0", "1", "2", "3", "4:3", "7", "9", "22", "31", "44", "38;5;\(Int.random(in: 0...255, using: &r))", "48;2;1;2;3", "39", "49"].randomElement(using: &r)! + "m"
        case 12: return "\u{1b}[\(Int.random(in: 1...3, using: &r))\(["@", "P", "L", "M", "S", "T", "X"].randomElement(using: &r)!)"
        case 13: return Bool.random(using: &r) ? "\u{1b}[?1049h" : "\u{1b}[?1049l"
        case 14: return Bool.random(using: &r) ? "\u{1b}[\(Int.random(in: 1...3, using: &r));\(Int.random(in: 3...9, using: &r))r" : "\u{1b}[r"
        case 15: return ["\u{1b}[?1h", "\u{1b}[?1l", "\u{1b}[?2004h", "\u{1b}[?25l", "\u{1b}[?25h", "\u{1b}[?1000h", "\u{1b}[?1006h", "\u{1b}[?1000l", "\u{1b}[4h", "\u{1b}[4l", "\u{1b}[?7l", "\u{1b}[?7h", "\u{1b}[?6h", "\u{1b}[?6l"].randomElement(using: &r)!
        case 16: return "\u{8}"
        case 17: return "\n"
        case 18: return String(repeating: "long", count: Int.random(in: 2...12, using: &r))
        default: return "\u{1b}7" + words.randomElement(using: &r)! + "\u{1b}8"
        }
    }
}

/// A view with a real program: the copy, everything after it, and the size a phone borrows.
@MainActor @Suite struct MirrorViewTests {
    private func view(_ script: String) -> LocalProcessTerminalView {
        let v = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
        v.startProcess(executable: "/bin/sh", args: ["-c", script], environment: ["PATH=/usr/bin:/bin", "TERM=xterm-256color"], currentDirectory: NSTemporaryDirectory())
        return v
    }
    private func wait(_ seconds: Double = 5, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return done()
    }
    private func screen(_ t: Terminal) -> [String] { (0..<t.rows).map { row in (0..<t.cols).map { t.getCharData(col: $0, row: row)?.getCharacter() ?? " " }.map { $0 == "\u{0}" ? " " : String($0) }.joined() } }
    private func screen(_ v: LocalProcessTerminalView) -> [String] { v.withTerminal { screen($0) } }
    private func size(_ v: LocalProcessTerminalView) -> (cols: Int, rows: Int) { v.withTerminal { ($0.cols, $0.rows) } }

    @Test func everythingAfterTheCopyComesInOrder() async {
        // The program goes on once the copy has been made, whatever else the machine is doing.
        let go = NSTemporaryDirectory() + "go-\(UUID().uuidString)"; defer { try? FileManager.default.removeItem(atPath: go) }
        let v = view("printf 'one\\r\\n'; while [ ! -e '\(go)' ]; do sleep 0.02; done; i=0; while [ $i -lt 300 ]; do printf '\\033[3%dmline %d\\r\\n' $((i % 7)) $i; i=$((i+1)); done; printf 'end'; sleep 5")
        #expect(await wait { screen(v).first?.hasPrefix("one") == true })
        final class Got: @unchecked Sendable { let lock = NSLock(); var bytes: [UInt8] = [] }
        let got = Got()
        let first = v.mirror(scrollback: 1000) { bytes in got.lock.withLock { got.bytes += bytes } }
        FileManager.default.createFile(atPath: go, contents: nil)
        #expect(await wait { screen(v).contains { $0.hasPrefix("end") } })
        let (cols, rows) = size(v), other = Terminal(delegate: Quietly(), options: TerminalOptions(cols: cols, rows: rows, scrollback: 1000))
        other.feed(byteArray: first); other.feed(byteArray: got.lock.withLock { got.bytes })
        #expect(screen(other) == screen(v))
        _ = v.mirror(scrollback: 0, tap: nil)
        v.terminate()
    }

    @Test func aSecondWatcherGetsItsOwnCopyAndWhatFollows() async {
        let go = NSTemporaryDirectory() + "go-\(UUID().uuidString)"; defer { try? FileManager.default.removeItem(atPath: go); try? FileManager.default.removeItem(atPath: go + "2") }
        // Output that takes a while, in many small batches. Halfway, it waits until the second one is about to join.
        let v = view("while [ ! -e '\(go)' ]; do sleep 0.02; done; i=0; while [ $i -lt 2000 ]; do [ $i -eq 1000 ] && while [ ! -e '\(go)2' ]; do sleep 0.02; done; printf '\\033[3%dmline %d\\r\\n' $((i % 7)) $i; i=$((i+1)); [ $((i % 50)) -eq 0 ] && sleep 0.01; done; printf 'end'; sleep 5")
        final class Got: @unchecked Sendable { let lock = NSLock(); var bytes: [[UInt8]] = [[], []]; var joined = false, wasOver = false }
        let got = Got()
        func has(_ bytes: [UInt8], _ text: String) -> Bool { String(decoding: bytes, as: UTF8.self).contains(text) }
        _ = v.mirror(scrollback: 1000) { bytes in got.lock.withLock { got.bytes[0] += bytes; if got.joined { got.bytes[1] += bytes } } }
        FileManager.default.createFile(atPath: go, contents: nil)
        // The second one joins while the output pours in again, however busy this Mac is.
        #expect(await wait(30) { got.lock.withLock { has(got.bytes[0], "line 999") } })
        FileManager.default.createFile(atPath: go + "2", contents: nil)
        v.copy(scrollback: 1000) { copy in got.lock.withLock { got.bytes[1] = copy; got.joined = true; got.wasOver = has(got.bytes[0], "end") } }
        #expect(got.lock.withLock { got.joined && !got.wasOver }, "joined in the middle")
        #expect(await wait(30) { screen(v).contains { $0.hasPrefix("end") } })
        let (cols, rows) = size(v), second = Terminal(delegate: Quietly(), options: TerminalOptions(cols: cols, rows: rows, scrollback: 1000))
        second.feed(byteArray: got.lock.withLock { got.bytes[1] })
        #expect(screen(second) == screen(v))
        _ = v.mirror(scrollback: 0, tap: nil)
        v.terminate()
    }

    @Test func aBorrowedSizeIsWhatTheProgramSees() async {
        let v = view("sleep 0.4; stty size; sleep 0.4; stty size; sleep 5")
        let own = size(v).cols
        v.pinnedSize = TerminalDimensions(cols: 33, rows: 11)
        #expect(size(v) == (33, 11) && v.getWindowSize().ws_col == 33)
        #expect(await wait { screen(v).contains { $0.hasPrefix("11 33") } }, "\(screen(v))")
        v.setFrameSize(NSSize(width: 900, height: 500))
        #expect(size(v).cols == 33, "the window changing size doesn't take it back")
        v.pinnedSize = nil
        #expect(size(v).cols > 33 && size(v).cols != own, "\(size(v))")
        v.terminate()
    }
}

private final class Quietly: TerminalDelegate { func send(source: Terminal, data: ArraySlice<UInt8>) {} }

/// The same numbers for the same seed, so a failure can be seen again.
struct Seeded: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}
