import AppKit
import Foundation
import LingerCore
import SwiftTerm
import Testing
@testable import Linger

private final class Quiet: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

/// What Linger relies on from the bundled engine, including the parts added for it (see Vendor/SwiftTerm/CHANGES.md).
@Suite struct EngineTests {
    private let quiet = Quiet()
    private func terminal(_ text: String, cols: Int = 20) -> Terminal {
        let t = Terminal(delegate: quiet, options: TerminalOptions(cols: cols, rows: 6))
        t.feed(text: text)
        return t
    }
    private let prompt = "\u{1b}]133;A\u{7}~ % \u{1b}]133;B\u{7}"

    @Test func knowsWhatHasBeenTypedAtThePrompt() {
        let typed = terminal(prompt + "git sta").promptInput()
        #expect(typed == PromptInput(text: "git sta", textBeforeCursor: "git sta"))
        #expect(typed?.isCursorAtEnd == true)
        #expect(terminal(prompt).promptInput() == PromptInput(text: "", textBeforeCursor: ""))
        #expect(terminal(prompt + "cd  ").promptInput()?.text == "cd  ", "a typed space counts")
    }

    @Test func followsTheCursorInsideTheLine() {
        let typed = terminal(prompt + "git status\u{1b}[6D").promptInput()
        #expect(typed == PromptInput(text: "git status", textBeforeCursor: "git "))
        #expect(typed?.isCursorAtEnd == false)
    }

    @Test func aDeletedLetterIsGone() {
        let typed = terminal(prompt + "git sta\u{8} \u{8}").promptInput()
        #expect(typed?.text == "git st" && typed?.isCursorAtEnd == true)
    }

    @Test func joinsALineThatWraps() {
        let typed = terminal(prompt + "echo one two three four five").promptInput()
        #expect(typed?.text == "echo one two three four five" && typed?.isCursorAtEnd == true)
    }

    @Test func ignoresEverythingThatIsNotAPrompt() {
        #expect(terminal("hello").promptInput() == nil)
        #expect(terminal(prompt + "ls\r\n\u{1b}]133;C\u{7}a b c").promptInput() == nil, "the command is running")
        #expect(terminal(prompt + "vi\u{1b}[?1049h").promptInput() == nil, "a full-screen program is open")
    }

    @Test func listsBelowTheLineAreNotPartOfIt() {
        // What zsh does when Tab shows choices: prints them below and moves the cursor back up.
        let typed = terminal(prompt + "cd \u{1b}7\r\nDesktop/ Documents/\u{1b}8").promptInput()
        #expect(typed?.text == "cd " && typed?.isCursorAtEnd == true)
    }

    // What zsh says around a command: C when it starts, D when it ended.
    private let run = "\r\n\u{1b}]133;C\u{7}", end = "\u{1b}]133;D;0\u{7}"

    @Test func knowsWhichLineWasTypedWhenItsCommandHasStarted() {
        // Some shells can't tell it themselves: a space in front keeps a line out of their history.
        #expect(terminal(prompt + "ls" + run + "a\r\n" + end + prompt + " echo two" + run).lastTyped() == " echo two")
        #expect(terminal(prompt + " echo two" + run + (1...40).map { "n\($0)\r\n" }.joined()).lastTyped() == " echo two", "much may have been printed since")
        #expect(terminal(prompt + " echo two" + run + "two\r\n" + end + prompt + "next").lastTyped() == " echo two", "and it may have ended")
        #expect(terminal(prompt + "echo one two three four five six" + run).lastTyped() == "echo one two three four five six", "a line that wraps")
        #expect(terminal("\u{1b}]133;A\u{7}~/shop\r\n% \u{1b}]133;B\u{7}make" + run + "x").lastTyped() == "make", "a prompt of two rows")
        #expect(terminal(prompt + " vi x" + run + "\u{1b}[?1049h~\r\n~").lastTyped() == " vi x", "behind a full-screen program")
        #expect(terminal("hello\r\n").lastTyped() == nil && terminal(prompt + "half").lastTyped() == nil)
    }
    @Test func givesWhatTheLastCommandPrinted() {
        let all = prompt + "ls" + run + "a\r\nb\r\n" + end + prompt + "cat x" + run + "one\r\n\r\n  two\r\n" + end
        #expect(terminal(all).lastOutput(of: "cat x") == "one\n\n  two")
        #expect(terminal(all + prompt).lastOutput(of: "cat x") == "one\n\n  two", "the next prompt is not part of it")
        #expect(terminal(all + prompt + "git st").lastOutput(of: "cat x") == "one\n\n  two", "neither is what is typed there")
        #expect(terminal(all + prompt).lastOutput(of: "ls") == "a\nb", "an earlier one")
        #expect(terminal(all).lastOutput(of: "nothing like it") == nil)
    }
    @Test func joinsOutputThatWraps() {
        #expect(terminal(prompt + "x" + run + "one two three four five six\r\nseven\r\n" + end + prompt).lastOutput(of: "x") == "one two three four five six\nseven")
    }
    @Test func aQuietCommandPrintsNothing() {
        #expect(terminal(prompt + "true" + run + end + prompt).lastOutput(of: "true") == "")
    }
    @Test func knowsLongAndOldCommands() {
        let long = "echo one two three four five six"
        #expect(terminal(prompt + long + run + "ok\r\n" + end + prompt).lastOutput(of: long) == "ok")
        let lines = (1...50).map { "n\($0)\r\n" }.joined()
        #expect(terminal(prompt + "seq" + run + lines + end + prompt).lastOutput(of: "seq")?.split(separator: "\n").count == 50, "also what has scrolled away")
        #expect(terminal(prompt + "seq" + run + lines + end + prompt).lastOutput(of: "seq", rows: 10) == "n1\nn2\n…\nn43\nn44\nn45\nn46\nn47\nn48\nn49\nn50")
    }
    @Test func theShellsMarkForAMissingLineEndIsNotOutput() {
        // zsh prints a reversed % when the output doesn't end with a new line.
        #expect(terminal(prompt + "printf x" + run + "no end\u{1b}[7m%\u{1b}[27m" + String(repeating: " ", count: 19) + "\r \r" + end + prompt).lastOutput(of: "printf x") == "no end")
        #expect(terminal(prompt + "df" + run + "disk 80%\r\n" + end + prompt).lastOutput(of: "df") == "disk 80%")
        #expect(terminal(prompt + "x" + run + "padded    \r\nb   \r\n" + end + prompt).lastOutput(of: "x") == "padded\nb")
    }
}

/// A shell paints its prompt again when the size changes, beginning at the row where it believes the prompt starts. The lines have wrapped differently by then,
/// so bash is often wrong about that. What it sends here was recorded from the Mac's own bash 3.2 and from bash 5.1 on Debian.
@Suite struct PromptAfterResizeTests {
    private let quiet = Quiet()
    private let words = "root@a-machine:/home/someone/projects/shop# "
    private var prompt: String { "\u{1b}]133;A\u{7}" + words + "\u{1b}]133;B\u{7}" }
    private func terminal(_ text: String = "", cols: Int = 60) -> Terminal {
        let t = Terminal(delegate: quiet, options: TerminalOptions(cols: cols, rows: 12))
        t.feed(text: "one\r\ntwo\r\n" + prompt + text)
        return t
    }
    /// Everything there is, with lines that wrap joined again.
    private func lines(_ t: Terminal) -> [String] {
        var all: [String] = []
        for row in 0..<1000 {
            guard let line = t.bufferLine(atRow: row) else { break }
            let text = line.translateToString(trimRight: false).replacingOccurrences(of: "\u{0}", with: " ")
            if line.isWrapped, !all.isEmpty { all[all.count - 1] += text } else { all.append(text) }
        }
        all = all.map { String($0.reversed().drop { $0 == " " }.reversed()) }
        while all.last?.isEmpty == true { all.removeLast() }
        return all
    }
    private var line: String { String(words.dropLast()) }
    private func up(_ rows: Int) -> String { String(repeating: "\u{1b}[A", count: rows) }
    private let start = "\r\u{1b}[K"

    @Test func leavesNoPiecesOfTheOldPromptBehind() {
        let newer = terminal()
        for width in [24, 60, 15, 60, 30] { newer.resize(cols: width, rows: 12); newer.feed(text: start + prompt) }
        #expect(lines(newer) == ["one", "two", line], "bash 5 never goes up")
        let older = terminal()
        for (width, rows) in [(24, 0), (60, 1), (15, 0), (60, 2)] { older.resize(cols: width, rows: 12); older.feed(text: start + up(rows) + prompt) }
        #expect(lines(older) == ["one", "two", line], "bash 3 goes up by what it remembers")
    }
    @Test func alsoWhenOnlyTheHeightChanges() {
        let t = terminal(cols: 24)
        for height in [10, 8, 12] { t.resize(cols: 24, rows: height); t.feed(text: start + prompt) }
        #expect(lines(t) == ["one", "two", line])
    }
    @Test func alsoWithHalfACommandTypedAndWhileTheWindowIsStillBeingDragged() {
        let typed = "git commit -m 'a long message about it'"
        let t = terminal(typed)
        // Over a slow line, what was painted for one width arrives when the next one is there already.
        t.resize(cols: 24, rows: 12); t.resize(cols: 40, rows: 12); t.feed(text: start + up(1) + prompt + typed)
        t.resize(cols: 60, rows: 12); t.feed(text: start + up(3) + prompt + typed); t.feed(text: start + up(2) + prompt + typed)
        t.feed(text: start + up(1) + prompt + typed)
        #expect(lines(t) == ["one", "two", line + " " + typed])
        #expect(t.promptInput()?.text == typed && t.promptInput()?.isCursorAtEnd == true)
    }
    /// With some language settings bash doesn't leave the wrapping to the terminal. It ends a full row itself.
    private func painted(_ typed: String = "", for width: Int) -> String {
        var text = "\u{1b}]133;A\u{7}", count = 0
        for c in words + typed {
            if count > 0, count % width == 0 { text += "\r\n\r" }
            text.append(c); count += 1
            if count == words.count { text += "\u{1b}]133;B\u{7}" }
        }
        return text
    }
    @Test func alsoWhenBashEndsTheRowsItself() {
        let t = terminal()
        for width in [24, 60, 15, 60, 30, 20, 60] { t.resize(cols: width, rows: 12); t.feed(text: start + painted(for: width)) }
        #expect(lines(t) == ["one", "two", line])
        let typed = "git commit -m 'a long message about it'", u = terminal(typed)
        for width in [40, 24, 60] { u.resize(cols: width, rows: 12); u.feed(text: start + painted(typed, for: width)) }
        #expect(lines(u).prefix(2) == ["one", "two"] && lines(u).joined().contains(words + typed) && lines(u).joined().components(separatedBy: "root@").count == 2, "\(lines(u))")
        // While a window is dragged over a slow line.
        let v = terminal()
        v.resize(cols: 24, rows: 12); v.resize(cols: 60, rows: 12); v.feed(text: start + painted(for: 24)); v.resize(cols: 50, rows: 12)
        v.feed(text: start + painted(for: 60)); v.resize(cols: 60, rows: 12); v.feed(text: start + painted(for: 50)); v.feed(text: start + painted(for: 60))
        #expect(lines(v) == ["one", "two", line])
    }
    @Test func keepsWhatAJobBehindThePromptHasPrinted() {
        let t = terminal("\r\nserver started\r\nready\r\n")
        t.resize(cols: 40, rows: 12); t.feed(text: start + prompt)
        #expect(lines(t).contains("server started") && lines(t).contains("ready"))
    }
    @Test func keepsTheChoicesThatTabLists() {
        let t = terminal("cd D", cols: 60)
        t.resize(cols: 50, rows: 12); t.feed(text: start + prompt + "cd D")
        t.sendUserInput(Array("\t\t".utf8)[...])
        t.feed(text: "\r\nDesktop/ Documents/\r\n" + prompt + "cd D")
        #expect(lines(t) == ["one", "two", line + " cd D", "Desktop/ Documents/", line + " cd D"])
    }
    @Test func keepsALineGivenUpWithControlC() {
        let t = terminal("half a line")
        t.resize(cols: 50, rows: 12); t.feed(text: start + prompt + "half a line")
        t.sendUserInput([3][...])
        t.feed(text: "^C\r\n" + prompt)
        #expect(lines(t) == ["one", "two", line + " half a line^C", line])
    }
}

@MainActor @Suite struct EngineViewTests {
    /// Over SSH, any program on any machine could otherwise fetch the password you copied a minute ago.
    @Test func programsCanCopy() async throws {
        let view = EngineView(theme: Theme.all[0], fontSize: 13, size: NSSize(width: 800, height: 400)), own = EngineView.clipboard
        EngineView.clipboard = NSPasteboard(name: .init("linger-test-copy")); EngineView.clipboard.clearContents()
        defer { EngineView.clipboard.releaseGlobally(); EngineView.clipboard = own }
        view.feed(text: "\u{1b}]52;c;" + Data("from claude ✓".utf8).base64EncodedString() + "\u{7}")
        for _ in 0..<100 where EngineView.clipboard.string(forType: .string) == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(EngineView.clipboard.string(forType: .string) == "from claude ✓")
    }
    @Test func programsCannotReadTheClipboard() {
        let view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let handedOver = view.clipboardRead(source: view) != nil
        #expect(!handedOver)
    }
}

@Suite struct LiveRowsTests {
    @MainActor private func view(_ text: String) -> TerminalView {
        let v = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 120)); v.feed(text: text); return v
    }
    @Test @MainActor func showTheBottomEvenWhenScrolledUp() {
        let v = view((1...60).map { "line \($0)\r\n" }.joined() + "last")
        v.scrollUp(lines: 30)
        #expect(v.visibleRowsText(0..<v.terminalDimensions.rows).contains("last") == false, "the person is reading further up")
        #expect(v.liveRows().last { !$0.isEmpty } == "last")
    }
    @Test @MainActor func canLeaveOutFaintText() {
        let v = view("\u{276f} \u{1b}[2mrun the tests\u{1b}[22m\r\n\u{276f} typed \u{1b}[2mghost\u{1b}[0m 文字")
        #expect(v.liveRows()[0] == "❯ run the tests" && v.liveRows(withoutFaint: true)[0].trimmingCharacters(in: .whitespaces) == "❯")
        #expect(v.liveRows(withoutFaint: true)[1].split(separator: " ").joined(separator: " ") == "❯ typed 文字")
    }
}
