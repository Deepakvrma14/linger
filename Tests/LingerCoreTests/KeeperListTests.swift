import Foundation
import Testing
@testable import LingerCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct KeeperListTests {
    @Test func readsTheList() {
        let text = "\r  name=abcd2345\tpid=81152\tclients=0\tcreated=1797450610\tcwd=file://Mac.local/Users/me/my%20code\r\n  name=k2\tpid=9\tclients=2\tcreated=1\tcmd=/bin/sh -c 'a=b'\tlinger=1\nno sessions found in /x\n"
        let all = Running.list(text)
        #expect(all.map(\.id) == ["abcd2345", "k2"])
        #expect(all[0].folder == "/Users/me/my code" && all[0].pid == 81152 && all[0].created == Date(timeIntervalSince1970: 1_797_450_610))
        #expect(all[1].folder == nil && all[1].viewers == 2)
    }

    @Test func terminalsAndWhatRunsAreBroughtTogether() {
        var w = Workspace()
        w.add(TerminalRecord(id: "here2345", place: .mac, created: start))
        w.add(TerminalRecord(id: "gone2345", place: .mac, created: start)); w.change("gone2345") { $0.command = "npx vite"; $0.activity = .running }
        w.add(TerminalRecord(id: "farr2345", place: .machine("dev"), created: start))
        w.quick = TerminalRecord(id: "qick2345", place: .mac)
        let found = w.bringTogether(with: [Running(id: "here2345", pid: 1), Running(id: "xtra2345", pid: 2, folder: "/srv"), Running(id: "not-ours", pid: 3), Running(id: "qick2345", pid: 4)], now: start)
        #expect(found == ["gone2345"], "only the Mac's own terminals can be missing here")
        #expect(w["xtra2345"]?.folder == "/srv", "a running terminal nobody remembered is shown again")
        #expect(w["not-ours"] == nil && !w.inOrder.contains { $0.id == "qick2345" })
        #expect(w["gone2345"]?.activity == .running, "what it did is remembered, so it can be offered again")
    }
}
