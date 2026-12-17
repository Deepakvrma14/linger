import Foundation
import LingerCore
import Testing

/// The scripts that run on a machine, run here with a throw-away home folder in place of the machine's.
@Suite(.serialized) struct MachineScriptTests {
    private let id = "mach2345"
    private func environment(_ home: TestHome, _ shell: String) -> [String: String] { home.environment.merging(["SHELL": shell]) { $1 } }
    private func script(_ folder: String? = nil, isKept: Bool = false) -> String { MachineScript.open(id: id, token: TestTerminal.token, folder: folder, machine: "my box", isKept: isKept) }
    private var payload: HelperPayload { try! HelperPayload(resources: TestHome.resources, program: try! Data(contentsOf: URL(fileURLWithPath: Keeper.forTests(TestHome()).program))) }

    private func install(_ home: TestHome, _ shell: String = "/bin/sh") -> Command.Result {
        Command.run(shell, ["-c", payload.script], environment: environment(home, shell), input: payload.input)
    }
    private func keeper(_ home: TestHome) -> Keeper { Keeper(program: home.url.path + "/.linger/bin/zmx-\(Keeper.version)", folder: home.url.path + "/.linger/sessions") }

    @Test(arguments: ["/bin/bash", "/bin/zsh"]) func staysThereWhenTheConnectionIsGone(_ shell: String) {
        let home = TestHome([".bashrc": "PS1='> '", ".zshrc": "PS1='> '", ".bash_profile": ". ~/.bashrc", "work/x": ""]); defer { home.remove() }
        let result = install(home); #expect(result.worked, "\(result)")
        var t = TestTerminal(shell, ["-c", script()], environment: environment(home, shell), folder: "/")
        #expect(t.wait { t.events.contains(.connected(Arrival(isNew: true, helper: payload.version, home: home.url.path, shell: shell, folder: home.url.path))) }, "\(t.events) \(t.screen)")
        #expect(t.wait { t.screen.contains("> ") }, "\(t.screen)")
        t.type("cd ~/work; echo mar\\ker\r"); #expect(t.wait { t.screen.contains("\nmarker") }, "\(t.screen)")
        t.kill(); #expect(t.wait { t.exit != nil })
        t = TestTerminal(shell, ["-c", script()], environment: environment(home, shell), folder: "/")
        #expect(t.wait { t.events.contains(.connected(Arrival(isNew: false, helper: payload.version, home: home.url.path, shell: shell, folder: home.url.path))) }, "\(t.events)")
        #expect(t.wait { t.screen.contains("marker") }, "\(t.screen)")
        usleep(200_000); t.nudge(); #expect(t.wait { t.typed != nil }, "the hooks work there too: \(t.screen)")
        #expect(t.wait { t.events.contains(.at(folder: home.url.path + "/work", branch: nil)) || { t.type("\r"); return false }() })
        keeper(home).end(id); #expect(t.wait { t.exit != nil })
    }

    /// After a silent loss, the machine doesn't know yet that nobody is watching any more. As long as the old view is in charge,
    /// the helper leaves out Control-C, Escape and the arrow keys of the new one, and keeps the old size.
    @Test func theNewViewIsInChargeAtOnceAlthoughTheOldOneStillHangs() {
        let home = TestHome([".bashrc": "PS1='> '", ".bash_profile": ". ~/.bashrc"]); defer { keeper(home).end(id); home.remove() }
        #expect(install(home).worked)
        let old = TestTerminal("/bin/sh", ["-c", script()], environment: environment(home, "/bin/bash"), folder: "/"); #expect(old.wait { old.screen.contains("> ") }, "\(old.screen)")
        old.type("sleep 60\r"); #expect(old.wait { old.events.contains { if case .started = $0 { true } else { false } } }, "\(old.events)")
        let new = TestTerminal("/bin/sh", ["-c", script(isKept: true)], environment: environment(home, "/bin/bash"), folder: "/", cols: 70)
        #expect(new.wait { new.screen.contains("sleep 60") }, "\(new.screen)"); usleep(200_000)
        new.type("\u{3}"); #expect(new.wait(3) { new.typed != nil }, "Control-C arrives: \(new.screen)")
        new.type("stty size\r"); #expect(new.wait(3) { new.screen.contains("\n24 70") }, "\(new.screen)")
        #expect(old.wait(3) { old.exit != nil } && new.exit == nil, "only the old one has gone")
    }

    /// Who comes back must never be sent away together with the old view, also not while the helper there has its hands full.
    @Test func comingBackAgainAndAgainDuringALotOfOutputAlwaysWorks() {
        let home = TestHome([".bashrc": "PS1='> '", ".bash_profile": ". ~/.bashrc"]); defer { keeper(home).end(id); home.remove() }
        #expect(install(home).worked)
        var views = [TestTerminal("/bin/sh", ["-c", script()], environment: environment(home, "/bin/bash"), folder: "/")]; #expect(views[0].wait { views[0].screen.contains("> ") })
        views[0].type("while :; do seq 1 3000; done\r"); #expect(views[0].wait { views[0].screen.contains("2999") })
        for round in 1...12 {
            let new = TestTerminal("/bin/sh", ["-c", script(isKept: true)], environment: environment(home, "/bin/bash"), folder: "/"), old = views.last!
            #expect(new.wait { new.screen.contains("2999") } && old.wait { old.exit != nil }, "round \(round): \(new.screen)")
            usleep(50_000); #expect(new.exit == nil, "round \(round)"); views.append(new)
        }
        views.last!.type("\u{3}"); #expect(views.last!.wait { views.last!.typed != nil }, "\(views.last!.screen)")
    }

    /// A very busy machine answers late. Then going back takes longer, and nobody is told that the machine has been restarted.
    @Test func waitsForAHelperThatAnswersLate() throws {
        let home = TestHome([".bashrc": "PS1='> '", ".bash_profile": ". ~/.bashrc"]); defer { keeper(home).end(id); home.remove() }
        #expect(install(home).worked)
        let old = TestTerminal("/bin/sh", ["-c", script()], environment: environment(home, "/bin/bash"), folder: "/"); #expect(old.wait { old.screen.contains("> ") })
        old.type("echo mar\\ker; sleep 60\r"); #expect(old.wait { old.screen.contains("\nmarker") })
        let all = Command.run("/bin/ps", ["-axo", "pid=,ppid=,command="]).output.split(separator: "\n").filter { $0.contains(home.url.path) && $0.contains("attach \(id)") }.map { $0.split(separator: " ") }
        let helper = try #require(all.first { a in all.contains { $0[0] == a[1] } }.flatMap { pid_t($0[0]) }, "\(all)")
        kill(helper, SIGSTOP); defer { kill(helper, SIGCONT) }
        let new = TestTerminal("/bin/sh", ["-c", script(isKept: true)], environment: environment(home, "/bin/bash"), folder: "/")
        usleep(2_500_000); #expect(new.exit == nil); kill(helper, SIGCONT)
        #expect(new.wait { new.screen.contains("marker") }, "\(new.screen)")
        guard case .connected(let link)? = new.events.first else { Issue.record("\(new.events)"); return }
        #expect(!link.isNew); usleep(200_000)
        new.type("\u{3}"); #expect(new.wait(3) { new.typed != nil } && new.exit == nil, "\(new.screen)")
    }

    /// One failed look doesn't mean that the terminal is gone.
    @Test func aHelperThatStumblesOnceIsAskedAgain() {
        let home = TestHome([".linger/bin/zmx-\(Keeper.version)": """
        #!/bin/sh
        echo "$1" >> "$HOME/asked"; N=$(grep -c list "$HOME/asked")
        case "$1" in
        list) case $N in 1|2) V=1;; 3) exit 1;; *) V=0;; esac; printf '  name=\(id)\\tpid=77\\tclients=%s\\tcreated=1\\n' "$V";;
        attach) echo ATTACHED; sleep 5;;
        esac
        """]); defer { home.remove() }
        chmod(home.url.path + "/.linger/bin/zmx-\(Keeper.version)", 0o755)
        let t = TestTerminal("/bin/sh", ["-c", script(isKept: true)], environment: environment(home, "/bin/sh"), folder: "/")
        #expect(t.wait { t.screen.contains("ATTACHED") }, "\(t.screen)")
        guard case .connected(let link)? = t.events.first else { Issue.record("\(t.events)"); return }
        #expect(!link.isNew); #expect(home.read("asked") == "list\ndetach\nlist\nlist\nlist\nattach\n", "\(home.read("asked") ?? "-")")
    }

    @Test func startsInAFolder() {
        let home = TestHome([".bashrc": "PS1='> '", ".bash_profile": ". ~/.bashrc", "it's here/x": ""]); defer { home.remove() }
        #expect(install(home).worked)
        let t = TestTerminal("/bin/zsh", ["-c", script(home.url.path + "/it's here")], environment: environment(home, "/bin/bash"), folder: "/")
        #expect(t.wait { t.screen.contains("> ") }); t.type("pwd\r"); #expect(t.wait { t.screen.contains("/it's here") }, "\(t.screen)")
        guard case .connected(let link)? = t.events.first else { Issue.record("\(t.events)"); return }
        #expect(link.folder == home.url.path + "/it's here")
        keeper(home).end(id)
    }

    @Test func withoutTheHelperItIsAnOrdinaryLogin() {
        let home = TestHome([".bashrc": "PS1='plain> '", ".bash_profile": ". ~/.bashrc; echo LOGIN"]); defer { home.remove() }
        let t = TestTerminal("/bin/bash", ["-c", script()], environment: environment(home, "/bin/bash"), folder: "/")
        #expect(t.wait { t.screen.contains("LOGIN\nplain>") }, "\(t.screen)")
        guard case .noHelper(let system, let there)? = t.events.first else { Issue.record("\(t.events)"); return }
        #expect(system.hasPrefix("Darwin ") && there == home.url.path)
        #expect(!FileManager.default.fileExists(atPath: home.url.path + "/.linger"), "nothing is put there without a yes")
    }

    /// The folder can't be read, the program doesn't fit the processor, the disk is full: the work of a terminal goes on all the same.
    @Test func aHelperInTroubleSaysSoAndForgetsNothing() {
        let home = TestHome([".bashrc": "PS1='> '", ".bash_profile": ". ~/.bashrc"]), sessions = home.url.path + "/.linger/sessions"; defer { chmod(sessions, 0o700); keeper(home).end(id); home.remove() }
        #expect(install(home).worked)
        let first = TestTerminal("/bin/bash", ["-c", script()], environment: environment(home, "/bin/bash"), folder: "/"); #expect(first.wait { first.screen.contains("> ") }); first.kill()
        chmod(sessions, 0o000)
        let t = TestTerminal("/bin/bash", ["-c", script(isKept: true)], environment: environment(home, "/bin/bash"), folder: "/")
        #expect(t.wait { t.exit != nil } && t.exit == 1, "\(t.screen)")
        guard case .helperFails(let why)? = t.events.first, t.events.count == 1 else { Issue.record("\(t.events)"); return }
        #expect(why.contains("AccessDenied"), "\(why)")
        // A terminal that is new there loses nothing. It becomes an ordinary login, and says why.
        let new = TestTerminal("/bin/bash", ["-c", script()], environment: environment(home, "/bin/bash"), folder: "/")
        #expect(new.wait { new.screen.contains("> ") } && new.events.count == 2, "\(new.events)")
        if case .helperFails? = new.events.first, case .noHelper? = new.events.last {} else { Issue.record("\(new.events)") }
        chmod(sessions, 0o700); #expect(keeper(home).running().map(\.id) == [id])
    }

    @Test func installsPrivatelyAndCanBeRemoved() throws {
        let home = TestHome([".linger/shell/hooks.bash": "old"]); defer { home.remove() }
        #expect(install(home, "/bin/bash").worked)
        #expect(home.read(".linger/shell/hooks.bash") == (try String(contentsOf: TestHome.resources.appendingPathComponent("shell/hooks.bash"), encoding: .utf8)))
        #expect(home.read(".linger/version")?.trimmingCharacters(in: .whitespacesAndNewlines) == payload.version)
        #expect(try FileManager.default.attributesOfItem(atPath: home.url.path + "/.linger")[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.url.path + "/.linger").sorted() == ["bin", "files", "sessions", "shell", "version"], "nothing half-finished is left")
        #expect(Command.run("/bin/sh", ["-c", MachineScript.remove], environment: environment(home, "/bin/sh")).worked)
        #expect(!FileManager.default.fileExists(atPath: home.url.path + "/.linger"))
        // What you have dropped there is yours.
        #expect(install(home, "/bin/bash").worked); home.write(".linger/files/plan.pdf", "mine")
        #expect(Command.run("/bin/sh", ["-c", MachineScript.remove], environment: environment(home, "/bin/sh")).worked)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: home.url.path + "/.linger").sorted() == ["files", "files/plan.pdf"])
    }

    @Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash"]) func takesInFiles(_ shell: String) throws {
        let home = TestHome(); defer { home.remove() }
        func send(_ name: String, _ text: String) -> String? {
            let r = Command.run(shell, ["-c", MachineScript.receive(name)], environment: environment(home, shell), input: Data(text.utf8)); #expect(r.worked, "\(r)")
            return r.output.split(separator: "\n").last.map { String($0) }
        }
        let files = home.url.path + "/.linger/files/"
        #expect(send("a.png", "one") == files + "a.png" && home.read(".linger/files/a.png") == "one")
        #expect(send("a.png", "one") == files + "a.png", "the same file again needs no second copy")
        #expect(send("a.png", "two") == files + "a-2.png" && send("a.png", "three") == files + "a-3.png" && home.read(".linger/files/a.png") == "one", "nothing is ever overwritten")
        #expect(send("notes", "x") == files + "notes" && send("notes", "y") == files + "notes-2")
        #expect(try FileManager.default.attributesOfItem(atPath: files + "a.png")[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files).sorted() == ["a-2.png", "a-3.png", "a.png", "notes", "notes-2"], "nothing half-finished is left")
    }

    /// Half a program must not even be started. On a Mac, that makes the system's own check of programs crash, and for minutes nothing else can start either.
    /// So this is a script that tells when it runs, not a real program.
    @Test(arguments: [false, true]) func aCutUploadIsNeverStarted(_ isPacked: Bool) throws {
        let home = TestHome(["program": "#!/bin/sh\necho ran >> $HOME/ran\n" + (1...4000).map { "# \($0 * 7919)\n" }.joined()]); defer { home.remove() }
        let whole = isPacked ? Command.run("/bin/sh", ["-c", "gzip -c program | base64"], folder: home.url.path).output : Data(home.read("program")!.utf8).base64EncodedString()
        let p = try HelperPayload(resources: TestHome.resources, program: try #require(Data(base64Encoded: whole, options: .ignoreUnknownCharacters)))
        func send(_ input: Data) -> Bool { Command.run("/bin/sh", ["-c", p.script], environment: environment(home, "/bin/sh"), input: input).worked }
        #expect(!send(p.input.prefix(p.input.count / 2)) && home.read("ran") == nil)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: home.url.path + "/.linger").sorted() == ["bin", "files", "sessions", "shell", "shell/zsh"], "nothing has changed")
        #expect(send(p.input) && home.read("ran") == "ran\n", "all of it works")
    }

    @Test func endsTerminalsFromAfar() {
        let home = TestHome([".bash_profile": "PS1='> '"]); defer { home.remove() }
        #expect(install(home).worked)
        let t = TestTerminal("/bin/sh", ["-c", script()], environment: environment(home, "/bin/bash"), folder: "/"); #expect(t.wait { t.screen.contains("> ") })
        #expect(Command.run("/bin/sh", ["-c", MachineScript.running], environment: environment(home, "/bin/sh")).output.contains(id))
        #expect(Command.run("/bin/sh", ["-c", MachineScript.end([id, "other234"])], environment: environment(home, "/bin/sh")).worked)
        #expect(t.wait { t.exit != nil } && keeper(home).running().isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: home.url.path + "/.linger/sessions/logs"))?.filter { $0 != "zmx.log" } == [], "and what was noted about them")
    }
}
