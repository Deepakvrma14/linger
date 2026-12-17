import AppKit
import LingerCore
import SwiftTerm
import Testing
@testable import Linger

/// The app as a whole, the way someone uses it.
extension Windows {
@MainActor @Suite(.serialized) struct AppTests {
    private func rig(_ workspace: Workspace? = nil, _ files: [String: String] = [:], _ body: (Rig) async -> Void) async {
        let r = Rig(workspace, files); #expect(await r.ready(r.here), "\(r.screen(r.here))")
        await body(r); r.end()
    }

    // MARK: Words go only where they were meant to go

    @Test func aMessageForClaudeNeverRunsAsACommand() async {
        await rig { r in
            let id = r.here; await r.run("cd ~/work", in: id)
            await r.chat("a", in: id, #"[{"do":"work","s":0.8},{"do":"exit"}]"#)
            r.model.lineUp("When done, run `touch made-by-the-shell` and tell me", in: id); r.model.lineUp("Then push it", in: id)
            #expect(r.record(id).linedUp.map(\.isForClaude) == [true, true])
            #expect(await r.wait { r.log("a").contains("GONE") }); #expect(await r.ready(id)); await r.pause(1)
            #expect(r.home.read("work/made-by-the-shell") == nil && !r.screen(id).contains("touch"), "\(r.screen(id))")
            #expect(r.record(id).linedUp.count == 2, "they wait for the next chat")
            #expect(r.model.notices[id]?.text == "Claude has closed. 2 messages for it are still waiting.", "\(r.model.notices)")
            // A command that is lined up now is none of Claude's business.
            r.model.lineUp("touch mine", in: id); #expect(await r.wait { r.home.read("work/mine") != nil }); #expect(r.record(id).linedUp.count == 2)
            await r.chat("b", in: id, #"[{"do":"ready"},{"do":"ready"},{"do":"work","s":9}]"#)
            #expect(await r.wait { r.log("b").contains("MESSAGE Then push it") }, "\(r.log("b"))")
            #expect(r.log("b").contains("MESSAGE When done, run `touch made-by-the-shell` and tell me") && r.record(id).linedUp.isEmpty)
        }
    }

    @Test func notEvenAfterTheMacWasRestarted() async {
        var w = Workspace(), t = TerminalRecord(id: "abcd2345", place: .mac); t.inChat = true; t.command = "claude"; t.chat = "chat-1"; t.activity = .working(nil); t.linedUp = [LinedUp("Then run `touch made-after-the-restart`", isForClaude: true)]
        w.add(t); w.selected = t.id
        await rig(w) { r in
            await r.pause(1); #expect(r.home.read("made-after-the-restart") == nil && r.record("abcd2345").linedUp.count == 1)
            guard case .resume("chat-1")? = r.model.notices["abcd2345"]?.action else { Issue.record("\(r.model.notices)"); return }
            r.model.act(on: r.model.notices["abcd2345"]!, in: "abcd2345")
            #expect(await r.wait { r.log("chat-1").contains("MESSAGE Then run `touch made-after-the-restart`") }, "\(r.log("chat-1")) \(r.screen("abcd2345"))")
        }
    }

    @Test func anOldOfferIsGoneOnceSomethingElseRuns() async {
        var w = Workspace(), t = TerminalRecord(id: "abcd2345", place: .mac); t.command = "touch again"; t.activity = .running
        w.add(t); w.selected = t.id
        await rig(w) { r in
            let id = r.here; let offer = r.model.notices[id]!; #expect(offer.action == .runAgain("touch again"))
            await r.chat("x", in: id, #"[{"do":"ready"}]"#)
            #expect(r.model.notices[id] == nil)
            // And if it was clicked at that very moment, the words still don't go to whatever runs now.
            r.model.act(on: offer, in: id); await r.pause(0.6); #expect(!r.log("x").contains("touch"), "\(r.log("x"))")
            r.type("bye\r", in: id); #expect(await r.wait { r.home.read("again") != nil }, "it runs at the next prompt: \(r.screen(id))")
        }
    }

    @Test func anOfferDoesNotMixWithWhatIsHalfTyped() async {
        var w = Workspace(), t = TerminalRecord(id: "abcd2345", place: .mac); t.command = "touch again"; t.activity = .running
        w.add(t); w.selected = t.id
        await rig(w) { r in
            let id = r.here; r.type("echo ", in: id); #expect(await r.wait { r.controller(id).view.promptInput()?.text == "echo " })
            r.model.act(on: r.model.notices[id]!, in: id); await r.pause(0.6); #expect(r.controller(id).view.promptInput()?.text == "echo ", "\(r.screen(id))")
            r.type("\u{3}", in: id); #expect(await r.wait { r.home.read("again") != nil })
        }
    }

    @Test func whatIsTypedIntoANewTerminalStaysApartFromItsFirstCommand() async {
        await rig(nil, [".zshrc": "PS1='> '; sleep 0.6"]) { r in
            let id = r.model.open(.mac, folder: r.home.url.path + "/work", run: ["touch first"])
            await r.pause(0.2); r.type("half", in: id)
            #expect(await r.wait { r.controller(id).view.promptInput()?.text == "half" }, "\(r.screen(id))"); await r.pause(0.5)
            #expect(r.controller(id).view.promptInput()?.text == "half" && r.home.read("work/first") == nil, "\(r.screen(id))")
            r.type("\u{3}", in: id); #expect(await r.wait { r.home.read("work/first") != nil }, "as soon as the line is empty")
        }
    }

    @Test func aMachineCannotOpenConnectionsFromThisMac() async {
        await rig { r in
            r.helperOnTheMachine(); let far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))")
            let before = r.model.workspace.terminals.count
            await r.run("printf '\\033]6973;%s;ssh;-oProxyCommand=touch made-on-the-mac;x\\007' \"$LINGER_TOKEN\"", in: far); await r.pause(0.5)
            #expect(r.model.workspace.terminals.count == before && r.home.read("made-on-the-mac") == nil)
        }
    }

    @Test func aKeyNextToYouIsFoundFromTheNewTerminalToo() async {
        await rig(nil, ["work/keys/mine": "k"]) { r in
            await r.run("cd ~/work", in: r.here); r.type("ssh -i keys/mine far\r", in: r.here)
            #expect(await r.wait { r.model.workspace.terminals.contains { $0.place == .machine("far") } })
            #expect(r.model.selected?.sshArguments.last?.hasSuffix(r.home.url.path.split(separator: "/").last! + "/work/keys/mine") == true, "\(r.model.selected!.sshArguments)")
        }
    }

    // MARK: A line the shell can't tell

    @Test func readsTheLineFromTheScreenWhenTheShellCannotTell() async {
        await rig(nil, ["far/.bash_profile": "HISTCONTROL=ignoreboth; PS1='far> '"]) { r in
            r.helperOnTheMachine(); let far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))")
            await r.run("make one", in: far); #expect(r.record(far).lastCommand == "make one")
            r.type("sleep 1\r", in: far); #expect(await r.wait { r.record(far).command == "sleep 1" }); #expect(await r.ready(far))
            r.type("sleep 1\r", in: far); #expect(await r.wait { r.record(far).command == "sleep 1" }, "the same again"); #expect(await r.ready(far))
            r.type(" sleep 1; make secret\r", in: far); #expect(await r.wait { r.record(far).activity == .running }); #expect(r.record(far).command == "sleep" && !r.record(far).isCommandWhole, "a space in front keeps it private: \(r.record(far).command ?? "-")")
        }
    }

    // MARK: Closing and quitting

    @Test func closingAsksWhenSomethingWouldBeLost() async {
        await rig { r in
            let id = r.here; var asked: [String] = []; r.model.ask = { _, why, _, _, then in asked.append(why); then(false) }
            await r.run("sleep 60 &", in: id); r.model.askToClose(id)
            #expect(asked == ["Something still runs in the background here and will be stopped."] && r.model.record(id) != nil)
            await r.run("kill %1; wait", in: id); asked = []
            let other = r.model.open(.mac); #expect(await r.ready(other)); r.model.change(other) { $0.linedUp = [LinedUp("push it", isForClaude: true)] }
            r.model.askToClose(other); #expect(asked == ["A message is still waiting to be sent."])
            asked = []; r.model.change(other) { $0.linedUp = [] }; r.model.askToClose(other); #expect(asked.isEmpty && r.model.record(other) == nil)
        }
    }

    /// Never one that can't be seen.
    @Test func commandWClosesWhatIsInFront() async {
        await rig { r in
            let a = r.here, b = r.model.open(.mac), c = r.model.open(.mac); #expect(await r.ready(b)); #expect(await r.ready(c))
            r.model.select(a); r.model.showOverview(); r.model.card = b; r.model.closeFront()
            #expect(r.model.workspace.terminals.map(\.id) == [a, c] && r.model.panel == .overview && r.model.card == c, "\(r.model.card ?? "-")")
            for open in [r.model.showPalette, r.model.showSeen, { r.model.compose() }] { r.model.putAway(); open(); r.model.closeFront(); #expect(r.model.panel == nil && r.model.workspace.terminals.count == 2) }
            r.model.closeFront(); #expect(r.model.workspace.terminals.map(\.id) == [c])
        }
    }

    @Test func anOrdinaryLoginIsClosedWithoutAskingOnlyWhenItLooksIdle() async {
        await rig { r in
            r.model.settings.machines["far"] = MachineSettings(keepsWork: false)
            var asked: [String] = []; r.model.ask = { _, why, _, _, then in asked.append(why); then(false) }
            let far = r.model.open(.machine("far")); #expect(await r.wait { r.screen(far).contains("far>") }, "\(r.screen(far))"); await r.pause(0.2)
            r.controller(far).wasUsed = true; r.type("sleep 1.5\r", in: far); await r.pause(0.4)
            r.model.askToClose(far); #expect(asked == ["This is an ordinary login, so whatever runs in it will be stopped."] && r.model.record(far) != nil)
            #expect(r.model.lostByQuitting.map(\.id) == [far])
            #expect(await r.wait { r.controller(far).view.lineBeforeCursor.hasPrefix("far>") }, "\(r.screen(far))")
            #expect(r.model.lostByQuitting.isEmpty)
            asked = []; r.model.askToClose(far); #expect(asked.isEmpty && r.model.record(far) == nil)
        }
    }

    @Test func workIsNotLostWithTheQuickTerminal() async {
        await rig { r in
            let quick = r.model.openQuick(size: NSSize(width: 600, height: 300)).id; #expect(await r.ready(quick))
            await r.run("sleep 60 &", in: quick); r.model.quit()
            let saved = JSONFile(r.model.folders.support.appendingPathComponent("terminals.json"), empty: Workspace()).load()
            #expect(saved.quick == nil && saved[quick] != nil && r.keeper.running().contains { $0.id == quick })
        }
    }

    @Test func leavingTheQuickTerminalNeverStopsWhatRunsInIt() async {
        await rig { r in
            let q = QuickTerminal(model: r.model), busy = q.fill().id; q.panel.makeFirstResponder(r.controller(busy).view); #expect(await r.ready(busy))
            await r.run("sleep 60 &", in: busy); r.key("\u{1b}", 53, to: q.panel)
            #expect(r.model.workspace.quick == nil && r.model.record(busy) != nil && r.keeper.running().contains { $0.id == busy }, "it moves into the list")
            let idle = q.fill().id; q.panel.makeFirstResponder(r.controller(idle).view); #expect(await r.ready(idle)); r.key("\u{1b}", 53, to: q.panel)
            #expect(r.model.workspace.quick == nil && r.model.record(idle) == nil, "with nothing going on it is simply gone")
        }
    }

    @Test func keysInTheSearchBarOfTheQuickTerminalStayThere() async {
        await rig { r in
            let q = QuickTerminal(model: r.model), c = q.fill(); q.panel.makeFirstResponder(c.view); #expect(await r.ready(c.id))
            r.type("make a", in: c.id); #expect(await r.wait { c.view.promptInput()?.text == "make a" }); c.find(); await r.pause(0.2); #expect(q.panel.firstResponder !== c.view)
            r.key("\u{7f}", 51, .command, to: q.panel); r.key("\u{F702}", 123, .command, to: q.panel); await r.pause(0.3)
            #expect(c.view.promptInput() == PromptInput(text: "make a", textBeforeCursor: "make a"), "\(String(describing: c.view.promptInput()))")
            q.panel.makeFirstResponder(c.view); r.key("\u{7f}", 51, .command, to: q.panel); #expect(await r.wait { c.view.promptInput()?.text == "" }, "in the terminal it clears the line")
        }
    }

    @Test func throwingTheQuickTerminalAwayAsksWhenSomethingWouldBeStopped() async {
        await rig { r in
            var asked: [String] = [], answer = false; r.model.ask = { title, why, yes, _, then in asked.append([title, why, yes ?? "-"].joined(separator: "|")); then(answer) }
            let quick = r.model.openQuick(size: NSSize(width: 600, height: 300)).id; #expect(await r.ready(quick)); r.type("sleep 60\r", in: quick); #expect(await r.wait { r.record(quick).activity == .running })
            r.model.askToClose(quick); #expect(asked == ["Throw the quick terminal away?|sleep 60 is still running and will be stopped.|Throw Away"] && r.model.workspace.quick?.id == quick)
            answer = true; r.model.askToClose(quick); #expect(r.model.workspace.quick == nil && r.model.record(quick) == nil)
        }
    }

    @Test func afterACrashABusyQuickTerminalIsStillThere() async {
        await rig { r in
            let quick = r.model.openQuick(size: NSSize(width: 600, height: 300)).id; #expect(await r.ready(quick)); r.type("sleep 60\r", in: quick)
            #expect(await r.wait { r.record(quick).activity == .running }); r.model.saveNow()
            let idle = r.model.workspace.quick!.id; #expect(idle == quick)
            let again = r.openAgain()
            #expect(again.workspace.quick == nil && again.workspace.terminals.contains { $0.id == quick } && r.keeper.running().contains { $0.id == quick })
            for c in again.controllers.values { c.leave() }
        }
    }

    @Test func afterACrashAnIdleQuickTerminalIsGone() async {
        await rig { r in
            let quick = r.model.openQuick(size: NSSize(width: 600, height: 300)).id; #expect(await r.ready(quick)); r.model.saveNow()
            let again = r.openAgain()
            #expect(again.workspace.terminals.map(\.id) == [r.here] && !r.keeper.running().contains { $0.id == quick }, "\(again.workspace.terminals)")
            for c in again.controllers.values { c.leave() }
        }
    }

    // MARK: A machine in trouble

    @Test func aTerminalIsNotForgottenWhileItsMachineIsInTrouble() async {
        await rig { r in
            r.helperOnTheMachine(); let far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))")
            r.type("sleep 60\r", in: far); #expect(await r.wait { r.record(far).activity == .running })
            let sessions = r.home.url.path + "/far/.linger/sessions"; chmod(sessions, 0); r.home.write("cut", "")
            #expect(await r.wait { r.model.notices[far]?.text.contains("can't do its work there right now") == true }, "\(r.model.notices)")
            #expect(r.model.record(far)?.isKept == true && r.model.away.contains(far))
            chmod(sessions, 0o700); r.model.act(on: r.model.notices[far]!, in: far)
            #expect(await r.wait { r.record(far).activity == .running && !r.model.away.contains(far) }, "\(r.screen(far))")
        }
    }

    @Test func aNewTerminalThereIsAnOrdinaryLoginAndSaysSo() async {
        await rig { r in
            r.helperOnTheMachine(); let sessions = r.home.url.path + "/far/.linger/sessions"; chmod(sessions, 0)
            let far = r.model.open(.machine("far")); #expect(await r.wait { r.screen(far).contains("far>") }, "\(r.screen(far))"); await r.pause(1)
            #expect(r.model.notices[far]?.text.hasPrefix("Linger’s helper on far can’t do its work right now (") == true && r.model.notices[far]?.action == Notice.Action.none, "\(r.model.notices)")
            #expect(r.record(far).isKept == false && r.controller(far).connection?.isUp == true)
            chmod(sessions, 0o700)
        }
    }

    // MARK: Keys go where the eyes are

    /// Two terminals: this one, and another in which Claude does these things.
    private func other(_ r: Rig, _ name: String, _ play: String) async -> String {
        let id = r.model.open(.mac, folder: r.home.url.path + "/work", select: false); #expect(await r.ready(id))
        await r.chat(name, in: id, play); return id
    }

    @Test func noKeyReachesATerminalUnderTheOverview() async {
        await rig { r in
            let first = r.here; await r.chat("a", in: first, #"[{"do":"ask","cmd":"rm -rf build"},{"do":"ready"}]"#); #expect(await r.asks(first))
            let second = r.model.open(.mac, select: false); r.main.focusTerminal(); #expect(r.focus == first)
            r.model.showOverview(); await r.pause(0.2); #expect(r.focus != first, "\(r.focus)")
            r.key("y", 16); r.key("\u{F703}", 124, [.function, .numericPad]); await r.pause(0.1); r.key("\r", 36); await r.pause(0.4)
            #expect(r.model.panel == nil && r.here == second && r.focus == second, "the arrow keys go from one to the next, Return opens it")
            #expect(!r.log("a").contains("key"), "\(r.log("a"))")
        }
    }

    @Test func returnStartsFromTheWelcomePage() async {
        await rig { r in
            r.model.panel = .welcome; await r.pause(0.2); #expect(r.focus != r.here, "\(r.focus)")
            await r.press("ls"); await r.press("\r"); await r.pause(0.2)
            #expect(r.model.panel == nil && r.focus == r.here && r.controller(r.here).view.promptInput()?.text == "")
        }
    }

    /// Debian's and the Mac's own bash paint the prompt again from the wrong row when it was wider than the terminal. Two terminals beside each other are enough for that.
    @Test func resizingLeavesNoPiecesOfALongPromptBehind() async {
        let r = Rig(); defer { r.end() }
        await r.ready(r.here); let id = r.here
        r.type("exec env HISTFILE=/dev/null PS1='\\[\\033]133;A\\007\\]root@a-machine:/home/someone/projects/shop-backend-go/internal/handlers/of/everything# \\[\\033]133;B\\007\\]' /bin/bash --norc --noprofile\r", in: id)
        #expect(await r.wait { r.screen(id).contains("everything# ") || r.screen(id).contains("everything#") })
        r.type("clear; echo first; echo last\r", in: id); await r.pause(0.5)
        let whole = "first\nlast\nroot@a-machine:/home/someone/projects/shop-backend-go/internal/handlers/of/everything#"
        for width in [700.0, 1180, 620, 1180] { r.window.setContentSize(NSSize(width: width, height: 740)); await r.pause(0.5) }
        #expect(r.screen(id).trimmingCharacters(in: .whitespaces) == whole)
        for width in [1100.0, 1000, 900, 800, 700, 600, 560, 620, 700, 800, 900, 1000, 1100, 1180] { r.window.setContentSize(NSSize(width: width, height: 740)); await r.pause(0.03) }
        await r.pause(0.6)
        #expect(r.screen(id).trimmingCharacters(in: .whitespaces) == whole)
    }
    @Test func findingTheNextOneLeavesTheKeyboardInTheFindBar() async {
        await rig { r in
            let id = r.here; await r.run("echo one; echo one", in: id); r.main.focusTerminal()
            r.controller(id).find(); await r.pause(0.2); #expect(r.focus != id, "\(r.focus)")
            r.controller(id).findNext(); await r.pause(0.1); #expect(r.focus != id, "\(r.focus)")
        }
    }

    // MARK: Questions

    @Test func aFieldStaysOpenWhileSomeoneWrites() async {
        await rig { r in
            let front = r.here, id = await other(r, "a", #"[{"do":"question","text":"Which one?","options":["dev","prod"],"helper":1.2},{"do":"work","s":9}]"#); #expect(await r.asks(id)); await r.pause(0.7)
            r.model.toggleQuestion(); r.model.choose(2); await r.pause(0.3); #expect(r.model.writing == 2 && r.focus != front)
            await r.press("use the "); #expect(await r.wait { r.log("a").contains("HELPER") }); await r.pause(0.4)
            await r.press("small one"); #expect(r.model.writing == 2 && r.model.panel == .question && r.focus != front, "\(r.focus)")
            await r.press("\r"); #expect(await r.wait { r.log("a").contains("ANSWERED Which one? -> own words: use the small one") }, "\(r.log("a"))")
            #expect(r.controller(front).view.promptInput()?.text == "" && r.model.panel == nil)
        }
    }

    @Test func wordsAreNotLostWhenTheQuestionGoesAway() async {
        await rig { r in
            let front = r.here, id = await other(r, "a", #"[{"do":"question","text":"Which one?","options":["dev","prod"]},{"do":"work","s":0.5},{"do":"ready"},{"do":"work","s":9}]"#); #expect(await r.asks(id)); await r.pause(0.7)
            r.model.toggleQuestion(); r.model.choose(2); await r.pause(0.3); await r.press("use the ")
            r.type("1", in: id); #expect(await r.wait { r.record(id).activity.question == nil }); await r.pause(0.3)
            #expect(r.model.panel == .question && r.model.writing == 2 && r.model.isQuestionGone, "someone is still writing")
            await r.press("small one\r"); await r.pause(0.3)
            #expect(r.controller(front).view.promptInput()?.text == "" && !r.log("a").contains("own words"), "\(r.screen(front))")
            #expect(await r.wait { r.log("a").contains("MESSAGE use the small one") }, "it became a message: \(r.log("a"))")
        }
    }

    /// The Dock and the menu bar bring the window back. The half-written sentence is still where the keyboard is.
    @Test func comingBackToTheWindowLeavesTheKeyboardWithWhoWrites() async {
        await rig { r in
            let front = r.here, id = await other(r, "a", #"[{"do":"question","text":"Which one?","options":["dev","prod"]},{"do":"work","s":9}]"#); #expect(await r.asks(id)); await r.pause(0.8)
            r.model.toggleQuestion(); r.model.choose(2); await r.pause(0.3); #expect(r.model.writing == 2 && r.focus != front)
            await r.press("only "); r.main.focusTerminal(); #expect(r.focus != front, "\(r.focus)")
            await r.press("1 of"); #expect(r.model.writing == 2 && r.model.panel == .question && Array(r.model.words.values) == ["only 1 of"], "\(r.model.words) \(r.log("a"))")
        }
    }

    @Test func escClosesWhateverWasOpenedWhileWriting() async {
        await rig { r in
            let id = await other(r, "a", #"[{"do":"question","text":"Which one?","options":["dev","prod"]},{"do":"work","s":9}]"#); #expect(await r.asks(id)); await r.pause(0.8)
            for open in [r.model.showPalette, { r.model.compose() }] {
                r.model.toggleQuestion(); r.model.choose(2); await r.pause(0.3); #expect(r.model.writing == 2); open(); await r.pause(0.2)
                r.key("\u{1b}", 53); #expect(r.model.panel == nil && r.model.writing == nil, "\(String(describing: r.model.panel))")
            }
        }
    }

    @Test func laterWorksWhileSomeoneWritesToo() async {
        await rig { r in
            let front = r.here, id = await other(r, "a", #"[{"do":"question","text":"Which one?","options":["dev","prod"]},{"do":"work","s":9}]"#); #expect(await r.asks(id)); await r.pause(0.8)
            r.model.toggleQuestion(); r.model.choose(2); await r.pause(0.3); await r.press("only one"); r.model.later(id)
            #expect(r.model.panel == nil && r.model.writing == nil && r.model.line == .calm && r.focus == front, "\(r.model.line) \(r.focus)")
            #expect(Array(r.model.words.values) == ["only one"] && r.record(id).activity.isWaiting, "nothing is lost, and it still waits")
        }
    }

    @Test func nothingAnswersAQuestionThatHasJustComeUp() async {
        await rig { r in
            let id = await other(r, "a", #"[{"do":"ask","cmd":"npm test"},{"do":"ask","cmd":"rm -rf build"},{"do":"work","s":9}]"#); #expect(await r.asks(id)); await r.pause(0.7)
            r.model.answer(number: 1); #expect(await r.asks(id, "rm -rf build"), "\(r.log("a"))"); r.model.toggleQuestion()
            // The second click of a double click, the same key again, or Return meant for the first one.
            r.model.answer(number: 1); r.model.choose(0); r.key("1", 18); r.key("\r", 36); r.model.press(r.record(id).activity.question!.quick[0], of: r.record(id).activity.question!, in: id)
            await r.pause(0.3); #expect(!r.log("a").contains("rm -rf build ->"), "\(r.log("a"))")
            await r.pause(0.5); r.key("\r", 36, isRepeat: true); await r.pause(0.2); #expect(!r.log("a").contains("rm -rf build ->"), "a key that is held down")
            r.key("\r", 36); #expect(await r.wait { r.log("a").contains("ANSWERED rm -rf build -> Yes") }, "\(r.log("a"))")
        }
    }

    @Test func theQuickTerminalIsNoticedToo() async {
        await rig { r in
            var shown = 0; r.model.showQuick = { shown += 1 }
            let quick = r.model.openQuick(size: NSSize(width: 600, height: 300)).id; #expect(await r.ready(quick)); await r.chat("q", in: quick, #"[{"do":"ask","cmd":"npm test"},{"do":"work","s":9}]"#); #expect(await r.asks(quick))
            guard case .needsYou(let t, _, _, _) = r.model.line, t.id == quick else { Issue.record("\(r.model.line)"); return }
            let before = r.here; r.model.select(quick); #expect(shown == 1 && r.here == before); r.model.jump(); #expect(shown == 2 && r.here == before)
            r.model.isQuickInFront = { true }; r.model.refreshLine(); #expect(r.model.line == .calm)
        }
    }

    /// Claude on a machine can only ask the terminal to copy. Its own words for that sound as if it had failed.
    @Test func saysSoWhenAProgramHasCopied() async {
        let r = Rig(); defer { r.end() }; let id = r.here; #expect(await r.ready(id)); EngineView.clipboard.clearContents()
        r.type("printf '\\033]52;c;%s\\007' $(printf 'one\\ntwo' | base64)\r", in: id)
        #expect(await r.wait { r.model.hasCopied == id } && EngineView.clipboard.string(forType: .string) == "one\ntwo")
        #expect(r.words(in: r.main.topLineView).contains { $0.contains("Copied") }, "\(r.words(in: r.main.topLineView))")
        #expect(await r.wait(4) { r.model.hasCopied == nil }, "it goes away by itself")
        r.type("printf '\\033]52;c;\\007'\r", in: id); await r.pause(0.5)
        #expect(r.model.hasCopied == nil && EngineView.clipboard.string(forType: .string) == "one\ntwo", "nothing doesn't replace something")
    }
    @Test func jumpingGoesOnFromTheQuickTerminalToo() async {
        await rig { r in
            let start = r.here, quick = r.model.openQuick(size: NSSize(width: 600, height: 300)).id; #expect(await r.ready(quick)); await r.chat("q", in: quick, #"[{"do":"ask","cmd":"npm test"},{"do":"work","s":9}]"#); #expect(await r.asks(quick))
            let chat = await other(r, "a", #"[{"do":"ask","cmd":"ls"},{"do":"work","s":9}]"#); #expect(await r.asks(chat)); r.model.select(start)
            var isOpen = false, seen: [String] = []; r.model.isQuickInFront = { isOpen }; r.model.showQuick = { isOpen = true }
            // As the menu does it: the window comes forward first, and that puts the quick terminal away.
            for _ in 0..<4 { let from = r.model.front; isOpen = false; r.model.jump(from: from); seen.append(r.model.front!) }
            #expect(seen == [quick, chat, start, quick], "\([quick: "quick", chat: "chat", start: "start"]) \(seen)")
        }
    }

    // MARK: Connections that break

    @Test func keysPressedWhileTheConnectionIsGoneNeverArrive() async {
        await rig { r in
            r.helperOnTheMachine(); let far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))"); r.main.focusTerminal(); #expect(r.focus == far)
            await r.press("ls"); #expect(await r.wait { r.controller(far).view.promptInput()?.text == "ls" }, "\(r.screen(far))"); r.key("\u{3}", 8, .control); await r.pause(0.2)
            r.home.write("slow", "0.6"); r.home.write("cut", ""); #expect(await r.wait { r.controller(far).connection?.isUp == false })
            var presses = 0; while r.controller(far).connection?.isUp == false, presses < 100 { await r.press("y\r"); await r.pause(0.03); presses += 1 }
            #expect(presses > 5); #expect(await r.ready(far)); await r.pause(0.5)
            #expect(r.controller(far).view.promptInput()?.text == "" && !r.screen(far).contains("y"), "\(r.screen(far))")
            await r.press("pwd"); #expect(await r.wait { r.controller(far).view.promptInput()?.text == "pwd" }, "and now they do: \(r.screen(far))")
        }
    }

    @Test func sshCanStillAskWhileConnecting() async {
        await rig(nil, ["bin/ssh": "#!/bin/sh\n[ -e \"$HOME/once\" ] || { touch \"$HOME/once\"; printf '\\033]6973;%s;nohelper;Darwin arm64;/x;/bin/bash\\007' \"$(printf %s \"$*\" | sed 's/.*LINGER_TOKEN=\\([0-9a-f]*\\).*/\\1/')\"; sleep 0.4; exit 255; }\nprintf \"me@far's password: \"; read -r it; printf %s \"$it\" > \"$HOME/typed\"; sleep 9\n"]) { r in
            r.model.settings.machines["far"] = MachineSettings(keepsWork: false)
            let far = r.model.open(.machine("far")); r.main.focusTerminal(); #expect(await r.wait { r.controller(far).connection?.isUp == true }, "\(r.screen(far))")
            #expect(await r.wait { r.screen(far).contains("password:") }, "\(r.screen(far))"); await r.press("abc\r")
            #expect(await r.wait { r.home.read("typed") == "abc" }, "\(r.screen(far))")
        }
    }

    /// For the first second, nothing in the window says that the connection is gone.
    @Test func aMessageWaitsUntilABrokenConnectionIsBack() async {
        await rig(nil, ["far/play-a.json": #"[{"do":"ready"},{"do":"work","s":9}]"#]) { r in
            r.helperOnTheMachine(); let far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))")
            r.type("claude a\r", in: far); #expect(await r.wait { r.record(far).activity == .chatReady }, "\(r.screen(far))"); await r.pause(0.3)
            r.home.write("slow", "0.5"); r.home.write("cut", ""); #expect(await r.wait { r.controller(far).connection?.isUp == false })
            r.model.lineUp("go on", in: far, isForClaude: true); #expect(r.record(far).linedUp.map(\.text) == ["go on"] && !r.model.away.contains(far))
            #expect(await r.wait { r.home.read("far/log-a.txt")?.contains("MESSAGE go on") == true && r.record(far).linedUp.isEmpty }, "\(r.home.read("far/log-a.txt") ?? "-") \(r.screen(far))")
        }
    }

    /// A connection can be dead for some seconds before anyone notices. What is sent then would be gone without a trace.
    @Test func aMessageIntoADeadConnectionComesBack() async {
        await rig(nil, ["far/play-a.json": #"[{"do":"ready"},{"do":"ready"},{"do":"work","s":9}]"#]) { r in
            r.helperOnTheMachine(); let far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))")
            r.type("claude a\r", in: far); #expect(await r.wait { r.record(far).activity == .chatReady }, "\(r.screen(far))"); await r.pause(0.3)
            @MainActor func lose() async { r.home.write("cut", ""); #expect(await r.wait { r.controller(far).connection?.isUp == false }); #expect(await r.wait { r.controller(far).connection?.isUp == true }); await r.pause(0.5) }
            r.model.lineUp("first", in: far, isForClaude: true); #expect(await r.wait { r.home.read("far/log-a.txt")?.contains("MESSAGE first") == true }); await r.pause(0.3); await lose()
            #expect(r.record(far).draft == nil && r.model.notices[far] == nil, "this one has arrived: \(r.model.notices)")
            await r.pause(1.6); #expect(await r.wait { r.controller(far).takesMessage }, "\(r.screen(far))"); r.home.write("silent", ""); await r.pause(0.3)
            r.model.lineUp("second", in: far, isForClaude: true); #expect(r.record(far).linedUp.isEmpty, "it went off"); await r.pause(0.6); await lose()
            #expect(r.record(far).draft == LinedUp("second", isForClaude: true) && r.model.notices[far]?.text.hasPrefix("“second” may not have arrived") == true, "\(r.model.notices) \(r.record(far))")
            r.model.act(on: r.model.notices[far] ?? Notice("-"), in: far); #expect(r.model.panel == .composer && r.model.composing == far)
            #expect(r.home.read("far/log-a.txt")?.contains("MESSAGE second") == false, "nothing is sent twice by itself")
        }
    }

    /// The offer to try now is still in view then. A click on it must not make the terminal deaf.
    @Test func tryNowDoesNotDisturbAPasswordQuestion() async {
        await rig { r in
            r.helperOnTheMachine(); let far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))"); r.main.focusTerminal()
            r.home.write("asks", ""); r.home.write("cut", ""); #expect(await r.wait { r.screen(far).contains("password:") }, "\(r.screen(far))")
            r.controller(far).connection?.tryAgain(); await r.pause(0.3); await r.press("ff\r")
            #expect(await r.wait(4) { r.home.read("password") == "ff\n" && r.controller(far).connection?.isUp == true }, "\(r.home.read("password") ?? "-") \(r.screen(far))")
        }
    }

    @Test func aTerminalClosedWhileItsMachineIsAwayIsEndedLater() async {
        await rig { r in
            r.helperOnTheMachine(); let there = Keeper(program: r.keeper.program, folder: r.home.url.path + "/far/.linger/sessions")
            let far = r.model.open(.machine("far")); #expect(await r.ready(far), "\(r.screen(far))")
            r.home.write("down", ""); r.home.write("cut", ""); #expect(await r.wait { r.controller(far).connection?.isUp == false })
            r.model.close(far); #expect(r.model.workspace.leftovers["far"] == [far], "noted at once, because the app may be closed next")
            #expect(there.running().map(\.id) == [far]); try? FileManager.default.removeItem(at: r.home.url.appendingPathComponent("down"))
            let next = r.model.open(.machine("far")); #expect(await r.ready(next), "\(r.screen(next))")
            #expect(await r.wait { there.running().map(\.id) == [next] }); #expect(await r.wait { r.model.workspace.leftovers["far"]?.isEmpty != false })
            #expect(!FileManager.default.fileExists(atPath: r.model.machines.logFile(far)), "nothing is left of it here either")
        }
    }

    // MARK: Nothing written is lost

    @Test func aMessageBeingWrittenIsStillThereLater() async {
        await rig { r in
            let id = r.here; r.model.compose(); await r.pause(0.3); await r.press("look at the logs"); await r.pause(0.1); r.key("\u{1b}", 53); await r.pause(0.2)
            #expect(r.model.panel == nil && r.record(id).draft == LinedUp("look at the logs", isForClaude: false), "\(r.record(id))")
            r.model.saveNow(); #expect(JSONFile(r.model.folders.support.appendingPathComponent("terminals.json"), empty: Workspace()).load()[id]?.draft?.text == "look at the logs", "also when the app ends")
            r.model.compose(); await r.pause(0.3); await r.press("\r"); await r.pause(0.2)
            #expect(r.record(id).draft == nil && r.model.panel == nil); #expect(await r.wait { r.screen(id).contains("look at the logs") })
        }
    }

    /// Claude can close while someone writes to it. The words are still meant for Claude then.
    @Test func wordsBegunForClaudeNeverBecomeACommand() async {
        await rig { r in
            let id = r.here; await r.run("cd work", in: id); await r.chat("a", in: id, #"[{"do":"ready"}]"#); #expect(await r.wait { r.record(id).activity == .chatReady })
            r.model.compose(); await r.pause(0.3); await r.press("touch made-by-the-shell"); #expect(r.record(id).draft?.isForClaude == true)
            r.type("/exit\r", in: id); #expect(await r.wait { !r.record(id).isChat }, "\(r.screen(id))"); #expect(await r.ready(id))
            await r.press("\r"); await r.pause(1)
            #expect(r.home.read("work/made-by-the-shell") == nil && r.record(id).linedUp == [LinedUp("touch made-by-the-shell", isForClaude: true)] && r.record(id).draft == nil, "\(r.screen(id))")
        }
    }

    @Test func whatWasLinedUpComesBackWithTheTerminal() async {
        await rig { r in
            let id = r.model.open(.mac, name: "shop"); #expect(await r.ready(id)); r.model.change(id) { $0.linedUp = [LinedUp("push it", isForClaude: true)]; $0.draft = LinedUp("and th", isForClaude: true) }
            r.model.close(id); r.model.reopenClosed(); #expect(r.model.selected?.ownName == "shop" && r.model.selected?.linedUp == [LinedUp("push it", isForClaude: true)] && r.model.selected?.draft?.text == "and th")
        }
    }

    // MARK: Small things

    @Test func theUpKeyGoesOnThroughWhatWasTypedBefore() async {
        await rig { r in
            let id = r.here; r.model.suggestions.hasKeyboard = { _ in true }
            // Nothing is drawn out of sight, so nobody tells that the screen has changed.
            @MainActor func input() -> String? { r.controller(id).screenChanged(); return r.controller(id).view.promptInput()?.text }
            @MainActor func up() { r.key("\u{F700}", 126, [.function, .numericPad]) }
            @MainActor func down() { r.key("\u{F701}", 125, [.function, .numericPad]) }
            @MainActor func list() -> [String] { r.model.suggestions.description["list"] as? [String] ?? [] }
            for c in ["echo a b c", "echo a b", "echo a", "echo zz"] { await r.run(c, in: id) }; r.main.focusTerminal()
            await r.press("echo a"); #expect(await r.wait { input() == "echo a" && !list().isEmpty }, "typed by hand, it has a list: \(r.model.suggestions.description)"); r.key("\u{3}", 8, .control); #expect(await r.wait { input() == "" })
            for wanted in ["echo zz", "echo a", "echo a b"] { up(); #expect(await r.wait { input() == wanted }, "\(input() ?? "-")"); for _ in 0..<5 { await r.pause(0.06); _ = input() }; #expect(list().isEmpty && r.model.suggestions.description["ghost"] as? String == "", "\(r.model.suggestions.description)") }
            down(); #expect(await r.wait { input() == "echo a" }, "\(input() ?? "-") \(r.model.suggestions.description)")
            await r.press(" "); #expect(await r.wait { input() == "echo a " && !list().isEmpty }, "a letter brings it back: \(r.model.suggestions.description)")
        }
    }

    @Test func showingBesideWhatIsBesideAlreadyJustGoesThere() async {
        await rig { r in
            let a = r.here, b = r.model.open(.mac, beside: true); #expect(r.model.panes == [a, b]); r.model.showBeside(a)
            #expect(r.model.panes == [a, b] && r.here == a)
        }
    }

    @Test func renamingShowsTheListFirst() async {
        await rig { r in
            r.model.settings.hidesSidebar = true; r.model.tab = .chats; r.model.startRenaming(r.here)
            #expect(!r.model.settings.hidesSidebar && r.model.tab == .terminals && r.model.renaming == r.here)
        }
    }

    @Test func menuKeysBelongToTheTerminalInFront() async {
        await rig { r in
            _ = await r.ready(r.here); let main = r.here, quick = r.model.openQuick(size: NSSize(width: 600, height: 300))
            #expect(r.model.frontController === r.controller(main)); r.model.isQuickInFront = { true }; #expect(r.model.frontController === quick)
        }
    }

    @Test func aMachineIsAskedForItsChatsOnlyWhenSomethingIsNew() async {
        await rig { r in
            r.helperOnTheMachine(); r.model.openMachine("far"); let far = r.here; #expect(await r.ready(far)); await r.pause(2)
            func asked() -> Int { (r.home.read("asked-chats") ?? "").split(separator: "\n").count }
            let before = asked(); r.home.write("slow-chats", "3")
            r.home.write("far/play-busy.json", #"[{"do":"work","s":2},{"do":"ask","cmd":"ls"},{"do":"work","s":2},{"do":"ask","cmd":"pwd"},{"do":"work","s":2},{"do":"ready"}]"#)
            r.type("claude busy\r", in: far)
            for _ in 0..<2 { #expect(await r.asks(far)); await r.pause(0.8); r.type("1", in: far); #expect(await r.wait { !r.record(far).activity.isWaiting }) }
            #expect(await r.wait { !r.record(far).activity.isBusy && !r.record(far).activity.isWaiting && r.record(far).isChat }); await r.pause(6)
            #expect((1...3).contains(asked() - before), "\(asked() - before) times"); #expect(r.home.read("too-many-at-once") == nil)
        }
    }

    @Test func aFolderThatDoesNotAnswerHoldsNothingUp() async {
        await rig { r in
            r.model.knowledge.readFolder = { _ in Thread.sleep(forTimeInterval: 1); return [Surroundings.Item(name: "slow.txt", isFolder: false)] }
            let path = r.home.url.path + "/work", began = Date()
            #expect(r.model.knowledge.items(path, from: path) == nil && Date().timeIntervalSince(began) < 0.3, "\(Date().timeIntervalSince(began))")
            #expect(await r.wait { r.model.knowledge.items(path, from: path)?.map(\.name) == ["slow.txt"] })
        }
    }

    @Test func halfWrittenTextHoldsAMessageBackAndTheAppSaysSo() async {
        await rig { r in
            let id = r.here; #expect(await r.ready(id)); #expect(!r.model.isHeldBack(id))
            r.type("git comm", in: id); #expect(await r.wait { r.model.isHeldBack(id) })
            r.model.lineUp("touch \(r.home.url.path)/was-here", in: id); await r.pause(0.4); #expect(r.record(id).linedUp.count == 1)
            r.type("\u{3}", in: id); #expect(await r.wait { !r.model.isHeldBack(id) && r.record(id).linedUp.isEmpty && r.home.read("was-here") != nil })
        }
    }

    @Test func aRowThatIsDraggedIsNotText() {
        let board = NSPasteboard(name: .init("linger-test-row")); board.clearContents(); let row = RowID(id: "abcd2345").item
        #expect(row.registeredTypeIdentifiers == ["local.linger.terminal"]); board.declareTypes([.init("local.linger.terminal")], owner: nil); board.setData(Data("abcd2345".utf8), forType: .init("local.linger.terminal"))
        #expect(Incoming(board) == nil); board.releaseGlobally()
    }

    @Test func longAnswersLeaveRoomForTheQuestion() async {
        await rig { r in
            let id = r.here, other = r.model.open(.mac)
            let long = ["Rewrite the importer from the ground up", "Keep the importer and fix only the dates", "Throw the importer away and use the old one", "Ask someone who knows the importer better"]
            let play = #"[{"do":"question","text":"What should happen with the importer before the release?","options":["\#(long.joined(separator: #"",""#))"]}]"#
            await r.chat("long", in: id, play); r.model.select(other); #expect(await r.asks(id)); #expect(await r.wait { if case .needsYou = r.model.line { true } else { false } })
            for (width, all) in [(1180.0, false), (2400, true)] {
                r.window.setContentSize(NSSize(width: width, height: 700)); await r.pause(0.4); let seen = r.words(in: r.main.topLineView)
                #expect(seen.contains { $0.contains("What should happen") }, "\(width) \(seen)"); #expect(seen.contains { $0.hasPrefix("Rewrite the importer") } == all && seen.contains("Open"), "\(width) \(seen)")
            }
        }
    }

    @Test func findingBeginsWithWhatWasSaidLast() async {
        await rig { r in
            let id = r.here; #expect(await r.ready(id)); await r.run("seq 1 6 | sed 's/^/ap''ple-/'", in: id); r.main.focusTerminal()
            let c = r.controller(id), up = "\u{F700}", down = "\u{F701}"; c.find(); let bar = c.view.findBar
            #expect(r.focus == "NSTextView" && bar?.status == ""); @MainActor func at(_ status: String, _ line: String) async -> Bool { await r.wait(3) { bar?.status == status && r.marked(id) == line } }
            await r.press("a"); #expect(await r.wait { r.marked(id) == "apple-6" }, "the newest one: \(r.marked(id) ?? "-")")
            await r.press("pple-"); #expect(await at("1 of 6", "apple-6"), "more letters stay there: \(r.marked(id) ?? "-") \(bar?.status ?? "-")")
            r.key("\r", 36); #expect(await at("2 of 6", "apple-5")); c.findNext(); #expect(await at("3 of 6", "apple-4")); c.findNext(back: true); #expect(await at("2 of 6", "apple-5"))
            r.key(up, 126, [.function, .numericPad]); #expect(await at("3 of 6", "apple-4")); r.key(down, 125, [.function, .numericPad]); #expect(await at("2 of 6", "apple-5"))
            await r.press("2"); #expect(await at("1 of 1", "apple-2")); await r.press("z"); #expect(await r.wait(3) { bar?.status == "Nothing found" })
            r.key("\u{1b}", 53); #expect(r.focus == id && bar?.isHidden == true)
            c.find(); #expect(bar?.searchText == "apple-2z" && bar?.status == "" && bar?.isHidden == false, "the old words are there to be used again, but nothing is searched yet: \(bar?.searchText ?? "-") | \(bar?.status ?? "-") | \(r.marked(id) ?? "-")")
        }
    }

    @Test func findingBeginsWhereSomeoneHasScrolledTo() async {
        await rig { r in
            let id = r.here; #expect(await r.ready(id)); await r.run("seq 1 300 | sed 's/^/ap''ple-/'", in: id); r.main.focusTerminal()
            let c = r.controller(id); c.view.scrollUp(lines: 150); let visible = r.lastVisible(id)
            c.find(); await r.press("apple"); #expect(await r.wait(3) { r.marked(id) == visible }, "\(r.marked(id) ?? "-") \(visible)")
        }
    }
}
}
