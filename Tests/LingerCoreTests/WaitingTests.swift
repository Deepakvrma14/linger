import Foundation
import Testing
@testable import LingerCore

private let users = Relation(id: 1, name: "users"), orders = Relation(id: 2, name: "orders")
private func column(_ name: String, required: Bool = false) -> Column { Column(number: 1, name: name, type: name == "id" ? "bigint" : "text", kind: name == "id" ? .number : .text, isRequired: required) }
private let facts = TableFacts(columns: [column("id", required: true), column("name"), column("plan"), column("note")], primaryKey: ["id"])
private func row(_ id: Int, name: String? = "Old", plan: String? = "free", note: String? = nil) -> [String: String?] { ["id": "\(id)", "name": name, "plan": plan, "note": note] }
private func line(_ id: Int, of t: Relation = users, _ r: [String: String?]? = nil) -> Waiting.Row { Waiting.Row(table: t, facts: facts, row: r ?? row(id)) }

private extension Waiting {
    mutating func set(_ id: Int, _ column: String, _ value: String?, of t: Relation = users, _ r: [String: String?]? = nil) { set([(line(id, of: t, r), column)], to: value) }
    /// "1.name=A 2.gone"
    var words: String { all.map { c in let id = (c.row["id"] ?? nil) ?? "?"; return c.kind == .gone ? "\(id).gone" : c.kind == .new ? "new" : c.values.map { "\(id).\($0.column)=\($0.value ?? "null")" }.joined(separator: " ") }.joined(separator: " ") }
    func base(_ id: Int, _ column: String) -> String? { all.first { $0.row["id"] == "\(id)" }?.row[column] ?? nil }
}

@Suite struct WaitingTests {
    @Test func oneStepBackIsOneThingSomeoneDid() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.set(2, "name", "C"); #expect(w.words == "1.name=A 1.plan=B 2.name=C" && w.count == 3)
        w.set([(line(1), "note"), (line(2), "note")], to: "both"); #expect(w.count == 5); #expect(w.takeBackLast() && w.words == "1.name=A 1.plan=B 2.name=C", "\(w.words)")
        w.set(1, "name", "A2"); w.takeBackLast(); #expect(w.words == "1.name=A 1.plan=B 2.name=C"); w.takeBackLast(); w.takeBackLast(); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
        w.set(1, "name", "A"); w.set(1, "name", "Old"); #expect(w.isEmpty, "as it was"); w.takeBackLast(); #expect(w.words == "1.name=A", "that was a step, too"); w.takeBackAll(); #expect(w.isEmpty && !w.takeBackLast())
        w.set(1, "name", "A"); w.set(1, "name", "A"); w.takeBackLast(); #expect(w.isEmpty, "the same again is no step")
    }
    @Test func onlyWhatIsOnScreenIsTakenBack() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "name", "B", of: orders); w.set(2, "name", "C"); #expect(w.canTakeBack(in: [1]) && !w.canTakeBack(in: [3]) && !w.takeBackLast(in: [3]) && w.count == 3)
        w.takeBackLast(in: [2]); #expect(w.words == "1.name=A 2.name=C" && !w.canTakeBack(in: [2])); w.set([(line(1), "note"), (line(5, of: orders), "note")], to: "both")
        w.takeBackLast(in: [1]); #expect(w.words == "1.name=A 2.name=C 5.note=both", "\(w.words)"); w.takeBackLast(in: [1]); #expect(w.words == "1.name=A 5.note=both"); w.takeBackLast(in: [2]); #expect(w.words == "1.name=A")
        w.set([(line(1), "note"), (line(5, of: orders), "note")], to: "both"); w.takeBackLast(in: [1, 2]); #expect(w.words == "1.name=A", "where both are on screen, it is one step")
    }
    @Test func aRowThatGoesTakesItsChangesAlongAndBringsThemBack() {
        var w = Waiting(); w.set(1, "name", "A"); w.remove([line(1), line(2)]); #expect(w.words == "1.gone 2.gone" && w.count == 2); w.set([(line(1), "name"), (line(3), "name")], to: nil); #expect(w.words == "1.gone 2.gone 3.name=null", "it isn't made to stay by that")
        w.takeBackLast(); w.keep([line(1)]); #expect(w.words == "1.name=A 2.gone", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.gone 2.gone"); w.takeBackLast(); #expect(w.words == "1.name=A")
        w.remove([line(1)]); w.remove([line(1)]); w.takeBackLast(); #expect(w.words == "1.name=A", "twice is once"); w.leave([(line(1), "name")]); #expect(w.isEmpty); w.takeBackLast(); #expect(w.words == "1.name=A")
    }
    @Test func aDeletionKnowsWhatWasOnScreen() {
        var w = Waiting(); w.set(1, "name", "A"); w.remove([line(1, row(1, name: "Theirs", plan: "gold"))]); #expect(w.base(1, "name") == "Old" && w.base(1, "plan") == "gold", "what was changed has to be as it was then, and the rest as it is now")
    }
    @Test func leavingAValueWorksWhateverIsThereByNow() {
        var w = Waiting(); w.set(1, "name", "A"); w.leave([(line(1, row(1, name: "Theirs")), "name")]); #expect(w.isEmpty, "\(w.words)")
    }

    // MARK: What has to come first

    private static let groups = Relation(id: 11, name: "groups"), people = Relation(id: 12, name: "people"), named = Index(name: "unique_name", columns: ["name"], isUnique: true, text: "")
    private static let groupFacts = TableFacts(columns: [column("id", required: true), column("name"), column("parent")], primaryKey: ["id"], links: [Link(name: "up", columns: ["parent"], table: 11, target: ["id"])], indexes: [named])
    private static let peopleFacts = TableFacts(columns: [column("id", required: true), column("name"), column("team")], primaryKey: ["id"], links: [Link(name: "in", columns: ["team"], table: 11, target: ["id"])])
    private static func group(_ id: Int, in parent: Int? = nil, name: String? = nil) -> Waiting.Row { Waiting.Row(table: groups, facts: groupFacts, row: ["id": "\(id)", "name": name, "parent": parent.map(String.init)]) }
    private static func person(_ id: Int, in team: Int?) -> Waiting.Row { Waiting.Row(table: people, facts: peopleFacts, row: ["id": "\(id)", "name": "P", "team": team.map(String.init)]) }

    @Test func whoeverNamesARowGoesBeforeIt() {
        var w = Waiting(); w.remove([Self.group(1), Self.group(3, in: 2), Self.group(2, in: 1), Self.group(4)]); #expect(w.words == "3.gone 2.gone 1.gone 4.gone", "\(w.words)"); #expect(w.sql.hasPrefix("delete from groups where id = 3;"), "the line says it like that, too")
        w.takeBackAll(); w.remove([Self.group(1)]); w.remove([Self.group(8)]); w.remove([Self.person(70, in: 1), Self.person(71, in: nil)]); #expect(w.words == "70.gone 1.gone 8.gone 71.gone", "also in another table, and later, \(w.words)"); w.takeBackLast(); #expect(w.words == "1.gone 8.gone"); w.takeBackLast(); #expect(w.words == "1.gone")
        w.set([(Self.person(70, in: 1), "name")], to: "X"); #expect(w.words == "1.gone 70.name=X"); w.set([(Self.person(70, in: 1), "team")], to: "4"); #expect(w.words == "70.name=X 70.team=4 1.gone", "it doesn't name that any more, \(w.words)")
        w.takeBackAll(); w.remove([Self.group(1, in: 2), Self.group(2, in: 1), Self.group(5, in: 5)]); #expect(w.count == 3 && Set(w.words.split(separator: " ")) == ["1.gone", "2.gone", "5.gone"], "there is no right order in a circle")
    }
    @Test func aValueIsFreeBeforeSomeoneElseGetsIt() {
        var w = Waiting(); w.set([(Self.group(5, name: "A"), "name")], to: "B"); w.remove([Self.group(6, name: "B")]); #expect(w.words == "6.gone 5.name=B", "\(w.words)"); w.keep([Self.group(6, name: "B")]); w.set([(Self.group(6, name: "B"), "name")], to: "C"); #expect(w.words == "6.name=C 5.name=B", "\(w.words)")
        w.takeBackAll(); w.set([(Self.group(5, name: nil), "name")], to: "B"); w.set([(Self.group(6, name: nil), "name")], to: "D"); #expect(w.words == "5.name=B 6.name=D"); w.set([(Self.group(7, name: "Z"), "parent")], to: "1"); #expect(w.words.hasSuffix("7.parent=1"))
        w.takeBackAll(); if let new = RowChange(Self.groups, Self.groupFacts, row: ["name": "B"], kind: .new) { w.add(new) }; w.remove([Self.group(6, name: "B")]); #expect(w.words == "6.gone new", "\(w.words)")
        w.takeBackAll(); w.set([(Self.group(5, name: "A"), "name")], to: "B"); w.set([(Self.group(6, name: "B"), "name")], to: "A"); #expect(w.count == 2, "that works in no order")
    }
    /// The line shows it, wherever it stands in there.
    @Test func theLatestChangeIsTheOneSomeoneJustMade() {
        var w = Waiting(); func latest() -> String? { w.latest.map { (w.sql as NSString).substring(with: $0) } }
        #expect(latest() == nil); w.set(1, "name", "Zoë 👩🏽‍🚀"); w.set(2, "name", "B"); #expect(latest() == w.all[1].sql); w.set(1, "plan", "C"); #expect(latest() == w.all[0].sql && latest()?.contains("'C'") == true, "\(latest() ?? "")"); w.takeBackLast(); #expect(latest() == w.all[1].sql)
        w.takeBackAll(); w.remove([Self.group(1)]); w.remove([Self.person(70, in: 1)]); #expect(latest() == "delete from people where id = 70" && w.sql.hasPrefix(latest()!), "\(latest() ?? "")"); w.takeBackLast(); #expect(latest() == "delete from groups where id = 1")
        w.takeBackAll(); w.set(1, "name", "A"); w.set(2, "name", "B"); w.set(2, "name", "Old"); #expect(latest() == w.all[0].sql && w.count == 1, "that one is as it was")
    }
    @Test func aLongChainIsQuick() {
        let n = 20_000, start = Date(); var w = Waiting(); w.remove((1...n).map { Self.group($0, in: $0 == 1 ? nil : $0 - 1) }); #expect(w.count == n && w.all.first?.row["id"] == "\(n)" && w.all.last?.row["id"] == "1"); #expect(Date().timeIntervalSince(start) < 5)
    }

    // MARK: Saving

    @Test func whatIsSavedDoesNotComeBack() {
        var w = Waiting(); w.set(1, "name", "X"); w.set(1, "name", "Y"); w.remove([line(2)]); w.keep([line(2)]); w.set(2, "note", "n"); w.saved(w.all, [row(1, name: "Y"), row(2, note: "n")], until: w.last); #expect(w.isEmpty && !w.takeBackLast(), "\(w.words)")
    }
    @Test func whatIsChangedWhileSavingGoesOnWaiting() {
        var w = Waiting(); w.set(1, "name", "A"); let wish = w.all, until = w.last; w.set(1, "plan", "B"); w.set(1, "name", "A2"); w.set(2, "note", "C"); #expect(w.still(wish).isEmpty, "that isn't what waits any more")
        w.saved(wish, [row(1, name: "A")], until: until); #expect(w.words == "1.name=A2 1.plan=B 2.note=C" && w.base(1, "name") == "A", "\(w.words)"); w.takeBackLast(); w.takeBackLast(); #expect(w.words == "1.plan=B", "\(w.words)"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
    }
    @Test func onlyWhatStillWaitsIsSaved() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.remove([line(2)]); let wish = w.all, until = w.last; w.set(1, "name", "A2"); w.keep([line(2)]); let now = w.still(wish); #expect(now.count == 1 && now[0].values.map(\.column) == ["plan"])
        w.saved(now, [row(1, plan: "B")], until: until); #expect(w.words == "1.name=A2", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.name=A2 2.gone", "keeping it was the last step, \(w.words)"); while w.takeBackLast() {}; #expect(w.isEmpty, "\(w.words)")
    }
    /// Someone else has changed the plan, and only the name is saved. What the server says about the plan mustn't be taken for what was there before.
    @Test func whatTheServerSaysAboutTheRestIsNotTakenForOld() {
        var w = Waiting(); w.set(1, "name", "A"); let wish = w.all, until = w.last; w.set(1, "plan", "Mine"); w.saved(wish, [row(1, name: "A", plan: "Theirs", note: "by a trigger")], until: until)
        #expect(w.words == "1.plan=Mine" && w.base(1, "plan") == "free" && w.base(1, "note") == "by a trigger"); w.remove([line(1, row(1, name: "A", plan: "Theirs", note: "by a trigger"))]); #expect(w.base(1, "plan") == "free", "\(String(describing: w.base(1, "plan")))")
    }
    @Test func aValueTheServerSpellsDifferentlyIsSavedAllTheSame() {
        var w = Waiting(); w.set(1, "name", "MINE"); let wish = w.all, until = w.last; w.set(1, "plan", "B"); w.saved(wish, [row(1, name: "mine")], until: until); #expect(w.words == "1.plan=B" && w.base(1, "name") == "mine", "\(w.words)")
    }
    @Test func aKeyCanBeChanged() {
        var w = Waiting(); w.set(1, "id", "7"); let wish = w.all, until = w.last; w.set(1, "plan", "B"); w.saved(wish, [row(7)], until: until); #expect(w.words == "7.plan=B", "\(w.words)"); w.set(7, "note", "n"); #expect(w.all.count == 1 && w.count == 2); w.takeBackLast(); w.takeBackLast(); #expect(w.isEmpty)
    }
    @Test func newRowsAreSavedOnce() {
        var w = Waiting(); let new = RowChange(users, facts, row: row(1), kind: .new)!; w.add(new); w.add(RowChange(users, facts, row: row(1), kind: .new)!); #expect(w.words == "new new"); let wish = [new]; w.saved(wish, [row(8)], until: w.last); #expect(w.words == "new"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
    }
    @Test func puttingBackLeavesWhatWaits() {
        var w = Waiting(); w.set(1, "name", "A2", row(1, name: "A")); w.set(1, "plan", "B", row(1, name: "A")); var back = RowChange(users, facts, row: row(1, name: "A"))!; back.set("name", to: "Old")
        w.saved([back], [row(1)], until: 0); #expect(w.words == "1.name=A2 1.plan=B" && w.base(1, "name") == "Old", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.name=A2"); w.takeBackLast(); #expect(w.isEmpty)
    }

    // MARK: What someone else has done

    @Test func oneStepBackLeavesTheirs() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(1, "plan", "B"); w.set(1, "note", "C"); w.meet(w.all[0], ["name": "Theirs"]); #expect(w.count == 3 && w.base(1, "name") == "Theirs")
        w.takeBackLast(); #expect(w.words == "1.plan=B 1.note=C", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.plan=B", "\(w.words)"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
        w.set(1, "name", "A"); w.set(1, "plan", "B"); w.meet(w.all[0], ["name": "Theirs", "plan": "gold"]); w.takeBackLast(); #expect(w.isEmpty, "both at once, as it was said"); w.set(1, "name", "A"); w.meet(w.all[0], ["name": "A"]); #expect(w.isEmpty, "they have had the same idea")
    }
    @Test func oneStepBackKeepsTheRowAfterAWarning() {
        var w = Waiting(); w.set(1, "name", "A"); w.remove([line(1)]); w.set(2, "name", "B"); w.meet(w.all[0], ["plan": "gold"]); #expect(w.words == "1.gone 2.name=B" && w.all[0].isSure && w.base(1, "plan") == "gold"); w.takeBackLast(); #expect(w.words == "2.name=B 1.name=A" || w.words == "1.name=A 2.name=B", "\(w.words)"); w.takeBackLast(); #expect(w.words == "1.name=A", "\(w.words)")
        w.takeBackAll(); w.remove([line(1)]); w.remove([line(2)]); w.set(3, "name", "C"); w.ask(about: w.all.filter { $0.kind == .gone }); w.takeBackLast(); #expect(w.words == "3.name=C", "what was asked about goes first, \(w.words)"); w.takeBackLast(); #expect(w.isEmpty)
    }
    @Test func whatIsAboutARowThatIsGoneGoesWithIt() {
        var w = Waiting(); w.set(1, "name", "A"); w.set([(line(1), "note"), (line(2), "note")], to: "n"); w.drop([w.all[0]]); #expect(w.words == "2.note=n"); w.takeBackLast(); #expect(w.isEmpty && !w.takeBackLast())
    }
    @Test func runningItByHandReplacesIt() {
        var w = Waiting(); w.set(1, "name", "A"); w.set(2, "name", "B"); w.remove([line(3)]); w.add(RowChange(users, facts, row: ["name": "n"], kind: .new)!); w.set(1, "name", "C", of: orders); let all = w.sql.components(separatedBy: ";\n"); #expect(all.count == 5)
        func left(_ s: String...) -> String { var c = w; c.drop(w.replaced(by: s)); return c.words }
        #expect(left("update users set name = 'Other', plan = 'x' where id = 1") == "2.name=B 3.gone new 1.name=C" && left("delete from users where id = 2") == "1.name=A 3.gone new 1.name=C" && left("update users set name = 'x' where id = 12", "update users set name = 'x'", "select * from users where id = 1", "insert into orders (name) values ('n')") == w.words)
        #expect(left("insert into users (name) values ('other')") == "1.name=A 2.name=B 3.gone 1.name=C" && left(all[0], all[4]) == "2.name=B 3.gone new" && left("update users set name = 'x' where id = 1 returning *") == "2.name=B 3.gone new 1.name=C")
        var two = Waiting(); two.add(RowChange(users, facts, row: ["name": "a"], kind: .new)!); two.add(RowChange(users, facts, row: ["name": "b"], kind: .new)!); #expect(two.replaced(by: ["insert into users (name) values ('b')"]).map(\.sql) == ["insert into users (name) values ('b')"] && two.replaced(by: ["insert into users (name) values ('c')"]).count == 1)
    }

    // MARK: Whatever someone does

    private struct Dice: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state &+= 0x9e37_79b9_7f4a_7c15; var z = state; z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9; z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb; return z ^ (z >> 31) } }
    private struct Place: Hashable { var table: UInt32, id: Int, column = "" }

    /// Thousands of things in any order, with a database in which someone else is busy, too.
    @Test(arguments: 0..<60) func nothingIsLostWhateverHappens(seed: Int) {
        var dice = Dice(state: UInt64(seed)), w = Waiting(), there: [Place: [String: String?]] = [:], screen = there, base: [Place: String?] = [:], done: [String] = []
        for t in [users, orders] { for i in 1...4 { there[Place(table: t.id, id: i)] = row(i) } }; screen = there
        func note(_ s: String) { done.append(s); if done.count > 12 { done.removeFirst() } }
        func place(_ c: RowChange, _ column: String = "") -> Place { Place(table: c.table.id, id: Int((c.row["id"] ?? nil) ?? "0")!, column: column) }
        func shown(_ p: Place) -> Waiting.Row { Waiting.Row(table: p.table == 1 ? users : orders, facts: facts, row: screen[p]!) }
        /// What has been changed is against what someone has seen, and not against anything else.
        func look(_ before: Waiting) {
            for c in w.all where c.kind == .values { for v in c.values { let p = place(c, v.column); if base[p] == nil { base[p] = c.row[v.column] ?? nil }; #expect(base[p] == .some(c.row[v.column] ?? nil), "seed \(seed), \(p) after \(done)") } }
            let open = Set(w.all.flatMap { c in c.values.map { place(c, $0.column) } }); for p in base.keys where !open.contains(p) { base[p] = nil }
            // The steps lead exactly to what waits, and none of them does nothing.
            var all: [RowChange.ID: RowChange] = [:]
            for s in w.steps { #expect(!s.parts.isEmpty); for p in s.parts { #expect(p.old != nil || p.new != nil); let now = all[p.id]; #expect(now.map { n in p.old.map(n.isLike) ?? false } ?? (p.old == nil), "seed \(seed) after \(done)"); #expect(!(p.old.map { o in p.new.map(o.isLike) ?? false } ?? false)); all[p.id] = nil; if let n = p.new { all[n.id] = n } } }
            #expect(all.count == w.all.count && w.all.allSatisfy { c in all[c.id].map(c.isLike) ?? false }, "seed \(seed): \(w.words) is not where the steps lead, after \(done)")
            #expect(w.all.allSatisfy { !$0.isEmpty } && Set(w.all.map(\.id)).count == w.all.count)
        }
        /// All of it, or nothing.
        func save(_ wish: [RowChange], until: Int) {
            let all = w.still(wish); guard !all.isEmpty else { return }
            for c in all {
                guard let now = there[place(c)] else { w.drop([c]); note("gone"); return }
                let theirs = c.checked.filter { (now[$0] ?? nil) != (c.row[$0] ?? nil) }
                if !theirs.isEmpty { note("they \(theirs)"); let said = Dictionary(uniqueKeysWithValues: theirs.map { ($0, now[$0] ?? nil) }); if c.kind == .values { for t in theirs where w.all.contains(where: { $0.id == c.id && $0[t] != nil }) { base[place(c, t)] = .some(said[t]!) } }; w.meet(c, said); return }
            }
            var stored: [[String: String?]] = []
            for c in all {
                if c.kind == .gone { there[place(c)] = nil; stored.append([:]); continue }
                for v in c.values { there[place(c)]![v.column] = v.value; base[place(c, v.column)] = .some(v.value) }; stored.append(there[place(c)]!)
            }
            w.saved(all, stored, until: until); note("saved \(all.map(\.sql))"); for (p, _) in screen { screen[p] = there[p] }
        }
        for n in 0..<400 {
            let before = w, all = screen.keys.sorted { ($0.table, $0.id) < ($1.table, $1.id) }
            guard let p = all.randomElement(using: &dice) else { break }
            let some = all.filter { _ in Int.random(in: 0..<4, using: &dice) == 0 }, column = ["name", "plan", "note"].randomElement(using: &dice)!, value: String? = ["A", "B", "C", "Old", "free", nil, "v\(n)"].randomElement(using: &dice)!
            let kind = Int.random(in: 0..<21, using: &dice), isValue = kind <= 6
            switch kind {
            case 0...5: note("set \(p) \(column) \(value ?? "null")"); w.set([(shown(p), column)], to: value)
            case 6: note("set \(some) \(column)"); w.set(some.map { (shown($0), column) }, to: value)
            case 7: note("remove \(some)"); w.remove(some.map(shown))
            case 8: note("keep \(p)"); w.keep([shown(p)])
            case 9: note("leave \(p) \(column)"); w.leave([(shown(p), column)])
            case 10, 11: let t: Set<UInt32> = [[1], [2], [1, 2]].randomElement(using: &dice)!; note("back in \(t)"); let can = w.canTakeBack(in: t), did = w.takeBackLast(in: t); #expect(can == did && did == !(before.sql == w.sql && before.count == w.count), "seed \(seed) after \(done)"); for c in before.all where !t.contains(c.table.id) { #expect(w.all.contains { $0.id == c.id && $0.isLike(c) }, "that isn't on screen, seed \(seed) after \(done)") }
            case 12: note("they change \(p)"); if there[p] != nil { there[p]![column] = value }
            case 13: if Int.random(in: 0..<4, using: &dice) == 0 { note("they delete \(p)"); there[p] = nil }
            case 14: note("read again"); screen = there
            case 15...17: save(w.all, until: w.last)
            case 18, 19:
                // Someone else is quicker, and while it is being saved, more is changed here.
                let wish = w.all, until = w.last, other = all.randomElement(using: &dice)!; if there[other] != nil, Bool.random(using: &dice) { there[other]![column] = "theirs \(n)" }
                note("save, and meanwhile \(column), they \(other)"); w.set(all.filter { _ in Bool.random(using: &dice) }.map { (shown($0), column) }, to: value); look(before); if Bool.random(using: &dice) { w.remove([shown(p)]); look(before) }; save(wish, until: until)
            default: if let c = w.all.filter({ $0.kind == .gone }).first { note("ask"); w.ask(about: [c]) }
            }
            look(before); if isValue { for c in before.all where c.kind == .gone { #expect(w.all.contains { $0.id == c.id && $0.kind == .gone }, "a value is no reason to keep a row, seed \(seed) after \(done)") } }
        }
        while w.takeBackLast() { look(w) }; #expect(w.isEmpty, "seed \(seed): \(w.words)")
    }
}
