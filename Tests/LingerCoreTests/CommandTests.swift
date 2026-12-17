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
