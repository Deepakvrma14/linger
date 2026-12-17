import Foundation
import Testing
@testable import LingerCore

@Suite struct CommandLogTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func log(_ lines: (String, String?, Double)...) -> CommandLog {
        var log = CommandLog()
        for (line, folder, hours) in lines { log.add(line, place: "mac", folder: folder, at: now - hours * 3600) }
        return log
    }
    private func begins(_ log: CommandLog, _ typed: String, _ folder: String? = nil, place: String = "mac") -> [String] { log.begins(with: typed, place: place, folder: folder, now: now) }

    @Test func knowsWhereWorkHappened() {
        var log = CommandLog(); let t = Date(timeIntervalSince1970: 1_800_000_000)
        log.add("make", place: "mac", folder: "/u/old", at: t - 900); log.add("ls", place: "mac", folder: "/u/new", at: t); log.add("git pull", place: "mac", folder: "/u/shop", at: t - 60); log.add("ls", place: "vm", folder: "/srv", at: t); log.add("pwd", place: "mac", folder: nil, at: t)
        #expect(log.folders(place: "mac") == ["/u/new", "/u/shop", "/u/old"] && log.folders(place: "vm") == ["/srv"] && log.folders(place: "x") == [])
    }
    @Test func whatWasRunInThisFolderComesFirst() {
        let l = log(("npm run dev", "/shop", 50), ("npm run build", "/site", 1))
        #expect(begins(l, "npm", "/shop") == ["npm run dev", "npm run build"] && begins(l, "npm", "/site") == ["npm run build", "npm run dev"])
    }
    @Test func oftenAndRecentlyCount() {
        #expect(begins(log(("git push", nil, 2), ("git pull", nil, 1)), "git") == ["git pull", "git push"])
        #expect(begins(log(("git push", nil, 30), ("git push", nil, 29), ("git push", nil, 28), ("git pull", nil, 20)), "git") == ["git push", "git pull"])
        #expect(begins(log(("git push", nil, 9000), ("git push", nil, 9000), ("git pull", nil, 1)), "git") == ["git pull", "git push"], "long ago counts less")
    }
    @Test func onlyWhatGoesOnFromWhatWasTyped() {
        let l = log(("ls", nil, 1), ("ls -la", nil, 2))
        #expect(begins(l, "ls") == ["ls -la"] && begins(l, "ls ") == ["ls -la"] && begins(l, "LS").isEmpty && begins(l, "").isEmpty)
    }
    @Test func secretsAndOddLinesAreNotKept() {
        let l = log(("export TOKEN=abc", nil, 1), (" export quiet", nil, 1), ("export a\nb", nil, 1), ("export " + String(repeating: "x", count: 600), nil, 1), ("export PATH=/x", nil, 1))
        #expect(begins(l, "export") == ["export PATH=/x"], "a space in front has always meant: don't remember")
    }
    @Test func whatWasNotFoundIsNotOffered() {
        var l = log(("lcear", nil, 1), ("lsof -i", nil, 1), ("make x", nil, 1))
        l.ended("lcear", place: "mac", code: 127); l.ended("make x", place: "mac", code: 2)
        #expect(begins(l, "lc").isEmpty && begins(l, "make") == ["make x"], "a failed test run is still worth repeating")
    }
    @Test func everyPlaceHasItsOwn() {
        var l = log(("cd a", nil, 1)); l.add("cd b", place: "dev", folder: nil, at: now)
        #expect(begins(l, "cd") == ["cd a"] && begins(l, "cd", place: "dev") == ["cd b"])
    }
    @Test func learnsFromTheShellsOwnHistoryOnce() {
        var l = log(("git pull", "/a", 1))
        let old = shellHistory(Data("git status\ngit status\n: 1700000000:0;git push\nexport KEY_TOKEN=a\n".utf8))
        for _ in 1...2 { l.learn(old, place: "mac", now: now) }
        #expect(begins(l, "git") == ["git pull", "git status", "git push"] && begins(l, "export").isEmpty)
        #expect(l.uses(of: "status", after: "git", place: "mac") == 2)
        #expect(l.hasLearned("mac") && !l.hasLearned("dev"))
    }
    @Test func knowsHowOftenAWordFollows() {
        let l = log(("git pull", nil, 1), ("git pull --rebase", nil, 1), ("sudo git push", nil, 1))
        #expect(l.uses(of: "pull", after: "git", place: "mac") == 2 && l.uses(of: "--rebase", after: "git", place: "mac") == 1 && l.uses(of: "push", after: "git", place: "mac") == 1)
    }
    @Test func survivesSaving() throws {
        let l = log(("git pull", "/a", 1), ("git push", "/b", 2)), back = try JSONDecoder().decode(CommandLog.self, from: JSONEncoder().encode(l))
        #expect(back == l && back.uses(of: "pull", after: "git", place: "mac") == 1)
    }
    @Test func theOldestGoWhenThereAreTooMany() {
        var l = CommandLog()
        for i in 0..<(CommandLog.most + 10) { l.add("echo \(i)", place: "mac", folder: nil, at: now + Double(i)) }
        let left = Set(begins(l, "echo "))
        #expect(left.count == CommandLog.most && !left.contains("echo 9") && left.contains("echo 10"))
    }
}

@Suite struct ShellHistoryTests {
    private func lines(_ text: String) -> [String] { shellHistory(Data(text.utf8)).map(\.command) }
    @Test func plainAndWithTimes() {
        #expect(lines("ls\n\ngit pull\n") == ["ls", "git pull"])
        let zsh = shellHistory(Data(": 1700000000:12;npm run dev\n".utf8)), bash = shellHistory(Data("#1700000000\nnpm run dev\n# a comment\n".utf8))
        #expect(zsh.first?.at == Date(timeIntervalSince1970: 1_700_000_000) && zsh.first?.command == "npm run dev")
        #expect(bash.first?.at == Date(timeIntervalSince1970: 1_700_000_000) && bash.first?.command == "npm run dev")
    }
    @Test func longOnesAreOneCommand() {
        // zsh puts a backslash before every line break that belongs to a command, and a space after one that was typed at its very end.
        #expect(lines("for i in 1 2\\\ndo echo $i\\\ndone\nls\n") == ["for i in 1 2\ndo echo $i\ndone", "ls"])
        #expect(lines("curl a \\\\\n  -H b \\\\\n  -d c\nls\n") == ["curl a \\\n  -H b \\\n  -d c", "ls"])
        #expect(lines("echo ends with \\ \nls\n") == ["echo ends with \\ ", "ls"])
    }
    @Test func linesThatGoOnBecomeOne() {
        var log = CommandLog(); let now = Date()
        log.add("curl a \\\n    -H b\\\n -d c", place: "", folder: nil, at: now)
        log.add("for i in 1 2\ndo echo $i\ndone", place: "", folder: nil, at: now)
        log.add("cp one \\", place: "", folder: nil, at: now)
        #expect(log.begins(with: "c", place: "", folder: nil, now: now) == ["curl a -H b -d c"], "an unfinished line is nothing to suggest")
        #expect(log.begins(with: "for", place: "", folder: nil, now: now).isEmpty)
    }
    @Test func lettersOutsideEnglish() {
        // zsh writes some bytes as 0x83 and the byte with one bit turned.
        var zsh = Data("echo ".utf8); for b in Array("à la carte …".utf8) { if b >= 0x83, b <= 0xa2 { zsh += [0x83, b ^ 0x20] } else { zsh.append(b) } }
        #expect(shellHistory(zsh).map(\.command) == ["echo à la carte …"])
        #expect(lines("echo ネット à\n") == ["echo ネット à"], "bash writes them as they are")
    }
}
