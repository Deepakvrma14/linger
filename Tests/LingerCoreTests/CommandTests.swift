import Foundation
import Testing
@testable import LingerCore

@Suite struct CommandTests {
    @Test func keepsWhatWasPrintedWhenSomethingGoesOnInTheBackground() {
        let start = Date(), r = Command.run("/bin/sh", ["-c", "echo hello; echo oops >&2; sleep 4 & exit 3"])
        #expect(r.output == "hello\n" && r.errors == "oops\n" && r.status == 3)
        #expect(Date().timeIntervalSince(start) < 2, "nobody waits for the background")
    }
    @Test func needsNoFreeThreads() {
        // Everything the Mac gives an app for work in the background is taken for a while.
        let free = DispatchSemaphore(value: 0)
        for _ in 0..<200 { DispatchQueue.global().async { free.wait() } }
        defer { for _ in 0..<200 { free.signal() } }
        #expect(Command.run("/bin/echo", ["still here"]).output == "still here\n")
    }
    @Test func takesAndGivesALotAtOnce() {
        let much = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 % 94 + 32) })
        let r = Command.run("/bin/cat", [], input: much)
        #expect(r.worked && Data(r.output.utf8) == much)
        #expect(Command.run("/usr/bin/true", [], input: much).worked, "a program may ignore what it's given")
    }
    @Test func doesNotWaitForever() {
        let start = Date(), r = Command.run("/bin/sh", ["-c", "echo first; trap '' TERM; while :; do sleep 0.1; done"], seconds: 0.4)
        #expect(!r.worked && r.output == "first\n"); #expect(Date().timeIntervalSince(start) < 3)
    }
    @Test func usesWhatItIsTold() {
        let r = Command.run("/bin/sh", ["-c", "pwd -P; echo \"$ONLY|$HOME\"; cat"], environment: ["ONLY": "this"], folder: "/usr/bin")
        #expect(r.output == "/usr/bin\nthis|\n", "\(r)")
        #expect(Command.run("/nowhere/at/all", []).status == 127 && Command.run("/bin/ls", [], folder: "/nowhere").status == 127)
        #expect(Command.run("/bin/sh", ["-c", "kill -9 $$"]).status == 137)
    }
    @Test func givesNoneOfItsOwnFilesAway() throws {
        // A high number, because shells use the one after 9 themselves.
        let low = open("/etc/hosts", O_RDONLY), f = fcntl(low, F_DUPFD, 240); defer { close(low); close(f) }
        #expect(Command.run("/bin/sh", ["-c", "for i in 3 4 5 6 7 8 9 \(f); do { true <&$i; } 2>/dev/null && echo $i; done; true"]).output == "")
    }
}

/// A program that goes on, with lines going both ways.
struct ConversationTests {
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock(); private var _lines: [String] = [], _hasEnded = false
        var lines: [String] { lock.withLock { _lines } }; var hasEnded: Bool { lock.withLock { _hasEnded } }
        func add(_ line: String) { lock.withLock { _lines.append(line) } }; func end() { lock.withLock { _hasEnded = true } }
        func wait(_ what: () -> Bool) -> Bool { for _ in 0..<500 { if what() { return true }; usleep(10_000) }; return what() }
    }
    private func talk(_ script: String, _ heard: Heard) -> Command.Conversation? { Command.Conversation("/bin/sh", ["-c", script], onLine: { line, _ in heard.add(line) }, onEnd: { heard.end() }) }

    @Test func goesBackAndForth() throws {
        let h = Heard(), t = try #require(talk("while read -r x; do echo \"got $x\"; echo no >&2; done; echo bye", h))
        t.say("1"); #expect(h.wait { h.lines == ["got 1"] }); t.say("two words"); #expect(h.wait { h.lines == ["got 1", "got two words"] } && !h.hasEnded)
        t.end(); #expect(h.wait { h.hasEnded }); t.say("3"); t.end(); #expect(!h.lines.contains("got 3"))
    }
    @Test func noticesWhenTheOtherSideEnds() throws {
        let h = Heard(), t = try #require(talk("read -r x; echo last; printf 'no line end'", h)); t.say("a"); #expect(h.wait { h.hasEnded } && h.lines == ["last"], "\(h.lines)"); for _ in 0..<50 { t.say("into nothing") }; t.end()
        #expect(Command.Conversation("/no/such/program", [], onLine: { _, _ in }, onEnd: {}) == nil)
    }
    @Test func endsOneThatDoesntListen() throws { let h = Heard(), t = try #require(talk("trap '' TERM; exec sleep 60", h)); usleep(100_000); t.end(); #expect(h.wait { h.hasEnded }) }
    @Test func isOverWhenNobodyHoldsIt() throws { let h = Heard(); do { _ = try #require(talk("while read -r x; do :; done", h)) }; #expect(h.wait { h.hasEnded }) }
    @Test func alsoNoticesOneThatEndsAtOnce() throws { for _ in 0..<20 { let h = Heard(), one = Command.Conversation("/usr/bin/true", [], onLine: { _, _ in }, onEnd: { h.end() }), t = try #require(one); #expect(h.wait { h.hasEnded }); t.say("x") } }
    /// About one time in a thousand, the Mac tells of an end before the program can be collected. With `LINGER_MANY=20000`, that is sure to happen.
    @Test func noticesTheEndOfEachOfMany() throws {
        for round in 0..<max(1, (Int(ProcessInfo.processInfo.environment["LINGER_MANY"] ?? "") ?? 200) / 50) {
            let all = try (0..<50).map { _ in let h = Heard(); let one = Command.Conversation("/usr/bin/true", [], onLine: { _, _ in }, onEnd: { h.end() }); return (h, try #require(one)) }, isOver = all[0].0.wait { all.allSatisfy(\.0.hasEnded) }
            #expect(isOver, "\(all.count { !$0.0.hasEnded }) of 50, in round \(round)"); if !isOver { break }
        }
    }
    /// Only so much of it is kept, and one more piece can come in before a line ends.
    @Test func aFloodDoesNoHarm() throws { let h = Heard(), t = try #require(talk("head -c 3000000 /dev/zero | tr '\\0' x; echo; echo after; read -r x", h)); #expect(h.wait { h.lines.last == "after" } && h.lines.allSatisfy { $0.utf8.count <= 2 * 65536 }, "\(h.lines.map(\.count))"); t.end() }
}
