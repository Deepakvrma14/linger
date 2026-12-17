import Foundation
import Testing
@testable import LingerCore

/// Read from recordings of the real program, see Fixtures.
@Suite struct ClaudeScreenTests {
    private let asking = Recording("claude-permission-and-questions"), planning = Recording("claude-plan"), working = Recording("claude-trust-and-work"), files = Recording("claude-files-fetch-and-own-words")

    private func question(_ rows: [String]) -> Question? { if case .asks(let q) = ClaudeScreen.read(rows) { q } else { nil } }

    @Test func readsAPermission() throws {
        let q = try #require(question(asking.last("Bash command", "Do you want to proceed?", "esc to cancel", "4. No")))
        #expect(q.kind == .permission)
        #expect(q.detail == "mkdir -p probe-dir && date > probe-dir/a.txt")
        #expect(q.options.map(\.keys) == ["1", "2", "3", "4"])
        #expect(q.options.map(\.label) == ["Yes", "Yes, and don't ask again for mkdir -p probe-dir and date commands in /private/tmp/claude-501/s/659559909093/scratchpad/play/shop-api", "Yes, and switch to auto mode", "No"])
        #expect(q.options[2].detail == "auto mode handles these prompts for you")
        #expect(q.phrase == "wants to run: mkdir -p probe-dir && date > probe-dir/a.txt")
        #expect(q.quick.map(\.label) == ["Yes", "No"], "the top line never offers to switch checks off")
    }

    @Test func readsWishesToWriteAndEditFiles() throws {
        let new = try #require(question(files.first("Do you want to create hello.txt?", "3. No", "esc to cancel")))
        #expect(new.kind == .permission && new.phrase == "wants to write hello.txt" && new.detail == "1 one\n2 two")
        #expect(new.options.map(\.label) == ["Yes", "Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session", "No"] && new.quick.map(\.keys) == ["1", "3"])
        let edit = try #require(question(files.last("Do you want to make this edit to hello.txt?", "3. No", "esc to cancel")))
        #expect(edit.kind == .permission && edit.phrase == "wants to edit hello.txt")
        #expect(edit.detail == "1  one\n2 -two\n2 +three")
    }

    @Test func readsAWishToOpenAPage() throws {
        let q = try #require(question(files.first("Do you want to allow Claude to fetch this content?", "3. No", "esc to cancel")))
        #expect(q.kind == .permission && q.phrase == "wants to open example.com")
        #expect(q.detail?.hasPrefix("url: https://example.com/\n") == true && q.detail?.contains("prompt: Return only") == true)
        #expect(q.options[2].needsText)
        #expect(q.quick == [Answer(label: "Yes", keys: "1"), Answer(label: "No", keys: "\u{1b}")], "a plain no is always possible")
    }

    @Test func readsAnAnswerInOwnWords() throws {
        let before = try #require(question(files.first("Which colour?", "❯ 1. Red", "enter to select")))
        #expect(before.options.map(\.label) == ["Red", "Blue", "Type something else"] && before.options[2].needsText && before.quick.count == 2)
        // While it is being written, it is still the same question.
        let during = try #require(question(files.last("Which colour?", "❯ 3. green please")))
        #expect(during.isSame(as: before) && during.options[2].needsText)
    }

    @Test func readsAQuestionWithSeveralChoices() throws {
        let q = try #require(question(asking.first("Which parts should I test?", "1. [ ] Login", "Next", "space to toggle")))
        #expect(q.kind == .question && q.text == "Which parts should I test?" && q.isMultiple)
        #expect(q.options.map(\.label) == ["Login", "Payments", "Search", "Type something else"])
        #expect(q.options[0] == Answer(label: "Login", detail: "Test the login flow and authentication behaviour.", keys: "1", isOn: false))
        #expect(q.options[3].needsText)
        #expect(q.next == "\t" && q.phrase == "asks: Which parts should I test?" && q.quick.isEmpty)
        let after = try #require(question(asking.first("Which parts should I test?", "1. [✔] Login", "Next", "space to toggle")))
        #expect(after.options[0].isOn == true && after.options[1].isOn == false)
    }

    @Test func readsAQuestionWithOneChoice() throws {
        let q = try #require(question(asking.first("Which database?\n", "1. Staging", "enter to select")))
        #expect(q.text == "Which database?" && !q.isMultiple && q.next == nil)
        #expect(q.quick == [Answer(label: "Staging", detail: "Use the staging database environment.", keys: "1"), Answer(label: "Preprod", detail: "Use the preprod database environment.", keys: "2")])
    }

    @Test func readsTheSummaryOfSeveralAnswers() throws {
        let q = try #require(question(asking.first("Parts:     Login", "Submit answers", "enter to select")))
        #expect(q.text == "Submit these answers?" && q.detail == "Parts: Login\nDatabase: Staging" && q.phrase == "asks: Submit these answers?" && q.quick.map(\.label) == ["Submit answers", "Cancel"])
    }

    @Test func readsAPlan() throws {
        let q = try #require(question(planning.first("Ready to code?", "Would you like to proceed?", "esc to cancel", "3. Tell Claude")))
        #expect(q.kind == .plan && q.phrase == "has a plan ready")
        #expect(q.detail?.hasPrefix("Create notes.txt in /private/tmp") == true && q.detail?.contains("Verify by reading") == true)
        #expect(q.options.map(\.label) == ["Yes, and use auto mode", "Yes, manually approve edits", "Tell Claude what to change"] && q.options[2].needsText)
        #expect(q.quick.isEmpty, "a plan should be read before it is answered")
    }

    @Test func theParagraphsOfAPlanStayApart() throws {
        let dashes = "  " + String(repeating: "╌", count: 60)
        let q = try #require(question([String(repeating: "▔", count: 60), "   Ready to code?", "   Here is Claude's plan:", "", dashes, "   Plan: create todo.txt", "", "   Steps", "", "   1. Write it.", "     Then read it.", dashes, "", "", "  " + String(repeating: "─", count: 58), "", "   Would you like to proceed?", "", "   ❯ 1. Yes, and use auto mode", "     2. Tell Claude what to change", "", "   ctrl+g to edit in Vim · ~/.claude/plans/a.md · esc to cancel"]))
        #expect(q.kind == .plan && q.detail == "Plan: create todo.txt\n\nSteps\n\n1. Write it.\n  Then read it.")
    }

    @Test func readsTheTrustQuestion() throws {
        var rows = working.first("Accessing workspace", "No, exit", "❯ Yes, I trust this folder", "enter to confirm")
        #expect(question(rows)?.options.map(\.keys) == ["\u{1b}[A\r", "\r"], "the keys depend on where the pointer is")
        rows = rows.map { $0 == "   No, exit" ? " ❯ No, exit" : $0.replacingOccurrences(of: "❯ Yes", with: "  Yes") }
        let q = try #require(question(rows))
        #expect(q.kind == .trust && q.detail == "/private/tmp/claude-501/s/659559909093/scratchpad/play/shop-api")
        #expect(q.options == [Answer(label: "No, exit", keys: "\r"), Answer(label: "Yes, I trust this folder", keys: "\u{1b}[B\r")])
        #expect(q.quick.isEmpty)
    }

    @Test func tellsWorkingFromReady() {
        #expect(ClaudeScreen.read(working.first("Mulling… (1s")) == .working)
        #expect(ClaudeScreen.read(working.last("✻ Baked for 2s", "auto mode on (shift+tab to cycle)")) == .ready)
        #expect(ClaudeScreen.read(asking.last("Interrupted · What should Claude do instead?", "? for shortcuts")) == .ready)
    }

    @Test func knowsWhatIsHalfWrittenInTheInputLine() {
        let rule = String(repeating: "─", count: 60)
        func typed(_ rows: [String], bright: [String]? = nil) -> String? { ClaudeScreen.typed([rule] + rows + [rule, "  ? for shortcuts"], bright: [rule] + (bright ?? rows) + [rule, "  ? for shortcuts"]) }
        #expect(typed(["❯ fix the"]) == "fix the" && typed(["❯ fix the", "  login"]) == "fix the login")
        #expect(typed(["❯"]) == "" && typed(["❯ run the tests"], bright: ["❯"]) == "", "a faint suggestion was not typed by anyone")
        #expect(ClaudeScreen.typed(["$ ls", "a b"], bright: ["$ ls", "a b"]) == nil)
    }

    @Test func halfDrawnOrOtherScreensAskNothing() {
        #expect(ClaudeScreen.read([]) == .unknown)
        #expect(ClaudeScreen.read(["$ cat steps.md", "1. Yes", "2. No", "press esc to cancel", "$ "]) == .unknown, "a printed list has no pointer")
        // A dialog whose upper half has already been overwritten must not be taken for a new question.
        for s in asking.screens + planning.screens + working.screens + files.screens {
            guard let q = question(s) else { continue }
            #expect(!q.text.isEmpty && q.options.count >= 2 && !q.text.contains("│") && !q.text.contains("⎿"), "\(q)")
        }
    }

    @Test func aStatusAloneIsEnoughForASentence() {
        #expect(Question(message: "answer: Which database? (Staging · Preprod)", isPermission: false).phrase == "asks: Which database?")
        #expect(Question(message: "approve Bash: rm -rf build", isPermission: true).phrase == "wants to run: rm -rf build")
        #expect(Question(message: "approve Update: /Users/me/shop/src/auth.ts", isPermission: true).phrase == "wants to edit auth.ts")
        #expect(Question(message: "approve Edit: src/auth.ts", isPermission: true).phrase == "wants to edit auth.ts")
        #expect(Question(message: "approve Write: /Users/me/shop/notes.md", isPermission: true).phrase == "wants to write notes.md")
        #expect(Question(message: "approve Fetch: https://example.com", isPermission: true).phrase == "wants to open https://example.com")
        #expect(Question(message: "approve mcp__db__query: select 1", isPermission: true).phrase == "wants to use mcp__db__query: select 1")
        #expect(Question(message: "approve plan", isPermission: true).phrase == "has a plan ready")
        #expect(Question(message: "trust this folder", isPermission: true).phrase == "asks: trust this folder?")
        #expect(Question(message: nil, isPermission: true).phrase == "needs your permission")
        #expect(Question(message: nil, isPermission: false).phrase == "asks you something")
    }

    @Test func sameQuestionOrNot() throws {
        let a = try #require(question(asking.first("Which database?\n", "1. Staging", "enter to select")))
        let b = try #require(question(asking.first("Which parts should I test?", "1. [ ] Login", "Next", "space to toggle")))
        let c = try #require(question(asking.first("Which parts should I test?", "1. [✔] Login", "Next", "space to toggle")))
        #expect(!a.isSame(as: b) && b.isSame(as: c), "ticking a box doesn't make it another question")
    }
}
