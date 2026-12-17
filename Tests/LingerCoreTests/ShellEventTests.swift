import Testing
@testable import LingerCore

@Suite struct ShellEventTests {
    private func event(_ payload: String) -> ShellEvent? { ShellEvent(code: 6973, payload: payload, token: "abc") }

    @Test func readsEveryMessage() {
        #expect(event("abc;at;/Users/me/my%20code;main") == .at(folder: "/Users/me/my code", branch: "main"))
        #expect(event("abc;at;/;") == .at(folder: "/", branch: nil))
        #expect(event("abc;at;/;main;2") == .at(folder: "/", branch: "main", jobs: 2) && event("abc;at;/;;x") == .at(folder: "/", branch: nil))
        #expect(event("abc;run;echo %27a%3Bb%27") == .started("echo 'a;b'"))
        #expect(event("abc;end;130") == .ended(130))
        #expect(event("abc;ssh;-p;22;me%40host") == .ssh(["-p", "22", "me@host"]))
        #expect(event("abc;link;back;1.0.2;/home/me;/bin/bash;/srv/a%3Bb") == .connected(Arrival(isNew: false, helper: "1.0.2", home: "/home/me", shell: "/bin/bash", folder: "/srv/a;b")))
        #expect(event("abc;link;new;1.0.2;/root;/bin/sh") == .connected(Arrival(isNew: true, helper: "1.0.2", home: "/root", shell: "/bin/sh", folder: "")))
        #expect(event("abc;nohelper;Linux%20x86_64;/home/me;/bin/bash") == .noHelper(system: "Linux x86_64", home: "/home/me"))
    }

    @Test func nobodyElseCanFakeOne() {
        // A printed file or a website's text can contain the code, but not the secret of this terminal.
        #expect(event("xyz;ssh;evil.example") == nil)
        #expect(event(";ssh;evil.example") == nil)
        #expect(ShellEvent(code: 6973, payload: ";ssh;evil", token: "") == nil)
        #expect(ShellEvent(code: 133, payload: "C", token: "abc") == nil)
    }

    @Test func onlyThisMacsOwnShellsMayOpenConnections() {
        // What follows `ssh` can name a program to run on this Mac. A machine must never be able to ask for that, even with the secret.
        let ask = ShellEvent.ssh(["-oProxyCommand=touch /tmp/x", "y"])
        #expect(ask.isAllowed(from: .mac) && !ask.isAllowed(from: .machine("dev")) && !ask.isAllowed(from: .databases))
        for event in [ShellEvent.at(folder: "/", branch: nil), .started("ls"), .ended(0), .noHelper(system: "x", home: "/")] { #expect(event.isAllowed(from: .machine("dev"))) }
    }

    @Test func aHelperInTroubleSaysWhy() {
        #expect(event("abc;trouble;error: AccessDenied") == .helperFails("error: AccessDenied") && event("abc;trouble") == .helperFails(""))
    }

    @Test func aLineThatMayBeAnotherOneIsMarked() {
        // bash doesn't tell what was typed when it leaves a line out of its history.
        #expect(event("abc;run;git pull;?") == .startedMaybe("git pull") && event("abc;run;;?") == .startedMaybe(""))
    }

    @Test func nonsenseIsIgnored() {
        for text in ["", "abc", "abc;", "abc;end;x", "abc;at", "abc;ssh", "abc;dance;1", "abc;run;%ZZ"] { _ = event(text) }
        #expect(event("abc;end;x") == nil && event("abc;dance;1") == nil && event("abc;ssh") == nil)
    }

    @Test func tellsWhetherADatabaseCanBeChanged() {
        #expect(ShellEvent(code: 6973, payload: "t;readonly;on", token: "t") == .readOnly(true) && ShellEvent(code: 6973, payload: "t;readonly;off", token: "t") == .readOnly(false))
        #expect(ShellEvent(code: 6973, payload: "t;readonly", token: "t") == .readOnly(false), "when in doubt it can be")
    }
}
