import Foundation
import Testing
@testable import LingerCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func around(_ change: (inout Surroundings) -> Void = { _ in }) -> Surroundings {
    let folders: [String: [String]] = [
        "/u/shop": [".git/", "My Notes/", "README.md", "package.json", "scripts/", "src/", ".env"], "/u/shop/src": ["components/", "core.ts", "main.ts"], "/u": ["shop/", "site/", "Downloads/"], "/u/site": [],
    ]
    var s = Surroundings(place: "mac", folder: "/u/shop", home: "/u")
    s.list = { path in folders[path]?.map { Surroundings.Item(name: $0.hasSuffix("/") ? String($0.dropLast()) : $0, isFolder: $0.hasSuffix("/")) } }
    s.branches = ["main", "develop", "feature/login", "fix/logout"]
    s.scripts = [("dev", "vite"), ("build", "vite build"), ("test", "vitest")]
    s.machines = ["warehouse-dev", "reports-dev", "reports-demo"]
    s.services = ["shop-backend", "nginx"]
    s.commands = ["git", "ls", "npm", "zprint", "mything"]
    change(&s)
    return s
}

private func suggest(_ typed: String, _ lines: [(String, String?)] = [], _ surroundings: Surroundings = around()) -> Suggestions {
    var log = CommandLog()
    for (i, line) in lines.enumerated() { log.add(line.0, place: "mac", folder: line.1, at: now - Double(lines.count - i) * 60) }
    return Suggester(log: log, around: surroundings, now: now).suggest(typed)
}
private func titles(_ s: Suggestions) -> [String] { s.list.map(\.title) }

@Suite struct GreyTextTests {
    @Test func goesOnWithWhatWasRunBefore() {
        #expect(suggest("npm", [("npm run dev", "/u/shop")]).ghost == " run dev" && suggest("npm r", [("npm run dev", "/u/shop")]).ghost == "un dev")
    }
    @Test func finishesCommandNames() {
        #expect(suggest("cle").ghost == "ar" && suggest("zpr").ghost == "int" && suggest("c").ghost == "", "one letter is too little to go by")
    }
    @Test func nothingForNothing() { #expect(suggest("", [("ls", "/u/shop")]) == Suggestions() && suggest("ls") == Suggestions() && suggest("echo hello ") == Suggestions()) }
    @Test func doesNotOfferWhatCannotWorkHere() {
        let elsewhere = [("cd old", "/u/site"), ("git checkout gone", "/u/site"), ("cat notes.txt", "/u/site"), ("npm run deploy", "/u/site"), ("ssh reports-de", "/u/site")]
        #expect(suggest("cd o", elsewhere).ghost == "" && suggest("git checkout g", elsewhere).ghost == "" && suggest("cat n", elsewhere).ghost == "" && suggest("npm run d", elsewhere).ghost == "ev")
        #expect(suggest("ssh reports-d", elsewhere).ghost == "ev", "a name with a slip in it is not offered again")
        #expect(suggest("cd", [("cd ~/site", "/u/site")]).ghost == " ~/site", "but this works from anywhere")
    }
    @Test func aNewNameIsOnlyOfferedWhereItIsNew() {
        let made = [("git checkout -b pci-dss", "/u/site"), ("git checkout -b develop", "/u/site"), ("git checkout -b mine", "/u/shop")]
        let s = suggest("git checkout -b ", made)
        #expect(s.ghost == "pci-dss" && s.list.isEmpty, "the same branch in the next project, but not twice in one: \(s)")
    }
    @Test func slipsFromLongAgoAreNotRepeated() {
        #expect(suggest("claude --r", [("claude --reusme", nil), ("claude --reusme", nil)]).ghost == "esume" && suggest("lc", [("lcear", nil)]).ghost == "")
    }
}

@Suite struct ListTests {
    @Test func firstWordsStayQuiet() { #expect(suggest("npm", [("npm run dev", "/u/shop"), ("npm test", "/u/shop")]).list.isEmpty) }
    @Test func saysWhatCanFollowAndWhatItDoes() {
        let s = suggest("git ", [("git pull", nil), ("git pull", nil), ("git push", nil)])
        #expect(s.ghost == "pull" && titles(s).prefix(2) == ["push", "status"] && s.list.first?.detail == "Send your commits" && s.list.count == Suggester.most)
        #expect(suggest("git che").ghost == "ckout" && titles(suggest("git che")) == ["cherry-pick"], "the grey one isn't listed again")
    }
    @Test func chatsHaveNamesInsteadOfNumbers() {
        let a = "8f5e381a-8b8b-491c-a655-b0cb8ae70d92", b = "9ded0512-0772-499c-a6bb-e62fd0b38167", here = around { $0.chats = [.init(id: a, title: "Fix login redirect", detail: "2h ago"), .init(id: b, title: "Trust page", detail: "3d ago")] }
        let s = suggest("claude --resume ", [("claude --resume \(b)", "/u/shop")], here)
        #expect(s.ghost == "" && s.list == [Suggestion(kind: .chat, title: "Fix login redirect", detail: "2h ago", line: "claude --resume " + a), Suggestion(kind: .chat, title: "Trust page", detail: "3d ago", line: "claude --resume " + b)])
        #expect(suggest("claude --resume tru", [], here).list.map(\.line) == ["claude --resume " + b] && suggest("claude -r 9d", [], here).list.map(\.line) == ["claude -r " + b])
        #expect(suggest("claude --res", [("claude --resume \(b)", "/u/shop")], here) == Suggestions(ghost: "ume"), "a long number says nothing")
    }
    @Test func branches() {
        #expect(titles(suggest("git checkout ")) == ["main", "develop", "feature/login", "fix/logout"])
        let part = suggest("git checkout log")
        #expect(part.ghost == "" && titles(part) == ["feature/login", "fix/logout"] && part.list[0].line == "git checkout feature/login")
    }
    @Test func machines() {
        #expect(titles(suggest("ssh ")) == ["warehouse-dev", "reports-dev", "reports-demo"])
        #expect(suggest("ssh rep").ghost == "orts-dev" && titles(suggest("ssh rep")) == ["reports-demo"])
        #expect(titles(suggest("ssh warehosue")) == ["warehouse-dev"] && suggest("ssh warehosue").list[0].line == "ssh warehouse-dev")
    }
    @Test func foldersAndFiles() {
        #expect(titles(suggest("cd ")) == ["My Notes/", "scripts/", "src/"])
        #expect(suggest("cd ", [("cd src/", "/u/shop")]).ghost == "src/" && titles(suggest("cd ", [("cd src/", "/u/shop")])) == ["My Notes/", "scripts/"])
        #expect(titles(suggest("cd ", [("cd src/", "/u/shop"), ("cd ~/site", "/u/shop")])) == ["src/", "My Notes/", "scripts/"], "used ones first")
        #expect(suggest("cd s").ghost == "cripts/" && titles(suggest("cd s")) == ["src/"])
        #expect(suggest("cd src/c").ghost == "omponents/" && suggest("cd src/c").list.isEmpty && suggest("cat src/c").ghost == "omponents/" && titles(suggest("cat src/c")) == ["core.ts"])
        #expect(suggest("cat R").ghost == "EADME.md" && suggest("cat .e").ghost == "nv" && suggest("cat ").list.isEmpty)
        #expect(suggest("cd ~/D").ghost == "ownloads/" && suggest("cd ../si").ghost == "te/" && suggest("cd /u/sh").ghost == "op/")
        #expect(suggest("make > R").ghost == "EADME.md")
    }
    @Test func spacesInNames() {
        #expect(suggest("cd My").ghost == "\\ Notes/" && suggest("cd My\\ N").ghost == "otes/" && suggest("cd 'My").ghost == " Notes/")
    }
    @Test func aNameFromAFolderCanNeverPressAKey() {
        // ⌃U empties the line and ⌃O runs it. A file can be called like that, and taking the suggestion would type it.
        let nasty = around { $0.list = { _ in ["notes\u{15}make\u{f}", "notes\u{1b}[A", "notes\u{7f}", "notes\u{9b}x", "notes.md"].map { Surroundings.Item(name: $0, isFolder: false) } } }
        #expect(titles(suggest("cat n", [], nasty)).isEmpty && suggest("cat n", [], nasty).ghost == "otes.md" && suggest("cat 'n", [], nasty).ghost == "otes.md")
        let others = around { $0.branches = ["x\u{15}y"]; $0.scripts = [("x\u{f}y", "")]; $0.services = ["x\u{1}y"]; $0.machines = ["x\u{3}y"]; $0.chats = [.init(id: "x\u{f}", title: "t", detail: "")] }
        for typed in ["git checkout ", "npm run ", "systemctl restart ", "ssh ", "claude --resume "] { #expect(suggest(typed, [], others) == Suggestions(), "\(typed)") }
    }
    @Test func namesFromElsewhereAreQuoted() {
        // All of these are allowed in the name of a branch, and a branch can come from anybody.
        let here = around { $0.branches = ["x;make", "fix/$(id)", "it's", "a&b"]; $0.scripts = [("test && rm x", "")] }
        #expect(suggest("git checkout ", [], here).list.map(\.line) == ["git checkout x\\;make", "git checkout fix/\\$\\(id\\)", "git checkout it\\'s", "git checkout a\\&b"] && titles(suggest("git checkout ", [], here))[0] == "x;make")
        #expect(suggest("npm run ", [], here).list.map(\.line) == ["npm run test\\ \\&\\&\\ rm\\ x"])
        #expect(suggest("git checkout 'x", [], here).ghost == ";make" && suggest("git checkout x\\;m", [], here).ghost == "ake")
        #expect(suggest("git checkout feature/l").ghost == "ogin" && suggest("git checkout 'feature/l").ghost == "ogin", "ordinary names stay as they are")
    }
    @Test func scriptsAndServices() {
        let s = suggest("npm run ")
        #expect(titles(s) == ["dev", "build", "test"] && s.list[1].detail == "vite build")
        #expect(suggest("sudo systemctl restart s").ghost == "hop-backend" && suggest("sudo service shop-backend r").ghost == "estart")
        #expect(titles(suggest("journalctl -u ")) == ["shop-backend", "nginx"])
    }
    @Test func options() {
        let s = suggest("claude --", [("claude --resume", nil)])
        #expect(s.ghost == "resume" && !titles(s).contains("--resume") && titles(s).contains("--continue"))
        #expect(suggest("git push --f").ghost == "orce-with-lease" && suggest("ls --zzz") == Suggestions())
    }
    @Test func slips() {
        let s = suggest("lcear")
        #expect(s.ghost == "" && s.list == [Suggestion(kind: .fix, title: "clear", detail: "Did you mean this?", line: "clear")])
        #expect(suggest("claude --reusme").list.first?.line == "claude --resume" && suggest("git stauts").list.first?.line == "git status" && suggest("gti").list.first?.line == "git")
        #expect(suggest("cd..").list.first?.line == "cd ..")
        #expect(suggest("mything").list.isEmpty && suggest("git").list.isEmpty, "real commands are left alone")
    }
    @Test func textInsideQuotesIsLeftAlone() { #expect(suggest("git commit -m \"fix s").list.isEmpty && suggest("git commit -m \"fix s").ghost == "") }
    @Test func notKnownYet() { #expect(suggest("cd nowhere/x", [], around { $0.list = { _ in nil } }) == Suggestions()) }
    @Test func earlierLinesJoinTheList() {
        let s = suggest("git com", [("git commit -m 'Fix login'", "/u/shop"), ("git commit -m 'Add search'", "/u/shop"), ("git commit --amend", "/u/shop")])
        #expect(titles(suggest("git checkout ", [("git checkout main", "/u/shop"), ("git checkout develop", "/u/shop")])) == ["main", "feature/login", "fix/logout"], "but not when there is enough to choose from")
        #expect(s.ghost == "mit --amend" && titles(s) == ["git commit -m 'Add search'", "git commit -m 'Fix login'"] && s.list[0].kind == .before)
    }
}

@Suite struct CorrectionTests {
    private let s = Suggester(log: CommandLog(), around: around(), now: now)
    @Test func offersTheRightLineAfterASlip() {
        #expect(s.corrected("lcear") == "clear" && s.corrected("git pul") == "git pull" && s.corrected("claude --reusme") == "claude --resume" && s.corrected("sudo systemctl restrat nginx") == "sudo systemctl restart nginx")
        #expect(s.corrected("npm run biuld") == "npm run build" && s.corrected("git checkout develpo") == "git checkout develop")
    }
    @Test func leavesEverythingElseAlone() {
        for line in ["ls -la", "make foo", "mything x", "git status", "cat nothere", "a | lcear", "", "git checkout -b login2", "./lcear"] { #expect(s.corrected(line) == nil, "\(line)") }
    }
}

@Suite struct TakingTests {
    @Test func typesOnlyWhatIsMissing() {
        #expect(keystrokes(from: "git che", to: "git checkout") == "ckout" && keystrokes(from: "ssh warehosue", to: "ssh warehouse-dev") == String(repeating: "\u{7f}", count: 3) + "use-dev" && keystrokes(from: "a", to: "a") == "")
    }
    @Test func oneWordAtATime() {
        #expect(firstWord(of: "un dev --host") == "un" && firstWord(of: " run dev") == " run" && firstWord(of: "omponents/ui/x") == "omponents/" && firstWord(of: "") == "")
    }
    @Test func isQuick() {
        var log = CommandLog(); for i in 0..<CommandLog.most { log.add("git commit -m 'number \(i)'", place: "mac", folder: "/u/shop", at: now) }
        let s = Suggester(log: log, around: around(), now: now), start = ContinuousClock.now
        for _ in 1...10 { _ = s.suggest("git commit -m 'n") }
        #expect(ContinuousClock.now - start < .milliseconds(900), "in an unoptimised build, ten times over the fullest list there can be")
    }
}
