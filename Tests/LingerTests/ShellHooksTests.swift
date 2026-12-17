import Foundation
import LingerCore
import Testing

/// The same in both shells: how many things go on behind the prompt, running or stopped.
private func backgroundWork(_ t: TestTerminal, _ home: TestHome) {
    func jobs() -> Int? { for case .at(_, _, let n) in t.events.reversed() { return n }; return nil }
    #expect(t.waitForPrompt()); #expect(jobs() == 0)
    t.type("sleep 30 &\r"); #expect(t.waitForPrompt(2)); #expect(jobs() == 1, "\(t.events)")
    t.type("sleep 40\r"); usleep(300_000); t.type("\u{1a}"); #expect(t.waitForPrompt(3)); #expect(jobs() == 2, "\(t.events) \(t.screen)")
    t.type("kill %1; kill %2; fg 2>/dev/null; wait; true\r"); #expect(t.waitForPrompt(4)); t.type("\r"); #expect(t.waitForPrompt(5)); #expect(jobs() == 0, "\(t.events) \(t.screen)")
}
private func longLine(_ t: TestTerminal) {
    #expect(t.waitForPrompt()); let long = "true " + String(repeating: "abcdefgh ", count: 250) + "end"
    t.type(long + "\r"); #expect(t.waitForPrompt(2), "\(t.screen)")
    let told = t.events.compactMap { if case .started(let c) = $0 { c } else { nil } }
    #expect(told == [String(long.prefix(2000)) + "…"], "\(told.map(\.count))")
}

/// The hooks in Resources/shell, run by the real shells.
@Suite(.serialized) struct ZshHooksTests {
    private func start(_ home: TestHome, folder: String? = nil) -> TestTerminal {
        let hooks = TestHome.resources.appendingPathComponent("shell")
        return TestTerminal("/bin/zsh", ["-l"], environment: home.environment.merging(Shell.zsh.environment(hooks: hooks, token: TestTerminal.token, zdotdir: nil)) { $1 }, folder: folder ?? home.url.path)
    }

    @Test func readsYourOwnFilesAndPutsEverythingBack() {
        let home = TestHome([".zshenv": "echo ENV", ".zprofile": "echo PROFILE; PATH=$HOME/bin:$PATH", ".zshrc": "echo RC; PS1='mine> '"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt(), "\(t.screen)")
        #expect(t.screen.contains("ENV\nPROFILE\nRC\nmine>"))
        t.type("echo \"[$ZDOTDIR][$HISTFILE]\"\r")
        #expect(t.wait { t.screen.contains("[][\(home.url.path)/.zsh_history]") }, "\(t.screen)")
    }

    @Test func tellsFolderAndBranch() {
        let home = TestHome(["my code/é;%/.git/HEAD": "ref: refs/heads/fix/login\n", "my code/é;%/sub/a": ""]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        #expect(t.events.first == .at(folder: home.url.path, branch: nil))
        t.type("cd 'my code/é;%/sub'\r")
        #expect(t.wait { t.events.last == .at(folder: home.url.path + "/my code/é;%/sub", branch: "fix/login") }, "\(t.events)")
    }

    @Test func tellsWhatRunsAndHowItEnded() {
        let home = TestHome(); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        t.type("echo 'a;b' “c” && false\r"); #expect(t.waitForPrompt(2))
        #expect(t.events.contains(.started("echo 'a;b' “c” && false")), "\(t.events)")
        #expect(t.events.contains(.ended(1)))
        t.type("\r"); #expect(t.waitForPrompt(3))
        #expect(t.events.filter { if case .ended = $0 { true } else { false } }.count == 1, "an empty line is not a command")
    }

    @Test func knowsWhatIsBeingTypedEvenWhenTheThemeRebuildsThePrompt() {
        let home = TestHome([".zshrc": "precmd() { PS1='%F{green}again%f> ' }"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        t.type("git sta"); #expect(t.wait { t.typed?.text == "git sta" }, "\(String(describing: t.typed))")
        t.type("\u{7f}\u{7f}"); #expect(t.wait { t.typed?.text == "git s" })
        t.type("\u{3}"); #expect(t.waitForPrompt(2)); t.type("ls"); #expect(t.wait { t.typed?.text == "ls" })
    }

    @Test func plainSshBecomesALastingTerminal() {
        let home = TestHome(["bin/ssh": "#!/bin/sh\necho \"REAL $*\"\n"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        t.type("ssh warehouse-dev\r"); #expect(t.waitForPrompt(2))
        #expect(t.events.contains(.ssh(["warehouse-dev"])), "\(t.screen)")
        t.type("ssh -p 2222 -i 'my key' me@10.0.0.1\r"); #expect(t.waitForPrompt(3))
        #expect(t.events.contains(.ssh(["-p", "2222", "-i", "my key", "me@10.0.0.1"])))
        #expect(!t.screen.contains("REAL"))
    }

    @Test func everyOtherSshGoesThrough() {
        let home = TestHome(["bin/ssh": "#!/bin/sh\necho \"REAL $*\"\n"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        for (i, line) in ["ssh -N -L 5173:localhost:5173 dev", "ssh dev uptime", "ssh -V", "ssh", "ssh dev | cat", "ssh -f dev", "(ssh -T dev)"].enumerated() {
            t.type(line + "\r"); #expect(t.waitForPrompt(i + 2))
        }
        #expect(t.screen.components(separatedBy: "\nREAL").count == 8, "\(t.screen)")
        #expect(!t.events.contains { if case .ssh = $0 { true } else { false } })
    }

    @Test func whatStandsOnTheRightOfThePromptIsNotTyped() {
        let home = TestHome([".zshrc": "PS1='> '; RPS1='%F{red}main ok%f'"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt() && t.wait { t.screen.contains("main ok") }, "\(t.screen)")
        #expect(t.typed?.text == "", "\(String(describing: t.typed))")
        t.type("git sta"); #expect(t.wait { t.typed?.text == "git sta" }, "\(String(describing: t.typed))")
        t.type("\u{3}"); #expect(t.waitForPrompt(2)); t.type("RPROMPT='new'\r"); #expect(t.waitForPrompt(3))
        t.type("ls"); #expect(t.wait { t.screen.contains("new") && t.typed?.text == "ls" }, "\(String(describing: t.typed))")
    }

    @Test func aNewShellInPlaceOfThisOneTalksToo() {
        let home = TestHome([".zshrc": "PS1='> '; omz() { exec zsh }"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        for (i, line) in ["exec zsh", "exec $SHELL -l", "exec /bin/zsh -i", "omz reload", "true && exec zsh"].enumerated() {
            t.type(line + "\r"); #expect(t.waitForPrompt(i + 2), "\(line): \(t.screen)")
            t.type("git s"); #expect(t.wait { t.typed?.text == "git s" }, "\(line)"); t.type("\u{15}")
        }
        t.type("echo \"[$ZDOTDIR]\"\r"); #expect(t.waitForPrompt(7) && t.screen.contains("\n[]"), "\(t.screen)")
        t.type("(exec zsh-that-is-not-there); echo \"<$ZDOTDIR>\"\r"); #expect(t.waitForPrompt(8)); t.type("echo \"{$ZDOTDIR}\"\r")
        #expect(t.waitForPrompt(9) && t.screen.contains("\n{}"), "put back when it didn't work: \(t.screen)")
    }

    @Test func tellsWhatGoesOnInTheBackground() {
        let home = TestHome([".zshrc": "PS1='> '"]); defer { home.remove() }
        backgroundWork(start(home), home)
    }

    @Test func aVeryLongLineIsCutAndSaysSo() {
        let home = TestHome([".zshrc": "PS1='> '"]); defer { home.remove() }
        longLine(start(home))
    }

    @Test func historyIsSavedRightAway() {
        let home = TestHome(); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        t.type("echo remember-me\r"); #expect(t.waitForPrompt(2))
        #expect(t.wait { home.read(".zsh_history")?.contains("echo remember-me") == true }, "a Mac that loses power must not lose it")
    }

    @Test func staysQuietOutsideLinger() {
        let home = TestHome(); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        let before = t.events.count
        t.type("zsh -c 'echo inner; exit 3'; zsh -f -i -c true\r"); #expect(t.waitForPrompt(2))
        #expect(t.events.count <= before + 3, "programs started from here don't report as well: \(t.events)")
    }
}

@Suite(.serialized) struct BashHooksTests {
    private func start(_ home: TestHome) -> TestTerminal {
        let hooks = TestHome.resources.appendingPathComponent("shell")
        return TestTerminal("/bin/bash", Shell.bash.arguments(hooks: hooks.path), environment: home.environment.merging(Shell.bash.environment(hooks: hooks, token: TestTerminal.token, zdotdir: nil)) { $1 }.merging(["SHELL": "/bin/bash"]) { $1 }, folder: home.url.path)
    }

    @Test func readsWhatALoginShellReads() {
        let home = TestHome([".bash_profile": "echo PROFILE; . ~/.bashrc", ".bashrc": "echo RC; PS1='mine$ '"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt(), "\(t.screen)")
        #expect(t.screen.contains("PROFILE\nRC\nmine$"))
    }

    @Test func tellsFolderBranchAndExitCode() {
        let home = TestHome(["my code/é/.git/HEAD": "ref: refs/heads/main\n", ".bashrc": "", ".profile": "PROMPT_COMMAND='PS1=\"again$ \"'"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt(), "\(t.screen)")
        t.type("cd 'my code/é'\r"); #expect(t.waitForPrompt(2))
        #expect(t.events.contains(.at(folder: home.url.path + "/my code/é", branch: "main")), "\(t.events)")
        t.type("false\r"); #expect(t.waitForPrompt(3))
        #expect(t.events.contains(.ended(1)), "\(t.events)")
        t.type("git sta"); #expect(t.wait { t.typed?.text == "git sta" }, "\(String(describing: t.typed))")
    }

    private func runs(_ events: some Sequence<ShellEvent>) -> [String] { events.compactMap { switch $0 { case .started(let c): "run " + c; case .startedMaybe(let c): "perhaps " + c; case .ended(let code): "end \(code)"; default: nil } } }

    @Test func tellsWhatRunsAndHowItEnded() {
        let home = TestHome([".bashrc": "HISTCONTROL=ignoreboth; PROMPT_COMMAND='true here'", ".bash_profile": ". ~/.bashrc"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt(), "\(t.screen)")
        func new(_ line: String, _ prompts: Int) -> [String] { let before = t.events.count; t.type(line + "\r"); #expect(t.waitForPrompt(prompts), "\(t.screen)"); usleep(50_000); return runs(t.events[before...]) }
        #expect(new("echo 'a;b' “c” && false", 2) == ["run echo 'a;b' “c” && false", "end 1"])
        #expect(new("", 3) == [], "an empty line is not a command")
        let loop = "for i in 1 2 3; do echo n$i | cat; done"
        #expect(new(loop, 4) == ["run " + loop, "end 0"], "one line is one command, however many parts it has")
        #expect(new(loop, 5) == ["perhaps " + loop, "end 0"], "the same again is a command too, but the shell keeps it only once")
        #expect(new("echo one two", 6) == ["run echo one two", "end 0"])
        #expect(new("echo \"<$_>\"", 7).count == 2 && t.screen.contains("<two>"), "what the shell remembers is left alone: \(t.screen)")
        #expect(new("sh -c 'exit 7'", 8).last == "end 7" && new("echo \"<$?>\"", 9).count == 2 && t.screen.contains("<7>"))
    }

    @Test func saysWhenItCannotKnowTheLine() {
        // With this setting, a space in front keeps a line out of the history. The last one there is another command.
        let home = TestHome([".bash_profile": "HISTCONTROL=ignoreboth HISTIGNORE='secret*'; PS1='> '"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt(), "\(t.screen)")
        for (i, line) in ["echo one", " echo two", "secret three", "echo four"].enumerated() { t.type(line + "\r"); #expect(t.waitForPrompt(i + 2)) }
        #expect(runs(t.events).filter { !$0.hasPrefix("end") } == ["run echo one", "perhaps echo one", "perhaps echo one", "run echo four"], "\(t.events)")
    }

    @Test(arguments: ["true; ", "true;;", "true # mine", "true\n", "x=\"a;\"; "]) func yourOwnPromptCommandMayEndInAnyWay(_ own: String) {
        let home = TestHome(["own": own, ".bash_profile": "PROMPT_COMMAND=$(cat ~/own; echo .); PROMPT_COMMAND=${PROMPT_COMMAND%.}; [ \"$PROMPT_COMMAND\" = 'true;;' ] && PROMPT_COMMAND='true;'; PS1='> '"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt(), "\(t.screen)")
        t.type("false\r"); #expect(t.waitForPrompt(2) && runs(t.events) == ["run false", "end 1"], "\(t.events)")
        #expect(!t.screen.contains("syntax error"), "\(t.screen)")
    }

    @Test func tellsWhatGoesOnInTheBackground() {
        let home = TestHome([".bash_profile": "PS1='> '"]); defer { home.remove() }
        backgroundWork(start(home), home)
    }

    @Test func aVeryLongLineIsCutAndSaysSo() {
        let home = TestHome([".bash_profile": "PS1='> '"]); defer { home.remove() }
        longLine(start(home))
    }

    @Test func leavesYourOwnTrapAlone() {
        let home = TestHome([".bashrc": "trap 'echo MINE' DEBUG", ".bash_profile": ". ~/.bashrc"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt(), "\(t.screen)")
        t.type("echo hello\r"); #expect(t.waitForPrompt(2)); #expect(t.screen.contains("MINE\nhello"), "\(t.screen)")
    }

    @Test func sudoShellKeepsTheHooks() {
        // A stand-in for sudo: starts the command with a fresh environment, as the real one does.
        let home = TestHome(["bin/sudo": "#!/bin/sh\n[ \"$1\" = -s ] && { echo PLAIN; exit 0; }\necho \"SUDO\"\nexec env -i BASH_SILENCE_DEPRECATION_WARNING=1 HOME=\"$HOME/root\" PATH=\"$PATH\" TERM=\"$TERM\" \"$@\"\n", "root/.bashrc": "echo ROOTRC; PS1='root# '", ".bashrc": "PS1='me$ '", ".bash_profile": ". ~/.bashrc; PATH=$HOME/bin:$PATH"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        t.type("sudo -s\r"); #expect(t.waitForPrompt(2), "\(t.screen)")
        #expect(t.screen.contains("SUDO\nROOTRC\nroot#"), "\(t.screen)")
        t.type("git sta"); #expect(t.wait { t.typed?.text == "git sta" })
        t.type("\u{15}sudo ls /\r"); #expect(t.waitForPrompt(3)); #expect(t.screen.contains("SUDO"), "any other use is the real sudo")
    }

    @Test func nobodyElseOnTheMachineSeesTheSecret() {
        // Everyone can read the arguments of a running program. The stand-in writes down its own, and everything in the folder for temporary files that says the secret.
        let home = TestHome(["bin/sudo": "#!/bin/sh\necho \"$*\" > $HOME/arguments\nfor f in $(grep -rl \(TestTerminal.token) $HOME/tmp); do stat -f %Lp $f >> $HOME/seen; done\nenv -i BASH_SILENCE_DEPRECATION_WARNING=1 HOME=\"$HOME\" PATH=\"$PATH\" TERM=\"$TERM\" \"$@\"\ncode=$?; grep -rl \(TestTerminal.token) $HOME/tmp >> $HOME/left; exit $code\n", "tmp/x": "", ".bashrc": "PS1='me$ '", ".bash_profile": ". ~/.bashrc; PATH=$HOME/bin:$PATH TMPDIR=$HOME/tmp; export TMPDIR"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt())
        t.type("sudo -s\r"); #expect(t.waitForPrompt(2), "\(t.screen)")
        #expect(home.read("arguments")?.contains(TestTerminal.token) == false && home.read("seen") == "600\n", "\(home.read("arguments") ?? "") \(home.read("seen") ?? "")")
        #expect(Command.run("/usr/bin/grep", ["-r", TestTerminal.token, home.url.path + "/tmp"]).output.isEmpty, "taken away as soon as it was read")
        t.type("exit 7\r"); #expect(t.waitForPrompt(3)); #expect(t.events.contains(.ended(7)), "\(t.events)")
        #expect(home.read("left") == "")
    }

    @Test(arguments: ["sudo ", "sudo -E"]) func anotherNameForSudoIsNoTrouble(_ other: String) {
        // Many have this, so that their short names work behind sudo.
        let home = TestHome(["bin/sudo": "#!/bin/sh\necho SUDO; exec env -i BASH_SILENCE_DEPRECATION_WARNING=1 HOME=\"$HOME\" PATH=\"$PATH\" TERM=\"$TERM\" \"$@\"\n", ".bashrc": "alias sudo='\(other)'; PS1='> '", ".bash_profile": ". ~/.bashrc; PATH=$HOME/bin:$PATH"]); defer { home.remove() }
        let t = start(home); #expect(t.waitForPrompt(), "\(t.screen)"); #expect(!t.screen.contains("syntax error"), "\(t.screen)")
        t.type("sudo -s\r"); #expect(t.waitForPrompt(2) && t.screen.contains("SUDO"), "\(t.screen)")
    }
}
