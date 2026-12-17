import Foundation
import Testing
@testable import LingerCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

@Suite struct ActivityTests {
    private func terminal(_ signals: [(Double, Signal)], seen: Bool = false) -> TerminalRecord {
        var t = TerminalRecord(place: .mac, created: start)
        for (seconds, signal) in signals { t.take(signal, now: at(seconds), isSeen: seen) }
        return t
    }
    private let claude: [(Double, Signal)] = [(0, .shell(.at(folder: "/x", branch: "main"))), (1, .shell(.started("claude --resume"))), (2, .chat(.idle))]

    @Test func followsCommands() {
        var t = terminal([(0, .shell(.at(folder: "/x", branch: "main"))), (5, .shell(.started("npm test")))])
        #expect(t.folder == "/x" && t.branch == "main" && t.activity == .running && t.command == "npm test" && t.since == at(5))
        t.take(.shell(.ended(0)), now: at(8), isSeen: false)
        #expect(t.activity == .atPrompt && !t.isUnseen, "quick commands are no news")
    }

    @Test func anIdleTerminalRemembersWhatItWasFor() {
        var t = terminal([(0, .shell(.at(folder: "/Users/me/shop", branch: nil)))])
        #expect(t.sentence(now: at(1), home: "/Users/me") == "~/shop")
        t.take(.shell(.started("git pull")), now: at(5), isSeen: true); t.take(.shell(.ended(0)), now: at(8), isSeen: true); t.take(.shell(.at(folder: "/Users/me/shop", branch: nil)), now: at(8), isSeen: true)
        #expect(t.sentence(now: at(20), home: "/Users/me") == "git pull, just now" && t.sentence(now: at(8 + 300), home: "/Users/me") == "git pull, 5m ago")
        t.take(.shell(.started("ls")), now: at(400), isSeen: true); t.take(.shell(.ended(0)), now: at(400), isSeen: true); t.take(.shell(.started("cd ..")), now: at(401), isSeen: true); t.take(.shell(.ended(0)), now: at(401), isSeen: true)
        #expect(t.lastCommand == "git pull", "looking around says nothing about a terminal")
    }

    @Test func knowsWhatClosingWouldEnd() {
        func after(_ signals: [(Double, Signal)]) -> TerminalRecord { terminal([(0, .shell(.at(folder: "/x", branch: nil)))] + signals) }
        #expect(after([]).closingEnds == nil && !after([]).isWorthKeeping)
        #expect(after([(1, .shell(.started("npx vite")))]).closingEnds == "npx vite is still running and will be stopped." && after([(1, .shell(.started("npx vite")))]).isWorthKeeping)
        #expect(after([(1, .shell(.started("PGPASSWORD=x pg_dump shop")))]).closingEnds == "pg_dump is still running and will be stopped.")
        #expect(after([(1, .shell(.startedMaybe("")))]).closingEnds == "A command is still running and will be stopped.")
        let background = after([(1, .shell(.started("npx vite &"))), (2, .shell(.ended(0))), (2, .shell(.at(folder: "/x", branch: nil, jobs: 1)))])
        #expect(background.activity == .atPrompt && background.closingEnds == "Something still runs in the background here and will be stopped." && background.isWorthKeeping)
        #expect(after([(2, .shell(.at(folder: "/x", branch: nil, jobs: 2)))]).closingEnds == "2 things still run in the background here and will be stopped.")
        #expect(after([(2, .shell(.at(folder: "/x", branch: nil, jobs: 2))), (3, .shell(.at(folder: "/x", branch: nil)))]).closingEnds == nil, "they have ended")
        let chat = after([(1, .shell(.started("claude"))), (2, .chat(.idle))])
        #expect(chat.closingEnds == nil && chat.isWorthKeeping, "a chat that waits for you is saved by Claude")
        #expect(after([(1, .shell(.started("claude"))), (2, .chat(.working(nil)))]).closingEnds == "Claude is in the middle of something. The chat is saved, so you can resume it later.")
        var waiting = after([]); waiting.linedUp = [LinedUp("git push", isForClaude: false)]
        #expect(waiting.closingEnds == "A message is still waiting to be sent." && waiting.isWorthKeeping)
        waiting.linedUp.append(LinedUp("x", isForClaude: true)); waiting.take(.shell(.started("make")), now: at(9), isSeen: true)
        #expect(waiting.closingEnds == "make is still running and will be stopped. 2 messages are still waiting to be sent.")
    }

    @Test func knowsWhetherItsMachineKeepsIt() {
        var t = TerminalRecord(place: .machine("dev")); #expect(!t.isKept)
        t.take(.shell(.connected(Arrival(isNew: true, helper: "1", home: "/h", shell: "/bin/bash", folder: "/h"))), now: at(1), isSeen: true); #expect(t.isKept)
        t.take(.shell(.noHelper(system: "Linux x86_64", home: "/h")), now: at(2), isSeen: true); #expect(!t.isKept, "now it is an ordinary login")
    }

    /// For logins that tell nothing about themselves.
    @Test func seesAPromptByItsLooks() {
        for row in ["$ ", "me@dev:~/shop$ ", "root@dev:/# ", "dev% ", "[me@dev ~]$ ", "dev> ", "❯ ", "~ ➜ ", "me@dev:~$"] { #expect(looksLikePrompt(row), "\(row)") }
        for row in ["", "  ", "me@dev:~$ tail -f x", "Password: ", "100%", "compiling 80% ", "-- more --", "shop=> \\x", "price $ 5", ">>> x", "total 12"] { #expect(!looksLikePrompt(row), "\(row)") }
    }

    @Test func aNewTerminalOnAMachineKnowsItsFolderAtOnce() {
        var t = TerminalRecord(place: .machine("dev"))
        t.take(.shell(.connected(Arrival(isNew: true, helper: "1", home: "/home/me", shell: "/bin/bash", folder: "/home/me/shop"))), now: at(1), isSeen: true)
        #expect(t.sentence(now: at(1), home: "/Users/me") == "~/shop" && t.name(home: "/Users/me") == "shop")
        t.take(.shell(.at(folder: "/srv", branch: nil)), now: at(2), isSeen: true)
        t.take(.shell(.connected(Arrival(isNew: false, helper: "1", home: "/home/me", shell: "/bin/bash", folder: "/home/me"))), now: at(3), isSeen: true)
        #expect(t.folder == "/srv", "one that was running all along is where it was")
    }

    @Test func longCommandsAreNewsWhenNobodyWatches() {
        let build: [(Double, Signal)] = [(0, .shell(.started("npm run build"))), (95, .shell(.ended(0))), (95, .shell(.at(folder: "/x", branch: nil)))]
        #expect(terminal(build).activity == .done("1m 35s") && terminal(build).isUnseen)
        #expect(terminal(build, seen: true).activity == .atPrompt && !terminal(build, seen: true).isUnseen)
        let failed = terminal([(0, .shell(.started("make"))), (40, .shell(.ended(2)))])
        #expect(failed.activity == .failed("code 2"))
        #expect(terminal([(0, .shell(.started("npx vite"))), (4000, .shell(.ended(130)))]).activity == .atPrompt, "stopped by hand")
    }

    @Test func aSecretInACommandIsNeverKept() {
        for (line, name) in [("PGPASSWORD=hunter2 pg_dump shop", "pg_dump"), (" curl https://internal/x", "curl"), ("aws configure set aws_secret_access_key abc", "aws"), ("sudo mysql -phunter2", "mysql")] {
            var t = terminal([(0, .shell(.started(line)))])
            #expect(t.command == name && !t.isCommandWhole && t.activity == .running, "\(line): \(t.command ?? "-")")
            t.take(.shell(.ended(0)), now: at(40), isSeen: false); #expect(t.lastCommand == name && t.news(name: "x").who == name)
        }
        #expect(terminal([(0, .shell(.started("TOKEN=abc")))]).command == nil, "nothing is left to call it by")
        #expect(terminal([(0, .shell(.started("https://me:pw@host/x")))]).command == nil)
        let t = terminal([(0, .shell(.started("npm test")))]); #expect(t.command == "npm test" && t.isCommandWhole)
    }

    @Test func onlyAWholeCommandCanBeRunAgain() {
        // The shell hooks cut what is very long. Half a command can do something else than the whole one.
        #expect(!terminal([(0, .shell(.started("rm -rf /srv/app…")))]).isCommandWhole)
    }

    @Test func aCommandNobodyKnowsStillRuns() {
        let t = terminal([(0, .shell(.started("git pull"))), (1, .shell(.ended(0))), (2, .shell(.startedMaybe("")))])
        #expect(t.activity == .running && t.command == nil && t.sentence(now: at(3), home: "/") == "running")
    }

    @Test func whatIsLinedUpOnlyGoesWhereItWasMeantToGo() {
        var t = terminal(claude)
        t.linedUp = [LinedUp("run `make` and tell me", isForClaude: true), LinedUp("git push", isForClaude: false)]
        #expect(t.nextLinedUp == 0)
        t.take(.chat(nil), now: at(50), isSeen: true); t.take(.shell(.ended(0)), now: at(50), isSeen: true); t.take(.shell(.at(folder: "/x", branch: nil)), now: at(50), isSeen: true)
        #expect(!t.isChat && t.nextLinedUp == 1, "never words for Claude in a shell")
        t.linedUp.removeLast(); #expect(t.nextLinedUp == nil)
        t.take(.shell(.started("claude -c")), now: at(60), isSeen: true); #expect(t.nextLinedUp == 0, "Claude is back")
    }

    @Test func lookingAtItClearsTheNews() {
        var t = terminal([(0, .shell(.started("make"))), (40, .shell(.ended(0)))])
        t.look(); #expect(t.activity == .atPrompt && !t.isUnseen)
        var c = terminal(claude + [(3, .chat(.working(nil))), (60, .chat(.done))])
        #expect(c.activity == .done(nil) && c.isUnseen)
        c.look(); #expect(c.activity == .chatReady && !c.isUnseen)
    }

    @Test func followsAChat() {
        var t = terminal(claude); #expect(t.activity == .chatReady && t.isChat)
        t.take(.chat(.working(nil)), now: at(10), isSeen: false); t.take(.chat(.working("editing auth.ts")), now: at(20), isSeen: false)
        #expect(t.activity == .working("editing auth.ts") && t.since == at(10), "the time is that of the whole piece of work")
        t.take(.chat(.blocked(message: "answer: Which database? (Staging · Preprod)", isPermission: false)), now: at(30), isSeen: false)
        #expect(t.activity.question?.text == "Which database?" && t.since == at(30))
        let read = Question(kind: .question, text: "Which database?", options: [Answer(label: "Staging", keys: "1")])
        t.take(.screen(.asks(read)), now: at(31), isSeen: false)
        #expect(t.activity == .needsYou(read) && t.since == at(30), "the screen adds the choices")
        t.take(.chat(.working(nil)), now: at(40), isSeen: false); #expect(t.activity == .working(nil) && t.since == at(40))
        t.take(.chat(.idle), now: at(50), isSeen: false); #expect(t.activity == .chatReady, "interrupted: nothing to report")
        t.take(.chat(nil), now: at(60), isSeen: false); t.take(.shell(.ended(0)), now: at(60), isSeen: false)
        #expect(t.activity == .atPrompt && !t.isChat && t.topic == nil)
    }

    @Test func topicComesFromTheTitle() {
        var t = terminal(claude + [(3, .title("✳ Claude Code"))]); #expect(t.topic == nil)
        t.take(.title("✳ Fix login redirect"), now: at(4), isSeen: true); #expect(t.topic == "Fix login redirect")
        t.take(.title("Add \u{1b}[31mnotes\u{202e}.txt"), now: at(5), isSeen: true); #expect(t.topic == "Add notes.txt")
        t.take(.title("Claude Code"), now: at(6), isSeen: true); #expect(t.topic == "Add notes.txt")
        t.take(.title(""), now: at(6), isSeen: true); #expect(t.topic == "Add notes.txt")
        #expect(terminal([(0, .title("me@mac: ~"))]).topic == nil, "other programs' titles are not topics")
    }

    @Test func olderClaudesOnMachinesAreUnderstoodFromTheirTitleAndScreen() {
        var t = terminal([(0, .shell(.started("claude"))), (1, .title("⠂ Fix nginx"))])
        #expect(t.activity == .working(nil) && t.topic == "Fix nginx")
        t.take(.title("✳ Fix nginx"), now: at(60), isSeen: false); #expect(t.activity == .done(nil))
        let q = Question(kind: .question, text: "Restart now?", options: [Answer(label: "Yes", keys: "1")])
        t.take(.screen(.asks(q)), now: at(70), isSeen: false); #expect(t.activity == .needsYou(q))
        t.take(.screen(.working), now: at(80), isSeen: false); #expect(t.activity == .working(nil))
    }

    @Test func theScreenDoesNotOverruleAStatus() {
        // /model shows a list as well, but nobody is waiting for an answer.
        let menu = Question(kind: .question, text: "Select model", options: [Answer(label: "Opus", keys: "1")])
        #expect(terminal(claude + [(3, .screen(.asks(menu)))]).activity == .chatReady)
        #expect(terminal(claude + [(3, .chat(.working(nil))), (4, .screen(.ready))]).activity == .working(nil))
        #expect(terminal(claude + [(3, .chat(.blocked(message: nil, isPermission: true))), (4, .screen(.ready))]).activity.isWaiting, "not drawn yet")
    }

    @Test func comingBackToARunningChat() {
        // After a restart of the app nothing is re-sent, so what the screen shows counts until the next status.
        var t = terminal(claude + [(3, .chat(.working(nil)))]); t.take(.reattached, now: at(100), isSeen: false)
        #expect(t.activity == .working(nil))
        t.take(.screen(.ready), now: at(101), isSeen: false); #expect(t.activity == .done(nil), "it finished while the app was closed")
        t.take(.screen(.ready), now: at(102), isSeen: false); #expect(t.activity == .done(nil) && t.since == at(101))
    }

    @Test func aChatOnAMachineOutlivesItsConnection() {
        let q = Question(kind: .question, text: "Where to?", options: [Answer(label: "Staging", keys: "1")])
        // Started in a way that doesn't look like Claude, so only its status told.
        let started: [(Double, Signal)] = [(0, .shell(.at(folder: "/a", branch: nil))), (1, .shell(.started("cd shop && ./run"))), (2, .chat(.idle)), (3, .chat(.blocked(message: "Where to?", isPermission: false)))]
        var t = terminal(started); #expect(t.isChat && t.activity.isWaiting)
        // The view is emptied when it connects again, and with it goes what Claude said before. That can be heard before or after the news that it's back.
        t.take(.silent, now: at(10), isSeen: false); t.take(.chat(nil), now: at(11), isSeen: false); t.take(.reattached, now: at(12), isSeen: false); t.take(.chat(nil), now: at(12), isSeen: false)
        #expect(t.isChat && t.activity.isWaiting)
        t.take(.screen(.asks(q)), now: at(13), isSeen: false); #expect(t.activity == .needsYou(q))
        t.take(.shell(.ended(0)), now: at(20), isSeen: false); #expect(!t.isChat, "and it ends like any other")
        t = terminal(started + [(4, .chat(nil))]); #expect(!t.isChat && t.activity == .running, "Claude itself has closed")
    }

    @Test func aCommandThatEndedWhileTheAppWasClosed() {
        let running: [(Double, Signal)] = [(0, .shell(.at(folder: "/a", branch: nil))), (1, .shell(.started("npm test")))]
        var t = terminal(running); t.take(.reattached, now: at(500), isSeen: false); #expect(t.activity == .running)
        t.take(.prompt, now: at(501), isSeen: false)
        #expect(t.activity == .done(nil) && t.isUnseen && t.sentence(now: at(501), home: "/u") == "done meanwhile: npm test")
        t.look(); #expect(t.activity == .atPrompt && t.sentence(now: at(900), home: "/u") == "npm test", "nobody knows when it ended")
        t = terminal(running); t.take(.prompt, now: at(501), isSeen: true); #expect(t.activity == .atPrompt && t.command == nil && t.lastCommand == "npm test")
    }
    @Test func aChatThatWasClosedMeanwhile() {
        var t = terminal(claude + [(3, .chat(.working(nil)))]); t.take(.prompt, now: at(100), isSeen: false)
        #expect(t.activity == .atPrompt && !t.isChat)
    }
    @Test func aPromptIsNoNewsOtherwise() {
        var t = terminal([(0, .shell(.at(folder: "/a", branch: nil))), (1, .shell(.started("ls"))), (2, .shell(.ended(0))), (2, .shell(.at(folder: "/a", branch: nil)))]), before = t
        t.take(.prompt, now: at(50), isSeen: false); #expect(t == before); before = t
    }

    @Test func endsForGood() {
        var t = terminal(claude); t.take(.gone, now: at(9), isSeen: false); #expect(t.activity == .ended)
    }
}
