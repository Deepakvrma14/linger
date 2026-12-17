import Foundation
import LingerCore
import Testing

@Suite(.serialized) struct KeeperTests {
    private func open(_ id: String, _ keeper: Keeper, _ home: TestHome) -> TestTerminal {
        let hooks = TestHome.resources.appendingPathComponent("shell")
        let environment = home.environment.merging(Shell.zsh.environment(hooks: hooks, token: TestTerminal.token, zdotdir: nil)) { $1 }.merging(keeper.environment) { $1 }
        return TestTerminal(keeper.program, keeper.attach(id, ["/bin/zsh", "-l"]), environment: environment, folder: home.url.path)
    }

    /// The first prompt can be printed before the viewer is connected. Then its text arrives, but not its marks.
    private func ready(_ t: TestTerminal) -> Bool {
        guard t.wait(for: { t.screen.contains("> ") }) else { return false }
        if t.wait(0.3, for: { t.typed != nil }) { return true }
        t.nudge()
        return t.wait { t.typed != nil }
    }

    @Test(arguments: 1...6) func typingIsUnderstoodRightAway(_ round: Int) {
        let home = TestHome([".zshrc": "PS1='> '"]), keeper = Keeper.forTests(home); defer { keeper.running().forEach { keeper.end($0.id) }; home.remove() }
        var t = open("abcd2345", keeper, home); #expect(ready(t), "a new one")
        t.type("git st"); #expect(t.wait { t.typed?.text == "git st" })
        t.kill(); #expect(t.wait { t.exit != nil })
        t = open("abcd2345", keeper, home); #expect(ready(t), "one that was already running")
        t.type("a"); #expect(t.wait { t.typed?.text == "git sta" }, "with what was typed before: \(String(describing: t.typed)) \(t.screen.prefix(200))")
    }

    @Test func workGoesOnWhileNobodyLooks() {
        let home = TestHome([".zshrc": "PS1='> '"]), keeper = Keeper.forTests(home); defer { keeper.running().forEach { keeper.end($0.id) }; home.remove() }
        var t = open("abcd2345", keeper, home); #expect(ready(t), "\(t.screen)")
        t.type("for i in 1 2 3 4 5 6; do echo step-$i; sleep 0.2; done; echo fin\\ished\r")
        #expect(t.wait { t.screen.contains("\nstep-1") })
        t.kill()
        #expect(t.wait { t.exit != nil })
        #expect(keeper.running().map(\.id) == ["abcd2345"], "the terminal was closed, the shell wasn't")
        usleep(1_500_000)
        t = open("abcd2345", keeper, home)
        #expect(t.wait { t.screen.contains("\nfinished") }, "everything that was printed meanwhile is there: \(t.screen)")
        t.type("git sta"); #expect(t.wait { t.screen.contains("> git sta") })
        t.type("\u{3}"); #expect(t.waitForPrompt()); t.type("ls"); #expect(t.wait { t.typed?.text == "ls" }, "typing is understood again from the next prompt on")
    }

    @Test func knowsWhatRunsAndEndsIt() {
        let home = TestHome(["work dir/x": "", ".zshrc": "PS1='> '"]), keeper = Keeper.forTests(home); defer { home.remove() }
        #expect(keeper.running().isEmpty)
        let t = open("abcd2345", keeper, home); #expect(ready(t))
        t.type("cd 'work dir'\r"); #expect(t.wait { t.events.contains(.at(folder: home.url.path + "/work dir", branch: nil)) })
        let running = keeper.running()
        #expect(running.count == 1 && running[0].folder == home.url.path + "/work dir" && running[0].viewers == 1 && running[0].pid > 1, "\(running)")
        keeper.end("abcd2345")
        #expect(t.wait { t.exit != nil }); #expect(keeper.running().isEmpty)
        #expect(t.wait { kill(running[0].pid, 0) != 0 }, "the shell is really gone")
        #expect(home.read("s/logs/abcd2345.log") == nil, "and what was noted about it")
    }

    /// Closed in the very moment it opens. It would go on unseen, and come back with the next start of the app.
    @Test func endsOneThatIsOnlyOnItsWay() {
        let home = TestHome([".zshrc": "PS1='> '"]), keeper = Keeper.forTests(home); defer { keeper.running().forEach { keeper.end($0.id) }; home.remove() }
        let isEnded = DispatchSemaphore(value: 0); DispatchQueue.global().async { keeper.end("abcd2345", within: 3); isEnded.signal() }
        usleep(150_000); let t = open("abcd2345", keeper, home); isEnded.wait(); #expect(t.wait(3) { t.exit != nil } && keeper.running().isEmpty)
    }

    @Test func throwsAwayNotesAboutTerminalsThatAreGone() {
        let home = TestHome(["s/logs/aaaa2345.log": "x", "s/logs/bbbb2345.log": "x", "s/logs/zmx.log": "x", "s/aaaa2345": ""]), keeper = Keeper.forTests(home); defer { home.remove() }
        keeper.tidyUp(keeping: ["aaaa2345"])
        #expect(home.read("s/logs/aaaa2345.log") == "x" && home.read("s/logs/bbbb2345.log") == nil && home.read("s/logs/zmx.log") == "x" && home.read("s/aaaa2345") != nil)
        home.write("s/logs/zmx.log", String(repeating: "x", count: 2_000_000)); keeper.tidyUp(keeping: ["aaaa2345"])
        #expect(home.read("s/logs/zmx.log") == nil, "the one for all of them starts anew when it is big")
    }

    /// Shells live much longer than the app. A file or connection they inherit would stay open with them.
    @Test func programsInheritNothingFromTheApp() {
        let home = TestHome(); defer { home.remove() }
        let mine = Darwin.open("/dev/null", O_RDONLY); _ = dup2(mine, 77); defer { close(mine); close(77) }
        let t = TestTerminal("/bin/ls", ["/dev/fd"], environment: home.environment, folder: home.url.path)
        #expect(t.wait { t.exit != nil }); #expect(t.screen.contains("2") && !t.screen.contains("77"), "\(t.screen)")
    }

    @Test func typingExitEndsTheTerminalNormally() {
        let home = TestHome([".zshrc": "PS1='> '"]), keeper = Keeper.forTests(home); defer { home.remove() }
        let t = open("abcd2345", keeper, home); #expect(ready(t))
        t.type("exit\r"); #expect(t.wait { t.exit != nil }); #expect(t.exit == .some(0)); #expect(keeper.running().isEmpty)
    }

    @Test func installsItsToolsOnceAndKeepsOldVersions() throws {
        let home = TestHome(["res/zmx": "#!/bin/sh\necho one", "res/shell/hooks.zsh": "a", "res/shell/zsh/.zshenv": "b"]); defer { home.remove() }
        let folders = Folders(home: home.url), resources = home.url.appendingPathComponent("res")
        let keeper = try Keeper.install(from: resources, into: folders, version: "1.0.2")
        #expect(FileManager.default.isExecutableFile(atPath: keeper.program) && keeper.program.hasSuffix("/bin/zmx-1.0.2"))
        #expect(home.read("dot/shell/zsh/.zshenv") == "b")
        home.write("res/shell/hooks.zsh", "new"); _ = try Keeper.install(from: resources, into: folders, version: "1.0.3")
        #expect(home.read("dot/shell/hooks.zsh") == "new" && home.read("dot/bin/zmx-1.0.2") != nil, "terminals opened with the old one still need it")
        let mode = try FileManager.default.attributesOfItem(atPath: folders.dot.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }
}
