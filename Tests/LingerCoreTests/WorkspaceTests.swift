import Foundation
import Testing
@testable import LingerCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let home = "/Users/me"

@Suite struct NameTests {
    private func record(_ place: Place = .mac, _ change: (inout TerminalRecord) -> Void = { _ in }) -> TerminalRecord {
        var r = TerminalRecord(id: "a", place: place, created: start); change(&r); return r
    }

    @Test func ownNameWins() {
        let r = record { $0.ownName = "Billing"; $0.topic = "Fix login"; $0.command = "claude"; $0.folder = home + "/Code/shop" }
        #expect(r.name(home: home) == "Billing")
    }

    @Test func aChatIsNamedByItsTopicThenItsFolder() {
        var r = record { $0.command = "claude --resume"; $0.folder = home + "/Code/shop"; $0.activity = .working(nil) }
        #expect(r.name(home: home) == "shop")
        r.topic = "Fix login redirect"
        #expect(r.name(home: home) == "Fix login redirect")
    }

    @Test func otherwiseTheFolderWhateverRunsThere() {
        #expect(record { $0.command = "npx vite --port 5173"; $0.activity = .running; $0.folder = home + "/Code/shop" }.name(home: home) == "shop", "names stay put, so they can be learned")
        #expect(record { $0.folder = home + "/Code/shop" }.name(home: home) == "shop")
        #expect(record { $0.folder = home }.name(home: home) == "Home")
        #expect(record().name(home: home) == "Home")
        #expect(record(.machine("warehouse-dev")).name(home: home) == "warehouse-dev")
        #expect(record(.machine("warehouse-dev")) { $0.folder = "/home/ubuntu/shop-backend-go" }.name(home: home) == "shop-backend-go")
        #expect(record(.machine("warehouse-dev")) { $0.folder = "/home/ubuntu"; $0.remoteHome = "/home/ubuntu" }.name(home: home) == "warehouse-dev")
        #expect(record(.machine("db")) { $0.folder = "/" }.name(home: home) == "db")
        #expect(record(.databases) { $0.database = "prod" }.name(home: home) == "prod")
    }

    @Test func secondLineSaysWhatIsGoingOn() {
        func line(_ activity: Activity, _ change: (inout TerminalRecord) -> Void = { _ in }) -> String {
            record { $0.ownName = "Billing"; $0.activity = activity; $0.since = start; $0.folder = home + "/Code/shop"; change(&$0) }.sentence(now: start + 180, home: home)
        }
        #expect(line(.atPrompt) == "~/Code/shop")
        #expect(line(.running) { $0.command = "npx vite" } == "npx vite, 3m")
        #expect(line(.running) { $0.command = "npx vite"; $0.since = start + 178 } == "npx vite")
        #expect(line(.done("2m 48s")) { $0.command = "npm test" } == "done 3m ago: npm test")
        #expect(line(.failed("code 2")) { $0.command = "npm test" } == "failed 3m ago: npm test")
        #expect(line(.working("Editing auth.ts")) == "shop: Editing auth.ts")
        #expect(line(.working(nil)) == "shop: working for 3m")
        #expect(line(.needsYou(Question(kind: .question, text: "Tea or coffee?"))) == "asks: Tea or coffee?")
        #expect(line(.needsYou(Question(kind: .permission, text: "Run npm install"))) == "asks: Run npm install")
        #expect(line(.done(nil)) == "shop: done 3m ago")
        #expect(line(.chatReady) == "shop: ready")
        #expect(line(.ended) == "shop: ended")
    }

    @Test func inAChatWithoutATopicTheFolderIsNotSaidTwice() {
        let r = record { $0.command = "claude"; $0.activity = .working("Reading files"); $0.folder = home + "/Code/shop"; $0.since = start }
        #expect(r.sentence(now: start, home: home) == "Reading files")
        #expect(record { $0.command = "claude"; $0.activity = .chatReady; $0.folder = home + "/Code/shop" }.sentence(now: start, home: home) == "Claude is ready")
    }
    /// Over a slow line the first connection takes some seconds, and the terminal is empty meanwhile.
    @Test func aMachineIsConnectedOnlyOnceItHasAnswered() {
        var t = TerminalRecord(id: "a", place: .machine("vm"))
        #expect(t.sentence(now: start, home: home) == "connecting…")
        t.wasConnected = true
        #expect(t.sentence(now: start, home: home) == "connected")
    }

    @Test func newsSaysWhatEndedAndWhere() {
        func news(_ activity: Activity, _ change: (inout TerminalRecord) -> Void) -> String { let n = record { $0.activity = activity; change(&$0) }.news(name: "shop"); return n.who + "|" + n.what }
        #expect(news(.done(nil)) { $0.command = "claude" } == "shop|is done")
        #expect(news(.done("2m 48s")) { $0.command = "npm test" } == "npm test|is done in shop, took 2m 48s")
        #expect(news(.failed("code 2")) { $0.command = "npm test" } == "npm test|failed in shop, code 2")
        #expect(news(.done("1m")) { _ in } == "shop|is done")
    }
}

@Suite struct WorkspaceTests {
    private func workspace(_ places: Place...) -> Workspace {
        var w = Workspace()
        for (i, p) in places.enumerated() { w.add(TerminalRecord(id: "t\(i)", place: p, created: start + Double(i))) }
        return w
    }

    @Test func groupsByPlaceInASteadyOrder() {
        let w = workspace(.machine("b"), .mac, .machine("a"), .databases, .machine("b"), .mac)
        #expect(w.groups.map(\.place) == [.mac, .machine("b"), .machine("a"), .databases])
        #expect(w.groups.map { $0.terminals.map(\.id) } == [["t1", "t5"], ["t0", "t4"], ["t2"], ["t3"]])
        #expect(w.inOrder.map(\.id) == ["t1", "t5", "t0", "t4", "t2", "t3"])
    }

    @Test func movingStaysInsideTheGroup() {
        var w = workspace(.mac, .mac, .machine("a"), .mac)
        w.move("t3", before: "t0")
        #expect(w.groups[0].terminals.map(\.id) == ["t3", "t0", "t1"])
        w.move("t3", before: nil)
        #expect(w.groups[0].terminals.map(\.id) == ["t0", "t1", "t3"])
        w.move("t2", before: "t0")
        #expect(w.groups[1].terminals.map(\.id) == ["t2"], "a machine's terminal can't move to the Mac")
    }

    @Test func afterClosingTheNextOneIsShown() {
        var w = workspace(.mac, .mac, .mac, .machine("a"))
        #expect(w.close("t1", at: start) == "t2")
        #expect(w.close("t2", at: start) == "t0")
        #expect(w.close("t0", at: start) == "t3")
        #expect(w.close("t3", at: start) == nil)
        #expect(w.terminals.isEmpty)
    }

    @Test func theLastClosedOneComesBackFirst() {
        var w = workspace(.mac, .machine("a"))
        w.change("t0") { $0.folder = "/x"; $0.command = "npx vite"; $0.activity = .running; $0.chat = "c1" }
        _ = w.close("t0", at: start); _ = w.close("t1", at: start + 1)
        #expect(w.closed.map(\.record.id) == ["t1", "t0"])
        let back = w.takeLastClosed()
        #expect(back?.id == "t1" && w.closed.count == 1)
        for i in 0..<60 { w.add(TerminalRecord(id: "n\(i)", place: .mac, created: start)); _ = w.close("n\(i)", at: start) }
        #expect(w.closed.count == Workspace.closedLimit)
    }

    @Test func newIdsAreShortAndFresh() {
        let ids = Set((0..<500).map { _ in TerminalRecord.newID() })
        #expect(ids.count == 500 && ids.allSatisfy { $0.count == 8 && $0.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) } })
    }
}

@Suite struct WorkspaceStoreTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("linger-store-" + UUID().uuidString)
    private var store: JSONFile<Workspace> { JSONFile(folder.appendingPathComponent("terminals.json"), empty: Workspace()) }

    private var busy: Workspace {
        var w = Workspace()
        var a = TerminalRecord(id: "a", place: .machine("warehouse-dev"), created: start)
        a.ownName = "API"; a.folder = "/srv"; a.topic = "Fix"; a.chat = "c"; a.sshArguments = ["-p", "22"]
        a.activity = .needsYou(Question(kind: .question, text: "Tea?", options: [Answer(label: "Yes", keys: "1")])); a.isUnseen = true
        w.add(a); w.add(TerminalRecord(id: "b", place: .mac, created: start)); _ = w.close("b", at: start)
        w.selected = "a"
        return w
    }

    @Test func everythingIsThereAfterARestart() throws {
        try store.save(busy)
        #expect(store.load() == busy)
        let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600, "nobody else on this Mac can read it")
    }

    @Test(arguments: ["", "{", "[1,2]", "{\"format\":\"something\"}"]) func aDamagedFileIsKeptAside(_ text: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try text.write(to: store.file, atomically: true, encoding: .utf8)
        #expect(store.load() == Workspace())
        #expect(try String(contentsOf: folder.appendingPathComponent("terminals-damaged.json"), encoding: .utf8) == text)
    }

    @Test func oneUnreadableTerminalDoesNotCostTheOthers() throws {
        try store.save(busy)
        var text = try String(contentsOf: store.file, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"terminals\" : [", with: "\"terminals\" : [ {\"id\": 7}, {\"id\":\"x\",\"place\":{\"moon\":{}}}, ")
        try text.write(to: store.file, atomically: true, encoding: .utf8)
        #expect(store.load().terminals.map(\.id) == ["a"])
    }
}

@Suite struct NamesTests {
    private let home = "/Users/me"
    private func workspace(_ folders: [String], own: [Int: String] = [:]) -> Workspace {
        var w = Workspace()
        for (i, f) in folders.enumerated() { var t = TerminalRecord(id: "t\(i)", place: .mac, created: Date(timeIntervalSince1970: 0)); t.folder = f; t.ownName = own[i]; w.add(t) }
        return w
    }
    @Test func sameNamesGetNumbers() {
        #expect(workspace(["/Users/me/shop", "/Users/me/web", "/Users/me/shop", "/Users/me/old/shop"]).names(home: home) == ["t0": "shop", "t1": "web", "t2": "shop 2", "t3": "shop 3"])
    }
    @Test func aNameYouGaveIsNeverChanged() {
        #expect(workspace(["/Users/me/shop", "/Users/me/web"], own: [1: "shop"]).names(home: home) == ["t0": "shop 2", "t1": "shop"])
        #expect(workspace(["/a", "/b"], own: [0: "logs", 1: "logs"]).names(home: home) == ["t0": "logs", "t1": "logs"])
    }
    @Test func eachPlaceCountsForItself() {
        var w = workspace(["/Users/me/shop"]); var t = TerminalRecord(id: "m", place: .machine("dev"), created: Date()); t.folder = "/srv/shop"; w.add(t)
        #expect(w.names(home: home) == ["t0": "shop", "m": "shop"])
    }
    @Test func everythingAboutATerminalIsSaved() throws {
        var t = TerminalRecord(id: "a", place: .machine("vm"), created: Date(timeIntervalSince1970: 1000))
        t.sshArguments = ["-p", "2222"]; t.ownName = "n"; t.folder = "/f"; t.remoteHome = "/h"; t.branch = "b"; t.wasConnected = true; t.command = "c"; t.lastCommand = "l"; t.lastCommandEnded = Date(timeIntervalSince1970: 5)
        t.topic = "t"; t.inChat = true; t.chat = "x"; t.database = "d"; t.allowsChanges = true; t.port = 15000; t.linedUp = [LinedUp("m", isForClaude: true)]; t.draft = LinedUp("d", isForClaude: true); t.isCommandWhole = false; t.startedCareful = true; t.isKept = true; t.jobs = 2; t.activity = .running; t.since = Date(timeIntervalSince1970: 2000); t.isUnseen = true
        // Nothing may be left out here: a new field has to be set above and saved below.
        let blank = Mirror(reflecting: TerminalRecord(id: "a", place: .machine("vm"), created: t.created)).children.map { "\($0.value)" }
        let same = zip(Mirror(reflecting: t).children, blank).filter { "\($0.value)" == $1 }.compactMap(\.0.label)
        #expect(same == ["id", "place", "hasStatus", "created"], "Claude has to report again after a restart, so that one isn't saved")
        #expect(try JSONDecoder().decode(TerminalRecord.self, from: JSONEncoder().encode(t)) == t)
    }
}
