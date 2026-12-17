import Foundation
import Testing
@testable import LingerCore

@Suite struct SSHConfigTests {
    @Test func listsNamesAndAddresses() {
        let text = """
        # work
        Host warehouse-dev  ware
          HostName 10.1.2.3
          User me
        Host *
          ServerAliveInterval 60
        Host "reports dev" web-* !bad
        \tHostname=reports.example.com
        host=prod
          PORT 2222
        Match host foo
          HostName never
        """
        let all = SSHConfig.machines(in: text)
        #expect(all.map(\.name) == ["warehouse-dev", "ware", "reports dev", "prod"])
        #expect(all[0].address == "10.1.2.3" && all[2].address == "reports.example.com" && all[3].address == nil)
    }
    @Test func followsIncludes() {
        let files = ["/h/.ssh/config": "Include config.d/*\nHost a\n", "/h/.ssh/config.d/one": "Host b\nInclude ~/.ssh/config\n", "/h/.ssh/config.d/two": "Host c\n"]
        let all = SSHConfig.machines(at: "/h/.ssh/config", home: "/h", read: { files[$0] }, list: { p in p == "/h/.ssh/config.d/*" ? ["/h/.ssh/config.d/one", "/h/.ssh/config.d/two"] : [p] })
        #expect(all.map(\.name) == ["b", "c", "a"], "a file that includes itself doesn't go round for ever")
    }
    /// Where something has to be watched, so that a machine that is added there is noticed: the files, and the folders in which others can appear or take their place.
    @Test func saysWhereItCameFrom() {
        let files = ["/h/.ssh/config": "Include config.d/* ~/work/*/ssh\nInclude /etc/missing\nHost a\n", "/h/.ssh/config.d/one": "Host b\n"]
        let r = SSHConfig.read("/h/.ssh/config", home: "/h", read: { files[$0] }, list: { p in p == "/h/.ssh/config.d/*" ? ["/h/.ssh/config.d/one"] : p.contains("*") ? [] : [p] })
        #expect(r.machines.map(\.name) == ["b", "a"] && Set(r.places) == ["/h/.ssh/config", "/h/.ssh", "/h/.ssh/config.d/one", "/h/.ssh/config.d", "/h/work", "/etc/missing", "/etc"], "\(r.places)")
        #expect(Set(SSHConfig.read("/h/.ssh/config", home: "/h", read: { _ in nil }).places) == ["/h/.ssh/config", "/h/.ssh"], "it can still come")
    }
}

@Suite struct MachineMemoryTests {
    private let history = ["ssh b", "ssh b", "ssh a"], old = ["a", "b", "c"], day = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func whatIsAddedComesFirstUntilItIsOpened() {
        var m = MachineMemory(); m.look(at: old, day); #expect(m.new.isEmpty && m.order(old, history: history) == ["b", "a", "c"], "the first time, nothing is new")
        let all = ["x", "a", "b", "c", "y"]; m.look(at: all, day); #expect(Set(m.new.keys) == ["x", "y"] && m.order(all, history: history) == ["x", "y", "b", "a", "c"]); m.look(at: all, day); #expect(m.order(all, history: history).first == "x", "also when it is read again")
        m.open("y"); #expect(m.order(all, history: history) == ["x", "b", "y", "a", "c"], "\(m.order(all, history: history))"); m.look(at: all, day + 15 * 86400); #expect(m.new.isEmpty, "after two weeks, nobody is looking for it any more")
    }
    @Test func aFileThatIsJustBeingWrittenMakesNothingNew() {
        var m = MachineMemory(); m.look(at: [], day); m.look(at: old, day); #expect(m.new.isEmpty, "nobody had any before"); m.look(at: old + ["x"], day); m.look(at: [], day); m.look(at: ["a"], day); m.look(at: old + ["x"], day)
        #expect(Set(m.new.keys) == ["x"] && m.order(["a"], history: history) == ["a"], "\(m.new)")
    }
    @Test func whatIsOpenedHereCountsAsUsed() {
        var m = MachineMemory(); m.look(at: old, day); m.open("c"); m.open("c"); m.open("c"); #expect(m.order(old, history: history) == ["c", "b", "a"]); for _ in 0..<500 { m.open("a") }; #expect(m.opened.count == 200)
        let again = try? JSONDecoder().decode(MachineMemory.self, from: JSONEncoder().encode(m)); #expect(again == m); #expect((try? JSONDecoder().decode(MachineMemory.self, from: Data("{\"opened\": 3, \"showsAll\": true}".utf8)))?.showsAll == true, "what can't be read is left out, and nothing else")
    }
}

@Suite struct RankingTests {
    @Test func mostUsedAndRecentFirst() {
        let history = Array(repeating: "ssh old", count: 10) + Array(repeating: "ls", count: 2000) + ["ssh dev", "ssh dev", "ssh -p 22 me@box", "ssh other uptime", "ssh dve"]
        #expect(rankMachines(["old", "other", "dev", "never"], history: history) == ["dev", "other", "old", "never"])
    }
}

@Suite struct SSHCommandTests {
    @Test func takesTypedWordsApart() {
        #expect(SSHCommand(typed: ["dev"])?.machine == "dev")
        let c = SSHCommand(typed: ["-p", "2222", "-i", "my key", "me@10.0.0.1"]); #expect(c?.machine == "me@10.0.0.1" && c?.options == ["-p", "2222", "-i", "my key"])
        #expect(SSHCommand(typed: []) == nil && SSHCommand(typed: ["-p", "22"]) == nil)
    }

    @Test func filesOfATypedCommandAreLookedForWhereItWasTyped() {
        let here: Set = ["/work/key.pem", "/work/sub/my conf", "/work/-odd"]
        func options(_ typed: String...) -> [String]? { SSHCommand(typed: typed, in: "/work", isFile: { here.contains($0) })?.options }
        #expect(options("-i", "key.pem", "vm") == ["-i", "/work/key.pem"] && options("-ikey.pem", "vm") == ["-i/work/key.pem"] && options("-i", "./key.pem", "vm") == ["-i", "/work/key.pem"])
        #expect(options("-F", "sub/my conf", "vm") == ["-F", "/work/sub/my conf"] && options("-o", "IdentityFile=key.pem", "vm") == ["-o", "IdentityFile=/work/key.pem"])
        #expect(options("-i", "/else/key.pem", "vm") == ["-i", "/else/key.pem"] && options("-i", "gone.pem", "vm") == ["-i", "gone.pem"] && options("-l", "key.pem", "vm") == ["-l", "key.pem"] && options("-p", "22", "vm") == ["-p", "22"])
    }

    @Test func settingsForAMachineDoNotGetInTheWay() {
        let dev = SSHCommand(machine: "dev"), open = dev.arguments(socketFolder: "/s", slot: 0, log: nil, remote: "x", terminal: true).joined(separator: " "), side = dev.arguments(socketFolder: "/s", slot: 0, log: nil, remote: "x", terminal: false).joined(separator: " ")
        #expect(open.contains("-o RemoteCommand=none") && side.contains("-o RemoteCommand=none"), "a machine with a command of its own in the settings refuses any other")
        let way = dev.tunnel(socket: "/s", log: "/l").joined(separator: " ")
        #expect(way.contains("-o RemoteCommand=none") && way.contains("-o ClearAllForwardings=yes") && !way.contains("-L"), "ports from the settings may be taken by a terminal that is open")
        #expect(SSHCommand.lead(from: 15000, to: "10.0.0.5", 5432, socket: "/s") == ["-F", "/dev/null", "-S", "/s", "-O", "forward", "-L", "127.0.0.1:15000:10.0.0.5:5432", "x"])
        #expect(SSHCommand.lead(from: 1, to: "::1", 2, socket: "/s").contains("127.0.0.1:1:[::1]:2"))
    }

    @Test func quotesForAnyShell() {
        #expect(shellQuoted("plain-1.2_/x") == "plain-1.2_/x" && shellQuoted("") == "''" && shellQuoted("it's $HOME") == "'it'\\''s $HOME'")
        for shell in ["/bin/sh", "/bin/zsh", "/bin/bash", "/bin/tcsh"] {
            let nasty = "a'b \"c\" $HOME `id` \\ * é ; & |"
            #expect(Command.run(shell, ["-c", "printf %s \(shellQuoted(nasty))"]).output == nasty, "\(shell)")
        }
    }

    @Test func connectionsHaveShortNamesOfTheirOwn() {
        // macOS allows 104 characters, and ssh adds 17 of its own while connecting.
        let path = { (c: SSHCommand, slot: Int) in c.arguments(socketFolder: "/s", slot: slot, log: nil, remote: "", terminal: true).first { $0.hasPrefix("ControlPath=") }! }
        let dev = SSHCommand(machine: "dev"), a = path(dev, 0)
        #expect(a.count <= "ControlPath=/s/".count + 10 && a == path(dev, 0))
        #expect(Set([a, path(dev, 1), path(SSHCommand(machine: "prod"), 0), path(SSHCommand(machine: "dev", options: ["-p", "22"]), 0), path(SSHCommand(machine: "v", options: ["de"]), 0)]).count == 5)
    }

    @Test func sharesOneConnectionAndNoticesWhenItIsGone() {
        let a = SSHCommand(machine: "dev", options: ["-p", "22"]).arguments(socketFolder: "/h/.linger/ssh", slot: 0, log: "/l", remote: "true", terminal: true)
        let text = a.joined(separator: " ")
        for part in ["-o ServerAliveInterval=5", "-o ServerAliveCountMax=3", "-o ControlMaster=auto", "-o ControlPersist=120", "-E /l", "-t", "-p 22 dev"] { #expect(text.contains(part), "\(part)") }
        #expect(a.last == "true" && a.firstIndex(of: "dev")! == a.count - 2)
        let side = SSHCommand(machine: "dev").arguments(socketFolder: "/s", slot: 1, log: nil, remote: "x", terminal: false)
        #expect(side.contains("BatchMode=yes") && side.contains("-T") && !side.contains("-t"))
    }
}

@Suite struct ReconnectTests {
    @Test func triesAgainAtOnceThenMoreSlowly() {
        var r = Reconnect(); r.connected()
        var waits: [Double] = []
        for _ in 0..<7 { if case .again(let s) = r.ended(code: 255, log: "Timeout, server not responding.", reached: .nothing) { waits.append(s) } }
        #expect(waits == [0, 1, 2, 4, 8, 15, 15])
        r.connected(); #expect(r.ended(code: 255, log: "", reached: .nothing) == .again(after: 0), "a good connection starts the count again")
    }
    @Test func leavingOnPurposeIsTheEnd() {
        var r = Reconnect(); r.connected()
        #expect(r.ended(code: 0, log: "", reached: .login) == .over && r.ended(code: 130, log: "", reached: .login) == .over)
    }
    @Test func aTerminalIsNotOverBecauseItsMachineIsInTrouble() {
        // The helper ends with 0 when the shell inside has ended, however that went, and with something else when it can't do its work. What runs there may well go on.
        var r = Reconnect(); r.connected()
        #expect(r.ended(code: 0, log: "", reached: .kept) == .over)
        guard case .failed(let why) = r.ended(code: 1, log: "", reached: .kept) else { Issue.record(); return }
        #expect(why.contains("goes on"))
        guard case .failed = r.ended(code: 126, log: "", reached: .kept) else { Issue.record(); return }
    }
    @Test func aConnectionThatEndsBeforeAnythingWasThereIsExplained() {
        for code: Int32 in [0, 1, 127] { var r = Reconnect(); guard case .failed = r.ended(code: code, log: "", reached: .nothing) else { Issue.record("\(code)"); return } }
    }
    @Test func problemsThatTryingAgainCannotSolveAreSaid() {
        var r = Reconnect()
        #expect(r.ended(code: 255, log: "me@dev: Permission denied (publickey).", reached: .nothing) == .failed("The machine didn't accept your key or password."))
        #expect(r.ended(code: 255, log: "Host key verification failed.", reached: .nothing) == .failed("The machine's identity could not be confirmed."))
        #expect(r.ended(code: 255, log: "kex_exchange\r\n@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed.", reached: .nothing) == .failed("The machine's identity has changed since last time. SSH blocks this until you check it."))
        r.connected(); #expect(r.ended(code: 255, log: "Permission denied (publickey).", reached: .nothing) == .failed("The machine didn't accept your key or password."), "never hammer a machine with refused logins")
    }
    @Test func aFirstTryThatFailsIsExplained() {
        var r = Reconnect()
        #expect(r.ended(code: 255, log: "ssh: Could not resolve hostname nope: nodename nor servname provided, or not known", reached: .nothing) == .failed("No machine with this name was found."))
        #expect(r.ended(code: 255, log: "ssh: connect to host 10.0.0.9 port 22: Operation timed out", reached: .nothing) == .failed("The machine doesn't answer."))
        #expect(r.ended(code: 255, log: "ssh: connect to host x port 22: Connection refused", reached: .nothing) == .failed("The machine refuses SSH connections."))
        #expect(r.ended(code: 255, log: "ssh: connect to host x port 22: Network is unreachable", reached: .nothing) == .failed("This Mac is offline."))
        #expect(r.ended(code: 255, log: "something new", reached: .nothing) == .failed("something new"))
    }
    @Test func aMachineKnownToWorkIsWaitedFor() {
        // After a restart of the app: the terminal was connected before, so being offline is no reason to give up.
        var r = Reconnect(worked: true)
        #expect(r.ended(code: 255, log: "ssh: Could not resolve hostname dev", reached: .nothing) == .again(after: 0))
        #expect(r.ended(code: 255, log: "connect to host x port 22: Operation timed out", reached: .nothing) == .again(after: 1))
        r.hurry(); #expect(r.ended(code: 255, log: "connect to host x port 22: Operation timed out", reached: .nothing) == .again(after: 0), "the network is back")
    }
    @Test func aBrokenSharedConnectionIsNotTheMachinesFault() {
        var r = Reconnect(worked: true)
        #expect(r.ended(code: 255, log: "mux_client_request_session: read from master failed: Broken pipe", reached: .nothing) == .again(after: 0))
        #expect(r.ended(code: nil, log: "", reached: .nothing) == .again(after: 1), "ssh itself was stopped")
    }
}
