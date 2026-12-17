import Foundation
import LingerCore
import Testing

/// The read-only scripts that tell what is around, run for real.
@Suite struct LookTests {
    @Test func tellsWhatIsInAFolder() throws {
        let home = TestHome(["my app/src/a.ts": "", "my app/package.json": #"{"name":"x","scripts":{"dev":"vite","build":"vite build"}}"#, "my app/.env": "SECRET=1"]); defer { home.remove() }
        let folder = home.url.path + "/my app"
        let git = { (a: [String]) in Command.run("/usr/bin/git", ["-c", "user.name=a", "-c", "user.email=a@b", "-c", "commit.gpgsign=false"] + a, environment: home.environment, folder: folder) }
        for a in [["init", "-b", "main"], ["commit", "--allow-empty", "-m", "x"], ["branch", "feature/login"], ["update-ref", "refs/remotes/origin/main", "HEAD"], ["update-ref", "refs/remotes/origin/only-there", "HEAD"], ["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"]] { #expect(git(a).worked) }
        for shell in ["/bin/sh", "/bin/zsh", "/bin/bash"] {
            let r = Command.run(shell, ["-c", MachineScript.look(folder)], environment: home.environment), f = FolderFacts(r.output)
            #expect(Set(f.items.map(\.name)) == [".env", ".git", "package.json", "src"] && f.items.first { $0.name == "src" }?.isFolder == true && f.items.first { $0.name == ".env" }?.isFolder == false, "\(shell) \(r)")
            #expect(Set(f.branches ?? []) == ["main", "feature/login", "only-there"] && f.branches?.count == 3)
            #expect(f.scripts?.map(\.name) == ["build", "dev"] && f.scripts?.last?.text == "vite")
        }
        let inside = FolderFacts(Command.run("/bin/sh", ["-c", MachineScript.look(folder + "/src")], environment: home.environment).output)
        #expect(inside.items.map(\.name) == ["a.ts"] && inside.scripts?.count == 2, "npm looks further up too")
        let outside = FolderFacts(Command.run("/bin/sh", ["-c", MachineScript.look(home.url.path)], environment: home.environment).output)
        #expect(outside.branches == nil && outside.scripts == nil && outside.items.contains { $0.name == "my app" && $0.isFolder })
        #expect(!Command.run("/bin/sh", ["-c", MachineScript.look("/nowhere")], environment: home.environment).output.contains("items"))
    }

    @Test func tellsWhichChatsThereAre() throws {
        let id = "12fc6c4a-d3e0-4c05-ad3f-21358d3fb82b", other = "1b6772b0-eb00-44f3-b5b3-51ce40ef9169", long = String(repeating: "z", count: 90_000)
        func typed(_ text: String) -> String { #"{"type":"user","message":{"role":"user","content":"\#(text)"},"cwd":"/srv/my app","gitBranch":"main"}"# }
        let home = TestHome([
            ".claude/projects/-srv-my-app/\(id).jsonl": [typed("Deploy 'it' $(now) `x`"), #"{"type":"assistant","text":"\#(long)","timestamp":"2025-06-01T12:00:00.000Z"}"#, #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a"}]},"cwd":"/srv/my app"}"#, #"{"type":"assistant","text":"\#(long)"}"#, #"{"type":"assistant","timestamp":"2025-06-01T12:30:00.000Z"}"#, #"{"type":"ai-title","aiTitle":"Deploy ✓"}"#].joined(separator: "\n") + "\n",
            ".claude/projects/-srv-my-app/\(other).jsonl": typed("Older one"),
            ".claude/projects/-srv-my-app/agent-a1.jsonl": typed("no"),
            ".claude/sessions/\(getpid()).json": #"{"pid":\#(getpid()),"sessionId":"\#(id)","cwd":"/srv/my app","name":"a"}"#,
            ".claude/sessions/999999.json": #"{"pid":999999,"sessionId":"\#(other)","cwd":"/"}"#,
        ]); defer { home.remove() }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: home.url.path + "/.claude/projects/-srv-my-app/\(other).jsonl")
        for shell in ["/bin/sh", "/bin/zsh", "/bin/bash", "/bin/dash"] {
            let r = Command.run(shell, ["-c", MachineScript.chats], environment: home.environment), m = MachineChats(r.output, machine: "vm")
            #expect(m.chats.map(\.title) == ["Deploy ✓", "Older one"] && m.chats.first?.first == "Deploy 'it' $(now) `x`" && m.chats.first?.folder == "/srv/my app", "\(shell) \(r.errors) \(m)")
            #expect(m.chats.last?.at == Date(timeIntervalSince1970: 1_700_000_000) && m.chats.first?.at == Date(timeIntervalSince1970: 1_748_781_000))
            #expect(m.open == [OpenChat(pid: getpid(), id: id, folder: "/srv/my app")] && m.parents[getpid()] == getppid(), "only those still running")
        }
        let empty = TestHome([:]); defer { empty.remove() }
        #expect(MachineChats(Command.run("/bin/sh", ["-c", MachineScript.chats], environment: empty.environment).output, machine: "vm").chats.isEmpty)
    }

    /// Long chats go on from a summary of 20 KB and more, and some begin with even longer lines. They are the ones people come back to.
    @Test func listsTheLongChatsOfAMachine() {
        func summary(_ size: Int, by what: String = "cli") -> String { #"{"type":"user","message":{"role":"user","content":"This session is being continued from a previous conversation. \#(String(repeating: "x", count: size))"},"cwd":"/srv/app","gitBranch":"main","entrypoint":"\#(what)"}"# }
        func title(_ text: String) -> String { #"{"type":"ai-title","aiTitle":"\#(text)"}"# }
        func file() -> String { ".claude/projects/-srv-app/\(UUID().uuidString.lowercased()).jsonl" }
        let z = String(repeating: "z", count: 900)
        let work = (0..<400).map { #"{"type":"assistant","n":\#($0),"text":"\#(z)","cwd":"/srv/app/web","timestamp":"2025-06-01T12:30:00.000Z"}"# }.joined(separator: "\n")
        let home = TestHome([
            file(): [title("Goes on"), summary(30_000), work, title("Goes on")].joined(separator: "\n"),
            file(): [summary(90_000), work, title("Begins long")].joined(separator: "\n"),
            file(): [summary(30_000, by: "sdk-cli"), work, title("A script")].joined(separator: "\n"),
        ]); defer { home.remove() }
        for shell in ["/bin/sh", "/bin/zsh"] {
            let found = MachineChats(Command.run(shell, ["-c", MachineScript.chats], environment: home.environment).output, machine: "vm").chats
            #expect(found.map { $0.title }.sorted() == ["Begins long", "Goes on"] && found.allSatisfy { $0.folder == "/srv/app" }, "\(found)")
        }
    }

    /// Machines have better things to do. One with many long chats has to be through in a moment.
    @Test func listingManyChatsIsCheap() throws {
        let line = { (n: Int) in #"{"type":"user","message":{"role":"user","content":"Question \#(n)"},"cwd":"/srv/app","timestamp":"2025-06-01T12:00:\#(String(format: "%02d", n % 60)).000Z"}"# + "\n" + #"{"type":"assistant","text":"\#(String(repeating: "z", count: 1500))","timestamp":"2025-06-01T12:30:00.000Z"}"# + "\n" }
        let text = (0..<100).map(line).joined(), home = TestHome(Dictionary(uniqueKeysWithValues: (0..<150).map { (".claude/projects/-srv-app/\(UUID().uuidString.lowercased()).jsonl", text + "\($0)") })); defer { home.remove() }
        // When other programs need this Mac, everything takes longer. So it is compared with how long the same shell needs for counting right before that.
        let r = Command.run("/bin/sh", ["-c", "i=0; while [ $i -lt 200000 ]; do i=$((i+1)); done; times; " + MachineScript.chats.replacingOccurrences(of: "exec sh", with: "sh") + "; times"], environment: home.environment)
        #expect(MachineChats(r.output, machine: "vm").chats.count == 150, "\(r.errors)")
        let times = r.output.matches(of: /(?m)^(\d+)m([\d.]+)s (\d+)m([\d.]+)s$/).map { (m) -> Double in let own = Double(m.1)! * 60 + Double(m.2)!, system = Double(m.3)! * 60 + Double(m.4)!; return own + system }
        try #require(times.count == 4, "\(times)"); let counting = times[0], listing = times[2] - times[0] + times[3] - times[1]
        #expect(listing < counting * 3, "listing takes \(listing) s, counting \(counting) s")
    }

    @Test func learnsWhatAMachineCanDo() {
        let home = TestHome([".bash_history": "git status\nexport A_TOKEN=x\ncd shop\n"]); defer { home.remove() }
        let m = MachineFacts(Command.run("/bin/sh", ["-c", MachineScript.learn], environment: home.environment).output)
        #expect(m.commands.contains("ls") && m.commands.contains("git") && m.commands.count > 200)
        #expect(m.history.map(\.command) == ["git status", "export A_TOKEN=x", "cd shop"] && m.services.isEmpty)
    }
}
