import Foundation
import Testing
@testable import LingerCore

@Suite struct OutputLogTests {
    let log = OutputLog(folder: FileManager.default.temporaryDirectory.appendingPathComponent("linger-output-\(UUID().uuidString)"))
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    func shown(_ command: String, _ text: String, ago: Double = 0, place: Place = .mac, terminal: String = "t1") -> Shown? {
        Shown(command: command, text: text, code: 0, terminal: terminal, name: "web", place: place, folder: "/Users/x/web", at: now - ago)
    }
    func add(_ command: String, _ text: String, ago: Double = 0, place: Place = .mac) throws { try log.add(#require(shown(command, text, ago: ago, place: place))) }
    func find(_ words: String, limit: Int = 60) -> [Found] { log.find(words, limit: limit) }

    @Test func findsWhatWasShownTheLatestFirst() throws {
        try add("npm test", "ok one\nFAIL src/login.test.ts\n  expected 200, got 401", ago: 90_000)
        try add("go build ./...", "login.go:12: undefined: Token", ago: 60, place: .machine("vm"))
        try add("ls", "a\nb")
        #expect(find("LOGIN").map(\.shown.command) == ["go build ./...", "npm test"])
        #expect(find("expected 401").first?.line == 2 && find("login").last?.line == 1)
        #expect(find("npm").first?.line == nil, "the command itself fits, not what it printed")
        #expect(find("npm 401").map(\.shown.command) == ["npm test"], "words may be in both")
        #expect(find("nothing like it").isEmpty)
        #expect(find("").map(\.shown.command) == ["ls", "go build ./...", "npm test"] && find("", limit: 2).count == 2)
        let s = try #require(find("undefined").first?.shown); #expect(s == shown("go build ./...", "login.go:12: undefined: Token", ago: 60, place: .machine("vm")))
    }
    @Test func theLineWithTheWholePhraseWins() throws {
        try add("x", "connection ok, no reset\nreset by peer\nconnection reset by peer")
        #expect(find("connection reset").first?.line == 2)
    }
    @Test func findsSpecialCharacters() throws {
        try add("echo", "say \"hi\" \\ back\nÜber straße\npath/to/file")
        for (words, line) in [("say \"hi\"", 0), ("\\ back", 0), ("über", 1), ("to/file", 2)] as [(String, Int)] { #expect(find(words).first?.line == line, "\(words)") }
    }
    @Test func secretsAreNeverKept() throws {
        let s = try #require(shown("cat .env", "PORT=3000\nDB_PASSWORD=hunter2\nurl: postgres://a:geheim@h/db\n-----BEGIN RSA PRIVATE KEY-----\nMIIabc\nxyz\n-----END RSA PRIVATE KEY-----\nlast"))
        #expect(s.text == "PORT=3000\n\(Shown.hidden)\n\(Shown.hidden)\n\(Shown.hidden)\n\(Shown.hidden)\n\(Shown.hidden)\n\(Shown.hidden)\nlast")
        #expect(shown("PGPASSWORD=x psql -h db", "rows") == nil && shown(" ls", "x") == nil && shown("", "x") == nil)
    }
    @Test func someProgramsShowThingsThatStayPrivate() throws {
        for c in ["psql -h db shop", "sudo -u postgres psql", "claude --resume", "sudo -s", "sudo su -", "su root", "bash", "redis-cli get x", "pass show mail", "docker exec -it web sh", "kubectl exec -it pod -- bash", "security find-generic-password"] {
            #expect(shown(c, "row")?.text == "", "\(c)")
        }
        for c in ["bash deploy.sh", "sudo systemctl status x", "docker ps", "git log", "sh -c 'ls'", "passwd --help"] { #expect(shown(c, "row")?.text == "row", "\(c)") }
    }
    @Test func whatComesOutOfADatabaseIsNeverKeptHoweverItWasAsked() throws {
        for c in ["docker compose exec db psql -U app", "cat q.sql | psql prod", "kubectl exec pod -- psql -c 'select 1'", "python manage.py dbshell", "rails dbconsole", "/opt/homebrew/bin/psql x", "echo 'select 1;'|psql", "time mysql x < q.sql",
                  "pg_dump shop", "(cd x && sqlite3 a.db .dump)", "for d in a b; do psql $d -c '\\dt'; done", "docker exec db mysqldump shop"] {
            #expect(shown(c, "row")?.text == "", "\(c)")
        }
    }
    @Test func aWholeSessionOnAnotherMachineIsNeverKept() throws {
        // A command like this can hold hours of work, with everything that was shown there.
        for c in ["ssh -L 5432:db:5432 db1", "sudo ssh box", "mosh box", "ssh box 'cat x'", "telnet box", "docker attach web", "docker compose exec web bash", "docker compose run app sh", "kubectl exec pod -it -- sh", "podman exec --interactive --tty x sh", "docker exec -ti web sh"] {
            #expect(shown(c, "row")?.text == "", "\(c)")
        }
        for c in ["docker compose up", "docker compose exec web ls", "kubectl get pods", "ssh-keygen -l -f x", "ssh-add -l", "git commit -m 'ssh works again'", "cat ssh.md"] { #expect(shown(c, "row")?.text == "row", "\(c)") }
    }
    @Test func keepsTheStartAndTheEndOfLongOutput() throws {
        let s = try #require(shown("x", (1...40_000).map { "line \($0)" }.joined(separator: "\n")))
        #expect(s.text.utf8.count <= OutputLog.most && s.text.hasPrefix("line 1\nline 2\n") && s.text.hasSuffix("line 39999\nline 40000") && s.text.contains("\n…\n"))
        let one = try #require(shown("x", String(repeating: "é", count: 500_000))); #expect(one.text.utf8.count <= OutputLog.most)
    }
    @Test func aHalfWrittenLineSpoilsNothing() throws {
        try add("first", "apple"); let file = try #require(log.files.first)
        let h = try FileHandle(forWritingTo: file); try h.seekToEnd(); try h.write(contentsOf: Data(#"{"command":"broken app"#.utf8)); try h.close()
        try add("second", "apple pie")
        #expect(find("apple").map(\.shown.command) == ["second", "first"])
    }
    @Test func onlyYouCanReadItAndOldDaysGo() throws {
        try add("old", "x", ago: 31 * 86_400); try add("recent", "x", ago: 29 * 86_400); try add("new", "x")
        #expect(try log.files.allSatisfy { try FileManager.default.attributesOfItem(atPath: $0.path)[.posixPermissions] as? Int == 0o600 } && log.files.count == 3)
        #expect(try FileManager.default.attributesOfItem(atPath: log.folder.path)[.posixPermissions] as? Int == 0o700)
        log.tidyUp(now: now); #expect(find("").map(\.shown.command) == ["new", "recent"])
        log.tidyUp(now: now, most: 100); #expect(find("").map(\.shown.command) == ["new"], "the oldest days go first, today stays")
        log.forget(); #expect(find("").isEmpty && log.files.isEmpty)
        try add("again", "x"); #expect(find("").count == 1)
    }
    @Test func stopsWhenNobodyWaitsAnyMore() throws {
        for i in 0..<20 { try add("c\(i)", "x") }
        var n = 0; #expect(log.find("x", limit: 60) { n += 1; return n > 5 }.count < 20)
    }
    @Test func picksTheFirstOrTheLastLine() {
        let lines = ["error: a", "fine", "Error: B", "ÄRGER hier"]
        #expect(Words("error").best(in: lines) == 0 && Words("error").best(in: lines, fromEnd: true) == 2 && Words("ärger").best(in: lines) == 3 && Words("x").best(in: lines) == nil && Words(" ").best(in: lines) == nil)
        #expect(Words("fine b").areIn(lines: lines) && !Words("fine x").areIn(lines: lines) && !Words("").areIn(lines: lines))
    }
}
