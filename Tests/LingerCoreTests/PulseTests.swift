import LingerCore
import Testing

struct PulseTests {
    private func after(_ lines: [String], took: Double = 0.05) -> Pulse { var p = Pulse(); for l in lines { _ = p.heard(l, after: took) }; return p }

    @Test func saysNothingWhileAllIsWell() {
        #expect(after(["1 0.00 0.00 0.00", "2 12.10 31.00 0.30"]).trouble == nil)
        // Ten minutes of ordinary work on a machine with a database: half of the time below 4, and once up to this.
        var p = Pulse(); #expect(p.heard("1 28.90 11.50 0.20", after: 0.04) == nil); #expect(p.heard("2 33.00 11.50 0.20", after: 0.04) == nil && p.trouble == nil)
        #expect(after(["1", "2", "3"]).trouble == nil, "a machine that can't tell")
        #expect(after(["", "x y z", "1 a b c", "who", "who grep", "Welcome to dev 99 99 99", "1 -50 nan inf"]).trouble == nil, "and what isn't an answer")
    }
    /// The numbers of the first time this was needed: a search by Claude read the whole disk for a minute and a half.
    @Test func tellsWhoKeepsTheDiskBusy() {
        var p = Pulse()
        #expect(p.heard("1 45.26 1.77 0.36", after: 0.05) == "who disk" && p.trouble == nil, "first it asks who it is")
        #expect(p.heard("who claude/grep", after: 1.2) == nil && p.trouble == .busy(.disk, by: "Claude’s grep"))
        #expect(p.heard("2 27.84 0.50 0.00", after: 0.05) == nil && p.trouble == .busy(.disk, by: "Claude’s grep"), "it doesn't come and go")
        #expect(p.heard("3 18.87 3.00 0.00", after: 0.05) == nil && p.trouble == nil, "it is over, although the database there goes on")
        #expect(p.heard("4 21.58 0.50 0.00", after: 0.05) == nil && p.trouble == nil)
    }
    @Test func asksAgainBecauseItMayBeSomeoneElseByThen() {
        var p = Pulse(); _ = p.heard("1 90 0 0", after: 0.05); _ = p.heard("who /grep", after: 1)
        var asked: [String?] = []; for i in 2...9 { asked.append(p.heard("\(i) 90 0 0", after: 0.05)); if asked.last! != nil { _ = p.heard("who /tar", after: 1) } }
        #expect(asked.compactMap { $0 }.count == 2 && asked.prefix(2).allSatisfy { $0 == nil } && p.trouble == .busy(.disk, by: "tar"), "\(asked)")
    }
    @Test func namesPrograms() {
        func name(_ who: String) -> String? { var p = Pulse(); _ = p.heard("1 90 0 0", after: 0.05); _ = p.heard("who " + who, after: 1); if case .busy(.disk, let by)? = p.trouble { return by }; return "nothing" }
        #expect(name("/postgres") == "postgres" && name("/Web Content") == "Web Content" && name("/") == nil && name("claude/") == nil)
        #expect(name("claude/claude") == "Claude" && name("claude/2.1.351") == "Claude" && name("/2.1.351") == "2.1.351", "Claude's program is called like its version")
        #expect(name("/MainThread") == "node" && name("claude/MainThread") == "Claude")
        #expect(name("/\u{1b}[31mred") == "red" && name("/" + String(repeating: "x", count: 99)).map { $0.count <= 40 } == true, "a name from over there does no harm here")
    }
    @Test func knowsTheOtherCauses() {
        var p = Pulse(); #expect(p.heard("1 0 72.0 0", after: 0.05) == "who processor"); _ = p.heard("who /node", after: 1); #expect(p.trouble == .busy(.processor, by: "node"))
        #expect(p.heard("2 40 72.0 0", after: 0.05) == "who disk", "the disk says more than the processor"); #expect(p.trouble == .busy(.processor, by: "node"), "until it is known who"); _ = p.heard("who /tar", after: 1); #expect(p.trouble == .busy(.disk, by: "tar"))
        #expect(p.heard("3 40 72.0 12", after: 0.05) == "who memory", "without memory, everything else is busy too"); _ = p.heard("who /java", after: 1); #expect(p.trouble == .busy(.memory, by: "java"))
        #expect(p.heard("4 1 2 0", after: 0.05) == nil && p.trouble == nil)
    }
    @Test func tellsASlowConnectionFromASlowMachine() {
        var p = Pulse(); _ = p.heard("1 0 0 0", after: 0.05); _ = p.heard("2 0 0 0", after: 2); #expect(p.trouble == nil, "one slow answer is nothing")
        _ = p.heard("3 0 0 0", after: 0.82); #expect(p.trouble == .far(820)); _ = p.heard("4 0 0 0", after: 0.9); #expect(p.trouble == .far(900))
        _ = p.heard("5 0 0 0", after: 0.05); _ = p.heard("6 0 0 0", after: 0.05); #expect(p.trouble == nil)
        // A machine that has no time to answer is not far away.
        p = Pulse(); for i in 1...3 { _ = p.heard("\(i) 0 95 0", after: 1.5); _ = p.heard("who /cc1", after: 2) }; #expect(p.trouble == .busy(.processor, by: "cc1"))
    }
    @Test func saysWhenNothingComesBack() {
        var p = Pulse(); p.waits(2); #expect(p.trouble == nil); p.waits(6); #expect(p.trouble == .silent)
        _ = p.heard("1 0 0 0", after: 7); #expect(p.trouble == nil, "it was only a moment")
        _ = p.heard("2 90 0 0", after: 0.05); p.waits(9); #expect(p.trouble == .silent); _ = p.heard("who /tar", after: 11); #expect(p.trouble == .busy(.disk, by: "tar"), "finding out who it is took long, because it is busy")
    }
    @Test func speaksPlainly() {
        func words(_ t: Pulse.Trouble) -> String { t.words }
        #expect(words(.busy(.disk, by: "Claude’s grep")) == "Slow: Claude’s grep keeps the disk busy" && words(.busy(.disk, by: nil)) == "Slow: the disk is busy")
        #expect(words(.busy(.processor, by: "node")) == "Slow: node keeps the CPU busy" && words(.busy(.memory, by: "java")) == "Slow: memory is nearly full")
        #expect(words(.far(820)) == "Slow connection, 820 ms" && words(.far(1840)) == "Slow connection, 1.8 s" && words(.silent) == "No answer right now")
        #expect([.busy(.disk, by: "grep"), .busy(.processor, by: nil), .busy(.memory, by: "java"), .far(820), .silent].map(\Pulse.Trouble.short) == ["Disk busy", "CPU busy", "Memory full", "820 ms", "No answer"], "where there is little room")
        #expect(Pulse.Trouble.busy(.memory, by: "java").more(on: "dev").contains("java") && Pulse.Trouble.silent.more(on: "dev").contains("dev"))
    }
}
